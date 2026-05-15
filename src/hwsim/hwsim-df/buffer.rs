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

use crate::hwsim::{
    graph::nodes::RetileConfig,
    hwsim_df::{
        data::{Message, Ref, TaggedTile},
        operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
    },
};

#[derive(Debug, Clone, Copy)]
struct DrainState {
    id: usize,
    token_st: u8,
    dealloc: bool,
}

/// In-flight expansion of one `Ref` into `token_ref_repeats` messages (same semantics as
/// `repeat_static::RepeatStatic` for `Message::Ref`).
#[derive(Debug, Clone)]
struct RefRepeatState {
    base: Ref,
    repeat_idx: u8,
}

#[context_macro]
pub struct BufferNode {
    buffer_rank: u8,
    data_input: Receiver<Message>,
    data_output: Sender<Message>,
    token_request: Receiver<Message>,
    token_response: Sender<Message>,
    /// When > 1, each `Ref` from `pending_refs` is emitted on `token_response` this many times
    /// with the same stop-token progression as `RepeatStatic` (PMU `self_loop_repeat`).
    token_ref_repeats: u8,
    ref_repeat: Option<RefRepeatState>,
    next_id: usize,
    current_chunk: Vec<TaggedTile>,
    buffers: HashMap<usize, Vec<TaggedTile>>,
    pending_drains: VecDeque<DrainState>,
    pending_refs: VecDeque<Ref>,
    /// Replay tiles / End tokens waiting to be sent on `data_output`.
    output_queue: VecDeque<Message>,

    // --- Accumulation mode state ---
    /// When set, tiles are accumulated (element-wise sum) across sub-pieces
    /// until the terminating tile's st >= accum_rank, then the sum is emitted
    /// with st decremented by 1 (removing one hierarchy level).
    accum_rank: Option<u8>,
    /// Running accumulator: tiles summed so far for the current accum group.
    accum_buf: Vec<TaggedTile>,
    /// Current write position within accum_buf (wraps at sub-piece boundaries).
    accum_pos: usize,

    // --- Retile mode state ---
    retile_config: Option<RetileConfig>,
    /// Per-row storage of ingested tiles (populated during retile ingest).
    row_chains: Vec<Vec<TaggedTile>>,
    /// Tiles being accumulated for the current row during retile ingest.
    retile_current_row: Vec<TaggedTile>,
    /// Whether the input stream carried an `End` message.
    retile_saw_end: bool,
    /// Index of the next tile-row in `row_chains` that still needs to be
    /// retile-emitted. Used by the streaming retile path so that completed
    /// `n_heads`-row blocks can be emitted as soon as we have rows beyond
    /// them (so we know they are not the final block).
    retile_emit_row_start: usize,
}

impl BufferNode {
    pub fn new(
        buffer_rank: u8,
        data_input: Receiver<Message>,
        data_output: Sender<Message>,
        token_request: Receiver<Message>,
        token_response: Sender<Message>,
        token_ref_repeats: u8,
        retile_config: Option<RetileConfig>,
        accum_rank: Option<u8>,
    ) -> Self {
        let token_ref_repeats = token_ref_repeats.max(1);
        let s = Self {
            buffer_rank,
            data_input,
            data_output,
            token_request,
            token_response,
            token_ref_repeats,
            ref_repeat: None,
            next_id: 0,
            current_chunk: Vec::new(),
            buffers: HashMap::new(),
            pending_drains: VecDeque::new(),
            pending_refs: VecDeque::new(),
            output_queue: VecDeque::new(),
            accum_rank,
            accum_buf: Vec::new(),
            accum_pos: 0,
            retile_config,
            row_chains: Vec::new(),
            retile_current_row: Vec::new(),
            retile_saw_end: false,
            retile_emit_row_start: 0,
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
            t_st: 0,
            stop: true,
            end: last.end,
            dealloc: true,
        });
    }

    // -----------------------------------------------------------------------
    // Accumulation mode
    // -----------------------------------------------------------------------

    /// Ingest one tile in accumulation mode.
    ///
    /// *Fill*:  the first sub-piece (tiles until `st >= accum_rank - 1`) is
    ///          stored verbatim in `accum_buf`.
    /// *RMW*:   subsequent sub-pieces are element-wise added into `accum_buf`
    ///          at the same positions (position wraps at sub-piece boundaries).
    /// *Drain*: when `st >= accum_rank`, the last tile is added, its `st` is
    ///          set to `st - 1` (removing one hierarchy level), and the
    ///          accumulated chunk is finalized through the normal buffer path.
    fn accum_ingest(&mut self, t: TaggedTile, ar: u8) {
        if self.accum_pos < self.accum_buf.len() {
            self.accum_buf[self.accum_pos].tile.data =
                self.accum_buf[self.accum_pos].tile.data.wrapping_add(t.tile.data);
        } else {
            self.accum_buf.push(t);
        }

        if t.st >= ar {
            // Drain: set the output st to (incoming_st - 1) and finalize.
            let last = self.accum_buf.last_mut().expect("accum_buf non-empty");
            last.st = t.st - 1;
            last.end = t.end;
            self.current_chunk = std::mem::take(&mut self.accum_buf);
            self.finalize_chunk();
            self.accum_pos = 0;
        } else if t.st >= ar.saturating_sub(1) {
            // Sub-piece boundary: wrap position back to 0 for the next piece.
            self.accum_pos = 0;
        } else {
            self.accum_pos += 1;
        }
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
                        if let Some(ar) = self.accum_rank {
                            self.accum_ingest(t, ar);
                        } else {
                            self.current_chunk.push(t);
                            if t.st >= self.buffer_rank {
                                self.finalize_chunk();
                            }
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

    fn ref_message_for_repeat(base: &Ref, repeat_idx: u8, num_repeats: u8) -> Message {
        let last = repeat_idx.saturating_add(1) >= num_repeats;
        let mut rr = base.clone();
        if last {
            rr.stop = true;
            rr.end = base.end;
            rr.st = base.st.saturating_add(1);
            rr.dealloc = base.dealloc;
        } else {
            rr.stop = false;
            rr.end = false;
            rr.dealloc = false;
            rr.st = 0;
        }
        Message::Ref(rr)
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
                    t_st: t.t_st,
                    end,
                }));
            }
            if d.dealloc {
                self.buffers.remove(&d.id);
            }
        }
    }

    // -----------------------------------------------------------------------
    // Retile mode
    // -----------------------------------------------------------------------

    /// Ingest one tile into per-row storage. When a row is complete (signalled
    /// by `st >= buffer_rank`), finalize it and push to `row_chains`.
    fn retile_ingest(&mut self, t: TaggedTile) {
        self.retile_current_row.push(t);
        if t.st >= self.buffer_rank {
            let row = std::mem::take(&mut self.retile_current_row);
            self.row_chains.push(row);
        }
    }

    /// Streaming retile-emit: push as many ready blocks as possible into
    /// `output_queue` without waiting for the full input to arrive. A block
    /// of `n_heads` rows is "ready" once we've ingested at least one row
    /// beyond it (so we know it isn't the final block). When `finalize` is
    /// `true`, also emit any remaining/partial trailing block, applying the
    /// `last_overall` st override on the very last tile.
    fn try_retile_emit_pending(&mut self, finalize: bool) {
        let cfg = match self.retile_config {
            Some(c) => c,
            None => return,
        };
        let n_heads = cfg.n_heads as usize;
        let burst = cfg.burst as usize;
        // Forward (gather, `inverse = false`) retile: 2 inner stop-token levels
        // are *added* by the position-based emit below. Scatter (`inverse =
        // true`): pass `orig.st` through with those 2 levels *stripped*, undoing
        // a prior gather.
        let is_inverse = cfg.inverse;

        loop {
            let total_rows = self.row_chains.len();
            let row_start = self.retile_emit_row_start;
            if row_start >= total_rows {
                break;
            }

            let block_size = (total_rows - row_start).min(n_heads);
            let have_full = block_size == n_heads;
            let have_more_after = row_start + block_size < total_rows;

            // Only emit if the block is full AND there are rows after it
            // (so we know it isn't the last), or if we're finalizing.
            if !((have_full && have_more_after) || finalize) {
                break;
            }

            let is_last_block = finalize && !have_more_after;
            let n_cols = self.row_chains[row_start].len();

            for col_start in (0..n_cols).step_by(burst) {
                let burst_in_block = (n_cols - col_start).min(burst);
                for head in 0..block_size {
                    let row = row_start + head;
                    for b in 0..burst_in_block {
                        let col = col_start + b;
                        let orig = self.row_chains[row][col];

                        let last_in_burst = b == burst - 1;
                        let last_in_tile =
                            head == n_heads - 1 && last_in_burst;
                        let last_in_tile_row =
                            last_in_tile && col_start + burst >= n_cols;

                        // Very last tile of the entire stream: only fires
                        // when we're finalizing the trailing block AND this
                        // tile is the last one within it.
                        let last_in_partial = head == block_size - 1
                            && b == burst_in_block - 1
                            && col_start + burst >= n_cols;
                        let last_overall = is_last_block && last_in_partial;

                        let st = if is_inverse {
                            // Strip the 2 inner stop-token levels that the
                            // forward retile added. The forward emits the inner
                            // "tile-end" level at `buffer_rank + 1` and the
                            // outer "tile-row-end"/`last_overall` levels at
                            // `buffer_rank + 2` / `orig.st + 2`. We undo that
                            // by subtracting 1 when `orig.st >= buffer_rank + 1`
                            // and an additional 1 when `orig.st >= buffer_rank + 3`
                            // (i.e. when the original token also carried a
                            // higher outer boundary that the forward shifted up).
                            let mut s = orig.st;
                            // println!("id: {}, orig.st: {}", self.id, orig.st);
                            // println!("block size: {}", block_size);
                            // println!("burst: {}", burst);
                            if (head+1) % block_size == 0 {
                                s = s.saturating_sub(3);
                                s = s.saturating_add(1);
                            } else {
                                s = s.saturating_sub(3);
                            }
                            println!("id: {}, s: {}", self.id, s);
                            s // orig.st.saturating_sub(3) + (head % block_size == 0 ? 1 : 0)
                            
                            // if orig.st >= self.buffer_rank + 1 {
                            //     s = s.saturating_sub(1);
                            // }
                            // if orig.st >= self.buffer_rank + 3 {
                            //     s = s.saturating_sub(1);
                            // }
                            // s
                        } else if last_overall {
                            orig.st + 2
                        } else if last_in_tile_row {
                            self.buffer_rank + 2
                        } else if last_in_tile {
                            self.buffer_rank + 1
                        } else if last_in_burst {
                            self.buffer_rank
                        } else {
                            0
                        };

                        let end = if is_inverse {
                            orig.end
                        } else {
                            last_overall && self.retile_saw_end
                        };

                        self.output_queue.push_back(Message::Tile(TaggedTile {
                            tile: orig.tile,
                            st,
                            t_st: orig.t_st,
                            end,
                        }));
                    }
                }
            }

            self.retile_emit_row_start += block_size;
        }
    }

    /// Main loop for retile mode: incrementally ingest and emit so that
    /// downstream consumers see retiled tiles as soon as enough rows have
    /// been buffered, rather than waiting for `data_input` to close.
    fn run_retile(&mut self) {
        loop {
            // ---- Phase 1: greedily ingest all available tiles ----
            loop {
                match self.data_input.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.data_input.dequeue(&self.time).unwrap().data;
                        match m {
                            Message::Tile(t) => self.retile_ingest(t),
                            Message::End => {
                                self.retile_saw_end = true;
                            }
                            Message::Ref(_) => {
                                panic!("BufferNode retile: unexpected Ref on data_input")
                            }
                        }
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(_) | PeekResult::Closed => break,
                }
            }

            let dp = self.data_input.peek();
            let dp_closed = matches!(dp, PeekResult::Closed);

            // On close, flush any partial row that didn't get a terminating
            // stop token. (Mirrors the original run_retile behaviour.)
            if dp_closed && !self.retile_current_row.is_empty() {
                let row = std::mem::take(&mut self.retile_current_row);
                self.row_chains.push(row);
            }

            // ---- Phase 2: emit any blocks that are now ready ----
            self.try_retile_emit_pending(dp_closed);

            // ---- Phase 3: send one output tile per iteration (may block) ----
            if let Some(msg) = self.output_queue.pop_front() {
                enqueue_now(&self.time, &self.data_output, msg);
                self.time.incr_cycles(1);
                continue;
            }

            // ---- Termination: input closed and everything emitted ----
            if dp_closed
                && self.retile_emit_row_start == self.row_chains.len()
                && self.output_queue.is_empty()
            {
                if self.retile_saw_end {
                    enqueue_now(&self.time, &self.data_output, Message::End);
                    self.time.incr_cycles(1);
                }
                return;
            }

            // ---- Idle: advance time toward earliest proof ----
            if let PeekResult::Nothing(t) = dp {
                advance_on_nothing(&self.time, t);
            } else if dp_closed {
                // Input closed but we still have pending row_chains we
                // can't emit yet (e.g., n_heads > total rows). Step a
                // single cycle to keep the loop alive; the next iteration
                // will emit via finalize and terminate.
                self.time.incr_cycles(1);
            } else {
                self.time.incr_cycles(1);
            }
        }
    }
}

impl Context for BufferNode {
    fn init(&mut self) {}

    fn run(&mut self) {
        if self.retile_config.is_some() {
            return self.run_retile();
        }
        loop {
            // ---- Phase 1: greedily accept all available inputs (never blocks) ----
            self.accept_all_inputs();

            // ---- Phase 2: turn pending drains into output tiles (local only) ----
            self.materialize_drains();

            // ---- Phase 3: send pending Ref(s) on token_response (may block; then re-accept) ----
            if let Some(st) = self.ref_repeat.as_ref() {
                let n = self.token_ref_repeats;
                let msg = Self::ref_message_for_repeat(&st.base, st.repeat_idx, n);
                enqueue_now(&self.time, &self.token_response, msg);
            }
            if let Some(st) = self.ref_repeat.as_mut() {
                let n = self.token_ref_repeats;
                st.repeat_idx = st.repeat_idx.saturating_add(1);
                if st.repeat_idx >= n {
                    self.ref_repeat = None;
                }
                self.time.incr_cycles(1);
                continue;
            }
            if let Some(r) = self.pending_refs.pop_front() {
                if self.token_ref_repeats <= 1 {
                    enqueue_now(&self.time, &self.token_response, Message::Ref(r));
                } else {
                    self.ref_repeat = Some(RefRepeatState {
                        base: r,
                        repeat_idx: 0,
                    });
                }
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
            let dp_closed = matches!(dp, PeekResult::Closed);
            let tp_closed = matches!(tp, PeekResult::Closed);
            // Self-loop friendliness: if data_input is closed and we have no
            // outstanding work, we can terminate without waiting on
            // token_request to close (it never closes when token_response is
            // wired back to it through the same channel).
            let internal_idle = self.current_chunk.is_empty()
                && self.accum_buf.is_empty()
                && self.buffers.is_empty()
                && self.pending_refs.is_empty()
                && self.pending_drains.is_empty()
                && self.output_queue.is_empty()
                && self.ref_repeat.is_none();
            if dp_closed && (tp_closed || internal_idle) {
                // Complete in-flight ref expansion
                while self.ref_repeat.is_some() {
                    let (msg, done) = {
                        let st = self.ref_repeat.as_ref().unwrap();
                        let n = self.token_ref_repeats;
                        let msg = Self::ref_message_for_repeat(&st.base, st.repeat_idx, n);
                        let next_idx = st.repeat_idx.saturating_add(1);
                        let done = next_idx >= n;
                        (msg, done)
                    };
                    enqueue_now(&self.time, &self.token_response, msg);
                    if done {
                        self.ref_repeat = None;
                    } else if let Some(st) = self.ref_repeat.as_mut() {
                        st.repeat_idx = st.repeat_idx.saturating_add(1);
                    }
                    self.time.incr_cycles(1);
                }
                // Flush remaining Refs.
                while let Some(r) = self.pending_refs.pop_front() {
                    let n = self.token_ref_repeats;
                    if n <= 1 {
                        enqueue_now(&self.time, &self.token_response, Message::Ref(r));
                    } else {
                        for repeat_idx in 0..n {
                            let msg = Self::ref_message_for_repeat(&r, repeat_idx, n);
                            enqueue_now(&self.time, &self.token_response, msg);
                        }
                    }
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

#[cfg(test)]
mod tests {
    use super::*;
    use dam::simulation::{ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;
    use crate::hwsim::hwsim_df::data::Tile;

    fn tile_msg(val: u128, st: u8, t_st: u8, end: bool) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data: val },
            st,
            t_st,
            end,
        })
    }

    #[dam::dam_macros::context_macro]
    struct Collector {
        input: Receiver<Message>,
        collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
    }

    impl Collector {
        fn new(
            input: Receiver<Message>,
            collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
        ) -> Self {
            let s = Self {
                input,
                collected,
                context_info: ContextInfo::default(),
            };
            s.input.attach_receiver(&s);
            s
        }
    }

    impl dam::context::Context for Collector {
        fn init(&mut self) {}
        fn run(&mut self) {
            loop {
                match self.input.dequeue(&self.time) {
                    Ok(el) => {
                        self.collected.lock().unwrap().push(el.data);
                        self.time.incr_cycles(1);
                    }
                    Err(_) => return,
                }
            }
        }
    }

    fn dead_sender(pb: &mut ProgramBuilder, s: Sender<Message>) {
        pb.add_child(GeneratorContext::new(
            || Box::new(std::iter::empty::<Message>()),
            s,
        ));
    }

    fn dead_receiver(pb: &mut ProgramBuilder, r: Receiver<Message>) {
        let sink = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r, sink));
    }

    fn extract_tiles(results: &[Message]) -> Vec<u128> {
        results
            .iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some(t.tile.data),
                _ => None,
            })
            .collect()
    }

    fn extract_tiles_with_st(results: &[Message]) -> Vec<(u128, u8)> {
        results
            .iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some((t.tile.data, t.st)),
                _ => None,
            })
            .collect()
    }

    /// Feed a 4x4 matrix as row-major 1x1 tiles, retile to 2x2.
    /// Input rows (buffer_rank=1, st=1 at row end):
    ///   row0: 0,1,2,3  row1: 4,5,6,7  row2: 8,9,10,11  row3: 12,13,14,15
    /// Expected output (2 heads, burst 2):
    ///   tile(0,0): 0,1,4,5  tile(0,1): 2,3,6,7
    ///   tile(1,0): 8,9,12,13  tile(1,1): 10,11,14,15
    #[test]
    fn retile_1x1_to_2x2() {
        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok_req, r_tok_req) = pb.unbounded::<Message>();
        let (s_tok_rsp, r_tok_rsp) = pb.unbounded::<Message>();

        let mut input_msgs: Vec<Message> = Vec::new();
        for row in 0..4u128 {
            for col in 0..4u128 {
                let val = row * 4 + col;
                let st = if col == 3 { 1 } else { 0 };
                let end = row == 3 && col == 3;
                input_msgs.push(tile_msg(val, st, 0, end));
            }
        }

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_data,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));

        dead_sender(&mut pb, s_tok_req);
        dead_receiver(&mut pb, r_tok_rsp);

        pb.add_child(BufferNode::new(
            1,
            r_data,
            s_out,
            r_tok_req,
            s_tok_rsp,
            1,
            Some(RetileConfig {
                n_heads: 2,
                burst: 2,
                source_tile: 1,
                target_tile: 2,
                inverse: false,
            }),
            None,
        ));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        let got = extract_tiles(&res);

        // tile(0,0): rows 0,1 cols 0,1 → 0,1,4,5
        // tile(0,1): rows 0,1 cols 2,3 → 2,3,6,7
        // tile(1,0): rows 2,3 cols 0,1 → 8,9,12,13
        // tile(1,1): rows 2,3 cols 2,3 → 10,11,14,15
        assert_eq!(got, vec![0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15]);
    }

    /// Feed a 4x4 matrix as row-major 1x1 tiles, retile to 4x4 (single tile).
    #[test]
    fn retile_1x1_to_4x4() {
        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok_req, r_tok_req) = pb.unbounded::<Message>();
        let (s_tok_rsp, r_tok_rsp) = pb.unbounded::<Message>();

        let mut input_msgs: Vec<Message> = Vec::new();
        for row in 0..4u128 {
            for col in 0..4u128 {
                let val = row * 4 + col;
                let st = if col == 3 { 1 } else { 0 };
                let end = row == 3 && col == 3;
                input_msgs.push(tile_msg(val, st, 0, end));
            }
        }

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_data,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));
        dead_sender(&mut pb, s_tok_req);
        dead_receiver(&mut pb, r_tok_rsp);

        pb.add_child(BufferNode::new(
            1,
            r_data,
            s_out,
            r_tok_req,
            s_tok_rsp,
            1,
            Some(RetileConfig {
                n_heads: 4,
                burst: 4,
                source_tile: 1,
                target_tile: 4,
                inverse: false,
            }),
            None,
        ));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        let got = extract_tiles(&res);

        // 4 heads × 4 burst = entire matrix row-interleaved:
        // head0(row0): 0,1,2,3  head1(row1): 4,5,6,7
        // head2(row2): 8,9,10,11  head3(row3): 12,13,14,15
        assert_eq!(got, (0..16).collect::<Vec<u128>>());
    }

    /// Simulate an address-reader streaming a [64, 64] matrix row-by-row,
    /// then retile into 4×4 tiles.
    ///
    /// Input: 64 rows × 64 cols = 4096 elements, row-major, st=1 at each row end.
    /// Output shape: [16, 16, 4, 4] — 16 tile-rows × 16 tile-cols, each 4×4.
    ///
    /// The retile unit reads 4 rows simultaneously (n_heads=4) and 4 elements
    /// per head (burst=4). For tile-row `tr` and tile-col `tc`, the output tile
    /// contains elements `matrix[tr*4+h][tc*4+b]` for h in 0..4, b in 0..4.
    #[test]
    fn retile_64x64_to_tile4() {
        const N: usize = 64;
        const T: usize = 4;
        const TILES_PER_DIM: usize = N / T; // 16

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok_req, r_tok_req) = pb.unbounded::<Message>();
        let (s_tok_rsp, r_tok_rsp) = pb.unbounded::<Message>();

        let mut input_msgs: Vec<Message> = Vec::new();
        for row in 0..N {
            for col in 0..N {
                let val = (row * N + col) as u128;
                let st = if col == N - 1 { 1 } else { 0 };
                let end = row == N - 1 && col == N - 1;
                input_msgs.push(tile_msg(val, st, 0, end));
            }
        }
        assert_eq!(input_msgs.len(), N * N);

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_data,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));
        dead_sender(&mut pb, s_tok_req);
        dead_receiver(&mut pb, r_tok_rsp);

        pb.add_child(BufferNode::new(
            1, // buffer_rank: st >= 1 means end-of-row
            r_data,
            s_out,
            r_tok_req,
            s_tok_rsp,
            1,
            Some(RetileConfig {
                n_heads: T as u8,
                burst: T as u8,
                source_tile: 1,
                target_tile: T as u8,
                inverse: false,
            }),
            None,
        ));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        let got = extract_tiles(&res);

        assert_eq!(got.len(), N * N, "total element count must be preserved");

        // Build the expected output: iterate tile-rows, tile-cols, then
        // within each tile iterate heads (sub-rows) then burst (sub-cols).
        let mut expected = Vec::with_capacity(N * N);
        for tr in 0..TILES_PER_DIM {
            for tc in 0..TILES_PER_DIM {
                for h in 0..T {
                    for b in 0..T {
                        let row = tr * T + h;
                        let col = tc * T + b;
                        expected.push((row * N + col) as u128);
                    }
                }
            }
        }

        assert_eq!(got, expected, "retiled [64,64] → [16,16,4,4] mismatch");
    }

    /// Round-trip: [64,64] → retile to [16,16,4,4] → retile back to [64,64].
    ///
    /// Two chained BufferNodes in one DAM simulation:
    ///   Generator(row-major) → Retile(gather 1x1→4x4) → Retile(scatter 4x4→1x1) → Collector
    ///
    /// The scatter step uses n_heads=16 (one head per tile in a tile-row)
    /// and burst=4 (sub-row width), which reconstructs full 64-element rows
    /// from the 16-element tiles.
    #[test]
    fn retile_64x64_roundtrip() {
        const N: usize = 64;
        const T: usize = 4;
        const TILES_PER_DIM: usize = N / T; // 16

        let mut pb = ProgramBuilder::default();

        // Generator → buf1 (gather 1x1→4x4) → buf2 (scatter 4x4→1x1) → Collector
        let (s_in, r_in) = pb.unbounded::<Message>();
        let (s_mid, r_mid) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();

        // Dead token channels for both buffers (unused in retile mode)
        let (s_tok1_req, r_tok1_req) = pb.unbounded::<Message>();
        let (s_tok1_rsp, r_tok1_rsp) = pb.unbounded::<Message>();
        let (s_tok2_req, r_tok2_req) = pb.unbounded::<Message>();
        let (s_tok2_rsp, r_tok2_rsp) = pb.unbounded::<Message>();

        // Input: 64×64 row-major, st=1 at row end
        let mut input_msgs: Vec<Message> = Vec::new();
        for row in 0..N {
            for col in 0..N {
                let val = (row * N + col) as u128;
                let st = if col == N - 1 { 1 } else { 0 };
                let end = row == N - 1 && col == N - 1;
                input_msgs.push(tile_msg(val, st, 0, end));
            }
        }

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_in,
        ));

        // Buffer 1: gather 1x1 → 4x4
        // buffer_rank=1 → st≥1 delimits input rows (64 elements each)
        // n_heads=4, burst=4 → read 4 rows × 4 cols = 16-element tiles
        pb.add_child(BufferNode::new(
            1,
            r_in,
            s_mid,
            r_tok1_req,
            s_tok1_rsp,
            1,
            Some(RetileConfig {
                n_heads: T as u8,
                burst: T as u8,
                source_tile: 1,
                target_tile: T as u8,
                inverse: false,
            }),
            None,
        ));
        dead_sender(&mut pb, s_tok1_req);
        dead_receiver(&mut pb, r_tok1_rsp);

        // Buffer 2: scatter 4x4 → 1x1
        // buffer_rank=2 → st≥2 delimits tiles (16 elements each) from buf1
        // (gather output uses st=1 for burst-end, st=2 for tile-end)
        // n_heads=16 (one per tile in a tile-row), burst=4 (sub-row width)
        // Reading burst=4 from each of 16 heads reconstructs one full 64-col row.
        pb.add_child(BufferNode::new(
            2,
            r_mid,
            s_out,
            r_tok2_req,
            s_tok2_rsp,
            1,
            Some(RetileConfig {
                n_heads: TILES_PER_DIM as u8,
                burst: T as u8,
                source_tile: T as u8,
                target_tile: 1,
                inverse: false,
            }),
            None,
        ));
        dead_sender(&mut pb, s_tok2_req);
        dead_receiver(&mut pb, r_tok2_rsp);

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        let got = extract_tiles(&res);

        // After round-trip we should recover the original row-major order
        let expected: Vec<u128> = (0..(N * N) as u128).collect();
        assert_eq!(got.len(), expected.len(), "element count mismatch");
        assert_eq!(got, expected, "round-trip [64,64] → [16,16,4,4] → [64,64] failed");
    }

    /// Retile an 8×8 stream of hw-tiles (already at hw granularity) into
    /// 2×2 blocks of 4 tiles each, matching a 2×2 systolic array window.
    ///
    /// Input: 8 "rows" of 8 tiles = 64 tiles, st=1 at each row end.
    /// RetileConfig { n_heads: 2, burst: 2, ... } groups them into
    /// 4×4 = 16 blocks, each containing 2 head-rows × 2 burst-cols = 4 tiles.
    /// Within each block the order is row-major (head outer, burst inner).
    #[test]
    fn retile_8x8_into_2x2_blocks() {
        const ROWS: usize = 8;
        const COLS: usize = 8;
        const N_HEADS: usize = 2;
        const BURST: usize = 2;
        const BLOCK_ROWS: usize = ROWS / N_HEADS; // 4
        const BLOCK_COLS: usize = COLS / BURST;    // 4

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok_req, r_tok_req) = pb.unbounded::<Message>();
        let (s_tok_rsp, r_tok_rsp) = pb.unbounded::<Message>();

        let mut input_msgs: Vec<Message> = Vec::new();
        for row in 0..ROWS {
            for col in 0..COLS {
                let val = (row * COLS + col) as u128;
                let st = if col == COLS - 1 { 1 } else { 0 };
                let end = row == ROWS - 1 && col == COLS - 1;
                let st = if end { st + 2 } else { st };
                input_msgs.push(tile_msg(val, st, 1, end));
            }
        }
        for input in input_msgs.iter() {
            println!("Input: {:?}", input);
        }

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_data,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));
        dead_sender(&mut pb, s_tok_req);
        dead_receiver(&mut pb, r_tok_rsp);

        pb.add_child(BufferNode::new(
            1,
            r_data,
            s_out,
            r_tok_req,
            s_tok_rsp,
            1,
            Some(RetileConfig {
                n_heads: N_HEADS as u8,
                burst: BURST as u8,
                source_tile: 1,
                target_tile: N_HEADS as u8,
                inverse: false,
            }),
            None,
        ));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        for item in res.iter() {
            println!("Item: {:?}", item);
        }
        let got = extract_tiles(&res);

        assert_eq!(got.len(), ROWS * COLS, "total tile count must be preserved");

        // Expected: iterate block-rows (br), block-cols (bc), then within
        // each block iterate heads (h) then burst (b), row-major.
        let mut expected = Vec::with_capacity(ROWS * COLS);
        for br in 0..BLOCK_ROWS {
            for bc in 0..BLOCK_COLS {
                for h in 0..N_HEADS {
                    for b in 0..BURST {
                        let row = br * N_HEADS + h;
                        let col = bc * BURST + b;
                        expected.push((row * COLS + col) as u128);
                    }
                }
            }
        }

        assert_eq!(got, expected, "retiled 8×8 → 2×2 block grouping mismatch");
    }

    /// Feed an [8, 4] grid of hw-tiles row-major, retile to [4, 2, 2, 2].
    ///
    /// Input: 8 rows × 4 cols = 32 tiles, st=1 at row ends, st=3 at stream end.
    /// RetileConfig { n_heads: 2, burst: 2 } groups them into
    /// 4 block-rows × 2 block-cols, each block 2×2 (head-major within block).
    ///
    /// Output stop tokens (retile adds 2 inner levels):
    ///   st=1: end of burst, st=2: end of tile, st=3: end of tile-row,
    ///   last element: orig.st + 2 (= 3 + 2 = 5).
    #[test]
    fn retile_8x4_to_4_2_2_2() {
        const ROWS: usize = 8;
        const COLS: usize = 4;
        const N_HEADS: usize = 2;
        const BURST: usize = 2;
        const BLOCK_ROWS: usize = ROWS / N_HEADS; // 4
        const BLOCK_COLS: usize = COLS / BURST; // 2

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok_req, r_tok_req) = pb.unbounded::<Message>();
        let (s_tok_rsp, r_tok_rsp) = pb.unbounded::<Message>();

        let mut input_msgs: Vec<Message> = Vec::new();
        for row in 0..ROWS {
            for col in 0..COLS {
                let val = (row * COLS + col) as u128;
                let end = row == ROWS - 1 && col == COLS - 1;
                let st: u8 = if end {
                    3
                } else if col == COLS - 1 {
                    1
                } else {
                    0
                };
                input_msgs.push(tile_msg(val, st, 0, end));
            }
        }

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_data,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));
        dead_sender(&mut pb, s_tok_req);
        dead_receiver(&mut pb, r_tok_rsp);

        pb.add_child(BufferNode::new(
            1,
            r_data,
            s_out,
            r_tok_req,
            s_tok_rsp,
            1,
            Some(RetileConfig {
                n_heads: N_HEADS as u8,
                burst: BURST as u8,
                source_tile: 1,
                target_tile: N_HEADS as u8,
                inverse: false,
            }),
            None,
        ));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);

        assert_eq!(got.len(), ROWS * COLS, "total tile count must be preserved");

        // Expected data: [4, 2, 2, 2] layout — block-rows, block-cols,
        // then within each 2×2 block: heads (rows) then burst (cols).
        //
        // Expected st per 2×2 block: [0, 1, 0, X] where X depends on
        // position — 2 for mid-row tiles, 3 for tile-row-end tiles,
        // and orig.st+2 for the very last element.
        #[rustfmt::skip]
        let expected: Vec<(u128, u8)> = vec![
            // block(0,0)       block(0,1)
            (0,0),(1,1),(4,0),(5,2),  (2,0),(3,1),(6,0),(7,3),
            // block(1,0)       block(1,1)
            (8,0),(9,1),(12,0),(13,2),  (10,0),(11,1),(14,0),(15,3),
            // block(2,0)       block(2,1)
            (16,0),(17,1),(20,0),(21,2),  (18,0),(19,1),(22,0),(23,3),
            // block(3,0)       block(3,1)                   last: 3+2=5
            (24,0),(25,1),(28,0),(29,2),  (26,0),(27,1),(30,0),(31,5),
        ];

        assert_eq!(got, expected, "retiled [8,4] → [4,2,2,2] (data,st) mismatch");
    }

    /// Rank-8 input stream of shape `[1,1,1,4,2,8,2,2]` (256 elements,
    /// PyTorch row-major: rightmost dim fastest), processed by a Bufferize
    /// node with `buffer_rank = 1` and a retile config
    /// `{n_heads: 2, burst: 2, source_tile: 2, target_tile: 1}`.
    ///
    /// The token channels are wired in a self-loop (`token_response` →
    /// `token_request`) to mirror the production "self_loop" PMU wiring.
    /// Retile mode does not consume or produce on those channels, so the
    /// loop stays empty for the entire run.
    ///
    /// # What happens
    ///
    /// * `buffer_rank = 1` → the buffer cuts a new "row" on every `st >= 1`
    ///   tile. With the innermost dim of size 2, every pair of consecutive
    ///   elements forms one row, giving `128` rows of `2` columns each.
    /// * `RetileConfig { n_heads: 2, burst: 2, ... }` → the retiler reads 2
    ///   rows simultaneously (n_heads=2) and 2 columns per head (burst=2),
    ///   producing one output tile per `2 × 2 = 4` source elements. With 128
    ///   rows and 2 columns we get `64` output tiles of `4` elements.
    /// * Because the gather just pairs adjacent rows in stream order, the
    ///   data values pass through untouched: `0,1,2,3, 4,5,6,7, …`.
    /// * Stop tokens are rewritten by `retile_emit`:
    ///     - position 0 in each output tile (head=0, b=0): `st = 0`
    ///     - position 1 (head=0, b=1, end of burst): `st = buffer_rank = 1`
    ///     - position 2 (head=1, b=0): `st = 0`
    ///     - position 3 (head=1, b=1, end of tile *and* end of tile-row,
    ///       since `n_cols = burst = 2`): `st = buffer_rank + 2 = 3`
    ///     - the very last element of the stream uses
    ///       `st = orig.st + 2`. With the rank-8 carry running all the way
    ///       up the singleton dims, `orig.st = 8`, so the last output
    ///       element gets `st = 10`.
    #[test]
    fn retile_rank8_stream_self_loop_tokens() {
        const SHAPE: [u32; 8] = [1, 1, 1, 4, 2, 8, 2, 2];
        let total: u32 = SHAPE.iter().product();
        assert_eq!(total, 256);

        // Mirrors `address_readers::stop_of` (PyTorch order: dim N-1 fastest).
        fn stop_of(idx: &[u32; 8], shape: &[u32; 8]) -> u8 {
            let mut st: u8 = 0;
            let mut carry = true;
            let mut seen: u8 = 0;
            for d in (0..8).rev() {
                seen += 1;
                let end_d = idx[d] + 1 == shape[d];
                if carry && end_d {
                    st = seen;
                }
                carry &= end_d;
            }
            st
        }

        fn bump(idx: &mut [u32; 8], shape: &[u32; 8]) {
            for d in (0..8).rev() {
                if idx[d] + 1 < shape[d] {
                    idx[d] += 1;
                    return;
                }
                idx[d] = 0;
            }
        }

        let mut input_msgs: Vec<Message> = Vec::with_capacity(total as usize);
        let mut idx = [0u32; 8];
        for i in 0..total {
            let st = stop_of(&idx, &SHAPE);
            let end = i + 1 == total;
            input_msgs.push(tile_msg(i as u128, st, 0, end));
            bump(&mut idx, &SHAPE);
        }
        // Sanity: last input element hit the full carry up the singleton dims.
        assert!(matches!(input_msgs.last(), Some(Message::Tile(t)) if t.st == 8 && t.end));

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        // Self-loop: same channel acts as both token_response (sender side)
        // and token_request (receiver side) for the buffer.
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_data,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));

        pb.add_child(BufferNode::new(
            1, // buffer_rank
            r_data,
            s_out,
            r_tok, // token_request: receives from the self-loop
            s_tok, // token_response: feeds the self-loop
            1,
            Some(RetileConfig {
                n_heads: 2,
                burst: 2,
                source_tile: 2,
                target_tile: 1,
                inverse: false,
            }),
            None,
        ));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);

        // 64 tiles × 4 elements; identity values; st pattern [0,1,0,3]
        // per tile, with the very last element bumped to orig.st + 2 = 10.
        let mut expected: Vec<(u128, u8)> = Vec::with_capacity(256);
        for tile in 0..64u128 {
            let base = tile * 4;
            expected.push((base, 0));
            expected.push((base + 1, 1));
            expected.push((base + 2, 0));
            let st_last = if tile == 63 { 10 } else { 3 };
            expected.push((base + 3, st_last));
        }

        assert_eq!(got.len(), 256, "tile count must be preserved");
        assert_eq!(
            got, expected,
            "rank-8 retile [1,1,1,4,2,8,2,2] with n_heads=2 burst=2 mismatch"
        );
    }

    /// Accumulate along the rank-3 dimension (size 3) of a [2, 3, 2, 2] input.
    ///
    /// Input:  2×3×2×2 = 24 tiles, data = flat index 0..23
    /// Output: 2×2×2 = 8 tiles (the size-3 dim at rank 3 is summed away)
    ///
    /// buffer_rank = 2  →  chunks of 2×2 = 4 tiles
    /// accum_rank  = 3  →  sub-piece boundary at st ≥ 2, drain at st ≥ 3
    ///
    /// Sub-piece size = 2×2 = 4 tiles.  Each accum group has 3 sub-pieces
    /// (summed element-wise).  2 groups total (outer dim = 2).
    ///
    /// Group 0:  sub-pieces [0..3], [4..7], [8..11]
    ///   accumulated[0] = 0+4+8 = 12,  [1] = 1+5+9 = 15,
    ///   [2] = 2+6+10 = 18,  [3] = 3+7+11 = 21
    ///   last tile st = 3-1 = 2  (drain at st=3, output st=2)
    ///
    /// Group 1:  sub-pieces [12..15], [16..19], [20..23]
    ///   accumulated[0] = 12+16+20 = 48,  [1] = 13+17+21 = 51,
    ///   [2] = 14+18+22 = 54,  [3] = 15+19+23 = 57
    ///   last tile st = 4-1 = 3  (drain at st=4, output st=3)
    #[test]
    fn accum_rank3_shape_2_3_2_2() {
        const SHAPE: [u32; 4] = [2, 3, 2, 2];
        let total: u32 = SHAPE.iter().product();
        assert_eq!(total, 24);

        fn stop_of(idx: &[u32; 4], shape: &[u32; 4]) -> u8 {
            let mut st: u8 = 0;
            let mut carry = true;
            let mut seen: u8 = 0;
            for d in (0..4).rev() {
                seen += 1;
                let end_d = idx[d] + 1 == shape[d];
                if carry && end_d {
                    st = seen;
                }
                carry &= end_d;
            }
            st
        }

        fn bump(idx: &mut [u32; 4], shape: &[u32; 4]) {
            for d in (0..4).rev() {
                if idx[d] + 1 < shape[d] {
                    idx[d] += 1;
                    return;
                }
                idx[d] = 0;
            }
        }

        let mut input_msgs: Vec<Message> = Vec::with_capacity(total as usize);
        let mut idx = [0u32; 4];
        for i in 0..total {
            let st = stop_of(&idx, &SHAPE);
            let end = i + 1 == total;
            input_msgs.push(tile_msg(i as u128, st, 0, end));
            bump(&mut idx, &SHAPE);
        }

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(input_msgs.into_iter()),
            s_data,
        ));

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));

        pb.add_child(BufferNode::new(
            2,           // buffer_rank
            r_data,
            s_out,
            r_tok,       // self-loop token_request
            s_tok,       // self-loop token_response
            1,
            None,        // no retile
            Some(3),     // accum_rank = 3
        ));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);

        // Group 0: accumulated sub-pieces [0..3]+[4..7]+[8..11]
        // Group 1: accumulated sub-pieces [12..15]+[16..19]+[20..23]
        #[rustfmt::skip]
        let expected: Vec<(u128, u8)> = vec![
            // Group 0: last tile drain_st = 3-1 = 2
            (12, 0), (15, 1), (18, 0), (21, 2),
            // Group 1: last tile drain_st = 4-1 = 3
            (48, 0), (51, 1), (54, 0), (57, 3),
        ];

        assert_eq!(got.len(), 8, "output should be 2×2×2 = 8 tiles");
        assert_eq!(got, expected, "accum_rank=3 on [2,3,2,2] mismatch");
    }
}
