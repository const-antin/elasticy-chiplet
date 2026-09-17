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

// Multi-block Linear-to-Blocked parallel read test.
//
// This is the SAME reblock unit as PMUParallelL2BTest (4x4, n=2, m=2), but
// with an OUTER DIMENSION: two independent 4x4 matrices are stored back to
// back, and we expect BOTH to drain in blocked order.
//
// This reproduces the deadlock seen in debug/PackedConfigs.bsv (tiny_linear):
// the real config stacks many [4,2] matrices under outer dims [1,4,4,4], but
// the parallel drain only ever reads ONE block worth of m-groups and then
// stalls -- the per-block parallelization counters (m-group / chunk-col /
// head trackers) are not reset to start the next outer block. The downstream
// symptom is a truncated stream and a missing data-path end token.
//
// Block 0 (tiles 0..15, row-major):
//   Row 0: [ 0, 1, 2, 3]   Row 1: [ 4, 5, 6, 7]
//   Row 2: [ 8, 9,10,11]   Row 3: [12,13,14,15]
// Block 1 (tiles 16..31, row-major):
//   Row 0: [16,17,18,19]   Row 1: [20,21,22,23]
//   Row 2: [24,25,26,27]   Row 3: [28,29,30,31]
//
// Expected output (blocked), per block:
//   sb(mg=0,cc=0): row0[0:2], row1[0:2]
//   sb(mg=0,cc=1): row0[2:4], row1[2:4]
//   sb(mg=1,cc=0): row2[0:2], row3[0:2]
//   sb(mg=1,cc=1): row2[2:4], row3[2:4]
//
// PRIMARY assertion (catches the deadlock/undercount, bug #1):
//   all 32 tiles drain, in the correct index order. If only the first block
//   drains we get 16 tiles then a timeout.
//
// SECONDARY assertion (reported, does NOT gate PASS -- this is bug #2, the
// outer stop-token nesting): the matrix-boundary stop tokens. The last tile
// of block 0 should close the matrix but NOT the outer dim (st=4), and the
// last tile of block 1 should close both (st=5). Because correct outer-dim
// nesting is itself under investigation, st mismatches are printed but not
// counted as hard failures.

typedef 2  NUM_BLOCKS;
typedef 16 TILES_PER_BLOCK;
typedef 32 TOTAL_TILES;   // NUM_BLOCKS * TILES_PER_BLOCK

module mkPMUParallelMultiBlockTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // rank=1 (same as the proven single-matrix L2B test): store emits one head
    // per row (input row-end st=1 -> emit). Matrix and outer-dim boundaries are
    // carried as higher stop tokens on the stored heads (st=2 -> stored st=1 at
    // a matrix boundary, st=3 -> stored st=2 at the stream end). The read SM is
    // expected to use the configured row count to delimit each block and reset
    // its parallel counters for the next one.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 20,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: Linear_To_Blocked
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st, EndToken et);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, et, 0),
            id: gid
        };
    endfunction

    // Input stop tokens, row-major across 2 stacked 4x4 matrices:
    //   st=1 at end of each row,
    //   st=2 at end of each matrix (last row of a block),
    //   st=3 at the very end of the stream (last row of the last block).
    function StopToken input_st(UInt#(32) i);
        UInt#(32) local_i  = i % fromInteger(valueOf(TILES_PER_BLOCK));
        UInt#(32) blk      = i / fromInteger(valueOf(TILES_PER_BLOCK));
        UInt#(32) col      = local_i % 4;
        UInt#(32) row      = local_i / 4;
        Bool last_col      = (col == 3);
        Bool last_row_blk  = (row == 3);
        Bool last_blk      = (blk == fromInteger(valueOf(NUM_BLOCKS) - 1));
        StopToken result = (last_col && last_row_blk && last_blk) ? 3 :
                           (last_col && last_row_blk)             ? 2 :
                           (last_col)                             ? 1 : 0;
        return result;
    endfunction

    // Expected output tile indices (blocked order, both blocks).
    // Per-block blocked order over a 4x4 with n=2,m=2:
    //   [0,1,4,5, 2,3,6,7, 8,9,12,13, 10,11,14,15]  (relative to block base)
    function UInt#(32) expected_idx(UInt#(32) i);
        UInt#(32) local_i = i % fromInteger(valueOf(TILES_PER_BLOCK));
        UInt#(32) base    = (i / fromInteger(valueOf(TILES_PER_BLOCK)))
                                * fromInteger(valueOf(TILES_PER_BLOCK));
        UInt#(32) rel = 0;
        case (local_i)
            0: rel = 0;   1: rel = 1;   2: rel = 4;   3: rel = 5;
            4: rel = 2;   5: rel = 3;   6: rel = 6;   7: rel = 7;
            8: rel = 8;   9: rel = 9;  10: rel = 12;  11: rel = 13;
           12: rel = 10;  13: rel = 11;  14: rel = 14;  15: rel = 15;
           default: rel = 0;
        endcase
        return base + rel;
    endfunction

    // Expected stop tokens (correct outer-dim nesting).
    // Within a block the L2B pattern is [0,1,0,2, 0,1,0,3, 0,1,0,2, 0,1,0,X]
    // where X = 4 for a non-final block (matrix boundary) and 5 for the final
    // block (matrix boundary + outer-dim end). REPORTED ONLY (bug #2).
    function StopToken expected_st(UInt#(32) i);
        UInt#(32) local_i = i % fromInteger(valueOf(TILES_PER_BLOCK));
        Bool last_blk = (i / fromInteger(valueOf(TILES_PER_BLOCK)))
                            == fromInteger(valueOf(NUM_BLOCKS) - 1);
        StopToken result = 0;
        case (local_i)
            1, 5, 9, 13: result = 1;
            3, 11:       result = 2;
            7:           result = 3;
            15:          result = last_blk ? 5 : 4;
            default:     result = 0;
        endcase
        return result;
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) idx_fail_count <- mkReg(0);
    Reg#(UInt#(32)) st_fail_count  <- mkReg(0);
    Reg#(UInt#(32)) et_fail_count  <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx = unpack(truncate(pack(tile_data)));
            UInt#(32) exp_idx = expected_idx(tile_count);
            StopToken exp_st = expected_st(tile_count);
            // End token expected only on the very last tile of the stream.
            EndToken exp_et = (tile_count == fromInteger(valueOf(TOTAL_TILES) - 1))
                                  ? 1 : 0;

            $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d et=%0d  (expect idx=%0d st=%0d et=%0d)%s%s%s",
                     cycle_ctr, tile_count, idx, st, et, exp_idx, exp_st, exp_et,
                     (idx != exp_idx) ? " IDX_MISMATCH" : "",
                     (st != exp_st) ? " ST_MISMATCH(reported)" : "",
                     (et != exp_et) ? " ET_MISMATCH" : "");

            if (idx != exp_idx)
                idx_fail_count <= idx_fail_count + 1;
            if (st != exp_st)
                st_fail_count <= st_fail_count + 1;
            if (et != exp_et)
                et_fail_count <= et_fail_count + 1;

            tile_count <= tile_count + 1;
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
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
        $display("\n===== PMU Parallel Multi-Block L2B Test (2 x 4x4, n=2, m=2) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TOTAL_TILES)); gen_idx <= gen_idx + 1)
            action
                // et=1 on the very last tile of the stream.
                EndToken in_et = (gen_idx == fromInteger(valueOf(TOTAL_TILES) - 1))
                                     ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(gen_idx, input_st(gen_idx), in_et)));
            endaction
        $display("[cc %0d] Stored %0d tiles (%0d blocks)",
                 cycle_ctr, valueOf(TOTAL_TILES), valueOf(NUM_BLOCKS));

        while (tile_count < fromInteger(valueOf(TOTAL_TILES)) && cycle_ctr < 20000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(TOTAL_TILES));
            $display("Index failures: %0d", idx_fail_count);
            $display("Stop-token mismatches (reported, outer-dim nesting): %0d", st_fail_count);
            $display("End-token mismatches: %0d", et_fail_count);
            if (tile_count < fromInteger(valueOf(TOTAL_TILES)))
                $display("FAILED: timeout -- only %0d/%0d tiles drained (parallel counters not reset for next block)",
                         tile_count, valueOf(TOTAL_TILES));
            else if (idx_fail_count != 0)
                $display("FAILED: %0d index mismatches", idx_fail_count);
            else if (st_fail_count != 0)
                $display("PASSED (data), but %0d stop-token nesting mismatches to investigate", st_fail_count);
            else if (et_fail_count != 0)
                $display("FAILED: %0d end-token mismatches", et_fail_count);
            else
                $display("PASSED");
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d/%0d -- read stalled (likely only first block drained)",
                 cycle_ctr, tile_count, valueOf(TOTAL_TILES));
        $finish(1);
    endrule
endmodule
