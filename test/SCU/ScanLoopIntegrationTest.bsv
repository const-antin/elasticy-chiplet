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
import Filter::*;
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
// modules (mirroring hwsim's DAM-level `scan_lowers_to_select_map_broadcast
// _and_runs_in_df_sim` topology, one BinaryMap fold instead of two -- the
// second Map is a lowering-shape detail unrelated to Select/Filter's own
// hardware correctness, which is what this test targets):
//
//   trigger_fifo -------------> select.recv_trigger (step 0 of the one
//                                invocation; et=1 since it's also final)
//   Counter (free-running) --> bc_ctr --> [filter_prior.ctr, filter_next.ctr]
//   Select  --> bc_prior --> [bmap.in0 (loop state), filter_prior.data]
//   input2_fifo --------------> bmap.in1 (real operand, drives next's et)
//   bmap --> bc_next --> [select.recv_feedback, filter_next.data]
//   filter_prior --> output_prior_fifo
//   filter_next  --> output_next_fifo
//
// BinaryMap's arithmetic (ADD_BF16) is treated as opaque here -- this test
// checks control-flow/token correctness of the new nodes (Select, Filter,
// Counter/Broadcast interplay, BinaryMap's tokens_from_input_1 mode), not
// bf16 arithmetic, which is exercised elsewhere.
module mkScanLoopIntegrationTest (Test);
    UInt#(16) tc = 4;

    let counter <- mkCounter(0);
    let bc_ctr <- mkBroadcast(0);
    let select_node <- mkSelect(0);
    let bc_prior <- mkBroadcast(0);
    let bmap <- mkBinaryMap(add_bf16, 0);
    let bc_next <- mkBroadcast(0);
    let filter_prior <- mkFilter(0);
    let filter_next <- mkFilter(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    Tile init_data = resize(pack(UInt#(16)'(100)));

    function ChannelMessageBits mkMsg(Tile v, StopToken st, EndToken et, TileSt t_st);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile v, st, et, t_st),
            id: default_id
        });
    endfunction

    // Select's own trigger: a single invocation here, so exactly one
    // tile, et=1 (it's also the last/only one).
    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(4);
    rule w_trigger if (trigger_fifo.notEmpty);
        select_node.recv_trigger.datain(trigger_fifo.first);
    endrule
    rule a_trigger if (select_node.recv_trigger.accept());
        trigger_fifo.deq();
    endrule

    // --- Registered point-to-point wiring between operator modules.
    let c_counter_bcctr <- mkFifoConnect(counter.send, bc_ctr.recv);
    let c_bcctr0_filterprior <- mkFifoConnect(bc_ctr.send[0], filter_prior.recv[1]);
    let c_bcctr1_filternext <- mkFifoConnect(bc_ctr.send[1], filter_next.recv[1]);

    let c_select_bcprior <- mkFifoConnect(select_node.send, bc_prior.recv);
    let c_bcprior0_bmap0 <- mkFifoConnect(bc_prior.send[0], bmap.recv[0]);
    let c_bcprior1_filterprior <- mkFifoConnect(bc_prior.send[1], filter_prior.recv[0]);

    let c_bmap_bcnext <- mkFifoConnect(bmap.send, bc_next.recv);
    let c_bcnext0_select <- mkFifoConnect(bc_next.send[0], select_node.recv_feedback);
    let c_bcnext1_filternext <- mkFifoConnect(bc_next.send[1], filter_next.recv[0]);

    FIFOF#(ChannelMessageBits) input2_fifo <- mkSizedFIFOF(8);
    rule w_input2_to_bmap1 if (input2_fifo.notEmpty);
        bmap.recv[1].datain(input2_fifo.first);
    endrule
    rule a_input2 if (bmap.recv[1].accept());
        input2_fifo.deq();
    endrule

    FIFOF#(ChannelMessageBits) output_prior_fifo <- mkSizedFIFOF(8);
    rule w_filterprior_to_output if (filter_prior.send.dataout() matches tagged Valid .msg);
        output_prior_fifo.enq(msg);
        filter_prior.send.ack();
    endrule

    FIFOF#(ChannelMessageBits) output_next_fifo <- mkSizedFIFOF(8);
    rule w_filternext_to_output if (filter_next.send.dataout() matches tagged Valid .msg);
        output_next_fifo.enq(msg);
        filter_next.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    function Action checkOutput(FIFOF#(ChannelMessageBits) fifo, StopToken expected_st, EndToken expected_et, String label);
        action
            let {d, st, et} = extractMsg(fifo.first);
            if (st != expected_st || et != expected_et) begin
                $display("ERROR [%s]: expected st=%d et=%d, got: ", label, expected_st, expected_et, fshow(st), fshow(et));
                test_failure();
            end
            if (!(d matches tagged Tag_Tile .* ? True : False)) begin
                $display("ERROR [%s]: output was not Tag_Tile: ", label, fshow(d));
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
            counter.set_new_config(tagged Valid tagged Tag_Counter CounterConfig {
                input_idx: tagged Invalid, output_idx: 0, max: tc
            }, my_sid);
            bc_ctr.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
            select_node.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, feedback_input_idx: 1, output_idx: 0, ctr_max: tc,
                init_data: init_data, init_st: 0, init_t_st: 0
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
            filter_prior.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0, ctr_input_idx: 1, output_idx: 0, inclusive: False, tc: tc
            });
            filter_next.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0, ctr_input_idx: 1, output_idx: 0, inclusive: False, tc: tc
            });
        endaction

        // One trigger, et=1 (this is also the only/last invocation).
        action trigger_fifo.enq(mkMsg(0, 0, 1, 0)); endaction

        // The real operand stream for the fold: no boundary markers
        // needed anymore (Select no longer infers anything from this
        // stream's st/et at all) -- just tc plain tiles, et=1 on the
        // last one so `next`'s own et is correct.
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction
        action input2_fifo.enq(mkMsg(0, 1, 1, 0)); endaction

        delay(80);

        // filter_prior (exclusive, tc=4): drops ctr=0 (prior[0], Select's
        // own init -- covered directly by SelectTest.bsv already), keeps
        // ctr=1,2,3. prior[3]'s et=1 correctly, DIRECTLY (no correction
        // node needed): Select captured the trigger's et=1 at step 0 and
        // applies it to its own real last step (ctr_max-1=3), which has
        // a real ctr pairing -- there's no phantom index anymore.
        checkOutput(output_prior_fifo, 1, 0, "prior[1]");
        checkOutput(output_prior_fifo, 1, 0, "prior[2]");
        checkOutput(output_prior_fifo, 1, 1, "prior[3]");

        // filter_next (same config): drops next[0], keeps next[1,2,3].
        // next[3]'s et=1 because both real inputs end there: input2[3]'s
        // et=1 (fold's data_et) and Counter's own natural last tile
        // ctr=3 also et=1 -- Filter's standard AND check.
        checkOutput(output_next_fifo, 1, 0, "next[1]");
        checkOutput(output_next_fifo, 1, 0, "next[2]");
        checkOutput(output_next_fifo, 1, 1, "next[3]");

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: extra unexpected output remained after the expected Tc-1 elements");
                test_failure();
            end
            if (input2_fifo.notEmpty || trigger_fifo.notEmpty) begin
                $display("ERROR: input2/trigger streams were not fully consumed");
                test_failure();
            end
            if (!select_node.all_outputs_end_token_dequeued()) begin
                $display("ERROR: Select's end-token-dequeued flag not set");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule

// Multi-invocation version of the same topology: `ctr` comes from
// Counter's own *triggered* mode (already-existing, unmodified behavior
// -- whenever Counter is idle and a fresh trigger tile arrives, it
// restarts counting from 0), and Select's own new trigger-driven design
// (see Select.bsv's module doc) shares the SAME trigger stream, fanned
// out via a Broadcast -- both nodes learn "is this the last invocation"
// from the very same signal, at the very same time, before either one
// starts the invocation, exactly mirroring how Counter's own mechanism
// already worked. One trigger tile, replayed NUM_INVOCATIONS times by a
// RepeatStatic (repeats each element in a row, not the sequence -- it's
// Counter's/Select's own restart-on-trigger behavior that turns "N copies
// of one trigger" into "N invocations"). Only the last copy carries
// end_token=1, so only the very last invocation's real last step -- on
// BOTH ports -- ever carries a real end_token. No `rank`, no correction
// node, no phantom index: this is the direct fix, not a workaround.
//
//   trigger_fifo -> RepeatStatic(2x) -> bc_trigger -> [counter.recv, select.recv_trigger]
//
// input2_fifo supplies one plain real operand tile per real Select step
// across BOTH invocations (tc*NUM_INVOCATIONS total) -- no boundary
// markers needed anymore -- with only the very last tile end_token=1.
module mkScanLoopMultiInvocationTest (Test);
    UInt#(16) tc = 3;
    UInt#(8) num_invocations = 2;

    let repeat_trigger <- mkRepeatStatic(0);
    let bc_trigger <- mkBroadcast(0);
    let counter <- mkCounter(0);
    let bc_ctr <- mkBroadcast(0);
    let select_node <- mkSelect(0);
    let bc_prior <- mkBroadcast(0);
    let bmap <- mkBinaryMap(add_bf16, 0);
    let bc_next <- mkBroadcast(0);
    let filter_prior <- mkFilter(0);
    let filter_next <- mkFilter(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    Tile init_data = resize(pack(UInt#(16)'(100)));

    function ChannelMessageBits mkMsg(Tile v, StopToken st, EndToken et, TileSt t_st);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile v, st, et, t_st),
            id: default_id
        });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(4);
    rule w_trigger if (trigger_fifo.notEmpty);
        repeat_trigger.recv.datain(trigger_fifo.first);
    endrule
    rule a_trigger if (repeat_trigger.recv.accept());
        trigger_fifo.deq();
    endrule

    let c_repeat_bctrigger <- mkFifoConnect(repeat_trigger.send, bc_trigger.recv);
    let c_bctrigger0_counter <- mkFifoConnect(bc_trigger.send[0], counter.recv);
    let c_bctrigger1_select <- mkFifoConnect(bc_trigger.send[1], select_node.recv_trigger);

    let c_counter_bcctr <- mkFifoConnect(counter.send, bc_ctr.recv);
    let c_bcctr0_filterprior <- mkFifoConnect(bc_ctr.send[0], filter_prior.recv[1]);
    let c_bcctr1_filternext <- mkFifoConnect(bc_ctr.send[1], filter_next.recv[1]);

    let c_select_bcprior <- mkFifoConnect(select_node.send, bc_prior.recv);
    let c_bcprior0_bmap0 <- mkFifoConnect(bc_prior.send[0], bmap.recv[0]);
    let c_bcprior1_filterprior <- mkFifoConnect(bc_prior.send[1], filter_prior.recv[0]);

    let c_bmap_bcnext <- mkFifoConnect(bmap.send, bc_next.recv);
    let c_bcnext0_select <- mkFifoConnect(bc_next.send[0], select_node.recv_feedback);
    let c_bcnext1_filternext <- mkFifoConnect(bc_next.send[1], filter_next.recv[0]);

    FIFOF#(ChannelMessageBits) input2_fifo <- mkSizedFIFOF(16);
    rule w_input2_to_bmap1 if (input2_fifo.notEmpty);
        bmap.recv[1].datain(input2_fifo.first);
    endrule
    rule a_input2 if (bmap.recv[1].accept());
        input2_fifo.deq();
    endrule

    FIFOF#(ChannelMessageBits) output_prior_fifo <- mkSizedFIFOF(16);
    rule w_filterprior_to_output if (filter_prior.send.dataout() matches tagged Valid .msg);
        output_prior_fifo.enq(msg);
        filter_prior.send.ack();
    endrule

    FIFOF#(ChannelMessageBits) output_next_fifo <- mkSizedFIFOF(16);
    rule w_filternext_to_output if (filter_next.send.dataout() matches tagged Valid .msg);
        output_next_fifo.enq(msg);
        filter_next.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    function Action checkOutput(FIFOF#(ChannelMessageBits) fifo, StopToken expected_st, EndToken expected_et, String label);
        action
            let {d, st, et} = extractMsg(fifo.first);
            if (st != expected_st || et != expected_et) begin
                $display("ERROR [%s]: expected st=%d et=%d, got: ", label, expected_st, expected_et, fshow(st), fshow(et));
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
            repeat_trigger.set_new_config(tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
                input_idx: 0, output_idx: 0, num_repeats: num_invocations
            });
            bc_trigger.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
            counter.set_new_config(tagged Valid tagged Tag_Counter CounterConfig {
                input_idx: tagged Valid 0, output_idx: 0, max: tc
            }, my_sid);
            bc_ctr.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
            select_node.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, feedback_input_idx: 1, output_idx: 0, ctr_max: tc,
                init_data: init_data, init_st: 0, init_t_st: 0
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
            filter_prior.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0, ctr_input_idx: 1, output_idx: 0, inclusive: False, tc: tc
            });
            filter_next.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0, ctr_input_idx: 1, output_idx: 0, inclusive: False, tc: tc
            });
        endaction

        // One trigger tile; RepeatStatic replays it num_invocations
        // times, restarting Counter's AND Select's own step-0 logic each
        // time. et=1 here since it's the only element of its own
        // (pre-repeat) stream -- RepeatStatic forwards it onto its LAST
        // copy only, which both Counter and Select capture as "this is
        // the final invocation."
        action trigger_fifo.enq(mkMsg(0, 0, 1, 0)); endaction

        // Five of the six plain real operand tiles (tc(3) *
        // num_invocations(2)). The sixth (the true end) is deliberately
        // withheld -- not because Select's OWN completion needs it (it
        // doesn't anymore: Select already knows invocation 2 is final
        // from the trigger, captured well before this point), but
        // because `next`'s own et is still genuinely tied to this real
        // data arriving.
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[0]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[1]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[2]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[3]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[4]

        delay(80);

        // Select's own completion, and filter_prior's, are ALREADY true
        // here: Select's real last step (ctr_max-1 of invocation 2) only
        // needed feedback up through fold[4] -- it never depended on
        // fold[5]/input2[5] at all, because it already knew (from the
        // trigger, captured at invocation 2's step 0) that this was the
        // final invocation. This is the direct payoff of following
        // Counter's own mechanism: completion is known from the control
        // plane, not the data plane's last element.
        action
            if (!select_node.all_outputs_end_token_dequeued()) begin
                $display("ERROR: Select's completion flag should already be set -- it only needed fold[4], not fold[5]");
                test_failure();
            end
            if (!filter_prior.all_outputs_end_token_dequeued()) begin
                $display("ERROR: filter_prior's completion flag should already be set for the same reason");
                test_failure();
            end
            if (filter_next.all_outputs_end_token_dequeued()) begin
                $display("ERROR: filter_next's completion flag fired too early -- it genuinely needs fold[5]/input2[5]");
                test_failure();
            end
        endaction

        // filter_prior (exclusive, tc=3): drops ctr=0 each invocation,
        // keeps ctr=1,2 -- 2 per invocation x 2 = 4, ALL already
        // available (prior's last kept element's et is decided by the
        // trigger, not by input2[5]).
        checkOutput(output_prior_fifo, 1, 0, "prior inv1 ctr=1");
        checkOutput(output_prior_fifo, 1, 0, "prior inv1 ctr=2 (not the real end -- inv2 follows)");
        checkOutput(output_prior_fifo, 1, 0, "prior inv2 ctr=1");
        checkOutput(output_prior_fifo, 1, 1, "prior inv2 ctr=2 (the real end, known from the trigger)");

        // filter_next: next[i] = fold[i] directly, so only 3 of its 4
        // kept elements are available yet (next[ctr=2 of inv2] IS
        // fold[5], the one we're withholding).
        checkOutput(output_next_fifo, 1, 0, "next inv1 ctr=1");
        checkOutput(output_next_fifo, 1, 0, "next inv1 ctr=2");
        checkOutput(output_next_fifo, 1, 0, "next inv2 ctr=1");

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output before the true end was ever fed");
                test_failure();
            end
        endaction

        // The real end for `next`: fold[5]/next[5], paired with ctr's
        // real final value.
        action input2_fifo.enq(mkMsg(0, 1, 1, 0)); endaction // fold[5] -> the real end

        delay(30);

        checkOutput(output_next_fifo, 1, 1, "next inv2 ctr=2 (the real end)");

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output after the real end");
                test_failure();
            end
            if (!filter_next.all_outputs_end_token_dequeued()) begin
                $display("ERROR: filter_next's completion flag not set after the real end_token was acked");
                test_failure();
            end
            if (input2_fifo.notEmpty || trigger_fifo.notEmpty) begin
                $display("ERROR: not all upstream tiles were consumed");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule

// Same topology and inputs as mkScanLoopMultiInvocationTest, but
// inclusive=True on both Filters. Inclusive mode always drops ctr=tc-1,
// so -- unlike exclusive -- NEITHER port's actual kept output ever shows
// et=1 here; completion is tracked only via the dropped pair
// (saw_end_while_dropped). This is the same already-understood,
// inherent limitation for inclusive mode (its own predicate excludes the
// position after the last fold, by definition) -- separate from, and not
// reintroducing, the unreachable-phantom-index bug that's now fixed at
// the source. Because Select's own completion no longer depends on the
// true final input2 tile at all, EVERYTHING except filter_next's own
// completion flag is already resolved after just 5 of the 6 tiles here.
module mkScanLoopMultiInvocationInclusiveTest (Test);
    UInt#(16) tc = 3;
    UInt#(8) num_invocations = 2;

    let repeat_trigger <- mkRepeatStatic(0);
    let bc_trigger <- mkBroadcast(0);
    let counter <- mkCounter(0);
    let bc_ctr <- mkBroadcast(0);
    let select_node <- mkSelect(0);
    let bc_prior <- mkBroadcast(0);
    let bmap <- mkBinaryMap(add_bf16, 0);
    let bc_next <- mkBroadcast(0);
    let filter_prior <- mkFilter(0);
    let filter_next <- mkFilter(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_MU};

    Tile init_data = resize(pack(UInt#(16)'(100)));

    function ChannelMessageBits mkMsg(Tile v, StopToken st, EndToken et, TileSt t_st);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile v, st, et, t_st),
            id: default_id
        });
    endfunction

    FIFOF#(ChannelMessageBits) trigger_fifo <- mkSizedFIFOF(4);
    rule w_trigger if (trigger_fifo.notEmpty);
        repeat_trigger.recv.datain(trigger_fifo.first);
    endrule
    rule a_trigger if (repeat_trigger.recv.accept());
        trigger_fifo.deq();
    endrule

    let c_repeat_bctrigger <- mkFifoConnect(repeat_trigger.send, bc_trigger.recv);
    let c_bctrigger0_counter <- mkFifoConnect(bc_trigger.send[0], counter.recv);
    let c_bctrigger1_select <- mkFifoConnect(bc_trigger.send[1], select_node.recv_trigger);

    let c_counter_bcctr <- mkFifoConnect(counter.send, bc_ctr.recv);
    let c_bcctr0_filterprior <- mkFifoConnect(bc_ctr.send[0], filter_prior.recv[1]);
    let c_bcctr1_filternext <- mkFifoConnect(bc_ctr.send[1], filter_next.recv[1]);

    let c_select_bcprior <- mkFifoConnect(select_node.send, bc_prior.recv);
    let c_bcprior0_bmap0 <- mkFifoConnect(bc_prior.send[0], bmap.recv[0]);
    let c_bcprior1_filterprior <- mkFifoConnect(bc_prior.send[1], filter_prior.recv[0]);

    let c_bmap_bcnext <- mkFifoConnect(bmap.send, bc_next.recv);
    let c_bcnext0_select <- mkFifoConnect(bc_next.send[0], select_node.recv_feedback);
    let c_bcnext1_filternext <- mkFifoConnect(bc_next.send[1], filter_next.recv[0]);

    FIFOF#(ChannelMessageBits) input2_fifo <- mkSizedFIFOF(16);
    rule w_input2_to_bmap1 if (input2_fifo.notEmpty);
        bmap.recv[1].datain(input2_fifo.first);
    endrule
    rule a_input2 if (bmap.recv[1].accept());
        input2_fifo.deq();
    endrule

    FIFOF#(ChannelMessageBits) output_prior_fifo <- mkSizedFIFOF(16);
    rule w_filterprior_to_output if (filter_prior.send.dataout() matches tagged Valid .msg);
        output_prior_fifo.enq(msg);
        filter_prior.send.ack();
    endrule

    FIFOF#(ChannelMessageBits) output_next_fifo <- mkSizedFIFOF(16);
    rule w_filternext_to_output if (filter_next.send.dataout() matches tagged Valid .msg);
        output_next_fifo.enq(msg);
        filter_next.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    function Action checkOutput(FIFOF#(ChannelMessageBits) fifo, StopToken expected_st, EndToken expected_et, String label);
        action
            let {d, st, et} = extractMsg(fifo.first);
            if (st != expected_st || et != expected_et) begin
                $display("ERROR [%s]: expected st=%d et=%d, got: ", label, expected_st, expected_et, fshow(st), fshow(et));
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
            repeat_trigger.set_new_config(tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
                input_idx: 0, output_idx: 0, num_repeats: num_invocations
            });
            bc_trigger.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
            counter.set_new_config(tagged Valid tagged Tag_Counter CounterConfig {
                input_idx: tagged Valid 0, output_idx: 0, max: tc
            }, my_sid);
            bc_ctr.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: two_way_fanout
            });
            select_node.set_new_config(tagged Valid tagged Tag_Select SelectConfig {
                trigger_input_idx: 0, feedback_input_idx: 1, output_idx: 0, ctr_max: tc,
                init_data: init_data, init_st: 0, init_t_st: 0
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
            filter_prior.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0, ctr_input_idx: 1, output_idx: 0, inclusive: True, tc: tc
            });
            filter_next.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0, ctr_input_idx: 1, output_idx: 0, inclusive: True, tc: tc
            });
        endaction

        action trigger_fifo.enq(mkMsg(0, 0, 1, 0)); endaction

        // Same five plain tiles as the exclusive test (see there for the
        // fold[]->step mapping); the sixth is withheld the same way.
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[0]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[1]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[2]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[3]
        action input2_fifo.enq(mkMsg(0, 1, 0, 0)); endaction // fold[4]

        delay(80);

        // Select's and filter_prior's completion are already true (same
        // reasoning as the exclusive test); filter_next's genuinely
        // isn't yet, since it needs fold[5]/input2[5] itself.
        action
            if (!select_node.all_outputs_end_token_dequeued()) begin
                $display("ERROR: Select's completion flag should already be set");
                test_failure();
            end
            if (!filter_prior.all_outputs_end_token_dequeued()) begin
                $display("ERROR: filter_prior's completion flag should already be set (via the dropped ctr=tc-1 pair)");
                test_failure();
            end
            if (filter_next.all_outputs_end_token_dequeued()) begin
                $display("ERROR: filter_next's completion flag fired too early");
                test_failure();
            end
        endaction

        // ctr=0 pairs with prior's init tile (bootstrap for inv1,
        // config-baked init again for inv2 -- Select's step 0 ALWAYS
        // reads the trigger and emits init, uniformly, no more
        // rank-crossing special case), so its st is init_st=0, not a
        // real fold's st=1 like ctr=1's does. All 4 kept elements on
        // BOTH ports are already available -- inclusive mode's dropped
        // ctr=tc-1 pair for `prior` only needed fold[4], same as above.
        checkOutput(output_prior_fifo, 0, 0, "prior inv1 ctr=0 (init)");
        checkOutput(output_prior_fifo, 1, 0, "prior inv1 ctr=1");
        checkOutput(output_prior_fifo, 0, 0, "prior inv2 ctr=0 (init)");
        checkOutput(output_prior_fifo, 1, 0, "prior inv2 ctr=1");

        checkOutput(output_next_fifo, 1, 0, "next inv1 ctr=0");
        checkOutput(output_next_fifo, 1, 0, "next inv1 ctr=1");
        checkOutput(output_next_fifo, 1, 0, "next inv2 ctr=0");
        checkOutput(output_next_fifo, 1, 0, "next inv2 ctr=1");

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output -- inclusive should have dropped ctr=2 on both ports");
                test_failure();
            end
        endaction

        // The real end: lands on the ctr=2-of-invocation-2 pair on
        // `next` (inclusive drops it there too) -- no new output
        // appears, but filter_next's completion flag must still fire,
        // entirely via the dropped-pair path.
        action input2_fifo.enq(mkMsg(0, 1, 1, 0)); endaction // fold[5] -> the real end

        delay(30);

        action
            if (output_prior_fifo.notEmpty || output_next_fifo.notEmpty) begin
                $display("ERROR: inclusive mode produced output for the ctr=tc-1 pair it should have dropped");
                test_failure();
            end
            if (!filter_next.all_outputs_end_token_dequeued()) begin
                $display("ERROR: filter_next's completion flag not set -- the real end landed on a dropped pair and must still be tracked");
                test_failure();
            end
            if (input2_fifo.notEmpty || trigger_fifo.notEmpty) begin
                $display("ERROR: not all upstream tiles were consumed");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule
