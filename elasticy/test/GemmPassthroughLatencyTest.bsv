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

// Test demonstrating that IC latency on the B pass-through path causes
// throughput degradation at the GemmNode.
//
// Setup:
//   - Weight PMU: same as full system (7 sets, 8 tiles, repeat_count=4, rank=2)
//   - GemmNode: num_weight_loads=4, size=4 (same as full system)
//   - Activations: unlimited supply at 1/cycle
//   - send_b path: routed through a DELAY PIPELINE (simulates IC round-trip)
//   - C output: infinite sink (no backpressure)
//
// Expected result:
//   With LATENCY=0: ~100% utilization (same as GemmPMUIsolationTest)
//   With LATENCY=2: ~78% utilization (matches full system degradation)

typedef 8 FRAMES_PER_SET_T;
typedef 7 NUM_SETS;
typedef 4 SELF_LOOP_REPEAT;
typedef 4 GEMM_SIZE;

// Change this to test different latencies:
//   0 = direct (like isolation test) → expect ~100%
//   2 = simulated IC round-trip → expect ~75-80%
typedef 2 B_PASS_LATENCY;

module mkGemmPassthroughLatencyTest(Empty);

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

    // ======== Cycle counter ========
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    // ======== Connect weight PMU output to GemmNode B input ========
    rule drive_b if (wt_out_fifos[1].notEmpty);
        gemm.recv_b.datain(wt_out_fifos[1].first);
    endrule
    rule consume_b if (gemm.recv_b.accept());
        wt_out_fifos[1].deq;
    endrule

    // ======== Connect activation FIFO to GemmNode A input ========
    rule drive_a if (a_fifo.notEmpty);
        gemm.recv_a.datain(a_fifo.first);
    endrule
    rule consume_a if (gemm.recv_a.accept());
        a_fifo.deq;
    endrule

    // ======== B PASS-THROUGH WITH SIMULATED IC LATENCY ========
    // This is the key difference from GemmPMUIsolationTest.
    // Instead of immediately calling send_b.ack(), we delay by B_PASS_LATENCY cycles.
    // This simulates the IC round-trip: data out → IC → downstream → accept → credit back.

    // Delay pipeline: shift register of Valid/Invalid
    Vector#(TAdd#(B_PASS_LATENCY,1), Reg#(Bool)) b_pass_pipe <- replicateM(mkReg(False));

    rule drive_b_pass;
        // Stage 0: check if send_b has data
        Bool has_data = isValid(gemm.send_b.dataout());
        b_pass_pipe[0] <= has_data;
    endrule

    // Shift the pipeline
    for (Integer i = 1; i <= valueOf(B_PASS_LATENCY); i = i + 1) begin
        rule shift_b_pipe;
            b_pass_pipe[i] <= b_pass_pipe[i-1];
        endrule
    end

    // At the end of the pipeline, acknowledge (simulates downstream accepting)
    rule ack_b_pass if (b_pass_pipe[valueOf(B_PASS_LATENCY)]);
        if (gemm.send_b.dataout() matches tagged Valid ._)
            gemm.send_b.ack();
    endrule

    // ======== Drain A passthrough (is_top=True, no output) ========
    rule drain_a_pass if (gemm.send_a.dataout() matches tagged Valid ._);
        gemm.send_a.ack();
    endrule

    // ======== C output measurement ========
    Reg#(UInt#(32)) c_count <- mkReg(0);
    Reg#(UInt#(32)) c_first_cycle <- mkReg(0);
    Reg#(UInt#(32)) c_last_cycle <- mkReg(0);
    Reg#(UInt#(32)) c_prev_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);
    Reg#(UInt#(32)) max_gap <- mkReg(0);
    Reg#(UInt#(32)) gaps_of_1 <- mkReg(0);
    Reg#(UInt#(32)) gaps_of_2 <- mkReg(0);
    Reg#(UInt#(32)) gaps_of_3plus <- mkReg(0);

    rule drain_c if (gemm.send_c.dataout() matches tagged Valid ._);
        gemm.send_c.ack();
        c_count <= c_count + 1;
        c_last_cycle <= cycle_ctr;
        if (c_count == 0) c_first_cycle <= cycle_ctr;

        if (c_count > 0) begin
            UInt#(32) g = cycle_ctr - c_prev_cycle;
            if (g > 1) begin
                UInt#(32) gap_len = g - 1;
                gap_count <= gap_count + 1;
                total_gap_cycles <= total_gap_cycles + gap_len;
                if (gap_len > max_gap) max_gap <= gap_len;
                if (gap_len == 1) gaps_of_1 <= gaps_of_1 + 1;
                else if (gap_len == 2) gaps_of_2 <= gaps_of_2 + 1;
                else gaps_of_3plus <= gaps_of_3plus + 1;
            end
        end
        c_prev_cycle <= cycle_ctr;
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
    rule drain_wt_token if (wt_out_fifos[0].notEmpty);
        wt_out_fifos[0].deq;
    endrule

    // ======== Config and stimulus ========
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
    UInt#(32) total_b_tiles = tiles_per_stream * fromInteger(valueOf(SELF_LOOP_REPEAT));
    UInt#(32) expected_c = (total_b_tiles / fromInteger(valueOf(GEMM_SIZE))) * fromInteger(valueOf(GEMM_SIZE));

    mkAutoFSM(seq
        $display("\n===== GemmNode Pass-Through Latency Test =====");
        $display("B_PASS_LATENCY = %0d cycles (simulated IC round-trip)", valueOf(B_PASS_LATENCY));
        $display("GemmNode: size=%0d, num_weight_loads=%0d", valueOf(GEMM_SIZE), valueOf(GEMM_SIZE));
        $display("PMU: %0d sets x %0d tiles, repeat_count=%0d",
                 valueOf(NUM_SETS), valueOf(FRAMES_PER_SET_T), valueOf(SELF_LOOP_REPEAT));
        $display("Expected C: %0d tiles", expected_c);
        $display("If latency=0: expect ~100%% utilization");
        $display("If latency=2: expect ~75-80%% (pass-through backpressure)");

        // Configure GemmNode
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

        // Configure PMU
        action
            wt_id <= tagged Valid wt_gid;
            wt_rmu.set_new_config(tagged Valid wt_cfg);
        endaction

        // Start activations
        action a_gen_active <= True; endaction

        // Store weight data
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
        $display("[cc %0d] All %0d tiles stored", cycle_ctr, tiles_per_stream);

        // Wait for C outputs
        while (c_count < expected_c && cycle_ctr < 50000)
            noAction;

        // Report
        action
            UInt#(32) elapsed = c_last_cycle - c_first_cycle + 1;
            $display("\n===== RESULTS (B_PASS_LATENCY=%0d) =====", valueOf(B_PASS_LATENCY));
            $display("C tiles:     %0d / %0d expected", c_count, expected_c);
            $display("First C:     cycle %0d", c_first_cycle);
            $display("Last C:      cycle %0d", c_last_cycle);
            $display("Elapsed:     %0d cycles", elapsed);
            $display("Gaps:        %0d events", gap_count);
            $display("  gap=1: %0d, gap=2: %0d, gap>=3: %0d", gaps_of_1, gaps_of_2, gaps_of_3plus);
            $display("Gap cycles:  %0d", total_gap_cycles);
            $display("Max gap:     %0d", max_gap);
            if (elapsed > 0)
                $display("Utilization: %0d / 1000 (ideal=1000)",
                         (c_count * 1000) / elapsed);
            $display("");
            if (total_gap_cycles == 0)
                $display("PERFECT: No pass-through backpressure.");
            else
                $display("DEGRADED: Pass-through latency causes %0d%% throughput loss.",
                         (total_gap_cycles * 100) / elapsed);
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
