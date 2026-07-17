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

// --- ParallelSync / Deparallelize ----------------------------------------

#[context_macro]
pub struct ParallelSync {
    in_a: Receiver<Message>,
    in_b: Receiver<Message>,
    out_a: Sender<Message>,
    out_b: Sender<Message>,
}

impl ParallelSync {
    pub fn new(
        in_a: Receiver<Message>,
        in_b: Receiver<Message>,
        out_a: Sender<Message>,
        out_b: Sender<Message>,
    ) -> Self {
        let s = Self {
            in_a,
            in_b,
            out_a,
            out_b,
            context_info: ContextInfo::default(),
        };
        s.in_a.attach_receiver(&s);
        s.in_b.attach_receiver(&s);
        s.out_a.attach_sender(&s);
        s.out_b.attach_sender(&s);
        s
    }
}

impl Context for ParallelSync {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.in_a.peek(), self.in_b.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("ParallelSync: input channel closed without Message::End");
                }
                (PeekResult::Nothing(ta), _) => advance_on_nothing(&self.time, ta),
                (_, PeekResult::Nothing(tb)) => advance_on_nothing(&self.time, tb),
                (PeekResult::Something(ea), PeekResult::Something(eb)) => {
                    wait_until(&self.time, ea.time.max(eb.time));
                    let a = self.in_a.dequeue(&self.time).unwrap().data;
                    let b = self.in_b.dequeue(&self.time).unwrap().data;
                    match (a, b) {
                        (Message::End, Message::End) => {
                            enqueue_now(&self.time, &self.out_a, Message::End);
                            enqueue_now(&self.time, &self.out_b, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        (Message::End, _) | (_, Message::End) => {
                            panic!("ParallelSync: streams desynchronised at End");
                        }
                        (Message::Tile(ta), Message::Tile(tb)) => {
                            enqueue_now(
                                &self.time,
                                &self.out_a,
                                Message::Tile(TaggedTile {
                                    tile: ta.tile,
                                    st: tb.st,
                                    t_st: ta.t_st,
                                }),
                            );
                            enqueue_now(
                                &self.time,
                                &self.out_b,
                                Message::Tile(TaggedTile {
                                    tile: tb.tile,
                                    st: tb.st,
                                    t_st: tb.t_st,
                                }),
                            );
                        }
                        _ => {}
                    }
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}
