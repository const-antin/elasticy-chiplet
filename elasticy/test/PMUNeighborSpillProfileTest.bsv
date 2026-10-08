package PMUNeighborSpillProfileTest;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import GetPut::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;
import NeighborInterconnect::*;

// Hold the output to force neighbor storage. Logical stops every four tiles
// occur inside eight-frame pages and must not close a passthrough page.
// Check every payload, stop token, and final end after releasing backpressure.
(* synthesize *)
module mkPMUNeighborSpillProfileTest(Empty);
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    Reg#(UInt#(32)) remote_tiles <- mkReg(0);
    // ---- Spiller PMU (1,0): repeat feeder ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_s  <- replicateM(mkUGSizedFIFOF(8192));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_s <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_s <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_s <- mkReg(tagged Invalid);

    // ---- Neighbor PMU (0,0): default, just absorbs spill ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_n  <- replicateM(mkUGSizedFIFOF(8192));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_n <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_n <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_n <- mkReg(tagged Invalid);

    Vector#(4, Bool) flags_s = unpack(4'b0100); // W(2) only  (neighbor is to the west)
    Vector#(4, Bool) flags_n = unpack(4'b1000); // E(3) only

    let pmu_s <- mkMemoryUnit(in_s, out_s, id_s, 1, 0, 0, flags_s);
    let pmu_n <- mkMemoryUnit(in_n, out_n, id_n, 0, 0, 0, flags_n);

    // Spiller(1,0).W <-> Neighbor(0,0).E protocol channels
    mkConnection(pmu_s.pmu_out_req_space[2], pmu_n.pmu_in_req_space[3]);
    mkConnection(pmu_n.pmu_out_req_space[3], pmu_s.pmu_in_req_space[2]);
    mkConnection(pmu_s.pmu_out_rsp_space[2], pmu_n.pmu_in_rsp_space[3]);
    mkConnection(pmu_n.pmu_out_rsp_space[3], pmu_s.pmu_in_rsp_space[2]);
    mkConnection(pmu_s.pmu_out_dealloc[2],   pmu_n.pmu_in_dealloc[3]);
    mkConnection(pmu_n.pmu_out_dealloc[3],   pmu_s.pmu_in_dealloc[2]);
    mkConnection(pmu_s.pmu_out_upd[2],       pmu_n.pmu_in_upd[3]);
    mkConnection(pmu_n.pmu_out_upd[3],       pmu_s.pmu_in_upd[2]);
    rule request_to_neighbor;
        let b <- pmu_s.pmu_out_req_data[2].get;
        PMUReqDataMsg m = unpack(b);
        $display("PROFILE REQUEST cycle=%0d vp=%0d idx=%0d", cycle_ctr, m.body.loc.vp, m.body.loc.idx);
        pmu_n.pmu_in_req_data[3].put(b);
    endrule
    mkConnection(pmu_n.pmu_out_req_data[3],  pmu_s.pmu_in_req_data[2]);
    mkConnection(pmu_n.pmu_out_accum_ack[3],  pmu_s.pmu_in_accum_ack[2]);

    Reg#(Bool) use_mesh <- mkReg(False);
    Reg#(Bool) local_only <- mkReg(False);
    NeighborMeshIfc#(2,1) mesh <- mkNeighborMesh;

    // NoC routing between the two PMUs (target_x bit 0 selects destination)
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(2, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));
    mkConnection(toGet(noc_dst[0]), pmu_n.pmu_noc_in);
    mkConnection(toGet(noc_dst[1]), pmu_s.pmu_noc_in);
    Reg#(UInt#(32)) closes <- mkReg(0);
    Reg#(UInt#(32)) peer_read_grants <- mkReg(0);
    Reg#(UInt#(32)) peer_write_grants <- mkReg(0);
    rule noc_src_s;
        let b <- pmu_s.pmu_noc_out.get;
        PMUNocMsg m = unpack(b);
        if (m.operation == NocData && !m.is_load && m.body.eos)
            $fatal(1, "FAIL passthrough logical stop emitted remote EOS vp=%0d idx=%0d st=%0d", m.body.loc.vp, m.body.loc.idx, m.body.data.st);
        if (m.operation == NocClose) begin
            closes <= closes + 1;
            $display("REMOTE_CLOSE vp=%0d idx=%0d", m.body.loc.vp, m.body.loc.idx);
        end
        if (use_mesh) mesh.inject[0][1].put(b);
        else noc_bus.enq(b);
    endrule
    rule noc_src_n;
        let b <- pmu_n.pmu_noc_out.get;
        PMUNocMsg m = unpack(b);
        if (m.is_load) $display("PROFILE SERVE cycle=%0d vp=%0d idx=%0d tile=%0d", cycle_ctr, m.body.loc.vp, m.body.loc.idx, m.body.data.t);
        if (use_mesh) mesh.inject[0][0].put(b);
        else noc_bus.enq(b);
    endrule
    rule mesh_to_n (use_mesh);
        let b <- mesh.eject[0][0].get;
        noc_dst[0].enq(b);
    endrule
    rule mesh_to_s (use_mesh);
        let b <- mesh.eject[0][1].get;
        PMUNocMsg m = unpack(b);
        noc_dst[1].enq(b);
        if (m.is_load) begin
            remote_tiles <= remote_tiles + 1;
            $display("PROFILE ARRIVE cycle=%0d vp=%0d idx=%0d tile=%0d", cycle_ctr, m.body.loc.vp, m.body.loc.idx, m.body.data.t);
        end
    endrule
    rule noc_deliver (!use_mesh && noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(1) idx = pack(msg.hdr.target_x)[0];
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
            if (msg.hdr.target_x == 1 && msg.hdr.origin_x == 0 && msg.is_load)
                begin
                    remote_tiles <= remote_tiles + 1;
                    $display("PROFILE ARRIVE cycle=%0d vp=%0d idx=%0d tile=%0d", cycle_ctr, msg.body.loc.vp, msg.body.loc.idx, msg.body.data.t);
                end
        end
    endrule

    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    // Unit-level protocol check; performance is measured by membench separately.
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_credits;
        pmu_s.offchip_read_credit_grant(True);
        pmu_s.offchip_write_credit_grant(True);
        pmu_n.offchip_read_credit_grant(True);
        pmu_n.offchip_write_credit_grant(True);
        if (pmu_n.offchip_read_credit_wanted) peer_read_grants <= peer_read_grants + 1;
        if (pmu_n.offchip_write_credit_wanted) peer_write_grants <= peer_write_grants + 1;
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };


    ReconfigurableMemoryUnitConfig source_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: True, rank: 1, data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1, storage_limit: 8192,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };
    ReconfigurableMemoryUnitConfig neighbor_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False, rank: 1, data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1, storage_limit: 20,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };
    Reg#(UInt#(32)) count <- mkReg(4096);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);

    rule drain_data (cycle_ctr > 12000);
        ChannelMessage cm = unpack(out_s[1].first);
        out_s[1].deq;
        if (cm.body matches tagged Tag_Data {.inner, .st, .*}
            &&& inner matches tagged Tag_Tile .t) begin
            UInt#(32) expected = received;
            StopToken expected_st = received + 1 == count ? 2 : received % 4 == 3 ? 1 : 0;
            if (received >= count || t != extend(pack(expected)) || st != expected_st) begin
                $display("FAIL passthrough neighbor boundary output %0d: got=%h st=%0d expected=%0d st=%0d",
                    received, t, st, expected, expected_st);
                $finish(1);
            end
            $display("PROFILE OUTPUT cycle=%0d tile=%0d", cycle_ctr, received);
            received <= received + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (saw_end || received != count) begin
                $display("FAIL passthrough neighbor boundary premature/duplicate end at %0d", received);
                $finish(1);
            end
            saw_end <= True;
        end else begin
            $display("FAIL passthrough neighbor boundary unexpected output");
            $finish(1);
        end
    endrule
    // Model the benchmark's external reference self-loop.
    rule unexpected_token;
        out_s[0].deq;
        $fatal(1, "FAIL passthrough emitted a reference");
    endrule
    rule drain_neighbor_data; out_n[1].deq; endrule
    rule drain_neighbor_token; out_n[0].deq; endrule
    rule drain_nb_s; nb_out_s.deq; endrule
    rule drain_nb_n; nb_out_n.deq; endrule
    rule timeout (cycle_ctr == 200000);
        $display("FAIL passthrough neighbor boundary timeout: sent=%0d received=%0d remote=%0d",
            sent, received, remote_tiles);
        $finish(1);
    endrule

    mkAutoFSM(seq
        action
            let m <- $test$plusargs("mesh");
            let l <- $test$plusargs("local");
            use_mesh <= m;
            local_only <= l;
            count <= l ? 768 : 1800;
            $display("PROFILE MODE mesh=%0d local=%0d", m, l);
        endaction
        action id_n <= tagged Valid gid; pmu_n.set_new_config(tagged Valid neighbor_cfg); endaction
        action id_s <= tagged Valid gid; pmu_s.set_new_config(tagged Valid source_cfg); endaction
        while (sent < count) action
            UInt#(32) value = sent;
            StopToken st = sent + 1 == count ? 2 : sent % 4 == 3 ? 1 : 0;
            Tile t = extend(pack(value));
            in_s[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0), id: gid }));
            sent <= sent + 1;
        endaction
        in_s[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        await(saw_end);
        repeat (100) noAction;
        action
            if (!local_only && remote_tiles == 0) begin
                $display("FAIL passthrough neighbor boundary did not exercise remote reads");
                $finish(1);
            end
            if ((!local_only && closes != 1) || closes > 1)
                $fatal(1, "FAIL expected exactly one close for remote tail, got %0d", closes);
            pmu_s.print_stats();
            pmu_n.print_stats();
            if (peer_read_grants != 0 || peer_write_grants != 0) $fatal(1, "FAIL offchip used reads=%0d writes=%0d", peer_read_grants, peer_write_grants);
            $display("PASS passthrough neighbor boundary: %0d payloads and stop tokens, one end, remote=%0d closes=%0d cycles=%0d", count, remote_tiles, closes, cycle_ctr);
            $finish(0);
        endaction
    endseq);
endmodule

endpackage
