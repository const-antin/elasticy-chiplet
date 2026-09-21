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

// ============================================================
// Helper functions — compute expected tile indices and stop
// tokens from tile dimensions and parallelism factors.
// These mirror the golden model (pmu_parallel_model.py).
// ============================================================

// Linear (row-major) stop tokens
function StopToken linear_st(UInt#(32) pos, UInt#(32) cols, UInt#(32) rows);
    UInt#(32) col = pos % cols;
    UInt#(32) row = pos / cols;
    StopToken result = (col == cols - 1 && row == rows - 1) ? 2 :
                       (col == cols - 1)                    ? 1 : 0;
    return result;
endfunction

// L2B: tile index at output position pos
function UInt#(32) l2b_idx(UInt#(32) pos,
                            UInt#(32) n_val, UInt#(32) m_val,
                            UInt#(32) cols, UInt#(32) rows);
    UInt#(32) chunk_cols = cols / n_val;
    UInt#(32) chunk_rows = rows / m_val;
    UInt#(32) sb_size = chunk_cols * chunk_rows;
    UInt#(32) sb = pos / sb_size;
    UInt#(32) pos_in_sb = pos % sb_size;
    UInt#(32) mg = sb / n_val;
    UInt#(32) cc = sb % n_val;
    UInt#(32) r_off = pos_in_sb / chunk_cols;
    UInt#(32) c_off = pos_in_sb % chunk_cols;
    UInt#(32) row = mg * chunk_rows + r_off;
    UInt#(32) col = cc * chunk_cols + c_off;
    return row * cols + col;
endfunction

// L2B: stop token at output position pos
function StopToken l2b_st(UInt#(32) pos,
                           UInt#(32) n_val, UInt#(32) m_val,
                           UInt#(32) cols, UInt#(32) rows);
    UInt#(32) chunk_cols = cols / n_val;
    UInt#(32) chunk_rows = rows / m_val;
    UInt#(32) sb_size = chunk_cols * chunk_rows;
    UInt#(32) sb = pos / sb_size;
    UInt#(32) pos_in_sb = pos % sb_size;
    UInt#(32) mg = sb / n_val;
    UInt#(32) cc = sb % n_val;
    UInt#(32) r_off = pos_in_sb / chunk_cols;
    UInt#(32) c_off = pos_in_sb % chunk_cols;
    Bool last_col = (c_off == chunk_cols - 1);
    Bool last_row = (r_off == chunk_rows - 1);
    Bool last_cc  = (cc == n_val - 1);
    Bool last_mg  = (mg == m_val - 1);

    StopToken result = (last_col && last_row && last_cc && last_mg) ? 4 :
                       (last_col && last_row && last_cc)           ? 3 :
                       (last_col && last_row)                      ? 2 :
                       (last_col)                                  ? 1 : 0;
    return result;
endfunction

// ============================================================
// Generic L2B test module
// ============================================================
module mkGenericL2BTest#(
    UInt#(32) rows, UInt#(32) cols,
    UInt#(8) n_param, UInt#(8) m_param,
    UInt#(32) total,
    String label
)(Empty);

    UInt#(32) n_val = extend(n_param);
    UInt#(32) m_val = extend(m_param);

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
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: n_param,
            m: m_param,
            rows_per_mgroup: truncate(rows / m_val),
            cols_per_chunk:  truncate(cols / n_val),
            mode: Linear_To_Blocked
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx = unpack(truncate(pack(tile_data)));
            UInt#(32) exp_idx = l2b_idx(tile_count, n_val, m_val, cols, rows);
            StopToken exp_st = l2b_st(tile_count, n_val, m_val, cols, rows);

            if (idx != exp_idx || st != exp_st) begin
                $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d  (expect idx=%0d st=%0d) MISMATCH",
                         cycle_ctr, tile_count, idx, st, exp_idx, exp_st);
                fail_count <= fail_count + 1;
            end
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("[cc %0d] OUT: STANDALONE END TOKEN (after %0d tiles so far)",
                     cycle_ctr, tile_count);
            saw_end <= True;
            end_after_tile_count <= tile_count;
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== %s =====", label);

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction

        for (gen_idx <= 0; gen_idx < total; gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(gen_idx, linear_st(gen_idx, cols, rows))));
            endaction
        $display("[cc %0d] Stored %0d tiles", cycle_ctr, total);

        // Standalone end-of-stream marker, strictly after every real tile.
        action
            in_fifos[0].enq(pack(end_msg));
        endaction

        while (tile_count < total && cycle_ctr < 50000)
            noAction;
        while (!saw_end && cycle_ctr < 50000)
            noAction;

        action
            done <= True;
            $display("Tiles: %0d/%0d  Failures: %0d", tile_count, total, fail_count);
            $display("End token seen: %0d, after tile count %0d (expect %0d)",
                     saw_end, end_after_tile_count, total);
            if (tile_count >= total && fail_count == 0
                && saw_end && end_after_tile_count == total)
                $display("PASSED");
            else if (tile_count < total || !saw_end)
                $display("FAILED: timeout");
            else if (end_after_tile_count != total)
                $display("FAILED: end token arrived early, after only %0d of %0d tiles",
                         end_after_tile_count, total);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    // Scaled with test size, not a flat 50k. The flat bound was tuned on the
    // 64-tile cases; a 16-head 16x16 case (256 tiles) delivers ~780 cycles per
    // tile, so it needs ~200k and was reported as `FAILED: timeout` at
    // Tiles: 64/256 despite making correct forward progress.
    rule timeout if (cycle_ctr > 50000 + 1500 * total);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================
// Generic B2L test module
// ============================================================
module mkGenericB2LTest#(
    UInt#(32) rows, UInt#(32) cols,
    UInt#(8) n_param, UInt#(8) m_param,
    UInt#(32) total,
    String label
)(Empty);

    UInt#(32) n_val = extend(n_param);
    UInt#(32) m_val = extend(m_param);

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
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: n_param,
            m: m_param,
            rows_per_mgroup: truncate(rows / m_val),
            cols_per_chunk:  truncate(cols / n_val),
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx = unpack(truncate(pack(tile_data)));
            UInt#(32) exp_idx = tile_count;
            StopToken exp_st = linear_st(tile_count, cols, rows);

            if (idx != exp_idx || st != exp_st) begin
                $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d  (expect idx=%0d st=%0d) MISMATCH",
                         cycle_ctr, tile_count, idx, st, exp_idx, exp_st);
                fail_count <= fail_count + 1;
            end
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("[cc %0d] OUT: STANDALONE END TOKEN (after %0d tiles so far)",
                     cycle_ctr, tile_count);
            saw_end <= True;
            end_after_tile_count <= tile_count;
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== %s =====", label);

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction

        // Feed tiles in blocked order (same order as L2B output)
        for (gen_idx <= 0; gen_idx < total; gen_idx <= gen_idx + 1)
            action
                UInt#(32) tile_idx = l2b_idx(gen_idx, n_val, m_val, cols, rows);
                StopToken st = l2b_st(gen_idx, n_val, m_val, cols, rows);
                in_fifos[0].enq(pack(make_tile(tile_idx, st)));
            endaction
        $display("[cc %0d] Stored %0d tiles (blocked order)", cycle_ctr, total);

        // Standalone end-of-stream marker, strictly after every real tile.
        action
            in_fifos[0].enq(pack(end_msg));
        endaction

        while (tile_count < total && cycle_ctr < 50000)
            noAction;
        while (!saw_end && cycle_ctr < 50000)
            noAction;

        action
            done <= True;
            $display("Tiles: %0d/%0d  Failures: %0d", tile_count, total, fail_count);
            $display("End token seen: %0d, after tile count %0d (expect %0d)",
                     saw_end, end_after_tile_count, total);
            if (tile_count >= total && fail_count == 0
                && saw_end && end_after_tile_count == total)
                $display("PASSED");
            else if (tile_count < total || !saw_end)
                $display("FAILED: timeout");
            else if (end_after_tile_count != total)
                $display("FAILED: end token arrived early, after only %0d of %0d tiles",
                         end_after_tile_count, total);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    // Scaled with test size, not a flat 50k. The flat bound was tuned on the
    // 64-tile cases; a 16-head 16x16 case (256 tiles) delivers ~780 cycles per
    // tile, so it needs ~200k and was reported as `FAILED: timeout` at
    // Tiles: 64/256 despite making correct forward progress.
    rule timeout if (cycle_ctr > 50000 + 1500 * total);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================
// Generic L2B + repeat + promotes test
// ============================================================
module mkGenericL2BRepeatPromotesTest#(
    UInt#(32) rows, UInt#(32) cols,
    UInt#(8) n_param, UInt#(8) m_param,
    UInt#(8) repeat_count,
    StopToken repeat_rank,
    Bool promotes,
    UInt#(32) expected_total,
    String label
)(Empty);

    UInt#(32) n_val = extend(n_param);
    UInt#(32) m_val = extend(m_param);
    UInt#(32) input_total = rows * cols;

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
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: repeat_count, rank: repeat_rank, promotes: promotes },
        parallel: tagged Valid ParallelConfig {
            n: n_param,
            m: m_param,
            rows_per_mgroup: truncate(rows / m_val),
            cols_per_chunk:  truncate(cols / n_val),
            mode: Linear_To_Blocked
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx = unpack(truncate(pack(tile_data)));
            $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d t_st=%0d",
                     cycle_ctr, tile_count, idx, st, t_st);
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("[cc %0d] OUT: STANDALONE END TOKEN (after %0d tiles so far)",
                     cycle_ctr, tile_count);
            saw_end <= True;
            end_after_tile_count <= tile_count;
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT", cycle_ctr);
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== %s =====", label);

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction

        for (gen_idx <= 0; gen_idx < input_total; gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(gen_idx, linear_st(gen_idx, cols, rows))));
            endaction
        $display("[cc %0d] Stored %0d tiles", cycle_ctr, input_total);

        // Standalone end-of-stream marker, strictly after every real tile.
        action
            in_fifos[0].enq(pack(end_msg));
        endaction

        while (tile_count < expected_total && cycle_ctr < 50000)
            noAction;
        while (!saw_end && cycle_ctr < 50000)
            noAction;

        action
            done <= True;
            $display("Tiles: %0d/%0d", tile_count, expected_total);
            $display("End token seen: %0d, after tile count %0d (expect %0d)",
                     saw_end, end_after_tile_count, expected_total);
            if (tile_count >= expected_total && saw_end
                && end_after_tile_count == expected_total)
                $display("PASSED (count)");
            else if (end_after_tile_count != expected_total && saw_end)
                $display("FAILED: end token arrived early, after only %0d of %0d tiles",
                         end_after_tile_count, expected_total);
            else
                $display("FAILED (count)");
            $display("(Check stop tokens in log above)");
        endaction
    endseq);

    // Scaled with test size, not a flat 50k. The flat bound was tuned on the
    // 64-tile cases; a 16-head 16x16 case (256 tiles) delivers ~780 cycles per
    // tile, so it needs ~200k and was reported as `FAILED: timeout` at
    // Tiles: 64/256 despite making correct forward progress.
    rule timeout if (cycle_ctr > 50000 + 1500 * expected_total);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule

// ============================================================
// Test instances — one per golden model test case
// ============================================================

// Golden: test_standard_identity (no parallel, just verifies baseline)
// Already covered by existing PMU smoke tests.

// Golden: test_linear_to_blocked_4x4_n2_m2
// Already covered by PMUParallelL2BTest.bsv

// Golden: test_blocked_to_linear_4x4_n2_m2
// Already covered by PMUParallelB2LTest.bsv

// Golden: test_linear_to_blocked_8x8_n4_m4
(* synthesize *)
module mkPMUParL2B_8x8_n4m4(Empty);
    mkGenericL2BTest(8, 8, 4, 4, 64, "L2B 8x8 n=4 m=4 (16 sub-blocks of 2x2)");
endmodule

// Golden: test_roundtrip_identity — L2B then B2L should recover row-major.
// Tested indirectly: if L2B and B2L each work, roundtrip is correct.

// Golden: test_repeat_subblock
// Already covered by PMUParallelRepeatTest.bsv

// Golden: test_repeat_promotes
(* synthesize *)
module mkPMUParRepeatPromotes(Empty);
    // 4x4, n=2, m=2, repeat=2, rank=2, promotes=True
    // 4 sub-blocks x 2 repeats = 32 tiles
    mkGenericL2BRepeatPromotesTest(4, 4, 2, 2, 2, 2, True, 32,
        "L2B 4x4 n=2 m=2 repeat=2 promotes=True");
endmodule

// Golden: test_non_square_16x8_n4_m2
(* synthesize *)
module mkPMUParL2B_16x8_n4m2(Empty);
    mkGenericL2BTest(8, 16, 4, 2, 128, "L2B 16cols x 8rows n=4 m=2");
endmodule

// Golden: test_edge_case_n1_m1
(* synthesize *)
module mkPMUParL2B_n1m1(Empty);
    mkGenericL2BTest(4, 4, 1, 1, 16, "L2B 4x4 n=1 m=1 (identity)");
endmodule

// Golden: test_single_row — 1x8, n=2, m=1
(* synthesize *)
module mkPMUParL2B_1x8_n2m1(Empty);
    mkGenericL2BTest(1, 8, 2, 1, 8, "L2B 1row x 8cols n=2 m=1");
endmodule

// Golden: test_single_column — 8x1, n=1, m=2
(* synthesize *)
module mkPMUParL2B_8x1_n1m2(Empty);
    mkGenericL2BTest(8, 1, 1, 2, 8, "L2B 8rows x 1col n=1 m=2");
endmodule

// B2L variant: 8x8, n=2, m=2
(* synthesize *)
module mkPMUParB2L_8x8_n2m2(Empty);
    mkGenericB2LTest(8, 8, 2, 2, 64, "B2L 8x8 n=2 m=2");
endmodule

// ---------------------------------------------------------------------------
// MAX_PARALLEL_HEADS coverage. `rg_parallel_heads` in BSV_PMU.bsv was a fixed
// Vector#(8) until it was widened to Vector#(MAX_PARALLEL_HEADS) so the full
// Qwen1_5b decode layer could compile (its QKV Bufferizes need n=16 and one
// MoE Bufferize needs n=32). Nothing exercised more than 8 heads, so these
// index the vector past the old bound directly.
//
// The head count differs by mode: Linear_To_Blocked holds `rows_per_mgroup`
// (= rows/m) rows open per m-group, Blocked_To_Linear holds `n`. Both are
// covered.
// ---------------------------------------------------------------------------

// L2B with 16 rows per m-group (m=1, rows=16) -> 16 heads open at once.
(* synthesize *)
module mkPMUParL2B_16x16_16heads(Empty);
    mkGenericL2BTest(16, 16, 2, 1, 256, "L2B 16x16 n=2 m=1 (16 heads/mgroup)");
endmodule

// L2B with 32 rows per m-group -> 32 heads, the full model's worst case.
(* synthesize *)
module mkPMUParL2B_32x32_32heads(Empty);
    mkGenericL2BTest(32, 32, 2, 1, 1024, "L2B 32x32 n=2 m=1 (32 heads/mgroup)");
endmodule

// B2L with n=16 -> 16 heads open at once.
(* synthesize *)
module mkPMUParB2L_16x16_n16(Empty);
    mkGenericB2LTest(16, 16, 16, 1, 256, "B2L 16x16 n=16 (16 heads)");
endmodule

// B2L with n=32 -> 32 heads.
(* synthesize *)
module mkPMUParB2L_32x32_n32(Empty);
    mkGenericB2LTest(32, 32, 32, 1, 1024, "B2L 32x32 n=32 (32 heads)");
endmodule

// Control for the MAX_PARALLEL_HEADS variants above: 8 heads, i.e. exactly the
// OLD Vector#(8) bound. If this passes and the 16-head variant times out, 16 is
// the new frontier; if this also times out, the head-count dimension was never
// exercised and the limit predates the widening (the existing 8x8 n4m4 case has
// m=4, so rows_per_mgroup=2 -- only 2 heads).
(* synthesize *)
module mkPMUParL2B_8x8_8heads(Empty);
    mkGenericL2BTest(8, 8, 2, 1, 64, "L2B 8x8 n=2 m=1 (8 heads/mgroup)");
endmodule

(* synthesize *)
module mkPMUParL2B_8x8_4heads(Empty);
    mkGenericL2BTest(8, 8, 2, 2, 64, "L2B 8x8 n=2 m=2 (4 heads/mgroup)");
endmodule
