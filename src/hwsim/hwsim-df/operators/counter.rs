#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Auto-active counter: a pure source with no input, emitting tiles carrying
//! `0..max-1` then `Message::End`. Mirrors the BSV `Tag_Counter`/`CounterConfig`
//! description on `nodes::Counter` (static `max`, no dynamic-max-from-input
//! variant yet).
use dam::{
    channel::Sender,
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::enqueue_now,
};

#[context_macro]
pub struct Counter {
    max: usize,
    output: Sender<Message>,
}

impl Counter {
    pub fn new(max: usize, output: Sender<Message>) -> Self {
        assert!(max > 0, "Counter: max must be at least 1");
        let s = Self {
            max,
            output,
            context_info: ContextInfo::default(),
        };
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Counter {
    fn init(&mut self) {}

    fn run(&mut self) {
        for i in 0..self.max {
            let last = i + 1 == self.max;
            let t = TaggedTile {
                tile: Tile { data: i as u128 },
                st: if last { 1 } else { 0 },
                t_st: 0,
            };
            enqueue_now(&self.time, &self.output, Message::Tile(t));
            self.time.incr_cycles(1);
        }
        enqueue_now(&self.time, &self.output, Message::End);
        self.time.incr_cycles(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::channel::Receiver;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};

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
}
