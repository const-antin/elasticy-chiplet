// Preserve deferred accumulation reads and blocked-output capacity.
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;

module mkPMUAccumRetentionTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) loop_delay <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));
    GlobalPortID gid = GlobalPortID { sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0 };
    Reg#(UInt#(32)) cycles <- mkReg(0);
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
    Reg#(Bool) external_loop <- mkReg(False);
    Reg#(UInt#(32)) external_iteration <- mkReg(0);
    Reg#(Bool) reduces <- mkReg(False);
    Reg#(UInt#(32)) first_in <- mkReg(0);
    Reg#(UInt#(32)) last_in <- mkReg(0);
    Reg#(Bool) batch <- mkReg(False);
    Reg#(Bool) capacity <- mkReg(False);
    Reg#(UInt#(32)) early_reads <- mkReg(0);
    Reg#(Bool) collected_end <- mkReg(False);
    FIFOF#(ChannelMessageBits) retained <- mkSizedFIFOF(32);
    rule sample_capacity (capacity && cycles == 999);
        $display("CAPACITY: n=%0d slots=%0d disabled=%0d accepted=%0d", chunk_length, slots, disabled, sent);
    endrule
    UInt#(32) ntiles = empty ? 0 : (batch ? 16 : 128) * chunk_length;
    UInt#(32) output_count = empty ? 0 : (batch ? 16 : 128) * repeats;
    Bool use_general = disabled || (alternate && epoch == 1);
    rule tick;
        cycles <= cycles + 1;

    endrule
    rule timeout_test (cycles == 100000);
        $fatal(1, "FAIL: timeout epoch=%0d sent=%0d received=%0d end=%0d", epoch, sent, received, end_seen);
    endrule
    rule initialize (!initialized);
        let early <- $test$plusargs("early7"); early_reads <= early ? 7 : 0;
        let ba <- $test$plusargs("batch"); batch <= ba;
        let ca <- $test$plusargs("capacity"); capacity <= ca;
        let ex <- $test$plusargs("external"); external_loop <= ex || ba;
        let rd <- $test$plusargs("reduces"); reduces <= rd;
        let pr <- $test$plusargs("promotes");
        let rk2 <- $test$plusargs("rank2");
        promotes <= pr; chunk_rank <= rk2 ? 2 : 1;
        let s3 <- $test$plusargs("slots3");
        let n3 <- $test$plusargs("n3");
        let n4 <- $test$plusargs("n4");
        let n5 <- $test$plusargs("n5");
        let n6 <- $test$plusargs("n6");
        let n7 <- $test$plusargs("n7");
        let n8 <- $test$plusargs("n8");
        let n16 <- $test$plusargs("n16");
        let rpt2 <- $test$plusargs("repeat2");
        let rpt3 <- $test$plusargs("repeat3");
        let rpt8 <- $test$plusargs("repeat8");
        let alt <- $test$plusargs("alternate");
        let gp <- $test$plusargs("gaps");
        chunk_length <= n16 ? 16 : n8 ? 8 : n7 ? 7 : n6 ? 6 : n5 ? 5 : n4 ? 4 : n3 ? 3 : 2;
        alternate <= alt; gaps <= gp;
        let s4 <- $test$plusargs("slots4");
        let s8 <- $test$plusargs("slots8");
        let s20 <- $test$plusargs("slots20");
        let s128 <- $test$plusargs("slots128");
        let d <- $test$plusargs("disabled");
        let b <- $test$plusargs("backpressure");
        let e <- $test$plusargs("empty");
        let r <- $test$plusargs("repeat");
        slots <= s128 ? 128 : s20 ? 20 : s8 ? 8 : s4 ? 4 : s3 ? 3 : 2;
        disabled <= d; bp <= b; empty <= e; repeats <= rpt8 ? 8 : rpt3 ? 3 : rpt2 ? 2 : r ? 4 : 1;
        initialized <= True;
    endrule
    rule configure (initialized && !configured);
        my_id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: use_general ? 0 : truncate(chunk_length), passthrough: False, rank: chunk_rank,
            data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
            storage_limit: slots, evict_priority: tagged Valid 4,
            accum_rank: tagged Valid 2, parallel: tagged Invalid,
            repeat_cfg: RepeatConfig {count: external_loop ? 0 : truncate(repeats), rank: chunk_rank, promotes: promotes},
            accum_reduces_t_st_level: reduces, token_promotes_t_st_level: False
        });
        configured <= True;
    endrule
    rule produce (configured && cycles >= 700 && sent < ntiles && (!gaps || cycles % 37 < 19));
        StopToken st = sent + 1 == ntiles ? chunk_rank + 3 : (sent % chunk_length + 1 == chunk_length ? chunk_rank : 0);
        ins[0].enq(pack(ChannelMessage {id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(epoch * 8192 + sent)), st, truncate(sent % 4))}));
        if (sent == 0) first_in <= cycles;
        last_in <= cycles;
        sent <= sent + 1;
    endrule
    rule send_end (configured && cycles >= 700 && sent == ntiles && !end_sent);
        ins[0].enq(pack(ChannelMessage {id: gid, body: tagged Tag_EndToken}));
        end_sent <= True;
    endrule
    rule consume (configured && (!capacity || cycles >= 1000 || (cycles >= 850 && received < early_reads)) && (!bp || (cycles % 5 != 0 && cycles % 7 != 0 && cycles % 251 < 180)));
        ChannelMessage msg = unpack(outs[1].first); outs[1].deq;
        if (msg.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            UInt#(32) base_value = epoch * 8192 + (received / repeats) * chunk_length;
            Bit#(32) want_bits = 0;
            for (Integer lane = 0; lane < 8; lane = lane + 1) begin
                UInt#(4) lane_sum = 0;
                for (Integer j = 0; j < 16; j = j + 1)
                    if (fromInteger(j) < chunk_length)
                        lane_sum = lane_sum + truncate((base_value + fromInteger(j)) >> (lane * 4));
                want_bits = want_bits | (zeroExtend(pack(lane_sum)) << (lane * 4));
            end
            UInt#(32) want = unpack(want_bits);
            UInt#(32) got = unpack(truncate(pack(tile)));
            if (got != want || end_seen || received >= output_count)
                $fatal(1, "FAIL: payload epoch=%0d output=%0d got=%0d want=%0d", epoch, received, got, want);
            Bool final_repeat = received % repeats + 1 == repeats;
            StopToken want_st = (final_repeat && promotes ? 1 : 0)
                + (received + 1 == output_count ? 3 : 0);
            UInt#(32) last_input = (received / repeats + 1) * chunk_length - 1;
            TileSt natural_tst = truncate(last_input % 4);
            TileSt want_tst = reduces && natural_tst != 0 ? natural_tst - 1 : natural_tst;
            if (st != want_st || tst != want_tst)
                $fatal(1, "FAIL: stop output=%0d st=%0d want=%0d tst=%0d", received, st, want_st, tst);
            if (received == 0) first_out <= cycles;
            last_out <= cycles; received <= received + 1;
        end else if (msg.body matches tagged Tag_EndToken) begin
            if (end_seen || received != output_count) $fatal(1, "FAIL: early/duplicate End received=%0d", received);
            end_seen <= True; end_cycle <= cycles;
        end else $fatal(1, "FAIL: unexpected output");
    endrule
    rule capture_retained (batch && outs[0].notEmpty);
        ChannelMessage msg = unpack(outs[0].first);
        retained.enq(outs[0].first); outs[0].deq;
        if (msg.body matches tagged Tag_EndToken) collected_end <= True;
    endrule
    rule replay_retained (batch && collected_end);
        ChannelMessage msg = unpack(retained.first);
        if (msg.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Ref {.ref_v, .dealloc}) begin
            Bool final_iteration = external_iteration + 1 == repeats;
            msg.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(ref_v, final_iteration),
                final_iteration ? st : 0, tst);
            external_iteration <= final_iteration ? 0 : external_iteration + 1;
            if (final_iteration) retained.deq;
        end else retained.deq;
        loop_delay.enq(pack(msg));
    endrule
    rule loop_token (!batch && outs[0].notEmpty);
        if (!external_loop) $fatal(1, "FAIL: external token");
        ChannelMessage msg = unpack(outs[0].first);
        if (msg.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Ref {.ref_v, .dealloc}) begin
            Bool final_iteration = external_iteration + 1 == repeats;
            msg.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(ref_v, final_iteration),
                final_iteration ? st : 0, tst);
            external_iteration <= final_iteration ? 0 : external_iteration + 1;
            if (final_iteration) outs[0].deq;
        end else outs[0].deq;
        loop_delay.enq(pack(msg));
    endrule
    rule return_loop_token; ins[1].enq(loop_delay.first); loop_delay.deq; endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req; let x <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp; let x <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_free; let x <- rmu.pmu_out_dealloc[d].get(); endrule
        rule drain_upd; let x <- rmu.pmu_out_upd[d].get(); endrule
        rule drain_data; let x <- rmu.pmu_out_req_data[d].get(); endrule
    end
    rule drain_noc; nb_out.deq; endrule
    rule next_epoch (end_seen && cycles > end_cycle + 1);
        $display("INPUT: epoch=%0d count=%0d first=%0d last=%0d", epoch, ntiles, first_in, last_in);
        $display("RESULT: epoch=%0d slots=%0d n=%0d disabled=%0d bp=%0d repeat=%0d count=%0d first=%0d last=%0d", epoch, slots, chunk_length, use_general, bp, repeats, received, first_out, last_out);
        if (epoch == 2) begin $display("PASS: payloads, stops, End, and three configurations"); $finish(0); end
        else begin
            epoch <= epoch + 1; configured <= False; collected_end <= False; sent <= 0; received <= 0;
            end_sent <= False; end_seen <= False; first_out <= 0; last_out <= 0;
        end
    endrule
endmodule
