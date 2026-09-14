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

enum Side {
    A,
    B,
}

#[context_macro]
pub struct Rotate {
    side: Side,
    input: Receiver<Message>,
    out_a: Sender<Message>,
    out_b: Sender<Message>,
}

impl Rotate {
    pub fn new(
        input: Receiver<Message>,
        out_a: Sender<Message>,
        out_b: Sender<Message>,
    ) -> Self {
        let s = Self {
            side: Side::A,
            input,
            out_a,
            out_b,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.out_a.attach_sender(&s);
        s.out_b.attach_sender(&s);
        s
    }
}

impl Context for Rotate {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    if matches!(m, Message::End) {
                        enqueue_now(&self.time, &self.out_a, Message::End);
                        enqueue_now(&self.time, &self.out_b, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                    let snd = match self.side {
                        Side::A => &self.out_a,
                        Side::B => &self.out_b,
                    };
                    enqueue_now(&self.time, snd, m);
                    self.side = match self.side {
                        Side::A => Side::B,
                        Side::B => Side::A,
                    };
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Rotate: input channel closed without Message::End");
                }
            }
        }
    }
}
