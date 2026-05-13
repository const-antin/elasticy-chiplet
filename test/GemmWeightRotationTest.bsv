import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import GetPut::*;
import ConfigReg::*;

`include "src/SCU/Operators/GemmNode.bsv"

// Tests the GemmNode weight rotation stall in isolation.
//
// Feeds the GemmNode directly (no PMU, no interconnect) with:
// - Activations at perfect 1/cycle rate
// - Weights at 1/cycle with a 1-cycle gap every 4 tiles
//   (simulates real-system PMU jitter at set boundaries)
//
// With nwl=4: every 4 weight tiles, 3 pass through and 1 stores.
// The 1-cycle gap delays the store tile, causing weight_buf to be
// empty at the rotation boundary. Without the passthrough buffer,
// the gap backpressures the entire cascade. With it, the passthroughs
// are buffered immediately, allowing the store tile to arrive on time.
//
// Expected BEFORE fix: ~80% utilization (cascade backpressure)
// Expected AFTER fix:  ~100% utilization (buffer absorbs jitter)

typedef 4 GEMM_SIZE;
typedef 4 NUM_WT_LOADS;
typedef 1000 TARGET_C_TILES;

module mkGemmWeightRotationTest(Empty);

    function Tile id_prod(Tile a, Tile b); return a; endfunction
    function Tile id_acc(Tile a, Tile b); return a + b; endfunction
    GemmNode_IFC gemm <- mkGemmNode(id_prod, id_acc, 0);

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    // Weight generator: supplies tiles at full 1/cycle rate.
    // The downstream stall (drain_b_pass) is the bottleneck being tested.
    // Without the passthrough buffer: stall backpressures recv_b, starving weight_buf.
    // With the buffer: stall is absorbed, weight supply stays at 1/cycle.
    FIFOF#(ChannelMessageBits) wt_fifo <- mkSizedFIFOF(8);
    Reg#(UInt#(32)) wt_idx <- mkReg(0);
    Reg#(Bool) wt_gen_active <- mkReg(False);

    rule gen_weights if (wt_gen_active && wt_fifo.notFull);
        Tile t = extend(pack(wt_idx));
        ChannelMessage cm = ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, 2, 0, 0),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 },
            ctr: 0
        };
        wt_fifo.enq(pack(cm));
        wt_idx <= wt_idx + 1;
    endrule

    // Activation generator: perfect 1/cycle
    FIFOF#(ChannelMessageBits) act_fifo <- mkSizedFIFOF(16);
    Reg#(UInt#(32)) act_idx <- mkReg(0);
    Reg#(Bool) act_gen_active <- mkReg(False);

    rule gen_activations if (act_gen_active && act_fifo.notFull);
        Tile t = extend(pack(act_idx));
        ChannelMessage cm = ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, 1, 0, 0),
            id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid: 0 },
            ctr: 0
        };
        act_fifo.enq(pack(cm));
        act_idx <= act_idx + 1;
    endrule

    // Connect weight FIFO to GemmNode B input
    rule drive_b if (wt_fifo.notEmpty);
        gemm.recv_b.datain(wt_fifo.first);
    endrule
    rule consume_b if (gemm.recv_b.accept());
        wt_fifo.deq;
    endrule

    // Connect activation FIFO to GemmNode A input
    rule drive_a if (act_fifo.notEmpty);
        gemm.recv_a.datain(act_fifo.first);
    endrule
    rule consume_a if (gemm.recv_a.accept());
        act_fifo.deq;
    endrule

    // Drain B passthrough — simulate downstream node stalling 1 cycle per 5
    // (mimics the real system where the node below has its own rotation stall)
    Reg#(UInt#(8)) drain_b_stall_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule advance_drain_stall;
        drain_b_stall_ctr <= (drain_b_stall_ctr + 1 >= 5) ? 0 : drain_b_stall_ctr + 1;
    endrule
    rule drain_b_pass if (gemm.send_b.dataout() matches tagged Valid ._ &&& drain_b_stall_ctr != 4);
        gemm.send_b.ack();
    endrule

    // Drain A passthrough (is_top=True, shouldn't fire, but just in case)
    rule drain_a_pass if (gemm.send_a.dataout() matches tagged Valid ._);
        gemm.send_a.ack();
    endrule

    // Track C output
    Reg#(UInt#(32)) c_count <- mkReg(0);
    Reg#(UInt#(32)) c_first_cycle <- mkReg(0);
    Reg#(UInt#(32)) c_last_cycle <- mkReg(0);
    Reg#(UInt#(32)) c_prev_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);
    Reg#(Bool) measuring <- mkReg(False);

    rule drain_c if (gemm.send_c.dataout() matches tagged Valid ._);
        gemm.send_c.ack();
        c_count <= c_count + 1;
        c_last_cycle <= cycle_ctr;

        if (!measuring) begin
            measuring <= True;
            c_first_cycle <= cycle_ctr;
        end else if (cycle_ctr - c_prev_cycle > 1) begin
            gap_count <= gap_count + 1;
            total_gap_cycles <= total_gap_cycles + (cycle_ctr - c_prev_cycle - 1);
        end
        c_prev_cycle <= cycle_ctr;
    endrule

    mkAutoFSM(seq
        $display("\n===== GemmNode Weight Rotation Stall Test =====");
        $display("size=%0d, num_weight_loads=%0d, is_top=True, is_left=True",
                 valueOf(GEMM_SIZE), valueOf(NUM_WT_LOADS));
        $display("Weight supply: full 1/cycle (downstream stalls 1-in-5 cycles)");
        $display("Activation supply: perfect 1/cycle");
        $display("Target: %0d C tiles", valueOf(TARGET_C_TILES));

        // Configure GemmNode
        action
            gemm.set_new_config_raw(tagged Valid GemmNodeConfig {
                a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                num_weight_loads: fromInteger(valueOf(NUM_WT_LOADS)),
                size: fromInteger(valueOf(GEMM_SIZE)),
                is_left: True,
                is_top: True
            });
        endaction

        // Start generators
        action
            wt_gen_active <= True;
            act_gen_active <= True;
        endaction
        $display("[cc %0d] Started", cycle_ctr);

        // Wait for target C tiles
        while (c_count < fromInteger(valueOf(TARGET_C_TILES)) && cycle_ctr < 20000)
            noAction;

        // Report
        action
            UInt#(32) elapsed = c_last_cycle - c_first_cycle + 1;
            $display("\n===== RESULTS =====");
            $display("C tiles emitted:   %0d", c_count);
            $display("Elapsed cycles:    %0d", elapsed);
            $display("Gaps (>1 cycle):   %0d", gap_count);
            $display("Total gap cycles:  %0d", total_gap_cycles);
            $display("Utilization:       %0d / %0d (ideal=1.000)",
                     c_count, elapsed);
            if (elapsed > 0)
                $display("Effective rate:    %0d / 1000",
                         (c_count * 1000) / elapsed);
            $display("");
            if (total_gap_cycles == 0)
                $display("PASSED - no rotation stalls");
            else
                $display("DEGRADED - %0d stall cycles from weight rotation latency",
                         total_gap_cycles);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 20000);
        $display("TIMEOUT at cycle %0d, c_count=%0d", cycle_ctr, c_count);
        $finish(1);
    endrule
endmodule
