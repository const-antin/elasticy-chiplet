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

// Linear-to-Blocked parallel read test.
// Store 4x4 tile row-major (rank=1), read in blocked sub-block order (n=2, m=2).
//
// Input (row-major):
//   Row 0: [0, 1, 2, 3]  st=[0, 0, 0, 1]
//   Row 1: [4, 5, 6, 7]  st=[0, 0, 0, 1]
//   Row 2: [8, 9,10,11]  st=[0, 0, 0, 1]
//   Row 3: [12,13,14,15] st=[0, 0, 0, 2]
//
// Expected output (blocked):
//   sb(mg=0,cc=0): [0, 1, 4, 5]  st=[0, 1, 0, 2]
//   sb(mg=0,cc=1): [2, 3, 6, 7]  st=[0, 1, 0, 3]
//   sb(mg=1,cc=0): [8, 9,12,13]  st=[0, 1, 0, 2]
//   sb(mg=1,cc=1): [10,11,14,15] st=[0, 1, 0, 4]

typedef 16 TOTAL_TILES;

module mkPMUParallelL2BTest(Empty);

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
        storage_limit: 10,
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

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // Input stop tokens: st=1 at end of each row, st=2 at very last tile
    function StopToken input_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        UInt#(32) row = i / 4;
        StopToken result = (col == 3 && row == 3) ? 2 :
                           (col == 3)             ? 1 : 0;
        return result;
    endfunction

    // Expected output tile indices (blocked order)
    function UInt#(32) expected_idx(UInt#(32) i);
        case (i)
            0: return 0;   1: return 1;   2: return 4;   3: return 5;
            4: return 2;   5: return 3;   6: return 6;   7: return 7;
            8: return 8;   9: return 9;  10: return 12;  11: return 13;
           12: return 10;  13: return 11;  14: return 14;  15: return 15;
           default: return 0;
        endcase
    endfunction

    // Expected output stop tokens
    function StopToken expected_st(UInt#(32) i);
        case (i)
            0: return 0;  1: return 1;  2: return 0;  3: return 2;
            4: return 0;  5: return 1;  6: return 0;  7: return 3;
            8: return 0;  9: return 1; 10: return 0; 11: return 2;
           12: return 0; 13: return 1; 14: return 0; 15: return 4;
           default: return 0;
        endcase
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .*}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) idx = unpack(truncate(pack(tile_data)));
            UInt#(32) exp_idx = expected_idx(tile_count);
            StopToken exp_st = expected_st(tile_count);

            $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d  (expect idx=%0d st=%0d)%s%s",
                     cycle_ctr, tile_count, idx, st, exp_idx, exp_st,
                     (idx != exp_idx) ? " IDX_MISMATCH" : "",
                     (st != exp_st) ? " ST_MISMATCH" : "");

            if (idx != exp_idx || st != exp_st)
                fail_count <= fail_count + 1;

            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("[cc %0d] OUT: STANDALONE END TOKEN (after %0d tiles so far)", cycle_ctr, tile_count);
            saw_end <= True;
            end_after_tile_count <= tile_count;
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
        $display("\n===== PMU Parallel L2B Test (4x4, n=2, m=2) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TOTAL_TILES)); gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(gen_idx, input_st(gen_idx))));
            endaction
        $display("[cc %0d] Stored %0d tiles", cycle_ctr, valueOf(TOTAL_TILES));

        // Standalone end-of-stream marker, strictly after every real tile.
        action
            in_fifos[0].enq(pack(end_msg));
            $display("[cc %0d] Fed standalone end token", cycle_ctr);
        endaction

        while (tile_count < fromInteger(valueOf(TOTAL_TILES)) && cycle_ctr < 10000)
            noAction;
        while (!saw_end && cycle_ctr < 10000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(TOTAL_TILES));
            $display("Failures:       %0d", fail_count);
            $display("End token seen: %0d, after tile count %0d (expect %0d)",
                     saw_end, end_after_tile_count, valueOf(TOTAL_TILES));
            if (tile_count >= fromInteger(valueOf(TOTAL_TILES)) && fail_count == 0
                && saw_end && end_after_tile_count == fromInteger(valueOf(TOTAL_TILES)))
                $display("PASSED");
            else if (tile_count < fromInteger(valueOf(TOTAL_TILES)) || !saw_end)
                $display("FAILED: timeout");
            else if (end_after_tile_count != fromInteger(valueOf(TOTAL_TILES)))
                $display("FAILED: end token arrived early, after only %0d of %0d tiles",
                         end_after_tile_count, valueOf(TOTAL_TILES));
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 10000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule
