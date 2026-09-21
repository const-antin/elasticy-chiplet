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

// Multi-block Blocked-to-Linear parallel read test.
//
// Same reblock unit as PMUParallelB2LTest (4x4, n=2, m=2, rank=2), but with an
// OUTER DIMENSION: two independent 4x4 matrices are stored back to back in
// blocked order, and we expect BOTH to drain in row-major order.
//
// This is the B2L counterpart of PMUParallelMultiBlockTest. It checks the same
// two bugs from the other direction:
//   bug #1: per-block parallel counters reset so every matrix drains (not just
//           the first) -- failure shows up as 16/32 tiles + timeout.
//   bug #2: the outer-dimension stop token is re-summed onto each matrix
//           terminator. B2L row-major output uses st=1 (end of row) and st=2
//           (end of matrix); the final matrix must additionally close the outer
//           dim, so its terminator should be st=3.
//
// Input (blocked, per matrix; matrix 1 tiles are +16):
//   sb(mg=0,cc=0): logical 0,1,4,5     st=[0,1,0,2]
//   sb(mg=0,cc=1): logical 2,3,6,7     st=[0,1,0,3]
//   sb(mg=1,cc=0): logical 8,9,12,13   st=[0,1,0,2]
//   sb(mg=1,cc=1): logical 10,11,14,15 st=[0,1,0,4]  (matrix 0: matrix boundary)
//                                      st=[0,1,0,5]  (matrix 1: matrix + outer)
//
// Expected output (row-major), per matrix:
//   Row 0..3 each end st=1; matrix 0 last tile st=2, matrix 1 last tile st=3.

typedef 2  NUM_BLOCKS;
typedef 16 TILES_PER_BLOCK;
typedef 32 TOTAL_TILES;   // NUM_BLOCKS * TILES_PER_BLOCK

module mkPMUParallelB2LMultiBlockTest(Empty);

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

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 20,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st, EndToken et);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, et, 0),
            id: gid
        };
    endfunction

    // Input tiles in blocked order; data value = logical row-major index
    // (matrix 1 is offset by TILES_PER_BLOCK).
    function UInt#(32) input_idx(UInt#(32) i);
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

    // Input stop tokens (blocked hierarchy). Matrix boundary (local 15) is st=4
    // for a non-final matrix and st=5 for the final matrix (outer dim closes).
    function StopToken input_st(UInt#(32) i);
        UInt#(32) local_i = i % fromInteger(valueOf(TILES_PER_BLOCK));
        Bool last_blk = (i / fromInteger(valueOf(TILES_PER_BLOCK)))
                            == fromInteger(valueOf(NUM_BLOCKS) - 1);
        StopToken result = 0;
        case (local_i)
            1, 5, 9, 13: result = 1;
            3:           result = 2;
            7:           result = 3;
            11:          result = 2;
            15:          result = last_blk ? 5 : 4;
            default:     result = 0;
        endcase
        return result;
    endfunction

    // Expected output: row-major across both matrices.
    function UInt#(32) expected_idx(UInt#(32) i) = i;

    // Expected output stop tokens: st=1 at end of each row; matrix terminator
    // st=2 for a non-final matrix, st=3 for the final matrix (outer dim end).
    function StopToken expected_st(UInt#(32) i);
        UInt#(32) local_i = i % fromInteger(valueOf(TILES_PER_BLOCK));
        Bool last_blk = (i / fromInteger(valueOf(TILES_PER_BLOCK)))
                            == fromInteger(valueOf(NUM_BLOCKS) - 1);
        UInt#(32) col = local_i % 4;
        UInt#(32) row = local_i / 4;
        Bool last_in_matrix = (col == 3 && row == 3);
        StopToken result = last_in_matrix ? (last_blk ? 3 : 2) :
                           (col == 3)     ? 1 : 0;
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
                     (st != exp_st) ? " ST_MISMATCH" : "",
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
        $display("\n===== PMU Parallel Multi-Block B2L Test (2 x 4x4, n=2, m=2) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TOTAL_TILES)); gen_idx <= gen_idx + 1)
            action
                // et=1 on the very last (blocked-order) tile of the stream.
                EndToken in_et = (gen_idx == fromInteger(valueOf(TOTAL_TILES) - 1))
                                     ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(input_idx(gen_idx), input_st(gen_idx), in_et)));
            endaction
        $display("[cc %0d] Stored %0d tiles (%0d blocks, blocked order)",
                 cycle_ctr, valueOf(TOTAL_TILES), valueOf(NUM_BLOCKS));

        while (tile_count < fromInteger(valueOf(TOTAL_TILES)) && cycle_ctr < 20000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(TOTAL_TILES));
            $display("Index failures: %0d", idx_fail_count);
            $display("Stop-token mismatches: %0d", st_fail_count);
            $display("End-token mismatches: %0d", et_fail_count);
            if (tile_count < fromInteger(valueOf(TOTAL_TILES)))
                $display("FAILED: timeout -- only %0d/%0d tiles drained (parallel counters not reset for next block)",
                         tile_count, valueOf(TOTAL_TILES));
            else if (idx_fail_count != 0)
                $display("FAILED: %0d index mismatches", idx_fail_count);
            else if (st_fail_count != 0)
                $display("FAILED: %0d stop-token mismatches (outer-dim nesting)", st_fail_count);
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
