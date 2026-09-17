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

// Test: Does a single PMU with external token repeats produce the same
// stop tokens as chaining two bufferize PMUs?
//
// Path 1 (chain): PMU_A (rank=2, repeat=2) -> PMU_B (rank=2, repeat=3)
//   - Two separate bufferize PMUs in series
//
// Path 2 (token-repeat): PMU_D (rank=2, no self-loop)
//   - token_out -> Repeat(2) -> Repeat(3) -> token back to PMU_D
//   - One PMU, external repeat logic on the token path
//
// Both receive the same 4-word rank-2 stream: [st=0, st=1, st=0, st=2]

typedef 4 WORDS_PER_STREAM;

(* synthesize *)
module mkPMUChainStopTokenTest(Empty);

    // ================================================================
    // Path 1: PMU_A -> PMU_B (chained bufferize)
    // ================================================================
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  a_in  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) a_out <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) a_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) a_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) a_id <- mkReg(tagged Invalid);
    let pmu_a <- mkMemoryUnit(a_in, a_out, a_id, 0, 0, 0, a_nb_in, a_nb_out, replicate(False));

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  b_in  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) b_out <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) b_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) b_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) b_id <- mkReg(tagged Invalid);
    let pmu_b <- mkMemoryUnit(b_in, b_out, b_id, 1, 0, 0, b_nb_in, b_nb_out, replicate(False));

    // ================================================================
    // Path 2: PMU_D with external token repeats
    // ================================================================
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  d_in  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) d_out <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) d_nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) d_nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) d_id <- mkReg(tagged Invalid);
    let pmu_d <- mkMemoryUnit(d_in, d_out, d_id, 3, 0, 0, d_nb_in, d_nb_out, replicate(False));

    // Intermediate FIFOs for the token repeat chain
    FIFOF#(ChannelMessageBits) fifo_r1_out <- mkFIFOF;
    FIFOF#(ChannelMessageBits) fifo_r2_out <- mkFIFOF;

    // ================================================================
    // Shared state
    // ================================================================
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid_a = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    GlobalPortID gid_b = GlobalPortID {
        sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };
    GlobalPortID gid_d = GlobalPortID {
        sid: StreamID { id: 3, compute_type: ComputeType_PMU }, pid: 0 };

    // PMU_A: rank=2, repeat=2
    ReconfigurableMemoryUnitConfig cfg_a = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    // PMU_B: rank=2, repeat=3
    ReconfigurableMemoryUnitConfig cfg_b = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 3, rank: 2, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    // PMU_D: rank=2, NO self-loop repeat (token goes external)
    ReconfigurableMemoryUnitConfig cfg_d = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(GlobalPortID gid, UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    // ================================================================
    // Path 1 connector: PMU_A data_out -> PMU_B data_in
    // ================================================================
    rule connect_a_to_b (a_out[1].notEmpty);
        ChannelMessage cm = unpack(a_out[1].first);
        a_out[1].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}) begin
            ChannelMessage forwarded = ChannelMessage {
                body: tagged Tag_Data tuple4(d, st, et, 0),
                id: gid_b
            };
            b_in[0].enq(pack(forwarded));
        end
    endrule

    // ================================================================
    // Path 2: External RepeatStatic logic on token path
    //
    // RepeatStatic behavior (from RepeatStatic.bsv):
    //   For each input token, output N copies:
    //     - First N-1: st=0, dealloc=False
    //     - Last:      st=input_st+1, dealloc=original_dealloc
    //
    // Repeat stage 1: N=2 (takes from d_out[0], outputs to fifo_r1_out)
    // Repeat stage 2: N=3 (takes from fifo_r1_out, outputs to fifo_r2_out)
    // Then fifo_r2_out feeds back to d_in[1] (PMU_D token_in)
    // ================================================================

    // --- Repeat stage 1 (N=2) ---
    Reg#(UInt#(8)) r1_count <- mkReg(0);
    Reg#(Bool) r1_active <- mkReg(False);
    Reg#(ChannelMessageBits) r1_saved <- mkRegU;

    rule r1_capture (!r1_active && d_out[0].notEmpty);
        r1_saved <= d_out[0].first;
        d_out[0].deq;
        r1_active <= True;
        r1_count <= 0;
    endrule

    rule r1_emit (r1_active);
        ChannelMessage cm = unpack(r1_saved);
        if (cm.body matches tagged Tag_Data {.inner_data, .st, .et, .*}
            &&& inner_data matches tagged Tag_Ref {.addr, .old_dealloc}) begin
            Bool is_last = (r1_count == 1); // N=2, last is index 1
            Data new_data = tagged Tag_Ref tuple2(addr, is_last ? old_dealloc : False);
            StopToken new_st = is_last ? st + 1 : 0;
            EndToken new_et = is_last ? et : 0;
            ChannelMessage out_cm = ChannelMessage {
                body: tagged Tag_Data tuple4(new_data, new_st, new_et, 0),
                id: cm.id
            };
            fifo_r1_out.enq(pack(out_cm));
            if (is_last)
                r1_active <= False;
            else
                r1_count <= r1_count + 1;
        end
    endrule

    // --- Repeat stage 2 (N=3) ---
    Reg#(UInt#(8)) r2_count <- mkReg(0);
    Reg#(Bool) r2_active <- mkReg(False);
    Reg#(ChannelMessageBits) r2_saved <- mkRegU;

    rule r2_capture (!r2_active && fifo_r1_out.notEmpty);
        r2_saved <= fifo_r1_out.first;
        fifo_r1_out.deq;
        r2_active <= True;
        r2_count <= 0;
    endrule

    rule r2_emit (r2_active);
        ChannelMessage cm = unpack(r2_saved);
        if (cm.body matches tagged Tag_Data {.inner_data, .st, .et, .*}
            &&& inner_data matches tagged Tag_Ref {.addr, .old_dealloc}) begin
            Bool is_last = (r2_count == 2); // N=3, last is index 2
            Data new_data = tagged Tag_Ref tuple2(addr, is_last ? old_dealloc : False);
            StopToken new_st = is_last ? st + 1 : 0;
            EndToken new_et = is_last ? et : 0;
            ChannelMessage out_cm = ChannelMessage {
                body: tagged Tag_Data tuple4(new_data, new_st, new_et, 0),
                id: cm.id
            };
            fifo_r2_out.enq(pack(out_cm));
            if (is_last)
                r2_active <= False;
            else
                r2_count <= r2_count + 1;
        end
    endrule

    // --- Feed repeated tokens back to PMU_D token_in ---
    rule feed_token_to_d (fifo_r2_out.notEmpty);
        ChannelMessage cm = unpack(fifo_r2_out.first);
        fifo_r2_out.deq;
        // Reset stage to 0 so PMU_D recognizes it via isMyRef
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}) begin
            ChannelMessage fixed = ChannelMessage {
                body: tagged Tag_Data tuple4(d, st, et, 0),
                id: gid_d
            };
            d_in[1].enq(pack(fixed));
        end
    endrule

    // ================================================================
    // Output drains with stop token printing
    // ================================================================
    Reg#(UInt#(32)) chain_count <- mkReg(0);
    Reg#(UInt#(32)) tokrpt_count <- mkReg(0);

    rule drain_chain_output (b_out[1].notEmpty);
        b_out[1].deq;
        ChannelMessage cm = unpack(b_out[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}) begin
            UInt#(32) word_in_tile = chain_count % fromInteger(valueOf(WORDS_PER_STREAM));
            $display("[cycle %0d] CHAIN out[%0d] word %0d: st=%0d",
                     cycle_ctr, chain_count, word_in_tile, st);
            chain_count <= chain_count + 1;
        end
    endrule

    rule drain_tokrpt_output (d_out[1].notEmpty);
        d_out[1].deq;
        ChannelMessage cm = unpack(d_out[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*}) begin
            UInt#(32) word_in_tile = tokrpt_count % fromInteger(valueOf(WORDS_PER_STREAM));
            $display("[cycle %0d] TOKRPT out[%0d] word %0d: st=%0d",
                     cycle_ctr, tokrpt_count, word_in_tile, st);
            tokrpt_count <= tokrpt_count + 1;
        end
    endrule

    // Drain token outputs that aren't part of the repeat chain
    rule drain_a_token (a_out[0].notEmpty);
        a_out[0].deq;
    endrule
    rule drain_b_token (b_out[0].notEmpty);
        b_out[0].deq;
    endrule

    // Drain PMU protocol ports for all PMUs
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_a_req; let _ <- pmu_a.pmu_out_req_space[d].get(); endrule
        rule drain_a_rsp; let _ <- pmu_a.pmu_out_rsp_space[d].get(); endrule
        rule drain_a_dealloc; let _ <- pmu_a.pmu_out_dealloc[d].get(); endrule
        rule drain_a_upd; let _ <- pmu_a.pmu_out_upd[d].get(); endrule
        rule drain_a_req_data; let _ <- pmu_a.pmu_out_req_data[d].get(); endrule

        rule drain_b_req; let _ <- pmu_b.pmu_out_req_space[d].get(); endrule
        rule drain_b_rsp; let _ <- pmu_b.pmu_out_rsp_space[d].get(); endrule
        rule drain_b_dealloc; let _ <- pmu_b.pmu_out_dealloc[d].get(); endrule
        rule drain_b_upd; let _ <- pmu_b.pmu_out_upd[d].get(); endrule
        rule drain_b_req_data; let _ <- pmu_b.pmu_out_req_data[d].get(); endrule

        rule drain_d_req; let _ <- pmu_d.pmu_out_req_space[d].get(); endrule
        rule drain_d_rsp; let _ <- pmu_d.pmu_out_rsp_space[d].get(); endrule
        rule drain_d_dealloc; let _ <- pmu_d.pmu_out_dealloc[d].get(); endrule
        rule drain_d_upd; let _ <- pmu_d.pmu_out_upd[d].get(); endrule
        rule drain_d_req_data; let _ <- pmu_d.pmu_out_req_data[d].get(); endrule
    end
    rule drain_a_noc (a_nb_out.notEmpty); a_nb_out.deq; endrule
    rule drain_b_noc (b_nb_out.notEmpty); b_nb_out.deq; endrule
    rule drain_d_noc (d_nb_out.notEmpty); d_nb_out.deq; endrule

    // ================================================================
    // Test FSM
    // ================================================================
    Reg#(UInt#(32)) gen_idx <- mkReg(0);

    function StopToken word_st(UInt#(32) i);
        if (i == 1) return 1;
        else if (i == 3) return 2;
        else return 0;
    endfunction

    UInt#(32) expected_chain_words = fromInteger(valueOf(WORDS_PER_STREAM)) * 2 * 3;
    UInt#(32) expected_tokrpt_words = fromInteger(valueOf(WORDS_PER_STREAM)) * 2 * 3;

    mkAutoFSM(seq
        $display("\n===== PMU Chain vs Token-Repeat Stop Token Test =====");
        $display("Path 1 (chain): PMU_A(rank=2, repeat=2) -> PMU_B(rank=2, repeat=3)");
        $display("Path 2 (tokrpt): PMU_D(rank=2, no repeat) -> Repeat(2) -> Repeat(3) -> PMU_D");
        $display("Input stream: 4 words with st=[0, 1, 0, 2]");
        $display("");

        // Configure all PMUs
        action
            a_id <= tagged Valid gid_a;
            pmu_a.set_new_config(tagged Valid cfg_a);
        endaction
        action
            b_id <= tagged Valid gid_b;
            pmu_b.set_new_config(tagged Valid cfg_b);
        endaction
        action
            d_id <= tagged Valid gid_d;
            pmu_d.set_new_config(tagged Valid cfg_d);
        endaction

        $display("[cycle %0d] All PMUs configured.", cycle_ctr);

        // Load data into PMU_A and PMU_D (same stream)
        for (gen_idx <= 0; gen_idx < fromInteger(valueOf(WORDS_PER_STREAM)); gen_idx <= gen_idx + 1)
            action
                StopToken st = word_st(gen_idx);
                a_in[0].enq(pack(make_tile(gid_a, gen_idx, st)));
                d_in[0].enq(pack(make_tile(gid_d, gen_idx, st)));
                $display("[cycle %0d] Loaded word %0d (st=%0d) into PMU_A and PMU_D",
                         cycle_ctr, gen_idx, st);
            endaction

        $display("[cycle %0d] Data loaded. Waiting for outputs...", cycle_ctr);

        // Wait for both paths to complete
        while ((chain_count < expected_chain_words || tokrpt_count < expected_tokrpt_words)
               && cycle_ctr < 50000)
            noAction;

        // Report results
        action
            $display("\n===== RESULTS =====");
            $display("Chain path:    %0d words emitted (expected %0d)",
                     chain_count, expected_chain_words);
            $display("Token-repeat:  %0d words emitted (expected %0d)",
                     tokrpt_count, expected_tokrpt_words);
            $display("");
            if (chain_count >= expected_chain_words && tokrpt_count >= expected_tokrpt_words)
                $display("All words received. Compare stop tokens above.");
            else
                $display("TIMEOUT at cycle %0d", cycle_ctr);
        endaction
    endseq);
endmodule
