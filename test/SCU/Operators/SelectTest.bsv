import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import TestBase::*;
import StmtFSM::*;

`include "src/SCU/Operators/Select.bsv"

module mkSelectSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    rule fin;
        test_success();
    endrule
endmodule

// Covers the trigger-driven design end to end: step 0 of every invocation
// reads `recv_trigger` (never `recv_feedback`), captures its end_token,
// and applies it to that same invocation's real last step (ctr_max-1,
// read from `recv_feedback`) -- no lookahead, no rank, no phantom index.
// Between invocations there's exactly one stale feedback tile to discard
// (skipped before the very first invocation, since nothing has been fed
// back yet). Two full invocations back to back off one static config,
// with the second trigger's et=1 correctly landing on invocation 2's
// real last step and nowhere else.
module mkSelectTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger(EndToken et);
        // Trigger payload/st are ignored by Select -- only et matters.
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, et, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        // Feedback's own et is ignored by Select -- only st/data matter.
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile resize(pack(v)), st, 0, 0),
            id: default_id
        });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_trigger if (trigger_fifo.notEmpty);
        sel.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule ack_trigger if (sel.recv_trigger.accept());
        trigger_fifo.deq();
    endrule

    rule send_feedback if (feedback_fifo.notEmpty);
        sel.recv_feedback.datain(feedback_fifo.first);
    endrule
    rule ack_feedback if (sel.recv_feedback.accept());
        feedback_fifo.deq();
    endrule

    rule drain_output if (sel.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        sel.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    function Action checkOutput(UInt#(16) expected_val, StopToken expected_st, EndToken expected_et, String label);
        action
            let {d, st, et} = extractMsg(output_fifo.first);
            if (d != tagged Tag_Tile resize(pack(expected_val)) || st != expected_st || et != expected_et) begin
                $display("ERROR [%s]: expected val=%d st=%d et=%d", label, expected_val, expected_st, expected_et);
                $display("  got: d=", fshow(d), " st=", fshow(st), " et=", fshow(et));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    mkAutoFSM(seq
        action
            sel.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0,
                feedback_input_idx: 1,
                output_idx: 0,
                ctr_max: 3,
                init_data: resize(pack(UInt#(16)'(100))),
                init_st: 0,
                init_t_st: 0
            }, my_sid);
        endaction

        // Invocation 1: trigger (et=0, not the last invocation), 2 real
        // feedback steps, then the stale feedback tile from invocation
        // 1's own last step (discarded before invocation 2's trigger).
        action trigger_fifo.enq(mkTrigger(0)); endaction
        action feedback_fifo.enq(mkFeedback(200, 1)); endaction
        action feedback_fifo.enq(mkFeedback(300, 1)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction // the stale tile to discard

        // Invocation 2 (the last one): trigger et=1 -- this is what must
        // land on invocation 2's real last step below, not on this
        // trigger's own step-0 output.
        action trigger_fifo.enq(mkTrigger(1)); endaction
        action feedback_fifo.enq(mkFeedback(400, 1)); endaction
        action feedback_fifo.enq(mkFeedback(500, 1)); endaction

        delay(80);

        checkOutput(100, 0, 0, "inv1 step0 (init, from trigger1)");
        checkOutput(200, 1, 0, "inv1 step1");
        checkOutput(300, 1, 0, "inv1 step2 (last step of inv1, but not the real end)");

        checkOutput(100, 0, 0, "inv2 step0 (init, from trigger2)");
        checkOutput(400, 1, 0, "inv2 step1");
        checkOutput(500, 1, 1, "inv2 step2 (real end, from trigger2's captured et)");

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra Select output after the real end");
                test_failure();
            end
            if (trigger_fifo.notEmpty || feedback_fifo.notEmpty) begin
                $display("ERROR: not all trigger/feedback tiles were consumed");
                test_failure();
            end
            if (!sel.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag not set after the real end_token was acked");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule
