#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//! Selector `Tile.data` is **multi-hot**: each set bit `g` sends a copy of the data token to output `g - min_sel_idx`.
//! When `hold_rank > 0`, the selector is only dequeued once the data token’s stop rank is `>= hold_rank`
//! (mirrors BSV `sel_accept_wire` / `at_hold_rank_boundary`).
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::{
        helpers::{advance_on_nothing, enqueue_now, message_stop_rank, wait_until},
        one_hot_routing::partition_multi_hot_ports,
    },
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
                    let at_hold_rank_boundary = self.hold_rank == 0
                        || message_stop_rank(&ed.data) >= self.hold_rank;
                    let selm = if at_hold_rank_boundary {
                        self.sel.dequeue(&self.time).unwrap().data
                    } else {
                        es.data
                    };
                    let d = self.data.dequeue(&self.time).unwrap().data;
                    let ports = match selm {
                        Message::Tile(t) => partition_multi_hot_ports(
                            t.tile.data,
                            self.min_sel_idx as usize,
                            self.outputs.len(),
                            &self.active,
                        ),
                        Message::Ref(_) | Message::End => {
                            panic!("Partition: selector must be Tile with multi-hot data, got Ref/End")
                        }
                    };
                    let d = match d {
                        Message::Tile(mut t) if t.st > self.hold_rank => {
                            t.st = self.hold_rank;
                            Message::Tile(t)
                        }
                        Message::Ref(mut r) if r.st > self.hold_rank => {
                            r.st = self.hold_rank;
                            Message::Ref(r)
                        }
                        other => other,
                    };
                    let data_end = matches!(d, Message::Tile(t) if t.end);
                    for &port in &ports {
                        enqueue_now(&self.time, &self.outputs[port], d);
                    }
                    // When the data stream ends, signal all outputs so downstream
                    // TiledReshape can fire-through. Selector `end` alone does not
                    // broadcast `Message::End` (selector marks routing, not completion).
                    if data_end {
                        for (_i, o) in self.outputs.iter().enumerate() {
                            enqueue_now(&self.time, o, Message::End);
                        }
                    }
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}
