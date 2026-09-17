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

// Parallel Linear-to-Blocked read with an INTERNAL REPEAT at rank 3 (m-group
// granularity) and promotes=True.
//
// Same reblock unit as PMUParallelL2BTest (one 4x4 matrix, n=2, m=2,
// rows_per_mgroup=2, cols_per_chunk=2), but the bufferize repeats each
// st>=3 SECTION (an m-group row of sub-blocks) twice before advancing, and
// promotes the section terminator on the last repeat.
//
// Blocked order of the single 4x4 (relative tile index):
//   m-group 0 (rows 0,1): [0,1,4,5, 2,3,6,7]
//   m-group 1 (rows 2,3): [8,9,12,13, 10,11,14,15]
//
// With repeat(count=2, rank=3) each m-group is emitted twice, so the expected
// 32-tile output stream is:
//   mg0, mg0, mg1, mg1
//
// PRIMARY assertions (hard fail):
//   - all 32 tiles drain (no deadlock / no undercount)
//   - tile indices match the mg0,mg0,mg1,mg1 order exactly
//   - the data-path end token lands only on the very last tile
//
// REPORTED (not gating): stop tokens. Within an m-group the L2B pattern is
//   [0,1,0,2, 0,1,0,T] where T is the section terminator (st=3 for mg0, st=4
//   for mg1 = matrix boundary). With promotes, the terminator is FLATTENED to
//   exactly rank (3) on the non-final repeat -- even for mg1, whose natural
//   value (4) is above rank -- and shows its true natural value + 1 only on
//   the LAST repeat (mg0: 3,4 ; mg1: 3(flattened from 4),5). Matches
//   elasticy-rust-sim's smu.rs
//   (parallel_l2b_repeat_promote_rank3_splits_intramatrix_sections), itself
//   verified against hwsim-df for PMU0's real production config (GitHub
//   issue #3). Exact outer-dimension nesting is reported only, matching the
//   other parallel tests.

typedef 16 INPUT_TILES;   // one 4x4 matrix
typedef 32 OUT_TILES;     // 16 unique x2 repeats

module mkPMUParallelRepeatPromoteTest(Empty);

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
        repeat_cfg: RepeatConfig { count: 2, rank: 3, promotes: True },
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

    // Row-major input over one 4x4: st=1 at end of each row, st=2 at the end of
    // the matrix (also the stream end).
    function StopToken input_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        UInt#(32) row = i / 4;
        StopToken result = (col == 3 && row == 3) ? 2 :
                           (col == 3)             ? 1 : 0;
        return result;
    endfunction

    // Per-m-group blocked order (relative tile indices).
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

    // Output order: mg0, mg0, mg1, mg1.
    function UInt#(32) expected_idx(UInt#(32) o);
        UInt#(32) pos = o % 8;
        Bool is_mg1 = (o >= 16);
        return is_mg1 ? mg1_idx(pos) : mg0_idx(pos);
    endfunction

    // Reported-only expected stop tokens: non-final repeats flatten the
    // section terminator to exactly `rank` (3), even for mg1 whose natural
    // value (4) is above rank; only the LAST repeat shows the true natural
    // value + 1.
    function StopToken expected_st(UInt#(32) o);
        UInt#(32) pos = o % 8;
        Bool is_mg1   = (o >= 16);
        Bool last_rep = ((o / 8) % 2) == 1;   // 2nd of each pair
        StopToken term = is_mg1 ? 4 : 3;
        StopToken rank = 3;
        StopToken result = 0;
        case (pos)
            1, 5:    result = 1;
            3:       result = 2;
            7:       result = last_rep ? (term + 1) : rank;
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
        $display("\n===== PMU Parallel Repeat(rank=3, promotes) L2B Test (4x4, n=2, m=2, count=2) =====");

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

        while (tile_count < fromInteger(valueOf(OUT_TILES)) && cycle_ctr < 20000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(OUT_TILES));
            $display("Index failures: %0d", idx_fail_count);
            $display("Stop-token mismatches (reported, promote/outer-dim nesting): %0d", st_fail_count);
            $display("End-token mismatches: %0d", et_fail_count);
            if (tile_count < fromInteger(valueOf(OUT_TILES)))
                $display("FAILED: timeout -- only %0d/%0d tiles drained (repeat/section replay stalled)",
                         tile_count, valueOf(OUT_TILES));
            else if (idx_fail_count != 0)
                $display("FAILED: %0d index mismatches (sections not replayed in correct order)", idx_fail_count);
            else if (et_fail_count != 0)
                $display("FAILED: %0d end-token mismatches", et_fail_count);
            else if (st_fail_count != 0)
                $display("PASSED (data + end token), but %0d stop-token (promote/nesting) mismatches to investigate", st_fail_count);
            else
                $display("PASSED");
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d/%0d -- read stalled",
                 cycle_ctr, tile_count, valueOf(OUT_TILES));
        $finish(1);
    endrule
endmodule
