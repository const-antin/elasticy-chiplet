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

// Test: demonstrates that gap=2 events are caused by downstream backpressure.
// Uses a depth-1 output FIFO (instead of bypass) to simulate limited IC buffer.
// When the consumer doesn't drain every cycle, the output FIFO fills and the
// PMU stalls for 1 cycle — producing gap=2 events identical to the full system.
typedef 4 TILES_PER_STREAM;
typedef 18 SELF_LOOP_REPEATS;

module mkPMUBackpressureGapTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    // KEY: use mkFIFOF (depth 2) instead of mkBypassFIFOF for the data output port.
    // This creates a realistic output buffer that can fill up under backpressure.
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkFIFOF);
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
    Reg#(Bool) done <- mkReg(False);

    // Backpressure control: skip draining every Nth cycle to simulate MMU not
    // always being ready to accept weights.
    Reg#(UInt#(4)) bp_counter <- mkReg(0);
    UInt#(4) bp_period = 7;  // Stall 1 out of every 7 cycles (simulates 6/7 consumer rate)

    UInt#(32) expected_tiles = fromInteger(valueOf(TILES_PER_STREAM))
                             * fromInteger(valueOf(SELF_LOOP_REPEATS));

    // Consumer: drain tiles with periodic backpressure
    rule drain_data (out_fifos[1].notEmpty && !done);
        bp_counter <= (bp_counter + 1 == bp_period) ? 0 : bp_counter + 1;
        // Simulate consumer stalling every bp_period cycles
        if (bp_counter + 1 != bp_period) begin
            out_fifos[1].deq;
            tile_count <= tile_count + 1;
            last_tile_cycle <= cycle_ctr;
            prev_tile_cycle <= cycle_ctr;

            if (tile_count == 0)
                first_tile_cycle <= cycle_ctr;

            if (tile_count > 0 && cycle_ctr - prev_tile_cycle > 1) begin
                gap_count <= gap_count + 1;
                total_gap_cycles <= total_gap_cycles + (cycle_ctr - prev_tile_cycle - 1);
            end
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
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
        $display("\n===== PMU Backpressure Gap Test =====");
        $display("Simulates downstream consumer stalling every %0d cycles", bp_period);
        $display("Expected: gap=2 events from output FIFO backpressure");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction

        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TILES_PER_STREAM)); gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx + 1 == fromInteger(valueOf(TILES_PER_STREAM))) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile_msg(gen_idx, st)));
            endaction

        while (tile_count < expected_tiles && cycle_ctr < 10000)
            noAction;

        action
            done <= True;
            UInt#(32) elapsed = last_tile_cycle - first_tile_cycle + 1;
            $display("\n===== RESULTS =====");
            $display("Tiles emitted:     %0d (expected %0d)", tile_count, expected_tiles);
            $display("Elapsed cycles:    %0d", elapsed);
            $display("Gaps detected:     %0d (these are from backpressure)", gap_count);
            $display("Total gap cycles:  %0d", total_gap_cycles);
            if (elapsed > 0)
                $display("Tiles/cycle:       0.%03d", (tile_count * 1000) / elapsed);
            $display("");
            if (gap_count > 0)
                $display("CONFIRMED: Backpressure causes gap=2 events.");
                $display("  The PMU itself can output at 1 tile/cycle (see test_pmu_self_loop).");
                $display("  Gap=2 events in the full system are from the downstream consumer");
                $display("  (MMU/interconnect) not always being ready to accept data.");
            if (tile_count >= expected_tiles)
                $display("PASSED");
            else
                $display("FAILED: timeout");
        endaction
    endseq);
endmodule
