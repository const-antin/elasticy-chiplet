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


// --- PromoteOuter (simplified) -------------------------------------------

#[derive(Clone, Copy)]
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
}

impl Context for PromoteOuter {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let (pa, pb) = (self.in1.peek(), self.in2.peek());
            if matches!(pa, PeekResult::Closed) && matches!(pb, PeekResult::Closed) {
                return;
            }
            let primary = match self.delayed {
                Delayed::In1 => &self.in1,
                Delayed::In2 => &self.in2,
            };
            match primary.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = primary.dequeue(&self.time).unwrap().data;
                    if let Message::Tile(mut t) = m {
                        if t.end {
                            t.st = t.st.saturating_add(1);
                        }
                        enqueue_now(&self.time, &self.output, Message::Tile(t));
                    } else {
                        enqueue_now(&self.time, &self.output, m);
                    }
                    self.delayed = match self.delayed {
                        Delayed::In1 => Delayed::In2,
                        Delayed::In2 => Delayed::In1,
                    };
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => return,
            }
        }
    }
}
