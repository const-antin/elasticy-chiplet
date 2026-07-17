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
pub struct Deparallelize {
    use_a: bool,
    ended_a: bool,
    ended_b: bool,
    in_a: Receiver<Message>,
    in_b: Receiver<Message>,
    output: Sender<Message>,
}

impl Deparallelize {
    pub fn new(
        in_a: Receiver<Message>,
        in_b: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            use_a: true,
            ended_a: false,
            ended_b: false,
            in_a,
            in_b,
            output,
            context_info: ContextInfo::default(),
        };
        s.in_a.attach_receiver(&s);
        s.in_b.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Deparallelize {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let recv = if self.use_a { &self.in_a } else { &self.in_b };
            match recv.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = recv.dequeue(&self.time).unwrap().data;
                    if matches!(m, Message::End) {
                        if self.use_a {
                            self.ended_a = true;
                        } else {
                            self.ended_b = true;
                        }
                        if self.ended_a && self.ended_b {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        // The opposite side has not ended yet — the alternating
                        // contract is violated if data is expected from a closed
                        // side. Drain the other for its End next.
                        self.use_a = !self.use_a;
                        self.time.incr_cycles(1);
                        continue;
                    }
                    let out = match m {
                        Message::Tile(mut t) => {
                            if self.use_a {
                                t.st = 0;
                            }
                            Message::Tile(t)
                        }
                        o => o,
                    };
                    enqueue_now(&self.time, &self.output, out);
                    self.use_a = !self.use_a;
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Deparallelize: input channel closed without Message::End");
                }
            }
        }
    }
}

// --- RepeatStatic / RepeatRef / ExpandRef -------------------------------
