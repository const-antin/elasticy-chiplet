// Resident accumulation followed by blocked-to-linear retile.
// Reduction boundaries match BufferNode::accum_ingest: ar-2 rewinds, ar-1 drains.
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

// Scalar simulation values are position-specific. Sum each lane modulo its
// scalar width using the same public arithmetic primitive as other fixtures.
function Tile logical_tile_f(Integer i) = scalar_to_tile(unpack(fromInteger(i)));
function Tile expected_tile_f(Integer i) = add_tile(logical_tile_f(i), logical_tile_f(i));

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
module mkPMUAccumParallelSemanticsTest(Empty);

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
    // ar=6 reduces entire matrices; ar=4 reduces each four-tile sub-block.
    Reg#(Bool) subblocks <- mkReg(False);
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 20,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid (subblocks ? 4 : 6),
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
            body: tagged Tag_Data tuple3(tagged Tag_Tile d, st, 0),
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
    Reg#(UInt#(32)) copies <- mkReg(2);
    Reg#(UInt#(32)) copy_idx <- mkReg(0);
    Reg#(UInt#(32)) piece_idx <- mkReg(0);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile_data) begin
            Tile exp_d = logical_tile[tile_count];
            if (copies >= 2) exp_d = add_tile(exp_d, logical_tile[tile_count]);
            if (copies >= 3) exp_d = add_tile(exp_d, logical_tile[tile_count]);
            if (copies >= 4) exp_d = add_tile(exp_d, logical_tile[tile_count]);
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
            let one <- $test$plusargs("copies1");
            let blocks <- $test$plusargs("subblocks");
            subblocks <= blocks;
            let three <- $test$plusargs("copies3");
            let four <- $test$plusargs("copies4");
            copies <= one ? 1 : (four ? 4 : (three ? 3 : 2));
        endaction
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("Configured copies=%0d subblocks=%0d", copies, subblocks);

        for (piece_idx <= 0; piece_idx < (subblocks ? 4 : 1); piece_idx <= piece_idx + 1) seq
            for (copy_idx <= 0; copy_idx < copies; copy_idx <= copy_idx + 1) seq
                for (gen_idx <= 0; gen_idx < (subblocks ? 4 : 16); gen_idx <= gen_idx + 1) action
                    UInt#(32) pos = piece_idx * 4 + gen_idx;
                    Bool last_in_piece = gen_idx + 1 == (subblocks ? 4 : 16);
                    StopToken st = last_in_piece
                        ? (copy_idx + 1 == copies ? blocked_st(pos) + 1 : (subblocks ? 2 : 4))
                        : blocked_st(pos);
                    in_fifos[0].enq(pack(make_tile(logical_tile[blocked_logical_idx(pos)], st)));
                endaction
            endseq
        endseq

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

