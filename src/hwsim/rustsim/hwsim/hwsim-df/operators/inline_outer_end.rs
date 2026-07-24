#![allow(unused_imports)]

//! DAM [`Context`] — InlineOuterEnd operator.
//!
//! Same control structure as [`super::PromoteOuter`]: delayed vs lookahead
//! inputs. Under the new End-token contract, the `t.end` field no longer
//! exists, so this operator reduces to a two-input draining passthrough whose
//! only remaining role is to keep the dual-stream consumption pattern alive
//! (matching the Rotate-fed shape that PromoteOuter uses).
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

#[derive(Clone, Copy, PartialEq)]
enum Delayed {
    In1,
    In2,
}

#[context_macro]
pub struct InlineOuterEnd {
    delayed: Delayed,
    in1: Receiver<Message>,
    in2: Receiver<Message>,
    output: Sender<Message>,
}

impl InlineOuterEnd {
    pub fn new(
        in1: Receiver<Message>,
        in2: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            delayed: Delayed::In1,
            in1,
            in2,
            output,
            context_info: ContextInfo::default(),
        };
        s.in1.attach_receiver(&s);
        s.in2.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }

    fn finish_step(&mut self) {
        self.delayed = match self.delayed {
            Delayed::In1 => Delayed::In2,
            Delayed::In2 => Delayed::In1,
        };
        self.time.incr_cycles(1);
    }
}

impl Context for InlineOuterEnd {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let primary = match self.delayed {
                Delayed::In1 => &self.in1,
                Delayed::In2 => &self.in2,
            };
            let secondary = match self.delayed {
                Delayed::In1 => &self.in2,
                Delayed::In2 => &self.in1,
            };

            match primary.peek() {
                PeekResult::Closed => {
                    panic!("InlineOuterEnd: primary closed without Message::End");
                }
                PeekResult::Nothing(t) => {
                    advance_on_nothing(&self.time, t);
                    continue;
                }
                PeekResult::Something(ep) => match &ep.data {
                    Message::Tile(_) => match secondary.peek() {
                        PeekResult::Closed => {
                            panic!("InlineOuterEnd: secondary closed without Message::End");
                        }
                        PeekResult::Nothing(t) => {
                            advance_on_nothing(&self.time, t);
                            continue;
                        }
                        PeekResult::Something(_es) => {
                            wait_until(&self.time, ep.time.max(_es.time));
                            let cur = primary.dequeue(&self.time).unwrap().data;
                            // Leave any `End` on `secondary` for the next loop
                            // iteration (where roles swap) to consume.
                            if let Message::Tile(t) = cur {
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
                            }
                            self.finish_step();
                        }
                    },
                    Message::End => {
                        wait_until(&self.time, ep.time);
                        primary.dequeue(&self.time).unwrap();
                        loop {
                            match secondary.peek() {
                                PeekResult::Closed => {
                                    panic!("InlineOuterEnd: secondary closed without Message::End");
                                }
                                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                PeekResult::Something(es) => {
                                    wait_until(&self.time, es.time);
                                    let m = secondary.dequeue(&self.time).unwrap().data;
                                    if matches!(m, Message::End) {
                                        break;
                                    }
                                    panic!(
                                        "InlineOuterEnd: secondary delivered {:?} after primary End",
                                        m
                                    );
                                }
                            }
                        }
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                    Message::Ref(_) => {
                        wait_until(&self.time, ep.time);
                        let cur = primary.dequeue(&self.time).unwrap().data;
                        if let Message::Ref(r) = cur {
                            enqueue_now(&self.time, &self.output, Message::Ref(r));
                        }
                        self.finish_step();
                    }
                },
            }
        }
    }
}
