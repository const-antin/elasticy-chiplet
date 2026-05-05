#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//!
//! Merge policy matches RTL-style **block-wise stickiness**: once a lane starts a
//! block, it keeps priority until `st >= rank` (inner stop boundary) or that lane
//! signals end on the incoming flit. While unlocked, the favored lane follows
//! `rr` (try `in0` first when `rr`, else `in1`). Output `end` is asserted only when
//! the incoming flit ended *and* the other lane has already ended (same gating as
//! BSV `out_end_token`).
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::{ContextInfo, Time},
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct EagerMerge {
    rank: u8,
    in0: Receiver<Message>,
    in1: Receiver<Message>,
    out: Sender<Message>,
    /// Favor `in0` when true, `in1` when false (round-robin tie-break when unlocked).
    rr: bool,
    /// `Some(0)` / `Some(1)` while draining a block from that input; `None` when unlocked.
    locked: Option<u8>,
    /// Lane has seen an incoming end flit (`Tile.end` / `Ref.end`); mirrors RTL `rg_input_ended`.
    input_ended: [bool; 2],
}

impl EagerMerge {
    pub fn new(rank: u8, in0: Receiver<Message>, in1: Receiver<Message>, out: Sender<Message>) -> Self {
        let s = Self {
            rank,
            in0,
            in1,
            out,
            rr: false,
            locked: None,
            input_ended: [false, false],
            context_info: ContextInfo::default(),
        };
        s.in0.attach_receiver(&s);
        s.in1.attach_receiver(&s);
        s.out.attach_sender(&s);
        s
    }

    fn recv(&self, idx: u8) -> &Receiver<Message> {
        if idx == 0 {
            &self.in0
        } else {
            &self.in1
        }
    }

    /// Lane still allowed to supply flits (RTL `selectable`: valid && !ended).
    fn selectable(&self, idx: u8) -> bool {
        let i = idx as usize;
        !self.input_ended[i] && matches!(self.recv(idx).peek(), PeekResult::Something(_))
    }

    fn choose_input(&self) -> Option<u8> {
        if let Some(li) = self.locked {
            if self.input_ended[li as usize] {
                return None;
            }
            return self.selectable(li).then_some(li);
        }
        let first = if self.rr { 0 } else { 1 };
        let second = 1 - first;
        if self.selectable(first) {
            Some(first)
        } else if self.selectable(second) {
            Some(second)
        } else {
            None
        }
    }

    fn advance_wait_nothing(&mut self) {
        let mut best: Option<Time> = None;
        for idx in 0u8..2 {
            if self.input_ended[idx as usize] {
                continue;
            }
            if let PeekResult::Nothing(t) = self.recv(idx).peek() {
                best = Some(match best {
                    None => t,
                    Some(b) => if t.time() < b.time() { t } else { b },
                });
            }
        }
        if let Some(t) = best {
            advance_on_nothing(&self.time, t);
        } else {
            self.time.incr_cycles(1);
        }
    }

    fn handle_closed(&mut self, idx: u8) -> bool {
        self.input_ended[idx as usize] = true;
        if self.locked == Some(idx) {
            self.locked = None;
        }
        let other = 1 - idx;
        if self.input_ended[other as usize] {
            return true;
        }
        self.rr = !self.rr;
        false
    }

    fn apply_after_send(&mut self, idx: u8, at_boundary: bool, this_ends: bool) {
        if at_boundary || this_ends {
            self.locked = None;
            self.rr = !self.rr;
        } else {
            self.locked = Some(idx);
        }
        if this_ends {
            self.input_ended[idx as usize] = true;
        }
    }

    fn forward_message(&mut self, idx: u8, m: Message) {
        match m {
            Message::Tile(mut t) => {
                let st_in = t.st;
                let this_ends = t.end;
                let all_others_consumed = self.input_ended[(1 - idx) as usize];
                let out_end = this_ends && all_others_consumed;
                if st_in >= self.rank && !out_end && self.rank > 0 {
                    t.st = self.rank - 1;
                }
                t.end = out_end;
                let at_boundary = st_in >= self.rank || this_ends;
                enqueue_now(&self.time, &self.out, Message::Tile(t));
                self.apply_after_send(idx, at_boundary, this_ends);
            }
            Message::Ref(mut r) => {
                let st_in = r.st;
                let this_ends = r.end;
                let all_others_consumed = self.input_ended[(1 - idx) as usize];
                let out_end = this_ends && all_others_consumed;
                if st_in >= self.rank && !out_end && self.rank > 0 {
                    r.st = self.rank - 1;
                }
                r.end = out_end;
                let at_boundary = st_in >= self.rank || this_ends;
                enqueue_now(&self.time, &self.out, Message::Ref(r));
                self.apply_after_send(idx, at_boundary, this_ends);
            }
            Message::End => {
                enqueue_now(&self.time, &self.out, Message::End);
                self.locked = None;
                self.rr = !self.rr;
            }
        }
    }
}

impl Context for EagerMerge {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            if self.locked.is_some_and(|li| self.input_ended[li as usize]) {
                self.locked = None;
            }

            let mut saw_closed = false;
            for idx in 0u8..2 {
                if self.input_ended[idx as usize] {
                    continue;
                }
                if matches!(self.recv(idx).peek(), PeekResult::Closed) {
                    if self.handle_closed(idx) {
                        return;
                    }
                    saw_closed = true;
                    break;
                }
            }
            if saw_closed {
                continue;
            }

            let Some(idx) = self.choose_input() else {
                if self.input_ended[0] && self.input_ended[1] {
                    return;
                }
                self.advance_wait_nothing();
                continue;
            };

            let recv = self.recv(idx);
            let PeekResult::Something(el) = recv.peek() else {
                self.advance_wait_nothing();
                continue;
            };
            wait_until(&self.time, el.time);
            let m = recv.dequeue(&self.time).unwrap().data;
            self.forward_message(idx, m);
            self.time.incr_cycles(1);
        }
    }
}
