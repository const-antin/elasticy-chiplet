#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Keeps only the last real tile of each sub-stream, discarding the rest.
//! The natural complement to a `Scan`'s own end-token design (see
//! `nodes::TakeLast`'s doc comment): rather than a new reduction primitive
//! duplicating `Scan`'s two-operand fold (`fn1`/`fn2`) just to get a
//! single final value, this taps a `Scan`'s already-computed output and
//! keeps only the tiles the loop itself already knows are final.
//!
//! Two boundary kinds mark "final":
//!
//!  1. The global end: DAM's terminal `Message::End` sentinel (BSV's
//!     inline end_token=1). The last real tile before it is kept -- the
//!     original, single-invocation behavior.
//!  2. Per-invocation closes, for a Scan run over MULTIPLE invocations
//!     off one static config: the fold output's `st` (taken from the real
//!     streamed operand via `st_from_input`, never from the loop-carried
//!     state) closes one level deeper on each invocation's final fold
//!     tile than on interior steps. A held tile whose successor arrives
//!     with a strictly SMALLER `st` was therefore an invocation-final
//!     value and is emitted; a successor at the same (or deeper) `st`
//!     proves the held tile was interior and it's dropped. Uniform
//!     single-invocation streams have no such drop, so only rule 1 fires
//!     and the original behavior is preserved exactly.
//!
//! The hold-one-tile lookahead cannot deadlock: interior tiles always
//! have an immediate successor from the same fold, and the genuinely
//! final tile is released by rule 1, not by lookahead. Mirrors
//! `TakeLast.bsv` and rustsim's `Cfg::TakeLast` (`elements/meta.rs`).
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct TakeLast {
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl TakeLast {
    pub fn new(input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for TakeLast {
    fn init(&mut self) {}

    fn run(&mut self) {
        let mut last: Option<crate::hwsim::hwsim_df::data::TaggedTile> = None;
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::Tile(t) => {
                            if let Some(held) = last.take() {
                                if held.st > t.st {
                                    // The held tile closed a sub-stream level its
                                    // successor doesn't: it was invocation-final.
                                    enqueue_now(&self.time, &self.output, Message::Tile(held));
                                    self.time.incr_cycles(1);
                                }
                            }
                            last = Some(t);
                        }
                        Message::End => {
                            if let Some(t) = last {
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
                                self.time.incr_cycles(1);
                            }
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        Message::Ref(_) => panic!("TakeLast: expected Tile or End, got Ref"),
                    }
                }
                PeekResult::Nothing(pt) => advance_on_nothing(&self.time, pt),
                PeekResult::Closed => panic!("TakeLast: input channel closed without Message::End"),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::hwsim_df::data::{Tile, TaggedTile};
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

    fn tile_msg(data: u128) -> Message {
        Message::Tile(TaggedTile { tile: Tile { data }, st: 0, t_st: 0 })
    }

    fn tile_msg_st(data: u128, st: u8) -> Message {
        Message::Tile(TaggedTile { tile: Tile { data }, st, t_st: 0 })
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
            let s = Self { input, collected, context_info: ContextInfo::default() };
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

    fn run_take_last(data: Vec<u128>) -> Vec<Message> {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(data.iter().map(|&d| tile_msg(d)).collect()),
            s_in,
        ));
        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(TakeLast::new(r_in, s_out));

        let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
        let _ = initialized.run(RunOptions::default());
        let result = got.lock().unwrap().clone();
        result
    }

    #[test]
    fn keeps_only_the_final_real_tile() {
        let v = run_take_last(vec![10, 11, 12, 13]);
        assert_eq!(v.len(), 2, "expected exactly [last tile, End], got {v:?}");
        match &v[0] {
            Message::Tile(t) => assert_eq!(t.tile.data, 13),
            other => panic!("expected Tile(13), got {other:?}"),
        }
        assert!(matches!(v[1], Message::End));
    }

    #[test]
    fn singleton_stream_forwards_its_one_tile() {
        let v = run_take_last(vec![42]);
        assert_eq!(v.len(), 2);
        match &v[0] {
            Message::Tile(t) => assert_eq!(t.tile.data, 42),
            other => panic!("expected Tile(42), got {other:?}"),
        }
        assert!(matches!(v[1], Message::End));
    }

    #[test]
    fn empty_stream_forwards_only_end() {
        let v = run_take_last(vec![]);
        assert_eq!(v.len(), 1, "expected just [End], got {v:?}");
        assert!(matches!(v[0], Message::End));
    }

    fn run_take_last_st(data: Vec<(u128, u8)>) -> Vec<Message> {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded();
        let (s_out, r_out) = pb.unbounded();

        pb.add_child(GeneratorContext::new(
            move || data_then_end(data.iter().map(|&(d, st)| tile_msg_st(d, st)).collect()),
            s_in,
        ));
        let got = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, got.clone()));
        pb.add_child(TakeLast::new(r_in, s_out));

        let initialized = pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
        let _ = initialized.run(RunOptions::default());
        let result = got.lock().unwrap().clone();
        result
    }

    /// A 3-invocation Scan fold output (4 steps each): interior steps carry
    /// st=1, each invocation's final fold closes one level deeper (st=2),
    /// the global end closes deeper still. One tile per invocation must
    /// come out -- this is the multi-invocation decode-layer shape where
    /// the old only-on-End behavior emitted 1 of 3 and starved downstream.
    #[test]
    fn keeps_the_final_tile_of_each_invocation() {
        let v = run_take_last_st(vec![
            (10, 1), (11, 1), (12, 1), (13, 2),
            (20, 1), (21, 1), (22, 1), (23, 2),
            (30, 1), (31, 1), (32, 1), (33, 3),
        ]);
        let tiles: Vec<u128> = v.iter().filter_map(|m| match m {
            Message::Tile(t) => Some(t.tile.data),
            _ => None,
        }).collect();
        assert_eq!(tiles, vec![13, 23, 33], "one tile per invocation, got {v:?}");
        assert!(matches!(v.last(), Some(Message::End)));
    }

    /// Uniform-st (single-invocation) streams must behave exactly as
    /// before: only the tile in front of `End` survives.
    #[test]
    fn uniform_st_stream_still_keeps_only_the_global_last() {
        let v = run_take_last_st(vec![(10, 2), (11, 2), (12, 2), (13, 2)]);
        let tiles: Vec<u128> = v.iter().filter_map(|m| match m {
            Message::Tile(t) => Some(t.tile.data),
            _ => None,
        }).collect();
        assert_eq!(tiles, vec![13], "got {v:?}");
    }
}
