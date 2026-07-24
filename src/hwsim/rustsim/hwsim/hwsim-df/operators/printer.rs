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

// --- Printer / HwSimCounter / Scan ----------------------------------------

#[context_macro]
pub struct Printer {
    label: Option<String>,
    input: Receiver<Message>,
}

impl Printer {
    pub fn new(input: Receiver<Message>) -> Self {
        Self::new_labeled(input, None)
    }

    pub fn new_labeled(input: Receiver<Message>, label: Option<String>) -> Self {
        let s = Self {
            label,
            input,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s
    }
}

impl Context for Printer {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    let tag = self.label.as_deref().unwrap_or("Printer");
                    eprintln!("[hwsim-df {tag}] {:?}", m);
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => return,
            }
        }
    }
}
