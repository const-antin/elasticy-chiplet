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

// ============================================================================
// Accumulator hosting a neighbour's spill (miniqwen-16head O/l merge deadlock).
//
// Two PMUs wired E<->W, as in PMUNeighborOffchipReplayTest:
//   A (0,0): the flash-decoding merge's accumulating Bufferize (g143's exact
//            config: rank 2, storage_limit 10, size_hint 8, accum_rank 4, token
//            self-loop). Before the off-chip accumulation fix, A could only
//            allocate LOCAL on-chip sets, while still answering neighbour
//            space requests (phase6c_space_req).
//   B (1,0): the whole-stream barrier behind it (g272's exact config: rank 15,
//            storage_limit 65535, evict 15, token self-loop). B releases nothing
//            until its stream ends, so every page it spills stays taken.
// Stimulus:
//   1. PRE tiles straight into B (no close): B fills its own 1024 frames, then
//      asks A for space while A is idle.
//   2. PAIRS accumulation groups into A with g143's stop tokens: 8 chunks of 8
//      tiles; tiles 0-6 st=0, tile 7 closes the chunk (st=2) or, in the last
//      chunk, the pair (st=3, t_st=1; the final pair st=5). GAP idle cycles
//      between input tiles (attention feeds the merge ~1 tile per 18 cycles).
//   3. A's outputs (8 tiles per pair) are forwarded into B, as g143 -> g272.
//   4. B's stream ends after A's; B then streams everything back out.
// PASS: B emits PRE + 8*PAIRS tiles. FAIL (stall): A stops accepting input.
// Plusargs select the sizes: +pairs256 (default) / +pairs64 / +pairs1024,
// +pre0 (default) / +pre1000 / +pre1500 / +pre2000 / +pre2048 / +pre3000, +gap0 / +gap16 (default).
// +ctx2: the order of issue #73. A starts as an ORDINARY (non-accumulating) Bufferize,
// hosts B's prefill spill, and is only then reconfigured into the accumulator; the
// pages it hosts for B survive the reconfigure. Default: A is the accumulator from the
// start and lends its sets while idle.
// Original RTL behavior, in both modes: +pre0 .. +pre2000 PASS (A keeps enough
// of its own sets); +pre2048 and +pre3000 FAIL -- B has taken all 128 of A's sets, A
// stalls after 2 input tiles, and B cannot release because its stream needs A's
// output. +pairs1024 cannot pass either way: B must hold PRE + 8192 tiles, more than
// one PMU's 1024 on-chip + 4096 off-chip frames (FATAL: OUT OF STORAGE).
// Bluesim exits 0 even on $finish(1); read the ACCUM_NEIGHBOR_PASS/FAIL line.
// ============================================================================

typedef 8 CHUNKS;
typedef 8 TILES_PER_BLOCK;
typedef 3000000 TIMEOUT_CYCLES;
typedef 20000 STALL_CYCLES;

(* synthesize *)
module mkPMUAccumNeighborHostTest(Empty);
    // ---- A (0,0): accumulator ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_a  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_a <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_a <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_a <- mkReg(tagged Invalid);
    // ---- B (1,0): barrier ----
    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_b  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_b <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out_b <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id_b <- mkReg(tagged Invalid);

    Vector#(4, Bool) flags_a = unpack(4'b1000); // E(3) only
    Vector#(4, Bool) flags_b = unpack(4'b0100); // W(2) only

    let pmu_a <- mkMemoryUnit(in_a, out_a, id_a, 0, 0, 0, flags_a);
    let pmu_b <- mkMemoryUnit(in_b, out_b, id_b, 1, 0, 0, flags_b);

    // B(1,0).W <-> A(0,0).E neighbour protocol
    mkConnection(pmu_b.pmu_out_req_space[2], pmu_a.pmu_in_req_space[3]);
    mkConnection(pmu_a.pmu_out_req_space[3], pmu_b.pmu_in_req_space[2]);
    mkConnection(pmu_b.pmu_out_rsp_space[2], pmu_a.pmu_in_rsp_space[3]);
    mkConnection(pmu_a.pmu_out_rsp_space[3], pmu_b.pmu_in_rsp_space[2]);
    mkConnection(pmu_b.pmu_out_dealloc[2],   pmu_a.pmu_in_dealloc[3]);
    mkConnection(pmu_a.pmu_out_dealloc[3],   pmu_b.pmu_in_dealloc[2]);
    mkConnection(pmu_b.pmu_out_upd[2],       pmu_a.pmu_in_upd[3]);
    mkConnection(pmu_a.pmu_out_upd[3],       pmu_b.pmu_in_upd[2]);
    mkConnection(pmu_b.pmu_out_req_data[2],  pmu_a.pmu_in_req_data[3]);
    mkConnection(pmu_b.pmu_out_accum_ack[2],  pmu_a.pmu_in_accum_ack[3]);
    mkConnection(pmu_a.pmu_out_req_data[3],  pmu_b.pmu_in_req_data[2]);
    mkConnection(pmu_a.pmu_out_accum_ack[3],  pmu_b.pmu_in_accum_ack[2]);

    // PMU NoC (target_x bit 0 selects the destination)
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(2, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));
    mkConnection(toGet(noc_dst[0]), pmu_a.pmu_noc_in);
    mkConnection(toGet(noc_dst[1]), pmu_b.pmu_noc_in);
    rule noc_src_a; let m <- pmu_a.pmu_noc_out.get; noc_bus.enq(m); endrule
    rule noc_src_b; let m <- pmu_b.pmu_noc_out.get; noc_bus.enq(m); endrule
    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(1) idx = pack(msg.hdr.target_x)[0];
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
        end
    endrule

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    Reg#(Bool) throttle_credits <- mkReg(False);
    rule grant_credits;
        Bool grant = !throttle_credits || cycle_ctr % 16 == 0;
        pmu_a.offchip_read_credit_grant(grant && pmu_a.offchip_read_credit_wanted);
        pmu_a.offchip_write_credit_grant(grant && pmu_a.offchip_write_credit_wanted);
        pmu_b.offchip_read_credit_grant(grant && pmu_b.offchip_read_credit_wanted);
        pmu_b.offchip_write_credit_grant(grant && pmu_b.offchip_write_credit_wanted);
    endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    // g143 (miniqwen-16head routed2, site (5,2)), verbatim.
    ReconfigurableMemoryUnitConfig acc_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 8,
        passthrough: False, rank: 2,
        data_input_idx: 1, token_input_idx: 0, token_output_idx: 1, data_output_idx: 0,
        storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False
    };
    // A's first context in +ctx2 mode: the same ports as acc_cfg, but no accumulation.
    ReconfigurableMemoryUnitConfig plain_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False, rank: 2,
        data_input_idx: 1, token_input_idx: 0, token_output_idx: 1, data_output_idx: 0,
        storage_limit: 10, evict_priority: tagged Valid 4, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };
    // g272 (site (6,1)), verbatim.
    ReconfigurableMemoryUnitConfig hold_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False, rank: 15,
        data_input_idx: 1, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
        storage_limit: 65535, evict_priority: tagged Valid 15, accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 15, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage tile_msg(UInt#(32) v, StopToken st, TileSt et);
        return ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(v)), st, et), id: gid };
    endfunction

    Reg#(UInt#(32)) pairs <- mkReg(256);
    Reg#(UInt#(32)) pre   <- mkReg(0);
    Reg#(UInt#(32)) gap   <- mkReg(16);
    Reg#(Bool) ctx2 <- mkReg(False);

    // Token self-loops (g143 143->143:in0, g272 272->272:in0).
    Reg#(UInt#(32)) a_tokens <- mkReg(0);
    rule loop_a (out_a[1].notEmpty);
        out_a[1].deq; in_a[0].enq(out_a[1].first); a_tokens <= a_tokens + 1;
    endrule
    rule loop_b (out_b[0].notEmpty);
        out_b[0].deq; in_b[0].enq(out_b[0].first);
    endrule

    // Check address traversal with distinct inputs, including per-lane wrap.
    function Tile expectedAccum(UInt#(32) output_index);
        UInt#(32) group_index = output_index / 8;
        UInt#(32) frame_index = output_index % 8;
        Tile expected = 0;
        for (Integer k = 0; k < 8; k = k + 1)
            expected = add_tile(expected, extend(pack(group_index * 64 + fromInteger(k * 8) + frame_index)));
        return expected;
    endfunction
    Reg#(UInt#(32)) errors_a <- mkReg(0);
    Reg#(UInt#(32)) errors_b <- mkReg(0);
    Reg#(UInt#(32)) ends_a <- mkReg(0);
    Reg#(UInt#(32)) ends_b <- mkReg(0);

    // A's data output -> B's data input, after the prefill.
    Reg#(Bool) prefill_done <- mkReg(False);
    Reg#(UInt#(32)) a_out <- mkReg(0);
    Reg#(Bool) a_ended <- mkReg(False);
    rule forward_a (prefill_done && out_a[0].notEmpty);
        out_a[0].deq;
        ChannelMessage cm = unpack(out_a[0].first);
        in_b[1].enq(out_a[0].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile) begin
            StopToken expected_st = a_out + 1 == pairs * 8 ? 4 : (a_out % 8 == 7 ? 2 : 0);
            if (tile != expectedAccum(a_out) || st != expected_st || tst != 0) begin
                $display("ACCUM_NEIGHBOR_MISMATCH A index=%0d st=%0d expected_st=%0d tst=%0d", a_out, st, expected_st, tst);
                errors_a <= errors_a + 1;
            end
            a_out <= a_out + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            a_ended <= True;
            ends_a <= ends_a + 1;
        end
    endrule

    // B's data output -> sink.
    Reg#(UInt#(32)) b_out <- mkReg(0);
    Reg#(Bool) b_ended <- mkReg(False);
    Reg#(UInt#(32)) last_progress <- mkReg(0);
    rule drain_b (out_b[1].notEmpty);
        out_b[1].deq;
        ChannelMessage cm = unpack(out_b[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile) begin
            UInt#(32) index = b_out - pre;
            Tile expected_tile = b_out < pre ? extend(pack(100000 + b_out)) : expectedAccum(index);
            StopToken expected_st = b_out < pre ? 0
                : (index + 1 == pairs * 8 ? 4 : (index % 8 == 7 ? 2 : 0));
            if (tile != expected_tile || st != expected_st || tst != 0) begin
                $display("ACCUM_NEIGHBOR_MISMATCH B index=%0d st=%0d expected_st=%0d tst=%0d", b_out, st, expected_st, tst);
                errors_b <= errors_b + 1;
            end
            b_out <= b_out + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            b_ended <= True;
            ends_b <= ends_b + 1;
        end
    endrule
    rule drain_noc_a (nb_out_a.notEmpty); nb_out_a.deq; endrule
    rule drain_noc_b (nb_out_b.notEmpty); nb_out_b.deq; endrule

    // A's input generator with g143's stop tokens.
    Reg#(UInt#(32)) a_in <- mkReg(0);      // tiles accepted into A's input FIFO
    Reg#(UInt#(32)) gap_ctr <- mkReg(0);
    Reg#(Bool) a_gen_on <- mkReg(False);
    Reg#(Bool) a_gen_done <- mkReg(False);
    UInt#(32) per_pair = fromInteger(valueOf(CHUNKS) * valueOf(TILES_PER_BLOCK));
    rule gen_a (a_gen_on && !a_gen_done);
        if (gap_ctr != 0) gap_ctr <= gap_ctr - 1;
        else begin
            UInt#(32) p = a_in / per_pair;
            UInt#(32) r = a_in % per_pair;
            UInt#(32) chunk = r / fromInteger(valueOf(TILES_PER_BLOCK));
            UInt#(32) t = r % fromInteger(valueOf(TILES_PER_BLOCK));
            Bool last_tile = t + 1 == fromInteger(valueOf(TILES_PER_BLOCK));
            Bool last_chunk = chunk + 1 == fromInteger(valueOf(CHUNKS));
            StopToken st = !last_tile ? 0 : (!last_chunk ? 2 : (p + 1 == pairs ? 5 : 3));
            TileSt et = (last_tile && last_chunk) ? 1 : 0;
            in_a[1].enq(pack(tile_msg(a_in, st, et)));
            a_in <= a_in + 1;
            last_progress <= cycle_ctr;
            gap_ctr <= gap;
            if (a_in + 1 == pairs * per_pair) a_gen_done <= True;
        end
    endrule

    Reg#(UInt#(32)) i <- mkReg(0);
    Reg#(UInt#(32)) prev_a_in <- mkReg(0);
    Reg#(UInt#(32)) stall_ctr <- mkReg(0);
    Reg#(Bool) stalled <- mkReg(False);

    rule report (cycle_ctr % 8192 == 0 && cycle_ctr != 0);
        $display("[cycle %0d] A in=%0d/%0d  A out=%0d  A tokens=%0d  B out=%0d", cycle_ctr, a_in,
                 pairs * per_pair, a_out, a_tokens, b_out);
    endrule

    rule watch_stall (a_gen_on && !a_gen_done && !stalled);
        if (a_in != prev_a_in) begin prev_a_in <= a_in; stall_ctr <= 0; end
        else if (stall_ctr == fromInteger(valueOf(STALL_CYCLES))) stalled <= True;
        else stall_ctr <= stall_ctr + 1;
    endrule

    rule timeout (cycle_ctr == fromInteger(valueOf(TIMEOUT_CYCLES)));
        $display("ACCUM_NEIGHBOR_FAIL: global timeout");
        $finish(1);
    endrule

    mkAutoFSM(seq
        action
            let p64 <- $test$plusargs("pairs64");     let p1024 <- $test$plusargs("pairs1024");
            let r1000 <- $test$plusargs("pre1000");   let r1500 <- $test$plusargs("pre1500");
            let r2000 <- $test$plusargs("pre2000");   let r2048 <- $test$plusargs("pre2048");
            let r3000 <- $test$plusargs("pre3000");   let g0 <- $test$plusargs("gap0");
            let c2 <- $test$plusargs("ctx2");
            let credits <- $test$plusargs("credits");
            throttle_credits <= credits;
            ctx2 <= c2;
            pairs <= p64 ? 64 : p1024 ? 1024 : 256;
            pre <= r1000 ? 1000 : r1500 ? 1500 : r2000 ? 2000 : r2048 ? 2048 : r3000 ? 3000 : 0;
            if (g0) gap <= 0;
        endaction
        $display("\n===== PMU accumulator hosting neighbour spill =====");
        $display("pairs=%0d (A input %0d tiles, output %0d), prefill into B=%0d, input gap=%0d, on-chip/PMU=%0d tiles, A %s",
                 pairs, pairs * per_pair, pairs * fromInteger(valueOf(TILES_PER_BLOCK)), pre, gap,
                 valueOf(SETS) * valueOf(FRAMES_PER_SET),
                 ctx2 ? "plain Bufferize first, accumulator after the prefill (+ctx2)" : "accumulator from the start");
        action id_a <= tagged Valid gid; pmu_a.set_new_config(tagged Valid (ctx2 ? plain_cfg : acc_cfg)); endaction
        action id_b <= tagged Valid gid; pmu_b.set_new_config(tagged Valid hold_cfg); endaction
        i <= 0;
        while (i < pre) action in_b[1].enq(pack(tile_msg(100000 + i, 0, 0))); i <= i + 1; endaction
        // give B time to finish spilling the prefill into A
        i <= 0;
        while (i < (pre > 0 ? 20000 : 0)) i <= i + 1;
        $display("[cycle %0d] prefill of %0d tiles into B done", cycle_ctr, pre);
        if (ctx2) action
            pmu_a.set_new_config(tagged Valid acc_cfg);
            $display("[cycle %0d] A reconfigured: plain Bufferize -> accumulator", cycle_ctr);
        endaction
        action prefill_done <= True; a_gen_on <= True; endaction
        await(a_gen_done || stalled);
        if (!stalled) seq
            in_a[1].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
            await(a_ended || stalled || cycle_ctr > fromInteger(valueOf(TIMEOUT_CYCLES)));
            await((b_ended && b_out == pre + pairs * fromInteger(valueOf(TILES_PER_BLOCK)))
                  || cycle_ctr > fromInteger(valueOf(TIMEOUT_CYCLES)));
        endseq
        delay(32);
        action
            UInt#(32) expect_b = pre + pairs * fromInteger(valueOf(TILES_PER_BLOCK));
            $display("\n===== RESULTS (cycle %0d) =====", cycle_ctr);
            $display("A input accepted: %0d / %0d (pair %0d, tile %0d of 64)", a_in, pairs * per_pair,
                     a_in / per_pair, a_in % per_pair);
            $display("A outputs: %0d / %0d, A tokens: %0d", a_out, pairs * fromInteger(valueOf(TILES_PER_BLOCK)), a_tokens);
            $display("B outputs: %0d / %0d, B end: %0d", b_out, expect_b, b_ended);
            if (!stalled && b_ended && b_out == expect_b && a_out == pairs * 8
                && errors_a == 0 && errors_b == 0 && ends_a == 1 && ends_b == 1) begin
                $display("ACCUM_NEIGHBOR_PASS");
                $finish(0);
            end else begin
                $display("ACCUM_NEIGHBOR_FAIL: %s", stalled ? "A stopped accepting input (stall)" : "incomplete output");
                $finish(1);
            end
        endaction
    endseq);
endmodule
