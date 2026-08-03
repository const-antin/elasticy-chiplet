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
}

impl Reshape {
    pub fn new(
        split_dim: u8,
        chunk_size: u16,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            split_dim,
            chunk_size,
            input,
            output,
            counter: 0,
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
                                if self.counter == self.chunk_size {
                                    t.st = t.st.saturating_add(1);
                                    self.counter = 0;
                                } else {
                                    t.st = 0;
                                }
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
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
