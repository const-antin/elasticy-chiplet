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

// --- Partition / Reassemble (routing, simplified) -----------------------

#[context_macro]
pub struct Partition {
    min_sel_idx: u8,
    hold_rank: u8,
    active: Vec<bool>,
    sel: Receiver<Message>,
    data: Receiver<Message>,
    outputs: Vec<Sender<Message>>,
}

impl Partition {
    pub fn new(
        min_sel_idx: u8,
        hold_rank: u8,
        active: Vec<bool>,
        sel: Receiver<Message>,
        data: Receiver<Message>,
        outputs: Vec<Sender<Message>>,
    ) -> Self {
        assert_eq!(active.len(), outputs.len());
        let s = Self {
            min_sel_idx,
            hold_rank,
            active,
            sel,
            data,
            outputs,
            context_info: ContextInfo::default(),
        };
        s.sel.attach_receiver(&s);
        s.data.attach_receiver(&s);
        for o in &s.outputs {
            o.attach_sender(&s);
        }
        s
    }
}

impl Context for Partition {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match (self.sel.peek(), self.data.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => return,
                (PeekResult::Nothing(ts), _) => advance_on_nothing(&self.time, ts),
                (_, PeekResult::Nothing(td)) => advance_on_nothing(&self.time, td),
                (PeekResult::Something(es), PeekResult::Something(ed)) => {
                    wait_until(&self.time, es.time.max(ed.time));
                    let _sel = self.sel.dequeue(&self.time).unwrap().data;
                    let d = self.data.dequeue(&self.time).unwrap().data;
                    let mask_byte: u8 = match _sel {
                        Message::Tile(_t) => 0b11,
                        _ => 0b01,
                    };
                    let _ = (self.min_sel_idx, self.hold_rank, mask_byte);
                    for (i, o) in self.outputs.iter().enumerate() {
                        if self.active.get(i).copied().unwrap_or(false) && (mask_byte & (1 << (i & 7))) != 0
                        {
                            enqueue_now(&self.time, o, d);
                        }
                    }
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}
