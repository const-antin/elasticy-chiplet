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
    interface RecvCommit#(ChannelMessageBits) recv_ctr_max;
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
// `ctr_max` itself is read the SAME way, at the SAME step 0, alongside
// `recv_trigger` (a joint two-port dequeue): one real tile per invocation
// carrying that invocation's real trip count. This is real per-invocation
// metadata (e.g. a request's sequence length), delivered up front before
// any of that invocation's real steps run -- NOT a per-step index stream,
// and NOT derived from `recv_feedback`'s own payload, so this doesn't
// reintroduce the lookahead risk the trigger trick above avoids; it's the
// exact same "answer arrives before the data" principle, on a second
// port. Different invocations off the same static config can have
// different trip counts.
//
// Between invocations there is exactly one stale `recv_feedback` tile to
// discard: BinaryMap still folds this invocation's last real step's data
// (whatever Select emitted for ctr_max-1) with a real operand, and that
// fold loops back here whether Select still wants it or not -- but step
// 0 of the next invocation reads the trigger, not feedback, so this one
// extra tile needs an explicit, deterministic discard (`AwaitingDiscard`)
// before resuming normal operation. Skipped only for the very first
// invocation, since nothing has been fed back yet.
//
// This same stale tile exists for the TERMINAL invocation too (BinaryMap
// folds ctr_max-1's data regardless of whether there's ever a next
// invocation to use it), and it still needs discarding -- not for Select's
// own sake, but because BinaryMap's own fan-out `Broadcast` (feedback plus
// a real downstream consumer, e.g. the next Scan in a cascade) can't
// report itself done until every active output, feedback included, is
// dequeued. Left unhandled, that Broadcast -- and anything upstream of it
// that needs it to drain before advancing -- deadlocks forever once
// `truly_done` latches, since `compute`'s original guard blocked it from
// ever re-entering `AwaitingDiscard` for the one invocation that actually
// needs it (`truly_done` and `phase<=AwaitingDiscard` commit in the same
// transaction as the terminal step's own output, so the guard below must
// let this SPECIFIC combination through: one last discard, never a new
// step). Found by actually running a compiled 3-Scan FlashAttention
// cascade to completion on the real 4x4 fabric -- placement gives the
// fold's feedback-return path genuine multi-hop interconnect latency,
// which is what actually exposes the race between `truly_done` committing
// and that final feedback tile arriving. `ScanLoopIntegrationTest.bsv`'s
// `bc_next.all_outputs_end_token_dequeued()` checks assert the same
// invariant this fix restores, but its tightly-coupled direct FIFO wiring
// doesn't reproduce the race either way (passes with or without this
// fix) -- they're regression coverage for the invariant, not a
// reproduction of the original bug.
//
// == Multiple control contexts (num_contexts > 1) ==
// A Scan whose carried state spans multiple hardware sub-tiles gets
// `S = num_contexts` INDEPENDENT control contexts (one per sub-tile; see
// docs/scan-multi-subtile-state-design.md §6): the downtiler appends the
// state's fold axes INSIDE the scanned axis, so sub-tiles arrive
// interleaved per step (step0: sub0..subS-1, step1: sub0..subS-1, ...)
// and each is an independent loop carry. A single-context Select on that
// stream chains sub-tile s's accumulator into sub-tile s+1's recurrence:
// all counts stay right (so everything drains and LOOKS healthy) but the
// numbers are wrong.
//
// All the per-invocation state above (cur_idx / max_idx / phase /
// captured_trigger_et / truly_done -- ~50 bits, no tile data, since the
// loop-carried value only ever lives in flight on the feedback path) is
// therefore banked per context (Vector#(MAX_SCAN_CONTEXTS, ...)), and
// messages are dealt to contexts round-robin by two mod-S counters:
//
//  * `out_ctx` owns the next OUTPUT slot: each emission (init or forward)
//    belongs to context (output position mod S); advanced on every ack'd
//    emission, never on discards. Trigger/ctr_max are consumed at step-0
//    slots in this same order -- exactly their arrival order, one pair
//    per context per outer invocation (`compute_scan_invocations` already
//    multiplies the trigger count by the tile fold, so cardinalities are
//    UNCHANGED from the single-context design).
//  * `fb_ctx` owns the next FEEDBACK tile: feedback message k is the fold
//    of output k, so its owner is context (k mod S); advanced on every
//    feedback consumption -- forwards AND discards. A context whose phase
//    is AwaitingDiscard finds its own stale fold at the feedback head
//    when `fb_ctx` reaches it, exactly as in the single-context story.
//
// Concurrently-active contexts must share a trip count (the interleaved
// stream cannot express anything else; trip counts may still differ
// across sequential rounds). The globally-final trigger lands on the
// highest-indexed context active in the last round, whose last real step
// is also the globally-last output -- so end_token still rides on real,
// kept output data. `num_contexts == 1` reduces exactly to the original
// behaviour. The Rust mirrors live in hwsim's `elasticy/elements/meta.rs`
// (`Cfg::Select`) and `hwsim-df/operators/select.rs`.
(* synthesize *)
module mkSelect#(
    Bit#(4) stage_position
    ) (Select_IFC);

    Wire#(ChannelMessage) trigger_message <- mkWire;
    Wire#(ChannelMessage) ctr_max_message <- mkWire;
    Wire#(ChannelMessage) feedback_message <- mkWire;

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    // Per-context control state (see the module doc's "Multiple control
    // contexts" section): index type covers 0..MAX_SCAN_CONTEXTS-1.
    Reg#(Vector#(MAX_SCAN_CONTEXTS, UInt#(16))) cur_idx[2] <- mkCReg(2, replicate(0));
    Wire#(UInt#(16)) next_idx <- mkDWire(0);
    // Captured from each invocation's OWN `ctr_max` tile at its step 0
    // (not from config -- see module doc), applied to that same
    // invocation's remaining real steps.
    Reg#(Vector#(MAX_SCAN_CONTEXTS, UInt#(16))) max_idx[2] <- mkCReg(2, replicate(0));
    Wire#(UInt#(16)) next_max_idx <- mkDWire(0);

    // First invocation of each context starts ReadyForTrigger (nothing to
    // discard yet); every subsequent one starts AwaitingDiscard.
    Reg#(Vector#(MAX_SCAN_CONTEXTS, SelectPhase)) phase[2] <- mkCReg(2, replicate(ReadyForTrigger));
    Wire#(SelectPhase) next_phase <- mkDWire(ReadyForTrigger);
    PulseWire discard_committed <- mkPulseWire;

    // Captured from each invocation's trigger at its step 0, applied to
    // that same invocation's real last step (ctr_max-1) later.
    Reg#(Vector#(MAX_SCAN_CONTEXTS, EndToken)) captured_trigger_et[2] <- mkCReg(2, replicate(0));
    Wire#(EndToken) next_captured_et <- mkDWire(0);

    // Latches once a context's real last step's end_token (from
    // captured_trigger_et) is 1 -- the true, once-ever completion signal.
    // From then on that context never starts another invocation (still
    // allowed exactly one more AwaitingDiscard, via `fb_ctx`).
    Reg#(Vector#(MAX_SCAN_CONTEXTS, Bool)) truly_done[2] <- mkCReg(2, replicate(False));
    Wire#(Bool) next_truly_done <- mkDWire(False);

    // Round-robin schedule counters (module doc): `out_ctx` = owner of the
    // next output slot (advanced on ack'd emissions); `fb_ctx` = owner of
    // the next feedback tile (advanced on forwards AND discards). With
    // num_contexts == 1 both stay 0 and everything reduces to the original
    // single-context behaviour.
    Reg#(UInt#(TLog#(MAX_SCAN_CONTEXTS))) out_ctx[2] <- mkCReg(2, 0);
    Reg#(UInt#(TLog#(MAX_SCAN_CONTEXTS))) fb_ctx[2] <- mkCReg(2, 0);
    Reg#(UInt#(TLog#(TAdd#(MAX_SCAN_CONTEXTS, 1)))) num_contexts <- mkReg(1);

    Reg#(Scalar) init_data <- mkReg(0);
    Reg#(StopToken) init_st <- mkReg(0);
    Reg#(TileSt) init_t_st <- mkReg(0);

    // Advance a context counter modulo the configured num_contexts.
    function UInt#(TLog#(MAX_SCAN_CONTEXTS)) ctx_incr(UInt#(TLog#(MAX_SCAN_CONTEXTS)) c);
        return (zeroExtend(c) + 1 >= num_contexts) ? 0 : c + 1;
    endfunction

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // Staged by `compute` when it wants to consume trigger/ctr_max/feedback
    // for a step that ALSO produces real output -- committed to an actual
    // upstream dequeue only from `ack()`, once the corresponding output has
    // genuinely been accepted downstream. Fixes a race where `compute`
    // used to dequeue its input in the same cycle it merely STAGED its
    // output (output_message, a DWire), with no way to know whether the
    // downstream FIFO could actually take that output this same cycle: if
    // it couldn't (ordinary transient backpressure), the staged output
    // was silently lost the very next cycle while the input that produced
    // it was already gone -- wedging the whole invocation forever, since
    // nothing else can ever re-supply that exact input. Holding the input
    // queued until its output is confirmed taken (matching Broadcast's
    // and TakeLast's own pattern) means `compute` just recomputes the
    // identical output from the still-queued input every cycle until
    // accepted, instead of losing it.
    Wire#(Bool) next_may_dequeue_trigger <- mkDWire(False);
    Wire#(Bool) next_may_dequeue_ctr_max <- mkDWire(False);
    Wire#(Bool) next_may_dequeue_feedback <- mkDWire(False);
    Wire#(Bool) ack_may_dequeue_trigger <- mkDWire(False);
    Wire#(Bool) ack_may_dequeue_ctr_max <- mkDWire(False);
    Wire#(Bool) ack_may_dequeue_feedback <- mkDWire(False);
    // AwaitingDiscard's feedback dequeue produces no output at all, so
    // there is no ack() to hang it off -- it stays direct, as before.
    Wire#(Bool) may_dequeue_feedback_discard <- mkDWire(False);

    // Separate rule (not `compute`) so this only ever touches phase's
    // write port -- same reasoning as elsewhere in this file: the
    // AwaitingDiscard step produces no output, so there is no `ack()`
    // call to hang a port-1 commit off of. The discarded tile belonged to
    // context `fb_ctx` (the feedback owner), which also advances here --
    // discards consume feedback but never emit, so `out_ctx` stays put.
    rule commit_discard if (discard_committed);
        `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] commit_discard: discard completed for ctx=%0d, phase -> ReadyForTrigger", $time, fb_ctx[1]));
        // Port-1 reads here (not port 0): a CReg's port-0 read can't pair
        // with a port-1 write inside one rule, and port 1 sees the same
        // value anyway (no port-0 write can intervene mid-cycle).
        phase[1] <= update(phase[1], fb_ctx[1], ReadyForTrigger);
        fb_ctx[1] <= ctx_incr(fb_ctx[1]);
    endrule

    // Debug-only: fires on EVERY set_new_config call (even ones that keep
    // the same config), independent of the compute rule's own guard --
    // lets a real fabric run reveal a reconfiguration nobody expected.
    rule monitor_reconfig if (reconfiguring);
        `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] set_new_config called: configured_was=", $time, fshow(configured), " cur_idx_was=%0d phase_was=", cur_idx[0][out_ctx[0]], fshow(phase[0][out_ctx[0]]), " truly_done_was=%b", truly_done[0][out_ctx[0]]));
    endrule

    // Debug-only: change-detected (not per-cycle) so a "hold and retry"
    // step re-firing for many cycles while waiting on backpressure doesn't
    // flood the log -- only the transitions are interesting. Reads only
    // registers (cur_idx, phase, truly_done), never feedback_message --
    // that wire must stay read ONLY inside the branch that already
    // legitimately conditions on it (below), since an unconditional read
    // of an mkWire imposes an implicit "written this cycle" condition on
    // the WHOLE rule, which would silently block step 0 (which never
    // touches feedback) and AwaitingDiscard from ever firing.
    Reg#(UInt#(16)) rg_last_logged_i <- mkReg(65535);
    Reg#(SelectPhase) rg_last_logged_phase <- mkReg(ReadyForTrigger);

    rule compute if (!reconfiguring &&& configured == CONFIGURED
                     &&& (phase[0][fb_ctx[0]] == AwaitingDiscard
                          || (!truly_done[0][out_ctx[0]]
                              && phase[0][out_ctx[0]] == ReadyForTrigger)));
        let fbc = fb_ctx[0];
        let outc = out_ctx[0];
        UInt#(16) i = cur_idx[0][outc];
        if (i != rg_last_logged_i || phase[0][outc] != rg_last_logged_phase) begin
            `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] compute fired: out_ctx=%0d fb_ctx=%0d i=%0d phase=", $time, outc, fbc, i, fshow(phase[0][outc]), " truly_done=%b", truly_done[0][outc]));
            rg_last_logged_i <= i;
            rg_last_logged_phase <= phase[0][outc];
        end

        GlobalPortID gen_id = isValid(my_id) ? my_id.Valid :
            GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};

        if (phase[0][fbc] == AwaitingDiscard) begin
            `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] AwaitingDiscard (ctx=%0d), truly_done=%b", $time, fbc, truly_done[0][fbc]));
            // Discard exactly one stale feedback tile (the extra fold from
            // the invocation context `fbc` just finished -- by the schedule
            // its own fold is at the feedback head exactly now) before
            // anything else touches feedback. No output; cur_idx stays 0.
            // Takes priority over emissions: an emission at step >= 1
            // would want the feedback head for itself, and one at step 0
            // is merely delayed a cycle (same as the single-context
            // behaviour, where AwaitingDiscard blocked step 0 too).
            if (feedback_message.body matches tagged Tag_Inner .*) begin
                `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] AwaitingDiscard: feedback present, discarding", $time));
                may_dequeue_feedback_discard <= True;
                discard_committed.send();
            end else begin
                `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] AwaitingDiscard: feedback NOT present this cycle", $time));
            end
        end else if (i == 0) begin
            // Step 0 of context `outc`: consume the trigger AND `ctr_max`
            // together (a joint two-port dequeue, mirroring BinaryMap's
            // own pairwise dequeue) -- neither is meaningful alone for
            // this invocation. Trigger's payload is ignored (only its
            // end_token matters, captured for later); `ctr_max`'s payload
            // IS this invocation's real trip count, read fresh here (not
            // from a register) since it can differ every invocation.
            if (trigger_message.body matches tagged Tag_Inner .trigger_tuple
                &&& ctr_max_message.body matches tagged Tag_Inner .ctr_max_tuple) begin
                let {trig_data, trig_st, trig_et, trig_t_st} = trigger_tuple;
                let {ctr_max_data, ctr_max_st, ctr_max_et, ctr_max_t_st} = ctr_max_tuple;
                if (ctr_max_data matches tagged Tag_Tile .ctr_max_tile) begin
                    UInt#(16) mx = unpack(truncate(ctr_max_tile));
                    Bool is_last_step = (i + 1 == mx);
                    // Concurrently-active contexts must share a trip count
                    // (module doc); sim-visible complaint only -- the Rust
                    // sims hard-assert the same invariant.
                    if (num_contexts > 1) begin
                        Bool mismatch = False;
                        for (Integer k = 0; k < valueOf(MAX_SCAN_CONTEXTS); k = k + 1) begin
                            if (fromInteger(k) != outc
                                && cur_idx[0][k] != 0
                                && max_idx[0][k] != mx) begin
                                mismatch = True;
                            end
                        end
                        if (mismatch) begin
                            $display("[SELECT t=%0d] ERROR: concurrent scan invocations with different trip counts (ctx=%0d got ctr_max=%0d)", $time, outc, mx);
                        end
                    end
                    next_may_dequeue_trigger <= True;
                    next_may_dequeue_ctr_max <= True;
                    EndToken out_end = is_last_step ? trig_et : 0; // only matters if mx==1
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile scalar_to_tile(init_data), init_st, out_end, init_t_st),
                        id: gen_id
                    };
                    next_idx <= is_last_step ? 0 : (i + 1);
                    next_captured_et <= trig_et;
                    next_max_idx <= mx;
                    next_truly_done <= is_last_step && (trig_et == 1);
                    next_phase <= is_last_step ? AwaitingDiscard : ReadyForTrigger;
                    `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] step0 fired: ctx=%0d mx=%0d is_last=%b trig_et=%0d -> next_truly_done=%b next_phase=", $time, outc, mx, is_last_step, trig_et, is_last_step && (trig_et==1), fshow(is_last_step ? AwaitingDiscard : ReadyForTrigger)));
                end
            end
        end else if (fbc == outc) begin
            // Steps 1..mx-1 of context `outc`: forward feedback's
            // data/st/t_st verbatim; feedback's own end_token is ignored --
            // end_token comes from this invocation's captured trigger et
            // instead. `mx` is this context's own value, captured once at
            // its step 0. The feedback head is guaranteed to be this
            // context's own previous fold (feedback message k is the fold
            // of output k, owner k mod S); the `fbc == outc` condition is
            // that invariant made explicit -- by the schedule it always
            // holds by the time this branch is reached (any earlier-owned
            // feedback was already forwarded or discarded above).
            UInt#(16) mx = max_idx[0][outc];
            Bool is_last_step = (i + 1 == mx);
            if (feedback_message.body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, fb_st, fb_et_unused, fb_t_st} = inner_tuple;
                next_may_dequeue_feedback <= True;
                EndToken out_end = is_last_step ? captured_trigger_et[0][outc] : 0;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data, fb_st, out_end, fb_t_st),
                    id: feedback_message.id
                };
                next_idx <= is_last_step ? 0 : (i + 1);
                // next_captured_et/next_max_idx default to 0 (mkDWire);
                // explicitly hold them steady here since ack() commits
                // them every cycle regardless of branch, and this branch
                // doesn't want to change them -- only step 0 (above) ever
                // captures new values.
                next_captured_et <= captured_trigger_et[0][outc];
                next_max_idx <= mx;
                next_truly_done <= is_last_step && (captured_trigger_et[0][outc] == 1);
                next_phase <= is_last_step ? AwaitingDiscard : ReadyForTrigger;
                `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] step i=%0d fired: ctx=%0d mx=%0d is_last=%b captured_et=%0d -> next_truly_done=%b next_phase=", $time, i, outc, mx, is_last_step, captured_trigger_et[0][outc], is_last_step && (captured_trigger_et[0][outc]==1), fshow(is_last_step ? AwaitingDiscard : ReadyForTrigger)));
            end else begin
                `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] step i=%0d (ctx=%0d): feedback NOT present this cycle", $time, i, outc));
            end
        end
    endrule

    interface RecvCommit recv_trigger;
        method Action datain(ChannelMessageBits msg_bits);
            trigger_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return ack_may_dequeue_trigger;
        endmethod
    endinterface

    interface RecvCommit recv_ctr_max;
        method Action datain(ChannelMessageBits msg_bits);
            ctr_max_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return ack_may_dequeue_ctr_max;
        endmethod
    endinterface

    interface RecvCommit recv_feedback;
        method Action datain(ChannelMessageBits msg_bits);
            feedback_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return ack_may_dequeue_feedback || may_dequeue_feedback_discard;
        endmethod
    endinterface

    interface SendCommit send;
        method Action ack();
            // The acked emission belongs to context `out_ctx[0]` (the one
            // `compute` staged this cycle's output for). Commit its state
            // and advance the output-slot owner; the feedback owner also
            // advances iff this emission was a forward (it consumed one
            // feedback tile). Discards never reach here (they stage no
            // output) -- they commit via `commit_discard` instead.
            // Port-1 reads (not port 0): a CReg port-0 read can't pair
            // with a port-1 write inside one action; port 1 sees the same
            // value `compute` staged against this cycle.
            let outc = out_ctx[1];
            `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d] send.ack(): ctx=%0d committing next_idx=%0d next_truly_done=%b next_phase=", $time, outc, next_idx, next_truly_done, fshow(next_phase)));
            cur_idx[1] <= update(cur_idx[1], outc, next_idx);
            phase[1] <= update(phase[1], outc, next_phase);
            captured_trigger_et[1] <= update(captured_trigger_et[1], outc, next_captured_et);
            max_idx[1] <= update(max_idx[1], outc, next_max_idx);
            truly_done[1] <= update(truly_done[1], outc, next_truly_done);
            out_ctx[1] <= ctx_incr(outc);
            if (next_may_dequeue_feedback) fb_ctx[1] <= ctx_incr(fb_ctx[1]);
            ack_may_dequeue_trigger <= next_may_dequeue_trigger;
            ack_may_dequeue_ctr_max <= next_may_dequeue_ctr_max;
            ack_may_dequeue_feedback <= next_may_dequeue_feedback;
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
            max_idx[0] <= replicate(0);
            cur_idx[0] <= replicate(0);
            phase[0] <= replicate(ReadyForTrigger);
            captured_trigger_et[0] <= replicate(0);
            truly_done[0] <= replicate(False);
            out_ctx[0] <= 0;
            fb_ctx[0] <= 0;
            num_contexts <= (x.num_contexts == 0) ? 1 : x.num_contexts;
            init_data <= x.init_data;
            init_st <= x.init_st;
            init_t_st <= x.init_t_st;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            max_idx[0] <= replicate(0);
            cur_idx[0] <= replicate(0);
            phase[0] <= replicate(ReadyForTrigger);
            truly_done[0] <= replicate(False);
            out_ctx[0] <= 0;
            fb_ctx[0] <= 0;
            rg_outputs_end_token_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
