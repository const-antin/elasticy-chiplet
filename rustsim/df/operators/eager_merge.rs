#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//!
//! Merge policy matches RTL-style **block-wise stickiness**: once a lane starts a
//! block, it keeps priority until `st >= rank` (inner stop boundary) or that lane
//! signals end on the incoming flit. While unlocked, the favored lane follows
//! `rr` (try `in0` first when `rr`, else `in1`). Output `end` is asserted only when
//! the incoming flit ended *and* the other lane has already ended (same gating as
//! BSV `out_end_token`).
//!
//! A separate **index** stream (RTL `send_index`) emits one [`Message::Tile`] per
//! merged **block** at block boundaries, with `tile.data` = source base (`1 <<
//! input_offsets[idx]`, or the selector tile payload when `expect_selector[idx]`).
//!
//! For lanes with a selector input, exactly **one** selector message is dequeued per
//! merged block on that lane (paired with the block-ending [`Message::Tile`] or
//! [`Message::Ref`]). [`Ref::stop`] is treated as an inner block boundary the same
//! way as `st >= rank` on tiles.
//!
//! ## Mapping to a “pick lane, then lock” mental model
//!
//! ```text
//! loop:
//!   if data[0] selectable under merge policy → work on 0
//!   else if data[1] selectable → work on 1
//!   else wait
//!
//! lock_on_x (one *step*; the full chunk is many steps while `locked == Some(x)`):
//!   if this step ends a block and lane x expects a selector:
//!       wait until selector ready → dequeue exactly one selector → emit one index
//!   dequeue one data flit → forward on data (and index on block end)
//!   stop draining this chunk when `st >= rank` / `Ref::stop` / `end` closes the block
//! ```
//!
//! There is no real parallelism between “selector side” and “data side” in this
//! simulator: time advances on one [`Context`]. RTL still matches **block-wise**
//! stickiness: index + selector commit on the **same step as the last flit** of the
//! block (not a separate “selector-first” phase before the chunk).
//!
//! ### `stop` values between merge stages
//!
//! Interior flits use `st ∈ [0, rank-1]`. On the **inner-boundary** flit (`st_in >= rank`
//! before forwarding), we emit **`st = rank`** on the data output (not `rank-1`) so a
//! **parent** [`EagerMerge`] with the **same** `merge_rank` still observes
//! `st_in >= rank` and emits one index per **child** chunk. Using `rank-1` on the
//! boundary made `st_in >= rank` false for the parent, so the whole subtree looked
//! like a single block and only **one** index appeared downstream.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::{ContextInfo, Time},
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[context_macro]
pub struct EagerMerge {
    rank: u8,
    in0: Receiver<Message>,
    in1: Receiver<Message>,
    sel0: Option<Receiver<Message>>,
    sel1: Option<Receiver<Message>>,
    out_data: Sender<Message>,
    out_index: Sender<Message>,
    input_offsets: [u8; 2],
    expect_selector: [bool; 2],
    /// Favor `in0` when true, `in1` when false (round-robin tie-break when unlocked).
    rr: bool,
    /// `Some(0)` / `Some(1)` while draining a block from that input; `None` when unlocked.
    locked: Option<u8>,
    /// Lane has seen an incoming end flit (`Tile.end` / `Ref.end`); mirrors RTL `rg_input_ended`.
    input_ended: [bool; 2],
    /// Deferred index emission for multi-flit blocks (BSV `rg_held_index_valid`).
    held_index_valid: bool,
}

impl EagerMerge {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        rank: u8,
        in0: Receiver<Message>,
        in1: Receiver<Message>,
        sel0: Option<Receiver<Message>>,
        sel1: Option<Receiver<Message>>,
        out_data: Sender<Message>,
        out_index: Sender<Message>,
        input_offsets: [u8; 2],
        expect_selector: [bool; 2],
    ) -> Self {
        let s = Self {
            rank,
            in0,
            in1,
            sel0,
            sel1,
            out_data,
            out_index,
            input_offsets,
            expect_selector,
            rr: false,
            locked: None,
            input_ended: [false, false],
            held_index_valid: false,
            context_info: ContextInfo::default(),
        };
        s.in0.attach_receiver(&s);
        s.in1.attach_receiver(&s);
        if let Some(ref r) = s.sel0 {
            r.attach_receiver(&s);
        }
        if let Some(ref r) = s.sel1 {
            r.attach_receiver(&s);
        }
        s.out_data.attach_sender(&s);
        s.out_index.attach_sender(&s);
        s
    }

    fn recv_data(&self, idx: u8) -> &Receiver<Message> {
        if idx == 0 {
            &self.in0
        } else {
            &self.in1
        }
    }

    fn recv_sel(&self, idx: u8) -> Option<&Receiver<Message>> {
        match idx {
            0 => self.sel0.as_ref(),
            1 => self.sel1.as_ref(),
            _ => None,
        }
    }

    /// Lane still allowed to supply flits (RTL `selectable`: valid && !ended).
    fn selectable(&self, idx: u8) -> bool {
        let i = idx as usize;
        !self.input_ended[i] && matches!(self.recv_data(idx).peek(), PeekResult::Something(_))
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
            if let PeekResult::Nothing(t) = self.recv_data(idx).peek() {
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

    /// Mark lane `idx` as ended (via in-band `Message::End`). Returns `true`
    /// when both lanes have ended and the operator should terminate.
    fn mark_lane_ended(&mut self, idx: u8) -> bool {
        self.input_ended[idx as usize] = true;
        if self.locked == Some(idx) {
            self.locked = None;
        }
        self.held_index_valid = false;
        if self.input_ended[(1 - idx) as usize] {
            return true;
        }
        self.rr = !self.rr;
        false
    }

    fn apply_after_send(&mut self, idx: u8, at_boundary: bool) {
        if at_boundary {
            self.locked = None;
            self.rr = !self.rr;
        } else {
            self.locked = Some(idx);
        }
    }

    fn compute_base(&self, idx: u8, sel_msg: Option<Message>) -> Tile {
        let off = self.input_offsets[idx as usize] as u32;
        let mut base=Tile::default();
        if !self.expect_selector[idx as usize] {base.select(off as usize);}
        if self.expect_selector[idx as usize] {
            match sel_msg {
                Some(Message::Tile(tt)) => base = tt.tile,
                Some(_) => panic!("EagerMerge: selector message must be Tile when expect_selector is set"),
                None => panic!("EagerMerge: missing selector token for index emission (expect_selector lane)"),
            }
        }
        base
    }

    fn will_emit_index_tile(&self, st_in: u8, first_of_block: bool) -> bool {
        let block_ends = st_in >= self.rank;
        if first_of_block && block_ends {
            true
        } else {
            !first_of_block && block_ends && self.held_index_valid
        }
    }

    fn will_emit_index_ref(&self, st_in: u8, r: &Ref, first_of_block: bool) -> bool {
        let block_ends = st_in >= self.rank || r.stop;
        if first_of_block && block_ends {
            true
        } else {
            !first_of_block && block_ends && self.held_index_valid
        }
    }

    fn forward_tile(&mut self, idx: u8, mut t: TaggedTile, will_emit_index: bool, sel_msg: Option<Message>) {
        let st_in = t.st;
        // Emit `st == rank` on inner-boundary flits so downstream merges (same rank)
        // still see `st_in >= rank`; `rank-1` would hide every child chunk boundary.
        if st_in >= self.rank && self.rank > 0 {
            t.st = self.rank;
        }
        let at_boundary = st_in >= self.rank;

        enqueue_now(&self.time, &self.out_data, Message::Tile(t));

        if will_emit_index {
            let base = self.compute_base(idx, sel_msg);
            enqueue_now(
                &self.time,
                &self.out_index,
                Message::Tile(TaggedTile {
                    tile: base,
                    st: 0,
                    t_st: 0,
                }),
            );
        }

        self.apply_after_send(idx, at_boundary);
    }

    fn forward_ref(&mut self, idx: u8, mut r: Ref, will_emit_index: bool, sel_msg: Option<Message>) {
        let st_in = r.st;
        let stop_in = r.stop;
        if st_in >= self.rank && self.rank > 0 {
            r.st = self.rank;
        }
        if stop_in && st_in < self.rank {
            r.stop = false;
        }
        let at_boundary = st_in >= self.rank || stop_in;

        enqueue_now(&self.time, &self.out_data, Message::Ref(r));

        if will_emit_index {
            let base = self.compute_base(idx, sel_msg);
            enqueue_now(
                &self.time,
                &self.out_index,
                Message::Tile(TaggedTile {
                    tile: base,
                    st: 0,
                    t_st: 0,
                }),
            );
        }

        self.apply_after_send(idx, at_boundary);
    }

    fn forward_end(&mut self, idx: u8) -> bool {
        let both_ended = self.mark_lane_ended(idx);
        if both_ended {
            // Drain any selector channels for their trailing End before emitting.
            for k in 0u8..2 {
                let sr_opt = self.recv_sel(k);
                if sr_opt.is_some() {
                    loop {
                        let sr = self.recv_sel(k).unwrap();
                        match sr.peek() {
                            PeekResult::Closed => {
                                panic!("EagerMerge: selector {} closed without Message::End", k);
                            }
                            PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                            PeekResult::Something(el) => {
                                wait_until(&self.time, el.time);
                                let m = sr.dequeue(&self.time).unwrap().data;
                                if matches!(m, Message::End) {
                                    break;
                                } else {
                                    panic!(
                                        "EagerMerge: stray selector token after data End: {:?}",
                                        m
                                    );
                                }
                            }
                        }
                    }
                }
            }
            enqueue_now(&self.time, &self.out_data, Message::End);
            enqueue_now(&self.time, &self.out_index, Message::End);
            return true;
        }
        false
    }

    /// One **step** on lane `idx`: optional selector/index handshake for a block-ending head, then
    /// one data dequeue + forward. This is the sequential realisation of “`lock_on_x`” over time:
    /// while [`Self::locked`] stays `Some(idx)`, the outer loop keeps calling this for the same
    /// lane until the chunk boundary clears the lock. Returns `true` when the operator should
    /// terminate (both lanes ended).
    fn lock_on_lane_step(&mut self, idx: u8) -> bool {
        let recv = self.recv_data(idx);
        let PeekResult::Something(el) = recv.peek() else {
            self.advance_wait_nothing();
            return false;
        };

        let first_of_block = self.locked.is_none();
        let will_emit_index = match &el.data {
            Message::Tile(t) => self.will_emit_index_tile(t.st, first_of_block),
            Message::Ref(r) => self.will_emit_index_ref(r.st, r, first_of_block),
            Message::End => false,
        };
        if will_emit_index && self.expect_selector[idx as usize] {
            if let Some(sr) = self.recv_sel(idx) {
                match sr.peek() {
                    PeekResult::Nothing(t) => {
                        advance_on_nothing(&self.time, t);
                        return false;
                    }
                    PeekResult::Closed => {
                        panic!("EagerMerge: selector stream closed while a selector token is required");
                    }
                    PeekResult::Something(sel_el) => {
                        let t_ready = el.time.max(sel_el.time);
                        wait_until(&self.time, t_ready);
                        let sel_m = sr.dequeue(&self.time).unwrap().data;
                        let m = recv.dequeue(&self.time).unwrap().data;
                        let terminate = self.process_chosen(idx, m, Some(sel_m));
                        self.time.incr_cycles(1);
                        return terminate;
                    }
                }
            }
        }

        wait_until(&self.time, el.time);
        let m = recv.dequeue(&self.time).unwrap().data;
        let terminate = self.process_chosen(idx, m, None);
        self.time.incr_cycles(1);
        terminate
    }

    /// Process the next flit from `idx` after data is dequeued. If `sel_pre` is `Some`, the selector
    /// flit was already dequeued (stall path); otherwise dequeue here when index emission needs it.
    /// Returns `true` when the operator should terminate (both lanes ended).
    fn process_chosen(&mut self, idx: u8, m: Message, sel_pre: Option<Message>) -> bool {
        match m {
            Message::Tile(t) => {
                let st_in = t.st;
                let first_of_block = self.locked.is_none();
                let block_ends = st_in >= self.rank;

                let will_emit_index = if first_of_block && block_ends {
                    true
                } else {
                    !first_of_block && block_ends && self.held_index_valid
                };

                let mut sel_msg = if will_emit_index {
                    sel_pre
                } else {
                    None
                };
                if will_emit_index && self.expect_selector[idx as usize] && sel_msg.is_none() {
                    if let Some(sr) = self.recv_sel(idx) {
                        if let PeekResult::Something(_) = sr.peek() {
                            sel_msg = Some(sr.dequeue(&self.time).unwrap().data);
                        }
                    }
                }

                if first_of_block && !block_ends {
                    self.held_index_valid = true;
                } else if will_emit_index {
                    self.held_index_valid = false;
                }

                self.forward_tile(idx, t, will_emit_index, sel_msg);
                false
            }
            Message::Ref(r) => {
                let st_in = r.st;
                let first_of_block = self.locked.is_none();
                let block_ends = st_in >= self.rank || r.stop;

                let will_emit_index = if first_of_block && block_ends {
                    true
                } else {
                    !first_of_block && block_ends && self.held_index_valid
                };

                let mut sel_msg = if will_emit_index {
                    sel_pre
                } else {
                    None
                };
                if will_emit_index && self.expect_selector[idx as usize] && sel_msg.is_none() {
                    if let Some(sr) = self.recv_sel(idx) {
                        if let PeekResult::Something(_) = sr.peek() {
                            sel_msg = Some(sr.dequeue(&self.time).unwrap().data);
                        }
                    }
                }

                if first_of_block && !block_ends {
                    self.held_index_valid = true;
                } else if will_emit_index {
                    self.held_index_valid = false;
                }

                self.forward_ref(idx, r, will_emit_index, sel_msg);
                false
            }
            Message::End => self.forward_end(idx),
        }
    }
}

impl Context for EagerMerge {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            // `if (data[1].has_data) lock_on_1() else if (data[2].has_data) lock_on_2() else wait`
            // is [`Self::choose_input`] (round-robin when unlocked; sticky lane when locked).
            if self.locked.is_some_and(|li| self.input_ended[li as usize]) {
                self.locked = None;
            }

            // Under the new contract, closed-without-End is a graph-shape error.
            for idx in 0u8..2 {
                if self.input_ended[idx as usize] {
                    continue;
                }
                if matches!(self.recv_data(idx).peek(), PeekResult::Closed) {
                    panic!(
                        "EagerMerge: data input {} closed without Message::End",
                        idx
                    );
                }
            }

            let Some(idx) = self.choose_input() else {
                if self.input_ended[0] && self.input_ended[1] {
                    return;
                }
                self.advance_wait_nothing();
                continue;
            };

            if self.lock_on_lane_step(idx) {
                return;
            }
        }
    }
}
