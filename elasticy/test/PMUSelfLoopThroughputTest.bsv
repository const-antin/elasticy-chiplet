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

// Test parameters — adjust these to experiment
typedef 4 TILES_PER_STREAM;      // tiles per read stream (matches real workload)
typedef 18 SELF_LOOP_REPEATS;    // number of self-loop repeats (matches inner dim / tiles)

module mkPMUSelfLoopThroughputTest(Empty);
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

    // Configure with repeat_count — the RMU will automatically re-inject
    // the read token N times after the initial read completes.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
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

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) first_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) prev_tile_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) token_captured <- mkReg(False);
    Reg#(Bool) done <- mkReg(False);

    UInt#(32) expected_tiles = fromInteger(valueOf(TILES_PER_STREAM))
                             * fromInteger(valueOf(SELF_LOOP_REPEATS));

    // Drain data output tiles and measure gaps
    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        tile_count <= tile_count + 1;
        last_tile_cycle <= cycle_ctr;
        prev_tile_cycle <= cycle_ctr;

        if (tile_count == 0)
            first_tile_cycle <= cycle_ctr;

        // Detect gaps > 1 cycle between consecutive tiles
        if (tile_count > 0 && cycle_ctr - prev_tile_cycle > 1) begin
            gap_count <= gap_count + 1;
            total_gap_cycles <= total_gap_cycles + (cycle_ctr - prev_tile_cycle - 1);
            $display("[cycle %0d] GAP of %0d cycles after tile %0d",
                     cycle_ctr, cycle_ctr - prev_tile_cycle - 1, tile_count - 1);
        end

        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*})
            $display("[cycle %0d] DATA_OUT tile %0d st=%0d", cycle_ctr, tile_count, st);
    endrule

    // Capture and discard the final token_out (after all repeats done)
    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cycle %0d] TOKEN_OUT captured (self_loop handles re-injection internally)",
                 cycle_ctr);
        token_captured <= True;
    endrule

    // Drain PMU protocol ports
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Self-Loop Throughput Test =====");
        $display("TILES_PER_STREAM = %0d", valueOf(TILES_PER_STREAM));
        $display("SELF_LOOP_REPEATS = %0d", valueOf(SELF_LOOP_REPEATS));
        $display("Expected output tiles: %0d", expected_tiles);
        $display("Ideal throughput: 1.0 tiles/cycle (no gaps)");
        $display("Expected with 3-cycle gap: %0d/%0d = 0.%02d tiles/cycle\n",
                 valueOf(TILES_PER_STREAM), valueOf(TILES_PER_STREAM) + 3,
                 (fromInteger(valueOf(TILES_PER_STREAM)) * 100) /
                 (fromInteger(valueOf(TILES_PER_STREAM)) + 3));

        // Step 1: Configure with repeat_count
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured with repeat_count=%0d", cycle_ctr,
                 valueOf(SELF_LOOP_REPEATS));

        // Step 2: Load tiles (one stream worth)
        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TILES_PER_STREAM)); gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx + 1 == fromInteger(valueOf(TILES_PER_STREAM))) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile_msg(gen_idx, st)));
            endaction
        $display("[cycle %0d] Loaded %0d tiles", cycle_ctr, valueOf(TILES_PER_STREAM));

        // Step 3: Wait for store-complete token to appear and trigger repeat
        // The repeat_count mechanism in the RMU will automatically capture
        // the token_out and re-inject it as token_in.
        while (tile_count < expected_tiles && cycle_ctr < 10000)
            noAction;

        // Step 4: Report
        action
            done <= True;
            UInt#(32) elapsed = last_tile_cycle - first_tile_cycle + 1;
            $display("\n===== RESULTS =====");
            $display("Tiles emitted:     %0d (expected %0d)", tile_count, expected_tiles);
            $display("First tile at:     cycle %0d", first_tile_cycle);
            $display("Last tile at:      cycle %0d", last_tile_cycle);
            $display("Elapsed cycles:    %0d", elapsed);
            $display("Gaps detected:     %0d", gap_count);
            $display("Total gap cycles:  %0d", total_gap_cycles);
            $display("Throughput:        %0d tiles / %0d cycles", tile_count, elapsed);
            if (elapsed > 0)
                $display("Tiles/cycle:       0.%02d", (tile_count * 100) / elapsed);
            $display("");
            if (total_gap_cycles == 0)
                $display("PERFECT: No gaps between tiles!");
            else
                $display("BOTTLENECK: %0d wasted cycles from self-loop token round-trip",
                         total_gap_cycles);
            if (tile_count >= expected_tiles)
                $display("PASSED");
            else
                $display("FAILED: timeout");
        endaction
    endseq);
endmodule
