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
pub struct Reassemble {
    inputs: Vec<Receiver<Message>>,
    sel: Receiver<Message>,
    output: Sender<Message>,
}

impl Reassemble {
    pub fn new(
        inputs: Vec<Receiver<Message>>,
        sel: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            inputs,
            sel,
            output,
            context_info: ContextInfo::default(),
        };
        for i in &s.inputs {
            i.attach_receiver(&s);
        }
        s.sel.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for Reassemble {
    fn init(&mut self) {}

    fn run(&mut self) {
        if self.inputs.is_empty() {
            return;
        }
        loop {
            match self.sel.peek() {
                PeekResult::Closed => return,
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let selm = self.sel.dequeue(&self.time).unwrap().data;
                    let port = match selm {
                        Message::Tile(t) => (t.st as usize) % self.inputs.len(),
                        _ => 0,
                    };
                    match self.inputs[port].peek() {
                        PeekResult::Something(e2) => {
                            wait_until(&self.time, e2.time);
                            let m = self.inputs[port].dequeue(&self.time).unwrap().data;
                            enqueue_now(&self.time, &self.output, m);
                            self.time.incr_cycles(1);
                        }
                        PeekResult::Nothing(t2) => advance_on_nothing(&self.time, t2),
                        PeekResult::Closed => return,
                    }
                }
            }
        }
    }
}
