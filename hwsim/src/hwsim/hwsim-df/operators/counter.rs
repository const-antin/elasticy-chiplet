#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Emits tiles carrying `0..max-1` then `Message::End`. Mirrors the BSV
//! `Tag_Counter`/`CounterConfig` description on `nodes::Counter`.
//!
//! With `trigger: None`, a pure source: runs once, no input at all. With
//! `trigger: Some(..)`, restarts a fresh `0..max-1` run every time a
//! trigger tile arrives, for as many invocations as the trigger stream
//! sends — mirroring `HwSimCounter.bsv`'s triggered mode. Only the LAST
//! triggered run's own `Message::End` is real (`dequeue_trigger_and_check
//! _is_last` learns this from the trigger stream itself, before that
//! run's real steps are even processed); every other run just loops back
//! for the next trigger, with no `Message::End` at all in between.
use dam::{
    channel::{Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{dequeue_trigger_and_check_is_last, enqueue_now},
};

#[context_macro]
pub struct Counter {
    max: usize,
    trigger: Option<Receiver<Message>>,
    output: Sender<Message>,
}

impl Counter {
    pub fn new(max: usize, output: Sender<Message>) -> Self {
        assert!(max > 0, "Counter: max must be at least 1");
        let s = Self {
            max,
            trigger: None,
            output,
            context_info: ContextInfo::default(),
        };
        s.output.attach_sender(&s);
        s
    }

    pub fn new_triggered(max: usize, trigger: Receiver<Message>, output: Sender<Message>) -> Self {
        assert!(max > 0, "Counter: max must be at least 1");
        let s = Self {
            max,
            trigger: Some(trigger),
            output,
            context_info: ContextInfo::default(),
        };
        s.trigger.as_ref().unwrap().attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Counter {
    /// One `0..max-1` run, marking the last tile's own end_token-analog
    /// (`st`) with `is_last_invocation` -- mirrors `HwSimCounter.bsv`
    /// gating `out_end` off its own counter/trigger rather than any
    /// input. Rust has no separate inline end bit; `is_last_invocation`
    /// instead decides whether THIS run also ends with `Message::End`.
    fn run_once(&self, is_last_invocation: bool) {
        for i in 0..self.max {
            let last = i + 1 == self.max;
            let t = TaggedTile {
                tile: Tile { data: i as u128 , ..Default::default() },
                st: if last { 1 } else { 0 },
                t_st: 0,
            };
            enqueue_now(&self.time, &self.output, Message::Tile(t));
            self.time.incr_cycles(1);
        }
        if is_last_invocation {
            enqueue_now(&self.time, &self.output, Message::End);
            self.time.incr_cycles(1);
        }
    }
}

impl Context for Counter {
    fn init(&mut self) {}

    fn run(&mut self) {
        match &self.trigger {
            None => self.run_once(true),
            Some(trigger) => loop {
                let is_last = dequeue_trigger_and_check_is_last(&self.time, trigger);
                self.run_once(is_last);
                if is_last {
                    return;
                }
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::channel::Receiver;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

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

    fn tile_msg(data: u128) -> Message {
        Message::Tile(TaggedTile { tile: Tile { data , ..Default::default() }, st: 0, t_st: 0 })
    }

    fn triggers_then_end(n: usize) -> Box<dyn Iterator<Item = Message>> {
        Box::new((0..n).map(|_| tile_msg(0)).chain(std::iter::once(Message::End)))
    }

    #[test]
    fn counter_emits_zero_to_max_minus_one_then_end() {
        let mut pb = ProgramBuilder::default();
        let (s_out, r_out) = pb.unbounded();

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(Counter::new(3, s_out));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        assert_eq!(v.len(), 4, "expected 3 tiles + End, got {v:?}");
        for (i, expect) in [0u128, 1, 2].iter().enumerate() {
            match &v[i] {
                Message::Tile(t) => {
                    assert_eq!(t.tile.data, *expect);
                    assert_eq!(t.st, if i == 2 { 1 } else { 0 });
                }
                other => panic!("expected Tile at index {i}, got {other:?}"),
            }
        }
        assert!(matches!(v[3], Message::End));
    }

    /// Triggered mode, 2 invocations: restarts 0..max-1 each time a
    /// trigger arrives, and only sends `Message::End` after the second
    /// (final) run -- not after the first.
    #[test]
    fn counter_triggered_restarts_per_invocation_end_only_once() {
        let mut pb = ProgramBuilder::default();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || triggers_then_end(2), s_trig));

        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(Counter::new_triggered(3, r_trig, s_out));

        let initialized = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap();
        let _ = initialized.run(RunOptions::default());

        let v = got.lock().unwrap().clone();
        // 3 tiles (inv1) + 3 tiles (inv2) + End = 7.
        assert_eq!(v.len(), 7, "expected 6 tiles + one End, got {v:?}");
        let expect_data = [0u128, 1, 2, 0, 1, 2];
        for (i, &e) in expect_data.iter().enumerate() {
            match &v[i] {
                Message::Tile(t) => assert_eq!(t.tile.data, e, "mismatch at index {i}"),
                other => panic!("expected Tile at index {i}, got {other:?}"),
            }
        }
        assert!(matches!(v[6], Message::End));
    }
}
