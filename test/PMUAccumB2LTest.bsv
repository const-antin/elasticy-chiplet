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
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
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

    function ChannelMessage make_tile(Tile d, StopToken st, EndToken et);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    // Expected B2L output structure for a single 4x4 matrix.
    function StopToken expected_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        return (i == 15) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    function EndToken expected_et(UInt#(32) i) = (i == 15) ? 1 : 0;

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Inner {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count];
            StopToken exp_st = expected_st(tile_count);
            EndToken  exp_et = expected_et(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);
            Bool et_bad = (et != exp_et);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d et=%0d  (expect data=%h st=%0d et=%0d)%s%s%s",
                     cycle_ctr, tile_count, tile_data, st, et, exp_d, exp_st, exp_et,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "",
                     et_bad ? " ET_MISMATCH"   : "");

            if (d_bad || st_bad || et_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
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
                                               blocked_st(gen_idx), 0)));
            endaction
        $display("[cc %0d] Sent copy 0 (16 tiles, fill)", cycle_ctr);

        // Copy 1 (reduce element 1, last): final tile st=5 (matrix + reduce close), et=1
        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 15) ? 5 : blocked_st(gen_idx);
                EndToken  et = (gen_idx == 15) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(gen_idx)], st, et)));
            endaction
        $display("[cc %0d] Sent copy 1 (16 tiles, drain, et on last)", cycle_ctr);

        while (tile_count < 16 && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 16", tile_count);
            $display("Failures:       %0d", fail_count);
            if (tile_count >= 16 && fail_count == 0)
                $display("PASSED");
            else if (tile_count < 16)
                $display("FAILED: timeout (got %0d tiles)", tile_count);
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
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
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

    function ChannelMessage make_tile(Tile d, StopToken st, EndToken et);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    // 32 outputs: matrix emitted twice. Within each repeat the structure is
    // pure B2L (st=1 row end, st=2 matrix end). et=1 only on the final tile.
    function StopToken expected_st(UInt#(32) j);
        UInt#(32) i = j % 16;
        UInt#(32) col = i % 4;
        return (i == 15) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    function EndToken expected_et(UInt#(32) j) = (j == 31) ? 1 : 0;

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Inner {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count % 16];
            StopToken exp_st = expected_st(tile_count);
            EndToken  exp_et = expected_et(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);
            Bool et_bad = (et != exp_et);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d et=%0d  (expect data=%h st=%0d et=%0d)%s%s%s",
                     cycle_ctr, tile_count, tile_data, st, et, exp_d, exp_st, exp_et,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "",
                     et_bad ? " ET_MISMATCH"   : "");

            if (d_bad || st_bad || et_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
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
                                               blocked_st(gen_idx), 0)));
            endaction
        $display("[cc %0d] Sent copy 0 (16 tiles, fill)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 15) ? 5 : blocked_st(gen_idx);
                EndToken  et = (gen_idx == 15) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(gen_idx)], st, et)));
            endaction
        $display("[cc %0d] Sent copy 1 (16 tiles, drain, et on last)", cycle_ctr);

        while (tile_count < 32 && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 32", tile_count);
            $display("Failures:       %0d", fail_count);
            if (tile_count >= 32 && fail_count == 0)
                $display("PASSED");
            else if (tile_count < 32)
                $display("FAILED: timeout (got %0d tiles)", tile_count);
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

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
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

    function ChannelMessage make_tile(Tile d, StopToken st, EndToken et);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    // 24 outputs, row-major: st=1 at each row end (col 3), st=2 at matrix end.
    function StopToken m3_expected_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        return (i == 23) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    function EndToken m3_expected_et(UInt#(32) i) = (i == 23) ? 1 : 0;

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Inner {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count];
            StopToken exp_st = m3_expected_st(tile_count);
            EndToken  exp_et = m3_expected_et(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);
            Bool et_bad = (et != exp_et);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d et=%0d  (expect data=%h st=%0d et=%0d)%s%s%s",
                     cycle_ctr, tile_count, tile_data, st, et, exp_d, exp_st, exp_et,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "",
                     et_bad ? " ET_MISMATCH"   : "");

            if (d_bad || st_bad || et_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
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
                                               blk6x4_st(gen_idx), 0)));
            endaction
        $display("[cc %0d] Sent copy 0 (24 tiles, fill)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 24; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 23) ? 5 : blk6x4_st(gen_idx);
                EndToken  et = (gen_idx == 23) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(logical_tile[blk6x4_logical_idx(gen_idx)], st, et)));
            endaction
        $display("[cc %0d] Sent copy 1 (24 tiles, drain, et on last)", cycle_ctr);

        while (tile_count < 24 && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 24", tile_count);
            $display("Failures:       %0d", fail_count);
            if (tile_count >= 24 && fail_count == 0)
                $display("PASSED");
            else if (tile_count < 24)
                $display("FAILED: timeout (got %0d tiles)", tile_count);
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

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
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

    function ChannelMessage make_tile(Tile d, StopToken st, EndToken et);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile d, st, et, 0),
            id: gid
        };
    endfunction

    // 16 outputs, row-major: st=1 at each row end (col 3), st=2 at matrix end.
    function StopToken n4_expected_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        return (i == 15) ? 2 : ((col == 3) ? 1 : 0);
    endfunction
    function EndToken n4_expected_et(UInt#(32) i) = (i == 15) ? 1 : 0;

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Inner {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = expected_tile[tile_count];
            StopToken exp_st = n4_expected_st(tile_count);
            EndToken  exp_et = n4_expected_et(tile_count);
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);
            Bool et_bad = (et != exp_et);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d et=%0d  (expect data=%h st=%0d et=%0d)%s%s%s",
                     cycle_ctr, tile_count, tile_data, st, et, exp_d, exp_st, exp_et,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "",
                     et_bad ? " ET_MISMATCH"   : "");

            if (d_bad || st_bad || et_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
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
                                               blk_n4_st(gen_idx), 0)));
            endaction
        $display("[cc %0d] Sent copy 0 (16 tiles, fill)", cycle_ctr);

        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx == 15) ? 5 : blk_n4_st(gen_idx);
                EndToken  et = (gen_idx == 15) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(logical_tile[blk_n4_logical_idx(gen_idx)], st, et)));
            endaction
        $display("[cc %0d] Sent copy 1 (16 tiles, drain, et on last)", cycle_ctr);

        while (tile_count < 16 && cycle_ctr < 20000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / 16", tile_count);
            $display("Failures:       %0d", fail_count);
            if (tile_count >= 16 && fail_count == 0)
                $display("PASSED");
            else if (tile_count < 16)
                $display("FAILED: timeout (got %0d tiles)", tile_count);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule
