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
pub struct HwSimCounter {
    max_idx: u16,
    input: Receiver<Message>,
    output: Sender<Message>,
    idx: Option<u16>,
}

impl HwSimCounter {
    pub fn new(max_idx: u16, input: Receiver<Message>, output: Sender<Message>) -> Self {
        let s = Self {
            max_idx,
            input,
            output,
            idx: None,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for HwSimCounter {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    let start = self.idx.is_none();
                    let i = self.idx.unwrap_or(0);
                    if start {
                        self.idx = Some(0);
                    }
                    let last = i + 1 >= self.max_idx;
                    if let Message::Tile(mut t) = m {
                        t.st = if last { t.st.saturating_add(1) } else { 0 };
                        t.end = if last { t.end } else { false };
                        enqueue_now(&self.time, &self.output, Message::Tile(t));
                    }
                    if last {
                        self.idx = None;
                    } else {
                        self.idx = Some(i.saturating_add(1));
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => return,
            }
        }
    }
}
