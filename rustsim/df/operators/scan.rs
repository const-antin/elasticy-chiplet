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
pub struct Scan {
    in0: Receiver<Message>,
    in1: Receiver<Message>,
    output: Sender<Message>,
}

impl Scan {
    pub fn new(
        in0: Receiver<Message>,
        in1: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            in0,
            in1,
            output,
            context_info: ContextInfo::default(),
        };
        s.in0.attach_receiver(&s);
        s.in1.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Scan {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.in0.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.in0.dequeue(&self.time).unwrap().data;
                    let is_end = matches!(m, Message::End);
                    enqueue_now(&self.time, &self.output, m);
                    self.time.incr_cycles(1);
                    if is_end {
                        // Drain in1 to its End (sink).
                        loop {
                            match self.in1.peek() {
                                PeekResult::Something(el) => {
                                    wait_until(&self.time, el.time);
                                    let m1 = self.in1.dequeue(&self.time).unwrap().data;
                                    self.time.incr_cycles(1);
                                    if matches!(m1, Message::End) {
                                        return;
                                    }
                                }
                                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                PeekResult::Closed => {
                                    panic!("Scan: in1 closed without Message::End");
                                }
                            }
                        }
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Scan: in0 closed without Message::End");
                }
            }
        }
    }
}
