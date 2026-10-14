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
        one_hot_routing::partition_multi_hot_ports_wide,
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
            // Look at the data side first so we can detect the trailing End
            // independently of the selector channel.
            match self.data.peek() {
                PeekResult::Closed => {
                    panic!("Partition: data channel closed without Message::End");
                }
                PeekResult::Nothing(td) => {
                    advance_on_nothing(&self.time, td);
                    continue;
                }
                PeekResult::Something(ed) => {
                    if matches!(ed.data, Message::End) {
                        wait_until(&self.time, ed.time);
                        let _ = self.data.dequeue(&self.time).unwrap();
                        // Drain the selector channel until its End — any
                        // remaining selector token is a graph-shape bug because
                        // the selector should run lockstep with data.
                        loop {
                            match self.sel.peek() {
                                PeekResult::Closed => {
                                    panic!("Partition: sel channel closed without Message::End");
                                }
                                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                                PeekResult::Something(es) => {
                                    wait_until(&self.time, es.time);
                                    let sm = self.sel.dequeue(&self.time).unwrap().data;
                                    if matches!(sm, Message::End) {
                                        break;
                                    } else {
                                        panic!(
                                            "Partition: selector token arrived after data End: {:?}",
                                            sm
                                        );
                                    }
                                }
                            }
                        }
                        // Single trailing End to every output.
                        for o in &self.outputs {
                            enqueue_now(&self.time, o, Message::End);
                        }
                        self.time.incr_cycles(1);
                        return;
                    }
                }
            }

            match (self.sel.peek(), self.data.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("Partition: input channel closed unexpectedly");
                }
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
                        Message::Tile(t) => partition_multi_hot_ports_wide(
                            t.tile,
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
                    for &port in &ports {
                        enqueue_now(&self.time, &self.outputs[port], d);
                    }
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}
