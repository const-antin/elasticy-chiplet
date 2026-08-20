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
// reads `recv_trigger` (never `recv_feedback`) purely to START that
// invocation -- no lookahead, no rank, no phantom index, and no end-token
// field to capture, since the stream's end is a separate message.
// `recv_ctr_max` is read the same way at the same step 0 (a real
// per-invocation trip count delivered up front, not a per-step index
// stream -- see Select.bsv's module doc). After every invocation there's
// exactly one stale feedback tile to discard (skipped only before the very
// first, since nothing has been fed back yet). Two full invocations back to
// back off one static config, with a single terminal Tag_EndToken emitted
// after the trigger stream ends and both invocations have retired.
module mkSelectTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger();
        // Trigger payload/st are ignored by Select -- only its ARRIVAL
        // matters now (it starts one invocation), since the stream's end
        // is a separate message rather than a field on this tile.
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        // One real tile per invocation -- this invocation's real trip
        // count (real per-invocation metadata, not derived from feedback).
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        // Only st/data matter to Select.
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), st, 0),
            id: default_id
        });
    endfunction

    // Each input stream's end is its own standalone message.
    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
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

    function Tuple2#(Data, StopToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .*}: return tuple2(d, st);
            default: return tuple2(?, ?);
        endcase
    endfunction

    function Action checkOutput(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile resize(pack(expected_val)) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    // The init-step output alone is broadcast across every tile lane (see
    // scalar_to_tile in Select.bsv/GH #9); real feedback-forwarded steps
    // above are unchanged single-lane values, so this needs its own check.
    function Action checkOutputInit(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected init val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile scalar_to_tile(unpack(pack(expected_val))) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    // Replaces the old "et=1 on the last real output" assertion.
    function Action checkEnd(String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected Select's terminal end token, got: ", label, fshow(cm.body));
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
                init_t_st: 0,
                num_contexts: 1
            }, my_sid);
        endaction

        // Invocation 1: trigger + its own real ctr_max=3, 2 real feedback
        // steps, then the stale feedback tile from invocation 1's own last
        // step (discarded before invocation 2's trigger).
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(3)); endaction
        action feedback_fifo.enq(mkFeedback(200, 1)); endaction
        action feedback_fifo.enq(mkFeedback(300, 1)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction // the stale tile to discard

        // Invocation 2 (the last one, though nothing in its trigger says
        // so). Same ctr_max=3 as invocation 1 here -- see
        // mkSelectDynamicTripCountTest below for DIFFERENT trip counts.
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(3)); endaction
        action feedback_fifo.enq(mkFeedback(400, 1)); endaction
        action feedback_fifo.enq(mkFeedback(500, 1)); endaction

        // Invocation 2 owes a stale-tile discard exactly like invocation 1
        // did. Under the old inline end token this was skipped, because the
        // trigger's et=1 told Select at step 0 that it was terminal; that
        // is no longer knowable, so the terminal invocation retires by the
        // same path as every other one.
        action feedback_fifo.enq(mkFeedback(998, 9)); endaction

        // Now every input stream ends, each with its own message.
        action
            trigger_fifo.enq(mkEnd());
            ctr_max_fifo.enq(mkEnd());
            feedback_fifo.enq(mkEnd());
        endaction

        delay(80);

        checkOutputInit(100, 0, "inv1 step0 (init, from trigger1)");
        checkOutput(200, 1, "inv1 step1");
        checkOutput(300, 1, "inv1 step2 (last step of inv1)");

        checkOutputInit(100, 0, "inv2 step0 (init, from trigger2)");
        checkOutput(400, 1, "inv2 step1");
        checkOutput(500, 1, "inv2 step2 (last real step overall)");

        // Only now, after the trigger stream ended AND both invocations'
        // stale tiles were discarded, does Select emit its own end.
        checkEnd("terminal end token");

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

    function ChannelMessageBits mkTrigger();
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), st, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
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

    function Tuple2#(Data, StopToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .*}: return tuple2(d, st);
            default: return tuple2(?, ?);
        endcase
    endfunction

    function Action checkOutput(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile resize(pack(expected_val)) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    // The init-step output alone is broadcast across every tile lane (see
    // scalar_to_tile in Select.bsv/GH #9); real feedback-forwarded steps
    // above are unchanged single-lane values, so this needs its own check.
    function Action checkOutputInit(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected init val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile scalar_to_tile(unpack(pack(expected_val))) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    // Replaces the old "et=1 on the last real output" assertion.
    function Action checkEnd(String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected Select's terminal end token, got: ", label, fshow(cm.body));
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
                init_t_st: 0,
                num_contexts: 1
            }, my_sid);
        endaction

        // Invocation 1: ctr_max=4 -- 3 real feedback steps, then 1 stale
        // tile to discard.
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(4)); endaction
        action feedback_fifo.enq(mkFeedback(10, 1)); endaction
        action feedback_fifo.enq(mkFeedback(20, 1)); endaction
        action feedback_fifo.enq(mkFeedback(30, 1)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction // stale, discarded

        // Invocation 2 (the last one): ctr_max=2 -- SHORTER than
        // invocation 1, proving the trip count is read fresh per
        // invocation, not held over from the previous one. Just 1 real
        // feedback step, then its own stale tile: the terminal invocation
        // no longer short-circuits its discard, because nothing tells
        // Select at step 0 that this invocation is the last.
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action feedback_fifo.enq(mkFeedback(40, 1)); endaction
        action feedback_fifo.enq(mkFeedback(998, 9)); endaction // stale, discarded

        action
            trigger_fifo.enq(mkEnd());
            ctr_max_fifo.enq(mkEnd());
            feedback_fifo.enq(mkEnd());
        endaction

        delay(80);

        checkOutputInit(100, 0, "inv1 step0 (init, ctr_max=4)");
        checkOutput(10, 1, "inv1 step1");
        checkOutput(20, 1, "inv1 step2");
        checkOutput(30, 1, "inv1 step3 (last step of inv1)");

        checkOutputInit(100, 0, "inv2 step0 (init, ctr_max=2 -- SHORTER than inv1)");
        checkOutput(40, 1, "inv2 step1 (last real step overall)");

        checkEnd("terminal end token");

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

// == Multi-context (num_contexts=2) round-robin test ==
// Bluesim mirror of hwsim-df's `select_two_contexts_interleave_round_robin`
// (see Select.bsv's "Multiple control contexts" doc section): one round of
// two interleaved invocations, ctr_max=3 each. Output slot k belongs to
// context k mod 2 and feedback message k is the fold of output k, so both
// mod-2 owners walk in lockstep:
//   slot0 ctx0 step0 (init)   slot1 ctx1 step0 (init)
//   slot2 ctx0 step1 (fb 200) slot3 ctx1 step1 (fb 300)
//   slot4 ctx0 step2 (fb 400) slot5 ctx1 step2 (fb 500)
// slot5 is the globally-last real output, but no trigger announced that in
// advance, so neither context is treated as the special final one: BOTH
// stale folds (of slot4 and slot5) are discarded. The operator emits ONE
// terminal Tag_EndToken after the trigger stream ended and every context
// drained -- not one per context, and not attached to slot5.
module mkSelectMultiContextTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger();
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), st, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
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

    function Tuple2#(Data, StopToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .*}: return tuple2(d, st);
            default: return tuple2(?, ?);
        endcase
    endfunction

    function Action checkOutput(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile resize(pack(expected_val)) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    function Action checkOutputInit(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected init val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile scalar_to_tile(unpack(pack(expected_val))) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    // Replaces the old "et=1 on the last real output" assertion.
    function Action checkEnd(String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected Select's terminal end token, got: ", label, fshow(cm.body));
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
                init_t_st: 0,
                num_contexts: 2
            }, my_sid);
        endaction

        // One trigger + ctr_max pair per context, in mod-2 arrival order.
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(3)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(3)); endaction

        // Feedback message k = fold of output k (owner: ctx k mod 2).
        action feedback_fifo.enq(mkFeedback(200, 1)); endaction // fold(out0) -> ctx0 step1
        action feedback_fifo.enq(mkFeedback(300, 1)); endaction // fold(out1) -> ctx1 step1
        action feedback_fifo.enq(mkFeedback(400, 1)); endaction // fold(out2) -> ctx0 step2
        action feedback_fifo.enq(mkFeedback(500, 1)); endaction // fold(out3) -> ctx1 step2

        // BOTH contexts now owe a stale-tile discard, ctx1 included: the
        // end token no longer rides on ctx1's trigger, so ctx1 is not
        // special-cased as the globally-final one.
        action feedback_fifo.enq(mkFeedback(998, 9)); endaction // fold(out4) -> ctx0's stale tile
        action feedback_fifo.enq(mkFeedback(997, 9)); endaction // fold(out5) -> ctx1's stale tile

        action
            trigger_fifo.enq(mkEnd());
            ctr_max_fifo.enq(mkEnd());
            feedback_fifo.enq(mkEnd());
        endaction

        delay(120);

        checkOutputInit(100, 0, "slot0: ctx0 step0 (init)");
        checkOutputInit(100, 0, "slot1: ctx1 step0 (init)");
        checkOutput(200, 1, "slot2: ctx0 step1");
        checkOutput(300, 1, "slot3: ctx1 step1");
        checkOutput(400, 1, "slot4: ctx0 step2 (ctx0's last)");
        checkOutput(500, 1, "slot5: ctx1 step2 (ctx1's last)");

        // A SINGLE terminal token for the whole operator, emitted once
        // EVERY context has drained -- not one per context.
        checkEnd("terminal end token (once both contexts drained)");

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

// == Multi-context two-round discard test ==
// Bluesim mirror of hwsim-df's
// `select_two_contexts_discard_stale_folds_between_rounds`: S=2,
// ctr_max=2, TWO sequential rounds, so between rounds BOTH contexts sit
// in AwaitingDiscard at once and each must discard its OWN stale fold in
// fb_ctx order (fold of out2 then fold of out3) before either round-2
// step 0 can consume feedback:
//   round 1: slot0/1 inits, slot2/3 last steps (fb 210/310)
//   [discard fold(out2)=998, fold(out3)=999]
//   round 2: slot4/5 inits, slot6/7 last steps (fb 410/510)
//   [discard fold(out6)=997, fold(out7)=996]
// Round 2's discards are BOTH required now. Previously ctx1's round-2 stale
// fold was never drained, because its trigger's et=1 let Select predict
// terminality; with the end arriving as a separate message afterwards there
// is nothing to predict from, so all four (context, round) pairs retire
// through the same discard path.
module mkSelectMultiContextDiscardTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger();
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), st, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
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

    function Tuple2#(Data, StopToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .*}: return tuple2(d, st);
            default: return tuple2(?, ?);
        endcase
    endfunction

    function Action checkOutput(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile resize(pack(expected_val)) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    function Action checkOutputInit(UInt#(16) expected_val, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let {d, st} = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected init val=%d st=%d, got the stream's end token", label, expected_val, expected_st);
                test_failure();
            end else if (d != tagged Tag_Tile scalar_to_tile(unpack(pack(expected_val))) || st != expected_st) begin
                $display("ERROR [%s]: expected val=%d st=%d", label, expected_val, expected_st);
                $display("  got: d=", fshow(d), " st=", fshow(st));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    // Replaces the old "et=1 on the last real output" assertion.
    function Action checkEnd(String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected Select's terminal end token, got: ", label, fshow(cm.body));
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
                init_t_st: 0,
                num_contexts: 2
            }, my_sid);
        endaction

        // Two rounds, one (trigger, ctr_max) pair per context per round.
        // No trigger distinguishes itself as the final one any more.
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction

        // Feedback message k = fold of output k (owner: ctx k mod 2). Every
        // (context, round) pair owes exactly one stale-tile discard --
        // including the very last one, fold(out7), which the inline-end
        // design used to skip.
        action feedback_fifo.enq(mkFeedback(210, 1)); endaction // fold(out0) -> ctx0 rd1 step1
        action feedback_fifo.enq(mkFeedback(310, 1)); endaction // fold(out1) -> ctx1 rd1 step1
        action feedback_fifo.enq(mkFeedback(998, 9)); endaction // fold(out2) -> ctx0 rd1 stale
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction // fold(out3) -> ctx1 rd1 stale
        action feedback_fifo.enq(mkFeedback(410, 1)); endaction // fold(out4) -> ctx0 rd2 step1
        action feedback_fifo.enq(mkFeedback(510, 1)); endaction // fold(out5) -> ctx1 rd2 step1
        action feedback_fifo.enq(mkFeedback(997, 9)); endaction // fold(out6) -> ctx0 rd2 stale
        action feedback_fifo.enq(mkFeedback(996, 9)); endaction // fold(out7) -> ctx1 rd2 stale

        action
            trigger_fifo.enq(mkEnd());
            ctr_max_fifo.enq(mkEnd());
            feedback_fifo.enq(mkEnd());
        endaction

        delay(160);

        checkOutputInit(100, 0, "slot0: ctx0 rd1 step0 (init)");
        checkOutputInit(100, 0, "slot1: ctx1 rd1 step0 (init)");
        checkOutput(210, 1, "slot2: ctx0 rd1 step1 (last of rd1)");
        checkOutput(310, 1, "slot3: ctx1 rd1 step1 (last of rd1)");
        checkOutputInit(100, 0, "slot4: ctx0 rd2 step0 (init, after both discards)");
        checkOutputInit(100, 0, "slot5: ctx1 rd2 step0 (init)");
        checkOutput(410, 1, "slot6: ctx0 rd2 step1 (ctx0's last)");
        checkOutput(510, 1, "slot7: ctx1 rd2 step1 (ctx1's last)");

        checkEnd("terminal end token (after both rounds, both contexts)");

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
