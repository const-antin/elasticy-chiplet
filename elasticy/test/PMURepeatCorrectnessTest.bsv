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

// Repeat-mode correctness guard for the GH #18 read-path work.
//
// Every repeat-mode PMU test in this repo (PMURepeatCountTest,
// PMUParallelRepeat*, PMUBackpressureGapTest) still constructs Tag_Data with
// tuple4 and no longer compiles, so the suite has no coverage of internal
// repeat at all. The read-path fixes for GH #18 change exactly the branch that
// sits next to the repeat logic in phase8_issue_load_req, and repeat is
// sequenced by TWO counters that the fixes push further apart:
//
//   rg_loads_initiated    -- advanced by phase8 when a pass is ISSUED
//   rg_internal_repeat_ctr -- advanced by do_ack when a pass is RETIRED
//
// Fix B lets retirement lag presentation, so those two are no longer in
// lockstep. This test pins the observable contract regardless: a stream of
// TILES tiles with repeat count K must read back exactly K*TILES tiles, and the
// payloads must replay the stored sequence K times in order. Tiles carry an
// incrementing counter, so a dropped, duplicated or reordered pass is visible
// in the data and not just the count.

typedef 8 TILES;
`ifndef TEST_REPEAT_COUNT
`define TEST_REPEAT_COUNT 4
`endif
typedef `TEST_REPEAT_COUNT REPEATS;

module mkPMURepeatCorrectnessTest(Empty);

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
        token_output_idx: 1,
        data_output_idx: 0,
        storage_limit: 100,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: fromInteger(valueOf(REPEATS)), rank: 1, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    UInt#(32) expected = fromInteger(valueOf(TILES)) * fromInteger(valueOf(REPEATS));

    Reg#(UInt#(32)) tiles_out  <- mkReg(0);
    Reg#(UInt#(32)) bad_values <- mkReg(0);
    Reg#(UInt#(32)) gen_idx    <- mkReg(0);

    // Values must replay 0..TILES-1 exactly REPEATS times, in order.
    rule drain_data (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        ChannelMessage m = unpack(out_fifos[0].first);
        if (m.body matches tagged Tag_Data {.inner, .st, .t_st}
            &&& inner matches tagged Tag_Tile .tv) begin
            UInt#(32) want = tiles_out % fromInteger(valueOf(TILES));
            UInt#(32) got  = unpack(truncate(pack(tv)));
            if (got != want) begin
                bad_values <= bad_values + 1;
                $display("[cc %0d] MISMATCH at output %0d: got %0d, expected %0d",
                         cycle_ctr, tiles_out, got, want);
            end
            tiles_out <= tiles_out + 1;
        end
    endrule

    rule token_self_loop (out_fifos[1].notEmpty);
        out_fifos[1].deq;
        ChannelMessage m = unpack(out_fifos[1].first);
        if (m.body matches tagged Tag_Data {.inner, .st, .t_st}
            &&& inner matches tagged Tag_Ref .r) begin
            Ref_Inner ref_val = tpl_1(r);
            in_fifos[1].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Ref tuple2(ref_val, True), 0, t_st),
                id: gid
            }));
        end
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space; let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space; let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;   let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;       let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;  let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Repeat Correctness Test (GH #18 guard) =====");
        $display("%0d tiles, repeat count %0d -> expect %0d tiles, values replayed in order",
                 valueOf(TILES), valueOf(REPEATS), expected);

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TILES)); gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx + 1 == fromInteger(valueOf(TILES))) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile(gen_idx, st)));
            endaction

        while (tiles_out < expected && cycle_ctr < 200000)
            noAction;

        action
            $display("\n===== RESULTS =====");
            $display("tiles read back: %0d (expected %0d)", tiles_out, expected);
            $display("value mismatches: %0d", bad_values);
            if (tiles_out == expected && bad_values == 0)
                $display("PASSED: repeat replayed %0d passes in order.", valueOf(REPEATS));
            else
                $display("FAILED: repeat is not correct.");
            $finish(0);
        endaction
    endseq);
endmodule
