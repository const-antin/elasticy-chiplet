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
pub struct Broadcast {
    active: Vec<bool>,
    input: Receiver<Message>,
    outputs: Vec<Sender<Message>>,
}

impl Broadcast {
    pub fn new(active: Vec<bool>, input: Receiver<Message>, outputs: Vec<Sender<Message>>) -> Self {
        assert_eq!(active.len(), outputs.len());
        let s = Self {
            active,
            input,
            outputs,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        for o in &s.outputs {
            o.attach_sender(&s);
        }
        s
    }
}

impl Context for Broadcast {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    let is_end = matches!(m, Message::End);
                    for (i, o) in self.outputs.iter().enumerate() {
                        if self.active.get(i).copied().unwrap_or(false) {
                            enqueue_now(&self.time, o, m);
                        }
                    }
                    self.time.incr_cycles(1);
                    if is_end {
                        return;
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Broadcast: input channel closed without Message::End");
                }
            }
        }
    }
}

// --- Rotate / ParallelHelper ----------------------------------------------

