#![allow(unused_imports)]

//! DAM [`Context`] — PMU-backed retile accumulator ("big" version of [`AccumRetile`]).
//!
//! Three-phase FSM:
//! - **Fill**: forward an entire inner frame (until `st >= 2`) to the PMU buffer.
//!   This is "row 0" of the logical tile.
//! - **Accum**: read back from PMU frame-tile-by-tile AND read ext frame-tile-by-tile,
//!   shift-OR each ext tile into the current row position, write combined tile to PMU.
//!   After each complete frame (`st >= 2`), increment row counter.
//!   When row counter reaches `col_limit` or `st >= rank`, transition to Drain.
//! - **Drain**: read entire accumulated frame from PMU. For each tile, decrement
//!   `st` by 1 if `st >= 1` (removes one rank level). Emit to external output.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::compiler::df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

enum Phase {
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
pub struct LogicalTileAccumRetile {
    rank: u8,
    col_limit: u8,
    phase: Phase,
    col: u8,
    recv_ext: Receiver<Message>,
    send_ext: Sender<Message>,
    recv_pmu: Receiver<Message>,
    send_pmu: Sender<Message>,
}

impl LogicalTileAccumRetile {
    pub fn new(
        rank: u8,
        col_limit: u8,
        recv_ext: Receiver<Message>,
        send_ext: Sender<Message>,
        recv_pmu: Receiver<Message>,
        send_pmu: Sender<Message>,
    ) -> Self {
        let s = Self {
            rank,
            col_limit,
            phase: Phase::Fill,
            col: 0,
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

impl Context for LogicalTileAccumRetile {
    fn init(&mut self) {}

    fn run(&mut self) {
        let shift = 128u32 / self.col_limit as u32;
        let mut ext_ended = false;
        loop {
            match self.phase {
                // Fill: forward tiles from ext into PMU until st >= 2 (one frame).
                Phase::Fill => match self.recv_ext.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.recv_ext.dequeue(&self.time).unwrap().data;
                        if matches!(m, Message::End) {
                            enqueue_now(&self.time, &self.send_pmu, Message::End);
                            self.time.incr_cycles(1);
                            ext_ended = true;
                            self.phase = Phase::Drain;
                            continue;
                        }
                        let st = msg_st(&m);
                        enqueue_now(&self.time, &self.send_pmu, m);
                        if st >= self.rank {
                            self.phase = Phase::Drain;
                        } else if st >= 2 {
                            self.col = 1;
                            self.phase = Phase::Accum;
                        }
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => {
                        panic!("LogicalTileAccumRetile: recv_ext closed without Message::End");
                    }
                },

                // Accum: read from ext + PMU, shift-OR at current row, write to PMU.
                // After each frame boundary (st >= 2), increment row.
                Phase::Accum => {
                    if matches!(self.recv_ext.peek(), PeekResult::Closed)
                        || matches!(self.recv_pmu.peek(), PeekResult::Closed)
                    {
                        panic!("LogicalTileAccumRetile: channel closed without Message::End");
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
                            "LogicalTileAccumRetile: recv_ext End without recv_pmu End");
                        enqueue_now(&self.time, &self.send_pmu, Message::End);
                        self.time.incr_cycles(1);
                        ext_ended = true;
                        self.phase = Phase::Drain;
                        continue;
                    }
                    let st = msg_st(&ma);

                    let out = if let (Message::Tile(ta), Message::Tile(tb)) = (ma, mb) {
                        let novel = ta.tile.data << (shift * self.col as u32);
                        let newtile = tb.tile.data | novel;
                        Message::Tile(TaggedTile {
                            tile: Tile { data: newtile , ..Default::default() },
                            st: ta.st,
                            t_st: ta.t_st,
                        })
                    } else {
                        ma
                    };

                    enqueue_now(&self.time, &self.send_pmu, out);

                    if st >= self.rank {
                        self.phase = Phase::Drain;
                    } else if st >= 2 {
                        self.col += 1;
                        if self.col >= self.col_limit {
                            self.phase = Phase::Drain;
                        }
                    }
                    self.time.incr_cycles(1);
                }

                // Drain: read accumulated frame from PMU, decrement st >= 1, emit.
                Phase::Drain => match self.recv_pmu.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let mut m = self.recv_pmu.dequeue(&self.time).unwrap().data;
                        if matches!(m, Message::End) {
                            debug_assert!(ext_ended,
                                "LogicalTileAccumRetile: recv_pmu End before recv_ext End");
                            enqueue_now(&self.time, &self.send_ext, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        let original_st = msg_st(&m);
                        let out_st = if original_st >= 1 {
                            original_st - 1
                        } else {
                            0
                        };
                        set_msg_st(&mut m, out_st);
                        enqueue_now(&self.time, &self.send_ext, m);
                        if original_st >= 2 && !ext_ended {
                            self.phase = Phase::Fill;
                            self.col = 0;
                        }
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Closed => {
                        panic!("LogicalTileAccumRetile: recv_pmu closed without Message::End");
                    }
                },
            }
        }
    }
}
