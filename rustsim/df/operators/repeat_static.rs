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
pub struct RepeatStatic {
    num_repeats: u16,
    input: Receiver<Message>,
    output: Sender<Message>,
    repeat_idx: u16,
    held: Option<Message>,
}

impl RepeatStatic {
    pub fn new(
        num_repeats: u16,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            num_repeats,
            input,
            output,
            repeat_idx: 0,
            held: None,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for RepeatStatic {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            if self.held.is_none() {
                match self.input.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.input.dequeue(&self.time).unwrap().data;
                        if matches!(m, Message::End) {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        self.held = Some(m);
                        self.repeat_idx = 0;
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => {
                        panic!("RepeatStatic: input channel closed without Message::End");
                    }
                }
            }
            if let Some(base) = self.held.clone() {
                let last = self.repeat_idx + 1 >= self.num_repeats;
                let out = match base {
                    Message::Tile(t) => {
                        let mut tt = t;
                        tt.st = if last { tt.st.saturating_add(1) } else { 0 };
                        Message::Tile(tt)
                    }
                    Message::Ref(r) => {
                        let mut rr = r.clone();
                        if last {
                            rr.stop = true;
                            rr.st = r.st.saturating_add(1);
                            rr.dealloc = r.dealloc;
                        } else {
                            rr.stop = false;
                            rr.dealloc = false;
                            rr.st = 0;
                        }
                        Message::Ref(rr)
                    }
                    Message::End => {
                        debug_assert!(false, "RepeatStatic: held End is unreachable");
                        Message::End
                    }
                };
                enqueue_now(&self.time, &self.output, out);
                self.repeat_idx = self.repeat_idx.saturating_add(1);
                if last {
                    self.held = None;
                }
                self.time.incr_cycles(1);
            }
        }
    }
}
