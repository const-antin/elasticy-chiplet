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

// --- Passthrough (1:1 wiring) --------------------------------------------

#[context_macro]
pub struct Passthrough {
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl Passthrough {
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

impl Context for Passthrough {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    let is_end = matches!(m, Message::End);
                    enqueue_now(&self.time, &self.output, m);
                    self.time.incr_cycles(1);
                    if is_end {
                        return;
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Passthrough: input channel closed without Message::End");
                }
            }
        }
    }
}
