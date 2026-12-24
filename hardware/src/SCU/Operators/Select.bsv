import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_SELECT 1
// GH#3 [T5] diagnosis: the masked layer wedges with ZERO SELECT_TRACE lines
// near the deadlock, which means `compute`'s guard is false rather than
// `compute` firing and starving. The heartbeat reads ONLY registers, so it
// still fires in exactly that case -- it was added for the hd32 deadlock with
// the same signature. Enabled while diagnosing; turn off before landing.
`define SELECT_HEARTBEAT 1
`define DEBUG_SELECT_DISPLAY(args) (`DEBUG_SELECT != 0 ? $display args : noAction)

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
    // GH#3 [T5]: OPTIONAL per-step index port. Present in the interface
    // unconditionally (every meta unit instantiates one mkSelect, so the
    // wires exist regardless) but only ROUTED when the config supplies
    // `index_output_idx`; when it doesn't, nothing is ever staged here and
    // the port is invisible to the schedule.
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_index;
    method Bool all_outputs_end_token_dequeued();
endinterface

// Scan-loop feedback register. Cycles through ctr_max steps forever -- no
// idle state, no reconfiguration needed between invocations -- driven by
// the SAME trigger stream that restarts Counter (see HwSimCounter.bsv's
// own triggered mode). Step 0 of every invocation always reads
// `recv_trigger`, not `recv_feedback`; its payload is ignored (matching
// Counter's own convention). Consequently there is no `rank`, no inferred
// invocation-boundary detection, and no unreachable "phantom" step -- the
// real last step (ctr_max-1) always has a real `ctr` pairing.
//
// == Where the stream end comes from ==
// The end of the stream is a standalone out-of-band Tag_EndToken message,
// not an inline field on a tile, so it arrives strictly AFTER the last
// real trigger tile. An earlier revision of this module exploited the
// opposite property: when the end token WAS a field on the trigger tile,
// step 0 could read it and know up front whether the invocation it was
// about to start would be the last one ("the answer arrives before the
// run starts"), then stamp it onto that invocation's final output. That is
// no longer possible, and no lookahead replaces it: completion is now
// simply OBSERVED, once and globally, when the trigger port presents its
// Tag_EndToken (`rg_trigger_ended`). Select then emits its own terminal
// Tag_EndToken after every context has drained, mirroring mkCounter's
// `emit_end_token`. The three input ports each drain their own end token
// (the `ctr_max` burst's and the feedback loop's carry no information
// Select needs, but must not be left sitting at a channel head).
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
// that needs it to drain before advancing -- deadlocks forever if the
// terminal invocation is denied its discard. An earlier revision had
// exactly that bug, because a per-context `truly_done` flag latched in the
// same transaction as the terminal step's own output and its `compute`
// guard then refused to re-enter `AwaitingDiscard`. That flag is gone
// (completion is observed from the trigger's end token instead, see
// above), so `AwaitingDiscard` is now reachable unconditionally and the
// hazard cannot recur -- but the requirement it protected is real and is
// why the guard still admits a discard independently of whether any
// context could start new work. Found by actually running a compiled
// 3-Scan FlashAttention cascade to completion on the real 4x4 fabric --
// placement gives the fold's feedback-return path genuine multi-hop
// interconnect latency, which is what exposes the race against that final
// feedback tile arriving. `ScanLoopIntegrationTest.bsv`'s
// `bc_next.all_outputs_end_token_dequeued()` checks assert the same
// invariant this fix restores, but its tightly-coupled direct FIFO wiring
// doesn't reproduce the race either way (passes with or without this
// fix) -- they're regression coverage for the invariant, not a
// reproduction of the original bug.
//
// == Multiple control contexts (num_contexts > 1) ==
// A Scan whose carried state spans multiple physical tiles gets
// `S = num_contexts` INDEPENDENT control contexts (one per physical tile; see
// docs/scan-multi-physical-tile-state-design.md §6): the downtiler appends the
// state's fold axes INSIDE the scanned axis, so physical tiles arrive
// interleaved per step (step0: sub0..subS-1, step1: sub0..subS-1, ...)
// and each is an independent loop carry. A single-context Select on that
// stream chains physical tile s's accumulator into physical tile s+1's recurrence:
// all counts stay right (so everything drains and LOOKS healthy) but the
// numbers are wrong.
//
// Of the per-invocation state above only `phase` is banked per context
// (Vector#(MAX_SCAN_CONTEXTS, SelectPhase), one bit each); the step index
// and trip count are shared, because the round-robin schedule below keeps
// every active context in the same round (see `rg_step`). No tile data is
// stored per context either way -- the loop-carried value only ever lives
// in flight on the feedback path. Messages are dealt to contexts
// round-robin by two mod-S counters:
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
// across sequential rounds). The single terminal Tag_EndToken is emitted
// only once EVERY context has finished its last invocation and consumed
// that invocation's trailing stale fold (`all_contexts_drained`), so it
// cannot overtake work still in flight on a higher-indexed context.
// `num_contexts == 1` reduces exactly to the original behaviour. The Rust
// mirrors live in hwsim's `elasticy/elements/meta.rs` (`Cfg::Select`) and
// `hwsim-df/operators/select.rs`.
(* synthesize *)
module mkSelect#(
    Bit#(4) stage_position
    ) (Select_IFC);

    Wire#(ChannelMessage) trigger_message <- mkWire;
    Wire#(ChannelMessage) ctr_max_message <- mkWire;
    Wire#(ChannelMessage) feedback_message <- mkWire;

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    // The step index and trip count are shared by every context rather than
    // banked per context, because the round-robin schedule keeps all active
    // contexts in the same round: `out_ctx` advances one context per ack'd
    // emission and wraps once per step, so context k is only ever read while
    // `out_ctx == k`, at which point its index is by construction the round's
    // index. `rg_step` therefore advances once per ROUND (on the wrap in
    // `ack`), not once per emission -- advancing it per emission would hand
    // the next context in the same round an index one too high.
    //
    // This is what keeps MAX_SCAN_CONTEXTS affordable: banking these two
    // 16-bit fields per context cost 32 flops per context in every Select in
    // the fabric (one per meta unit), which dominated the parameter's area.
    // What is left genuinely needs to be per context: `phase` alone, one bit.
    Reg#(UInt#(16)) rg_step[2] <- mkCReg(2, 0);
    Wire#(UInt#(16)) next_idx <- mkDWire(0);
    // Captured from each invocation's OWN `ctr_max` tile at its step 0
    // (not from config -- see module doc), applied to that same
    // invocation's remaining real steps. Concurrently-active contexts are
    // required to share it (see the check in `compute`), which is what lets
    // one register stand in for the old per-context bank.
    Reg#(UInt#(16)) rg_mx[2] <- mkCReg(2, 0);
    Wire#(UInt#(16)) next_max_idx <- mkDWire(0);

    // First invocation of each context starts ReadyForTrigger (nothing to
    // discard yet); every subsequent one starts AwaitingDiscard.
    Reg#(Vector#(MAX_SCAN_CONTEXTS, SelectPhase)) phase[2] <- mkCReg(2, replicate(ReadyForTrigger));
    Wire#(SelectPhase) next_phase <- mkDWire(ReadyForTrigger);
    PulseWire discard_committed <- mkPulseWire;

    // Latches once the trigger stream has delivered its standalone
    // Tag_EndToken: no further invocation will ever start, on any context.
    // This replaces the old per-context `captured_trigger_et`/`truly_done`
    // pair, which could only work while the end token was an inline field
    // on the trigger TILE (readable at step 0, before the invocation ran).
    // Now that the end is a separate message arriving strictly AFTER the
    // last real trigger tile, "is this the final invocation?" is simply not
    // knowable at step 0 -- so completion is no longer predicted per
    // invocation, it is observed once, globally, here.
    Reg#(Bool) rg_trigger_ended <- mkReg(False);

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

`ifdef SELECT_HEARTBEAT
    Reg#(Bit#(32)) rg_hb_cyc <- mkReg(0);
`endif
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    // Diagnostics only: SELECT_TRACE lines carried no unit identity, so a
    // wedged Select could be observed but not NAMED. Mirrors my_id.Valid.sid.id
    // as a plain field so every trace line can print it unconditionally
    // (my_id is a Maybe, awkward to print inline in every rule).
    Reg#(UInt#(16)) rg_dbg_sid <- mkReg(16'hFFFF);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    // ---- GH#3 [T5]: the optional secondary port (index OR emit_final) ----
    // Enabled purely by config; False leaves every wire below inert.
    // When `rg_emit_final` is True, `send_index` emits each context's final
    // feedback tile in AwaitingDiscard (t_st-free Reduce mode) instead of
    // per-step indices, and `Select` performs no `t_st` bumping.
    Reg#(Bool) rg_index_enabled <- mkReg(False);
    Reg#(Bool) rg_emit_final <- mkReg(False);
    Wire#(Maybe#(ChannelMessage)) index_message <- mkDWire(tagged Invalid);
    Reg#(Bool) rg_index_end_acked[2] <- mkCReg(2, True);
    Wire#(Bool) next_may_dequeue_feedback_final <- mkDWire(False);

    // A step's two emissions must retire TOGETHER. The meta unit enqueues to
    // each output FIFO independently (`enqueue_outputs`), so one port can
    // accept while the other is full -- and `compute` re-stages the identical
    // output every cycle until its state commits, which would re-present an
    // already-taken tile and emit it twice. These sticky flags record "this
    // port has taken the current emission"; `dataout` then hides it, and the
    // shared state commits only once both are in. This is exactly
    // `Broadcast.bsv`'s `dequeued[]`/`all_dequeued` pattern -- see its
    // `accept` rule -- which is the in-repo precedent for a multi-output
    // operator with independent per-port backpressure.
    Reg#(Bool) rg_taken_data <- mkReg(False);
    Reg#(Bool) rg_taken_index <- mkReg(False);
    PulseWire pw_ack_data <- mkPulseWire;
    PulseWire pw_ack_index <- mkPulseWire;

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

    // Each input port's own standalone Tag_EndToken is consumed by its own
    // rule below, and likewise produces no output, so these are direct too.
    // One rule per port, each reading only its OWN wire: an mkWire read
    // imposes "written this cycle" on the whole rule, so a single combined
    // rule would only ever fire on cycles where ALL THREE ports happened to
    // present simultaneously -- which is not guaranteed and would wedge.
    Wire#(Bool) may_dequeue_trigger_end <- mkDWire(False);
    Wire#(Bool) may_dequeue_ctr_max_end <- mkDWire(False);
    Wire#(Bool) may_dequeue_feedback_end <- mkDWire(False);

    // Separate rule (not `compute`) so this only ever touches phase's
    // write port -- same reasoning as elsewhere in this file: the
    // AwaitingDiscard step produces no output, so there is no `ack()`
    // call to hang a port-1 commit off of. The discarded tile belonged to
    // context `fb_ctx` (the feedback owner), which also advances here --
    // discards consume feedback but never emit, so `out_ctx` stays put.
    // bsc reports this as conflicting on phase/fb_ctx port 1 with whichever
    // rule commits an emission, and drops the loser's write.
    //
    // The DIRECTION FLIPPED with GH#3. Before the index port the commit lived
    // in `send_ack` and bsc preferred it over this rule (dropping the
    // `discard_committed` pulse); now the commit is its own `commit_emission`
    // rule and bsc prefers THIS one instead. Verified from the G0010 the
    // build actually emits -- do not re-derive it from the old comment.
    //
    // Either direction is unreachable for the same reason: `compute`
    // discards XOR emits -- the AwaitingDiscard branch never writes
    // output_message, and output_message is a wire, so a commit can only
    // land on a cycle that emitted. If compute is ever changed to discard
    // and emit in the same cycle this becomes a live bug, in whichever
    // direction bsc happens to pick.
    rule commit_discard if (!reconfiguring &&& configured == CONFIGURED
                            &&& (discard_committed
                                 || (rg_emit_final &&& pw_ack_index &&& next_may_dequeue_feedback_final)));
        `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] commit_discard: discard/final completed for ctx=%0d, phase -> ReadyForTrigger", $time, rg_dbg_sid, fb_ctx[1]));
        if (rg_emit_final && pw_ack_index && next_may_dequeue_feedback_final) begin
            may_dequeue_feedback_discard <= True;
        end
        // Port-1 reads here (not port 0): a CReg's port-0 read can't pair
        // with a port-1 write inside one rule, and port 1 sees the same
        // value anyway (no port-0 write can intervene mid-cycle).
        phase[1] <= update(phase[1], fb_ctx[1], ReadyForTrigger);
        fb_ctx[1] <= ctx_incr(fb_ctx[1]);
    endrule

    // The trigger stream's end: authoritative "no more invocations".
    rule consume_trigger_end if (!reconfiguring &&& configured == CONFIGURED
                                 &&& !rg_trigger_ended
                                 &&& trigger_message.body matches tagged Tag_EndToken);
        `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] trigger stream ended", $time, rg_dbg_sid));
        may_dequeue_trigger_end <= True;
        rg_trigger_ended <= True;
    endrule

    // `ctr_max`'s own end (mkAR_Const emits one after its burst) and the
    // feedback loop's end (BinaryMap's, once its inputs end) carry no
    // information Select needs -- but they must still be drained, or they
    // sit at their channel heads forever and whatever is upstream of them
    // can never report itself drained.
    rule consume_ctr_max_end if (!reconfiguring &&& configured == CONFIGURED
                                 &&& ctr_max_message.body matches tagged Tag_EndToken);
        may_dequeue_ctr_max_end <= True;
    endrule

    rule consume_feedback_end if (!reconfiguring &&& configured == CONFIGURED
                                  &&& feedback_message.body matches tagged Tag_EndToken);
        may_dequeue_feedback_end <= True;
    endrule

    // Every context has finished its last invocation AND consumed that
    // invocation's trailing stale fold, and no new invocation can start.
    // Only contexts below `num_contexts` are ever scheduled, so the rest
    // are held at their reset values and must not be consulted.
    // `rg_step == 0` covers the old per-context `cur_idx[k] == 0` test for
    // every context at once: the step is shared, so no context can be
    // mid-invocation while it reads zero. That leaves `phase`, tested as one
    // flat masked compare rather than a per-context loop.
    //
    // How this is written matters, so don't "simplify" it back:
    //
    //  * An accumulate-over-contexts `for` loop elaborates into a `&&` chain
    //    one level deep per context. That is a MAX_SCAN_CONTEXTS-deep
    //    combinational chain in a rule predicate, and at 256 it also exceeds
    //    the C++ backend's 256-level bracket nesting limit, so Bluesim fails
    //    to compile at all.
    //  * A `Bit#(MAX_SCAN_CONTEXTS)` masked compare fixes the depth but needs
    //    a 256-bit literal to build the mask, and the Bluesim backend emits a
    //    reference to it without a declaration (`UWide_literal_256_h1`),
    //    which also fails to compile.
    //
    // `fold` combines in a BALANCED tree, so this is depth log2(256) = 8 with
    // no wide literal anywhere. Contexts at or above `num_contexts` are never
    // scheduled and are held at their reset value, so they read as drained.
    function Bool and2(Bool a, Bool b) = a && b;
    function Bool ctx_drained(Integer k) =
        (fromInteger(k) >= num_contexts) || (phase[0][k] == ReadyForTrigger);

    function Bool all_contexts_drained();
        Vector#(MAX_SCAN_CONTEXTS, Bool) per_ctx = genWith(ctx_drained);
        return (rg_step[0] == 0) && fold(and2, per_ctx);
    endfunction

    rule emit_end_token if (!reconfiguring &&& configured == CONFIGURED
                            &&& rg_trigger_ended
                            &&& all_contexts_drained()
                            &&& (rg_outputs_end_token_acked[0] == False
                                 || (rg_index_enabled && rg_index_end_acked[0] == False)));
        let end_id = (isValid(my_id) ? my_id.Valid
                                     : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0});
        // Each port is staged only until ITS OWN end token is acked; one
        // port draining first must not re-present an End the other already
        // took. DAM-side and hardware-side both need the index port's End,
        // or whatever consumes the mask never learns the stream closed.
        if (rg_outputs_end_token_acked[0] == False) begin
            output_message <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: end_id };
        end
        if (rg_index_enabled && rg_index_end_acked[0] == False) begin
            index_message <= tagged Valid ChannelMessage { body: tagged Tag_EndToken, id: end_id };
        end
    endrule

    // Debug-only: fires on EVERY set_new_config call (even ones that keep
    // the same config), independent of the compute rule's own guard --
    // lets a real fabric run reveal a reconfiguration nobody expected.
    rule monitor_reconfig if (reconfiguring);
        `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] set_new_config called: configured_was=", $time, rg_dbg_sid, fshow(configured), " cur_idx_was=%0d phase_was=", rg_step[0], fshow(phase[0][out_ctx[0]]), " trigger_ended_was=%b", rg_trigger_ended));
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
                          || phase[0][out_ctx[0]] == ReadyForTrigger));
        let fbc = fb_ctx[0];
        let outc = out_ctx[0];
        UInt#(16) i = rg_step[0];
        if (i != rg_last_logged_i || phase[0][outc] != rg_last_logged_phase) begin
            `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] compute fired: out_ctx=%0d fb_ctx=%0d i=%0d phase=", $time, rg_dbg_sid, outc, fbc, i, fshow(phase[0][outc])));
            rg_last_logged_i <= i;
            rg_last_logged_phase <= phase[0][outc];
        end

        GlobalPortID gen_id = isValid(my_id) ? my_id.Valid :
            GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};

        if (phase[0][fbc] == AwaitingDiscard) begin
            `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] AwaitingDiscard (ctx=%0d)", $time, rg_dbg_sid, fbc));
            // Discard exactly one stale feedback tile (the extra fold from
            // the invocation context `fbc` just finished -- by the schedule
            // its own fold is at the feedback head exactly now) before
            // anything else touches feedback. No output; cur_idx stays 0.
            // Takes priority over emissions: an emission at step >= 1
            // would want the feedback head for itself, and one at step 0
            // is merely delayed a cycle (same as the single-context
            // behaviour, where AwaitingDiscard blocked step 0 too).
            if (feedback_message.body matches tagged Tag_Data .*) begin
                if (rg_emit_final) begin
                    // Reduce emit_final mode: forward the final feedback tile
                    // on `send_index` instead of discarding it, and dequeue
                    // feedback only once downstream acks `send_index`.
                    `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] AwaitingDiscard: emitting final feedback on secondary port", $time, rg_dbg_sid));
                    index_message <= tagged Valid feedback_message;
                    next_may_dequeue_feedback_final <= True;
                end else begin
                    `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] AwaitingDiscard: feedback present, discarding", $time, rg_dbg_sid));
                    may_dequeue_feedback_discard <= True;
                    discard_committed.send();
                end
            end else begin
                `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] AwaitingDiscard: feedback NOT present this cycle", $time, rg_dbg_sid));
            end
        end else if (i == 0) begin
            // Step 0 of context `outc`: consume the trigger AND `ctr_max`
            // together (a joint two-port dequeue, mirroring BinaryMap's
            // own pairwise dequeue) -- neither is meaningful alone for
            // this invocation. Trigger's payload is ignored (only its
            // end_token matters, captured for later); `ctr_max`'s payload
            // IS this invocation's real trip count, read fresh here (not
            // from a register) since it can differ every invocation.
            if (trigger_message.body matches tagged Tag_Data .trigger_tuple
                &&& ctr_max_message.body matches tagged Tag_Data .ctr_max_tuple) begin
                let trig_data = tpl_1(trigger_tuple);
                let trig_st = tpl_2(trigger_tuple);
                let trig_t_st = tpl_3(trigger_tuple);
                let ctr_max_data = tpl_1(ctr_max_tuple);
                let ctr_max_st = tpl_2(ctr_max_tuple);
                let ctr_max_t_st = tpl_3(ctr_max_tuple);
                if (ctr_max_data matches tagged Tag_Tile .ctr_max_tile) begin
                    UInt#(16) mx = unpack(truncate(ctr_max_tile));
                    Bool is_last_step = (i + 1 == mx);
                    // Concurrently-active contexts must share a trip count
                    // (module doc); sim-visible complaint only -- the Rust
                    // sims hard-assert the same invariant. `outc != 0` means
                    // earlier contexts of this same round already captured
                    // theirs into `rg_mx`, so one compare covers the whole
                    // round -- and it has to, since collapsing the per-context
                    // bank is only sound while this holds.
                    if (num_contexts > 1 && outc != 0 && mx != rg_mx[0]) begin
                        $display("[SELECT t=%0d] ERROR: concurrent scan invocations with different trip counts (ctx=%0d got ctr_max=%0d, round has %0d)", $time, outc, mx, rg_mx[0]);
                    end
                    next_may_dequeue_trigger <= True;
                    next_may_dequeue_ctr_max <= True;
                    // `mx == 1`: step 0 is also this invocation's final
                    // step, so the loop's added level closes here (skipped in
                    // t_st-free `emit_final` mode).
                    TileSt step0_t_st = (is_last_step && !rg_emit_final) ? (init_t_st + 1) : init_t_st;
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(tagged Tag_Tile scalar_to_tile(init_data), init_st, step0_t_st),
                        id: gen_id
                    };
                    // GH#3: step 0 of context `outc` is global index
                    // `0*num_contexts + outc`. Disabled in `emit_final` mode.
                    if (rg_index_enabled && !rg_emit_final) begin
                        UInt#(16) idx_val = zeroExtend(outc);
                        index_message <= tagged Valid ChannelMessage {
                            body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(idx_val)), init_st, step0_t_st),
                            id: gen_id
                        };
                    end
                    next_idx <= is_last_step ? 0 : (i + 1);
                    next_max_idx <= mx;
                    next_phase <= is_last_step ? AwaitingDiscard : ReadyForTrigger;
                    `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] step0 fired: ctx=%0d mx=%0d is_last=%b -> next_phase=", $time, rg_dbg_sid, outc, mx, is_last_step, fshow(is_last_step ? AwaitingDiscard : ReadyForTrigger)));
                end
            end
        end else if (fbc == outc) begin
            // Steps 1..mx-1 of context `outc`: forward feedback's
            // data/st/t_st verbatim. `mx` is this context's own value,
            // captured once at its step 0. The feedback head is guaranteed
            // to be this context's own previous fold (feedback message k is
            // the fold of output k, owner k mod S); the `fbc == outc`
            // condition is that invariant made explicit -- by the schedule
            // it always holds by the time this branch is reached (any
            // earlier-owned feedback was already forwarded or discarded
            // above).
            UInt#(16) mx = rg_mx[0];
            Bool is_last_step = (i + 1 == mx);
            if (feedback_message.body matches tagged Tag_Data .inner_tuple) begin
                let inner_data = tpl_1(inner_tuple);
                let fb_st = tpl_2(inner_tuple);
                let fb_t_st = tpl_3(inner_tuple);
                next_may_dequeue_feedback <= True;
                // T_ST.md rule 2: a Scan loop is an outer-loop replay that
                // "adds a logical dim", and "the added level must appear in
                // t_st". Nothing else can supply it: the streamed operand
                // carries no per-invocation boundary (only a global end
                // mark), and PromoteOuter fires on a stream's global
                // EndToken rather than per invocation. Select is the only
                // place that knows, from ctr_max, which step closes the
                // loop. Bump rather than overwrite, so the operand's own
                // logical levels survive beneath the loop's.
                //
                // The fold downstream sets tokens_from_input_1 (the carried
                // state's PHYSICAL tokens are meaningless), so BinaryMap
                // takes max(t_st) across both operands to keep this level.
                TileSt out_t_st = (is_last_step && !rg_emit_final) ? (fb_t_st + 1) : fb_t_st;
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Data tuple3(inner_data, fb_st, out_t_st),
                    id: feedback_message.id
                };
                // GH#3: context `outc` at step `i` is global index
                // `i*num_contexts + outc`. Disabled in `emit_final` mode.
                if (rg_index_enabled && !rg_emit_final) begin
                    UInt#(16) idx_val = i * zeroExtend(num_contexts) + zeroExtend(outc);
                    index_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(tagged Tag_Tile resize(pack(idx_val)), fb_st, out_t_st),
                        id: feedback_message.id
                    };
                end
                next_idx <= is_last_step ? 0 : (i + 1);
                // next_max_idx defaults to 0 (mkDWire); explicitly hold it
                // steady here since ack() commits it every cycle regardless
                // of branch, and this branch doesn't want to change it --
                // only step 0 (above) ever captures a new value.
                next_max_idx <= mx;
                next_phase <= is_last_step ? AwaitingDiscard : ReadyForTrigger;
                `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] step i=%0d fired: ctx=%0d mx=%0d is_last=%b -> next_phase=", $time, rg_dbg_sid, i, outc, mx, is_last_step, fshow(is_last_step ? AwaitingDiscard : ReadyForTrigger)));
            end else begin
                `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] step i=%0d (ctx=%0d): feedback NOT present this cycle", $time, rg_dbg_sid, i, outc));
            end
        end
    endrule

    // Heartbeat. Reads ONLY registers -- deliberately NOT the trigger/ctr_max/
    // feedback wires -- so it fires even on cycles when `compute` cannot,
    // which is exactly the case that produced zero SELECT_TRACE lines in the
    // hd32 deadlock. Distinguishes "never configured" from "configured but
    // starved", and prints the schedule state a wedge would freeze at.
`ifdef SELECT_HEARTBEAT
    rule select_heartbeat;
        rg_hb_cyc <= rg_hb_cyc + 1;
        if (rg_hb_cyc[11:0] == 0) begin
            // REGISTERS ONLY -- never the trigger/ctr_max/feedback wires. An
            // mkWire read would impose "written this cycle" on this rule and
            // it would stop firing in exactly the situation it exists to
            // observe.
            //
            // The GH#3 fields are the point of this print: `taken_d`/`taken_x`
            // are the sticky per-port flags that gate `commit_emission`, and
            // if the two ports ever get stuck disagreeing, the shared state
            // never advances and `compute`'s guard goes false -- which is the
            // signature seen on the masked layer (zero SELECT_TRACE lines for
            // 5,000 cycles before the deadlock detector fires).
            `DEBUG_SELECT_DISPLAY(("[SELECT_HB t=%0d sid=%0d] configured=%0d nctx=%0d step=%0d mx=%0d out_ctx=%0d fb_ctx=%0d ph0=%0d ph1=%0d trig_ended=%0d | idx_en=%0d taken_d=%0d taken_x=%0d end_d=%0d end_x=%0d",
                                   $time, rg_dbg_sid, pack(configured), num_contexts, rg_step[0], rg_mx[0],
                                   out_ctx[0], fb_ctx[0], pack(phase[0][0]), pack(phase[0][1]),
                                   pack(rg_trigger_ended),
                                   pack(rg_index_enabled), pack(rg_taken_data),
                                   pack(rg_taken_index),
                                   pack(rg_outputs_end_token_acked[0]),
                                   pack(rg_index_end_acked[0])));
        end
    endrule
`endif

    // Retire a staged emission once EVERY active output port has taken it.
    // With one port this reduces exactly to the old `send.ack()` body; with
    // two, no single ack knows whether the step is finished, so the commit
    // cannot live in either one. Same shape as `Broadcast.bsv`'s `accept`.
    //
    // Guarded off the terminal EndToken: that message owns no schedule slot
    // (see `send.ack()` below), so committing the round-robin bookkeeping for
    // it would corrupt already-drained contexts.
    //
    // Like the old `send.ack()`, this touches `phase`/`fb_ctx` on port 1 and
    // so conflicts with `commit_discard`. That was already true and is safe
    // for the same reason: `compute` discards XOR emits, so the two never
    // have work in the same cycle.
    // Clear the per-port "already taken" flags across a reconfiguration.
    // Deliberately a rule and not part of `set_new_config`: `dataout` reads
    // these, and a method that writes them would be ordered after `dataout`,
    // closing the cycle
    //   set_new_config -> emit_end_token -> send_index_dataout -> set_new_config
    // that bsc rejects (G0041). Mutually exclusive with `commit_emission`,
    // which requires `!reconfiguring`.
    rule clear_taken_on_reconfig if (reconfiguring);
        rg_taken_data <= False;
        rg_taken_index <= False;
    endrule

    rule commit_emission if (!reconfiguring &&& configured == CONFIGURED
                             &&& !maybe_channel_inner_stream_end(output_message));
        Bool data_in  = pw_ack_data || rg_taken_data;
        Bool index_in = !(rg_index_enabled && !rg_emit_final) || pw_ack_index || rg_taken_index;
        if (data_in && index_in) begin
            let outc = out_ctx[1];
            `DEBUG_SELECT_DISPLAY(("[SELECT_TRACE t=%0d sid=%0d] commit_emission: ctx=%0d next_idx=%0d next_phase=", $time, rg_dbg_sid, outc, next_idx, fshow(next_phase)));
            phase[1] <= update(phase[1], outc, next_phase);
            // Once per ROUND, not once per emission (see `rg_step`).
            if (ctx_incr(outc) == 0) rg_step[1] <= next_idx;
            rg_mx[1] <= next_max_idx;
            out_ctx[1] <= ctx_incr(outc);
            if (next_may_dequeue_feedback) fb_ctx[1] <= ctx_incr(fb_ctx[1]);
            ack_may_dequeue_trigger <= next_may_dequeue_trigger;
            ack_may_dequeue_ctr_max <= next_may_dequeue_ctr_max;
            ack_may_dequeue_feedback <= next_may_dequeue_feedback;
            rg_taken_data <= False;
            rg_taken_index <= False;
        end else begin
            // Partial acceptance: remember which port is already satisfied so
            // `dataout` stops re-presenting it, and hold the shared state.
            rg_taken_data <= data_in;
            rg_taken_index <= index_in;
        end
    endrule

    interface RecvCommit recv_trigger;
        method Action datain(ChannelMessageBits msg_bits);
            trigger_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return ack_may_dequeue_trigger || may_dequeue_trigger_end;
        endmethod
    endinterface

    interface RecvCommit recv_ctr_max;
        method Action datain(ChannelMessageBits msg_bits);
            ctr_max_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return ack_may_dequeue_ctr_max || may_dequeue_ctr_max_end;
        endmethod
    endinterface

    interface RecvCommit recv_feedback;
        method Action datain(ChannelMessageBits msg_bits);
            feedback_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return ack_may_dequeue_feedback || may_dequeue_feedback_discard
                   || may_dequeue_feedback_end;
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
            if (maybe_channel_inner_stream_end(output_message)) begin
                // The terminal Tag_EndToken from `emit_end_token`, not a
                // context's emission: it owns no slot, so none of the
                // round-robin bookkeeping applies (the staged next_* wires
                // are all at their defaults here, and committing them would
                // corrupt already-drained contexts).
                rg_outputs_end_token_acked[1] <= True;
            end else begin
                // The shared state commits in `commit_emission`, once every
                // active port has taken this emission -- not here.
                pw_ack_data.send();
            end
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            // Stop re-presenting an emission this port already took, or the
            // meta unit would enqueue it a second time while the other port
            // is still catching up.
            return rg_taken_data ? tagged Invalid : fmap(pack, output_message);
        endmethod
    endinterface

    // GH#3 [T5]: the optional index port. Inert unless the config supplied
    // `index_output_idx` -- `index_message` is only ever staged behind
    // `rg_index_enabled`, so with the port off this never presents anything.
    interface SendCommit send_index;
        method Action ack();
            if (maybe_channel_inner_stream_end(index_message)) begin
                rg_index_end_acked[1] <= True;
            end else begin
                pw_ack_index.send();
            end
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return rg_taken_index ? tagged Invalid : fmap(pack, index_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Select .x) begin
            output_idx <= x.output_idx;
            my_id <= tagged Valid GlobalPortID { sid: sid, pid: zeroExtend(x.output_idx) };
            rg_dbg_sid <= sid.id;
            rg_mx[0] <= 0;
            rg_step[0] <= 0;
            phase[0] <= replicate(ReadyForTrigger);
            rg_trigger_ended <= False;
            out_ctx[0] <= 0;
            fb_ctx[0] <= 0;
            num_contexts <= (x.num_contexts == 0) ? 1 : x.num_contexts;
            rg_index_enabled <= isValid(x.index_output_idx);
            rg_emit_final <= x.emit_final && isValid(x.index_output_idx);
            rg_index_end_acked[0] <= !isValid(x.index_output_idx);
            init_data <= x.init_data;
            init_st <= x.init_st;
            init_t_st <= x.init_t_st;
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            `DEBUG_SELECT_DISPLAY(("[SELECT_CFG t=%0d] CONFIGURED sid=%0d out_idx=%0d num_contexts=%0d trig_idx=%0d ctr_idx=%0d fb_idx=%0d",
                                   $time, sid.id, x.output_idx, ((x.num_contexts == 0) ? 1 : x.num_contexts),
                                   x.trigger_input_idx, x.ctr_max_input_idx, x.feedback_input_idx));
        end else begin
            rg_mx[0] <= 0;
            rg_step[0] <= 0;
            phase[0] <= replicate(ReadyForTrigger);
            rg_trigger_ended <= False;
            out_ctx[0] <= 0;
            fb_ctx[0] <= 0;
            rg_outputs_end_token_acked[0] <= True;
            rg_index_enabled <= False;
            rg_emit_final <= False;
            rg_index_end_acked[0] <= True;
        end
        configured <= next_configured;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        // Both ports must have retired their End, or an upstream Broadcast
        // waiting on this Select can report itself done while the mask chain
        // is still open.
        return rg_outputs_end_token_acked[1] && rg_index_end_acked[1];
    endmethod
endmodule
