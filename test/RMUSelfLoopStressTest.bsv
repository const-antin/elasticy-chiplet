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

// Number of rank-boundary sets to feed (each tile = 1 set for rank=1)
typedef 128 NUM_SETS;
// Internal repeat count (repeat_count config value)
typedef 4 SELF_LOOP_REPEATS;
// Tiles per set (frames before stop-token fires)
typedef 1 TILES_PER_SET;

module mkRMUSelfLoopStressTest(Empty);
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

    // rank=1: every tile with st>=1 triggers an EMIT (one tile = one set)
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: fromInteger(valueOf(SELF_LOOP_REPEATS)), rank: 1, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st, EndToken et);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile data, st, et, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(Bool) saw_et <- mkReg(False);
    Reg#(UInt#(32)) et_tile_idx <- mkReg(0);
    Reg#(UInt#(32)) extra_tiles <- mkReg(0);
    Reg#(UInt#(32)) wait_ctr <- mkReg(0);
    Reg#(UInt#(32)) token_out_count <- mkReg(0);
    Reg#(UInt#(3)) bp_ctr <- mkReg(0);

    UInt#(32) num_sets = fromInteger(valueOf(NUM_SETS));
    UInt#(32) expected_tiles = num_sets * fromInteger(valueOf(SELF_LOOP_REPEATS))
                             * fromInteger(valueOf(TILES_PER_SET));

    // Backpressure: only drain data every 4th cycle to simulate downstream congestion
    rule tick_bp;
        bp_ctr <= bp_ctr + 1;
    endrule

    rule drain_data (out_fifos[1].notEmpty && !done && bp_ctr == 0);
        out_fifos[1].deq;
        tile_count <= tile_count + 1;

        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Inner {.d, .st, .et, .*}) begin
            if (tile_count < 10 || tile_count >= expected_tiles - 2 || et != 0)
                $display("[cycle %0d] DATA_OUT tile %0d  st=%0d  et=%0d",
                         cycle_ctr, tile_count, st, et);
            if (et != 0) begin
                saw_et <= True;
                et_tile_idx <= tile_count;
            end
            if (tile_count >= expected_tiles)
                extra_tiles <= extra_tiles + 1;
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        token_out_count <= token_out_count + 1;
        $display("[cycle %0d] LEAKED TOKEN_OUT #%0d (should NOT happen with self-loop!)",
                 cycle_ctr, token_out_count);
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
        $display("\n===== RMU Self-Loop Stress Test =====");
        $display("NUM_SETS = %0d (each tile triggers an EMIT at rank=1)", valueOf(NUM_SETS));
        $display("SELF_LOOP_REPEATS = %0d (config value; effective RMU repeat=1, PMU internal=%0d)",
                 valueOf(SELF_LOOP_REPEATS), valueOf(SELF_LOOP_REPEATS));
        $display("TILES_PER_SET = %0d", valueOf(TILES_PER_SET));
        $display("Expected output tiles: %0d", expected_tiles);
        $display("Expected et=1 on tile: %0d (0-indexed)\n", expected_tiles - 1);

        // Configure
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured", cycle_ctr);

        // Feed tiles rapidly: every tile has st=1 (triggers rank-1 EMIT)
        // Last tile also gets et=1
        for (gen_idx <= 0; gen_idx < num_sets; gen_idx <= gen_idx + 1)
            action
                Bool is_last = (gen_idx + 1 == num_sets);
                StopToken st = 1;  // always at rank boundary
                EndToken  et = is_last ? 1 : 0;
                in_fifos[0].enq(pack(make_tile_msg(gen_idx, st, et)));
                if (gen_idx < 4 || is_last)
                    $display("[cycle %0d] FED tile %0d  st=%0d  et=%0d", cycle_ctr, gen_idx, st, et);
            endaction
        $display("[cycle %0d] Fed all %0d tiles", cycle_ctr, num_sets);

        // Wait for all expected tiles OR timeout
        while (tile_count < expected_tiles && cycle_ctr < 200000)
            noAction;

        // Wait 500 extra cycles to detect any extra tiles or leaked tokens
        $display("[cycle %0d] Got %0d tiles, waiting 500 cycles for extras...", cycle_ctr, tile_count);
        for (wait_ctr <= 0; wait_ctr < 500; wait_ctr <= wait_ctr + 1)
            noAction;

        // Report results
        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Total tiles output:  %0d (expected %0d)", tile_count, expected_tiles);
            $display("Extra tiles (after expected): %0d", extra_tiles);
            $display("Leaked token_outs:   %0d (expected 0)", token_out_count);
            $display("End token seen:      %0d", saw_et);
            if (saw_et)
                $display("End token on tile:   %0d (expected %0d)", et_tile_idx, expected_tiles - 1);

            Bool pass = True;
            if (tile_count < expected_tiles) begin
                $display("FAIL: too few tiles (%0d < %0d)", tile_count, expected_tiles);
                pass = False;
            end
            if (extra_tiles > 0) begin
                $display("FAIL: %0d EXTRA tiles produced", extra_tiles);
                pass = False;
            end
            if (token_out_count > 0) begin
                $display("FAIL: %0d tokens leaked to output (not captured by self-loop)", token_out_count);
                pass = False;
            end
            if (!saw_et) begin
                $display("FAIL: never saw et=1 on data output");
                pass = False;
            end else if (et_tile_idx != expected_tiles - 1) begin
                $display("FAIL: et=1 on tile %0d, expected tile %0d",
                         et_tile_idx, expected_tiles - 1);
                pass = False;
            end
            if (pass)
                $display("\nPASSED: exactly %0d tiles, et=1 on last, no leaked tokens", expected_tiles);
        endaction
    endseq);
endmodule
