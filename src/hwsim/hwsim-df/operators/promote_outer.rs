#![allow(unused_imports)]

//! DAM [`Context`] — PromoteOuter operator.
//!
//! Emulates Bluespec peek-next via Rotate feeding two inputs.
//! The "delayed" input carries data; the other (lookahead) may carry `Message::End`
//! tokens injected by Partition.  When the lookahead is an End token, the data
//! tile's `st` is promoted by +1 and both inputs are consumed.
//!
//! If the delayed head is already a tile with in-band `end`, the lookahead input is
//! not peeked (avoids deadlock when lookahead is not yet available).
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
    seen_end: bool,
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
            seen_end: false,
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

    fn primary(&self) -> &Receiver<Message> {
        match self.delayed {
            Delayed::In1 => &self.in1,
            Delayed::In2 => &self.in2,
        }
    }

    fn lookahead(&self) -> &Receiver<Message> {
        match self.delayed {
            Delayed::In1 => &self.in2,
            Delayed::In2 => &self.in1,
        }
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
                PeekResult::Closed => return,
                PeekResult::Nothing(t) => {
                    advance_on_nothing(&self.time, t);
                    continue;
                }
                PeekResult::Something(ep) => match &ep.data {
                    Message::Tile(t) if t.end => {
                        wait_until(&self.time, ep.time);
                        let cur = primary.dequeue(&self.time).unwrap().data;
                        if let Message::Tile(mut t) = cur {
                            t.st = t.st.saturating_add(1);
                            t.end = true;
                            enqueue_now(&self.time, &self.output, Message::Tile(t));
                        }
                        self.finish_step();
                    }
                    Message::Tile(_) => match secondary.peek() {
                        PeekResult::Closed => return,
                        PeekResult::Nothing(t) => {
                            advance_on_nothing(&self.time, t);
                            continue;
                        }
                        PeekResult::Something(es) => {
                            let next_is_end = es.data == Message::End;
                            wait_until(&self.time, ep.time.max(es.time));
                            let cur = primary.dequeue(&self.time).unwrap().data;
                            if next_is_end {
                                secondary.dequeue(&self.time).unwrap();
                            }
                            if let Message::Tile(mut t) = cur {
                                if t.end || next_is_end {
                                    t.st = t.st.saturating_add(1);
                                    t.end = true;
                                }
                                enqueue_now(&self.time, &self.output, Message::Tile(t));
                            }
                            self.finish_step();
                        }
                    },
                    Message::End | Message::Ref(_) => {
                        wait_until(&self.time, ep.time);
                        let cur = primary.dequeue(&self.time).unwrap().data;
                        match cur {
                            Message::End => {}
                            Message::Ref(r) => {
                                enqueue_now(&self.time, &self.output, Message::Ref(r));
                            }
                            Message::Tile(_) => {}
                        }
                        self.finish_step();
                    }
                },
            }
        }
    }
}
