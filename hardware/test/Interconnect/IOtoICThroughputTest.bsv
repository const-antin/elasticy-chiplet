package IOtoICThroughputTest;

// Test variants:
//   mkIOtoICThroughputTest       — IO + IC, drain directly (no PMU). Baseline.
//   mkIOtoICToPMUThroughputTest  — IO + IC + PMU group. Tests the full boundary.

import FIFOF::*;
import Vector::*;
import GetPut::*;
import Connectable::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;
import Configs::*;
import Reconfigurable_Any::*;
import HandshakeTypes::*;
import List::*;
import StmtFSM::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_PMU_3META_COMPUTE::*;

typedef 200 NUM_TILES;

function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)
  provisos (Bits#(t, _));
  function Vector#(n, t) fill(Integer i, List#(t) lst, Vector#(n, t) acc);
    Vector#(n, t) out;
    if (i >= valueOf(n)) begin out = acc;
    end else begin
      case (lst) matches
        tagged Nil: out = acc;
        default: begin
          let h = List::head(lst); let rest = List::tail(lst);
          Vector#(n, t) tmp = acc; tmp[i] = h;
          out = fill(i + 1, rest, tmp);
        end
      endcase
    end
    return out;
  endfunction
  return fill(0, xs, replicate(pad));
endfunction

// ============================================================
// Test 1: IO + IC only (baseline — already proven 1/CC)
// ============================================================
(* synthesize *)
module mkIOtoICThroughputTest(Empty);
    ReconfigurableIO_3META io <- mkReconfigurableIO_3META(Location { x: 1, y: 0 });
    VCInterconnectIfc#(2, 1, 4) ic <- mkVCInterconnect(14, 0, 0);

    // Scheduler stub for IO
    Vector#(4, Reg#(Maybe#(RequestChannel))) io_pq <- replicateM(mkReg(tagged Invalid));
    for (Integer p = 0; p < 4; p = p + 1) begin
        rule io_grab if (!isValid(io_pq[p]) && io.public_output_handshakes[p].has_next_request_to_scheduler());
            let r <- io.public_output_handshakes[p].get_next_request_to_scheduler();
            io_pq[p] <= tagged Valid r;
        endrule
        rule io_reply if (io_pq[p] matches tagged Valid .r);
            io.public_output_handshakes[p].put_response(tagged Tag_Response Response {
                request: r.Tag_Request, location: Location { x: 0, y: 0 }
            });
            io_pq[p] <= tagged Invalid;
        endrule
    end

    // IO sends[0] -> IC recv at (1,0) port 0
    rule connect_io_send_to_ic;
        let d = io.sends[0].dataout();
        ic.recv[0][1][0].datain(DataWithTarget { x: d.x, y: d.y, data: d.data });
    endrule
    rule connect_io_send_ack if (ic.recv[0][1][0].accept());
        io.sends[0].ack();
    endrule

    // IC get at (1,0) port 0 -> IO recvs[0] (for config delivery)
    rule connect_ic_to_io;
        io.recvs[0].datain(ic.get[0][1][0].dataout());
    endrule
    rule connect_ic_to_io_ack if (io.recvs[0].accept());
        ic.get[0][1][0].ack();
    endrule

    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) recv_count <- mkReg(0);
    Reg#(UInt#(32)) first_recv_cc <- mkReg(0);
    Reg#(UInt#(32)) last_recv_cc <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) config_sent <- mkReg(False);

    rule tick; cc <= cc + 1; endrule

    rule timeout if (cc > 1000);
        $display("TIMEOUT at CC %0d: received=%0d", cc, recv_count);
        $finish(1);
    endrule

    rule always_grant;
        io.offchip_read_credit_grant(True);
        io.offchip_write_credit_grant(False);
    endrule

    ReconfigurableIO_3META_Config io_cfg = ReconfigurableIO_3META_Config {
        io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg {
            output_idx: 0,
            tensor_shape: vecFromListPad(Cons(fromInteger(valueOf(NUM_TILES)), Nil), 0),
            out_shape: vecFromListPad(Cons(fromInteger(valueOf(NUM_TILES)), Nil), 0),
            stride: vecFromListPad(Cons(1, Nil), 0),
            transposed: False, file_path_id: 0,
            ragged: vecFromListPad(Cons(False, Nil), False)
        }),
        mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_IO },
        targets: vecFromListPad(Cons(tagged Valid GlobalPortID {
            sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
        }, Nil), tagged Invalid),
        ready: True,
        placement: tagged Valid Location { x: 1, y: 0 },
        order_index: 0
    };

    Vector#(MaxReconfigFragments, ChannelMessage) cfg_frags =
        splitReconfigToFragments(tagged Tag_IO_3META io_cfg,
                                 GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 },
                                 0);
    Reg#(UInt#(8)) cfg_frag_idx <- mkReg(0);

    rule send_cfg if (cc >= 2 && !config_sent);
        io.recvs[0].datain(pack(cfg_frags[cfg_frag_idx]));
    endrule
    rule ack_cfg if (cc >= 2 && !config_sent && io.recvs[0].accept());
        if (cfg_frag_idx + 1 == fromInteger(valueOf(MaxReconfigFragments))) begin
            config_sent <= True;
            $display("[CC %0d] IO configured (all %0d fragments)", cc, cfg_frag_idx + 1);
        end
        cfg_frag_idx <= cfg_frag_idx + 1;
    endrule

    rule drain;
        let data = ic.get[0][0][0].dataout(); ic.get[0][0][0].ack();
        recv_count <= recv_count + 1; last_recv_cc <= cc;
        if (!started) begin first_recv_cc <= cc; started <= True; end
        if (recv_count < 5 || recv_count >= fromInteger(valueOf(NUM_TILES)) - 3)
            $display("[CC %0d] RECV tile %0d", cc, recv_count);
    endrule

    rule done_rule if (recv_count >= fromInteger(valueOf(NUM_TILES)));
        UInt#(32) span = last_recv_cc - first_recv_cc;
        $display("=== IO+IC ONLY: %0d tiles / %0d cycles ===", recv_count - 1, span);
        $finish(0);
    endrule
endmodule

// ============================================================
// Test 2: IO + IC + PMU group (tests the full boundary)
//
// Write-only: PMU configured with storage_limit=200 so it never
// runs out of sets. No token loopback needed. This isolates
// whether the IC-to-PMU boundary itself can sustain 1 tile/CC.
// ============================================================
(* synthesize *)
module mkIOtoICToPMUThroughputTest(Empty);
    ReconfigurableIO_3META io <- mkReconfigurableIO_3META(Location { x: 1, y: 0 });
    VCInterconnectIfc#(2, 1, 4) ic <- mkVCInterconnect(14, 0, 0);
    ReconfigurablePMU_3META_COMPUTE pmu <- mkReconfigurablePMU_3META_COMPUTE(
        Location { x: 0, y: 0 },
        Location { x: 0, y: 0 },
        4'b0000
    );

    // Scheduler stub for IO
    Vector#(4, Reg#(Maybe#(RequestChannel))) io_pq2 <- replicateM(mkReg(tagged Invalid));
    for (Integer p = 0; p < 4; p = p + 1) begin
        rule io2_grab if (!isValid(io_pq2[p]) && io.public_output_handshakes[p].has_next_request_to_scheduler());
            let r <- io.public_output_handshakes[p].get_next_request_to_scheduler();
            io_pq2[p] <= tagged Valid r;
        endrule
        rule io2_reply if (io_pq2[p] matches tagged Valid .r);
            io.public_output_handshakes[p].put_response(tagged Tag_Response Response {
                request: r.Tag_Request, location: Location { x: 0, y: 0 }
            });
            io_pq2[p] <= tagged Invalid;
        endrule
    end

    // Scheduler stub for PMU
    Vector#(4, Reg#(Maybe#(RequestChannel))) pmu_pq <- replicateM(mkReg(tagged Invalid));
    for (Integer p = 0; p < 4; p = p + 1) begin
        rule pmu_grab if (!isValid(pmu_pq[p]) && pmu.public_output_handshakes[p].has_next_request_to_scheduler());
            let r <- pmu.public_output_handshakes[p].get_next_request_to_scheduler();
            pmu_pq[p] <= tagged Valid r;
        endrule
        rule pmu_reply if (pmu_pq[p] matches tagged Valid .r);
            pmu.public_output_handshakes[p].put_response(tagged Tag_Response Response {
                request: r.Tag_Request, location: Location { x: 0, y: 0 }
            });
            pmu_pq[p] <= tagged Invalid;
        endrule
    end

    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) deliver_count <- mkReg(0);
    Reg#(UInt#(32)) first_deliver_cc <- mkReg(0);
    Reg#(UInt#(32)) last_deliver_cc <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) io_cfg_sent <- mkReg(False);
    Reg#(Bool) pmu_cfg_sent <- mkReg(False);
    Reg#(Bool) pmu_req_sent <- mkReg(False);
    Reg#(Bool) pmu_req_acked <- mkReg(False);

    rule tick; cc <= cc + 1; endrule

    rule timeout if (cc > 2000);
        $display("TIMEOUT at CC %0d: delivered=%0d", cc, deliver_count);
        if (started) begin
            UInt#(32) span = last_deliver_cc - first_deliver_cc;
            $display("  partial: %0d tiles / %0d cycles", deliver_count - 1, span);
        end
        $finish(1);
    endrule

    rule always_grant;
        io.offchip_read_credit_grant(True);
        io.offchip_write_credit_grant(False);
        pmu.offchip_read_credit_grant(False);
        pmu.offchip_write_credit_grant(False);
    endrule

    // ---- Configuration data (must be defined before rules that use them) ----

    ReconfigurableIO_3META_Config io_cfg = ReconfigurableIO_3META_Config {
        io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg {
            output_idx: 0,
            tensor_shape: vecFromListPad(Cons(fromInteger(valueOf(NUM_TILES)), Nil), 0),
            out_shape: vecFromListPad(Cons(fromInteger(valueOf(NUM_TILES)), Nil), 0),
            stride: vecFromListPad(Cons(1, Nil), 0),
            transposed: False, file_path_id: 0,
            ragged: vecFromListPad(Cons(False, Nil), False)
        }),
        mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_IO },
        targets: vecFromListPad(Cons(tagged Valid GlobalPortID {
            sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
        }, Nil), tagged Invalid),
        ready: True,
        placement: tagged Valid Location { x: 1, y: 0 },
        order_index: 0
    };

    Vector#(MaxReconfigFragments, ChannelMessage) io_cfg_frags =
        splitReconfigToFragments(tagged Tag_IO_3META io_cfg,
                                 GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_IO }, pid: 0 },
                                 0);
    Reg#(UInt#(8)) io_cfg_frag_idx <- mkReg(0);

    ReconfigurablePMU_3META_COMPUTE_Config pmu_cfg = ReconfigurablePMU_3META_COMPUTE_Config {
        pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
            passthrough: False,
            rank: 1, data_input_idx: 0, token_output_idx: 1,
            token_input_idx: 1, data_output_idx: 0,
            storage_limit: 200, evict_priority: tagged Invalid,
            accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
            parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
        }),
        mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        cu1: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_PMU },
        targets: replicate(tagged Invalid),
        ready: False,
        placement: tagged Valid Location { x: 0, y: 0 },
        order_index: 0
    };

    Vector#(MaxReconfigFragments, ChannelMessage) pmu_cfg_frags =
        splitReconfigToFragments(tagged Tag_PMU_3META_COMPUTE pmu_cfg,
                                 GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
                                 0);
    Reg#(UInt#(8)) pmu_cfg_frag_idx <- mkReg(0);

    // Tag_Request to activate the PMU's InputHandshake on port 0
    ChannelMessageBits pmu_req_bits = pack(ChannelMessage {
        body: tagged Tag_Request ChannelMessageRequestType {
            location: Location { x: 1, y: 0 }
        },
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
    });

    // ---- IO sends[0] -> IC recv at (1,0) port 0 ----
    rule connect_io_send_to_ic;
        let d = io.sends[0].dataout();
        ic.recv[0][1][0].datain(DataWithTarget { x: d.x, y: d.y, data: d.data });
    endrule
    rule connect_io_send_ack if (ic.recv[0][1][0].accept());
        io.sends[0].ack();
    endrule

    // ---- IO config: send fragments directly to io.recvs[0] ----
    rule send_io_cfg if (cc >= 2 && !io_cfg_sent);
        io.recvs[0].datain(pack(io_cfg_frags[io_cfg_frag_idx]));
    endrule
    rule ack_io_cfg if (cc >= 2 && !io_cfg_sent && io.recvs[0].accept());
        if (io_cfg_frag_idx + 1 == fromInteger(valueOf(MaxReconfigFragments))) begin
            io_cfg_sent <= True;
            $display("[CC %0d] IO configured (all %0d fragments)", cc, io_cfg_frag_idx + 1);
        end
        io_cfg_frag_idx <= io_cfg_frag_idx + 1;
    endrule

    // ---- Drive pmu.recvs[0]: config -> request -> IC data ----
    // Phase 1: Send PMU config fragments
    (* preempts = "send_pmu_cfg, (send_pmu_req, forward_ic_to_pmu)" *)
    rule send_pmu_cfg if (!pmu_cfg_sent);
        pmu.recvs[0].datain(pack(pmu_cfg_frags[pmu_cfg_frag_idx]));
    endrule
    rule send_pmu_cfg_ack if (!pmu_cfg_sent && pmu.recvs[0].accept());
        if (pmu_cfg_frag_idx + 1 == fromInteger(valueOf(MaxReconfigFragments))) begin
            pmu_cfg_sent <= True;
            $display("[CC %0d] PMU configured (all %0d fragments)", cc, pmu_cfg_frag_idx + 1);
        end
        pmu_cfg_frag_idx <= pmu_cfg_frag_idx + 1;
    endrule

    // Phase 2: Inject Tag_Request to activate InputHandshake on port 0
    (* preempts = "send_pmu_req, forward_ic_to_pmu" *)
    rule send_pmu_req if (pmu_cfg_sent && !pmu_req_sent);
        pmu.recvs[0].datain(pmu_req_bits);
    endrule
    rule send_pmu_req_ack if (pmu_cfg_sent && !pmu_req_sent && pmu.recvs[0].accept());
        pmu_req_sent <= True;
        $display("[CC %0d] PMU request injected", cc);
    endrule

    // Consume the InputHandshake response so its FIFO doesn't fill
    rule drain_pmu_port_response if (pmu.get_port_responses[0].has_port_response());
        let resp <- pmu.get_port_responses[0].get_port_response();
        if (!pmu_req_acked) begin
            pmu_req_acked <= True;
            $display("[CC %0d] PMU InputHandshake active", cc);
        end
    endrule

    // Phase 3: Forward IC data to PMU
    rule forward_ic_to_pmu if (pmu_req_sent);
        pmu.recvs[0].datain(ic.get[0][0][0].dataout());
    endrule
    rule forward_ic_to_pmu_ack if (pmu_req_sent && pmu.recvs[0].accept());
        ic.get[0][0][0].ack();
        deliver_count <= deliver_count + 1;
        last_deliver_cc <= cc;
        if (!started) begin first_deliver_cc <= cc; started <= True; end
        if (deliver_count < 10 || deliver_count >= fromInteger(valueOf(NUM_TILES)) - 3)
            $display("[CC %0d] PMU accepted tile %0d", cc, deliver_count);
    endrule

    // ---- PMU sends[0] -> IC recv at (0,0) port 0 ----
    rule connect_pmu_send0_to_ic;
        let d = pmu.sends[0].dataout();
        ic.recv[0][0][0].datain(DataWithTarget { x: d.x, y: d.y, data: d.data });
    endrule
    rule connect_pmu_send0_ack if (ic.recv[0][0][0].accept());
        pmu.sends[0].ack();
    endrule

    // ---- PMU sends[1] -> IC recv at (0,0) port 1 ----
    rule connect_pmu_send1_to_ic;
        let d = pmu.sends[1].dataout();
        ic.recv[0][0][1].datain(DataWithTarget { x: d.x, y: d.y, data: d.data });
    endrule
    rule connect_pmu_send1_ack if (ic.recv[0][0][1].accept());
        pmu.sends[1].ack();
    endrule

    // ---- Completion ----

    rule done_rule if (deliver_count >= fromInteger(valueOf(NUM_TILES)));
        UInt#(32) span = last_deliver_cc - first_deliver_cc;
        $display("===================================");
        $display("IO+IC+PMU: %0d tiles delivered", deliver_count);
        $display("  first deliver CC: %0d", first_deliver_cc);
        $display("  last  deliver CC: %0d", last_deliver_cc);
        $display("  throughput: %0d tiles / %0d cycles", deliver_count - 1, span);
        if (span <= fromInteger(valueOf(NUM_TILES)))
            $display("  RESULT: >= 1 tile/CC");
        else
            $display("  RESULT: < 1 tile/CC");
        $display("===================================");
        $finish(0);
    endrule
endmodule

endpackage
