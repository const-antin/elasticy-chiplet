//! Minimal PMU-style buffer: chunk tiles until stop token (`st >= buffer_rank`),
//! emit `Ref` on `token_response`, replay on matching `token_request` with rank adjust.
//!
//! ## Deadlock avoidance on the token loop
//!
//! A single DAM context cannot simultaneously push `token_response` and pull
//! `token_request` without risking circular blocking on bounded channels.
//! We solve this by keeping at most **one Ref in flight** between
//! `token_response` → RepeatStatic → `token_request`.  Completed chunks are
//! queued internally (`pending_refs`) and flushed one at a time only when the
//! token loop is idle (`TokenLoopState::Idle`).  DAM time advancement ensures
//! we never spin-wait.

use std::collections::{HashMap, VecDeque};

use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, Ref, TaggedTile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};

#[derive(Debug, Clone, Copy)]
struct DrainState {
    id: usize,
    idx: usize,
    token_st: u8,
    dealloc: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TokenLoopState {
    /// No Ref in flight on the token loop. Safe to flush one from `pending_refs`.
    Idle,
    /// A Ref was sent on `token_response`; waiting for first repeat to arrive on
    /// `token_request` (RepeatStatic is processing).
    AwaitingFirstRepeat,
    /// At least one repeat has been received and draining is in progress. Transitions
    /// back to `Idle` when drain finishes and `token_request` shows Nothing after time
    /// advancement (meaning RepeatStatic has sent all repeats for this batch).
    Draining,
}

#[context_macro]
pub struct BufferNode {
    buffer_rank: u8,
    data_input: Receiver<Message>,
    data_output: Sender<Message>,
    token_request: Receiver<Message>,
    token_response: Sender<Message>,
    next_id: usize,
    current_chunk: Vec<TaggedTile>,
    buffers: HashMap<usize, Vec<TaggedTile>>,
    drain: Option<DrainState>,
    pending_refs: VecDeque<Ref>,
    token_loop: TokenLoopState,
}

impl BufferNode {
    pub fn new(
        buffer_rank: u8,
        data_input: Receiver<Message>,
        data_output: Sender<Message>,
        token_request: Receiver<Message>,
        token_response: Sender<Message>,
    ) -> Self {
        let s = Self {
            buffer_rank,
            data_input,
            data_output,
            token_request,
            token_response,
            next_id: 0,
            current_chunk: Vec::new(),
            buffers: HashMap::new(),
            drain: None,
            pending_refs: VecDeque::new(),
            token_loop: TokenLoopState::Idle,
            context_info: ContextInfo::default(),
        };
        s.data_input.attach_receiver(&s);
        s.data_output.attach_sender(&s);
        s.token_request.attach_receiver(&s);
        s.token_response.attach_sender(&s);
        s
    }

    fn finalize_chunk(&mut self) {
        let chunk = std::mem::take(&mut self.current_chunk);
        assert!(
            !chunk.is_empty(),
            "BufferNode: finalize_chunk with empty chunk"
        );
        let last = *chunk.last().expect("chunk non-empty");
        let id = self.next_id;
        self.next_id = self.next_id.saturating_add(1);
        self.buffers.insert(id, chunk);
        self.pending_refs.push_back(Ref {
            id,
            st: last.st.saturating_sub(self.buffer_rank),
            stop: true,
            end: last.end,
            dealloc: true,
        });
    }
}

impl Context for BufferNode {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let dp = self.data_input.peek();
            let tp = self.token_request.peek();

            // --- termination ---
            if matches!(dp, PeekResult::Closed) && matches!(tp, PeekResult::Closed) {
                while let Some(r) = self.pending_refs.pop_front() {
                    enqueue_now(&self.time, &self.token_response, Message::Ref(r));
                    self.time.incr_cycles(1);
                }
                if !self.current_chunk.is_empty() {
                    panic!("BufferNode: data_input closed with partial chunk");
                }
                if !self.buffers.is_empty() || self.drain.is_some() {
                    panic!("BufferNode: channels closed with unreplayed buffers or active drain");
                }
                return;
            }
            // Self-loop termination: if data_input is closed and there is no
            // pending work, terminate even if token_request hasn't closed (handles
            // self-loop buffers where the buffer owns both ends of the token channel).
            if matches!(dp, PeekResult::Closed)
                && self.current_chunk.is_empty()
                && self.pending_refs.is_empty()
                && self.buffers.is_empty()
                && self.drain.is_none()
            {
                return;
            }

            let mut progressed = false;

            // 1) Active drain: emit one replay tile on data_output.
            if let Some(d) = self.drain {
                let id = d.id;
                let idx = d.idx;
                let token_st = d.token_st;
                let dealloc = d.dealloc;
                if let Some(vec) = self.buffers.get(&id) {
                    if idx < vec.len() {
                        let t = vec[idx];
                        let last_tile = idx == vec.len() - 1;
                        let st_out = if last_tile {
                            t.st.saturating_add(token_st)
                        } else {
                            t.st
                        };
                        let end = t.end && last_tile && dealloc;
                        enqueue_now(
                            &self.time,
                            &self.data_output,
                            Message::Tile(TaggedTile {
                                tile: t.tile,
                                st: st_out,
                                end,
                            }),
                        );
                        let new_idx = idx + 1;
                        if new_idx >= vec.len() {
                            self.drain = None;
                            if dealloc {
                                self.buffers.remove(&id);
                            }
                        } else {
                            self.drain = Some(DrainState {
                                id,
                                idx: new_idx,
                                token_st,
                                dealloc,
                            });
                        }
                        self.time.incr_cycles(1);
                        progressed = true;
                    } else {
                        panic!("BufferNode: drain idx {} past end for id {}", idx, id);
                    }
                } else {
                    panic!("BufferNode: drain id {} not in buffers", id);
                }
            }

            // 2) Start new drain from token_request when idle.
            if self.drain.is_none() {
                let tp2 = self.token_request.peek();
                if let PeekResult::Something(el) = &tp2 {
                    wait_until(&self.time, el.time);
                    let m = self.token_request.dequeue(&self.time).unwrap().data;
                    match m {
                        Message::Ref(r) => {
                            if !self.buffers.contains_key(&r.id) {
                                panic!(
                                    "BufferNode: token_request Ref id {} not in buffers",
                                    r.id
                                );
                            }
                            self.drain = Some(DrainState {
                                id: r.id,
                                idx: 0,
                                token_st: r.st,
                                dealloc: r.dealloc,
                            });
                            if self.token_loop == TokenLoopState::AwaitingFirstRepeat {
                                self.token_loop = TokenLoopState::Draining;
                            }
                        }
                        Message::Tile(_) => panic!("BufferNode: unexpected Tile on token_request"),
                    }
                    self.time.incr_cycles(1);
                    progressed = true;
                }
            }

            // 3) Fill one tile from data_input (never blocks on token_response; finalize queues internally).
            let dp2 = self.data_input.peek();
            if let PeekResult::Something(el) = &dp2 {
                match &el.data {
                    Message::Tile(_) => {
                        wait_until(&self.time, el.time);
                        let m = self.data_input.dequeue(&self.time).unwrap().data;
                        match m {
                            Message::Tile(t) => {
                                let emit = t.st >= self.buffer_rank;
                                self.current_chunk.push(t);
                                if emit {
                                    self.finalize_chunk();
                                }
                            }
                            Message::Ref(_) => panic!("BufferNode: unexpected Ref on data_input"),
                        }
                        self.time.incr_cycles(1);
                        progressed = true;
                    }
                    Message::Ref(_) => {
                        wait_until(&self.time, el.time);
                        self.data_input.dequeue(&self.time).unwrap();
                        panic!("BufferNode: unexpected Ref on data_input");
                    }
                }
            }

            // 4) Flush one pending Ref — only when the token loop is idle.
            //    At most one Ref in flight avoids the bounded-channel deadlock.
            if self.token_loop == TokenLoopState::Idle {
                if let Some(r) = self.pending_refs.pop_front() {
                    enqueue_now(&self.time, &self.token_response, Message::Ref(r));
                    self.token_loop = TokenLoopState::AwaitingFirstRepeat;
                    self.time.incr_cycles(1);
                    progressed = true;
                }
            }

            // 4b) Detect batch completion: drain finished + token_request drained → back to Idle.
            if self.token_loop == TokenLoopState::Draining
                && self.drain.is_none()
                && matches!(self.token_request.peek(), PeekResult::Nothing(_))
            {
                // token_request shows Nothing *after* we already processed at least one repeat.
                // Advance time once; if still Nothing, all repeats for this batch are consumed.
                // (On the next iteration we'll re-evaluate and either see Something or stay Nothing.)
                self.token_loop = TokenLoopState::Idle;
            }

            if progressed {
                continue;
            }

            // Nothing ready anywhere: advance time toward earliest proof.
            let mut proof = None;
            if let PeekResult::Nothing(t) = dp {
                proof = Some(t);
            }
            if let PeekResult::Nothing(t) = tp {
                proof = Some(match proof {
                    Some(u) => {
                        if u.time() <= t.time() {
                            u
                        } else {
                            t
                        }
                    }
                    None => t,
                });
            }
            if let Some(t) = proof {
                advance_on_nothing(&self.time, t);
            } else if matches!(dp, PeekResult::Closed) && matches!(tp, PeekResult::Closed) {
                return;
            } else {
                self.time.incr_cycles(1);
            }
        }
    }
}
