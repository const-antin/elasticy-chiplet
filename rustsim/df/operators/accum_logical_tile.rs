#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::compiler::df::{
    data::{Message, Ref, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

use crate::compiler::df::operators::types::BinaryTileFn;

enum AccumBigPhase {
    Fill,
    Accum,
    Drain,
}

fn msg_st(m: &Message) -> u8 {
    match m {
        Message::Tile(t) => t.st,
        Message::Ref(r) => r.st,
        Message::End => 0,
    }
}

fn set_msg_st(m: &mut Message, st: u8) {
    match m {
        Message::Tile(t) => t.st = st,
        Message::Ref(r) => r.st = st,
        Message::End => {}
    }
}

#[context_macro]
pub struct AccumLogicalTile {
    rank: u8,
    f: BinaryTileFn,
    phase: AccumBigPhase,
    recv_ext: Receiver<Message>,
    send_ext: Sender<Message>,
    recv_pmu: Receiver<Message>,
    send_pmu: Sender<Message>,
}

impl AccumLogicalTile {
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

impl Context for AccumLogicalTile {
    fn init(&mut self) {}

    fn run(&mut self) {
        eprintln!("[ABT] rank={}", self.rank);
        let mut ext_ended = false;
        loop {
            match self.phase {
                AccumBigPhase::Fill => match self.recv_ext.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.recv_ext.dequeue(&self.time).unwrap().data;
                        if matches!(m, Message::End) {
                            // Forward End downstream to the PMU loop; then wait for
                            // the PMU's response End in the Drain phase.
                            enqueue_now(&self.time, &self.send_pmu, Message::End);
                            self.time.incr_cycles(1);
                            ext_ended = true;
                            self.phase = AccumBigPhase::Drain;
                            continue;
                        }
                        let st = msg_st(&m);
                        if st >= self.rank {
                            self.phase = AccumBigPhase::Drain;
                        } else if st == 2 {
                            self.phase = AccumBigPhase::Accum;
                        }
                        enqueue_now(&self.time, &self.send_pmu, m);
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => {
                        panic!("AccumLogicalTile: recv_ext closed without Message::End");
                    }
                },
                AccumBigPhase::Accum => {
                    if matches!(self.recv_ext.peek(), PeekResult::Closed)
                        || matches!(self.recv_pmu.peek(), PeekResult::Closed)
                    {
                        panic!("AccumLogicalTile: channel closed without Message::End");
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
                    if matches!(ma, Message::End) {
                        debug_assert!(matches!(mb, Message::End),
                            "AccumLogicalTile: recv_ext End without recv_pmu End");
                        enqueue_now(&self.time, &self.send_pmu, Message::End);
                        self.time.incr_cycles(1);
                        ext_ended = true;
                        self.phase = AccumBigPhase::Drain;
                        continue;
                    }
                    let st = msg_st(&ma);
                    if st >= self.rank {
                        self.phase = AccumBigPhase::Drain;
                    }
                    let out = if let (Message::Tile(ta), Message::Tile(tb)) = (ma, mb) {
                        Message::Tile(TaggedTile {
                            tile: (self.f)(ta.tile, tb.tile),
                            st: ta.st,
                            t_st: ta.t_st,
                        })
                    } else {
                        ma
                    };
                    enqueue_now(&self.time, &self.send_pmu, out);
                    self.time.incr_cycles(1);
                }
                AccumBigPhase::Drain => match self.recv_pmu.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let mut m = self.recv_pmu.dequeue(&self.time).unwrap().data;
                        if matches!(m, Message::End) {
                            debug_assert!(ext_ended,
                                "AccumLogicalTile: recv_pmu End before recv_ext End");
                            enqueue_now(&self.time, &self.send_ext, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        let original_st = msg_st(&m);
                        let out_st = if original_st >= self.rank {
                            original_st - self.rank + 2
                        } else {
                            original_st
                        };
                        set_msg_st(&mut m, out_st);
                        if original_st >= self.rank && !ext_ended {
                            self.phase = AccumBigPhase::Fill;
                        }
                        enqueue_now(&self.time, &self.send_ext, m);
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => {
                        panic!("AccumLogicalTile: recv_pmu closed without Message::End");
                    }
                },
            }
        }
    }
}

// --- Broadcast -----------------------------------------------------------
