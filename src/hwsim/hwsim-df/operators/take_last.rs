#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Discards every real tile except the last one, forwarding only that
//! final tile then `End`. The natural complement to a `Scan`'s own
//! end-token design (see `nodes::TakeLast`'s doc comment): rather than a
//! new reduction primitive duplicating `Scan`'s two-operand fold
//! (`fn1`/`fn2`) just to get a single final value, this taps a `Scan`'s
//! already-computed output and keeps only the one tile the loop itself
//! already knows is final.
//!
//! DAM's channel model has no per-tile end-token bit (unlike BSV's inline
//! one) -- the terminal `Message::End` sentinel already unambiguously
//! marks "no more tiles after this," so "the last real tile" is simply
//! whichever one arrived immediately before `End`. No lookahead/hold-back
//! risk here: `End` is the model's OWN unambiguous terminator, not
//! something inferred from a separate signal that might not arrive.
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
        let mut last = None;
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::Tile(t) => last = Some(t),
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
}
