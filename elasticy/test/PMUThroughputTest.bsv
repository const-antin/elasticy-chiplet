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

// PMU throughput test — based on working GemmPMUIsolationTest but with
// GemmNode configured as size=1, num_weight_loads=1 so it accepts B
// at 1 tile/cycle (near-zero backpressure). This measures the raw PMU
// delivery rate through the repeat_count mechanism.
//
// Config: 7 chained sets x 8 tiles, repeat_count=4, rank=2
// Total expected: 224 tiles output
// With size=1: each B tile → 1 C tile. So 224 C tiles expected.

typedef 8 FRAMES_PER_SET_T;
typedef 7 NUM_SETS;
typedef 4 SELF_LOOP_REPEAT;

module mkPMUThroughputTest(Empty);

    // ======== Weight PMU (RMU wrapper) ========
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  wt_in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) wt_out_fifos <- replicateM(mkSizedFIFOF(4));
    FIFOF#(ChannelMessageBits) wt_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) wt_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) wt_id <- mkReg(tagged Invalid);
    let wt_rmu <- mkMemoryUnit(wt_in_fifos, wt_out_fifos, wt_id, 0, 0, 0, wt_nb_in, wt_nb_out, replicate(False));

    // ======== GemmNode (size=1, num_weight_loads=1 → accepts B at full speed) ========
    function Tile id_prod(Tile a, Tile b); return a; endfunction
    function Tile id_acc(Tile a, Tile b); return a + b; endfunction
    GemmNode_IFC gemm <- mkGemmNode(id_prod, id_acc, 0);

    // ======== Activation source (always available) ========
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

    // ======== Connect weight PMU → GemmNode B ========
    rule drive_b if (wt_out_fifos[1].notEmpty);
        gemm.recv_b.datain(wt_out_fifos[1].first);
    endrule
    rule consume_b if (gemm.recv_b.accept());
        wt_out_fifos[1].deq;
    endrule

    // ======== Connect activation → GemmNode A ========
    rule drive_a if (a_fifo.notEmpty);
        gemm.recv_a.datain(a_fifo.first);
    endrule
    rule consume_a if (gemm.recv_a.accept());
        a_fifo.deq;
    endrule

    // ======== Drain B passthrough ========
    rule drain_b_pass if (gemm.send_b.dataout() matches tagged Valid ._);
        gemm.send_b.ack();
    endrule

    // ======== Drain A passthrough ========
    rule drain_a_pass if (gemm.send_a.dataout() matches tagged Valid ._);
        gemm.send_a.ack();
    endrule

    // ======== C output measurement ========
    Reg#(UInt#(32)) c_count <- mkReg(0);
    Reg#(UInt#(32)) first_c_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_c_cycle <- mkReg(0);
    Reg#(UInt#(32)) prev_c_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);
    Reg#(UInt#(32)) max_gap <- mkReg(0);
    Reg#(UInt#(32)) gaps_of_1 <- mkReg(0);
    Reg#(UInt#(32)) gaps_of_2 <- mkReg(0);
    Reg#(UInt#(32)) gaps_of_3plus <- mkReg(0);

    rule drain_c if (gemm.send_c.dataout() matches tagged Valid ._);
        gemm.send_c.ack();
        c_count <= c_count + 1;
        last_c_cycle <= cycle_ctr;
        if (c_count == 0) first_c_cycle <= cycle_ctr;

        if (c_count > 0) begin
            UInt#(32) g = cycle_ctr - prev_c_cycle;
            if (g > 1) begin
                UInt#(32) gap_len = g - 1;
                gap_count <= gap_count + 1;
                total_gap_cycles <= total_gap_cycles + gap_len;
                if (gap_len > max_gap) max_gap <= gap_len;
                if (gap_len == 1) gaps_of_1 <= gaps_of_1 + 1;
                else if (gap_len == 2) gaps_of_2 <= gaps_of_2 + 1;
                else gaps_of_3plus <= gaps_of_3plus + 1;
                if (gap_len >= 2)
                    $display("[cc %0d] GAP=%0d after tile %0d", cycle_ctr, gap_len, c_count - 1);
            end
        end
        prev_c_cycle <= cycle_ctr;
    endrule

    // ======== Drain PMU side channels ========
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
    UInt#(32) total_expected = tiles_per_stream * fromInteger(valueOf(SELF_LOOP_REPEAT));

    mkAutoFSM(seq
        $display("\n===== PMU Throughput Test (size=1 GemmNode, minimal backpressure) =====");
        $display("PMU: %0d sets x %0d tiles, repeat_count=%0d, rank=2",
                 valueOf(NUM_SETS), valueOf(FRAMES_PER_SET_T), valueOf(SELF_LOOP_REPEAT));
        $display("GemmNode: size=1, num_weight_loads=1 (accepts B at ~1/cycle)");
        $display("Expected C output: %0d tiles", total_expected);

        // Configure GemmNode: size=1, num_weight_loads=1
        action
            gemm.set_new_config_raw(tagged Valid GemmNodeConfig {
                a_input_idx: 0, b_input_idx: 0, c_input_idx: 0,
                a_output_idx: 0, b_output_idx: 0, c_output_idx: 0,
                num_weight_loads: 1,
                size: 1,
                is_left: True,
                is_top: True
            });
        endaction

        // Configure PMU
        action
            wt_id <= tagged Valid wt_gid;
            wt_rmu.set_new_config(tagged Valid wt_cfg);
        endaction

        // Start activation generator
        action a_gen_active <= True; endaction

        // Store weight data (7 sets x 8 tiles)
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
        while (c_count < total_expected && cycle_ctr < 50000)
            noAction;

        // Report
        action
            UInt#(32) elapsed = last_c_cycle - first_c_cycle + 1;
            $display("\n===== RESULTS =====");
            $display("C tiles output:    %0d / %0d expected", c_count, total_expected);
            $display("First C at:        cycle %0d", first_c_cycle);
            $display("Last C at:         cycle %0d", last_c_cycle);
            $display("Elapsed cycles:    %0d", elapsed);
            $display("Gaps (>1 cycle):   %0d events", gap_count);
            $display("  gap=1: %0d, gap=2: %0d, gap>=3: %0d", gaps_of_1, gaps_of_2, gaps_of_3plus);
            $display("Total gap cycles:  %0d", total_gap_cycles);
            $display("Max gap:           %0d", max_gap);
            if (elapsed > 0)
                $display("Utilization:       %0d / 1000 (ideal=1000)",
                         (c_count * 1000) / elapsed);
            $display("");
            if (total_gap_cycles == 0)
                $display("PERFECT: No gaps in PMU delivery.");
            else
                $display("DEGRADED: %0d gap cycles / %0d elapsed = %0d%% loss",
                         total_gap_cycles, elapsed, (total_gap_cycles * 100) / elapsed);
            if (c_count >= total_expected)
                $display("PASSED");
            else
                $display("TIMEOUT");
        endaction
    endseq);

    rule timeout if (cycle_ctr > 50000);
        $display("HARD TIMEOUT at cycle %0d, c_count=%0d", cycle_ctr, c_count);
        $finish(1);
    endrule
endmodule
