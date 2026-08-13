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
// `recv_ctr_max` is read the same way at the same step 0 (a real
// per-invocation trip count delivered up front, not a per-step index
// stream -- see Select.bsv's module doc). Between invocations there's
// exactly one stale feedback tile to discard (skipped before the very
// first invocation, since nothing has been fed back yet). Two full
// invocations back to back off one static config, with the second
// trigger's et=1 correctly landing on invocation 2's real last step and
// nowhere else.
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

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        // One real tile per invocation -- this invocation's real trip
        // count (real per-invocation metadata, not derived from feedback).
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile resize(pack(v)), 0, 0, 0),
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
    FIFOF#(ChannelMessageBits) ctr_max_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_trigger if (trigger_fifo.notEmpty);
        sel.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule ack_trigger if (sel.recv_trigger.accept());
        trigger_fifo.deq();
    endrule

    rule send_ctr_max if (ctr_max_fifo.notEmpty);
        sel.recv_ctr_max.datain(ctr_max_fifo.first);
    endrule
    rule ack_ctr_max if (sel.recv_ctr_max.accept());
        ctr_max_fifo.deq();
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

    // The init-step output alone is broadcast across every tile lane (see
    // scalar_to_tile in Select.bsv/GH #9); real feedback-forwarded steps
    // above are unchanged single-lane values, so this needs its own check.
    function Action checkOutputInit(UInt#(16) expected_val, StopToken expected_st, EndToken expected_et, String label);
        action
            let {d, st, et} = extractMsg(output_fifo.first);
            if (d != tagged Tag_Tile scalar_to_tile(unpack(pack(expected_val))) || st != expected_st || et != expected_et) begin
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
                ctr_max_input_idx: 2,
                feedback_input_idx: 1,
                output_idx: 0,
                init_data: 100,
                init_st: 0,
                init_t_st: 0
            }, my_sid);
        endaction

        // Invocation 1: trigger (et=0, not the last invocation) + its own
        // real ctr_max=3, 2 real feedback steps, then the stale feedback
        // tile from invocation 1's own last step (discarded before
        // invocation 2's trigger).
        action trigger_fifo.enq(mkTrigger(0)); ctr_max_fifo.enq(mkCtrMax(3)); endaction
        action feedback_fifo.enq(mkFeedback(200, 1)); endaction
        action feedback_fifo.enq(mkFeedback(300, 1)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction // the stale tile to discard

        // Invocation 2 (the last one): trigger et=1 -- this is what must
        // land on invocation 2's real last step below, not on this
        // trigger's own step-0 output. Same ctr_max=3 as invocation 1
        // here (see mkSelectDynamicTripCountTest below for DIFFERENT
        // trip counts across invocations).
        action trigger_fifo.enq(mkTrigger(1)); ctr_max_fifo.enq(mkCtrMax(3)); endaction
        action feedback_fifo.enq(mkFeedback(400, 1)); endaction
        action feedback_fifo.enq(mkFeedback(500, 1)); endaction

        delay(80);

        checkOutputInit(100, 0, 0, "inv1 step0 (init, from trigger1)");
        checkOutput(200, 1, 0, "inv1 step1");
        checkOutput(300, 1, 0, "inv1 step2 (last step of inv1, but not the real end)");

        checkOutputInit(100, 0, 0, "inv2 step0 (init, from trigger2)");
        checkOutput(400, 1, 0, "inv2 step1");
        checkOutput(500, 1, 1, "inv2 step2 (real end, from trigger2's captured et)");

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra Select output after the real end");
                test_failure();
            end
            if (trigger_fifo.notEmpty || ctr_max_fifo.notEmpty || feedback_fifo.notEmpty) begin
                $display("ERROR: not all trigger/ctr_max/feedback tiles were consumed");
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

// The direct proof this is genuinely dynamic, not just wired-but-fixed:
// two invocations off the SAME static config with DIFFERENT real trip
// counts (4 then 2), each delivered via its own `ctr_max` tile. Confirms
// the shorter second invocation doesn't leak any state from the first
// (its own captured `ctr_max` correctly overrides the first's).
module mkSelectDynamicTripCountTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger(EndToken et);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, et, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile resize(pack(v)), 0, 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile resize(pack(v)), st, 0, 0),
            id: default_id
        });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) ctr_max_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_trigger if (trigger_fifo.notEmpty);
        sel.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule ack_trigger if (sel.recv_trigger.accept());
        trigger_fifo.deq();
    endrule

    rule send_ctr_max if (ctr_max_fifo.notEmpty);
        sel.recv_ctr_max.datain(ctr_max_fifo.first);
    endrule
    rule ack_ctr_max if (sel.recv_ctr_max.accept());
        ctr_max_fifo.deq();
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

    // The init-step output alone is broadcast across every tile lane (see
    // scalar_to_tile in Select.bsv/GH #9); real feedback-forwarded steps
    // above are unchanged single-lane values, so this needs its own check.
    function Action checkOutputInit(UInt#(16) expected_val, StopToken expected_st, EndToken expected_et, String label);
        action
            let {d, st, et} = extractMsg(output_fifo.first);
            if (d != tagged Tag_Tile scalar_to_tile(unpack(pack(expected_val))) || st != expected_st || et != expected_et) begin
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
                ctr_max_input_idx: 2,
                feedback_input_idx: 1,
                output_idx: 0,
                init_data: 100,
                init_st: 0,
                init_t_st: 0
            }, my_sid);
        endaction

        // Invocation 1: ctr_max=4 -- 3 real feedback steps, then 1 stale
        // tile to discard.
        action trigger_fifo.enq(mkTrigger(0)); ctr_max_fifo.enq(mkCtrMax(4)); endaction
        action feedback_fifo.enq(mkFeedback(10, 1)); endaction
        action feedback_fifo.enq(mkFeedback(20, 1)); endaction
        action feedback_fifo.enq(mkFeedback(30, 1)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction // stale, discarded

        // Invocation 2 (the last one): ctr_max=2 -- SHORTER than
        // invocation 1, proving the trip count is read fresh per
        // invocation, not held over from the previous one. Just 1 real
        // feedback step -- no stale tile to discard here: `compute`
        // latches `truly_done` on this same real last step (its trigger's
        // et=1) and stops firing from then on, so (matching
        // mkSelectTest's own final invocation above) the LAST
        // invocation's own leftover fold is never drained by Select --
        // harmless in a real hardware FIFO, unlike hwsim-df's DAM model.
        action trigger_fifo.enq(mkTrigger(1)); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action feedback_fifo.enq(mkFeedback(40, 1)); endaction

        delay(80);

        checkOutputInit(100, 0, 0, "inv1 step0 (init, ctr_max=4)");
        checkOutput(10, 1, 0, "inv1 step1");
        checkOutput(20, 1, 0, "inv1 step2");
        checkOutput(30, 1, 0, "inv1 step3 (last step of inv1, but not the real end)");

        checkOutputInit(100, 0, 0, "inv2 step0 (init, ctr_max=2 -- SHORTER than inv1)");
        checkOutput(40, 1, 1, "inv2 step1 (real end, from trigger2's captured et)");

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra Select output after the real end");
                test_failure();
            end
            if (trigger_fifo.notEmpty || ctr_max_fifo.notEmpty || feedback_fifo.notEmpty) begin
                $display("ERROR: not all trigger/ctr_max/feedback tiles were consumed");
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
