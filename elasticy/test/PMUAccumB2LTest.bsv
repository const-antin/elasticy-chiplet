import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import ConfigReg::*;
import RegFile::*;
import CommitIfc::*;
import Deparallelize::*;

// ============================================================================
// Accumulate + Blocked-to-Linear (PmuThenScatter) unit test.
//
// Reference (hwsim-df/buffer.rs, PmuThenScatter): for accumulate + B2L the
// PMU ACCUMULATES FIRST (reduces the outer reduce axis), THEN the blocked-to-
// linear scatter reblocks the reduced result. Because the reduce axis sits
// ABOVE the matrix, accumulation collapses it (decrement) and the data tiles
// are summed -- but the *output index / stop-token / end-token structure is
// exactly that of a plain B2L read of a single matrix*. Only the DATA values
// change (they are the element-wise sum of the K reduced copies).
//
// So this test:
//   * Feeds K=2 copies of a 4x4 matrix in BLOCKED order (sub-blocks 2x2).
//     Both copies carry the same per-position logical value bf16(logical_idx),
//     so the reduced result at logical_idx is bf16(2*logical_idx) -- a clean,
//     position-specific, exactly-representable value.
//   * The outer (reduce) axis is encoded as the top stop-token level:
//       copy 0 (not last in reduce): final tile st = 4 (matrix close)
//       copy 1 (last in reduce):     final tile st = 5 (matrix + reduce close)
//     accum_rank = 5 -> fill on copy 0, drain on copy 1.
//   * The stream end token (et=1) rides on copy 1's final tile only.
//
// Expected output (after accum reduce, B2L scatter): row-major 0..15, with
//   data  = bf16(2*i)             (verifies accumulation AND reblock placement)
//   st    = 1 at row end, 2 at matrix end   (pure B2L structure)
//   et    = 1 on the very last emitted tile (verifies end-token propagation)
//
// Two modules:
//   mkPMUAccumB2LTest        -- no repeat (16 outputs)
//   mkPMUAccumB2LRepeatTest  -- repeat the reduced matrix 2x (32 outputs)
//                               (verifies repeat still works on the reduced
//                                data, including dealloc only on last repeat)
// ============================================================================

// bf16 (FloatingPoint#(8,7)) bit pattern for a small non-negative integer.
// Only the values used by this test are enumerated; all are exactly
// representable so add_tile (bf16 add) produces the exact integer sum.
function Bit#(16) bf16_of_int(Integer n);
    Bit#(16) r;
    case (n)
        0:  r = 16'h0000;
        1:  r = 16'h3F80;
        2:  r = 16'h4000;
        3:  r = 16'h4040;
        4:  r = 16'h4080;
        5:  r = 16'h40A0;
        6:  r = 16'h40C0;
        7:  r = 16'h40E0;
        8:  r = 16'h4100;
        9:  r = 16'h4110;
        10: r = 16'h4120;
        11: r = 16'h4130;
        12: r = 16'h4140;
        13: r = 16'h4150;
        14: r = 16'h4160;
        15: r = 16'h4170;
        16: r = 16'h4180;
        17: r = 16'h4188;
        18: r = 16'h4190;
        19: r = 16'h4198;
        20: r = 16'h41A0;
        21: r = 16'h41A8;
        22: r = 16'h41B0;
        23: r = 16'h41B8;
        24: r = 16'h41C0;
        26: r = 16'h41D0;
        28: r = 16'h41E0;
        30: r = 16'h41F0;
        32: r = 16'h4200;
        34: r = 16'h4208;
        36: r = 16'h4210;
        38: r = 16'h4218;
        40: r = 16'h4220;
        42: r = 16'h4228;
        44: r = 16'h4230;
        46: r = 16'h4238;
        48: r = 16'h4240;
        52: r = 16'h4250;
        56: r = 16'h4260;
        60: r = 16'h4270;
        default: r = 16'h0000;
    endcase
    return r;
endfunction

// Elaboration-time data tiles, indexed by logical row-major index.
function Tile logical_tile_f(Integer l) = scalar_to_tile(unpack(bf16_of_int(l)));
function Tile expected_tile_f(Integer i) = scalar_to_tile(unpack(bf16_of_int(2 * i)));

// Blocked stream position -> logical (row-major) tile index, for a 4x4 matrix
// with n=2, m=2 (sub-blocks of 2x2). Mirrors PMUParallelB2LTest.
function UInt#(32) blocked_logical_idx(UInt#(32) i);
    case (i)
        0:  return 0;   1:  return 1;   2:  return 4;   3:  return 5;
        4:  return 2;   5:  return 3;   6:  return 6;   7:  return 7;
        8:  return 8;   9:  return 9;  10:  return 12;  11:  return 13;
       12:  return 10; 13:  return 11; 14:  return 14;  15:  return 15;
       default: return 0;
    endcase
endfunction

// Blocked-order stop tokens within one matrix copy (matrix close = st 4).
function StopToken blocked_st(UInt#(32) i);
    case (i)
        0:  return 0;  1:  return 1;  2:  return 0;  3:  return 2;
        4:  return 0;  5:  return 1;  6:  return 0;  7:  return 3;
        8:  return 0;  9:  return 1; 10:  return 0; 11:  return 2;
       12:  return 0; 13:  return 1; 14:  return 0; 15:  return 4;
       default: return 0;
    endcase
endfunction

// ============================================================================
// Module 1: accum + B2L, no repeat
// ============================================================================
module mkPMUAccumB2LTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // rank=2 : B2L sub-block store rank (drives parallel head capture, eff_rank=2)
    // accum_rank=5 : reduce axis sits one level above the matrix close (st=4)
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 20,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid 5,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Vector#(16, Tile) logical_tile  = genWith(logical_tile_f);
    Vector#(16, Tile) expected_tile = genWith(expected_tile_f);

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // Expected B2L output structure for a single 4x4 matrix.
    function StopToken expected_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        return (i == 15) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count];
            StopToken exp_st = expected_st(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d, exp_st,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "");

            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The stream end is its own message now, so its placement is checked
            // by end_after_tile_count rather than by a per-tile field.
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L Test (4x4, n=2, m=2, K=2 reduce) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured (rank=2, accum_rank=5, B2L n=2 m=2)", cycle_ctr);

        // Copy 0 (reduce element 0): final tile st=4 (matrix close, reduce open)
        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(gen_idx)],
                                               blocked_st(gen_idx))));
            endaction
        $display("[cc %0d] Sent copy 0 (16 tiles, fill)", cycle_ctr);

        // Copy 1 (reduce element 1, last): final tile st=5 (matrix + reduce close)
        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 15) ? 5 : blocked_st(gen_idx);
                in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(gen_idx)], st)));
            endaction
        $display("[cc %0d] Sent copy 1 (16 tiles, drain)", cycle_ctr);

        action in_fifos[0].enq(pack(end_msg)); endaction
        $display("[cc %0d] Sent standalone end token", cycle_ctr);

        while (!(tile_count >= 16 && saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 16", tile_count);
            $display("Failures:       %0d", fail_count);
            $display("End token:      saw=%0d after %0d tiles (expect 16)",
                     saw_end, end_after_tile_count);
            if (tile_count == 16 && fail_count == 0
                && saw_end && end_after_tile_count == 16)
                $display("PASSED");
            else if (!saw_end || tile_count < 16)
                $display("FAILED: timeout (got %0d tiles, saw_end=%0d)", tile_count, saw_end);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module 1b: accum + B2L with a LEVEL ABOVE THE REDUCE AXIS (outer dim).
//
// Regression for the tiny_linear deadlock: when an accumulator's input carries
// stop-token levels ABOVE the reduce axis, those outer levels must survive onto
// the reduced B2L output so a DOWNSTREAM reducer can find its drain terminator.
// Previously the parallel accum+B2L read pinned the matrix close to the B2L
// positional max (st=2) and dropped every outer level -> the next-stage
// accumulator (config_12) never saw st>=3 and filled forever (deadlock).
//
// Contract (buffer.rs accum_ingest): an accumulator collapses exactly the
// reduce level and passes everything above through (out_st = in_st - 1 at the
// drain trigger). So with the reduce axis at st=5 and an outer "matrix group"
// level at st=6:
//   * reduce group 0 closes at input st=5 -> reduced matrix terminator st=2
//   * reduce group 1 closes at input st=6 (outer close) -> terminator st=3
//
// Four copies (two reduce groups of K=2). Each output matrix = element-wise sum
// of its two copies (= bf16(2*i)). This also exercises the multi-drain path
// (two reduce groups back-to-back) for parallel accum + B2L.
// ============================================================================
module mkPMUAccumB2L_outerTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // accum_rank=5 : reduce axis one above the per-copy matrix close (st=4).
    // Inputs additionally carry an outer level (st=6) on the LAST reduce group.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 30,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid 5,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Vector#(16, Tile) logical_tile  = genWith(logical_tile_f);
    Vector#(16, Tile) expected_tile = genWith(expected_tile_f);

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // 32 outputs: two reduced matrices. Within each, pure B2L (st=1 row end).
    // Matrix 0 closes at st=2 (interior reduce group); matrix 1 closes at st=3
    // (the outer level above the reduce axis survives). et=1 only on the last.
    function StopToken expected_st(UInt#(32) j);
        UInt#(32) i = j % 16;
        UInt#(32) col = i % 4;
        StopToken matrix_close = (j >= 16) ? 3 : 2;
        return (i == 15) ? matrix_close : ((col == 3) ? 1 : 0);
    endfunction
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count % 16];
            StopToken exp_st = expected_st(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d, exp_st,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "");

            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The stream end is its own message now, so its placement is checked
            // by end_after_tile_count rather than by a per-tile field.
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    // Send one 16-tile copy in blocked order. matrix_st overrides the final
    // tile's stop token (the per-copy / reduce / outer terminator). The stream
    // end is a separate message, sent once after the last copy.
    function Stmt send_copy(StopToken matrix_st) =
        seq
            for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
                action
                    StopToken st = (gen_idx == 15) ? matrix_st : blocked_st(gen_idx);
                    in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(gen_idx)], st)));
                endaction
        endseq;

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L Outer-Level Test (4x4, n=2, m=2, 2 reduce groups) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured (rank=2, accum_rank=5, outer level at st=6)", cycle_ctr);

        // Reduce group 0: copy 0 (matrix close st=4, fill) + copy 1 (st=5 reduce)
        send_copy(4);
        send_copy(5);
        $display("[cc %0d] Sent reduce group 0 (closes at st=5 -> matrix st=2)", cycle_ctr);

        // Reduce group 1: copy 2 (st=4 fill) + copy 3 (st=6 reduce + outer)
        send_copy(4);
        send_copy(6);
        $display("[cc %0d] Sent reduce group 1 (closes at st=6 outer -> matrix st=3)", cycle_ctr);

        action in_fifos[0].enq(pack(end_msg)); endaction

        while (!(tile_count >= 32 && saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 32", tile_count);
            $display("Failures:       %0d", fail_count);
            $display("End token:      saw=%0d after %0d tiles (expect 32)",
                     saw_end, end_after_tile_count);
            if (tile_count == 32 && fail_count == 0
                && saw_end && end_after_tile_count == 32)
                $display("PASSED");
            else if (!saw_end || tile_count < 32)
                $display("FAILED: timeout (got %0d tiles, saw_end=%0d)", tile_count, saw_end);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module 1c: accum + B2L, MULTI-MATRIX under OUTPUT BACKPRESSURE (config_10 repro)
//
// In tiny_linear, config_10 (accum + B2L, n=4 m=2 shape) produces ONE 16-tile
// matrix and then wedges right at the matrix-1 -> matrix-2 boundary. The earlier
// unit tests all passed because their output drain fires EVERY cycle: the B2L
// read keeps pace with the reduce drains, so the two phases never overlap across
// a matrix boundary. The real pipeline backpressures config_10's output (config_12
// is slow), so config_10's read lags ~170 cycles behind its drains, and the
// cross-matrix handoff corrupts.
//
// This test recreates that condition: feed THREE reduce groups (-> 3 output
// matrices) using config_10's exact parallel shape (n=4, m=2, cols_per_chunk=1),
// but THROTTLE the output drain to one tile every 8 cycles. That forces the read
// to lag behind the drains and exercises the matrix->matrix transition under
// sustained backpressure -- the path that deadlocks in the full system.
//
// Reduce groups (K=2 each, accum_rank=5):
//   group 0: copy st=4 (fill) + copy st=5 (reduce)        -> matrix 0, st=2 close
//   group 1: copy st=4 (fill) + copy st=5 (reduce)        -> matrix 1, st=2 close
//   group 2: copy st=4 (fill) + copy st=6 (outer, et=1)   -> matrix 2, st=3 close
// 48 outputs total. Each output matrix = bf16(2*i) elementwise.
// ============================================================================
module mkPMUAccumB2L_throttledTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // config_10's parallel shape: n=4 column chunks of 1 col, m=2 row groups of 2.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 40,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid 5,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 4,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 1,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Vector#(16, Tile) logical_tile  = genWith(logical_tile_f);
    Vector#(48, Tile) expected_tile = genWith(expected_tile_f);

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // 48 outputs (3 matrices). Within each: st=1 at row end. Matrix close: st=2
    // for the first two reduce groups, st=3 for the last (outer level survives).
    function StopToken thr_expected_st(UInt#(32) j);
        UInt#(32) i = j % 16;
        UInt#(32) col = i % 4;
        StopToken matrix_close = (j >= 32) ? 3 : 2;
        return (i == 15) ? matrix_close : ((col == 3) ? 1 : 0);
    endfunction
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    // THROTTLE: only let the output drain once every 8 cycles. This is the whole
    // point of the test -- it backpressures the B2L read so it lags the drains.
    rule drain_data (out_fifos[1].notEmpty && !done && (cycle_ctr % 8 == 0));
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count % 16];
            StopToken exp_st = thr_expected_st(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d, exp_st,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "");

            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The stream end is its own message now, so its placement is checked
            // by end_after_tile_count rather than by a per-tile field.
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    // Send one 16-tile copy (n=4 blocked order). matrix_st overrides the final
    // tile's terminator. The stream end is a separate message, sent once at the end.
    function Stmt send_copy(StopToken matrix_st) =
        seq
            for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
                action
                    StopToken st = (gen_idx == 15) ? matrix_st : blk_n4_st(gen_idx);
                    in_fifos[0].enq(pack(make_tile(logical_tile[blk_n4_logical_idx(gen_idx)], st)));
                endaction
        endseq;

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L THROTTLED Multi-Matrix Test (n=4, m=2, 3 matrices) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured (accum_rank=5, B2L n=4 m=2, output throttled 1/8cyc)", cycle_ctr);

        send_copy(4); send_copy(5);   // matrix 0 -> st=2
        send_copy(4); send_copy(5);   // matrix 1 -> st=2
        send_copy(4); send_copy(6);   // matrix 2 -> st=3
        $display("[cc %0d] Sent 3 reduce groups (6 copies)", cycle_ctr);

        action in_fifos[0].enq(pack(end_msg)); endaction

        while (!(tile_count >= 48 && saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 48", tile_count);
            $display("Failures:       %0d", fail_count);
            $display("End token:      saw=%0d after %0d tiles (expect 48)",
                     saw_end, end_after_tile_count);
            if (tile_count == 48 && fail_count == 0
                && saw_end && end_after_tile_count == 48)
                $display("PASSED");
            else if (!saw_end || tile_count < 48)
                $display("FAILED: timeout (got %0d tiles, saw_end=%0d)", tile_count, saw_end);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module 1d: FAITHFUL config_10 repro -- accum_rank=3, PER-SUB-BLOCK K-interleave,
//            multi-level reduce-close, MULTIPLE matrices, THROTTLED output.
//
// The 1c throttled test passed because it (a) used accum_rank=5 and (b) reduced
// whole-matrix-by-whole-matrix (all of copy0, then all of copy1). The REAL
// config_10 (tiny_linear9.txt) does something different and that is where it
// wedges:
//   * accum_rank=3 (reduce axis one above the B2L matrix close st=2)
//   * reduces PER SUB-BLOCK with the two K-copies ADJACENT:
//         fill set0(k0) -> RMW/drain set0(k1) -> fill set1(k0) -> drain set1(k1) ...
//     i.e. 8 fill+drain pairs per output matrix, not one big fill then one drain.
//   * the per-sub-block reduce-close stop token VARIES: observed drain-REQ st
//     pattern [3,4,4,5] per m-group (sub-block that also closes a higher axis
//     carries a higher terminator).
//
// Observed in the system (matrix 1, 8 sub-blocks):
//   set: 0   1   2   3   4   5   6   7
//   in : 3   4   4   5   3   4   4   5   (drain-REQ st = k1 sub-block close)
//
// Each sub-block is 2 tiles (rows_per_mgroup=2 x cols_per_chunk=1). Per copy:
//   tile0 st=1 (intra sub-block), tile1 st=<close>.
//   k0 (fill, not reduce-last): close = 2 (matrix level)
//   k1 (drain, reduce-last):    close = pattern[set]
//
// This test sends TWO such matrices back-to-back and throttles the output to
// 1 tile / 8 cycles so the B2L read lags the drains -- exactly the condition
// under which config_10 wedges at the matrix-1 -> matrix-2 boundary.
//
// Success = 32 output tiles (2 matrices) with correct reduced data + final et.
// (Output stop-token shape under this multi-level input is not asserted here;
// the point of this test is to catch the cross-matrix WEDGE.)
// ============================================================================
module mkPMUAccumB2L_subblkThrottledTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // EXACT config_10 config (accum_rank=3, n=4 m=2 cols_per_chunk=1 B2L).
    // config_10 routes token_out -> token_in (same port, count=0 => no internal
    // self-loop). We replicate that external loopback in the harness (port 2).
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 2,
        token_output_idx: 2,
        data_output_idx: 1,
        storage_limit: 510,
        evict_priority: tagged Valid 5,
        accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 4,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 1,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Vector#(16, Tile) logical_tile  = genWith(logical_tile_f);
    Vector#(16, Tile) expected_tile = genWith(expected_tile_f);

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // observed per-sub-block reduce-close (drain-REQ) st pattern.
    function StopToken subblk_drain_st(UInt#(32) s);
        case (s % 4)
            0: return 3;
            1: return 4;
            2: return 4;
            default: return 5;   // s%4 == 3
        endcase
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) sb        <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    // THROTTLE output to 1 tile / 8 cycles (recreates config_12 backpressure).
    rule drain_data (out_fifos[1].notEmpty && !done && (cycle_ctr % 8 == 0));
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count % 16];
            Bool d_bad  = (tile_data != exp_d);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h)%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d,
                     d_bad  ? " DATA_MISMATCH" : "");

            if (d_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    // External token loopback (port 2): replicate config_10's token_out -> token_in
    // routing (count=0 => no internal self-loop; read driven by refs coming back).
    // A 1-cycle buffer stage breaks the combinational cycle that would otherwise
    // form because the RMU handles token_out and token_in on the SAME port in one
    // rule (config_10 sets token_in_idx == token_out_idx). The real interconnect
    // provides this latency.
    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;
    // The parallel accum read is driven by ONE trigger token per matrix, which is
    // also the only token_out the PMU emits. The stream's end arrives on this port
    // as its own Tag_EndToken message once the read side's conduit closes -- the
    // RMU sets rg_ref_end_token_acked off it and the PMC reports done only when
    // BOTH the data and ref end tokens are seen. Require it for PASS; without it
    // the full system wedges even though all 32 data tiles arrive.
    Reg#(Bool) saw_ref_et <- mkReg(False);
    rule loop_capture (out_fifos[2].notEmpty && loop_buf.notFull);
        out_fifos[2].deq;
        ChannelMessage tcm = unpack(out_fifos[2].first);
        if (tcm.body matches tagged Tag_Data {.*, .*, .tet, .*} &&& tet == 1)
            saw_ref_et <= True;
        loop_buf.enq(out_fifos[2].first);
    endrule
    rule loop_deliver (loop_buf.notEmpty && in_fifos[2].notFull);
        loop_buf.deq;
        in_fifos[2].enq(loop_buf.first);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    // Send one copy (2 tiles) of sub-block s. close_st = stop token on the
    // sub-block's 2nd tile. The stream end is a separate message, sent once
    // after the last matrix.
    function Stmt send_subblk_copy(UInt#(32) s, StopToken close_st) =
        seq
            action
                in_fifos[0].enq(pack(make_tile(
                    logical_tile[blk_n4_logical_idx(2*s)], 1)));
            endaction
            action
                in_fifos[0].enq(pack(make_tile(
                    logical_tile[blk_n4_logical_idx(2*s + 1)], close_st)));
            endaction
        endseq;

    // One matrix = 8 sub-blocks, each fill(k0 close=2) then drain(k1 close=pattern).
    function Stmt send_matrix() =
        seq
            for (sb <= 0; sb < 8; sb <= sb + 1)
                seq
                    send_subblk_copy(sb, 2);                       // k0 fill
                    send_subblk_copy(sb, subblk_drain_st(sb));     // k1 drain
                endseq
        endseq;

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L config_10 FAITHFUL repro (accum_rank=3, per-subblk, 2 matrices, throttled) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        send_matrix();
        $display("[cc %0d] Sent matrix 0", cycle_ctr);
        send_matrix();
        $display("[cc %0d] Sent matrix 1", cycle_ctr);

        action in_fifos[0].enq(pack(end_msg)); endaction

        // Allow a few extra cycles after the last data tile for the token port's
        // own standalone end token to loop back.
        while ((tile_count < 32 || !saw_ref_et || !saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 32", tile_count);
            $display("Data failures: %0d", fail_count);
            $display("End token on data_out: saw=%0d after %0d tiles (expect 32)",
                     saw_end, end_after_tile_count);
            $display("End token seen on token_out: %0d", saw_ref_et);
            if (tile_count == 32 && fail_count == 0 && saw_ref_et
                && saw_end && end_after_tile_count == 32)
                $display("PASSED");
            else if (tile_count < 32)
                $display("FAILED: WEDGE/timeout (got %0d tiles) -- reproduced the deadlock", tile_count);
            else if (!saw_ref_et)
                $display("FAILED: data complete but NO end token on token_out -- PMU would wedge the PMC");
            else if (!saw_end)
                $display("FAILED: data complete but NO end token on data_out");
            else
                $display("FAILED: %0d data mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d -- WEDGE reproduced", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module 2: accum + B2L + repeat (matrix-level repeat of the reduced result)
// ============================================================================
module mkPMUAccumB2LRepeatTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Repeat the reduced matrix twice. The B2L matrix close is st=2, so
    // repeat at rank=2 replays the whole reduced matrix. promotes=False keeps
    // stop tokens stable across repeats; only the final repeat carries et=1.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 20,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid 5,
        repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Vector#(16, Tile) logical_tile  = genWith(logical_tile_f);
    Vector#(16, Tile) expected_tile = genWith(expected_tile_f);

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // 32 outputs: matrix emitted twice. Within each repeat the structure is
    // pure B2L (st=1 row end, st=2 matrix end). et=1 only on the final tile.
    function StopToken expected_st(UInt#(32) j);
        UInt#(32) i = j % 16;
        UInt#(32) col = i % 4;
        return (i == 15) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count % 16];
            StopToken exp_st = expected_st(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d, exp_st,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "");

            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The stream end is its own message now, so its placement is checked
            // by end_after_tile_count rather than by a per-tile field.
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L + Repeat Test (4x4, n=2, m=2, K=2, repeat 2x) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured (rank=2, accum_rank=5, repeat=2 rank=2, B2L)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(gen_idx)],
                                               blocked_st(gen_idx))));
            endaction
        $display("[cc %0d] Sent copy 0 (16 tiles, fill)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 15) ? 5 : blocked_st(gen_idx);
                in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(gen_idx)], st)));
            endaction
        $display("[cc %0d] Sent copy 1 (16 tiles, drain)", cycle_ctr);

        action in_fifos[0].enq(pack(end_msg)); endaction

        while (!(tile_count >= 32 && saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 32", tile_count);
            $display("Failures:       %0d", fail_count);
            $display("End token:      saw=%0d after %0d tiles (expect 32)",
                     saw_end, end_after_tile_count);
            if (tile_count == 32 && fail_count == 0
                && saw_end && end_after_tile_count == 32)
                $display("PASSED");
            else if (!saw_end || tile_count < 32)
                $display("FAILED: timeout (got %0d tiles, saw_end=%0d)", tile_count, saw_end);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module 3: accum + B2L with THREE m-groups (6x4, n=2, m=3).
//
// Three m-groups exceeds the 2-deep token path, so this only passes once the
// fill suppresses per-m-group tokens and the read self-advances m-groups from
// the head table. Same reduce/structure contract as module 1, scaled to 24
// tiles. Verifies data, stop tokens, and the end token.
// ============================================================================

// 6x4 blocked position -> logical (row-major) index, n=2 m=3 (sub-blocks 2x2).
function UInt#(32) blk6x4_logical_idx(UInt#(32) i);
    case (i)
        // mg0 (rows 0-1): cc0, cc1
        0:  return 0;   1:  return 1;   2:  return 4;   3:  return 5;
        4:  return 2;   5:  return 3;   6:  return 6;   7:  return 7;
        // mg1 (rows 2-3): cc0, cc1
        8:  return 8;   9:  return 9;  10:  return 12;  11:  return 13;
       12:  return 10; 13:  return 11; 14:  return 14;  15:  return 15;
        // mg2 (rows 4-5): cc0, cc1
       16:  return 16; 17:  return 17; 18:  return 20;  19:  return 21;
       20:  return 18; 21:  return 19; 22:  return 22;  23:  return 23;
       default: return 0;
    endcase
endfunction

// Blocked-order stop tokens within one 6x4 copy (matrix close = st 4).
function StopToken blk6x4_st(UInt#(32) i);
    case (i)
        0:  return 0;  1:  return 1;  2:  return 0;  3:  return 2;
        4:  return 0;  5:  return 1;  6:  return 0;  7:  return 3;
        8:  return 0;  9:  return 1; 10:  return 0; 11:  return 2;
       12:  return 0; 13:  return 1; 14:  return 0; 15:  return 3;
       16:  return 0; 17:  return 1; 18:  return 0; 19:  return 2;
       20:  return 0; 21:  return 1; 22:  return 0; 23:  return 4;
       default: return 0;
    endcase
endfunction

module mkPMUAccumB2L_m3Test(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 30,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid 5,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: 3,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Vector#(24, Tile) logical_tile  = genWith(logical_tile_f);
    Vector#(48, Tile) expected_tile = genWith(expected_tile_f);

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // 24 outputs, row-major: st=1 at each row end (col 3), st=2 at matrix end.
    function StopToken m3_expected_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        return (i == 23) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count];
            StopToken exp_st = m3_expected_st(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d, exp_st,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "");

            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The stream end is its own message now, so its placement is checked
            // by end_after_tile_count rather than by a per-tile field.
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L Test (6x4, n=2, m=3, K=2 reduce) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured (rank=2, accum_rank=5, B2L n=2 m=3)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 24; gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(logical_tile[blk6x4_logical_idx(gen_idx)],
                                               blk6x4_st(gen_idx))));
            endaction
        $display("[cc %0d] Sent copy 0 (24 tiles, fill)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 24; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 23) ? 5 : blk6x4_st(gen_idx);
                in_fifos[0].enq(pack(make_tile(logical_tile[blk6x4_logical_idx(gen_idx)], st)));
            endaction
        $display("[cc %0d] Sent copy 1 (24 tiles, drain)", cycle_ctr);

        action in_fifos[0].enq(pack(end_msg)); endaction

        while (!(tile_count >= 24 && saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 24", tile_count);
            $display("Failures:       %0d", fail_count);
            $display("End token:      saw=%0d after %0d tiles (expect 24)",
                     saw_end, end_after_tile_count);
            if (tile_count == 24 && fail_count == 0
                && saw_end && end_after_tile_count == 24)
                $display("PASSED");
            else if (!saw_end || tile_count < 24)
                $display("FAILED: timeout (got %0d tiles, saw_end=%0d)", tile_count, saw_end);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module 4: accum + B2L matching config_10's SHAPE (4x4, n=4, m=2,
// cols_per_chunk=1, rows_per_mgroup=2).
//
// This is the parallel shape the tiny_linear's GEMM-output PMUs (config_10/11)
// use: n=4 column chunks of 1 col each, m=2 row groups of 2 rows each ->
// 8 sub-blocks of 2x1 tiles, heads_per_mg = n = 4 (8 heads total). It exercises
// n=4 head capture, 2-frame-per-set RMW/drain addressing, and self-advance
// across both m-groups.
//
// Layout (blocked input order + B2L row-major output) verified against the
// golden model (read_blocked_to_linear, n=4 m=2). Accumulation uses the proven
// convention (reduce axis ABOVE the matrix): accum_rank=5, K=2 copies; copy 0
// closes at st=4 (matrix), copy 1 at st=5 (reduce), et=1 on copy 1's last tile.
//
// NOTE: config_10 itself sets accum_rank=3, which only composes with a flatter
// GEMM-emitted token structure than generate_blocked_input -- that contract is
// reconciled when config_10 is enabled and the real GEMM tokens are observed.
// ============================================================================

// 4x4 blocked position -> logical (row-major) idx, n=4 m=2 (sub-blocks 2x1).
function UInt#(32) blk_n4_logical_idx(UInt#(32) i);
    case (i)
        0:  return 0;   1:  return 4;
        2:  return 1;   3:  return 5;
        4:  return 2;   5:  return 6;
        6:  return 3;   7:  return 7;
        8:  return 8;   9:  return 12;
       10:  return 9;  11:  return 13;
       12:  return 10; 13:  return 14;
       14:  return 11; 15:  return 15;
       default: return 0;
    endcase
endfunction

// Blocked-order stop tokens within one 4x4 copy (matrix close = st 4).
function StopToken blk_n4_st(UInt#(32) i);
    case (i)
        0:  return 1;  1:  return 2;
        2:  return 1;  3:  return 2;
        4:  return 1;  5:  return 2;
        6:  return 1;  7:  return 3;
        8:  return 1;  9:  return 2;
       10:  return 1; 11:  return 2;
       12:  return 1; 13:  return 2;
       14:  return 1; 15:  return 4;
       default: return 0;
    endcase
endfunction

module mkPMUAccumB2L_n4Test(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 30,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid 5,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 4,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 1,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Vector#(16, Tile) logical_tile  = genWith(logical_tile_f);
    Vector#(32, Tile) expected_tile = genWith(expected_tile_f);

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // 16 outputs, row-major: st=1 at each row end (col 3), st=2 at matrix end.
    function StopToken n4_expected_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        return (i == 15) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count];
            StopToken exp_st = n4_expected_st(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d, exp_st,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "");

            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The stream end is its own message now, so its placement is checked
            // by end_after_tile_count rather than by a per-tile field.
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L Test (4x4, n=4, m=2, cols_per_chunk=1, K=2 reduce) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured (rank=2, accum_rank=5, B2L n=4 m=2)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(logical_tile[blk_n4_logical_idx(gen_idx)],
                                               blk_n4_st(gen_idx))));
            endaction
        $display("[cc %0d] Sent copy 0 (16 tiles, fill)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 15) ? 5 : blk_n4_st(gen_idx);
                in_fifos[0].enq(pack(make_tile(logical_tile[blk_n4_logical_idx(gen_idx)], st)));
            endaction
        $display("[cc %0d] Sent copy 1 (16 tiles, drain)", cycle_ctr);

        action in_fifos[0].enq(pack(end_msg)); endaction

        while (!(tile_count >= 16 && saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 16", tile_count);
            $display("Failures:       %0d", fail_count);
            $display("End token:      saw=%0d after %0d tiles (expect 16)",
                     saw_end, end_after_tile_count);
            if (tile_count == 16 && fail_count == 0
                && saw_end && end_after_tile_count == 16)
                $display("PASSED");
            else if (!saw_end || tile_count < 16)
                $display("FAILED: timeout (got %0d tiles, saw_end=%0d)", tile_count, saw_end);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module: TWO-STAGE accum repro  (tiny_linear config_10 -> config_12 tail)
//
// Reproduces the tiny_linear10.txt wedge at the back of the pipeline:
//   stage 1 = config_10 EXACT: parallel accum+B2L (accum_rank=3, n4 m2 cpc1,
//             per-sub-block K=2 reduce, token self-loop). Produces reduced,
//             B2L-scattered matrices in linear (row-major) order.
//   stage 2 = config_12 EXACT: NON-parallel accum (rank=2, accum_rank=3,
//             accum_reduces_t_st_level=True, token self-loop). Must REDUCE
//             ACROSS stage-1 matrices (sum element-wise) and read out ONE
//             final matrix carrying the end token.
//
// Data flow:  feeder -> stage1.in[0]
//             stage1.out[1] (data)  -> stage2.in[2]
//             stage1.out[2] (token) -> stage1.in[2]   (self-loop, 1c buffered)
//             stage2.out[0] (token) -> stage2.in[0]   (self-loop, 1c buffered)
//             stage2.out[1] (data)  -> harness "writer" (THROTTLED)
//
// We send the proven 2-matrix per-sub-block input that the single-stage subblk
// repro already drains cleanly (two 16-tile matrices, each tile = bf16(2*k)).
//
// Contract (dfsim buffer.rs, verified against the tiny_linear trace, GH #7):
//   * stage 1 (accum + B2L scatter) emits each reduced matrix in row-major
//     order, rows closing at st=1 and the matrix terminator at
//     (drain trigger st) - 3: accum collapses one level (in-1), the scatter
//     strips 3 and re-adds 1 at the block tail. Both matrices close at
//     5 - 3 = st=2 here; et rides the last tile of matrix 1.
//   * stage 2 (non-parallel accum, ar=3) sees st=2 = its sub-piece boundary
//     (npSub(3)=2): matrix 0 fills, matrix 1 RMW-sums onto it. No st>=3
//     drain trigger ever arrives; the data END TOKEN forces the drain
//     (buffer.rs force_drain_accum_on_close), emitting the summed matrix
//     with terminator st = ar = 3 and the end token.
//
// PASS  = 16 stage-2 tiles, data bf16(4*k), rows st=1, final st=3 + et.
// WEDGE = stage-1 terminator re-carries outer input levels (old code: st=4,
//         no st=2 boundary) so stage 2 passes both matrices through
//         unreduced -- or stage 2 ignores the end token and never drains.
//
// Stage-1 output (st/et) is PRINTED so we can read off the exact stop-token
// contract config_10 hands config_12.
// ============================================================================
module mkPMUAccumB2L_twoStageTest(Empty);

    // ---- stage 1 (config_10) ----
    // Input fifos are mkPipelineFIFOF to MATCH THE FABRIC
    // (Reconfigurable_PMU_3META_COMPUTE's internal_fifos): deq is scheduled
    // BEFORE enq, so the RMU's dequeue_data_tile composes conflict-free with
    // the producer's enq. A plain mkFIFOF here makes the producer rule and
    // the dequeue CONFLICT; bsc then picks the producer as more urgent and
    // the PMU double-stores every back-to-back tile (harness-only artifact).
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in1  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out1 <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in1  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out1 <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id1 <- mkReg(tagged Invalid);
    let rmu1 <- mkMemoryUnit(in1, out1, id1, 0, 0, 0, nb_in1, nb_out1, replicate(False));

    // ---- stage 2 (config_12) ----
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in2  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out2 <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in2  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out2 <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) id2 <- mkReg(tagged Invalid);
    let rmu2 <- mkMemoryUnit(in2, out2, id2, 1, 1, 0, nb_in2, nb_out2, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles_2stage; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid1 = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    GlobalPortID gid2 = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };

    // config_10 exact
    ReconfigurableMemoryUnitConfig cfg1 = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2, data_input_idx: 0, token_input_idx: 2, token_output_idx: 2, data_output_idx: 1,
        storage_limit: 510, evict_priority: tagged Valid 5, accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig { n: 4, m: 2, rows_per_mgroup: 2, cols_per_chunk: 1, mode: Blocked_To_Linear },
        accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };
    // config_12 exact. accum_rank is the IR/dfsim value (4): since the
    // npDrain/npSub unification the BSV PMU interprets accum_rank exactly
    // like dfsim accum_ingest (drain at st >= ar-1 = 3), so the old
    // "exported minus 1" value of 3 would drain one level early here.
    ReconfigurableMemoryUnitConfig cfg2 = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2, data_input_idx: 2, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
        storage_limit: 510, evict_priority: tagged Valid 4, accum_rank: tagged Valid 4,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: True, token_promotes_t_st_level: False
    };

    Vector#(16, Tile) logical_tile = genWith(logical_tile_f);
    // stage-2 expected: sum of two stage-1 matrices, tile k = bf16(4*k)
    function Tile expected4_f(Integer k) = scalar_to_tile(unpack(bf16_of_int(4 * k)));
    Vector#(16, Tile) expected4 = genWith(expected4_f);

    function ChannelMessage mk_tile(GlobalPortID g, Tile d, StopToken st, EndToken et);
        return ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0), id: g };
    endfunction

    ChannelMessage end_msg1 = ChannelMessage { body: tagged Tag_EndToken, id: gid1 };

    function StopToken subblk_drain_st(UInt#(32) s);
        case (s % 4)
            0: return 3; 1: return 4; 2: return 4; default: return 5;
        endcase
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) sb <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    // ---- stage1.data_out[1] -> stage2.data_in[2], with stop-token logging ----
    rule s1_to_s2 (out1[1].notEmpty && in2[2].notFull);
        out1[1].deq;
        ChannelMessage cm = unpack(out1[1].first);
        cm.id = gid2;
        in2[2].enq(pack(cm));
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .td)
            $display("[cc %0d]  S1->S2: data=%h st=%0d", cycle_ctr, td, st);
        else if (channel_message_inner_stream_end(cm))
            $display("[cc %0d]  S1->S2: standalone end token", cycle_ctr);
    endrule

    // ---- stage 1 token self-loop (port 2, 1c buffered) ----
    FIFOF#(ChannelMessageBits) loop1 <- mkFIFOF;
    rule l1_cap (out1[2].notEmpty && loop1.notFull); out1[2].deq; loop1.enq(out1[2].first); endrule
    rule l1_del (loop1.notEmpty && in1[2].notFull);  loop1.deq;  in1[2].enq(loop1.first);   endrule

    // ---- stage 2 token self-loop (port 0, 1c buffered) ----
    FIFOF#(ChannelMessageBits) loop2 <- mkFIFOF;
    rule l2_cap (out2[0].notEmpty && loop2.notFull); out2[0].deq; loop2.enq(out2[0].first); endrule
    rule l2_del (loop2.notEmpty && in2[0].notFull);  loop2.deq;  in2[0].enq(loop2.first);   endrule

    // ---- final "writer": THROTTLED drain of stage2.data_out[1] (1 tile / 4 cyc) ----
    rule drain_writer (out2[1].notEmpty && !done && (cycle_ctr % 4 == 0));
        out2[1].deq;
        ChannelMessage cm = unpack(out2[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .td) begin
            Tile exp_d = expected4[tile_count % 16];
            // Rows close at st=1; the forced (end-token) drain terminator is
            // st = ar = 3 (dfsim force_drain_accum_on_close).
            StopToken exp_st = (tile_count == 15) ? 3
                             : ((tile_count % 4 == 3) ? 1 : 0);
            Bool d_bad  = (td != exp_d);
            Bool st_bad = (st != exp_st);
            $display("[cc %0d] WRITER[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, td, st, exp_d, exp_st,
                     d_bad ? " DATA_MISMATCH" : "", st_bad ? " ST_MISMATCH" : "");
            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] WRITER: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    // drain GetPut side-channels + noc for BOTH stages
    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule d1_rqs; let _ <- rmu1.pmu_out_req_space[dd].get(); endrule
        rule d1_rss; let _ <- rmu1.pmu_out_rsp_space[dd].get(); endrule
        rule d1_dea; let _ <- rmu1.pmu_out_dealloc[dd].get();   endrule
        rule d1_upd; let _ <- rmu1.pmu_out_upd[dd].get();       endrule
        rule d1_rqd; let _ <- rmu1.pmu_out_req_data[dd].get();  endrule
        rule d2_rqs; let _ <- rmu2.pmu_out_req_space[dd].get(); endrule
        rule d2_rss; let _ <- rmu2.pmu_out_rsp_space[dd].get(); endrule
        rule d2_dea; let _ <- rmu2.pmu_out_dealloc[dd].get();   endrule
        rule d2_upd; let _ <- rmu2.pmu_out_upd[dd].get();       endrule
        rule d2_rqd; let _ <- rmu2.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc1 (nb_out1.notEmpty); nb_out1.deq; endrule
    rule drain_noc2 (nb_out2.notEmpty); nb_out2.deq; endrule

    // feed one K-copy (2 tiles) of sub-block s into stage 1
    function Stmt send_subblk_copy(UInt#(32) s, StopToken close_st) =
        seq
            action in1[0].enq(pack(mk_tile(gid1, logical_tile[blk_n4_logical_idx(2*s)],     1))); endaction
            action in1[0].enq(pack(mk_tile(gid1, logical_tile[blk_n4_logical_idx(2*s + 1)], close_st))); endaction
        endseq;

    function Stmt send_matrix() =
        seq
            for (sb <= 0; sb < 8; sb <= sb + 1)
                seq
                    send_subblk_copy(sb, 2);                       // k0 fill
                    send_subblk_copy(sb, subblk_drain_st(sb));     // k1 drain
                endseq
        endseq;

    mkAutoFSM(seq
        $display("\n===== TWO-STAGE accum repro: config_10 -> config_12 (tiny_linear tail) =====");
        action
            id1 <= tagged Valid gid1; rmu1.set_new_config(tagged Valid cfg1);
            id2 <= tagged Valid gid2; rmu2.set_new_config(tagged Valid cfg2);
        endaction
        $display("[cc %0d] Both stages configured", cycle_ctr);

        send_matrix();
        $display("[cc %0d] Sent stage-1 input matrix 0", cycle_ctr);
        send_matrix();
        $display("[cc %0d] Sent stage-1 input matrix 1", cycle_ctr);

        // Stage 2's terminator only arrives via the forced drain, so the end
        // token has to traverse stage 1 and reach stage 2's data input.
        action in1[0].enq(pack(end_msg1)); endaction
        $display("[cc %0d] Sent standalone end token into stage 1", cycle_ctr);

        while (!(tile_count >= 16 && saw_end) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Stage-2 (writer) tiles: %0d / 16", tile_count);
            $display("Data failures:          %0d", fail_count);
            $display("End token:              saw=%0d after %0d tiles (expect 16)",
                     saw_end, end_after_tile_count);
            if (tile_count == 16 && fail_count == 0
                && saw_end && end_after_tile_count == 16)
                $display("PASSED");
            else if (tile_count < 16)
                $display("FAILED: WEDGE/timeout (got %0d tiles) -- reproduced tail deadlock", tile_count);
            else if (!saw_end)
                $display("FAILED: tiles complete but no end token reached the writer");
            else
                $display("FAILED: %0d data mismatches", fail_count);
        endaction
    endseq);

    rule timeout_2stage if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, stage2 tiles=%0d -- WEDGE reproduced", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module: config_12 REPLAY test  (faithful tail repro from tiny_linear10.txt)
//
// Replays config_10's EXACT 512-tile output stream (captured from
// tiny_linear10.txt, interconnect flits (5,4)->(5,2)) into a standalone
// config_12 (the non-parallel 2nd-axis accumulator). This removes all
// guesswork about stage-1: config_12 sees byte-for-byte what it saw in the
// full system.
//
// Trace file test/c10_trace.hex: 512 lines, each a packed 40-bit word
//   { scalar[15:0], st[7:0], et[7:0], t_st[7:0] }  (10 hex digits).
// Input structure: st in {0,1,4,5,6,8}, et=1 only on the final tile.
//
// ORACLE (buffer.rs accum_ingest, ported in test/golden_model/accum_oracle.py).
// CONVENTION: codegen emits accum_rank one HIGHER for buffer.rs than for BSV,
// so BSV config accum_rank=3 == buffer.rs accum_rank=4. Run the oracle with
// ar=4 to model config_12. At ar=4 the sub-piece boundary is st>=2 and the
// drain is st>=3; config_10's trace has no st=2 boundaries, so config_12 does
// NOT reduce -- it correctly passes all 512 tiles through with et=1 on the
// last. (regen: python3 test/golden_model/accum_oracle.py test/c10_trace.hex
// 4 true test/c12_expected.hex)
//
// config_12 config (PackedConfigs.bsv): rank=2, data_in=2, token_in=token_out=0
// (self-loop), data_out=1, accum_rank=3, parallel=Invalid,
// accum_reduces_t_st_level=True.
//
// This test asserts the BSV output against the oracle (count==512 + per-tile
// st + end token). It PASSES -- config_12 is correct; the tiny_linear tail
// wedge is DOWNSTREAM (config_13 / Deparallelize / writer).
// ============================================================================
module mkPMUC12ReplayTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    // 512-entry captured config_10 output trace.
    RegFile#(Bit#(9), Bit#(40)) trace <- mkRegFileLoad("test/c10_trace.hex", 0, 511);
    // 512-entry ORACLE-expected output structure { st[7:0], et[7:0], t_st[7:0] },
    // from accum_oracle.py run at ar=4 (= BSV config accum_rank 3 + 1). If the
    // oracle output changes, regen the file and update expCount below.
    RegFile#(Bit#(9), Bit#(24)) expected <- mkRegFileLoad("test/c12_expected.hex", 0, 511);
    Integer expCount = 512;

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles_replay; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2, data_input_idx: 2, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
        storage_limit: 510, evict_priority: tagged Valid 4, accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: True, token_promotes_t_st_level: False
    };

    function ChannelMessage mk_tile(Tile d, StopToken st, EndToken et, TileSt tst);
        return ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, tst), id: gid };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(Bool) saw_et <- mkReg(False);
    Reg#(UInt#(16)) gi <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(UInt#(32)) st_mismatch <- mkReg(0);

    // FREE drain of config_12 data output (port 1). Compare structure (st)
    // against the oracle for the first expCount tiles.
    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .tst}
            &&& d matches tagged Tag_Tile .td) begin
            Bit#(8) bsv_st = zeroExtend(pack(st));
            Bit#(8) exp_st = (tile_count < fromInteger(expCount))
                                 ? expected.sub(truncate(pack(tile_count)))[23:16]
                                 : 8'hFF;
            Bool st_bad = (tile_count < fromInteger(expCount)) && (bsv_st != exp_st);
            if (st_bad) st_mismatch <= st_mismatch + 1;
            if (tile_count < 8 || st >= 2)
                $display("[cc %0d] C12_OUT[%0d]: data=%h st=%0d (exp_st=%0d) tst=%0d%s",
                         cycle_ctr, tile_count, td, st, exp_st, tst,
                         st_bad ? " ST_MISMATCH" : "");
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            saw_et <= True;
            $display("[cc %0d] C12_OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    // token self-loop (port 0, 1c buffered) -- config_12 drives its own reads.
    FIFOF#(ChannelMessageBits) loopb <- mkFIFOF;
    rule lb_cap (out_fifos[0].notEmpty && loopb.notFull); out_fifos[0].deq; loopb.enq(out_fifos[0].first); endrule
    rule lb_del (loopb.notEmpty && in_fifos[0].notFull);  loopb.deq;  in_fifos[0].enq(loopb.first);        endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== config_12 REPLAY (512-tile config_10 trace from tiny_linear10) =====");
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid cfg);
        endaction
        $display("[cc %0d] Configured (config_12: rank2 accum_rank3 non-parallel)", cycle_ctr);

        // The trace's et column (w[15:8]) marked the stream end on its final row;
        // that end is now a standalone message sent once after the last tile.
        for (gi <= 0; gi < 512; gi <= gi + 1)
            action
                Bit#(40) w = trace.sub(truncate(pack(gi)));
                Bit#(16) sc = w[39:24];
                StopToken st = unpack(truncate(w[23:16]));
                TileSt    ts = unpack(truncate(w[7:0]));
                in_fifos[2].enq(pack(mk_tile(scalar_to_tile(unpack(sc)), st, ts)));
            endaction
        $display("[cc %0d] Sent all 512 trace tiles", cycle_ctr);

        action in_fifos[2].enq(pack(end_msg)); endaction
        $display("[cc %0d] Sent standalone end token", cycle_ctr);

        while (!saw_et && cycle_ctr < 40000) noAction;
        // let any trailing tiles settle so an over-producing (buggy) run shows
        // its full count, not just up to the first et.
        delay(50);

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("config_12 output tiles: %0d  (oracle expects %0d)", tile_count, expCount);
            $display("end token propagated:   %0d", saw_et ? 1 : 0);
            $display("st mismatches vs oracle: %0d", st_mismatch);
            if (tile_count == fromInteger(expCount) && saw_et && st_mismatch == 0)
                $display("PASSED: config_12 reduced to oracle count with matching stop tokens + end token");
            else if (tile_count != fromInteger(expCount))
                $display("FAILED: config_12 emitted %0d tiles, oracle says %0d -- accum off-by-one (no reduction)", tile_count, expCount);
            else
                $display("FAILED: count ok but %0d st mismatches / saw_et=%0d", st_mismatch, saw_et ? 1 : 0);
        endaction
    endseq);

    rule timeout_replay if (cycle_ctr > 40000);
        $display("HARD TIMEOUT at cycle %0d, c12 tiles=%0d saw_et=%0d -- WEDGE in config_12", cycle_ctr, tile_count, saw_et ? 1 : 0);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module: config_12 + config_13 + Deparallelize JOIN test
//   (faithful tail repro of the tiny_linear10 wedge)
//
// Reconstructs the exact tail topology that deadlocks in the full system:
//
//   c10_trace --> [PMU_A = config_12 accum] --(lane A)--> recv_a \
//                                                                  mkDeparallelize --> drain (writer)
//   c11_trace --> [PMU_B = config_13 accum] --(lane B)--> recv_b /
//
// Both PMUs are real mkMemoryUnit instances with the SAME accum config the
// program uses (rank2, accum_rank3, reduces_t_st=True, self-loop tokens). They
// are fed the FAITHFUL captured outputs of config_10 / config_11 (identical
// structure: st in {0,1,4,5,6,8}, et on the last tile). In isolation each PMU
// emits the full 512-tile stream + et (see mkPMUC12ReplayTest).
//
// The Deparallelize strictly alternates A,B,A,B... and only LANE B carries the
// end token (lane A's st/et are zeroed). This test wires the two real PMUs into
// a real mkDeparallelize so the join's backpressure interacts with each PMU's
// self-loop-token-driven read path exactly as in the system.
//
// PASS  = deparallelize drains both lanes and propagates the end token.
// FAIL  = HARD TIMEOUT (the wedge is reproduced) -> use the per-lane consume
//         counts (ackA/ackB) and last outputs to localize the stall.
//
// KNOWN HARNESS LIMITATION (do not trust this test yet):
//   A 2nd standalone mkMemoryUnit instance does NOT bootstrap its self-loop
//   reads here -- only PMU_A ever receives a token (TOKEN_IN=1 total; PMU_B
//   stays fully inert regardless of x/y coords or port layout). A bufferize
//   PMU's read loop is kicked off by its own store-tokens looping back, and the
//   second instance never starts in this hand-wired setup. Result: lane B
//   produces 0 tiles, so the deparallelize stalls after 1 output -- this is a
//   harness artifact, NOT the tiny_linear join bug. To get a trustworthy repro,
//   instantiate the REAL composed PMC element for config_13 (PMU+Meta with the
//   element's internal token/deparallelize wiring) instead of two bare PMUs.
// ============================================================================
module mkPMUDeparJoinTest(Empty);

    // ---- PMU A = config_12 (data_in 2, data_out 1, token self-loop port 0) ----
    // Deep input FIFOs: the real system buffers the producer's stream in the
    // interconnect; size-2 here would starve a PMU's read bootstrap and create a
    // false stall. We want to study the JOIN, not input backpressure.
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  inA  <- replicateM(mkSizedFIFOF(520));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outA <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nbAin <- mkFIFOF;  FIFOF#(ChannelMessageBits) nbAout <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) idA <- mkReg(tagged Invalid);
    let pmuA <- mkMemoryUnit(inA, outA, idA, 0, 0, 0, nbAin, nbAout, replicate(False));

    // ---- PMU B = config_13 (data_in 3, data_out 0, token self-loop port 2) ----
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  inB  <- replicateM(mkSizedFIFOF(520));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outB <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nbBin <- mkFIFOF;  FIFOF#(ChannelMessageBits) nbBout <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) idB <- mkReg(tagged Invalid);
    let pmuB <- mkMemoryUnit(inB, outB, idB, 0, 0, 0, nbBin, nbBout, replicate(False));

    // ---- Deparallelize join ----
    let dp <- mkDeparallelize(0);

    RegFile#(Bit#(9), Bit#(40)) traceA <- mkRegFileLoad("test/c10_trace.hex", 0, 511);
    RegFile#(Bit#(9), Bit#(40)) traceB <- mkRegFileLoad("test/c11_trace.hex", 0, 511);

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles_join; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gidA = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    GlobalPortID gidB = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };

    ReconfigurableMemoryUnitConfig cfgA = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2, data_input_idx: 2, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
        storage_limit: 510, evict_priority: tagged Valid 4, accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False };
    // Same accum semantics as config_13, but using config_12's port layout
    // (token self-loop port 0, data_in 2, data_out 1) so it self-bootstraps in
    // this standalone harness. Port numbers don't affect accumulator/join
    // semantics; this keeps lane B a faithful reducing accumulator.
    ReconfigurableMemoryUnitConfig cfgB = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2, data_input_idx: 2, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
        storage_limit: 510, evict_priority: tagged Valid 4, accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False };

    function ChannelMessage mk_tile_j(Tile d, StopToken st, EndToken et, TileSt tst);
        return ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, tst), id: gidA };
    endfunction

    ChannelMessage end_msg_j = ChannelMessage { body: tagged Tag_EndToken, id: gidA };

    Reg#(UInt#(32)) out_count <- mkReg(0);
    Reg#(UInt#(32)) ackA_count <- mkReg(0);
    Reg#(UInt#(32)) ackB_count <- mkReg(0);
    Reg#(Bool) saw_et <- mkReg(False);
    Reg#(Bool) started <- mkReg(False);
    Reg#(UInt#(16)) giA <- mkReg(0);
    Reg#(UInt#(16)) giB <- mkReg(0);

    // Independent feeders (decoupled so neither lane can starve the other's input).
    rule feedA (started && giA < 512 && inA[2].notFull);
        Bit#(40) wa = traceA.sub(truncate(pack(giA)));
        inA[2].enq(pack(mk_tile_j(scalar_to_tile(unpack(wa[39:24])), unpack(truncate(wa[23:16])), unpack(truncate(wa[7:0])))));
        giA <= giA + 1;
    endrule
    // The trace's et column used to ride on its final tile; the end is now its
    // own message, so each lane emits one extra beat after its trace runs out.
    rule feedA_end (started && giA == 512 && inA[2].notFull);
        inA[2].enq(pack(end_msg_j));
        giA <= giA + 1;
    endrule
    rule feedB (started && giB < 512 && inB[2].notFull);
        Bit#(40) wb = traceB.sub(truncate(pack(giB)));
        inB[2].enq(pack(mk_tile_j(scalar_to_tile(unpack(wb[39:24])), unpack(truncate(wb[23:16])), unpack(truncate(wb[7:0])))));
        giB <= giB + 1;
    endrule
    rule feedB_end (started && giB == 512 && inB[2].notFull);
        inB[2].enq(pack(end_msg_j));
        giB <= giB + 1;
    endrule

    // ---- token self-loops (1c buffered) ----
    FIFOF#(ChannelMessageBits) loopA <- mkFIFOF;
    rule lbA_cap (outA[0].notEmpty && loopA.notFull); outA[0].deq; loopA.enq(outA[0].first); endrule
    rule lbA_del (loopA.notEmpty && inA[0].notFull);  loopA.deq;  inA[0].enq(loopA.first);   endrule
    FIFOF#(ChannelMessageBits) loopB <- mkFIFOF;
    rule lbB_cap (outB[0].notEmpty && loopB.notFull); outB[0].deq; loopB.enq(outB[0].first); endrule
    rule lbB_del (loopB.notEmpty && inB[0].notFull);  loopB.deq;  inB[0].enq(loopB.first);   endrule

    // ---- lane A: PMU_A data out (port 1) -> deparallelize lane 0 ----
    rule sendA (outA[1].notEmpty); dp.recv[0].datain(outA[1].first); endrule
    rule ackA  (outA[1].notEmpty && dp.recv[0].accept); outA[1].deq; ackA_count <= ackA_count + 1; endrule
    // ---- lane B: PMU_B data out (port 1) -> deparallelize lane 1 ----
    rule sendB (outB[1].notEmpty); dp.recv[1].datain(outB[1].first); endrule
    rule ackB  (outB[1].notEmpty && dp.recv[1].accept); outB[1].deq; ackB_count <= ackB_count + 1; endrule

    // ---- drain deparallelize output (the "writer") ----
    rule drain_join (dp.send.dataout() matches tagged Valid .mb);
        dp.send.ack();
        ChannelMessage cm = unpack(mb);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .tst}) begin
            if (et == 1) saw_et <= True;
            if (out_count < 12 || et == 1 || st >= 2)
                $display("[cc %0d] JOIN_OUT[%0d]: st=%0d et=%0d tst=%0d (ackA=%0d ackB=%0d)",
                         cycle_ctr, out_count, st, et, tst, ackA_count, ackB_count);
        end
        out_count <= out_count + 1;
    endrule

    // ---- drain both PMUs' side channels ----
    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule dA_reqsp;  let _ <- pmuA.pmu_out_req_space[dd].get(); endrule
        rule dA_rspsp;  let _ <- pmuA.pmu_out_rsp_space[dd].get(); endrule
        rule dA_deall;  let _ <- pmuA.pmu_out_dealloc[dd].get();   endrule
        rule dA_upd;    let _ <- pmuA.pmu_out_upd[dd].get();       endrule
        rule dA_reqdt;  let _ <- pmuA.pmu_out_req_data[dd].get();  endrule
        rule dB_reqsp;  let _ <- pmuB.pmu_out_req_space[dd].get(); endrule
        rule dB_rspsp;  let _ <- pmuB.pmu_out_rsp_space[dd].get(); endrule
        rule dB_deall;  let _ <- pmuB.pmu_out_dealloc[dd].get();   endrule
        rule dB_upd;    let _ <- pmuB.pmu_out_upd[dd].get();       endrule
        rule dB_reqdt;  let _ <- pmuB.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_nbA (nbAout.notEmpty); nbAout.deq; endrule
    rule drain_nbB (nbBout.notEmpty); nbBout.deq; endrule

    mkAutoFSM(seq
        $display("\n===== config_12 + config_13 + Deparallelize JOIN (faithful tail repro) =====");
        action
            idA <= tagged Valid gidA;  pmuA.set_new_config(tagged Valid cfgA);
            idB <= tagged Valid gidB;  pmuB.set_new_config(tagged Valid cfgB);
            dp.set_new_config(tagged Valid (tagged Tag_Deparallelize DeparallelizeConfig {
                input_idx: cons(tagged Valid 0, cons(tagged Valid 1,
                           cons(tagged Invalid, cons(tagged Invalid, nil)))),
                output_idx: 0 }));
        endaction
        $display("[cc %0d] Configured both PMUs + deparallelize", cycle_ctr);

        started <= True;
        while ((giA < 512 || giB < 512) && cycle_ctr < 80000) noAction;
        $display("[cc %0d] Fed both traces (A=%0d B=%0d)", cycle_ctr, giA, giB);

        while (!saw_et && cycle_ctr < 80000) noAction;
        delay(50);

        action
            $display("\n===== RESULTS =====");
            $display("deparallelize outputs: %0d", out_count);
            $display("lane A consumed:       %0d", ackA_count);
            $display("lane B consumed:       %0d", ackB_count);
            $display("end token propagated:  %0d", saw_et ? 1 : 0);
            if (saw_et)
                $display("PASSED: join drained both lanes and propagated end token");
            else
                $display("FAILED: no end token (count=%0d) -- join did not complete", out_count);
        endaction
    endseq);

    rule timeout_join if (cycle_ctr > 80000);
        $display("\n[cc %0d] HARD TIMEOUT -- WEDGE REPRODUCED", cycle_ctr);
        $display("  deparallelize outputs: %0d", out_count);
        $display("  lane A consumed: %0d   lane B consumed: %0d", ackA_count, ackB_count);
        $display("  outA[1].notEmpty=%0d  outB[0].notEmpty=%0d  saw_et=%0d",
                 outA[1].notEmpty ? 1 : 0, outB[0].notEmpty ? 1 : 0, saw_et ? 1 : 0);
        $finish(1);
    endrule
endmodule

// ============================================================================
// PARAMETRIC non-parallel accumulator oracle test  (mkAccumNonParReplay)
//
// Drives a single NON-PARALLEL accumulator PMU (rank=2, the config_12 port
// layout: data_in 2, token self-loop port 0, data_out 1) with a synthetic
// fully-nested input trace, and checks its output COUNT + per-tile (st, et,
// t_st) against the buffer.rs oracle.
//
// The input/expected file pairs are produced by
// test/golden_model/gen_accum_cases.py, which builds a hierarchical-stop-token
// tensor and runs accum_oracle.AccumOracle at the case's accum_rank. So this
// test pins BSV directly to the oracle across accum_rank values:
//   ar=2 collapses the inner axis, ar=3 the next, ar=4 the next, ... The
//   sub-piece (cursor-rewind) boundary is at st>=ar-1 and the drain
//   (finalize) boundary at st>=ar -- INDEPENDENT of rank/rg_rank.
//   (gen_accum_cases.py runs the oracle at BSV_ar+1 per accum_oracle.py convention.)
//
// Files (per case <name>):
//   test/acc_<name>_in.hex  : 40-bit {scalar st et t_st}, inHi = inCount-1
//   test/acc_<name>_exp.hex : 24-bit {st et t_st},        expCount entries
//
// Params: traceF/inHi (input), expF/expCount (oracle output), ar (BSV
// accum_rank), reduces (accum_reduces_t_st_level).
// ============================================================================
module mkAccumNonParReplay#( String traceF, Integer inHi,
                             String expF, Integer expCount,
                             StopToken ar, Bool reduces )(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkSizedFIFOF(640));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    RegFile#(Bit#(10), Bit#(40)) trace    <- mkRegFileLoad(traceF, 0, fromInteger(inHi));
    RegFile#(Bit#(10), Bit#(24)) expected <- mkRegFileLoad(expF, 0, fromInteger(expCount - 1));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles_npr; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2, data_input_idx: 2, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
        storage_limit: 638, evict_priority: tagged Valid 4, accum_rank: tagged Valid ar,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: reduces, token_promotes_t_st_level: False
    };

    function ChannelMessage mk_tile(Tile d, StopToken st, EndToken et, TileSt tst);
        return ChannelMessage { body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, tst), id: gid };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) tile_count  <- mkReg(0);
    Reg#(UInt#(32)) st_mismatch <- mkReg(0);
    Reg#(UInt#(32)) ts_mismatch <- mkReg(0);
    Reg#(Bool) saw_et <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(16)) gi <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .tst}
            &&& d matches tagged Tag_Tile .td) begin
            Bool in_range = (tile_count < fromInteger(expCount));
            Bit#(24) e = in_range ? expected.sub(truncate(pack(tile_count))) : 24'hFFFFFF;
            Bit#(8) exp_st  = e[23:16];
            Bit#(8) exp_ts  = e[7:0];
            Bit#(8) bsv_st  = zeroExtend(pack(st));
            Bit#(8) bsv_ts  = zeroExtend(pack(tst));
            Bool st_bad = in_range && (bsv_st != exp_st);
            Bool ts_bad = in_range && (bsv_ts != exp_ts);
            if (st_bad) st_mismatch <= st_mismatch + 1;
            if (ts_bad) ts_mismatch <= ts_mismatch + 1;
            if (tile_count < 8 || st_bad || ts_bad)
                $display("[cc %0d] OUT[%0d]: st=%0d tst=%0d  (exp st=%0d tst=%0d)%s%s",
                         cycle_ctr, tile_count, st, tst, exp_st, exp_ts,
                         st_bad ? " ST_MISMATCH" : "", ts_bad ? " TST_MISMATCH" : "");
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The oracle's et column marked its final tile; the equivalent check
            // is that the standalone end lands after exactly expCount tiles.
            saw_et <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    // token self-loop (port 0, 1c buffered) -- the PMU drives its own reads.
    FIFOF#(ChannelMessageBits) loopb <- mkFIFOF;
    rule lb_cap (out_fifos[0].notEmpty && loopb.notFull); out_fifos[0].deq; loopb.enq(out_fifos[0].first); endrule
    rule lb_del (loopb.notEmpty && in_fifos[0].notFull);  loopb.deq;  in_fifos[0].enq(loopb.first);        endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== NON-PARALLEL accum oracle replay: ar=%0d reduces=%0d in=%0d exp=%0d =====",
                 ar, reduces ? 1 : 0, inHi + 1, expCount);
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid cfg);
        endaction

        // The trace's et column (w[15:8]) marked its final row; that end is now a
        // standalone message sent once after the last tile.
        for (gi <= 0; gi <= fromInteger(inHi); gi <= gi + 1)
            action
                Bit#(40) w = trace.sub(truncate(pack(gi)));
                in_fifos[2].enq(pack(mk_tile(scalar_to_tile(unpack(w[39:24])),
                                             unpack(truncate(w[23:16])),
                                             unpack(truncate(w[7:0])))));
            endaction
        $display("[cc %0d] Sent all %0d input tiles", cycle_ctr, inHi + 1);

        action in_fifos[2].enq(pack(end_msg)); endaction

        while (!saw_et && cycle_ctr < 40000) noAction;
        delay(100);  // let any trailing (over-produced) tiles settle

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("output tiles:  %0d  (oracle expects %0d)", tile_count, expCount);
            $display("end token:     %0d after %0d tiles", saw_et ? 1 : 0, end_after_tile_count);
            $display("st mismatches: %0d", st_mismatch);
            $display("tst mismatches:%0d", ts_mismatch);
            if (tile_count == fromInteger(expCount) && saw_et
                && end_after_tile_count == fromInteger(expCount)
                && st_mismatch == 0 && ts_mismatch == 0)
                $display("PASSED");
            else if (tile_count != fromInteger(expCount))
                $display("FAILED: wrong count (%0d vs %0d) -- accumulator did not reduce on the right axis", tile_count, expCount);
            else
                $display("FAILED: count ok but st=%0d tst=%0d mismatches / saw_et=%0d after %0d tiles",
                         st_mismatch, ts_mismatch, saw_et ? 1 : 0, end_after_tile_count);
        endaction
    endseq);

    rule timeout_npr if (cycle_ctr > 40000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d saw_et=%0d", cycle_ctr, tile_count, saw_et ? 1 : 0);
        $finish(1);
    endrule
endmodule

// Per-case top modules (gen_accum_cases.py: [3,4,5,2] -> in=120; counts vary).
module mkAccumNP_d3452_ar2(Empty);
    Empty _e <- mkAccumNonParReplay("test/acc_d3452_ar2_in.hex", 119,
                                    "test/acc_d3452_ar2_exp.hex", 60, 2, True);
endmodule
module mkAccumNP_d3452_ar3(Empty);
    Empty _e <- mkAccumNonParReplay("test/acc_d3452_ar3_in.hex", 119,
                                    "test/acc_d3452_ar3_exp.hex", 24, 3, True);
endmodule
module mkAccumNP_d3452_ar4(Empty);
    Empty _e <- mkAccumNonParReplay("test/acc_d3452_ar4_in.hex", 119,
                                    "test/acc_d3452_ar4_exp.hex", 30, 4, True);
endmodule
module mkAccumNP_d3452_ar3_nored(Empty);
    Empty _e <- mkAccumNonParReplay("test/acc_d3452_ar3_nored_in.hex", 119,
                                    "test/acc_d3452_ar3_nored_exp.hex", 24, 3, False);
endmodule

// ============================================================================
// Module 1f: SYSTEM-EXACT repro of tiny_linear's parallel accum+B2L PMU
// (configs 8-11), from the full-system bsim trace of GH issue #7.
//
// Input is the EXACT stream the matmul chain delivered to the PMU at (1,6):
// 32 tiles = 8 groups of 4 (st=1 intra-group), group closes
//   [2, 3, 2, 4, 2, 3, 2, 9]   (final tile also carries et=1).
// K=2 adjacent reduce pairs -> 4 fill(close 2)/drain(close 3|4|9) pairs.
//
// EXPECTED OUTPUT (dfsim ground truth, HWSIM_DF_TRACE of node 16 ch63):
//   16 tiles in IDENTITY (drain/chain) order, st = [0,1] repeating (the
//   inverse-retile block tail, block = RetileConfig::n_heads = 2 single-tile
//   rows), final tile st = 6 (= accum-out terminator 8, stripped by 3, +1
//   at the block tail) carrying the stream end token.
//
// ParallelConfig REINTERPRETED for the BSV chain-walk read (the codegen
// mapping for accum+B2L scatters): each drained chunk is one linked chain
// walked in storage order (chunk-col advances continue the chain from the
// saved head continuation), so
//   cols_per_chunk = dfsim n_heads (block size, st=1 every cpc tiles) = 2
//   n (heads per m-group) = 1 (no chain interleave),
//   rows_per_mgroup (chunk cols per m-group) = chain_len / cpc = 4/2 = 2,
//   m = number of drained chunks = 4.
// (The original codegen emitted n=8/m=2/rpm=4 -- full-matrix geometry that
// the per-lane slice never satisfies, so the read never started: the PMU
// accepted all 32 tiles and emitted NOTHING; GH issue #7.)
//
// Every tile of reduce pair g carries bf16(g+1), so output tile i (identity
// order) must be bf16(2*((i>>2)+1)).
// ============================================================================
module mkPMUAccumB2L_sysExactTest(Empty);

    // mkPipelineFIFOF to match the fabric (see mkPMUAccumB2L_twoStageTest).
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 8, compute_type: ComputeType_PMU },
        pid: 1
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 1,
        token_input_idx: 0,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 10,
        evict_priority: tagged Valid 5,
        accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 1,
            m: 4,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // Observed group closes (4th tile of each group of 4).
    function StopToken group_close(UInt#(32) g);
        case (g)
            0: return 2;  1: return 3;
            2: return 2;  3: return 4;
            4: return 2;  5: return 3;
            6: return 2;  default: return 9;   // g == 7, et rides here
        endcase
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) g_idx     <- mkReg(0);
    Reg#(UInt#(32)) t_idx     <- mkReg(0);
    Reg#(Bool) done   <- mkReg(False);
    Reg#(Bool) saw_et <- mkReg(False);

    // dfsim ground truth, identity order: tile i = bf16(2*((i>>2)+1)),
    // st = 1 on odd i (block tail, cpc=2), final tile st=6 with et=1.
    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            // Compare only the low bf16 lane (whole-tile equality makes bsc
            // emit a C++ switch over a 256-bit literal, which does not link).
            Bit#(16) lo = truncate(pack(tile_data));
            Bit#(16) exp_lo = bf16_of_int(1); // overwritten by case below
            case (tile_count >> 2)
                0: exp_lo = bf16_of_int(2);
                1: exp_lo = bf16_of_int(4);
                2: exp_lo = bf16_of_int(6);
                default: exp_lo = bf16_of_int(8);
            endcase
            StopToken exp_st = (tile_count == 15) ? 6 : ((tile_count % 2 == 1) ? 1 : 0);
            Bool d_bad  = (lo != exp_lo);
            Bool st_bad = (st != exp_st);
            $display("[cc %0d] OUT[%0d]: data=%h st=%0d (expect lo=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_lo, exp_st,
                     d_bad ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH" : "");
            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            saw_et <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    // Token loopback port 0 -> port 0 (token_out and token_in share the port
    // in config 8; buffered one cycle like the real interconnect).
    Reg#(Bool) saw_ref_et <- mkReg(False);
    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;
    rule loop_capture (out_fifos[0].notEmpty && loop_buf.notFull);
        out_fifos[0].deq;
        ChannelMessage tcm = unpack(out_fifos[0].first);
        if (tcm.body matches tagged Tag_Data {.*, .*, .tet, .*} &&& tet == 1)
            saw_ref_et <= True;
        loop_buf.enq(out_fifos[0].first);
    endrule
    rule loop_deliver (loop_buf.notEmpty && in_fifos[0].notFull);
        loop_buf.deq;
        in_fifos[0].enq(loop_buf.first);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L SYSTEM-EXACT repro (n8 m2 rows4, storage_limit 10, st9 terminator) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        // 8 groups of 4 tiles; group g carries bf16((g >> 1) + 1).
        for (g_idx <= 0; g_idx < 8; g_idx <= g_idx + 1)
            for (t_idx <= 0; t_idx < 4; t_idx <= t_idx + 1)
                action
                    StopToken st = (t_idx == 3) ? group_close(g_idx) : 1;
                    Bit#(16) v = bf16_of_int(1); // overwritten below by case
                    case (g_idx >> 1)
                        0: v = bf16_of_int(1);
                        1: v = bf16_of_int(2);
                        2: v = bf16_of_int(3);
                        default: v = bf16_of_int(4);
                    endcase
                    in_fifos[1].enq(pack(make_tile(scalar_to_tile(unpack(v)), st)));
                endaction

        $display("[cc %0d] Sent all 32 input tiles (final st=9)", cycle_ctr);

        action in_fifos[1].enq(pack(end_msg)); endaction

        while ((tile_count < 16 || !saw_et || !saw_ref_et) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 16", tile_count);
            $display("Data/st failures: %0d", fail_count);
            $display("Data end token seen: %0d (after %0d tiles)  ref end token seen: %0d",
                     saw_et ? 1 : 0, end_after_tile_count, saw_ref_et ? 1 : 0);
            if (tile_count == 16 && fail_count == 0 && saw_et && saw_ref_et
                && end_after_tile_count == 16)
                $display("PASSED");
            else if (tile_count == 0)
                $display("FAILED: NO OUTPUT AT ALL -- system wedge reproduced");
            else if (tile_count < 16)
                $display("FAILED: WEDGE after %0d tiles", tile_count);
            else
                $display("FAILED: fails=%0d saw_et=%0d saw_ref_et=%0d",
                         fail_count, saw_et ? 1 : 0, saw_ref_et ? 1 : 0);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d -- WEDGE reproduced", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================================
// Module: SYSTEM-EXACT repro of tiny_linear's NON-PARALLEL lane-buffer accum
// (configs 12-15, e.g. write_config id 13 at (5,4)) -- the residual final-
// terminator mismatch after the GH #7 fixes.
//
// Config: rank=2, storage_limit=10, accum_rank=4 (the dfsim IR value; since
// the npDrain/npSub unification the BSV PMU interprets accum_rank exactly
// like dfsim accum_ingest, so no "exported minus 1" compensation applies),
// evict_priority=4, accum_reduces_t_st_level=True, no parallel, repeat
// count 0, token in/out port 0 (self-loop), data in/out port 1.
//
// Input (from the bsim trace, scatter PMU -> lane buffer): 16 tiles,
// st=[0,1]*7,0 and a final st=6 tile carrying et=1.
//
// dfsim ground truth (buffer.rs accum_ingest, ar=4: drain_at=3,
// subpiece_at=2): no mid-stream st ever reaches the sub-piece boundary, so
// all 16 tiles buffer sequentially (accum_pos never wraps -> NO summation,
// identity data), and the single drain on the st=6 trigger emits the whole
// chunk with the LAST tile's st rewritten to 6-1 = 5. Verified against the
// dfsim trace of node 20 (ch88 in -> ch86 out).
//
// The full system emitted final st=3 here instead of 5 (GH #7 residual).
// ============================================================================
module mkPMUAccumNPLaneBufTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 13, compute_type: ComputeType_PMU },
        pid: 1
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 1,
        token_input_idx: 0,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 10,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Valid 4,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: True,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) t_idx     <- mkReg(0);
    Reg#(Bool) done   <- mkReg(False);
    Reg#(Bool) saw_et <- mkReg(False);

    // dfsim ground truth: identity data (tile i carries bf16(i+1)), st
    // unchanged ([0,1] alternating) except the FINAL tile: st = 6-1 = 5, et=1.
    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Bit#(16) lo = truncate(pack(tile_data));
            Bit#(16) exp_lo = bf16_of_int(1); // overwritten by case below
            case (tile_count)
                0:  exp_lo = bf16_of_int(1);   1:  exp_lo = bf16_of_int(2);
                2:  exp_lo = bf16_of_int(3);   3:  exp_lo = bf16_of_int(4);
                4:  exp_lo = bf16_of_int(5);   5:  exp_lo = bf16_of_int(6);
                6:  exp_lo = bf16_of_int(7);   7:  exp_lo = bf16_of_int(8);
                8:  exp_lo = bf16_of_int(9);   9:  exp_lo = bf16_of_int(10);
                10: exp_lo = bf16_of_int(11);  11: exp_lo = bf16_of_int(12);
                12: exp_lo = bf16_of_int(13);  13: exp_lo = bf16_of_int(14);
                14: exp_lo = bf16_of_int(15);  default: exp_lo = bf16_of_int(16);
            endcase
            StopToken exp_st = (tile_count == 15) ? 5 : ((tile_count % 2 == 1) ? 1 : 0);
            Bool d_bad  = (lo != exp_lo);
            Bool st_bad = (st != exp_st);
            $display("[cc %0d] OUT[%0d]: data=%h st=%0d (expect lo=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, lo, st, exp_lo, exp_st,
                     d_bad ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH" : "");
            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            saw_et <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    // Token loopback port 0 -> port 0, buffered one cycle like the fabric.
    Reg#(Bool) saw_ref_et <- mkReg(False);
    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;
    rule loop_capture (out_fifos[0].notEmpty && loop_buf.notFull);
        out_fifos[0].deq;
        ChannelMessage tcm = unpack(out_fifos[0].first);
        if (tcm.body matches tagged Tag_Data {.*, .*, .tet, .*} &&& tet == 1)
            saw_ref_et <= True;
        loop_buf.enq(out_fifos[0].first);
    endrule
    rule loop_deliver (loop_buf.notEmpty && in_fifos[0].notFull);
        loop_buf.deq;
        in_fifos[0].enq(loop_buf.first);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== NON-PARALLEL lane-buffer accum (config 13, GH #7 residual) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        // 16 tiles: st = i%2 for i<15, tile 15 st=6; data bf16(i+1).
        for (t_idx <= 0; t_idx < 16; t_idx <= t_idx + 1)
            action
                StopToken st = (t_idx == 15) ? 6 : ((t_idx % 2 == 1) ? 1 : 0);
                Bit#(16) v = bf16_of_int(1); // overwritten by case
                case (t_idx)
                    0:  v = bf16_of_int(1);   1:  v = bf16_of_int(2);
                    2:  v = bf16_of_int(3);   3:  v = bf16_of_int(4);
                    4:  v = bf16_of_int(5);   5:  v = bf16_of_int(6);
                    6:  v = bf16_of_int(7);   7:  v = bf16_of_int(8);
                    8:  v = bf16_of_int(9);   9:  v = bf16_of_int(10);
                    10: v = bf16_of_int(11);  11: v = bf16_of_int(12);
                    12: v = bf16_of_int(13);  13: v = bf16_of_int(14);
                    14: v = bf16_of_int(15);  default: v = bf16_of_int(16);
                endcase
                in_fifos[1].enq(pack(make_tile(scalar_to_tile(unpack(v)), st)));
            endaction

        $display("[cc %0d] Sent all 16 input tiles (final st=6)", cycle_ctr);

        action in_fifos[1].enq(pack(end_msg)); endaction

        while ((tile_count < 16 || !saw_et || !saw_ref_et) && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 16", tile_count);
            $display("Data/st failures: %0d", fail_count);
            $display("Data end token seen: %0d (after %0d tiles)  ref end token seen: %0d",
                     saw_et ? 1 : 0, end_after_tile_count, saw_ref_et ? 1 : 0);
            if (tile_count == 16 && fail_count == 0 && saw_et && saw_ref_et
                && end_after_tile_count == 16)
                $display("PASSED");
            else
                $display("FAILED: tiles=%0d fails=%0d saw_et=%0d (after %0d) saw_ref_et=%0d",
                         tile_count, fail_count, saw_et ? 1 : 0,
                         end_after_tile_count, saw_ref_et ? 1 : 0);
        endaction
    endseq);

    rule timeout2 if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule
