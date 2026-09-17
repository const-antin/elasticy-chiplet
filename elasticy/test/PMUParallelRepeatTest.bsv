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

// L2B + repeat test: 4x4 tile, n=2, m=2, repeat_count=2, repeat_rank=2.
// Each sub-block is repeated twice before moving to the next.
//
// Base L2B output (16 tiles, 4 sub-blocks):
//   sb0: [0,1,4,5]  st=[0,1,0,2]     — end of sub-block
//   sb1: [2,3,6,7]  st=[0,1,0,3]     — end of m-group row
//   sb2: [8,9,12,13] st=[0,1,0,2]    — end of sub-block
//   sb3: [10,11,14,15] st=[0,1,0,4]  — end of tile
//
// With repeat_count=2, repeat_rank=2:
//   Section splits at st>=2, so each sub-block is a section.
//   Each section emitted 2x (no promotes).
//   Total: 32 tiles.
//
// Expected output order:
//   sb0 x2: [0,1,4,5, 0,1,4,5]
//   sb1 x2: [2,3,6,7, 2,3,6,7]
//   sb2 x2: [8,9,12,13, 8,9,12,13]
//   sb3 x2: [10,11,14,15, 10,11,14,15]

typedef 16 INPUT_TILES;
typedef 32 OUTPUT_TILES;

module mkPMUParallelRepeatTest(Empty);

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
        repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: False },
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
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    // Input stop tokens (row-major 4x4)
    function StopToken input_st(UInt#(32) i);
        UInt#(32) col = i % 4;
        UInt#(32) row = i / 4;
        StopToken result = (col == 3 && row == 3) ? 2 :
                           (col == 3)             ? 1 : 0;
        return result;
    endfunction

    // Expected output: each sub-block repeated twice (32 tiles total)
    function UInt#(32) expected_idx(UInt#(32) i);
        case (i)
            // sb0 rep0
            0: return 0;  1: return 1;  2: return 4;  3: return 5;
            // sb0 rep1
            4: return 0;  5: return 1;  6: return 4;  7: return 5;
            // sb1 rep0
            8: return 2;  9: return 3; 10: return 6; 11: return 7;
            // sb1 rep1
           12: return 2; 13: return 3; 14: return 6; 15: return 7;
            // sb2 rep0
           16: return 8; 17: return 9; 18: return 12; 19: return 13;
            // sb2 rep1
           20: return 8; 21: return 9; 22: return 12; 23: return 13;
            // sb3 rep0
           24: return 10; 25: return 11; 26: return 14; 27: return 15;
            // sb3 rep1
           28: return 10; 29: return 11; 30: return 14; 31: return 15;
           default: return 0;
        endcase
    endfunction

    // Expected stop tokens: preserved from base L2B output across repeats
    function StopToken expected_st(UInt#(32) i);
        case (i)
            // sb0 rep0                    sb0 rep1
            0: return 0;  1: return 1;  2: return 0;  3: return 2;
            4: return 0;  5: return 1;  6: return 0;  7: return 2;
            // sb1 rep0                    sb1 rep1
            8: return 0;  9: return 1; 10: return 0; 11: return 3;
           12: return 0; 13: return 1; 14: return 0; 15: return 3;
            // sb2 rep0                    sb2 rep1
           16: return 0; 17: return 1; 18: return 0; 19: return 2;
           20: return 0; 21: return 1; 22: return 0; 23: return 2;
            // sb3 rep0                    sb3 rep1
           24: return 0; 25: return 1; 26: return 0; 27: return 4;
           28: return 0; 29: return 1; 30: return 0; 31: return 4;
           default: return 0;
        endcase
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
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

            $display("[cc %0d] OUT[%0d]: idx=%0d st=%0d  (expect idx=%0d st=%0d)%s%s",
                     cycle_ctr, tile_count, idx, st, exp_idx, exp_st,
                     (idx != exp_idx) ? " IDX_MISMATCH" : "",
                     (st != exp_st) ? " ST_MISMATCH" : "");

            if (idx != exp_idx || st != exp_st)
                fail_count <= fail_count + 1;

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
        $display("\n===== PMU Parallel L2B + Repeat Test (4x4, n=2, m=2, repeat=2) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(INPUT_TILES)); gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile(gen_idx, input_st(gen_idx))));
            endaction
        $display("[cc %0d] Stored %0d tiles", cycle_ctr, valueOf(INPUT_TILES));

        while (tile_count < fromInteger(valueOf(OUTPUT_TILES)) && cycle_ctr < 20000)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles received: %0d / %0d", tile_count, valueOf(OUTPUT_TILES));
            $display("Failures:       %0d", fail_count);
            if (tile_count >= fromInteger(valueOf(OUTPUT_TILES)) && fail_count == 0)
                $display("PASSED");
            else if (tile_count < fromInteger(valueOf(OUTPUT_TILES)))
                $display("FAILED: timeout");
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule
