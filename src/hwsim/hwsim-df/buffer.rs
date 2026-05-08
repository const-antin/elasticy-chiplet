//! Minimal PMU-style buffer: chunk tiles until stop token (`st >= buffer_rank`),
//! emit `Ref` on `token_response`, replay on matching `token_request` with rank adjust.
//!
//! **Non-blocking input guarantee:** fills from `data_input` and token accepts
//! from `token_request` are *always* drained greedily before any potentially
//! blocking send on `data_output` / `token_response`. Replay tiles and Refs
//! are queued internally so a stalled downstream never prevents the buffer
//! from absorbing new data.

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
    pending_drains: VecDeque<DrainState>,
    pending_refs: VecDeque<Ref>,
    /// Replay tiles / End tokens waiting to be sent on `data_output`.
    output_queue: VecDeque<Message>,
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
            pending_drains: VecDeque::new(),
            pending_refs: VecDeque::new(),
            output_queue: VecDeque::new(),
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

    /// Greedily accept every available message on `data_input` and
    /// `token_request` without touching any sender (so this never blocks).
    fn accept_all_inputs(&mut self) -> bool {
        let mut any = false;
        loop {
            let mut progressed = false;

            if let PeekResult::Something(el) = self.data_input.peek() {
                wait_until(&self.time, el.time);
                let m = self.data_input.dequeue(&self.time).unwrap().data;
                match m {
                    Message::Tile(t) => {
                        self.current_chunk.push(t);
                        if t.st >= self.buffer_rank {
                            self.finalize_chunk();
                        }
                    }
                    Message::End => {
                        self.output_queue.push_back(Message::End);
                    }
                    Message::Ref(_) => panic!("BufferNode: unexpected Ref on data_input"),
                }
                self.time.incr_cycles(1);
                progressed = true;
            }

            if let PeekResult::Something(el) = self.token_request.peek() {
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
                        self.pending_drains.push_back(DrainState {
                            id: r.id,
                            token_st: r.st,
                            dealloc: r.dealloc,
                        });
                    }
                    Message::Tile(_) | Message::End => {
                        panic!("BufferNode: unexpected Tile/End on token_request")
                    }
                }
                self.time.incr_cycles(1);
                progressed = true;
            }

            if !progressed {
                break;
            }
            any = true;
        }
        any
    }

    /// Expand every pending drain into concrete replay tiles in `output_queue`.
    fn materialize_drains(&mut self) {
        while let Some(d) = self.pending_drains.pop_front() {
            let vec = self.buffers.get(&d.id).unwrap_or_else(|| {
                panic!("BufferNode: drain id {} not in buffers", d.id)
            });
            let len = vec.len();
            for idx in 0..len {
                let t = vec[idx];
                let last_tile = idx == len - 1;
                let st_out = if last_tile && d.dealloc {
                    self.buffer_rank.saturating_add(d.token_st)
                } else if last_tile {
                    self.buffer_rank
                } else {
                    t.st
                };
                let end = t.end && last_tile && d.dealloc;
                self.output_queue.push_back(Message::Tile(TaggedTile {
                    tile: t.tile,
                    st: st_out,
                    end,
                }));
            }
            if d.dealloc {
                self.buffers.remove(&d.id);
            }
        }
    }
}

impl Context for BufferNode {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            // ---- Phase 1: greedily accept all available inputs (never blocks) ----
            self.accept_all_inputs();

            // ---- Phase 2: turn pending drains into output tiles (local only) ----
            self.materialize_drains();

            // ---- Phase 3: send one pending Ref (may block; then re-accept) ----
            if let Some(r) = self.pending_refs.pop_front() {
                enqueue_now(&self.time, &self.token_response, Message::Ref(r));
                self.time.incr_cycles(1);
                continue;
            }

            // ---- Phase 4: send one output tile (may block; then re-accept) ----
            if let Some(msg) = self.output_queue.pop_front() {
                enqueue_now(&self.time, &self.data_output, msg);
                self.time.incr_cycles(1);
                continue;
            }

            // ---- Termination ----
            let dp = self.data_input.peek();
            let tp = self.token_request.peek();
            if matches!(dp, PeekResult::Closed) && matches!(tp, PeekResult::Closed) {
                // Flush remaining Refs.
                while let Some(r) = self.pending_refs.pop_front() {
                    enqueue_now(&self.time, &self.token_response, Message::Ref(r));
                    self.time.incr_cycles(1);
                }
                // Flush remaining output.
                while let Some(msg) = self.output_queue.pop_front() {
                    enqueue_now(&self.time, &self.data_output, msg);
                    self.time.incr_cycles(1);
                }
                if !self.current_chunk.is_empty() {
                    panic!("BufferNode: data_input closed with partial chunk");
                }
                if !self.buffers.is_empty() {
                    panic!(
                        "BufferNode: channels closed with {} unreplayed buffer(s)",
                        self.buffers.len()
                    );
                }
                return;
            }

            // ---- Idle: advance time toward earliest proof ----
            let mut proof = None;
            if let PeekResult::Nothing(t) = dp {
                proof = Some(t);
            }
            if let PeekResult::Nothing(t) = tp {
                proof = Some(match proof {
                    Some(u) => if u.time() <= t.time() { u } else { t },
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
