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
            body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, et, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        // One real tile per invocation -- this invocation's real trip
        // count (real per-invocation metadata, not derived from feedback).
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile resize(pack(v)), 0, 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        // Only st/data matter to Select.
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile resize(pack(v)), st, 0, 0),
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
            tagged Tag_Data {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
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
                num_contexts: 1,
                index_output_idx: tagged Invalid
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
            body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, et, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile resize(pack(v)), 0, 0, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile resize(pack(v)), st, 0, 0),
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
            tagged Tag_Data {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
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
                num_contexts: 1,
                index_output_idx: tagged Invalid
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
                num_contexts: 2,
                index_output_idx: tagged Invalid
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
                num_contexts: 2,
                index_output_idx: tagged Invalid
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

// == Multi-context ARRIVAL-SKEW probe ==
//
// Every other multi-context test pre-fills all three input FIFOs before
// the operator runs, so trigger/ctr_max/feedback are ALWAYS simultaneously
// present. The real fabric does not work that way: the trigger Counter and
// the ctr_max stream are fed from their own sources while feedback only
// comes back after the fold, several cycles later and behind PMU
// backpressure. `compute` reads all three `mkWire`s, and an mkWire read
// imposes "written this cycle" on the whole rule, so this asks the question
// those tests cannot: with the feedback FIFO EMPTY, can step 0 -- which
// needs only trigger and ctr_max, and emits init_data -- fire at all?
//
// PROBE_A is the answer. 2 contexts, ctr_max=2, triggers supplied and then
// nothing for 40 cycles:
//   outs=2 -> step 0 is independent of feedback; skew is safe.
//   outs=0 -> step 0 is gated on a feedback tile it never uses, so the
//             first invocation of any Scan loop can only start if some
//             tile already happens to sit in the feedback FIFO.
//
// PROBE_B then feeds feedback late, one tile at a time, and reports whether
// the round still retires. A wedge here is the hd32 layer deadlock in
// miniature (contexts 1,1,2 deadlocks at CC 6312; contexts 1,1,1 drains).
module mkSelect2CtxSkewTest (Test);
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

    FIFOF#(ChannelMessageBits) trigger_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) ctr_max_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) output_fifo   <- mkSizedFIFOF(32);
    Reg#(UInt#(8)) rg_outs <- mkReg(0);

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
        rg_outs <= rg_outs + 1;
        sel.send.ack();
    endrule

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
                num_contexts: 2,
                index_output_idx: tagged Invalid
            }, my_sid);
        endaction

        // --- PROBE A: step 0 with the feedback FIFO deliberately EMPTY ---
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        delay(40);
        action
            $display("PROBE_A: outs=%0d with feedback FIFO empty (2 => step0 independent, 0 => step0 gated on unused feedback)", rg_outs);
        endaction

        // --- PROBE B: now feed feedback late, one tile at a time ---
        action feedback_fifo.enq(mkFeedback(210, 1)); endaction
        delay(20);
        action $display("PROBE_B1: outs=%0d after 1st feedback tile", rg_outs); endaction
        action feedback_fifo.enq(mkFeedback(310, 1)); endaction
        delay(20);
        action $display("PROBE_B2: outs=%0d after 2nd feedback tile", rg_outs); endaction
        // both contexts now owe a stale-fold discard
        action feedback_fifo.enq(mkFeedback(998, 9)); endaction
        delay(20);
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction
        delay(20);
        action $display("PROBE_B3: outs=%0d after both stale discards", rg_outs); endaction

        action
            trigger_fifo.enq(mkEnd());
            ctr_max_fifo.enq(mkEnd());
            feedback_fifo.enq(mkEnd());
        endaction
        delay(120);

        action
            $display("FINAL: outs=%0d (expect 4 real + 1 end = 5) trig_left=%0d ctr_left=%0d fb_left=%0d",
                     rg_outs, trigger_fifo.notEmpty, ctr_max_fifo.notEmpty, feedback_fifo.notEmpty);
            if (rg_outs < 5) begin
                $display("VERDICT: WEDGED -- 2-context Select did not retire under arrival skew");
                test_failure();
            end else begin
                $display("VERDICT: OK -- 2-context Select retired under arrival skew");
            end
        endaction
        test_success();
    endseq);
endmodule

// == Multi-context OUTPUT-BACKPRESSURE probe ==
//
// The skew probe drains Select's output every cycle. A real PMU does not:
// when it fills, the output ack stops for a long stretch. That asymmetry
// matters because the two schedule counters advance on DIFFERENT events:
//   * `out_ctx` advances only on ACK'd emissions
//   * `fb_ctx` advances on every feedback consumption -- forwards AND
//     discards -- and the AwaitingDiscard branch produces no output at all,
//     so it needs no ack and keeps running while emissions are stalled.
// So under sustained output backpressure `fb_ctx` can run ahead of
// `out_ctx`. If they end up pointing at contexts in opposite phases,
// `compute`'s guard
//     phase[fb_ctx] == AwaitingDiscard || phase[out_ctx] == ReadyForTrigger
// is FALSE on both terms: the fb_ctx context has nothing to discard, and
// the out_ctx context cannot emit until its own discard happens -- which
// only occurs when fb_ctx reaches it, which only happens inside `compute`.
// That is a self-sustaining wedge, and it is structurally UNREACHABLE at
// num_contexts == 1, where fb_ctx == out_ctx makes the guard a tautology.
//
// This is the hd32 layer deadlock's shape: contexts 1,1,2 wedges at CC
// 6312 with three PMUs full (stored=1024, served=24) while every source
// starves; contexts 1,1,1 drains.
module mkSelect2CtxBackpressureTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger();
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), st, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) ctr_max_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) output_fifo   <- mkSizedFIFOF(32);
    Reg#(UInt#(8)) rg_outs <- mkReg(0);
    // Output gate: while False, Select's output is not acked -- a full PMU.
    Reg#(Bool) rg_drain <- mkReg(False);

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
    // Only ack when the gate is open.
    rule drain_output if (rg_drain &&& sel.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        rg_outs <= rg_outs + 1;
        sel.send.ack();
    endrule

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
                num_contexts: 2,
                index_output_idx: tagged Invalid
            }, my_sid);
        endaction

        // Round 1 triggers, output BLOCKED the whole time.
        action rg_drain <= False; endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        // Feedback keeps arriving while emissions cannot be acked: this is
        // what lets fb_ctx run ahead of out_ctx.
        action feedback_fifo.enq(mkFeedback(210, 1)); endaction
        action feedback_fifo.enq(mkFeedback(310, 1)); endaction
        action feedback_fifo.enq(mkFeedback(998, 9)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction
        delay(60);
        action
            $display("PROBE_C1: outs=%0d while output gate CLOSED (expect 0)", rg_outs);
        endaction

        // Open the gate: a healthy Select should now retire the whole round.
        action rg_drain <= True; endaction
        delay(200);
        action
            $display("PROBE_C2: outs=%0d after gate OPENED (expect 4 real)", rg_outs);
        endaction

        action
            trigger_fifo.enq(mkEnd());
            ctr_max_fifo.enq(mkEnd());
            feedback_fifo.enq(mkEnd());
        endaction
        delay(200);

        action
            $display("FINAL: outs=%0d trig_left=%0d ctr_left=%0d fb_left=%0d",
                     rg_outs, trigger_fifo.notEmpty, ctr_max_fifo.notEmpty, feedback_fifo.notEmpty);
            if (rg_outs < 5) begin
                $display("VERDICT: WEDGED -- 2-context Select never recovered from output backpressure");
                test_failure();
            end else begin
                $display("VERDICT: OK -- 2-context Select recovered from output backpressure");
            end
        endaction
        test_success();
    endseq);
endmodule

// ===================================================================
// GH#3 [T5]: the optional per-step index port
// ===================================================================
// `mask_wip/README.md` records five attempts at a ragged-padding mask.
// Each produced a CORRECT index and still deadlocked, because the index
// came from an operator independent of the data and nothing kept the two
// advancing together. Sourcing it from the scan's own Select makes that
// alignment structural. These pin the two properties that has to give:
// the right VALUE, and strict LOCKSTEP with the data port.

// S=2 contexts, ctr_max=2 each: emissions are (step, ctx) round-robin, so
// under strided dealing the index stream is simply 0,1,2,3 -- context c at
// step k carrying k*S + c. Deliberately multi-context: at S=1 the index
// degenerates to a plain step counter and a wrong `k*S + c` still looks
// right, the same degeneracy that let C=2/4/8 silently compute C=1.
module mkSelectIndexPortTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger();
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), st, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) ctr_max_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(16);
    Reg#(UInt#(8)) rg_outs <- mkReg(0);
    Reg#(UInt#(8)) rg_ixs  <- mkReg(0);
    Reg#(Bool) rg_bad <- mkReg(False);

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
        rg_outs <= rg_outs + 1;
        sel.send.ack();
    endrule

    // Emission k must carry index k. Checked in the drain rather than
    // collected, so a WRONG value fails even if the count is right.
    rule drain_index if (sel.send_index.dataout() matches tagged Valid .msgb);
        ChannelMessage m = unpack(msgb);
        if (m.body matches tagged Tag_Data .tup) begin
            if (tpl_1(tup) matches tagged Tag_Tile .tile) begin
                UInt#(16) got  = unpack(truncate(tile));
                UInt#(16) want = zeroExtend(rg_ixs);
                if (got != want) begin
                    $display("[IDX] MISMATCH at emission %0d: got %0d want %0d", rg_ixs, got, want);
                    rg_bad <= True;
                end else begin
                    $display("[IDX] emission %0d -> index %0d OK", rg_ixs, got);
                end
                rg_ixs <= rg_ixs + 1;
            end
        end
        sel.send_index.ack();
    endrule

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
                num_contexts: 2,
                index_output_idx: tagged Valid 1
            }, my_sid);
        endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(2)); endaction
        action feedback_fifo.enq(mkFeedback(210, 1)); endaction
        action feedback_fifo.enq(mkFeedback(310, 1)); endaction
        action feedback_fifo.enq(mkFeedback(998, 9)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction
        delay(200);
        action
            trigger_fifo.enq(mkEnd()); ctr_max_fifo.enq(mkEnd()); feedback_fifo.enq(mkEnd());
        endaction
        delay(200);
        action
            $display("FINAL: data_emissions=%0d index_emissions=%0d bad=%0d", rg_outs, rg_ixs, rg_bad);
            if (rg_bad) begin
                $display("VERDICT: FAIL -- index value wrong (expected k*S + c == emission position)");
                test_failure();
            end else if (rg_ixs != 4) begin
                $display("VERDICT: FAIL -- expected 4 index tiles (S=2 x ctr_max=2), got %0d", rg_ixs);
                test_failure();
            end else begin
                $display("VERDICT: OK -- 4 index tiles, values 0..3, in lockstep with data");
            end
        endaction
        test_success();
    endseq);
endmodule

// Backpressure on the INDEX port alone must stall the whole step. If the
// data port ran ahead, a downstream zip would pair index k with data k+1 --
// silently wrong, then wedged. `compute` re-stages its output every cycle
// until the state commits, so without the per-port `taken` flags the data
// tile would also be emitted TWICE.
module mkSelectIndexBackpressureTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger();
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkFeedback(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), st, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) ctr_max_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(16);
    Reg#(UInt#(8)) rg_outs <- mkReg(0);
    Reg#(UInt#(8)) rg_ixs  <- mkReg(0);
    // Index-port gate: while False the index is never acked -- a full FIFO.
    Reg#(Bool) rg_drain_index <- mkReg(False);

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

    // Data is ALWAYS drained; only the index port is gated.
    rule drain_output if (sel.send.dataout() matches tagged Valid .msg);
        rg_outs <= rg_outs + 1;
        sel.send.ack();
    endrule
    rule drain_index if (rg_drain_index &&& sel.send_index.dataout() matches tagged Valid .msg);
        rg_ixs <= rg_ixs + 1;
        sel.send_index.ack();
    endrule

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
                num_contexts: 1,
                index_output_idx: tagged Valid 1
            }, my_sid);
        endaction
        action rg_drain_index <= False; endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(4)); endaction
        action feedback_fifo.enq(mkFeedback(210, 1)); endaction
        action feedback_fifo.enq(mkFeedback(310, 1)); endaction
        action feedback_fifo.enq(mkFeedback(410, 1)); endaction
        action feedback_fifo.enq(mkFeedback(999, 9)); endaction
        delay(120);
        action
            $display("PROBE_JAMMED: data=%0d index=%0d (index gate CLOSED)", rg_outs, rg_ixs);
            // At most ONE data tile may escape: the first emission is staged
            // before the index port has been refused, and after that the
            // uncommitted step holds everything.
            if (rg_outs > 1) begin
                $display("VERDICT: FAIL -- data port ran ahead of a jammed index port (%0d tiles)", rg_outs);
                test_failure();
            end
        endaction
        // Open the gate: a healthy Select must now retire the whole loop.
        action rg_drain_index <= True; endaction
        delay(300);
        action
            trigger_fifo.enq(mkEnd()); ctr_max_fifo.enq(mkEnd()); feedback_fifo.enq(mkEnd());
        endaction
        delay(300);
        action
            $display("FINAL: data=%0d index=%0d", rg_outs, rg_ixs);
            // The invariant is EQUAL counts, not a magic number: both ports
            // carry the 4 real emissions AND the terminal EndToken, so 5 each.
            // Asserting equality tests the lockstep property directly and
            // catches drift in either direction.
            if (rg_ixs != rg_outs) begin
                $display("VERDICT: FAIL -- ports drifted: data=%0d index=%0d", rg_outs, rg_ixs);
                test_failure();
            end else if (rg_ixs != 5) begin
                $display("VERDICT: FAIL -- expected 4 real + 1 End on each port, got %0d", rg_ixs);
                test_failure();
            end else begin
                $display("VERDICT: OK -- stalled while jammed, then recovered with both ports in step");
            end
        endaction
        test_success();
    endseq);
endmodule

// STRESS: many invocations with ASYMMETRIC backpressure on the two ports.
//
// The existing tests drain both ports promptly, so they never exercise the
// state my GH#3 restructuring actually changed: the commit moved out of
// `send.ack()` (a METHOD, which always runs when called) into
// `commit_emission` (a RULE, which bsc can block -- it conflicts with
// `commit_discard` on phase/fb_ctx port 1 and loses the arbitration).
//
// On the fabric the masked layer wedges with ZERO SELECT_TRACE lines, i.e.
// `compute`'s guard goes false and the rule stops firing entirely. The mask
// chain is ~5 nodes deeper than the data path, so the index port is accepted
// LATER than the data port -- which is precisely the asymmetry reproduced
// here: data drains every cycle, index only every 5th.
//
// Success = every emission retires and the two ports stay equal. A wedge, a
// duplicate emission, or drift between the ports all fail.
module mkSelectIndexAsymmetricBackpressureTest (Test);
    Bit#(4) stage_position = 0;
    let sel <- mkSelect(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkTrigger();
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkCtrMax(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkFeedback(UInt#(16) v);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(v)), 0, 0), id: default_id });
    endfunction
    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) ctr_max_fifo  <- mkSizedFIFOF(16);
    FIFOF#(ChannelMessageBits) feedback_fifo <- mkSizedFIFOF(64);
    Reg#(UInt#(16)) rg_data <- mkReg(0);
    Reg#(UInt#(16)) rg_idx  <- mkReg(0);
    Reg#(UInt#(8))  rg_tick <- mkReg(0);

    // 20:1 asymmetry -- harsher than the ~5-node depth difference the mask
    // chain actually creates, so passing here is a margin, not a coincidence.
    rule tick; rg_tick <= (rg_tick == 19) ? 0 : rg_tick + 1; endrule

    rule send_trigger if (trigger_fifo.notEmpty);
        sel.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule ack_trigger if (sel.recv_trigger.accept()); trigger_fifo.deq(); endrule
    rule send_ctr_max if (ctr_max_fifo.notEmpty);
        sel.recv_ctr_max.datain(ctr_max_fifo.first);
    endrule
    rule ack_ctr_max if (sel.recv_ctr_max.accept()); ctr_max_fifo.deq(); endrule
    rule send_feedback if (feedback_fifo.notEmpty);
        sel.recv_feedback.datain(feedback_fifo.first);
    endrule
    rule ack_feedback if (sel.recv_feedback.accept()); feedback_fifo.deq(); endrule

    // Data: always accepted. Index: only 1 cycle in 5 -- the slow mask chain.
    rule drain_data if (sel.send.dataout() matches tagged Valid .m);
        rg_data <= rg_data + 1;
        sel.send.ack();
    endrule
    rule drain_index if (rg_tick == 0 &&& sel.send_index.dataout() matches tagged Valid .m);
        rg_idx <= rg_idx + 1;
        sel.send_index.ack();
    endrule

    // 3 invocations x ctr_max=4 = 12 real emissions (+1 End) per port.
    mkAutoFSM(seq
        action
            sel.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, ctr_max_input_idx: 2, feedback_input_idx: 1,
                output_idx: 0, init_data: 100, init_st: 0, init_t_st: 0,
                num_contexts: 1, index_output_idx: tagged Valid 1
            }, my_sid);
        endaction
        // One enq per action: a FIFO's enq conflicts with itself in parallel.
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(4)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(4)); endaction
        action trigger_fifo.enq(mkTrigger()); ctr_max_fifo.enq(mkCtrMax(4)); endaction
        // 4 folds per invocation (3 consumed + 1 stale discard) x 3
        action feedback_fifo.enq(mkFeedback(1)); endaction
        action feedback_fifo.enq(mkFeedback(2)); endaction
        action feedback_fifo.enq(mkFeedback(3)); endaction
        action feedback_fifo.enq(mkFeedback(999)); endaction
        action feedback_fifo.enq(mkFeedback(4)); endaction
        action feedback_fifo.enq(mkFeedback(5)); endaction
        action feedback_fifo.enq(mkFeedback(6)); endaction
        action feedback_fifo.enq(mkFeedback(998)); endaction
        action feedback_fifo.enq(mkFeedback(7)); endaction
        action feedback_fifo.enq(mkFeedback(8)); endaction
        action feedback_fifo.enq(mkFeedback(9)); endaction
        action feedback_fifo.enq(mkFeedback(997)); endaction
        delay(600);
        action
            trigger_fifo.enq(mkEnd()); ctr_max_fifo.enq(mkEnd()); feedback_fifo.enq(mkEnd());
        endaction
        delay(600);
        action
            $display("ASYM: data=%0d index=%0d (expect 12 real + 1 End = 13 each)",
                     rg_data, rg_idx);
            if (rg_data != rg_idx) begin
                $display("VERDICT: FAIL -- ports drifted (data=%0d index=%0d)", rg_data, rg_idx);
                test_failure();
            end else if (rg_data < 13) begin
                $display("VERDICT: FAIL -- WEDGED at %0d of 13; asymmetric backpressure stalls Select", rg_data);
                test_failure();
            end else if (rg_data > 13) begin
                $display("VERDICT: FAIL -- DUPLICATE emissions (%0d > 13)", rg_data);
                test_failure();
            end else begin
                $display("VERDICT: OK -- retired all 13 on both ports under 5:1 asymmetry");
            end
        endaction
        test_success();
    endseq);
endmodule
