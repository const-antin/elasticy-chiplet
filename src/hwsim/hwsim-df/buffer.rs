//! Minimal PMU-style buffer: chunk tiles until stop token (`st >= buffer_rank`),
//! emit `Ref` on `token_response`, replay on matching `token_request` with rank adjust.
//!
//! Multiple Refs may be in flight on the token loop simultaneously. Incoming
//! token requests that arrive while a drain is already in progress are queued
//! in `pending_drains` and serviced in FIFO order.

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
    pending_drains: VecDeque<DrainState>,
    pending_refs: VecDeque<Ref>,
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
            pending_drains: VecDeque::new(),
            pending_refs: VecDeque::new(),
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
                        let st_out = if last_tile && dealloc {
                            self.buffer_rank.saturating_add(token_st)
                        } else if last_tile {
                            self.buffer_rank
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
                                end: end,
                            }),
                        );
                        let new_idx = idx + 1;
                        if new_idx >= vec.len() {
                            self.drain = None;
                            if dealloc {
                                self.buffers.remove(&id);
                            }
                            // Promote next queued drain immediately.
                            if let Some(next) = self.pending_drains.pop_front() {
                                self.drain = Some(next);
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

            // 2) Accept token_request: start drain immediately if idle, otherwise queue.
            {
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
                            let new_drain = DrainState {
                                id: r.id,
                                idx: 0,
                                token_st: r.st,
                                dealloc: r.dealloc,
                            };
                            if self.drain.is_none() {
                                self.drain = Some(new_drain);
                            } else {
                                self.pending_drains.push_back(new_drain);
                            }
                        }
                        Message::Tile(_) | Message::End => {
                            panic!("BufferNode: unexpected Tile/End on token_request")
                        }
                    }
                    self.time.incr_cycles(1);
                    progressed = true;
                }
            }

            // 3) Fill one tile from data_input.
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
                            _ => panic!("BufferNode: unexpected non-Tile on data_input"),
                        }
                        self.time.incr_cycles(1);
                        progressed = true;
                    }
                    Message::End => {
                        // Pass End tokens through directly on data_output.
                        wait_until(&self.time, el.time);
                        self.data_input.dequeue(&self.time).unwrap();
                        enqueue_now(&self.time, &self.data_output, Message::End);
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

            // 4) Flush pending Refs on token_response (send all that are ready).
            if let Some(r) = self.pending_refs.pop_front() {
                enqueue_now(&self.time, &self.token_response, Message::Ref(r));
                self.time.incr_cycles(1);
                progressed = true;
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
