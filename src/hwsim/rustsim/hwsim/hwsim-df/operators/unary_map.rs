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

use crate::hwsim::hwsim_df::operators::types::UnaryTileFn;

// --- UnaryMap / BinaryMap -------------------------------------------------

#[context_macro]
pub struct UnaryMap {
    f: UnaryTileFn,
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl UnaryMap {
    pub fn new(f: UnaryTileFn, input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            f,
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for UnaryMap {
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
                            t.tile = (self.f)(t.tile);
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
                    panic!("UnaryMap: input channel closed without Message::End");
                }
            }
        }
    }
}
