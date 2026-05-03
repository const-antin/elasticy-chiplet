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

use crate::hwsim::hwsim_df::operators::types::BinaryTileFn;

enum AccumBigPhase {
    Fill,
    Accum,
    Drain,
}

#[context_macro]
pub struct AccumBigTile {
    rank: u8,
    f: BinaryTileFn,
    phase: AccumBigPhase,
    recv_ext: Receiver<Message>,
    send_ext: Sender<Message>,
    recv_pmu: Receiver<Message>,
    send_pmu: Sender<Message>,
}

impl AccumBigTile {
    pub fn new(
        rank: u8,
        f: BinaryTileFn,
        recv_ext: Receiver<Message>,
        send_ext: Sender<Message>,
        recv_pmu: Receiver<Message>,
        send_pmu: Sender<Message>,
    ) -> Self {
        let s = Self {
            rank,
            f,
            phase: AccumBigPhase::Fill,
            recv_ext,
            send_ext,
            recv_pmu,
            send_pmu,
            context_info: ContextInfo::default(),
        };
        s.recv_ext.attach_receiver(&s);
        s.send_ext.attach_sender(&s);
        s.recv_pmu.attach_receiver(&s);
        s.send_pmu.attach_sender(&s);
        s
    }
}

impl Context for AccumBigTile {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            match self.phase {
                AccumBigPhase::Fill => match self.recv_ext.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.recv_ext.dequeue(&self.time).unwrap().data;
                        if let Message::Tile(t) = m {
                            if t.st >= self.rank {
                                self.phase = AccumBigPhase::Drain;
                            } else if t.st == 2 {
                                self.phase = AccumBigPhase::Accum;
                            }
                        }
                        enqueue_now(&self.time, &self.send_pmu, m);
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => return,
                },
                AccumBigPhase::Accum => {
                    if matches!(self.recv_ext.peek(), PeekResult::Closed)
                        || matches!(self.recv_pmu.peek(), PeekResult::Closed)
                    {
                        return;
                    }
                    let ea = self.recv_ext.peek();
                    let eb = self.recv_pmu.peek();
                    let (a, b) = match (&ea, &eb) {
                        (PeekResult::Something(a), PeekResult::Something(b)) => (a, b),
                        (PeekResult::Nothing(t), _) | (_, PeekResult::Nothing(t)) => {
                            advance_on_nothing(&self.time, *t);
                            continue;
                        }
                        _ => continue,
                    };
                    wait_until(&self.time, a.time.max(b.time));
                    let ma = self.recv_ext.dequeue(&self.time).unwrap().data;
                    let mb = self.recv_pmu.dequeue(&self.time).unwrap().data;
                    if let (Message::Tile(ta), Message::Tile(tb)) = (ma, mb) {
                        let out_tile = (self.f)(ta.tile, tb.tile);
                        if ta.st >= self.rank {
                            self.phase = AccumBigPhase::Drain;
                        }
                        enqueue_now(
                            &self.time,
                            &self.send_pmu,
                            Message::Tile(TaggedTile {
                                tile: out_tile,
                                st: ta.st,
                                end: ta.end,
                            }),
                        );
                    }
                    self.time.incr_cycles(1);
                }
                AccumBigPhase::Drain => match self.recv_pmu.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.recv_pmu.dequeue(&self.time).unwrap().data;
                        if let Message::Tile(mut t) = m {
                            let out_st = if t.st >= self.rank {
                                t.st - self.rank + 2
                            } else {
                                t.st
                            };
                            t.st = out_st;
                            if t.st >= self.rank {
                                self.phase = AccumBigPhase::Fill;
                            }
                            enqueue_now(&self.time, &self.send_ext, Message::Tile(t));
                        } else {
                            enqueue_now(&self.time, &self.send_ext, m);
                        }
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => return,
                },
            }
        }
    }
}

// --- Broadcast -----------------------------------------------------------
