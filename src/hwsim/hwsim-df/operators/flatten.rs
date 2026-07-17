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

#[context_macro]
pub struct Flatten {
    rank: u8,
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl Flatten {
    pub fn new(rank: u8, input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            rank,
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Flatten {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let data = self.input.dequeue(&self.time).unwrap().data;
                    let is_end = matches!(data, Message::End);
                    let out = match data {
                        Message::Tile(mut t) => {
                            t.st = if t.st == self.rank || t.st > self.rank {
                                t.st.saturating_sub(1)
                            } else {
                                t.st
                            };
                            Message::Tile(t)
                        }
                        o => o,
                    };
                    enqueue_now(&self.time, &self.output, out);
                    self.time.incr_cycles(1);
                    if is_end {
                        return;
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Flatten: input channel closed without Message::End");
                }
            }
        }
    }
}
