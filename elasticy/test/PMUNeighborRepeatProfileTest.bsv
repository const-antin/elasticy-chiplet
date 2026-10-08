package PMUNeighborRepeatProfileTest;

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

// Issue 130: rank-2, 2560-tile buffer repeated eight times. Three PMUs
// provide enough SRAM to avoid off-chip traffic. Compare bus, mesh and a
// half-rate background stream sharing the reply route; check all payloads,
// stop tokens, one End and a quiet tail.
(* synthesize *)
module mkPMUNeighborRepeatProfileTest(Empty);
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

    // ---- Neighbor PMU (0,0): default, just absorbs spill ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_f  <- replicateM(mkUGSizedFIFOF(8192));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_f <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_f <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_f <- mkReg(tagged Invalid);

    Vector#(4, Bool) flags_s = unpack(4'b0100); // W(2) only  (neighbor is to the west)
    Vector#(4, Bool) flags_n = unpack(4'b1100); // E(3) only

    let pmu_s <- mkMemoryUnit(in_s, out_s, id_s, 2, 0, 0, flags_s);
    let pmu_n <- mkMemoryUnit(in_n, out_n, id_n, 1, 0, 0, flags_n);

    let pmu_f <- mkMemoryUnit(in_f, out_f, id_f, 0, 0, 0, unpack(4'b1000));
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

    mkConnection(pmu_n.pmu_out_req_space[2], pmu_f.pmu_in_req_space[3]);
    mkConnection(pmu_f.pmu_out_req_space[3], pmu_n.pmu_in_req_space[2]);
    mkConnection(pmu_n.pmu_out_rsp_space[2], pmu_f.pmu_in_rsp_space[3]);
    mkConnection(pmu_f.pmu_out_rsp_space[3], pmu_n.pmu_in_rsp_space[2]);
    mkConnection(pmu_n.pmu_out_dealloc[2], pmu_f.pmu_in_dealloc[3]);
    mkConnection(pmu_f.pmu_out_dealloc[3], pmu_n.pmu_in_dealloc[2]);
    mkConnection(pmu_n.pmu_out_upd[2], pmu_f.pmu_in_upd[3]);
    mkConnection(pmu_f.pmu_out_upd[3], pmu_n.pmu_in_upd[2]);
    mkConnection(pmu_n.pmu_out_req_data[2], pmu_f.pmu_in_req_data[3]);
    mkConnection(pmu_n.pmu_out_accum_ack[2], pmu_f.pmu_in_accum_ack[3]);
    mkConnection(pmu_f.pmu_out_req_data[3], pmu_n.pmu_in_req_data[2]);
    mkConnection(pmu_f.pmu_out_accum_ack[3], pmu_n.pmu_in_accum_ack[2]);

    Reg#(Bool) hold_response <- mkReg(False);
    Reg#(Bool) stall_output <- mkReg(False);
    Reg#(Bool) stall_boundary <- mkReg(False);
    Reg#(UInt#(9)) boundary_hold <- mkReg(0);
    Reg#(UInt#(32)) boundary_stalls <- mkReg(0);
    Reg#(Bool) use_contention <- mkReg(False);
    Reg#(UInt#(32)) bg_sent <- mkReg(0);
    Reg#(UInt#(32)) bg_received <- mkReg(0);
    Reg#(Bool) bg_active <- mkReg(False);
    Reg#(Bool) use_mesh <- mkReg(False);
    Reg#(Bool) local_only <- mkReg(False);
    NeighborMeshIfc#(3,1) mesh <- mkNeighborMesh;

    // NoC routing between the two PMUs (target_x bit 0 selects destination)
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(3, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));
    mkConnection(toGet(noc_dst[1]), pmu_n.pmu_noc_in);
    mkConnection(toGet(noc_dst[2]), pmu_s.pmu_noc_in);
    Reg#(UInt#(32)) closes <- mkReg(0);
    Reg#(UInt#(32)) peer_read_grants <- mkReg(0);
    Reg#(UInt#(32)) peer_write_grants <- mkReg(0);
    rule noc_src_s;
        let b <- pmu_s.pmu_noc_out.get;
        PMUNocMsg m = unpack(b);
        if (m.operation == NocClose) begin
            closes <= closes + 1;
            $display("REMOTE_CLOSE vp=%0d idx=%0d", m.body.loc.vp, m.body.loc.idx);
        end
        if (use_mesh) mesh.inject[0][2].put(b);
        else noc_bus.enq(b);
    endrule
    rule noc_src_n;
        let b <- pmu_n.pmu_noc_out.get;
        PMUNocMsg m = unpack(b);
        if (m.is_load) $display("PROFILE SERVE cycle=%0d owner=1 vp=%0d idx=%0d tile=%0d", cycle_ctr, m.body.loc.vp, m.body.loc.idx, m.body.data.t);
        if (use_mesh) mesh.inject[0][1].put(b);
        else noc_bus.enq(b);
    endrule
    mkConnection(toGet(noc_dst[0]), pmu_f.pmu_noc_in);
    rule noc_src_f;
        let b <- pmu_f.pmu_noc_out.get;
        PMUNocMsg m = unpack(b);
        if (m.is_load) $display("PROFILE SERVE cycle=%0d owner=0 vp=%0d idx=%0d tile=%0d", cycle_ctr, m.body.loc.vp, m.body.loc.idx, m.body.data.t);
        if (use_mesh) mesh.inject[0][0].put(b);
        else noc_bus.enq(b);
    endrule
    (* preempts = "noc_src_f, inject_background" *)
    rule inject_background (use_mesh && use_contention && bg_active && cycle_ctr % 2 == 0);
        PMUNocMsg m = unpack(0);
        m.hdr = mkHdr(0, 1, 2, 0);
        m.body.data.t = extend(pack(bg_sent));
        mesh.inject[0][0].put(pack(m));
        bg_sent <= bg_sent + 1;
    endrule
    rule mesh_to_f (use_mesh);
        let b <- mesh.eject[0][0].get;
        noc_dst[0].enq(b);
    endrule
    rule mesh_to_n (use_mesh);
        let b <- mesh.eject[0][1].get;
        noc_dst[1].enq(b);
    endrule
    rule mesh_to_s (use_mesh && (!hold_response || cycle_ctr % 4096 >= 128));
        let b <- mesh.eject[0][2].get;
        PMUNocMsg m = unpack(b);
        if (m.hdr.origin_y == 1) begin
            if (m.body.data.t != extend(pack(bg_received))) $fatal(1, "FAIL background reordered");
            bg_received <= bg_received + 1;
        end else begin
            noc_dst[2].enq(b);
            if (m.is_load) begin
                remote_tiles <= remote_tiles + 1;
                $display("PROFILE ARRIVE cycle=%0d owner=%0d vp=%0d idx=%0d tile=%0d", cycle_ctr, m.hdr.origin_x, m.body.loc.vp, m.body.loc.idx, m.body.data.t);
            end
        end
    endrule
    rule noc_deliver (!use_mesh && noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(2) idx = truncate(pack(msg.hdr.target_x));
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
            if (msg.hdr.target_x == 2 && msg.is_load)
                begin
                    remote_tiles <= remote_tiles + 1;
                    $display("PROFILE ARRIVE cycle=%0d owner=%0d vp=%0d idx=%0d tile=%0d", cycle_ctr, msg.hdr.origin_x, msg.body.loc.vp, msg.body.loc.idx, msg.body.data.t);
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
        pmu_f.offchip_read_credit_grant(True);
        pmu_f.offchip_write_credit_grant(True);
        if (pmu_n.offchip_read_credit_wanted) peer_read_grants <= peer_read_grants + 1;
        if (pmu_n.offchip_write_credit_wanted) peer_write_grants <= peer_write_grants + 1;
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };


    ReconfigurableMemoryUnitConfig source_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: local_only ? 768 : 2560,
        passthrough: False, rank: 2, data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1, storage_limit: 5,
        evict_priority: tagged Valid 4, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 8, rank: 2, promotes: True },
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

    rule count_boundary_hold (boundary_hold != 0);
        boundary_hold <= boundary_hold - 1;
    endrule

    rule drain_data (cycle_ctr > 12000 && boundary_hold == 0
                     && (!stall_output || cycle_ctr % 2048 >= 128));
        ChannelMessage cm = unpack(out_s[1].first);
        out_s[1].deq;
        if (cm.body matches tagged Tag_Data {.inner, .st, .*}
            &&& inner matches tagged Tag_Tile .t) begin
            UInt#(32) expected = received % count;
            StopToken expected_st = expected + 1 == count ? (received + 1 == count * 8 ? 3 : 2) : 0;
            if (received >= count * 8 || t != extend(pack(expected)) || st != expected_st) begin
                $display("FAIL repeat neighbor profile output %0d: got=%h st=%0d expected=%0d st=%0d",
                    received, t, st, expected, expected_st);
                $finish(1);
            end
            $display("PROFILE OUTPUT cycle=%0d tile=%0d", cycle_ctr, received);
            received <= received + 1;
            // Remote pages in this fixture end at payloads 1032, 1040, ... .
            // Stop immediately after acknowledging each page's final tile:
            // continuation must fit even with no further consumer progress.
            if (stall_boundary && !local_only && expected >= 1032
                && expected % 8 == 0 && expected + 1 < count) begin
                boundary_hold <= 128;
                boundary_stalls <= boundary_stalls + 1;
            end
            if (received == 0) bg_active <= True;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (saw_end || received != count * 8) begin
                $display("FAIL repeat neighbor profile premature/duplicate end at %0d", received);
                $finish(1);
            end
            saw_end <= True;
            bg_active <= False;
        end else begin
            $display("FAIL repeat neighbor profile unexpected output");
            $finish(1);
        end
    endrule
    // The production wrapper owns repeat replay internally; consume its reference output.
    rule drain_reference; out_s[0].deq; endrule
    rule drain_far_data; out_f[1].deq; endrule
    rule drain_far_token; out_f[0].deq; endrule
    rule drain_far_nb; nb_out_f.deq; endrule
    rule drain_neighbor_data; out_n[1].deq; endrule
    rule drain_neighbor_token; out_n[0].deq; endrule
    rule drain_nb_s; nb_out_s.deq; endrule
    rule drain_nb_n; nb_out_n.deq; endrule
    // Boundary holds deliberately add 191 * 8 * 128 cycles.
    rule timeout (cycle_ctr == (stall_boundary ? 400000 : 200000));
        $display("FAIL repeat neighbor profile timeout: sent=%0d received=%0d remote=%0d",
            sent, received, remote_tiles);
        $finish(1);
    endrule

    mkAutoFSM(seq
        action
            let m <- $test$plusargs("mesh");
            let l <- $test$plusargs("local");
            let c <- $test$plusargs("contention");
            let h <- $test$plusargs("hold_response");
            let o <- $test$plusargs("stall_output");
            let sb <- $test$plusargs("stall_boundary");
            hold_response <= h;
            stall_output <= o;
            stall_boundary <= sb;
            use_contention <= c;
            use_mesh <= m;
            local_only <= l;
            count <= l ? 768 : 2560;
            $display("PROFILE MODE mesh=%0d local=%0d", m, l);
        endaction
        action id_f <= tagged Valid gid; pmu_f.set_new_config(tagged Valid neighbor_cfg); endaction
        action id_n <= tagged Valid gid; pmu_n.set_new_config(tagged Valid neighbor_cfg); endaction
        action id_s <= tagged Valid gid; pmu_s.set_new_config(tagged Valid source_cfg); endaction
        while (sent < count) action
            UInt#(32) value = sent;
            StopToken st = sent + 1 == count ? 2 : 0;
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
                $display("FAIL repeat neighbor profile did not exercise remote reads");
                $finish(1);
            end
            if (bg_sent != bg_received || (use_contention && bg_sent == 0)) $fatal(1, "FAIL background count sent=%0d received=%0d", bg_sent, bg_received);
            $display("PROFILE BACKGROUND sent=%0d received=%0d", bg_sent, bg_received);
            if (stall_boundary && boundary_stalls != 1528)
                $fatal(1, "FAIL boundary stalls: expected 1528 got %0d", boundary_stalls);
            $display("PROFILE BOUNDARY_STALLS count=%0d", boundary_stalls);
            pmu_s.print_stats();
            pmu_n.print_stats();
            pmu_f.print_stats();
            if (peer_read_grants != 0 || peer_write_grants != 0) $fatal(1, "FAIL offchip used reads=%0d writes=%0d", peer_read_grants, peer_write_grants);
            $display("PASS repeat neighbor profile: %0d payloads and stop tokens, one end, remote=%0d closes=%0d cycles=%0d", count * 8, remote_tiles, closes, cycle_ctr);
            $finish(0);
        endaction
    endseq);
endmodule

endpackage
