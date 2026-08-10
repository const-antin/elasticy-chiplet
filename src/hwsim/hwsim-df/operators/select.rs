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
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{
        advance_on_nothing, dequeue_ctr_max_tile, dequeue_trigger_and_check_is_last, enqueue_now, wait_until,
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
    trigger: Receiver<Message>,
    feedback: Receiver<Message>,
    output: Sender<Message>,
}

impl Select {
    pub fn new(
        ctr_max: Receiver<Message>,
        init: TaggedTile,
        trigger: Receiver<Message>,
        feedback: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            ctr_max,
            init,
            trigger,
            feedback,
            output,
            context_info: ContextInfo::default(),
        };
        s.ctr_max.attach_receiver(&s);
        s.trigger.attach_receiver(&s);
        s.feedback.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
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
        self.next_feedback_tile();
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
}

impl Context for Select {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let is_last_invocation = dequeue_trigger_and_check_is_last(&self.time, &self.trigger);
            // Delivered up front, before any of this invocation's real
            // steps run -- see module doc. Can differ invocation to
            // invocation; that's the whole point.
            let ctr_max = dequeue_ctr_max_tile(&self.time, &self.ctr_max);
            assert!(ctr_max > 0, "Select: ctr_max must be at least 1, got 0");

            // Step 0: always the config-baked init, never `feedback`.
            enqueue_now(&self.time, &self.output, Message::Tile(self.init));
            self.time.incr_cycles(1);

            if ctr_max == 1 {
                // Step 0 is also the real last step of this invocation.
                if is_last_invocation {
                    enqueue_now(&self.time, &self.output, Message::End);
                    self.time.incr_cycles(1);
                    self.discard_one_feedback();
                    self.drain_feedback_end();
                    return;
                }
                self.discard_one_feedback();
                continue;
            }

            // Steps 1..ctr_max-1: forward feedback's data/st/t_st
            // verbatim -- feedback's own "is this the end" doesn't mean
            // anything on its own; only `is_last_invocation` (captured
            // above, before this loop) decides whether the real last
            // step here also closes the stream.
            let mut ended = false;
            for i in 1..ctr_max {
                let t = self.next_feedback_tile();
                enqueue_now(&self.time, &self.output, Message::Tile(t));
                self.time.incr_cycles(1);

                if i == ctr_max - 1 && is_last_invocation {
                    enqueue_now(&self.time, &self.output, Message::End);
                    self.time.incr_cycles(1);
                    ended = true;
                    break;
                }
            }

            self.discard_one_feedback();
            if ended {
                self.drain_feedback_end();
                return;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

    fn tile_msg(data: u128) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data },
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
        let init = TaggedTile { tile: Tile { data: 100 }, st: 0, t_st: 0 };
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
        let init = TaggedTile { tile: Tile { data: 42 }, st: 0, t_st: 0 };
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
        let init = TaggedTile { tile: Tile { data: 100 }, st: 0, t_st: 0 };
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
        let init = TaggedTile { tile: Tile { data: 100 }, st: 0, t_st: 0 };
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
}
