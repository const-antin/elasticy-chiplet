package PMUNeighborRetileHarness;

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

// Distributed blocked-to-linear retile regression: 32x128, with 16-row groups larger than
// one PMU's on-chip storage. Four-column blocks end inside eight-frame pages.
// Checks every payload, stop token, and final end.
module mkPMUNeighborRetileHarness#(Bool blocked_to_linear)(Empty);
    // ---- Spiller PMU (1,0): repeat feeder ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_s  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_s <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_s <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_s <- mkReg(tagged Invalid);

    // ---- Neighbor PMU (0,0): default, just absorbs spill ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_n  <- replicateM(mkFIFOF);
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
    mkConnection(pmu_s.pmu_out_req_data[2],  pmu_n.pmu_in_req_data[3]);
    mkConnection(pmu_s.pmu_out_accum_ack[2],  pmu_n.pmu_in_accum_ack[3]);
    mkConnection(pmu_n.pmu_out_req_data[3],  pmu_s.pmu_in_req_data[2]);
    mkConnection(pmu_n.pmu_out_accum_ack[3],  pmu_s.pmu_in_accum_ack[2]);

    // NoC routing between the two PMUs (target_x bit 0 selects destination)
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(2, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));
    mkConnection(toGet(noc_dst[0]), pmu_n.pmu_noc_in);
    mkConnection(toGet(noc_dst[1]), pmu_s.pmu_noc_in);
    rule noc_src_s; let b <- pmu_s.pmu_noc_out.get; noc_bus.enq(b); endrule
    rule noc_src_n; let b <- pmu_n.pmu_noc_out.get; noc_bus.enq(b); endrule
    Reg#(UInt#(32)) remote_tiles <- mkReg(0);
    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(1) idx = pack(msg.hdr.target_x)[0];
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
            if (msg.hdr.target_x == 1 && msg.hdr.origin_x == 0 && msg.is_load)
                remote_tiles <= remote_tiles + 1;
        end
    endrule

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    // Unit-level protocol check; performance is measured by membench separately.
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_credits;
        pmu_s.offchip_read_credit_grant(True);
        pmu_s.offchip_write_credit_grant(True);
        pmu_n.offchip_read_credit_grant(True);
        pmu_n.offchip_write_credit_grant(True);
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };


    ReconfigurableMemoryUnitConfig source_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False, rank: blocked_to_linear ? 2 : 1, data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1, storage_limit: 100,
        evict_priority: tagged Invalid, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 32, m: 2, rows_per_mgroup: 16, cols_per_chunk: 4,
            mode: blocked_to_linear ? Blocked_To_Linear : Linear_To_Blocked },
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
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);

    rule drain_data;
        ChannelMessage cm = unpack(out_s[1].first);
        out_s[1].deq;
        if (cm.body matches tagged Tag_Data {.inner, .st, .*}
            &&& inner matches tagged Tag_Tile .t) begin
            UInt#(32) mg = received / 2048;
            UInt#(32) block_col = (received / 64) % 32;
            UInt#(32) row = (received / 4) % 16;
            UInt#(32) col = received % 4;
            UInt#(32) expected = blocked_to_linear ? received
                : (mg * 16 + row) * 128 + block_col * 4 + col;
            StopToken expected_st = blocked_to_linear
                ? (received == 4095 ? 2 : received % 128 == 127 ? 1 : 0)
                : (col != 3 ? 0 : row != 15 ? 1 : block_col != 31 ? 2 : mg != 1 ? 3 : 4);
            if (received >= 4096 || t != extend(pack(expected)) || st != expected_st) begin
                $display("FAIL neighbor retile output %0d: got=%h st=%0d expected=%0d st=%0d",
                    received, t, st, expected, expected_st);
                $finish(1);
            end
            received <= received + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (saw_end || received != 4096) begin
                $display("FAIL neighbor retile premature/duplicate end at %0d", received);
                $finish(1);
            end
            saw_end <= True;
        end else begin
            $display("FAIL neighbor retile unexpected output");
            $finish(1);
        end
    endrule
    // Model the benchmark's external reference self-loop.
    rule loop_token;
        in_s[1].enq(out_s[0].first);
        out_s[0].deq;
    endrule
    rule drain_neighbor_data; out_n[1].deq; endrule
    rule drain_neighbor_token; out_n[0].deq; endrule
    rule drain_nb_s; nb_out_s.deq; endrule
    rule drain_nb_n; nb_out_n.deq; endrule
    rule timeout (cycle_ctr == 200000);
        $display("FAIL neighbor retile timeout: sent=%0d received=%0d remote=%0d",
            sent, received, remote_tiles);
        $finish(1);
    endrule

    mkAutoFSM(seq
        action id_n <= tagged Valid gid; pmu_n.set_new_config(tagged Valid neighbor_cfg); endaction
        action id_s <= tagged Valid gid; pmu_s.set_new_config(tagged Valid source_cfg); endaction
        while (sent < 4096) action
            UInt#(32) mg = sent / 2048;
            UInt#(32) block_col = (sent / 64) % 32;
            UInt#(32) row = (sent / 4) % 16;
            UInt#(32) col = sent % 4;
            UInt#(32) value = (mg * 16 + row) * 128 + block_col * 4 + col;
            StopToken st = col != 3 ? 0 : row != 15 ? 1
                : block_col != 31 ? 2 : mg != 1 ? 3 : 4;
            if (!blocked_to_linear) begin
                value = sent;
                st = sent == 4095 ? 2 : sent % 128 == 127 ? 1 : 0;
            end
            Tile t = extend(pack(value));
            in_s[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0), id: gid }));
            sent <= sent + 1;
        endaction
        in_s[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        await(saw_end);
        repeat (100) noAction;
        action
            if (remote_tiles == 0) begin
                $display("FAIL neighbor retile did not exercise remote reads");
                $finish(1);
            end
            $display("PASS neighbor retile:4096 payloads and stop tokens, one end, remote=%0d", remote_tiles);
            $finish(0);
        endaction
    endseq);
endmodule

endpackage
