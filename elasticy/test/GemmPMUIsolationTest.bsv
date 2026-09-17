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

`include "src/SCU/Operators/GemmNode.bsv"

// Test 1: Single GemmNode fed by a weight PMU with the same configuration
// as the full system (rank=2, 7 chained sets of 8 tiles, repeat_count=4).
// Activation supply is PERFECT (always available from a large FIFO).
// C output and B passthrough are immediately consumed (infinite sink).
//
// This isolates whether the weight PMU's delivery pattern (set transitions,
// internal repeat restarts) causes throughput degradation at the GemmNode.
//
// Expected: if the weight PMU delivers smoothly, GemmNode computes at 1/cycle.
// If we see < 1/cycle, the weight PMU delivery pattern is the bottleneck.

typedef 8 FRAMES_PER_SET_T;
typedef 7 NUM_SETS;
typedef 4 SELF_LOOP_REPEAT;
typedef 4 GEMM_SIZE;

module mkGemmPMUIsolationTest(Empty);

    // ======== Weight PMU (RMU wrapper) ========
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  wt_in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) wt_out_fifos <- replicateM(mkSizedFIFOF(4));
    FIFOF#(ChannelMessageBits) wt_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) wt_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) wt_id <- mkReg(tagged Invalid);
    let wt_rmu <- mkMemoryUnit(wt_in_fifos, wt_out_fifos, wt_id, 0, 0, 0, wt_nb_in, wt_nb_out, replicate(False));

    // ======== GemmNode ========
    function Tile id_prod(Tile a, Tile b); return a; endfunction
    function Tile id_acc(Tile a, Tile b); return a + b; endfunction
    GemmNode_IFC gemm <- mkGemmNode(id_prod, id_acc, 0);

    // ======== Activation source (infinite supply) ========
    FIFOF#(ChannelMessageBits) a_fifo <- mkSizedFIFOF(64);
    Reg#(UInt#(32)) a_gen_idx <- mkReg(0);
    Reg#(Bool) a_gen_active <- mkReg(False);

    rule gen_activations if (a_gen_active && a_fifo.notFull);
        Tile t = extend(pack(a_gen_idx));
        ChannelMessage cm = ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile t, 0, 0, 0),
            id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid: 0 }
        };
        a_fifo.enq(pack(cm));
        a_gen_idx <= a_gen_idx + 1;
    endrule

    // ======== Cycle counter (must be early — many rules reference it) ========
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    // ======== Connect weight PMU output to GemmNode B input ========
    Reg#(UInt#(32)) b_count <- mkReg(0);
    Reg#(UInt#(32)) b_stall_cycles <- mkReg(0);
    Reg#(Bool) b_was_empty_prev <- mkReg(False);

    rule drive_b if (wt_out_fifos[1].notEmpty);
        gemm.recv_b.datain(wt_out_fifos[1].first);
    endrule
    rule consume_b if (gemm.recv_b.accept());
        wt_out_fifos[1].deq;
        b_count <= b_count + 1;
        if (b_count < 250)
            $display("[cc %0d] B_CONSUMED tile %0d", cycle_ctr, b_count);
    endrule

    // Track cycles where GemmNode wants B but PMU can't provide
    rule track_b_starvation if (a_gen_active && !wt_out_fifos[1].notEmpty && cycle_ctr > 30);
        b_stall_cycles <= b_stall_cycles + 1;
        if (!b_was_empty_prev)
            $display("[cc %0d] B_STARVED (fifo empty, b_consumed=%0d)", cycle_ctr, b_count);
        b_was_empty_prev <= True;
    endrule
    rule track_b_available if (wt_out_fifos[1].notEmpty);
        if (b_was_empty_prev && a_gen_active && cycle_ctr > 30)
            $display("[cc %0d] B_RESUMED (after starvation, b_consumed=%0d)", cycle_ctr, b_count);
        b_was_empty_prev <= False;
    endrule

    // ======== Connect activation FIFO to GemmNode A input ========
    rule drive_a if (a_fifo.notEmpty);
        gemm.recv_a.datain(a_fifo.first);
    endrule
    rule consume_a if (gemm.recv_a.accept());
        a_fifo.deq;
    endrule

    // ======== Drain B passthrough (weights cascading down — no lower nodes) ========
    rule drain_b_pass if (gemm.send_b.dataout() matches tagged Valid ._);
        gemm.send_b.ack();
    endrule

    // (cycle_ctr declared above)

    // ======== Drain C output (infinite sink) ========
    Reg#(UInt#(32)) c_count <- mkReg(0);
    Reg#(UInt#(32)) c_first_cycle <- mkReg(0);
    Reg#(UInt#(32)) c_last_cycle <- mkReg(0);
    Reg#(UInt#(32)) c_prev_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);

    rule drain_c if (gemm.send_c.dataout() matches tagged Valid ._);
        gemm.send_c.ack();
        c_count <= c_count + 1;
        c_last_cycle <= cycle_ctr;
        if (c_count == 0) c_first_cycle <= cycle_ctr;

        if (c_count > 0 && cycle_ctr - c_prev_cycle > 1) begin
            gap_count <= gap_count + 1;
            total_gap_cycles <= total_gap_cycles + (cycle_ctr - c_prev_cycle - 1);
            if (cycle_ctr - c_prev_cycle > 2)
                $display("[cc %0d] C_OUT gap=%0d after tile %0d",
                         cycle_ctr, cycle_ctr - c_prev_cycle, c_count - 1);
        end
        c_prev_cycle <= cycle_ctr;
    endrule

    // ======== Drain A passthrough (is_top=True, so no A output) ========
    rule drain_a_pass if (gemm.send_a.dataout() matches tagged Valid ._);
        gemm.send_a.ack();
    endrule

    // ======== Drain PMU side-channels ========
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- wt_rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- wt_rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- wt_rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- wt_rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- wt_rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc if (wt_nb_out.notEmpty); wt_nb_out.deq; endrule

    // Drain token output from weight PMU (after self-loop exhausts)
    rule drain_wt_token if (wt_out_fifos[0].notEmpty);
        wt_out_fifos[0].deq;
    endrule

    // ======== Config and stimulus ========
    GlobalPortID wt_gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Weight PMU config: rank=2 (st hits 2 every 4 tiles), 7 chained sets,
    // repeat_count=4 → internal_repeat=4 → reads stream 4x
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
    Reg#(Bool) done <- mkReg(False);

    // Total tiles per stream = NUM_SETS * FRAMES_PER_SET = 7*8 = 56
    // With internal_repeat=4: each stream read 4x = 224 tiles output per token
    // With num_weight_loads=4 on GemmNode: keeps every 4th B tile
    // So effective weights stored in GemmNode = 224/4 = 56
    // Each stored weight → size=4 compute cycles
    // Total C outputs expected = 56 * 4 = 224
    UInt#(32) tiles_per_stream = fromInteger(valueOf(NUM_SETS) * valueOf(FRAMES_PER_SET_T));
    UInt#(32) total_b_tiles = tiles_per_stream * fromInteger(valueOf(SELF_LOOP_REPEAT));
    UInt#(32) expected_c = (total_b_tiles / fromInteger(valueOf(GEMM_SIZE))) * fromInteger(valueOf(GEMM_SIZE));

    mkAutoFSM(seq
        $display("\n===== GemmNode + PMU Isolation Test =====");
        $display("Weight PMU: rank=2, %0d sets x %0d tiles, repeat_count=%0d",
                 valueOf(NUM_SETS), valueOf(FRAMES_PER_SET_T), valueOf(SELF_LOOP_REPEAT));
        $display("GemmNode: size=%0d, num_weight_loads=%0d, is_top=True, is_left=True",
                 valueOf(GEMM_SIZE), valueOf(GEMM_SIZE));
        $display("Expected B tiles from PMU: %0d", total_b_tiles);
        $display("Expected C outputs: %0d", expected_c);
        $display("Ideal: 1 C tile per cycle in steady state");

        // Step 1: Configure GemmNode
        action
            gemm.set_new_config_raw(tagged Valid GemmNodeConfig {
                a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                num_weight_loads: fromInteger(valueOf(GEMM_SIZE)),
                size: fromInteger(valueOf(GEMM_SIZE)),
                is_left: True,
                is_top: True
            });
        endaction

        // Step 2: Configure weight PMU
        action
            wt_id <= tagged Valid wt_gid;
            wt_rmu.set_new_config(tagged Valid wt_cfg);
        endaction
        $display("[cc %0d] Configured", cycle_ctr);

        // Step 3: Start activation generator
        action a_gen_active <= True; endaction

        // Step 4: Store weight data into PMU (7 sets of 8 tiles each)
        // rank=2 means st increments at every 4 tiles: st=1,1,1,2,1,1,1,2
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

        // Step 5: Wait for C outputs
        while (c_count < expected_c && cycle_ctr < 50000)
            noAction;

        // Step 6: Report results
        action
            done <= True;
            UInt#(32) elapsed = c_last_cycle - c_first_cycle + 1;
            $display("\n===== RESULTS =====");
            $display("C tiles emitted:   %0d (expected %0d)", c_count, expected_c);
            $display("B tiles consumed:  %0d", b_count);
            $display("B starvation cycles: %0d", b_stall_cycles);
            $display("First C at:        cycle %0d", c_first_cycle);
            $display("Last C at:         cycle %0d", c_last_cycle);
            $display("Elapsed cycles:    %0d", elapsed);
            $display("Gaps (>1 cycle):   %0d", gap_count);
            $display("Total gap cycles:  %0d", total_gap_cycles);
            $display("Throughput:        %0d tiles / %0d cycles", c_count, elapsed);
            if (elapsed > 0)
                $display("Utilization:       %0d / %0d (ideal=1.000)",
                         (c_count * 1000) / elapsed, 1000);
            $display("");
            if (total_gap_cycles == 0)
                $display("PERFECT: No gaps! PMU delivery sustains full GemmNode throughput.");
            else begin
                $display("DEGRADED: %0d gap cycles out of %0d total.",
                         total_gap_cycles, elapsed);
                $display("This means the weight PMU delivery pattern causes stalls.");
            end
            if (c_count >= expected_c)
                $display("PASSED");
            else
                $display("TIMEOUT at cycle %0d", cycle_ctr);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 50000);
        $display("HARD TIMEOUT at cycle %0d, c_count=%0d", cycle_ctr, c_count);
        $finish(1);
    endrule
endmodule
