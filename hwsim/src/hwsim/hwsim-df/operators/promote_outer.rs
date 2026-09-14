#![allow(unused_imports)]

//! DAM [`Context`] — PromoteOuter operator.
//!
//! Emulates Bluespec peek-next via Rotate feeding two inputs. The "delayed"
//! input carries data; the other (lookahead) carries the next flit. When the
//! lookahead head is [`Message::End`] (the sole stream terminator under the new
//! End-token contract), the delayed data tile's `st` is promoted by +1 before
//! being forwarded. The lookahead `End` is *not* consumed here — the next loop
//! iteration swaps roles and consumes it as a primary, which terminates the
//! operator.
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
pub struct PromoteOuter {
    delayed: Delayed,
    in1: Receiver<Message>,
    in2: Receiver<Message>,
    output: Sender<Message>,
}

impl PromoteOuter {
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

impl Context for PromoteOuter {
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
                    panic!("PromoteOuter: primary closed without Message::End");
                }
                PeekResult::Nothing(t) => {
                    advance_on_nothing(&self.time, t);
                    continue;
                }
                PeekResult::Something(ep) => match &ep.data {
                    Message::Tile(_) => match secondary.peek() {
                        PeekResult::Closed => {
                            panic!("PromoteOuter: secondary closed without Message::End");
                        }
                        PeekResult::Nothing(t) => {
                            advance_on_nothing(&self.time, t);
                            continue;
                        }
                        PeekResult::Something(es) => {
                            let next_is_end = matches!(es.data, Message::End);
                            wait_until(&self.time, ep.time.max(es.time));
                            let cur = primary.dequeue(&self.time).unwrap().data;
                            // Leave the `End` on `secondary`; the next loop
                            // iteration swaps the roles and consumes it as a
                            // primary `End`, terminating the operator.
                            if let Message::Tile(mut t) = cur {
                                if next_is_end {
                                    t.st = t.st.saturating_add(1);
                                }
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
                            }
                            self.finish_step();
                        }
                    },
                    Message::End => {
                        // Primary delivered End. Drain secondary for its End,
                        // then forward End and return.
                        wait_until(&self.time, ep.time);
                        primary.dequeue(&self.time).unwrap();
                        loop {
                            match secondary.peek() {
                                PeekResult::Closed => {
                                    panic!("PromoteOuter: secondary closed without Message::End");
                                }
                                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                PeekResult::Something(es) => {
                                    wait_until(&self.time, es.time);
                                    let m = secondary.dequeue(&self.time).unwrap().data;
                                    if matches!(m, Message::End) {
                                        break;
                                    }
                                    // Any non-End message after the primary's
                                    // End is a graph-shape bug.
                                    panic!(
                                        "PromoteOuter: secondary delivered {:?} after primary End",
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
