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
pub struct EagerMerge {
    rank: u8,
    in0: Receiver<Message>,
    in1: Receiver<Message>,
    out: Sender<Message>,
    rr: bool,
}

impl EagerMerge {
    pub fn new(rank: u8, in0: Receiver<Message>, in1: Receiver<Message>, out: Sender<Message>) -> Self {
        let s = Self {
            rank,
            in0,
            in1,
            out,
            rr: false,
            context_info: ContextInfo::default(),
        };
        s.in0.attach_receiver(&s);
        s.in1.attach_receiver(&s);
        s.out.attach_sender(&s);
        s
    }
}

impl Context for EagerMerge {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let pick0 = self.rr;
            let recv = if pick0 { &self.in0 } else { &self.in1 };
            match recv.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = recv.dequeue(&self.time).unwrap().data;
                    if let Message::Tile(mut t) = m {
                        if t.st >= self.rank && !t.end && self.rank > 0 {
                            t.st = self.rank - 1;
                        }
                        enqueue_now(&self.time, &self.out, Message::Tile(t));
                    } else {
                        enqueue_now(&self.time, &self.out, m);
                    }
                    self.rr = !self.rr;
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    let other = if pick0 { &self.in1 } else { &self.in0 };
                    if matches!(other.peek(), PeekResult::Closed) {
                        return;
                    }
                    self.rr = !self.rr;
                }
            }
        }
    }
}
