import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;

// Production groups use CReg pipeline FIFOs, unlike earlier RMU fixtures.
// Output forwarding must overlap input acceptance without observing/dequeuing
// the accepted input from both conflict_free consumer rules.
module mkRMUPipelineConflictCase#(Integer data_idx, Bool external_token, Bool backpressure, Bool passthrough)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) ni <- mkFIFOF;
    FIFOF#(ChannelMessageBits) no <- mkFIFOF;
    FIFOF#(ChannelMessageBits) loopback <- mkSizedFIFOF(4);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_PMU}, pid: 0};
    GlobalPortID unrelated = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid gid);
    let unit <- mkMemoryUnit(inputs, outputs, id, 0, 0, 0, ni, no, replicate(False));
    Integer data_out = external_token ? 1-data_idx : data_idx;
    Integer token_out = 1-data_out;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) pass_sent <- mkReg(0);
    Reg#(UInt#(32)) pass_received <- mkReg(0);
    Reg#(Bool) data_end <- mkReg(False);
    Reg#(Bool) token_end <- mkReg(False);
    Reg#(UInt#(8)) settled <- mkReg(0);
    rule tick;
        cycle <= cycle+1;
        unit.offchip_read_credit_grant(True);
        unit.offchip_write_credit_grant(True);
    endrule
    rule timeout (cycle == 20000);
            $display("FAIL: pipeline RMU timeout sent=%0d received=%0d pass=%0d end=%0d", sent, received, pass_received, data_end);
            $finish(1);
    endrule
    rule configure (!configured);
        unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: 128, passthrough: passthrough, rank: 1,
            data_input_idx: fromInteger(data_idx), token_input_idx: fromInteger(1-data_idx),
            token_output_idx: fromInteger(token_out), data_output_idx: fromInteger(data_out),
            storage_limit: 128, evict_priority: tagged Invalid, accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig {count: (external_token || passthrough) ? 0 : 1, rank: 1, promotes: False},
            parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False});
        configured <= True;
    endrule
    rule send (configured && cycle > 8 && sent <= 128);
        ChannelMessage cm = ChannelMessage {id: gid, body: tagged Tag_EndToken};
        if (sent < 128) cm.body = tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(sent)), 1, 0);
        inputs[data_idx].enq(pack(cm));
        sent <= sent+1;
    endrule
    rule pass_send (configured && cycle > 8 && pass_sent < 128);
        inputs[2].enq(pack(ChannelMessage {id: unrelated,
            body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(pass_sent)), 3, 2)}));
        pass_sent <= pass_sent+1;
    endrule
    rule pass_drain (outputs[2].notEmpty && (!backpressure || cycle % 3 == 0));
        ChannelMessage cm = unpack(outputs[2].first);
        outputs[2].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            UInt#(32) payload = unpack(truncate(pack(tile)));
            if (payload != pass_received || st != 3 || tst != 2 || cm.id != unrelated) begin
                $display("FAIL: unrelated passthrough order or metadata"); $finish(1);
            end
        end else begin $display("FAIL: unrelated passthrough tag"); $finish(1); end
        pass_received <= pass_received+1;
    endrule
    // Routed reference feedback has a clock boundary, not a combinational loop.
    rule capture_ref (outputs[token_out].notEmpty && (!external_token || cycle % 2 == 0));
        ChannelMessage cm = unpack(outputs[token_out].first);
        outputs[token_out].deq;
        if (!external_token) begin $display("FAIL: internal token leaked"); $finish(1); end
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Ref {.addr, .*})
            cm.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr, True), st, tst);
        if (channel_message_inner_stream_end(cm)) begin
            if (token_end) begin $display("FAIL: duplicate token End"); $finish(1); end
            token_end <= True;
        end
        loopback.enq(pack(cm));
    endrule
    rule return_ref (external_token && loopback.notEmpty && cycle % 2 != 0);
        inputs[data_out].enq(loopback.first);
        loopback.deq;
    endrule
    rule drain_data (outputs[data_out].notEmpty && (!backpressure || cycle % 4 == 0));
        ChannelMessage cm = unpack(outputs[data_out].first);
        outputs[data_out].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            UInt#(32) payload = unpack(truncate(pack(tile)));
            if (payload != received || received >= 128 || st != 1 || tst != 0 || data_end) begin
                $display("FAIL: data order/metadata expected=%0d got=%0d st=%0d tst=%0d", received, payload, st, tst); $finish(1);
            end
            received <= received+1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (data_end || received != 128) begin $display("FAIL: data End ordering"); $finish(1); end
            data_end <= True;
        end else begin $display("FAIL: unexpected data tag"); $finish(1); end
    endrule
    rule finish (data_end && received == 128 && pass_received == 128 && (!external_token || token_end));
        settled <= settled+1;
        if (settled == 32) begin
            $display("PASS: RMU production pipeline overlap data_idx=%0d external=%0d backpressure=%0d", data_idx, pack(external_token), pack(backpressure));
            $finish(0);
        end
    endrule
endmodule
module mkRMUPipelineInternal0Test(Empty); mkRMUPipelineConflictCase(0, False, True, False); endmodule
module mkRMUPipelineInternal1Test(Empty); mkRMUPipelineConflictCase(1, False, True, False); endmodule
module mkRMUPipelineExternal0Test(Empty); mkRMUPipelineConflictCase(0, True, False, False); endmodule
module mkRMUPipelineExternal1Test(Empty); mkRMUPipelineConflictCase(1, True, True, False); endmodule

module mkRMUPipelinePassthrough0Test(Empty); mkRMUPipelineConflictCase(0, False, True, True); endmodule
module mkRMUPipelinePassthrough1Test(Empty); mkRMUPipelineConflictCase(1, False, True, True); endmodule
