#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

// --- Reshape (minimal split_dim==0 behaviour) ----------------------------

#[context_macro]
pub struct Reshape {
    split_dim: u8,
    chunk_size: u16,
    input: Receiver<Message>,
    output: Sender<Message>,
    counter: u16,
    pad: Option<Tile>,
}

impl Reshape {
    pub fn new(
        split_dim: u8,
        chunk_size: u16,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        Self::new_with_padding(split_dim, chunk_size, None, input, output)
    }

    pub fn new_with_padding(split_dim: u8, chunk_size: u16, pad: Option<Tile>,
                            input: Receiver<Message>, output: Sender<Message>) -> Self {
        assert!(chunk_size > 0);
        assert!(pad.is_none() || split_dim == 0, "padding higher-rank Reshape is not supported");
        let s = Self {
            split_dim,
            chunk_size,
            input,
            output,
            counter: 0,
            pad,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Reshape {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    if matches!(m, Message::End) {
                        debug_assert!(
                            self.counter == 0,
                            "Reshape: End arrived mid-chunk (counter={} of chunk_size={})",
                            self.counter, self.chunk_size
                        );
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                    if self.split_dim == 0 {
                        if let Message::Tile(mut t) = m {
                            if t.st == 0 {
                                self.counter = self.counter.saturating_add(1);
                                if self.counter == self.chunk_size {
                                    t.st = 1;
                                    self.counter = 0;
                                }
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
                            } else {
                                self.counter = self.counter.saturating_add(1);
                                let stop = t.st;
                                if self.counter == self.chunk_size {
                                    t.st = t.st.saturating_add(1);
                                    self.counter = 0;
                                } else {
                                    t.st = 0;
                                }
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
                                if self.counter != 0 {
                                    if let Some(pad) = self.pad {
                                        while self.counter < self.chunk_size {
                                            self.counter += 1;
                                            self.time.incr_cycles(1);
                                            enqueue_now(&self.time, &self.output, Message::Tile(TaggedTile {
                                                tile: pad,
                                                st: if self.counter == self.chunk_size { stop + 1 } else { 0 },
                                                t_st: 0,
                                            }));
                                        }
                                        self.counter = 0;
                                    }
                                }
                            }
                        } else {
                            enqueue_now(&self.time, &self.output, m);
                        }
                    } else if let Message::Tile(mut t) = m {
                        if t.st == 0 {
                            enqueue_now(&self.time, &self.output, Message::Tile(t));
                        } else {
                            let sd = self.split_dim;
                            if t.st >= sd {
                                self.counter = self.counter.saturating_add(1);
                                if self.counter == self.chunk_size {
                                    t.st = t.st.saturating_add(1);
                                    self.counter = 0;
                                }
                            }
                            enqueue_now(&self.time, &self.output, Message::Tile(t));
                        }
                    } else {
                        enqueue_now(&self.time, &self.output, m);
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Reshape: input channel closed without Message::End");
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::{simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions},
              utility_contexts::GeneratorContext};
    use crate::hwsim::hwsim_df::test_utils::test_utils::Collector;
    use std::sync::{Arc, Mutex};

    fn tile(value: u128, st: u8, t_st: u8) -> Message {
        Message::Tile(TaggedTile { tile: Tile { data: value , ..Default::default() }, st, t_st })
    }

    #[test]
    fn reshape_padding_preserves_ragged_groups_and_end_with_backpressure() {
        let mut builder = ProgramBuilder::default();
        let (send, input) = builder.bounded(1);
        let (output, recv) = builder.bounded(1);
        let data = vec![tile(7, 1, 1), tile(8, 0, 1), tile(9, 2, 1), Message::End];
        builder.add_child(GeneratorContext::new(move || Box::new(data.clone().into_iter()), send));
        builder.add_child(Reshape::new_with_padding(0, 4, Some(Tile { data: 0 , ..Default::default() }), input, output));
        let actual = Arc::new(Mutex::new(Vec::new()));
        builder.add_child(Collector::new(recv, actual.clone()));
        let result = builder.initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap().run(RunOptions::default());
        assert!(result.passed());
        assert_eq!(*actual.lock().unwrap(), vec![
            tile(7, 0, 1), tile(0, 0, 0), tile(0, 0, 0), tile(0, 2, 0),
            tile(8, 0, 1), tile(9, 0, 1), tile(0, 0, 0), tile(0, 3, 0), Message::End]);
    }
}
