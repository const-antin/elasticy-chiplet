import UnifiedMeta::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import StmtFSM::*;

// One real invocation with a registered feedback loop. Independently delay
// ctr_max End or the output End returning around the loop. No foreign SID or
// fabricated stale message is injected; test the predecessor's done contract.
module mkSelectInputCompletionTest(Empty);
    let sel <- mkUnifiedMeta(0);
    FIFOF#(ChannelMessageBits) trigger <- mkFIFOF;
    FIFOF#(ChannelMessageBits) counter <- mkFIFOF;
    FIFOF#(ChannelMessageBits) feedback <- mkSizedFIFOF(4);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) delay_counter <- mkReg(False);
    Reg#(Bool) got_end <- mkReg(False);
    Reg#(UInt#(32)) end_cycle <- mkReg(0);
    Reg#(Bool) got_data <- mkReg(False);
    Reg#(Bool) counter_closed <- mkReg(False);
    Reg#(Bool) feedback_closed <- mkReg(False);
    Reg#(Bool) counter_end_sent <- mkReg(False);

    function ChannelMessageBits endMsg();
        return pack(ChannelMessage {id: gid, body: tagged Tag_EndToken});
    endfunction
    function ChannelMessageBits dataMsg(Tile value);
        return pack(ChannelMessage {id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile value, 0, 0)});
    endfunction
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule timeout (cycle == 1000);
        $display("FAIL: Select input completion timeout"); $finish(1);
    endrule
    rule present_trigger;
        sel.recv[0].datain(trigger.first);
    endrule
    rule retire_trigger (sel.recv[0].accept);
        trigger.deq;
    endrule
    rule present_counter;
        sel.recv[2].datain(counter.first);
    endrule
    rule retire_counter (sel.recv[2].accept);
        if (channel_message_inner_stream_end(unpack(counter.first))) counter_closed <= True;
        counter.deq;
    endrule
    rule present_feedback (feedback.notEmpty);
        if (!channel_message_inner_stream_end(unpack(feedback.first))
            || delay_counter || cycle >= end_cycle + 32)
            sel.recv[1].datain(feedback.first);
    endrule
    rule retire_feedback (sel.recv[1].accept);
        if (channel_message_inner_stream_end(unpack(feedback.first))) feedback_closed <= True;
        feedback.deq;
    endrule
    rule return_output (sel.send[0].dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        if (cm.body matches tagged Tag_EndToken) begin
            got_end <= True;
            end_cycle <= cycle;
        end else if (cm.body matches tagged Tag_Data {.d, .st, .tst}) begin
            if (got_data || d != tagged Tag_Tile 0 || st != 0) begin
                $display("FAIL: Select output payload/count/stop"); $finish(1);
            end
            got_data <= True;
        end
        feedback.enq(raw);
        sel.send[0].ack;
    endrule
    rule close_counter (got_data && !counter_end_sent
                        && (!delay_counter || (got_end && cycle >= end_cycle + 32)));
        counter.enq(endMsg());
        counter_end_sent <= True;
    endrule
    mkAutoFSM(seq
        action
            let delayed <- $test$plusargs("delay-counter");
            delay_counter <= delayed;
            sel.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, ctr_max_input_idx: 2, feedback_input_idx: 1, output_idx: 0,
                init_data: 0, init_st: 0, init_t_st: 0, num_contexts: 1,
                index_output_idx: tagged Invalid }, gid.sid);
        endaction
        action trigger.enq(dataMsg(0)); counter.enq(dataMsg(1)); endaction
        trigger.enq(endMsg());
        await(got_end && sel.all_outputs_end_token_dequeued);
        action
            if (!counter_closed || !feedback_closed || trigger.notEmpty
                || counter.notEmpty || feedback.notEmpty) begin
                $display("FAIL: Select reports done before consuming input Ends counter=%0d feedback=%0d",
                         counter_closed, feedback_closed);
                $finish(1);
            end else begin
                $display("PASS: Select consumed all input Ends before reconfiguration delay_counter=%0d", delay_counter);
                sel.set_new_config(tagged Invalid, gid.sid);
                $finish(0);
            end
        endaction
    endseq);
endmodule
