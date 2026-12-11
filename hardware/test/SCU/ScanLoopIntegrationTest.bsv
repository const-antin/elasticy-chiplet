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
import HwSimCounter::*;
import Broadcast::*;
import Select::*;
import BinaryMap::*;
import RepeatStatic::*;

// A registered hop between two operator modules -- mirrors how, in the
// real fabric, every inter-tile edge goes through a physical output FIFO
// (ReconfigurableMetaUnit's `outputs[i]`), not a same-cycle wire. Required
// here because this test's topology has a genuine feedback cycle
// (Select -> Broadcast -> BinaryMap -> Broadcast -> Select); wiring it with
// plain same-cycle dataout()->datain() rules (fine for the acyclic parts)
// makes bsc reject the whole design as a combinational loop.
module mkFifoConnect#(SendCommit#(Maybe#(ChannelMessageBits)) src, RecvCommit#(ChannelMessageBits) dst) (Empty);
    FIFOF#(ChannelMessageBits) hop_fifo <- mkSizedFIFOF(4);

    rule fwd_in if (src.dataout() matches tagged Valid .msg);
        hop_fifo.enq(msg);
        src.ack();
    endrule

    rule fwd_out if (hop_fifo.notEmpty);
        dst.datain(hop_fifo.first);
    endrule

    rule deq if (dst.accept());
        hop_fifo.deq();
    endrule
endmodule

// Integration test for a real Scan loop wired directly out of operator
// modules (mirrors hwsim's DAM-level `scan_lowers_to_select_map_broadcast
// _and_runs_in_df_sim` topology, one BinaryMap fold instead of two -- the
// second Map is a lowering-shape detail unrelated to Select's own
// hardware correctness, which is what this test targets):
//
//   trigger_fifo -------------> select.recv_trigger (step 0 of the one
//                                invocation; et=1 since it's also final)
//   ctr_max_fifo -------------> select.recv_ctr_max (this invocation's
//                                real trip count, one tile, delivered up
//                                front alongside the trigger)
//   Select  --> bc_prior --> [bmap.in0 (loop state), output_prior_fifo]
//   input2_fifo --------------> bmap.in1 (real operand, drives next's et)
//   bmap --> bc_next --> [select.recv_feedback, output_next_fifo]
//
// NO `Filter` anywhere: `visit_scan`'s own lowering no longer applies one
// to `prior`/`next` (see hwsim's `Downtiler::visit_scan` doc comment --
// removed once it was shown to misalign a dual-tap consumer, and shown to
// be simply unnecessary for a single-tap one too, since `Select`'s own
// trigger-driven end-token design already terminates both taps correctly
// at exactly `ctr_max` real elements each, position-aligned). Both ports
// are simply tapped directly, always fully exposed -- a consumer that
// only wants one canonical "inclusive" or "exclusive" scan result reads
// `next` or `prior` respectively; nothing in the hardware trims either one
// anymore. `ctr_max` itself is no longer a free-running Counter feeding a
// Filter predicate -- it's a real per-invocation VALUE delivered to
// Select directly (see Select.bsv's module doc), so there's no `ctr`
// stream/Counter/Broadcast-of-ctr left in this topology at all.
//
// BinaryMap's arithmetic (ADD_BF16) is treated as opaque here -- this test
// checks control-flow/token correctness of the new nodes (Select,
// BinaryMap's tokens_from_input_1 mode, Broadcast interplay), not bf16
// arithmetic, which is exercised elsewhere.
module mkScanLoopIntegrationTest (Test);
    UInt#(16) tc = 4;

    let select_node <- mkSelect(0);
    let bc_prior <- mkBroadcast(0);
    let bmap <- mkBinaryMap(add_bf16, 0);
    let bc_next <- mkBroadcast(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    Scalar init_data = 100;

    function ChannelMessageBits mkMsg(Tile v, StopToken st, TileSt t_st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile v, st, et, t_st),
            id: default_id
        });
    endfunction

    // The stream end is its own message now, enqueued after the last real
    // tile of a stream rather than stamped onto it.
    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
    endfunction

    // Select's own trigger: a single invocation here, so exactly one real
    // tile, followed by the trigger stream's own end token.
    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(4);
    rule w_trigger if (trigger_fifo.notEmpty);
        select_node.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule a_trigger if (select_node.recv_trigger.accept());
        trigger_fifo.deq();
    endrule

    // Select's own trip count for this (one) invocation: one real tile,
    // delivered alongside the trigger, not a per-step index stream.
    FIFOF#(ChannelMessageBits) ctr_max_fifo <- mkSizedFIFOF(4);
    rule w_ctr_max if (ctr_max_fifo.notEmpty);
        select_node.recv_ctr_max.datain(ctr_max_fifo.first);
    endrule
    rule a_ctr_max if (select_node.recv_ctr_max.accept());
        ctr_max_fifo.deq();
    endrule

    // --- Registered point-to-point wiring between operator modules.
    let c_select_bcprior <- mkFifoConnect(select_node.send, bc_prior.recv);
    let c_bcprior0_bmap0 <- mkFifoConnect(bc_prior.send[0], bmap.recv[0]);

    FIFOF#(ChannelMessageBits) output_prior_fifo <- mkSizedFIFOF(8);
    rule w_bcprior1_to_output if (bc_prior.send[1].dataout() matches tagged Valid .msg);
        output_prior_fifo.enq(msg);
        bc_prior.send[1].ack();
    endrule

    let c_bmap_bcnext <- mkFifoConnect(bmap.send, bc_next.recv);
    let c_bcnext0_select <- mkFifoConnect(bc_next.send[0], select_node.recv_feedback);

    FIFOF#(ChannelMessageBits) input2_fifo <- mkSizedFIFOF(8);
    rule w_input2_to_bmap1 if (input2_fifo.notEmpty);
        bmap.recv[1].datain(input2_fifo.first);
    endrule
    rule a_input2 if (bmap.recv[1].accept());
        input2_fifo.deq();
    endrule

    FIFOF#(ChannelMessageBits) output_next_fifo <- mkSizedFIFOF(8);
    rule w_bcnext1_to_output if (bc_next.send[1].dataout() matches tagged Valid .msg);
        output_next_fifo.enq(msg);
        bc_next.send[1].ack();
    endrule

    function Tuple2#(Data, StopToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    function Action checkOutput(FIFOF#(ChannelMessageBits) fifo, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(fifo.first);
            let {d, st} = extractMsg(fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected a data tile with st=%d, got the stream's end token", label, expected_st);
                test_failure();
            end else if (st != expected_st) begin
                $display("ERROR [%s]: expected st=%d, got: ", label, expected_st, fshow(st));
                test_failure();
            end
            if (!(d matches tagged Tag_Tile .* ? True : False)) begin
                $display("ERROR [%s]: output was not Tag_Tile: ", label, fshow(d));
                test_failure();
            end
            fifo.deq();
        endaction
    endfunction

    // Replaces the old "et=1 on the last real tile" assertion: the end is
    // now a standalone message that must arrive AFTER all the real ones.
    function Action checkEnd(FIFOF#(ChannelMessageBits) fifo, String label);
        action
            ChannelMessage cm = unpack(fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected the stream's trailing end token, got: ", label, fshow(cm.body));
                test_failure();
            end
            fifo.deq();
        endaction
    endfunction

    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) two_way_fanout = replicate(tagged Invalid);
    two_way_fanout[0] = tagged Valid 0;
    two_way_fanout[1] = tagged Valid 1;

    Vector#(2, UInt#(TLog#(NUM_PORTS))) bmap_input_idx = replicate(0);
    bmap_input_idx[1] = 1;

    mkAutoFSM(seq
        action
            select_node.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, ctr_max_input_idx: 2, feedback_input_idx: 1, output_idx: 0,
                init_data: init_data, init_st: 0, init_t_st: 0, num_contexts: 1,
                index_output_idx: tagged Invalid
            }, my_sid);
            bc_prior.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
            bmap.set_new_config(tagged Valid tagged Tag_BinaryMap BinaryMapConfig {
                opc: ADD_BF16, input_idx: bmap_input_idx, output_idx: 0,
                tokens_from_input_1: True
            });
            bc_next.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
        endaction

        // One trigger tile (this is also the only/last invocation) plus
        // this invocation's own real trip count, then each of those two
        // streams' own trailing end token -- ctr_max included, since
        // mkAR_Const ends its burst the same way a real producer would.
        action trigger_fifo.enq(mkMsg(0, 0, 0)); ctr_max_fifo.enq(mkMsg(resize(pack(tc)), 0, 0)); endaction
        action trigger_fifo.enq(mkEnd()); ctr_max_fifo.enq(mkEnd()); endaction

        // The real operand stream for the fold: tc plain tiles, then its
        // own end token so `next` terminates too.
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction
        action input2_fifo.enq(mkEnd()); endaction

        delay(80);

        // `prior` (tc=4 elements, always fully exposed -- no Filter):
        // prior[0] is Select's own config-baked init (st=0); prior[1..3]
        // are the fold results fed back, verbatim. The stream's end then
        // arrives as its own message, emitted only once Select has seen
        // its trigger stream end AND every context has drained.
        checkOutput(output_prior_fifo, 0, "prior[0] (init)");
        checkOutput(output_prior_fifo, 1, "prior[1]");
        checkOutput(output_prior_fifo, 1, "prior[2]");
        checkOutput(output_prior_fifo, 1, "prior[3]");
        checkEnd(output_prior_fifo, "prior end token");

        // `next` (tc=4 elements): next[j] = fold(prior[j], input2[j]),
        // tapped directly from BinaryMap's own output regardless of
        // whether Select itself still wants it as feedback. BinaryMap
        // emits its own end token once BOTH its inputs have ended.
        checkOutput(output_next_fifo, 1, "next[0]");
        checkOutput(output_next_fifo, 1, "next[1]");
        checkOutput(output_next_fifo, 1, "next[2]");
        checkOutput(output_next_fifo, 1, "next[3]");
        checkEnd(output_next_fifo, "next end token");

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: extra unexpected output remained after the expected Tc elements");
                test_failure();
            end
            if (input2_fifo.notEmpty || trigger_fifo.notEmpty || ctr_max_fifo.notEmpty) begin
                $display("ERROR: input2/trigger/ctr_max streams were not fully consumed");
                test_failure();
            end
            if (!select_node.all_outputs_end_token_dequeued()) begin
                $display("ERROR: Select's end-token-dequeued flag not set");
                test_failure();
            end
            // Distinct from the check above: this is the TRUE final fold
            // (next[3], needed by nobody -- there's no step 4) making it
            // all the way back to `select_node.recv_feedback` and being
            // discarded there. `select_node`'s own completion flag above
            // doesn't exercise this at all (it only reflects Select's own
            // SEND side); `bc_next` can only report itself fully drained
            // once BOTH its fanout branches -- this one included -- are
            // dequeued. Catches the case where `compute`'s guard blocks
            // Select from ever re-entering `AwaitingDiscard` for the one
            // invocation that actually needs it (found by running a
            // compiled 3-Scan FlashAttention cascade to completion on the
            // real 4x4 fabric, where exactly this deadlocked).
            if (!bc_next.all_outputs_end_token_dequeued()) begin
                $display("ERROR: bc_next's end-token-dequeued flag not set -- the final fold's feedback-bound copy was never drained");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule

// Multi-invocation version of the same topology, with the direct proof
// this is genuinely dynamic: two invocations off one static config, with
// DIFFERENT real trip counts (see `mkSelectDynamicTripCountTest` in
// SelectTest.bsv for the same proof at the isolated-Select level -- this
// extends it through the full prior/next fold loop). `trigger`/`ctr_max`
// are each driven directly, once per invocation -- no RepeatStatic/
// Counter-restart machinery needed anymore, since a real producer would
// simply deliver a fresh (trigger, ctr_max) pair per invocation, exactly
// like this test does.
//
// Neither trigger says whether it is the last one: the trigger stream
// simply ends, with its own standalone end token, after both have been
// delivered. `prior`'s end is Select's own terminal token; `next`'s is
// BinaryMap's, emitted once both of its inputs have ended -- one plain
// real operand tile per real Select step across BOTH invocations,
// followed by `input2`'s own end.
module mkScanLoopMultiInvocationTest (Test);
    UInt#(16) tc1 = 4; // invocation 1's trip count
    UInt#(16) tc2 = 2; // invocation 2's trip count -- deliberately DIFFERENT

    let select_node <- mkSelect(0);
    let bc_prior <- mkBroadcast(0);
    let bmap <- mkBinaryMap(add_bf16, 0);
    let bc_next <- mkBroadcast(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    Scalar init_data = 100;

    function ChannelMessageBits mkMsg(Tile v, StopToken st, TileSt t_st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile v, st, et, t_st),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(4);
    rule w_trigger if (trigger_fifo.notEmpty);
        select_node.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule a_trigger if (select_node.recv_trigger.accept());
        trigger_fifo.deq();
    endrule

    FIFOF#(ChannelMessageBits) ctr_max_fifo <- mkSizedFIFOF(4);
    rule w_ctr_max if (ctr_max_fifo.notEmpty);
        select_node.recv_ctr_max.datain(ctr_max_fifo.first);
    endrule
    rule a_ctr_max if (select_node.recv_ctr_max.accept());
        ctr_max_fifo.deq();
    endrule

    let c_select_bcprior <- mkFifoConnect(select_node.send, bc_prior.recv);
    let c_bcprior0_bmap0 <- mkFifoConnect(bc_prior.send[0], bmap.recv[0]);

    FIFOF#(ChannelMessageBits) output_prior_fifo <- mkSizedFIFOF(16);
    rule w_bcprior1_to_output if (bc_prior.send[1].dataout() matches tagged Valid .msg);
        output_prior_fifo.enq(msg);
        bc_prior.send[1].ack();
    endrule

    let c_bmap_bcnext <- mkFifoConnect(bmap.send, bc_next.recv);
    let c_bcnext0_select <- mkFifoConnect(bc_next.send[0], select_node.recv_feedback);

    FIFOF#(ChannelMessageBits) input2_fifo <- mkSizedFIFOF(16);
    rule w_input2_to_bmap1 if (input2_fifo.notEmpty);
        bmap.recv[1].datain(input2_fifo.first);
    endrule
    rule a_input2 if (bmap.recv[1].accept());
        input2_fifo.deq();
    endrule

    FIFOF#(ChannelMessageBits) output_next_fifo <- mkSizedFIFOF(16);
    rule w_bcnext1_to_output if (bc_next.send[1].dataout() matches tagged Valid .msg);
        output_next_fifo.enq(msg);
        bc_next.send[1].ack();
    endrule

    function Tuple2#(Data, StopToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    function Action checkOutput(FIFOF#(ChannelMessageBits) fifo, StopToken expected_st, String label);
        action
            ChannelMessage cm = unpack(fifo.first);
            let {d, st} = extractMsg(fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR [%s]: expected a data tile with st=%d, got the stream's end token", label, expected_st);
                test_failure();
            end else if (st != expected_st) begin
                $display("ERROR [%s]: expected st=%d, got: ", label, expected_st, fshow(st));
                test_failure();
            end
            fifo.deq();
        endaction
    endfunction

    function Action checkEnd(FIFOF#(ChannelMessageBits) fifo, String label);
        action
            ChannelMessage cm = unpack(fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected the stream's trailing end token, got: ", label, fshow(cm.body));
                test_failure();
            end
            fifo.deq();
        endaction
    endfunction

    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) two_way_fanout = replicate(tagged Invalid);
    two_way_fanout[0] = tagged Valid 0;
    two_way_fanout[1] = tagged Valid 1;

    Vector#(2, UInt#(TLog#(NUM_PORTS))) bmap_input_idx = replicate(0);
    bmap_input_idx[1] = 1;

    mkAutoFSM(seq
        action
            select_node.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, ctr_max_input_idx: 2, feedback_input_idx: 1, output_idx: 0,
                init_data: init_data, init_st: 0, init_t_st: 0, num_contexts: 1,
                index_output_idx: tagged Invalid
            }, my_sid);
            bc_prior.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
            bmap.set_new_config(tagged Valid tagged Tag_BinaryMap BinaryMapConfig {
                opc: ADD_BF16, input_idx: bmap_input_idx, output_idx: 0,
                tokens_from_input_1: True
            });
            bc_next.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
        endaction

        // Invocation 1: ctr_max=4 -- needs 3 real input2 tiles (fold[0..2])
        // for its 3 real feedback steps, plus a 4th (fold[3]) for the one
        // leftover fold Select discards before invocation 2.
        action trigger_fifo.enq(mkMsg(0, 0, 0)); ctr_max_fifo.enq(mkMsg(resize(pack(tc1)), 0, 0)); endaction

        // Invocation 2 (the last one): ctr_max=2 -- DIFFERENT from
        // invocation 1, proving the trip count is read fresh every
        // invocation. Needs only 1 real input2 tile (fold[4]) for its real
        // feedback step, plus fold[5] for its own leftover discard.
        action trigger_fifo.enq(mkMsg(0, 0, 0)); ctr_max_fifo.enq(mkMsg(resize(pack(tc2)), 0, 0)); endaction

        // Both metadata streams now end. Nothing about these two messages
        // says WHICH invocation was last -- they only say there are no
        // more, which is all Select needs (and all it can know) now.
        action trigger_fifo.enq(mkEnd()); ctr_max_fifo.enq(mkEnd()); endaction

        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction // fold[0]
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction // fold[1]
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction // fold[2]
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction // fold[3] -- inv1's leftover, discarded by Select
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction // fold[4]

        delay(80);

        // Select is NOT finished yet, and this is the substantive change
        // from the inline-end-token design. Back then, invocation 2's
        // trigger carried et=1, so Select knew at that invocation's step 0
        // that it was terminal and latched `truly_done` at its last real
        // step -- completing without ever needing fold[5]. It cannot know
        // that any more, so the terminal invocation is treated exactly
        // like an interior one: it still owes the discard of its own
        // leftover fold (fold[5], withheld so far) before Select will
        // emit its end token. That uniformity is what removes the old
        // terminal-invocation deadlock rather than special-casing it.
        action
            if (select_node.all_outputs_end_token_dequeued()) begin
                $display("ERROR: Select reported done before its terminal invocation's leftover fold (fold[5]) was ever discarded");
                test_failure();
            end
        endaction

        // `prior` (tc1=4 + tc2=2 = 6 real elements, ALL already available;
        // the end token is not, for the reason above):
        checkOutput(output_prior_fifo, 0, "prior inv1[0] (init)");
        checkOutput(output_prior_fifo, 1, "prior inv1[1]");
        checkOutput(output_prior_fifo, 1, "prior inv1[2]");
        checkOutput(output_prior_fifo, 1, "prior inv1[3] (last step of inv1)");
        checkOutput(output_prior_fifo, 0, "prior inv2[0] (init)");
        checkOutput(output_prior_fifo, 1, "prior inv2[1] (last real step overall)");

        // `next` (6 elements; only the first 5 available yet -- the 6th
        // IS fold[5], the one we're withholding).
        checkOutput(output_next_fifo, 1, "next inv1[0]");
        checkOutput(output_next_fifo, 1, "next inv1[1]");
        checkOutput(output_next_fifo, 1, "next inv1[2]");
        checkOutput(output_next_fifo, 1, "next inv1[3] (inv1's leftover fold, still tapped directly)");
        checkOutput(output_next_fifo, 1, "next inv2[0]");

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output before the true end was ever fed");
                test_failure();
            end
        endaction

        // fold[5]: `next` taps it directly, and its feedback-bound copy is
        // what finally lets Select's terminal invocation retire. input2's
        // own stream end follows it.
        action input2_fifo.enq(mkMsg(0, 1, 0)); endaction // fold[5]
        action input2_fifo.enq(mkEnd()); endaction

        delay(30);

        checkOutput(output_next_fifo, 1, "next inv2[1] (the last real element)");

        // Both streams' ends, now that everything has retired: Select's
        // own (once fold[5] was discarded) fans out through bc_prior, and
        // BinaryMap's (once BOTH its inputs ended) through bc_next.
        checkEnd(output_prior_fifo, "prior end token");
        checkEnd(output_next_fifo, "next end token");

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output after the real end");
                test_failure();
            end
            if (input2_fifo.notEmpty || trigger_fifo.notEmpty || ctr_max_fifo.notEmpty) begin
                $display("ERROR: not all upstream tiles were consumed");
                test_failure();
            end
        endaction

        delay(10);

        // Invocation 2 is the TERMINAL one: fold[5] is needed by no
        // computation (there is no step 2 of invocation 2), but must still
        // make it back to `select_node.recv_feedback` and be discarded
        // there for `bc_next` to ever report fully drained. Invocation
        // 1->2's boundary already exercised the same discard path mid-
        // stream; this is the case that used to be skipped, and is now
        // handled by the same code as every other invocation.
        action
            if (!bc_next.all_outputs_end_token_dequeued()) begin
                $display("ERROR: bc_next's end-token-dequeued flag not set -- invocation 2's final fold's feedback-bound copy was never drained");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule

// == Scan-loop utilization measurement (the C-slow claim, measured) ==
//
// Same real-FIFO loop topology as mkScanLoopIntegrationTest, parameterized
// by `Select`'s context count S, instrumented to measure loop UTILIZATION:
// emissions / active-window-cycles, where the window runs from Select's
// first output to its last. With a loop round trip of L cycles, a single
// recurrence can only emit once per L (so utilization ~ 1/L -- the "1/5"
// regime); S interleaved contexts fill the pipeline structurally to
// ~ min(S,L)/L (design doc §6's throughput claim). This test makes that
// number visible on the real Bluespec operators instead of taking it on
// faith: each instantiation prints a `[SCAN_LOOP_UTIL]` line.
//
// Work is S independent recurrences of tc=8 steps each (one invocation per
// context, all concurrent -- the downtiler's interleaved physical tile layout),
// so total emissions = 8*S and MORE work at higher S; utilization is
// per-cycle emission density over the window, which is directly comparable
// across S.
// `min_pct`/`max_pct` bound the acceptable measured utilization so the
// throughput property itself is regression-guarded (measured on this
// topology: L=4-cycle round trip -> S=1 lands at 27%, S>=4 at 100%).
module mkScanLoopUtil#(Integer s_int, Integer min_pct, Integer max_pct) (Test);
    UInt#(16) tc = 8;
    UInt#(16) s = fromInteger(s_int);
    UInt#(32) total = zeroExtend(tc) * zeroExtend(s);

    let select_node <- mkSelect(0);
    let bc_prior <- mkBroadcast(0);
    let bmap <- mkBinaryMap(add_bf16, 0);
    let bc_next <- mkBroadcast(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    function ChannelMessageBits mkMsg(Tile v, StopToken st, TileSt t_st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile v, st, t_st),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
    endfunction

    Reg#(Bool) configured <- mkReg(False);

    // Producers are plain flow-controlled rules (not FSM actions) so the
    // stimulus never becomes the bottleneck being measured: one
    // (trigger, ctr_max) pair per context and one input2 tile per fold,
    // each stream followed by its own standalone end token (hence the
    // counters run one past their limit).
    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(4);
    Reg#(UInt#(16)) trig_sent <- mkReg(0);
    rule fill_trigger if (configured && trig_sent <= s);
        trigger_fifo.enq(trig_sent == s ? mkEnd() : mkMsg(0, 0, 0));
        trig_sent <= trig_sent + 1;
    endrule
    rule w_trigger if (trigger_fifo.notEmpty);
        select_node.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule a_trigger if (select_node.recv_trigger.accept());
        trigger_fifo.deq();
    endrule

    FIFOF#(ChannelMessageBits) ctr_max_fifo <- mkSizedFIFOF(4);
    Reg#(UInt#(16)) ctr_sent <- mkReg(0);
    rule fill_ctr_max if (configured && ctr_sent <= s);
        ctr_max_fifo.enq(ctr_sent == s ? mkEnd() : mkMsg(resize(pack(tc)), 0, 0));
        ctr_sent <= ctr_sent + 1;
    endrule
    rule w_ctr_max if (ctr_max_fifo.notEmpty);
        select_node.recv_ctr_max.datain(ctr_max_fifo.first);
    endrule
    rule a_ctr_max if (select_node.recv_ctr_max.accept());
        ctr_max_fifo.deq();
    endrule

    let c_select_bcprior <- mkFifoConnect(select_node.send, bc_prior.recv);
    let c_bcprior0_bmap0 <- mkFifoConnect(bc_prior.send[0], bmap.recv[0]);
    let c_bmap_bcnext <- mkFifoConnect(bmap.send, bc_next.recv);
    let c_bcnext0_select <- mkFifoConnect(bc_next.send[0], select_node.recv_feedback);

    FIFOF#(ChannelMessageBits) input2_fifo <- mkSizedFIFOF(4);
    Reg#(UInt#(32)) in2_sent <- mkReg(0);
    rule fill_input2 if (configured && in2_sent <= total);
        input2_fifo.enq(in2_sent == total ? mkEnd() : mkMsg(0, 1, 0));
        in2_sent <= in2_sent + 1;
    endrule
    rule w_input2_to_bmap1 if (input2_fifo.notEmpty);
        bmap.recv[1].datain(input2_fifo.first);
    endrule
    rule a_input2 if (bmap.recv[1].accept());
        input2_fifo.deq();
    endrule

    // Measurement: the `prior` tap sees every Select emission 1:1 (with a
    // constant pipeline offset that cancels out of the window length).
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
    endrule
    Reg#(UInt#(32)) prior_count <- mkReg(0);
    Reg#(Maybe#(UInt#(32))) first_emit <- mkReg(tagged Invalid);
    Reg#(UInt#(32)) last_emit <- mkReg(0);
    // The trailing end token is a message on this tap too, but it is not an
    // emission of work, so it stays out of both the count and the window.
    rule w_bcprior1 if (bc_prior.send[1].dataout() matches tagged Valid .msg);
        bc_prior.send[1].ack();
        ChannelMessage cm = unpack(msg);
        if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
            prior_count <= prior_count + 1;
            if (first_emit matches tagged Invalid) first_emit <= tagged Valid cycle;
            last_emit <= cycle;
        end
    endrule
    Reg#(UInt#(32)) next_count <- mkReg(0);
    rule w_bcnext1 if (bc_next.send[1].dataout() matches tagged Valid .msg);
        bc_next.send[1].ack();
        ChannelMessage cm = unpack(msg);
        if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
            next_count <= next_count + 1;
        end
    endrule

    rule watchdog if (cycle > 20000);
        $display("ERROR [util S=%0d]: watchdog fired at cycle %0d -- loop deadlocked (prior=%0d/%0d next=%0d/%0d)", s, cycle, prior_count, total, next_count, total);
        test_failure();
    endrule

    mkAutoFSM(seq
        action
            select_node.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, ctr_max_input_idx: 2, feedback_input_idx: 1, output_idx: 0,
                init_data: 100, init_st: 0, init_t_st: 0, num_contexts: fromInteger(s_int),
                index_output_idx: tagged Invalid
            }, my_sid);
            begin
                Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) two_way_fanout = replicate(tagged Invalid);
                two_way_fanout[0] = tagged Valid 0;
                two_way_fanout[1] = tagged Valid 1;
                Vector#(2, UInt#(TLog#(NUM_PORTS))) bmap_input_idx = replicate(0);
                bmap_input_idx[1] = 1;
                bc_prior.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                    input_idx: 0, output_idx: two_way_fanout
                });
                bmap.set_new_config(tagged Valid tagged Tag_BinaryMap BinaryMapConfig {
                    opc: ADD_BF16, input_idx: bmap_input_idx, output_idx: 0,
                    tokens_from_input_1: True
                });
                bc_next.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                    input_idx: 0, output_idx: two_way_fanout
                });
            end
            configured <= True;
        endaction

        await(prior_count == total && next_count == total);
        // Let the tail settle: every context's terminal stale fold must
        // still round-trip and be discarded.
        delay(64);

        action
            if (!select_node.all_outputs_end_token_dequeued()) begin
                $display("ERROR [util S=%0d]: Select's completion flag not set", s);
                test_failure();
            end
            if (!bc_next.all_outputs_end_token_dequeued()) begin
                $display("ERROR [util S=%0d]: bc_next not fully drained -- some terminal fold was never discarded", s);
                test_failure();
            end
            let window = last_emit - fromMaybe(0, first_emit) + 1;
            let pct = (prior_count * 100) / window;
            $display("[SCAN_LOOP_UTIL] contexts=%0d steps_per_ctx=%0d emissions=%0d window=%0d cycles utilization=%0d%%",
                     s, tc, prior_count, window, pct);
            if (pct < fromInteger(min_pct) || pct > fromInteger(max_pct)) begin
                $display("ERROR [util S=%0d]: utilization %0d%% outside expected [%0d%%, %0d%%]",
                         s, pct, min_pct, max_pct);
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule

// The single-context baseline (the "1/L" regime this fix exists to beat):
// must stay WELL below full -- if this ever reads high, the loop latency
// vanished and the other two stop proving anything.
module mkScanLoopUtilizationS1Test (Test);
    Test t <- mkScanLoopUtil(1, 10, 50);
    return t;
endmodule

// S at the loop round trip L=4 -> structurally full.
module mkScanLoopUtilizationS4Test (Test);
    Test t <- mkScanLoopUtil(4, 90, 100);
    return t;
endmodule

// S above L: still full, extra contexts just wait their turn (backpressure,
// no deadlock). S=8 is also exactly the FlashAttention [32,64] O-state
// fold at physical tile 16.
module mkScanLoopUtilizationS8Test (Test);
    Test t <- mkScanLoopUtil(8, 90, 100);
    return t;
endmodule
