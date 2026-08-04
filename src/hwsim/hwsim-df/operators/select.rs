#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Counter-keyed feedback mux for a `Scan` loop: forwards its static `init`
//! parameter on step 0 (not a channel — `init` is fixed at construction,
//! there's no upstream producer to ask for it), `feedback` on steps
//! `1..ctr_max-1`, and decides when to stop purely from its own counter
//! (`ctr_max`) rather than from `feedback`'s own End — `feedback` is an
//! internally-cycling signal with no natural end of its own. After
//! forwarding the last needed value, it emits `Message::End` itself, then
//! discards exactly one more `feedback` value (the one in-flight loop-back
//! computed from that last value, which nothing downstream needs) before
//! returning — this keeps the feedback producer from stalling forever on a
//! value nobody will ever consume.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct Select {
    ctr_max: usize,
    /// Step-0 seed: a parameter, not a channel — fixed at construction,
    /// same spirit as `nodes::Select::init` on the IR side.
    init: Option<TaggedTile>,
    feedback: Receiver<Message>,
    output: Sender<Message>,
}

impl Select {
    pub fn new(
        ctr_max: usize,
        init: Option<TaggedTile>,
        feedback: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        assert!(ctr_max > 0, "Select: ctr_max must be at least 1");
        let s = Self {
            ctr_max,
            init,
            feedback,
            output,
            context_info: ContextInfo::default(),
        };
        s.feedback.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Select {
    fn init(&mut self) {}

    fn run(&mut self) {
        for i in 0..self.ctr_max {
            let t = if i == 0 {
                self.init
                    .clone()
                    .unwrap_or_else(|| panic!("Select: ctr_max > 0 requires an `init` seed"))
            } else {
                loop {
                    match self.feedback.peek() {
                        PeekResult::Something(el) => {
                            wait_until(&self.time, el.time);
                            let m = self.feedback.dequeue(&self.time).unwrap().data;
                            match m {
                                Message::Tile(t) => break t,
                                other => panic!("Select: expected Tile on feedback, got {other:?}"),
                            }
                        }
                        PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                        PeekResult::Closed => {
                            panic!("Select: feedback channel closed without Message::End")
                        }
                    }
                }
            };
            // Select does not invent its own stop-token convention: the
            // first output uses `init`'s own (real) st/t_st verbatim, and
            // every later output uses the looped-back `feedback` tile's
            // st/t_st verbatim — whatever real data produced them. The fold
            // (`Map`, see its `st_from_input` mode) is what actually decides
            // which operand's tokens end up driving the loop.
            enqueue_now(&self.time, &self.output, Message::Tile(t));
            self.time.incr_cycles(1);

            if i == self.ctr_max - 1 {
                enqueue_now(&self.time, &self.output, Message::End);
                self.time.incr_cycles(1);
                if self.ctr_max > 1 {
                    // Discard the one extra loop-back value, then drain
                    // `feedback` all the way to its own `End` — its producer
                    // (typically a `Broadcast`) sends exactly one `Tile` +
                    // `End` here, and returning right after the `Tile`
                    // (without consuming that trailing `End`) would leave
                    // the producer trying to deliver it to a receiver we've
                    // already dropped.
                    loop {
                        match self.feedback.peek() {
                            PeekResult::Something(el) => {
                                wait_until(&self.time, el.time);
                                let m = self.feedback.dequeue(&self.time).unwrap().data;
                                if matches!(m, Message::End) {
                                    break;
                                }
                            }
                            PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                            PeekResult::Closed => {
                                panic!("Select: feedback channel closed before its final End")
                            }
                        }
                    }
                }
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

    /// `ctr_max=4`: forwards init then 3 real feedback values, emits `End`,
    /// then discards exactly one more feedback value (the 4th) — the
    /// generator supplies 4 feedback tiles so the discard is provable.
    #[test]
    fn select_forwards_init_then_feedback_and_discards_the_extra() {
        let mut pb = ProgramBuilder::default();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![tile_msg(1), tile_msg(2), tile_msg(3), tile_msg(4)]),
            s_fb,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile {
            tile: Tile { data: 100 },
            st: 0,
            t_st: 0,
        };
        pb.add_child(Select::new(4, Some(init), r_fb, s_out));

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

    /// `ctr_max=1`: only the seed is ever forwarded; `feedback` is never
    /// touched at all, so no discard happens.
    #[test]
    fn select_singleton_never_touches_feedback() {
        let mut pb = ProgramBuilder::default();
        let (s_fb, r_fb) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        // Select never reads `feedback` when ctr_max == 1, but the channel
        // still needs a producer for DAM's scheduling to resolve cleanly.
        pb.add_child(GeneratorContext::new(
            move || data_then_end(vec![]),
            s_fb,
        ));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        let init = TaggedTile {
            tile: Tile { data: 42 },
            st: 0,
            t_st: 0,
        };
        pb.add_child(Select::new(1, Some(init), r_fb, s_out));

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
}
