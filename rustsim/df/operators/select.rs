#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Counter-keyed feedback mux for a `Scan` loop, driven by the SAME
//! trigger stream that restarts `Counter` (see `counter.rs`'s triggered
//! mode) — mirrors `Select.bsv`'s design exactly: step 0 of every
//! invocation reads `trigger` (never `feedback`), and
//! `dequeue_trigger_and_check_is_last` tells us, before the invocation's
//! real steps are even processed, whether this is the final one. That
//! answer decides whether this invocation's own last real step
//! (`ctr_max-1`, read from `feedback`) also closes with `Message::End`.
//! No lookahead on `feedback` itself is ever needed — the risk the
//! generic "hold back and wait for confirmation" approach has (a real
//! last piece of data could be stranded forever if confirmation never
//! arrives) simply doesn't exist here, because the confirmation already
//! arrived *before* the data, not after.
//!
//! `ctr_max` itself is now a real per-invocation channel, not a
//! compile-time constant -- structurally shaped exactly like `trigger`
//! (one real tile per invocation), consumed in lockstep with it via
//! [`dequeue_ctr_max_tile`] at step 0, before any of that invocation's
//! real steps run. This is real per-invocation metadata (e.g. a
//! request's sequence length) delivered up front, not something derived
//! by counting `feedback`'s own payload -- so this doesn't reopen the
//! lookahead risk above; it's the exact same "answer arrives before the
//! data" trick, on a second channel.
//!
//! Every invocation leaves exactly one extra `feedback` tile to discard,
//! including the last one: a real upstream `Map`/`BinaryMap` always
//! folds all `ctr_max` of this invocation's `Select` outputs against a
//! real operand (one fold per output step, `0..ctr_max-1`), but
//! `Select`'s own real reads from `feedback` are only `ctr_max - 1`
//! (steps `1..ctr_max-1` — step 0 always comes from `trigger`/init, never
//! `feedback`). Unlike `Select.bsv`, where an unconsumed tile can just
//! sit forever in a hardware FIFO harmlessly, DAM's channels hard-close
//! once a receiver is dropped — so the final invocation must *also*
//! discard its own extra fold and drain `feedback`'s one-time terminal
//! `Message::End` before returning, or the upstream producer panics
//! trying to enqueue into an already-dropped receiver.
//!
//! ## Multiple control contexts (`num_contexts` > 1)
//!
//! When a `Scan`'s carried state is larger than one physical tile, the
//! downtiler splits it into `S = fold_r * fold_c` independent physical tile
//! recurrences and delivers them interleaved per step:
//! `step0: sub0..subS-1, step1: sub0..subS-1, ...` (the fold axes are
//! appended *inside* the scanned axis). A single-context `Select` chains
//! "whatever arrived last into whatever arrives next", which feeds
//! physical tile s's accumulator into physical tile s+1's recurrence — every count
//! stays right (so the graph drains and looks healthy) but the numbers
//! are wrong. See `docs/scan-multi-physical-tile-state-design.md` §5-§6.
//!
//! The fix is S independent *control contexts* — just
//! `(idx, ctr_max, is_last_invocation, pending_discard)` each; no tile
//! data, since the loop-carried value only ever lives in flight on the
//! feedback channel. Messages are dealt to contexts round-robin
//! (`arrival_index mod S`), valid precisely because the arrival order is
//! that dense `(step, sub)` walk. Consequences that all follow from the
//! single global schedule (output position p belongs to context p mod S):
//!
//! * `trigger`/`ctr_max` are consumed at step-0 slots in schedule order,
//!   which is exactly their arrival order — one per context per outer
//!   invocation, same total cardinality as before (the downtiler's
//!   `compute_scan_invocations` already multiplies in the tile fold).
//! * `feedback` message k is the fold of output k, so its owner is
//!   context k mod S — always equal to the context whose turn it is to
//!   read feedback. Consumed strictly in FIFO order; a context in
//!   `pending_discard` finds its own stale tile at the head.
//! * Concurrent invocations MUST share a trip count (asserted): the
//!   interleaved stream contract only makes sense if all S sub-loops of
//!   one outer step advance in lockstep. Trip counts may still differ
//!   across *sequential* rounds.
//! * The globally-final trigger (the one followed by `Message::End`)
//!   lands on the highest-indexed context active in the final round,
//!   whose last real step is also the globally-last output — so
//!   `Message::End` still rides on real, kept output data.
//!
//! `num_contexts == 1` reduces exactly to the original behaviour.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::compiler::df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{
        advance_on_nothing, dequeue_ctr_max_tile, enqueue_now, wait_until,
    },
};

#[context_macro]
pub struct Select {
    /// One real tile per invocation -- this invocation's trip count,
    /// delivered up front (see module doc). Not a per-step index stream.
    ctr_max: Receiver<Message>,
    /// Step-0 payload: a parameter, not a channel -- fixed at
    /// construction, same spirit as `nodes::Select::init` on the IR side.
    /// Its own st/t_st (baked in here) are used verbatim on every step 0.
    init: TaggedTile,
    trigger: Option<Receiver<Message>>,
    feedback: Receiver<Message>,
    output: Sender<Message>,
    /// Number of independent control contexts -- one per hardware
    /// physical tile of the carried state (see module doc). `1` for a state
    /// that fits one physical tile.
    num_contexts: usize,
    /// OPTIONAL per-step index output (GH#3 ragged-padding mask).
    ///
    /// `None` -- the default, and what every existing caller gets -- means
    /// no second channel exists at all, so a `Scan` that needs no mask
    /// costs exactly what it costs today. This matters: the hardware
    /// mirror instantiates a `Select` in EVERY meta unit, so the port has
    /// to be opt-in per config rather than unconditional.
    ///
    /// When `Some`, emits exactly one tile per DATA emission, carrying that
    /// emission's index along the scanned axis, with `st`/`t_st` mirroring
    /// the data tile so a downstream zip stays aligned by construction.
    /// That alignment is the whole point: `mask_wip/README.md` records five
    /// attempts that produced a correct index from a SEPARATE operator and
    /// deadlocked, because nothing kept the two streams advancing together.
    index_output: Option<Sender<Message>>,
    /// When `true`, `index_output` carries each invocation's final feedback
    /// tile (emitted in place of discarding it) instead of per-step indices,
    /// and `Select` performs no `t_st` bumping (`t_st`-free Reduce mode).
    emit_final: bool,
    /// When `> 0`, enables stop-token-triggered zero-padding ragged Reduce
    /// mode (no `ctr_max` count stream, no `trigger` channel). `ctr_max`
    /// carries a lockstep reference tap of the input stream; sequences close
    /// when `tile.st as usize >= stop_rank`.
    stop_rank: usize,
}

impl Select {
    pub fn new(
        ctr_max: Receiver<Message>,
        init: TaggedTile,
        trigger: Receiver<Message>,
        feedback: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        Self::new_with_contexts(ctr_max, init, trigger, feedback, output, 1)
    }

    /// `Select` with the optional per-step index output wired (GH#3).
    #[allow(clippy::too_many_arguments)]
    pub fn new_with_contexts_and_index(
        ctr_max: Receiver<Message>,
        init: TaggedTile,
        trigger: Receiver<Message>,
        feedback: Receiver<Message>,
        output: Sender<Message>,
        num_contexts: usize,
        index_output: Sender<Message>,
    ) -> Self {
        Self::build(
            ctr_max, init, Some(trigger), feedback, output, num_contexts,
            Some(index_output), false, 0,
        )
    }

    /// `Select` in `t_st`-free Reduce mode: emits each context's final
    /// feedback tile on `final_output` (instead of discarding it) and never
    /// bumps `t_st`.
    #[allow(clippy::too_many_arguments)]
    pub fn new_with_contexts_and_final(
        ctr_max: Receiver<Message>,
        init: TaggedTile,
        trigger: Receiver<Message>,
        feedback: Receiver<Message>,
        output: Sender<Message>,
        num_contexts: usize,
        final_output: Sender<Message>,
    ) -> Self {
        Self::build(
            ctr_max, init, Some(trigger), feedback, output, num_contexts,
            Some(final_output), true, 0,
        )
    }

    /// `Select` in stop-token-triggered zero-padding ragged `t_st`-free Reduce mode
    /// (no count stream, no trigger channel; `stop_ref` carries input stop tokens).
    #[allow(clippy::too_many_arguments)]
    pub fn new_with_contexts_and_final_stop_ref(
        stop_ref: Receiver<Message>,
        init: TaggedTile,
        feedback: Receiver<Message>,
        output: Sender<Message>,
        num_contexts: usize,
        final_output: Sender<Message>,
        stop_rank: usize,
    ) -> Self {
        Self::build(
            stop_ref, init, None, feedback, output, num_contexts,
            Some(final_output), true, stop_rank,
        )
    }

    /// `Select` in stop-token-triggered zero-padding `Scan` mode (no count
    /// stream, no trigger channel; `stop_ref` carries input stop tokens,
    /// `emit_final = false`, optional `index_output`).
    #[allow(clippy::too_many_arguments)]
    pub fn new_with_contexts_stop_ref_scan(
        stop_ref: Receiver<Message>,
        init: TaggedTile,
        feedback: Receiver<Message>,
        output: Sender<Message>,
        num_contexts: usize,
        index_output: Option<Sender<Message>>,
        stop_rank: usize,
    ) -> Self {
        Self::build(
            stop_ref, init, None, feedback, output, num_contexts,
            index_output, false, stop_rank,
        )
    }

    pub fn new_with_contexts(
        ctr_max: Receiver<Message>,
        init: TaggedTile,
        trigger: Receiver<Message>,
        feedback: Receiver<Message>,
        output: Sender<Message>,
        num_contexts: usize,
    ) -> Self {
        Self::build(ctr_max, init, Some(trigger), feedback, output, num_contexts, None, false, 0)
    }

    #[allow(clippy::too_many_arguments)]
    fn build(
        ctr_max: Receiver<Message>,
        init: TaggedTile,
        trigger: Option<Receiver<Message>>,
        feedback: Receiver<Message>,
        output: Sender<Message>,
        num_contexts: usize,
        index_output: Option<Sender<Message>>,
        emit_final: bool,
        stop_rank: usize,
    ) -> Self {
        assert!(num_contexts >= 1, "Select: num_contexts must be at least 1");
        let s = Self {
            ctr_max,
            init,
            trigger,
            feedback,
            output,
            num_contexts,
            index_output,
            emit_final,
            stop_rank,
            context_info: ContextInfo::default(),
        };
        s.ctr_max.attach_receiver(&s);
        if let Some(tr) = &s.trigger {
            tr.attach_receiver(&s);
        }
        s.feedback.attach_receiver(&s);
        s.output.attach_sender(&s);
        if let Some(ix) = &s.index_output {
            ix.attach_sender(&s);
        }
        s
    }

    /// Emit this data emission's index on the optional index port.
    ///
    /// Under strided dealing (chunk `c` owns KV tiles `j = c mod C`) the
    /// output position IS the global index along the scanned axis, so
    /// context `c` at step `k` is emitting global index `k*S + c`. No new
    /// state is needed to produce it -- and the same holds in `Select.bsv`,
    /// where `rg_step` and `out_ctx` already exist.
    fn emit_index(&self, step: usize, ctx: usize, like: &TaggedTile) {
        if self.emit_final {
            return;
        }
        if let Some(ix) = &self.index_output {
            enqueue_now(
                &self.time,
                ix,
                Message::Tile(TaggedTile {
                    tile: Tile { data: (step * self.num_contexts + ctx) as u128 , ..Default::default() },
                    st: like.st,
                    t_st: like.t_st,
                }),
            );
        }
    }

    /// Mirror the data port's terminal `End` onto the index port. DAM
    /// channels hard-close on receiver drop, so a missing `End` here wedges
    /// the mask chain rather than merely leaking a message.
    fn end_index(&self) {
        if self.emit_final {
            return;
        }
        if let Some(ix) = &self.index_output {
            enqueue_now(&self.time, ix, Message::End);
        }
    }

    fn next_feedback_tile(&self) -> TaggedTile {
        loop {
            match self.feedback.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.feedback.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::Tile(t) => return t,
                        other => panic!("Select: expected Tile on feedback, got {other:?}"),
                    }
                }
                PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                PeekResult::Closed => panic!("Select: feedback channel closed without Message::End"),
            }
        }
    }

    /// Discards exactly one stale feedback tile -- the extra fold every
    /// invocation leaves behind (see module doc): `feedback`'s upstream
    /// `Map` always produces `ctr_max` folds per invocation (one per
    /// `Select` output step, steps `0..ctr_max-1`), but `Select`'s own
    /// real reads from `feedback` are only `ctr_max - 1` (steps
    /// `1..ctr_max-1` -- step 0 comes from `trigger`/init, never
    /// `feedback`). That leftover fold exists for *every* invocation,
    /// including the last -- unlike `Select.bsv`, where an unconsumed
    /// tile can just sit forever in a hardware FIFO harmlessly, DAM's
    /// channels hard-close once a receiver is dropped, so failing to
    /// drain this on the final invocation leaves the upstream
    /// `Broadcast`/`Map` trying to enqueue into an already-dropped
    /// receiver once `Select` returns -- a real (if silent, since it
    /// panics on a DAM-internal thread rather than the test's own) bug
    /// this fixes.
    fn discard_one_feedback(&self) {
        let t = self.next_feedback_tile();
        if self.emit_final {
            if let Some(out) = &self.index_output {
                enqueue_now(&self.time, out, Message::Tile(t));
            }
        }
    }

    /// Drains `feedback`'s single terminal `Message::End` -- called only
    /// after the final invocation's own [`discard_one_feedback`], once
    /// `feedback`'s upstream `Map` has no more invocations left to fold,
    /// so nothing else will ever arrive after it.
    fn drain_feedback_end(&self) {
        loop {
            match self.feedback.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.feedback.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::End => return,
                        other => panic!("Select: expected End draining feedback after final invocation, got {other:?}"),
                    }
                }
                PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                PeekResult::Closed => panic!("Select: feedback channel closed before its terminal End arrived"),
            }
        }
    }

    /// Like [`dequeue_trigger_and_check_is_last`], but non-panicking on
    /// stream end: returns `None` when the next trigger message is the
    /// channel's terminal `Message::End` (left un-consumed, matching the
    /// existing convention) or the channel is closed -- i.e. there are no
    /// more invocations for the context asking. `Some(is_last)` otherwise.
    fn try_dequeue_trigger_and_check_is_last(&self) -> Option<bool> {
        let trigger = self.trigger.as_ref().expect("Select: trigger channel required in non-ragged mode");
        loop {
            match trigger.peek() {
                PeekResult::Something(el) => {
                    if matches!(el.data, Message::End) {
                        return None;
                    }
                    wait_until(&self.time, el.time);
                    let m = trigger.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::Tile(_) => break,
                        other => panic!("Select: trigger channel: expected Tile, got {other:?}"),
                    }
                }
                PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                PeekResult::Closed => return None,
            }
        }
        loop {
            match trigger.peek() {
                PeekResult::Something(el) => return Some(matches!(el.data, Message::End)),
                PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                PeekResult::Closed => return Some(true),
            }
        }
    }

    fn try_dequeue_stop_ref(&self) -> Option<u8> {
        loop {
            match self.ctr_max.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.ctr_max.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::Tile(t) => return Some(t.st),
                        Message::End => return None,
                        other => panic!("Select: stop_ref channel: expected Tile or End, got {other:?}"),
                    }
                }
                PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                PeekResult::Closed => return None,
            }
        }
    }
}

/// Per-context control state (see module doc: ~4 fields per hardware
/// physical tile of the carried state, no tile data whatsoever).
#[derive(Clone, Copy, Debug)]
struct CtxState {
    /// `0` = next real action is step 0 (joint trigger+ctr_max read plus
    /// init emission); `1..ctr_max-1` = real steps read from `feedback`.
    idx: usize,
    /// This invocation's trip count, captured at its step 0.
    ctr_max: usize,
    /// Whether this invocation's trigger was the globally-final one.
    is_last_invocation: bool,
    /// One stale feedback tile (the extra fold the previous invocation
    /// left behind) still needs discarding before this context's next
    /// step 0 -- or before the trailing drain, if no next step 0 comes.
    pending_discard: bool,
    /// This context saw the trigger stream end at its step-0 slot (or
    /// emitted the global `Message::End` itself): it never fires again.
    retired: bool,
}

impl Context for Select {
    fn init(&mut self) {}

    /// Round-robin schedule over `num_contexts` control contexts (module
    /// doc): output position p belongs to context p mod S, so each visit
    /// to a context performs exactly one of its steps. `S == 1` walks the
    /// identical sequence the original single-loop implementation did.
    fn run(&mut self) {
        if self.stop_rank > 0 {
            let count = self.num_contexts;
            let mut out_pos = 0usize;
            while let Some(ref_st) = self.try_dequeue_stop_ref() {
                let emitted = if out_pos < count {
                    self.init
                } else {
                    self.next_feedback_tile()
                };
                enqueue_now(&self.time, &self.output, Message::Tile(emitted));
                if !self.emit_final {
                    if let Some(ix) = &self.index_output {
                        enqueue_now(
                            &self.time,
                            ix,
                            Message::Tile(TaggedTile {
                                tile: Tile { data: out_pos as u128, ..Default::default() },
                                st: emitted.st,
                                t_st: emitted.t_st,
                            }),
                        );
                    }
                }
                self.time.incr_cycles(1);
                out_pos += 1;
                if ref_st as usize >= self.stop_rank {
                    let fb_finals = out_pos.min(count);
                    for _ in 0..fb_finals {
                        self.discard_one_feedback();
                        self.time.incr_cycles(1);
                    }
                    if self.emit_final {
                        if let Some(out) = &self.index_output {
                            for _ in fb_finals..count {
                                enqueue_now(&self.time, out, Message::Tile(self.init));
                                self.time.incr_cycles(1);
                            }
                        }
                    }
                    out_pos = 0;
                }
            }
            enqueue_now(&self.time, &self.output, Message::End);
            if let Some(out) = &self.index_output {
                enqueue_now(&self.time, out, Message::End);
            }
            self.time.incr_cycles(1);
            self.drain_feedback_end();
            return;
        }

        let s = self.num_contexts;
        let mut ctxs = vec![
            CtxState {
                idx: 0,
                ctr_max: 0,
                is_last_invocation: false,
                pending_discard: false,
                retired: false,
            };
            s
        ];

        let mut c = 0usize; // context whose schedule slot this is
        while !ctxs.iter().all(|x| x.retired) {
            if ctxs[c].retired {
                c = (c + 1) % s;
                continue;
            }

            if ctxs[c].idx == 0 {
                // This context's previous invocation (if any) left one
                // stale fold in the feedback FIFO; by the schedule it is
                // at the head exactly now -- discard before reading the
                // next trigger (and before discovering there is none).
                if ctxs[c].pending_discard {
                    self.discard_one_feedback();
                    ctxs[c].pending_discard = false;
                }
                match self.try_dequeue_trigger_and_check_is_last() {
                    None => {
                        // No more invocations for anyone; this context
                        // is done (its discard, if any, just happened).
                        ctxs[c].retired = true;
                    }
                    Some(is_last_invocation) => {
                        let ctr_max = dequeue_ctr_max_tile(&self.time, &self.ctr_max);
                        assert!(ctr_max > 0, "Select: ctr_max must be at least 1, got 0");
                        // Concurrent invocations must advance in lockstep
                        // -- the interleaved (step, sub) stream contract
                        // is meaningless otherwise (module doc).
                        for (o, other) in ctxs.iter().enumerate() {
                            if o != c && !other.retired && other.idx > 0 {
                                assert_eq!(
                                    other.ctr_max, ctr_max,
                                    "Select: concurrent invocations with different trip counts \
                                     (context {c} got ctr_max={ctr_max}, context {o} is mid-loop \
                                     with ctr_max={}); the interleaved physical tile stream cannot \
                                     express this",
                                    other.ctr_max
                                );
                            }
                        }

                        // Step 0: always the config-baked init, never
                        // `feedback`.
                        enqueue_now(&self.time, &self.output, Message::Tile(self.init));
                        // Step 0 of context `c` is global index `0*S + c`.
                        self.emit_index(0, c, &self.init);
                        self.time.incr_cycles(1);

                        if ctr_max == 1 {
                            // Step 0 is also this invocation's real last step.
                            ctxs[c].pending_discard = true;
                            if is_last_invocation {
                                enqueue_now(&self.time, &self.output, Message::End);
                                self.end_index();
                                self.time.incr_cycles(1);
                                ctxs[c].retired = true;
                            }
                        } else {
                            ctxs[c].idx = 1;
                            ctxs[c].ctr_max = ctr_max;
                            ctxs[c].is_last_invocation = is_last_invocation;
                        }
                    }
                }
            } else {
                // Steps 1..ctr_max-1: forward feedback's data/st/t_st
                // verbatim. By the schedule, the FIFO head is this
                // context's own previous fold (feedback message k is the
                // fold of output k, owner k mod S -- see module doc).
                let t = self.next_feedback_tile();
                enqueue_now(&self.time, &self.output, Message::Tile(t));
                self.emit_index(ctxs[c].idx, c, &t);
                self.time.incr_cycles(1);

                if ctxs[c].idx + 1 == ctxs[c].ctr_max {
                    ctxs[c].idx = 0;
                    ctxs[c].pending_discard = true;
                    if ctxs[c].is_last_invocation {
                        // Globally-last output (module doc: the final
                        // trigger lands on the highest-indexed context
                        // active in the last round, and concurrent trip
                        // counts are equal, so nothing emits after this).
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.end_index();
                        self.time.incr_cycles(1);
                        ctxs[c].retired = true;
                    }
                } else {
                    ctxs[c].idx += 1;
                }
            }

            c = (c + 1) % s;
        }

        // Every context's final invocation still left one stale fold in
        // the feedback FIFO (in FIFO order = order of the contexts' last
        // outputs); discard them all, then drain feedback's one terminal
        // `Message::End` (see `discard_one_feedback`'s doc for why even
        // the final invocation has one).
        for ctx in ctxs.iter_mut() {
            if ctx.pending_discard {
                self.discard_one_feedback();
                ctx.pending_discard = false;
            }
        }
        if self.emit_final {
            if let Some(out) = &self.index_output {
                enqueue_now(&self.time, out, Message::End);
                self.time.incr_cycles(1);
            }
        }
        self.drain_feedback_end();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

    fn tile_msg(data: u128) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data , ..Default::default() },
            st: 0,
            t_st: 0,
        })
    }

    fn data_then_end(data: Vec<Message>) -> Box<dyn Iterator<Item = Message>> {
        Box::new(data.into_iter().chain(std::iter::once(Message::End)))
    }

    fn triggers_then_end(n: usize) -> Box<dyn Iterator<Item = Message>> {
        Box::new((0..n).map(|_| tile_msg(0)).chain(std::iter::once(Message::End)))
    }

    /// One real tile per invocation (that invocation's trip count),
    /// trigger-shaped -- see `Select`'s module doc.
    fn ctr_max_stream(counts: Vec<usize>) -> Box<dyn Iterator<Item = Message>> {
        Box::new(counts.into_iter().map(|c| tile_msg(c as u128)).chain(std::iter::once(Message::End)))
    }

    #[dam::dam_macros::context_macro]
    struct Collector {
        input: Receiver<Message>,
        collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
    }

    impl Collector {
        fn new(input: Receiver<Message>, collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>) -> Self {
            let s = Self {
                input,
                collected,
                context_info: ContextInfo::default(),
            };
            s.input.attach_receiver(&s);
            s
        }
    }

    impl Context for Collector {
        fn init(&mut self) {}
        fn run(&mut self) {
            loop {
                match self.input.dequeue(&self.time) {
                    Ok(el) => {
                        self.collected.lock().unwrap().push(el.data);
                        self.time.incr_cycles(1);
                    }
                    Err(_) => return,
                }
            }
        }
    }

    /// `ctr_max=4`, single invocation (one trigger, immediately final):
    /// forwards init then 3 real feedback values, emits `End`, then
    /// still discards the one extra fold a real upstream `Map` always
    /// leaves behind (even on the final invocation -- see
    /// `discard_one_feedback`'s doc) and drains `feedback`'s own
    /// terminal `End` before returning, so the upstream producer never
    /// tries to enqueue into an already-dropped receiver.
    #[test]
    fn select_forwards_init_then_feedback_and_ends_on_final_trigger() {
        let mut pb = ProgramBuilder::default();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![4]), s_ctr));
        pb.add_child(GeneratorContext::new(move || triggers_then_end(1), s_trig));
        pb.add_child(GeneratorContext::new(
            // 3 real reads (steps 1..3) + 1 extra fold (the discard).
            move || data_then_end(vec![tile_msg(1), tile_msg(2), tile_msg(3), tile_msg(999)]),
            s_fb,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile { tile: Tile { data: 100 , ..Default::default() }, st: 0, t_st: 0 };
        pb.add_child(Select::new(r_ctr, init, r_trig, r_fb, s_out));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        assert_eq!(v.len(), 5, "expected 4 tiles + End, got {v:?}");
        let expect_data = [100u128, 1, 2, 3];
        for (i, &e) in expect_data.iter().enumerate() {
            match &v[i] {
                Message::Tile(t) => assert_eq!(t.tile.data, e, "mismatch at index {i}"),
                other => panic!("expected Tile at index {i}, got {other:?}"),
            }
        }
        assert!(matches!(v[4], Message::End));
    }

    /// `ctr_max=1`, single invocation: only the seed is ever forwarded as
    /// a real *step* -- but a real upstream `Map` still folds that one
    /// step against `input1`, producing exactly one fold on `feedback`
    /// that `Select` must still discard (and then drain the terminal
    /// `End` behind it) even though it never uses `feedback` for
    /// stepping itself.
    #[test]
    fn select_singleton_still_discards_one_extra_fold_on_final_trigger() {
        let mut pb = ProgramBuilder::default();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![1]), s_ctr));
        pb.add_child(GeneratorContext::new(move || triggers_then_end(1), s_trig));
        // One extra fold to discard, even though ctr_max=1 means Select
        // never reads feedback for its own stepping.
        pb.add_child(GeneratorContext::new(move || data_then_end(vec![tile_msg(999)]), s_fb));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile { tile: Tile { data: 42 , ..Default::default() }, st: 0, t_st: 0 };
        pb.add_child(Select::new(r_ctr, init, r_trig, r_fb, s_out));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        assert_eq!(v.len(), 2);
        match &v[0] {
            Message::Tile(t) => assert_eq!(t.tile.data, 42),
            other => panic!("expected Tile, got {other:?}"),
        }
        assert!(matches!(v[1], Message::End));
    }

    /// Two invocations off one static config: both leave behind one
    /// extra fold to discard -- invocation 1 (not final) discards it and
    /// loops back for the second trigger; invocation 2 (final) ends the
    /// stream on its own real last step, *then* still discards its own
    /// extra fold and drains `feedback`'s terminal `End` before
    /// returning (a real upstream `Map`/`Broadcast` always produces
    /// exactly `ctr_max` folds per invocation, whether or not it's the
    /// last one -- see `discard_one_feedback`'s doc). Mirrors the exact
    /// multi-invocation property `Select.bsv`'s `SelectTest.bsv` checks.
    #[test]
    fn select_runs_multiple_invocations_ending_only_on_the_final_trigger() {
        let mut pb = ProgramBuilder::default();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![3, 3]), s_ctr));
        pb.add_child(GeneratorContext::new(move || triggers_then_end(2), s_trig));
        // ctr_max=3: each invocation needs 2 real feedback tiles (steps
        // 1,2) + 1 extra fold to discard = 6 total feedback tiles --
        // invocation 1 (2 real + 1 discard) + invocation 2 (2 real + 1
        // discard, even though it's the final invocation).
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![
                tile_msg(200), tile_msg(300), tile_msg(999), // inv1: real, real, extra fold to discard
                tile_msg(400), tile_msg(500), tile_msg(888), // inv2: real, real, extra fold to discard
            ]),
            s_fb,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile { tile: Tile { data: 100 , ..Default::default() }, st: 0, t_st: 0 };
        pb.add_child(Select::new(r_ctr, init, r_trig, r_fb, s_out));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        // inv1: init, 200, 300 (3) + inv2: init, 400, 500 (3) + End = 7.
        assert_eq!(v.len(), 7, "expected 6 tiles + End, got {v:?}");
        let expect_data = [100u128, 200, 300, 100, 400, 500];
        for (i, &e) in expect_data.iter().enumerate() {
            match &v[i] {
                Message::Tile(t) => assert_eq!(t.tile.data, e, "mismatch at index {i}"),
                other => panic!("expected Tile at index {i}, got {other:?}"),
            }
        }
        assert!(matches!(v[6], Message::End));
    }

    /// The direct proof this is genuinely dynamic, not just wired-but-fixed:
    /// two invocations off the SAME `Select` instance with DIFFERENT trip
    /// counts (4 then 2), each delivered via its own `ctr_max` tile
    /// (real per-invocation metadata, not derived from `feedback`'s own
    /// payload -- see module doc). Invocation 1 (ctr_max=4) needs 3 real
    /// feedback reads + 1 discard; invocation 2 (ctr_max=2) needs only 1
    /// real feedback read + 1 discard.
    #[test]
    fn select_handles_different_trip_counts_across_invocations() {
        let mut pb = ProgramBuilder::default();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![4, 2]), s_ctr));
        pb.add_child(GeneratorContext::new(move || triggers_then_end(2), s_trig));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![
                tile_msg(10), tile_msg(20), tile_msg(30), tile_msg(999), // inv1 (ctr_max=4): 3 real + 1 discard
                tile_msg(40), tile_msg(888),                             // inv2 (ctr_max=2): 1 real + 1 discard
            ]),
            s_fb,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile { tile: Tile { data: 100 , ..Default::default() }, st: 0, t_st: 0 };
        pb.add_child(Select::new(r_ctr, init, r_trig, r_fb, s_out));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        // inv1: init, 10, 20, 30 (4) + inv2: init, 40 (2) + End = 7.
        assert_eq!(v.len(), 7, "expected 6 tiles + End, got {v:?}");
        let expect_data = [100u128, 10, 20, 30, 100, 40];
        for (i, &e) in expect_data.iter().enumerate() {
            match &v[i] {
                Message::Tile(t) => assert_eq!(t.tile.data, e, "mismatch at index {i}"),
                other => panic!("expected Tile at index {i}, got {other:?}"),
            }
        }
        assert!(matches!(v[6], Message::End));
    }

    /// Runs a `Select` with `num_contexts` contexts against fully scripted
    /// streams and returns the collected output payloads (with the trailing
    /// `End` asserted and stripped). `feedback` must contain exactly
    /// `sum(ctr_max per invocation)` tiles -- one fold per output, the
    /// last one of each context's final invocation being the stale tile
    /// that gets discarded.
    fn run_select_with_contexts(
        num_contexts: usize,
        n_triggers: usize,
        ctr_maxes: Vec<usize>,
        feedback: Vec<u128>,
        init_val: u128,
    ) -> Vec<u128> {
        let mut pb = ProgramBuilder::default();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || ctr_max_stream(ctr_maxes), s_ctr));
        pb.add_child(GeneratorContext::new(move || triggers_then_end(n_triggers), s_trig));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(feedback.into_iter().map(tile_msg).collect()),
            s_fb,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile { tile: Tile { data: init_val , ..Default::default() }, st: 0, t_st: 0 };
        pb.add_child(Select::new_with_contexts(r_ctr, init, r_trig, r_fb, s_out, num_contexts));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        assert!(
            matches!(v.last(), Some(Message::End)),
            "expected trailing End, got {v:?}"
        );
        v[..v.len() - 1]
            .iter()
            .map(|m| match m {
                Message::Tile(t) => t.tile.data,
                other => panic!("expected Tile, got {other:?}"),
            })
            .collect()
    }

    /// S=2 contexts, one invocation each (2 triggers), ctr_max=3, single
    /// round. Schedule: output position p belongs to context p mod 2, and
    /// feedback tile k is the fold of output k -- so the expected output
    /// is `[init, init, fb0, fb1, fb2, fb3]` with `fb4`/`fb5` (each
    /// context's stale final fold) discarded at the trailing drain. The
    /// old single-context chaining would instead have produced
    /// `[init, fb0, fb1, init, fb3, fb4]` -- mixing the two physical tiles'
    /// recurrences -- which is exactly the §5 bug this distinguishes.
    #[test]
    fn select_two_contexts_interleave_round_robin() {
        let out = run_select_with_contexts(
            2,
            2,
            vec![3, 3],
            vec![10, 20, 30, 40, 998, 999],
            100,
        );
        assert_eq!(out, vec![100, 100, 10, 20, 30, 40]);
    }

    /// S=2 contexts, TWO rounds each (4 triggers), ctr_max=2: exercises the
    /// mid-schedule stale-tile discard (each context discards its previous
    /// invocation's extra fold at its own next step-0 slot, in FIFO order)
    /// rather than only the trailing drain. fb2/fb3 (round-0 stales) and
    /// fb6/fb7 (round-1 stales) must be discarded; fb4/fb5 forwarded.
    #[test]
    fn select_two_contexts_discard_stale_folds_between_rounds() {
        let out = run_select_with_contexts(
            2,
            4,
            vec![2, 2, 2, 2],
            vec![0, 1, 902, 903, 4, 5, 906, 907],
            100,
        );
        assert_eq!(out, vec![100, 100, 0, 1, 100, 100, 4, 5]);
    }

    /// S=2, ctr_max=1: every step 0 is also a real last step; both
    /// contexts' single folds are stale and discarded at the drain, and
    /// the global End rides on the second context's (only) output.
    #[test]
    fn select_two_contexts_singleton_invocations() {
        let out = run_select_with_contexts(2, 2, vec![1, 1], vec![901, 902], 42);
        assert_eq!(out, vec![42, 42]);
    }

    /// S=3 with a trigger count that is NOT a multiple of S (4 triggers):
    /// the final round only activates context 0 (contexts 1 and 2 discover
    /// the trigger stream ended at their step-0 slots and retire after
    /// discarding their round-0 stales). Feedback layout, ctr_max=2:
    /// fb0..fb2 = round-0 step-1 forwards; fb3/fb4/fb5 = round-0 stales of
    /// ctx1/ctx2 (discarded mid-schedule)... -- laid out positionally:
    /// fold of output k is fb k. Outputs: p0..p2 = inits (r0), p3..p5 =
    /// forwards fb0..fb2, p6 = ctx0 r1 init (after discarding fb3), p7 =
    /// ctx0 r1 forward of fb6 (ctx1/ctx2 discarded fb4/fb5 when retiring),
    /// then End; fb7 = ctx0's final stale, trailing-drained.
    #[test]
    fn select_contexts_handle_trigger_count_not_multiple_of_contexts() {
        let out = run_select_with_contexts(
            3,
            4,
            vec![2, 2, 2, 2],
            vec![10, 20, 30, 940, 950, 960, 70, 980],
            7,
        );
        assert_eq!(out, vec![7, 7, 7, 10, 20, 30, 7, 70]);
    }

    /// Concurrent invocations with DIFFERENT trip counts are a contract
    /// violation (the interleaved physical tile stream cannot express them) and
    /// must panic loudly rather than silently desync.
    #[test]
    fn select_contexts_panic_on_concurrent_trip_count_mismatch() {
        let panicked = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let panicked2 = panicked.clone();
        let prev_hook = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            if info.to_string().contains("concurrent invocations with different trip counts") {
                panicked2.store(true, std::sync::atomic::Ordering::SeqCst);
            }
        }));
        // ctx0 gets ctr_max=3, ctx1 gets ctr_max=2 while ctx0 is mid-loop.
        let mut pb = ProgramBuilder::default();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();
        pb.add_child(GeneratorContext::new(move || ctr_max_stream(vec![3, 2]), s_ctr));
        pb.add_child(GeneratorContext::new(move || triggers_then_end(2), s_trig));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(1), tile_msg(2), tile_msg(3), tile_msg(4), tile_msg(5)]),
            s_fb,
        ));
        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile { tile: Tile { data: 0 , ..Default::default() }, st: 0, t_st: 0 };
        pb.add_child(Select::new_with_contexts(r_ctr, init, r_trig, r_fb, s_out, 2));
        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());
        std::panic::set_hook(prev_hook);
        assert!(
            panicked.load(std::sync::atomic::Ordering::SeqCst),
            "expected the concurrent trip-count mismatch assertion to fire"
        );
    }

    // ================= GH#3 / M2: per-step index output =================
    //
    // `mask_wip/README.md` records five attempts at a ragged-padding mask.
    // Every one produced a CORRECT index and still deadlocked, because the
    // index came from an operator independent of the data and nothing kept
    // the two advancing together. These tests pin the property that makes
    // the `Select`-sourced index different: it is emitted from the same
    // schedule slot as the data tile it describes, so alignment is
    // structural rather than something the graph has to maintain.

    /// Like `run_select_with_contexts`, but also wires the optional index
    /// port and returns `(data, index, st_t_st_pairs_match)`.
    fn run_select_with_index(
        num_contexts: usize,
        n_triggers: usize,
        ctr_maxes: Vec<usize>,
        feedback: Vec<u128>,
        init_val: u128,
    ) -> (Vec<u128>, Vec<u128>, bool) {
        let mut pb = ProgramBuilder::default();
        let (s_ctr, r_ctr) = pb.unbounded();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();
        let (s_ix, r_ix) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || ctr_max_stream(ctr_maxes), s_ctr));
        pb.add_child(GeneratorContext::new(move || triggers_then_end(n_triggers), s_trig));
        pb.add_child(GeneratorContext::new(
            move || data_then_end(feedback.into_iter().map(tile_msg).collect()),
            s_fb,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let got_ix = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(Collector::new(r_ix, got_ix.clone()));
        let init = TaggedTile { tile: Tile { data: init_val , ..Default::default() }, st: 0, t_st: 0 };
        pb.add_child(Select::new_with_contexts_and_index(
            r_ctr, init, r_trig, r_fb, s_out, num_contexts, s_ix,
        ));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        let x = got_ix.lock().unwrap().clone();
        assert!(matches!(v.last(), Some(Message::End)), "data: expected trailing End, got {v:?}");
        assert!(matches!(x.last(), Some(Message::End)), "index: expected trailing End, got {x:?}");

        // The index port must carry EXACTLY one tile per data tile: a zip
        // downstream pairs them positionally, so any cardinality drift is a
        // deadlock (or a silent mispairing) rather than a rounding issue.
        assert_eq!(
            v.len(), x.len(),
            "index stream length {} != data stream length {} -- the two ports must \
             emit in lockstep", x.len(), v.len()
        );

        let unpack = |ms: &[Message]| -> Vec<(u128, u8, u8)> {
            ms[..ms.len() - 1].iter().map(|m| match m {
                Message::Tile(t) => (t.tile.data, t.st, t.t_st),
                other => panic!("expected Tile, got {other:?}"),
            }).collect()
        };
        let dv = unpack(&v);
        let xv = unpack(&x);
        // st/t_st must mirror the data tile, or the downstream zip's own
        // shape check trips (`map.rs` BinaryMap) exactly as it did for the
        // synthesized-boundary experiment in docs/flashdecode/START_HERE.md §3.
        let tags_match = dv.iter().zip(xv.iter()).all(|(d, i)| d.1 == i.1 && d.2 == i.2);

        (dv.iter().map(|t| t.0).collect(), xv.iter().map(|t| t.0).collect(), tags_match)
    }

    /// S=1: the index is just the step number, restarting at 0 each
    /// invocation. This is the ragged-decode case (`query_per_kvhead *
    /// head_dim` fits one physical tile), i.e. today's shipped baseline.
    #[test]
    fn select_index_single_context_counts_steps_and_resets_per_invocation() {
        let (data, index, tags) = run_select_with_index(
            1, 2, vec![3, 2], vec![10, 20, 30, 40, 50], 100,
        );
        assert_eq!(data, vec![100, 10, 20, 100, 40]);
        // inv1 has 3 steps, inv2 has 2 -- the index restarts, because the
        // mask predicate is per-request and must not carry across.
        assert_eq!(index, vec![0, 1, 2, 0, 1]);
        assert!(tags, "index st/t_st must mirror the data tile's");
    }

    /// S=4 contexts, one round of 3 steps each. Under strided dealing chunk
    /// `c` owns KV tiles `j = c mod C`, so the emission ORDER is already the
    /// global KV index -- the property that makes `k*S + c` correct and lets
    /// `Select.bsv` derive this from `rg_step`/`out_ctx` with no new state.
    #[test]
    fn select_index_multi_context_yields_global_strided_kv_index() {
        let fb: Vec<u128> = (0..12).map(|i| 1000 + i as u128).collect();
        let (_data, index, tags) = run_select_with_index(
            4, 4, vec![3, 3, 3, 3], fb, 100,
        );
        // Chunk c at step k carries global KV tile k*4 + c, and the
        // round-robin emits (step, ctx) in exactly that order.
        assert_eq!(index, (0..12).collect::<Vec<u128>>());
        assert!(tags, "index st/t_st must mirror the data tile's");
    }

    /// The degenerate trip count. `ctr_max == 1` closes the loop at step 0,
    /// which is the one path where the data emission is `init` AND terminal
    /// -- a spot where an easy implementation forgets to emit the index at
    /// all, silently shortening the stream by one per invocation.
    #[test]
    fn select_index_singleton_invocations_still_emit_one_index_each() {
        let (data, index, _) = run_select_with_index(
            1, 3, vec![1, 1, 1], vec![7, 8, 9], 100,
        );
        assert_eq!(data, vec![100, 100, 100]);
        assert_eq!(index, vec![0, 0, 0]);
    }

    /// Absent an explicit index sender, no channel is created and the
    /// operator behaves bit-identically to before. This is the port-pressure
    /// guarantee: every meta unit in the fabric holds a `Select`, so a scan
    /// that needs no mask must not pay for one.
    #[test]
    fn select_without_index_port_is_unchanged() {
        let with_none = run_select_with_contexts(2, 2, vec![3, 3], (0..6).collect(), 100);
        let (with_some, _, _) =
            run_select_with_index(2, 2, vec![3, 3], (0..6).collect(), 100);
        assert_eq!(
            with_none, with_some,
            "enabling the index port must not perturb the data stream"
        );
    }
}
