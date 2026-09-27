import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;

// Compare the compiler's closed identity loop (count=1, promotes=False) with
// an unchanged routed count=0 loop. Arithmetic End flush is a separate case.
module mkPMUIdentityFeedbackCase#(Bool internal_loop, Bool accum, Bool pooled)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) ni <- mkFIFOF;
    FIFOF#(ChannelMessageBits) no <- mkFIFOF;
    FIFOF#(ChannelMessageBits) refs <- mkSizedFIFOF(4);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid gid);
    let unit <- mkMemoryUnit(ins, outs, id, 0, 0, 0, ni, no, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) data_end <- mkReg(False);
    Reg#(Bool) token_end <- mkReg(False);
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 5000) begin $display("FAIL: identity feedback timeout"); $finish(1); end
    endrule
    rule configure (!configured);
        unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: pooled ? 4 : 0, passthrough: False, rank: accum ? 1 : 3,
            data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
            storage_limit: 5, evict_priority: tagged Invalid,
            accum_rank: accum ? tagged Valid 3 : tagged Invalid,
            repeat_cfg: RepeatConfig {count: internal_loop ? 1 : 0, rank: accum ? 1 : 3, promotes: False},
            parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False});
        configured <= True;
    endrule
    rule send (configured && cycle > 8 && sent <= 8);
        ChannelMessage cm = ChannelMessage {id: gid, body: tagged Tag_EndToken};
        if (sent < 8) begin
            Tile tile = unpack('1); // scalar1 arithmetic: -1 + -1 wraps to zero
            StopToken st = sent % 4 == 3 ? (accum ? 1 : 3) : 0;
            cm.body = tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 7);
        end
        ins[0].enq(pack(cm)); sent <= sent + 1;
    endrule
    rule capture_ref (outs[0].notEmpty && (internal_loop || cycle % 2 != 0));
        ChannelMessage cm = unpack(outs[0].first); outs[0].deq;
        if (internal_loop) begin $display("FAIL: internal reference leaked"); $finish(1); end
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Ref {.addr, .*})
            cm.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr, True), st, tst);
        if (channel_message_inner_stream_end(cm)) begin
            if (token_end) begin $display("FAIL: duplicate reference End"); $finish(1); end
            token_end <= True;
        end
        refs.enq(pack(cm));
    endrule
    rule return_ref (!internal_loop && refs.notEmpty && cycle % 2 == 0);
        ins[1].enq(refs.first); refs.deq;
    endrule
    rule receive_data (outs[1].notEmpty && cycle % 4 == 0);
        ChannelMessage cm = unpack(outs[1].first); outs[1].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            Tile expected = accum ? unpack(0) : unpack('1);
            StopToken expected_st = received % 4 == 3 ? (accum ? 2 : 3) : 0;
            if (data_end || tile != expected || st != expected_st || tst != 7) begin
                $display("FAIL: payload or marker mismatch idx=%0d st=%0d tst=%0d", received, st, tst); $finish(1);
            end
            received <= received + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (data_end || received != (accum ? 4 : 8)) begin $display("FAIL: early or duplicate data End"); $finish(1); end
            data_end <= True;
        end else begin $display("FAIL: unexpected data tag"); $finish(1); end
    endrule
    rule done (data_end && unit.all_outputs_end_token_dequeued);
        if (!internal_loop && !token_end) begin $display("FAIL: missing reference End"); $finish(1); end
        $display("PASS: identity feedback internal=%0d accum=%0d payload/st/t_st/End/completion", internal_loop, accum);
        $finish(0);
    endrule
endmodule
module mkPMUIdentityInternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(True,False,False); endmodule
module mkPMUIdentityExternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(False,False,False); endmodule
module mkPMUIdentityAccumInternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(True,True,False); endmodule
module mkPMUIdentityAccumExternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(False,True,False); endmodule
module mkPMUIdentityPoolInternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(True,False,True); endmodule
module mkPMUIdentityPoolExternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(False,False,True); endmodule
module mkPMUIdentityPoolAccumInternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(True,True,True); endmodule
module mkPMUIdentityPoolAccumExternalTest(Empty); let m <- mkPMUIdentityFeedbackCase(False,True,True); endmodule
