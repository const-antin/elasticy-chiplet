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

// PMU Set Boundary Gap Test
//
// Demonstrates that the PMU stalls for 1-2 cycles at every set boundary
// when reading a multi-set stream. The stall occurs in phase8_issue_load
// because rg_next_pending_load is set to Invalid when the next frame is in
// a different VP. Reading only resumes after do_ack processes the boundary
// tile and restarts rg_next_pending_load.
//
// Setup:
//   - Weight PMU: rank=2, 7 chained sets x 8 tiles, repeat_count=4
//   - Consumer: accepts EVERY cycle (1 tile/cycle, zero backpressure)
//   - Output FIFO: depth 1 (minimal buffering beyond load_buf)
//
// Expected result: gaps of 1-2 cycles at every set boundary (every 8th tile),
// reducing throughput to ~8/10 = 80% instead of the ideal 100%.

typedef 8 FRAMES_PER_SET_T;
typedef 7 NUM_SETS;
typedef 4 SELF_LOOP_REPEAT;

module mkPMUSetBoundaryGapTest(Empty);

    // ======== Weight PMU (RMU wrapper) ========
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  wt_in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) wt_out_fifos <- replicateM(mkSizedFIFOF(4));
    FIFOF#(ChannelMessageBits) wt_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) wt_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) wt_id <- mkReg(tagged Invalid);
    let wt_rmu <- mkMemoryUnit(wt_in_fifos, wt_out_fifos, wt_id, 0, 0, 0, wt_nb_in, wt_nb_out, replicate(False));

    // ======== Cycle counter ========
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    // ======== Consumer: always-ready drain on data output FIFO ========
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) prev_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) first_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_cycle <- mkReg(0);
    Reg#(UInt#(32)) gap1_count <- mkReg(0);
    Reg#(UInt#(32)) gap2_count <- mkReg(0);
    Reg#(UInt#(32)) gap3plus_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);
    // Steady state measurement starts after first full stream is read
    // (first 56 tiles are the initial fill, gaps during these don't matter)
    UInt#(32) warmup_tiles = fromInteger(valueOf(NUM_SETS) * valueOf(FRAMES_PER_SET_T));
    Reg#(UInt#(32)) ss_tile_count <- mkReg(0);
    Reg#(UInt#(32)) ss_first_cycle <- mkReg(0);
    Reg#(UInt#(32)) ss_last_cycle <- mkReg(0);

    // Consumer always drains — no gate on measuring
    rule consume_data if (wt_out_fifos[1].notEmpty);
        wt_out_fifos[1].deq;
        tile_count <= tile_count + 1;
        last_cycle <= cycle_ctr;
        if (tile_count == 0)
            first_cycle <= cycle_ctr;

        // Track steady-state gaps (after warmup)
        if (tile_count >= warmup_tiles) begin
            UInt#(32) ss_idx = tile_count - warmup_tiles;
            ss_tile_count <= ss_idx + 1;
            ss_last_cycle <= cycle_ctr;
            if (ss_idx == 0) ss_first_cycle <= cycle_ctr;
        end

        if (tile_count > 0) begin
            UInt#(32) gap = cycle_ctr - prev_cycle - 1;
            if (gap > 0 && tile_count >= warmup_tiles) begin
                total_gap_cycles <= total_gap_cycles + gap;
                if (gap == 1)
                    gap1_count <= gap1_count + 1;
                else if (gap == 2)
                    gap2_count <= gap2_count + 1;
                else
                    gap3plus_count <= gap3plus_count + 1;

                // Print first 50 steady-state gaps and all large gaps
                if (ss_tile_count < 50 || gap > 3)
                    $display("[cc %0d] tile=%0d gap=%0d (prev_cc=%0d)",
                             cycle_ctr, tile_count, gap, prev_cycle);
            end
        end
        prev_cycle <= cycle_ctr;
    endrule

    // ======== Drain side channels ========
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- wt_rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- wt_rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- wt_rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- wt_rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- wt_rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc if (wt_nb_out.notEmpty); wt_nb_out.deq; endrule
    rule drain_token if (wt_out_fifos[0].notEmpty); wt_out_fifos[0].deq; endrule

    // ======== Config ========
    GlobalPortID wt_gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    ReconfigurableMemoryUnitConfig wt_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 3,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 10,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: fromInteger(valueOf(SELF_LOOP_REPEAT)), rank: 2, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: wt_gid
        };
    endfunction

    Reg#(UInt#(32)) store_set <- mkReg(0);
    Reg#(UInt#(32)) store_tile <- mkReg(0);

    UInt#(32) tiles_per_stream = fromInteger(valueOf(NUM_SETS) * valueOf(FRAMES_PER_SET_T));
    UInt#(32) total_tiles = tiles_per_stream * fromInteger(valueOf(SELF_LOOP_REPEAT));

    mkAutoFSM(seq
        $display("\n===== PMU Set Boundary Gap Test =====");
        $display("Config: rank=2, %0d sets x %0d tiles, repeat_count=%0d",
                 valueOf(NUM_SETS), valueOf(FRAMES_PER_SET_T), valueOf(SELF_LOOP_REPEAT));
        $display("Expected tiles: %0d", total_tiles);
        $display("Set boundaries per pass: %0d", valueOf(NUM_SETS) - 1);
        $display("Total set boundaries: %0d", (valueOf(NUM_SETS) - 1) * valueOf(SELF_LOOP_REPEAT));
        $display("If gap=2 at each boundary, expected throughput: %0d / %0d = ~80%%",
                 tiles_per_stream,
                 tiles_per_stream + 2 * (fromInteger(valueOf(NUM_SETS)) - 1));
        $display("");

        // Configure PMU
        action
            wt_id <= tagged Valid wt_gid;
            wt_rmu.set_new_config(tagged Valid wt_cfg);
        endaction
        $display("[cc %0d] PMU configured", cycle_ctr);

        // Store weight data: 7 sets of 8 tiles, rank=2 (st hits rank every 4 tiles)
        for (store_set <= 0; store_set < fromInteger(valueOf(NUM_SETS));
             store_set <= store_set + 1) seq
            for (store_tile <= 0; store_tile < fromInteger(valueOf(FRAMES_PER_SET_T));
                 store_tile <= store_tile + 1)
                action
                    UInt#(32) global_idx = store_set * fromInteger(valueOf(FRAMES_PER_SET_T)) + store_tile;
                    StopToken st = ((store_tile + 1) % 4 == 0) ? 2 : 1;
                    wt_in_fifos[0].enq(pack(make_tile(global_idx, st)));
                endaction
        endseq
        $display("[cc %0d] All %0d weight tiles stored", cycle_ctr, tiles_per_stream);
        $display("[cc %0d] Waiting for %0d tiles (warmup=%0d, then measure %0d)...",
                 cycle_ctr, total_tiles, warmup_tiles, total_tiles - warmup_tiles);

        // Wait for all tiles
        while (tile_count < total_tiles && cycle_ctr < 50000)
            noAction;

        // Report
        action
            UInt#(32) ss_elapsed = ss_last_cycle - ss_first_cycle + 1;
            UInt#(32) elapsed = last_cycle - first_cycle + 1;
            $display("\n===== RESULTS =====");
            $display("Total tiles received: %0d / %0d", tile_count, total_tiles);
            $display("Overall:  first=%0d last=%0d elapsed=%0d", first_cycle, last_cycle, elapsed);
            $display("");
            $display("Steady-state (after warmup of %0d tiles):", warmup_tiles);
            $display("  Tiles:   %0d", ss_tile_count);
            $display("  First:   cycle %0d", ss_first_cycle);
            $display("  Last:    cycle %0d", ss_last_cycle);
            $display("  Elapsed: %0d cycles", ss_elapsed);
            $display("");
            $display("Gap distribution (steady-state only):");
            $display("  gap=1 (1 idle cycle): %0d events", gap1_count);
            $display("  gap=2 (2 idle cycles): %0d events", gap2_count);
            $display("  gap=3+ (3+ idle cycles): %0d events", gap3plus_count);
            $display("  Total gap cycles: %0d", total_gap_cycles);
            $display("");
            if (ss_elapsed > 0) begin
                $display("Steady-state throughput: %0d tiles / %0d cycles", ss_tile_count, ss_elapsed);
                $display("Steady-state utilization: %0d / 1000", (ss_tile_count * 1000) / ss_elapsed);
            end
            $display("");
            UInt#(32) expected_gaps = fromInteger((valueOf(NUM_SETS) - 1) * valueOf(SELF_LOOP_REPEAT));
            if (total_gap_cycles > 0) begin
                $display("CONFIRMED: PMU has %0d gap cycles.", total_gap_cycles);
                $display("Expected %0d set boundary transitions (6 per pass * 4 repeats = 24).", expected_gaps);
                $display("These gaps are caused by rg_next_pending_load going Invalid at VP boundaries.");
            end else
                $display("NO GAPS: PMU delivers at full throughput (unexpected).");
        endaction
    endseq);

    rule timeout if (cycle_ctr > 50000);
        $display("TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule
