// Compare accepted input under blocked output, then validate every output across reconfiguration.
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;

module mkPMUStorageLimitTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));
    GlobalPortID gid = GlobalPortID { sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0 };
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(Bool) ragged <- mkReg(False);
    Reg#(Bool) partial <- mkReg(False);
    Reg#(Bool) passthrough <- mkReg(False);
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) slots <- mkReg(2);
    Reg#(UInt#(32)) chunk_length <- mkReg(2);
    Reg#(Bool) alternate <- mkReg(False);
    Reg#(Bool) gaps <- mkReg(False);
    Reg#(Bool) promotes <- mkReg(False);
    Reg#(StopToken) chunk_rank <- mkReg(1);
    Reg#(Bool) disabled <- mkReg(False);
    Reg#(Bool) bp <- mkReg(False);
    Reg#(Bool) empty <- mkReg(False);
    Reg#(UInt#(32)) repeats <- mkReg(1);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) end_sent <- mkReg(False);
    Reg#(Bool) end_seen <- mkReg(False);
    Reg#(UInt#(32)) first_out <- mkReg(0);
    Reg#(UInt#(32)) last_out <- mkReg(0);
    Reg#(UInt#(32)) epoch <- mkReg(0);
    Reg#(UInt#(32)) end_cycle <- mkReg(0);
    UInt#(32) ragged_period = chunk_length + chunk_length / 2 + chunk_length / 4;
    UInt#(32) ntiles = empty ? 0 : ragged ? 42 * ragged_period : (repeats > 8 ? 4 : chunk_length == 512 ? 32 : 128) * chunk_length - (partial ? 1 : 0);
    Bool use_general = disabled || ragged || (alternate && epoch == 1);
    Reg#(UInt#(32)) early_reads <- mkReg(0);
    UInt#(32) release_cycle = chunk_length == 512 ? 20000 : 2000;
    UInt#(32) pool_minimum = 6;
    for (Integer n = 2; n <= valueOf(FRAMES_PER_SET); n = n + 1)
        if (chunk_length == fromInteger(n))
            pool_minimum = fromInteger(6 + (valueOf(FRAMES_PER_SET) + n - 1) / n);
    Bool pooled = !use_general && !passthrough && chunk_length >= 2
                  && chunk_length <= fromInteger(valueOf(FRAMES_PER_SET))
                  && slots <= fromInteger(valueOf(SETS));
    UInt#(32) effective_slots = pooled ? max(slots, pool_minimum) : slots;
    // A general stream frees its slot at its final storage read; up to one set
    // of its tail may still wait in the PMU output buffer.
    UInt#(32) output_tail = (!pooled && !passthrough) ? fromInteger(valueOf(FRAMES_PER_SET)) : 0;
    rule sample_capacity (cycles + 1 == release_cycle);
        // Input/output transport FIFOs can hold one beat each outside the PMU.
        // Even allowing both, a blocked output must not admit extra live chunks.
        // Passthrough ignores storage_limit, so only bounded modes are checked.
        if (!passthrough && sent > effective_slots * chunk_length + output_tail + early_reads + 2)
            $fatal(1, "FAIL: storage limit exceeded slots=%0d n=%0d sent=%0d bound=%0d", slots, chunk_length, sent, effective_slots * chunk_length + output_tail + early_reads + 2);
        $display("CAPACITY: n=%0d slots=%0d disabled=%0d accepted=%0d", chunk_length, slots, disabled, sent);
    endrule
    // Independent conservation oracle: count externally accepted input and
    // only final-pass output, without trusting the DUT's capacity counters.
    rule check_live_payload (configured);
        UInt#(32) group_size = chunk_length * repeats;
        UInt#(32) in_group = received % group_size;
        UInt#(32) final_start = chunk_length * (repeats - 1);
        UInt#(32) freed = (received / group_size) * chunk_length
            + (in_group > final_start ? in_group - final_start : 0);
        if (!passthrough && sent > freed + effective_slots * chunk_length + output_tail + 2)
            $fatal(1, "FAIL: live payload exceeds capacity sent=%0d freed=%0d bound=%0d",
                   sent, freed, effective_slots * chunk_length + output_tail);
    endrule
    rule tick;
        cycles <= cycles + 1;

    endrule
    rule timeout_test (cycles == 1000000);
        $fatal(1, "FAIL: timeout epoch=%0d sent=%0d received=%0d end=%0d", epoch, sent, received, end_seen);
    endrule
    rule initialize (!initialized);
        let rag <- $test$plusargs("ragged"); ragged <= rag;
        let e1 <- $test$plusargs("early1");
        let e7 <- $test$plusargs("early7");
        early_reads <= e7 ? 7 : e1 ? 1 : 0;
        let pt <- $test$plusargs("passthrough"); passthrough <= pt;
        let pt_partial <- $test$plusargs("partial"); partial <= pt && pt_partial;
        let pr <- $test$plusargs("promotes");
        let rk2 <- $test$plusargs("rank2");
        promotes <= pr; chunk_rank <= rk2 ? 2 : 1;
        let s1 <- $test$plusargs("slots1");
        let s3 <- $test$plusargs("slots3");
        let n3 <- $test$plusargs("n3");
        let n4 <- $test$plusargs("n4");
        let n5 <- $test$plusargs("n5");
        let n6 <- $test$plusargs("n6");
        let n7 <- $test$plusargs("n7");
        let n8 <- $test$plusargs("n8");
        let n9 <- $test$plusargs("n9");
        let n32 <- $test$plusargs("n32");
        let n128 <- $test$plusargs("n128");
        let n16 <- $test$plusargs("n16");
        let n512 <- $test$plusargs("n512");
        let rpt2 <- $test$plusargs("repeat2");
        let rpt3 <- $test$plusargs("repeat3");
        let rpt255 <- $test$plusargs("repeat255");
        let rpt8 <- $test$plusargs("repeat8");
        let alt <- $test$plusargs("alternate");
        let gp <- $test$plusargs("gaps");
        chunk_length <= n512 ? 512 : n128 ? 128 : n32 ? 32 : n9 ? 9 : n16 ? 16 : n8 ? 8 : n7 ? 7 : n6 ? 6 : n5 ? 5 : n4 ? 4 : n3 ? 3 : 2;
        alternate <= alt; gaps <= gp;
        let s4 <- $test$plusargs("slots4");
        let s5 <- $test$plusargs("slots5");
        let s9 <- $test$plusargs("slots9");
        let s12 <- $test$plusargs("slots12");
        let s8 <- $test$plusargs("slots8");
        let s20 <- $test$plusargs("slots20");
        let s128 <- $test$plusargs("slots128");
        let d <- $test$plusargs("disabled");
        let b <- $test$plusargs("backpressure");
        let e <- $test$plusargs("empty");
        let r <- $test$plusargs("repeat");
        slots <= s128 ? 128 : s20 ? 20 : s12 ? 12 : s9 ? 9 : s8 ? 8 : s5 ? 5 : s4 ? 4 : s3 ? 3 : s1 ? 1 : 2;
        disabled <= d; bp <= b; empty <= e; repeats <= rpt255 ? 255 : rpt8 ? 8 : rpt3 ? 3 : rpt2 ? 2 : r ? 4 : 1;
        initialized <= True;
    endrule
    rule configure (initialized && !configured);
        my_id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: use_general ? 0 : truncate(chunk_length), passthrough: passthrough, rank: chunk_rank,
            data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
            storage_limit: slots, evict_priority: tagged Valid 4,
            accum_rank: tagged Invalid, parallel: tagged Invalid,
            repeat_cfg: RepeatConfig {count: passthrough ? 0 : truncate(repeats), rank: chunk_rank, promotes: promotes},
            accum_reduces_t_st_level: False, token_promotes_t_st_level: False
        });
        configured <= True;
    endrule
    rule produce (configured && cycles >= 700 && sent < ntiles && (!gaps || cycles % 37 < 19));
        UInt#(32) in_period = sent % ragged_period + 1;
        Bool boundary = ragged ? (in_period == chunk_length || in_period == chunk_length + chunk_length / 2 || in_period == ragged_period)
                               : sent % chunk_length + 1 == chunk_length;
        StopToken st = sent + 1 == ntiles ? (partial ? 0 : chunk_rank + 3) : (boundary ? chunk_rank : 0);
        ins[0].enq(pack(ChannelMessage {id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(epoch * 8192 + sent)), st, truncate(sent % 4))}));
        sent <= sent + 1;
    endrule
    rule send_end (configured && cycles >= 700 && sent == ntiles && !end_sent);
        ins[0].enq(pack(ChannelMessage {id: gid, body: tagged Tag_EndToken}));
        end_sent <= True;
    endrule
    rule consume (configured && (cycles >= release_cycle || received < early_reads) && (!bp || (cycles % 5 != 0 && cycles % 7 != 0 && cycles % 251 < 180)));
        ChannelMessage msg = unpack(outs[1].first); outs[1].deq;
        if (msg.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            UInt#(32) want = epoch * 8192 + (received / (chunk_length * repeats)) * chunk_length + received % chunk_length;
            UInt#(32) got = unpack(truncate(pack(tile)));
            if (got != want || end_seen || received >= ntiles * repeats)
                $fatal(1, "FAIL: payload epoch=%0d output=%0d got=%0d want=%0d", epoch, received, got, want);
            UInt#(32) in_period = received % ragged_period + 1;
            Bool chunk_end = ragged ? (in_period == chunk_length || in_period == chunk_length + chunk_length / 2 || in_period == ragged_period)
                                   : received % chunk_length + 1 == chunk_length;
            Bool final_repeat = (received / chunk_length) % repeats + 1 == repeats;
            StopToken want_st = !chunk_end ? 0 : chunk_rank
                + (final_repeat && promotes ? 1 : 0)
                + (received + 1 == ntiles * repeats ? 3 : 0);
            if (partial && received + 1 == ntiles) want_st = 0;
            TileSt want_tst = truncate(((received / (chunk_length * repeats)) * chunk_length + received % chunk_length) % 4);
            if (st != want_st || tst != want_tst)
                $fatal(1, "FAIL: stop output=%0d st=%0d want=%0d tst=%0d", received, st, want_st, tst);
            if (received == 0) first_out <= cycles;
            last_out <= cycles; received <= received + 1;
        end else if (msg.body matches tagged Tag_EndToken) begin
            if (end_seen || received != ntiles * repeats) $fatal(1, "FAIL: early/duplicate End received=%0d", received);
            end_seen <= True; end_cycle <= cycles;
        end else $fatal(1, "FAIL: unexpected output");
    endrule
    rule reject_token (outs[0].notEmpty); $fatal(1, "FAIL: external token"); endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req; let x <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp; let x <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_free; let x <- rmu.pmu_out_dealloc[d].get(); endrule
        rule drain_upd; let x <- rmu.pmu_out_upd[d].get(); endrule
        rule drain_data; let x <- rmu.pmu_out_req_data[d].get(); endrule
    end
    rule drain_noc; nb_out.deq; endrule
    rule next_epoch (end_seen && cycles > end_cycle + 1);
        $display("RESULT: epoch=%0d slots=%0d n=%0d disabled=%0d bp=%0d repeat=%0d count=%0d first=%0d last=%0d", epoch, slots, chunk_length, use_general, bp, repeats, received, first_out, last_out);
        if (epoch == 2) begin $display("PASS: payloads, stops, End, and three configurations"); $finish(0); end
        else begin
            epoch <= epoch + 1; configured <= False; sent <= 0; received <= 0;
            end_sent <= False; end_seen <= False; first_out <= 0; last_out <= 0;
        end
    endrule
endmodule
