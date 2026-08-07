import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_SELECT
    `define DEBUG_SELECT_DISPLAY(args) $display args
`else
    `define DEBUG_SELECT_DISPLAY(args) if (False) $display args
`endif

typedef enum {
    AwaitingDiscard,
    ReadyForTrigger
} SelectPhase deriving (Bits, Eq, FShow);

interface Select_IFC;
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);

    interface RecvCommit#(ChannelMessageBits) recv_trigger;
    interface RecvCommit#(ChannelMessageBits) recv_feedback;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;
    method Bool all_outputs_end_token_dequeued();
endinterface

// Scan-loop feedback register. Cycles through ctr_max steps forever -- no
// idle state, no reconfiguration needed between invocations -- driven by
// the SAME trigger stream that restarts Counter (see HwSimCounter.bsv's
// own triggered mode). Step 0 of every invocation always reads
// `recv_trigger`, not `recv_feedback`: its payload is ignored (matching
// Counter's own convention), but its own end_token is captured and
// remembered, then applied to THIS invocation's real last step
// (ctr_max-1, read from `recv_feedback`) once we get there. This is the
// same trick Counter itself already uses to know "is this the last run"
// without ever needing to look ahead: the answer arrives *before* the
// run starts, from the trigger, not after it ends. Consequently there is
// no `rank`, no inferred invocation-boundary detection, and no
// unreachable "phantom" step -- the real last step (ctr_max-1) always has
// a real `ctr` pairing, so end_token correctly rides on real, kept
// output data, not just an internal completion flag.
//
// Between invocations there is exactly one stale `recv_feedback` tile to
// discard: BinaryMap still folds this invocation's last real step's data
// (whatever Select emitted for ctr_max-1) with a real operand, and that
// fold loops back here whether Select still wants it or not -- but step
// 0 of the next invocation reads the trigger, not feedback, so this one
// extra tile needs an explicit, deterministic discard (`AwaitingDiscard`)
// before resuming normal operation. Skipped only for the very first
// invocation, since nothing has been fed back yet.
(* synthesize *)
module mkSelect#(
    Bit#(4) stage_position
    ) (Select_IFC);

    Wire#(ChannelMessage) trigger_message <- mkWire;
    Wire#(ChannelMessage) feedback_message <- mkWire;

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(UInt#(16)) cur_idx[2] <- mkCReg(2, 0);
    Wire#(UInt#(16)) next_idx <- mkDWire(0);
    Reg#(Maybe#(UInt#(16))) max_idx <- mkReg(tagged Invalid);

    // First invocation starts ReadyForTrigger (nothing to discard yet);
    // every subsequent invocation starts AwaitingDiscard.
    Reg#(SelectPhase) phase[2] <- mkCReg(2, ReadyForTrigger);
    Wire#(SelectPhase) next_phase <- mkDWire(ReadyForTrigger);
    PulseWire discard_committed <- mkPulseWire;

    // Captured from the current invocation's trigger at step 0, applied
    // to this same invocation's real last step (ctr_max-1) later.
    Reg#(EndToken) captured_trigger_et[2] <- mkCReg(2, 0);
    Wire#(EndToken) next_captured_et <- mkDWire(0);

    // Latches once a real last step's end_token (from captured_trigger_et)
    // is 1 -- the true, once-ever completion signal. From then on
    // `compute` stops firing entirely: no more invocations, no more
    // trigger/feedback consumed.
    Reg#(Bool) truly_done[2] <- mkCReg(2, False);
    Wire#(Bool) next_truly_done <- mkDWire(False);

    Reg#(Tile) init_data <- mkReg(0);
    Reg#(StopToken) init_st <- mkReg(0);
    Reg#(TileSt) init_t_st <- mkReg(0);

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    Wire#(Bool) may_dequeue_trigger <- mkDWire(False);
    Wire#(Bool) may_dequeue_feedback <- mkDWire(False);

    // Separate rule (not `compute`) so this only ever touches phase's
    // write port -- same reasoning as elsewhere in this file: the
    // AwaitingDiscard step produces no output, so there is no `ack()`
    // call to hang a port-1 commit off of.
    rule commit_discard if (discard_committed);
        phase[1] <= ReadyForTrigger;
    endrule

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& isValid(max_idx) &&& !truly_done[0]);
        UInt#(16) i = cur_idx[0];
        UInt#(16) mx = max_idx.Valid;
        Bool is_last_step = (i + 1 == mx);

        GlobalPortID gen_id = isValid(my_id) ? my_id.Valid :
            GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};

        if (phase[0] == AwaitingDiscard) begin
            // Discard exactly one stale feedback tile (the extra fold
            // from the invocation that just ended) before this
            // invocation's trigger. No output; cur_idx stays at 0.
            if (feedback_message.body matches tagged Tag_Inner .*) begin
                may_dequeue_feedback <= True;
                discard_committed.send();
            end
        end else if (i == 0) begin
            // Step 0: consume the trigger, not feedback. Payload/st
            // ignored -- only its end_token matters, captured for later.
            if (trigger_message.body matches tagged Tag_Inner .trigger_tuple) begin
                let {trig_data, trig_st, trig_et, trig_t_st} = trigger_tuple;
                may_dequeue_trigger <= True;
                EndToken out_end = is_last_step ? trig_et : 0; // only matters if mx==1
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile init_data, init_st, out_end, init_t_st),
                    id: gen_id
                };
                next_idx <= is_last_step ? 0 : (i + 1);
                next_captured_et <= trig_et;
                next_truly_done <= is_last_step && (trig_et == 1);
                next_phase <= is_last_step ? AwaitingDiscard : ReadyForTrigger;
            end
        end else begin
            // Steps 1..mx-1: forward feedback's data/st/t_st verbatim;
            // feedback's own end_token is ignored -- end_token comes
            // from this invocation's captured trigger et instead.
            if (feedback_message.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, fb_st, fb_et_unused, fb_t_st} = inner_tuple;
                may_dequeue_feedback <= True;
                EndToken out_end = is_last_step ? captured_trigger_et[0] : 0;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, fb_st, out_end, fb_t_st),
                    id: feedback_message.id
                };
                next_idx <= is_last_step ? 0 : (i + 1);
                // next_captured_et defaults to 0 (mkDWire); explicitly
                // hold it steady here since ack() commits it every cycle
                // regardless of branch, and this branch doesn't want to
                // change it -- only step 0 (above) ever captures a new
                // value.
                next_captured_et <= captured_trigger_et[0];
                next_truly_done <= is_last_step && (captured_trigger_et[0] == 1);
                next_phase <= is_last_step ? AwaitingDiscard : ReadyForTrigger;
            end
        end
    endrule

    interface RecvCommit recv_trigger;
        method Action datain(ChannelMessageBits msg_bits);
            trigger_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return may_dequeue_trigger;
        endmethod
    endinterface

    interface RecvCommit recv_feedback;
        method Action datain(ChannelMessageBits msg_bits);
            feedback_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return may_dequeue_feedback;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            `DEBUG_SELECT_DISPLAY(("Select: ack. Next_idx is ", fshow(next_idx)));
            cur_idx[1] <= next_idx;
            phase[1] <= next_phase;
            captured_trigger_et[1] <= next_captured_et;
            truly_done[1] <= next_truly_done;
            if (maybe_channel_inner_stream_end(output_message)) rg_outputs_end_token_acked[1] <= True;
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Select .x) begin
            output_idx <= x.output_idx;
            my_id <= tagged Valid GlobalPortID { sid: sid, pid: x.output_idx };
            max_idx <= tagged Valid x.ctr_max;
            cur_idx[0] <= 0;
            phase[0] <= ReadyForTrigger;
            captured_trigger_et[0] <= 0;
            truly_done[0] <= False;
            init_data <= x.init_data;
            init_st <= x.init_st;
            init_t_st <= x.init_t_st;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            max_idx <= tagged Invalid;
            cur_idx[0] <= 0;
            phase[0] <= ReadyForTrigger;
            truly_done[0] <= False;
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
