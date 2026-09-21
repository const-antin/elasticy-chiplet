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

// Parallel Linear-to-Blocked read with a MATRIX-LEVEL INTERNAL REPEAT
// (repeat rank 4) and promotes=True, over TWO matrices.
//
// This is the multi-matrix sibling of PMUParallelRepeatPromoteTest. There the
// repeat section was an m-group (rank 3); here the section is the WHOLE matrix
// (rank 4), so each matrix is emitted twice before advancing to the next. The
// purpose is to exercise the matrix -> matrix advance AFTER a rank-4 replay,
// which is the path that stalls in tiny_linear (streams 2/3: the rank-4 configs
// emitted a correct first repeated matrix then deadlocked at the second).
//
// Geometry (per matrix): one 4x4, n=2, m=2, rows_per_mgroup=2, cols_per_chunk=2.
// Blocked order within a matrix (relative tile index):
//   m-group 0 (rows 0,1): [0,1,4,5, 2,3,6,7]
//   m-group 1 (rows 2,3): [8,9,12,13, 10,11,14,15]
// One matrix reblocked = mg0 ++ mg1 (16 tiles). With repeat(count=2, rank=4)
// the whole matrix is replayed, so one matrix => mg0,mg1,mg0,mg1 (32 tiles).
//
// Two matrices A,B (B's input indices are +16). Expected 64-tile output:
//   A:(mg0 mg1 mg0 mg1)  B:(mg0 mg1 mg0 mg1)
//
// PRIMARY assertions (hard fail):
//   - all 64 tiles drain (no deadlock at the matrix -> matrix advance)
//   - tile indices match the order above exactly
//   - the data-path end token lands only on the very last tile (o==63)
//
// REPORTED (not gating): stop tokens, including outer-dimension nesting and the
// rank-4 promote. Within an m-group the L2B pattern is [0,1,0,2, 0,1,0,T] where
// T is the m-group terminator (3 for mg0, 4 for mg1=matrix boundary). Matrix B
// is the last matrix in the outer dim, so its matrix terminator carries an extra
// outer level. On the LAST repeat of each matrix the matrix terminator (st>=4)
// is promoted by one. Exact values are reported only.

typedef 32 INPUT_TILES;   // two 4x4 matrices, row-major
typedef 64 OUT_TILES;     // 2 matrices x 16 unique x 2 repeats

module mkPMUParallelRepeatPromoteRank4Test(Empty);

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
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 20,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 2, rank: 4, promotes: True },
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

    // Row-major input over two 4x4 matrices nested under an outer dim of size 2.
    // Within a matrix: st=1 at the end of each row. Matrix A end (idx 15) closes
    // the matrix only (st=2). Matrix B end (idx 31) closes the matrix AND the
    // outer dim AND the stream (st=3, et=1).
    function StopToken input_st(UInt#(32) i);
        UInt#(32) local_i = i % 16;
        UInt#(32) col = local_i % 4;
        UInt#(32) row = local_i / 4;
        Bool matB = i >= 16;
        StopToken result = (col == 3 && row == 3) ? (matB ? 3 : 2) :
                           (col == 3)             ? 1 : 0;
        return result;
    endfunction

    // Per-m-group blocked order (relative tile indices within a matrix).
    function UInt#(32) mg0_idx(UInt#(32) p);
        UInt#(32) r = 0;
        case (p)
            0: r = 0;  1: r = 1;  2: r = 4;  3: r = 5;
            4: r = 2;  5: r = 3;  6: r = 6;  7: r = 7;
            default: r = 0;
        endcase
        return r;
    endfunction
    function UInt#(32) mg1_idx(UInt#(32) p);
        UInt#(32) r = 0;
        case (p)
            0: r = 8;   1: r = 9;   2: r = 12;  3: r = 13;
            4: r = 10;  5: r = 11;  6: r = 14;  7: r = 15;
            default: r = 0;
        endcase
        return r;
    endfunction

    // Output order: per matrix, mg0,mg1,mg0,mg1 (matrix replayed). Matrix B's
    // absolute input indices are +16.
    function UInt#(32) expected_idx(UInt#(32) o);
        Bool matB = o >= 32;
        UInt#(32) in_mat = o % 32;        // within one matrix (0..31)
        UInt#(32) pos16 = in_mat % 16;    // within one matrix-rep (0..15)
        Bool is_mg1 = pos16 >= 8;
        UInt#(32) pos8 = pos16 % 8;
        UInt#(32) base = is_mg1 ? mg1_idx(pos8) : mg0_idx(pos8);
        return matB ? base + 16 : base;
    endfunction

    // Reported-only expected stop tokens.
    function StopToken expected_st(UInt#(32) o);
        Bool matB = o >= 32;
        UInt#(32) in_mat = o % 32;
        Bool last_rep = (in_mat / 16) == 1;   // 2nd of each matrix pair
        UInt#(32) pos16 = in_mat % 16;
        Bool is_mg1 = pos16 >= 8;
        UInt#(32) pos8 = pos16 % 8;
        StopToken outer = matB ? 1 : 0;       // B is last matrix in outer dim
        StopToken rank = 4;
        StopToken term = is_mg1 ? (4 + outer) : 3;
        // Non-final repeats flatten a qualifying (term >= rank) terminator
        // down to exactly rank -- matrix A's mg1 (term==rank) is a no-op
        // here, but matrix B's mg1 (term=5, above rank) flattens to 4, not
        // 5, on its first pass. Interior (non-qualifying) tiles like mg0's
        // own term=3 pass through unchanged on every repeat.
        StopToken promoted = (term < rank) ? term : (last_rep ? (term + 1) : rank);
        StopToken result = 0;
        case (pos8)
            1, 5:    result = 1;
            3:       result = 2;
            7:       result = promoted;
            default: result = 0;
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
            EndToken exp_et = (tile_count == fromInteger(valueOf(OUT_TILES) - 1))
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
        $display("\n===== PMU Parallel Repeat(rank=4, promotes) L2B Test (two 4x4, n=2, m=2, count=2) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(INPUT_TILES)); gen_idx <= gen_idx + 1)
            action
                EndToken in_et = (gen_idx == fromInteger(valueOf(INPUT_TILES) - 1))
                                     ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(gen_idx, input_st(gen_idx), in_et)));
            endaction
        $display("[cc %0d] Stored %0d tiles", cycle_ctr, valueOf(INPUT_TILES));

        while (tile_count < fromInteger(valueOf(OUT_TILES)) && cycle_ctr < 40000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(OUT_TILES));
            $display("Index failures: %0d", idx_fail_count);
            $display("Stop-token mismatches (reported, promote/outer-dim nesting): %0d", st_fail_count);
            $display("End-token mismatches: %0d", et_fail_count);
            if (tile_count < fromInteger(valueOf(OUT_TILES)))
                $display("FAILED: timeout -- only %0d/%0d tiles drained (matrix->matrix advance stalled)",
                         tile_count, valueOf(OUT_TILES));
            else if (idx_fail_count != 0)
                $display("FAILED: %0d index mismatches (matrices/replays not in correct order)", idx_fail_count);
            else if (et_fail_count != 0)
                $display("FAILED: %0d end-token mismatches", et_fail_count);
            else if (st_fail_count != 0)
                $display("PASSED (data + end token), but %0d stop-token (promote/nesting) mismatches to investigate", st_fail_count);
            else
                $display("PASSED");
        endaction
    endseq);

    rule timeout if (cycle_ctr > 40000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d/%0d -- read stalled",
                 cycle_ctr, tile_count, valueOf(OUT_TILES));
        $finish(1);
    endrule
endmodule
