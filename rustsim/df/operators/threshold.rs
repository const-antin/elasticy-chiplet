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

// --- Threshold -----------------------------------------------------------

#[context_macro]
pub struct Threshold {
    rank: u8,
    threshold: u32,
    input: Receiver<Message>,
    out_data: Sender<Message>,
    out_pred: Sender<Message>,
    cur: u32,
}

impl Threshold {
    pub fn new(
        rank: u8,
        threshold: u32,
        input: Receiver<Message>,
        out_data: Sender<Message>,
        out_pred: Sender<Message>,
    ) -> Self {
        let s = Self {
            rank,
            threshold,
            input,
            out_data,
            out_pred,
            cur: 0,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.out_data.attach_sender(&s);
        s.out_pred.attach_sender(&s);
        s
    }
}

impl Context for Threshold {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    if matches!(m, Message::End) {
                        debug_assert!(
                            self.cur == 0,
                            "Threshold: End arrived mid-count (cur={})",
                            self.cur
                        );
                        enqueue_now(&self.time, &self.out_data, Message::End);
                        enqueue_now(&self.time, &self.out_pred, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                    enqueue_now(&self.time, &self.out_data, m);
                    if let Message::Tile(t) = m {
                        if t.st >= self.rank {
                            let over = self.cur + 1 >= self.threshold;
                            let pred_tile = if over { 2u8 } else { 1u8 };
                            enqueue_now(
                                &self.time,
                                &self.out_pred,
                                Message::Tile(TaggedTile {
                                    tile: Tile::default(),
                                    st: pred_tile,
                                    t_st: t.t_st,
                                }),
                            );
                            self.cur = 0;
                        } else {
                            self.cur = self.cur.saturating_add(1);
                        }
                    }
                    self.time.incr_cycles(1);
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => {
                    panic!("Threshold: input channel closed without Message::End");
                }
            }
        }
    }
}
