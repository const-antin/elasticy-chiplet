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

    // --- Retile mode state ---
    retile_config: Option<RetileConfig>,
    /// Per-row storage of ingested tiles (populated during retile ingest).
    row_chains: Vec<Vec<TaggedTile>>,
    /// Tiles being accumulated for the current row during retile ingest.
    retile_current_row: Vec<TaggedTile>,
    /// Whether the input stream carried an `End` message.
    retile_saw_end: bool,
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
            retile_config,
            row_chains: Vec::new(),
            retile_current_row: Vec::new(),
            retile_saw_end: false,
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

    /// After all rows have been ingested, reorder tiles according to the retile
    /// config and populate `output_queue` with the retiled stream.
    fn retile_emit(&mut self) {
        let cfg = self.retile_config.expect("retile_emit without config");
        let n_heads = cfg.n_heads as usize;
        let burst = cfg.burst as usize;
        let n_rows = self.row_chains.len();
        if n_rows == 0 {
            return;
        }
        let n_cols = self.row_chains[0].len();

        let total_tiles = n_rows * n_cols;
        let mut emitted = 0usize;

        for tile_row_start in (0..n_rows).step_by(n_heads) {
            for col_start in (0..n_cols).step_by(burst) {
                for head in 0..n_heads {
                    let row = tile_row_start + head;
                    if row >= n_rows {
                        break;
                    }
                    for b in 0..burst {
                        let col = col_start + b;
                        if col >= n_cols {
                            break;
                        }
                        emitted += 1;
                        let orig = self.row_chains[row][col];
                        let last_in_tile =
                            head == n_heads - 1 && b == burst - 1;
                        let last_in_tile_row =
                            last_in_tile && col_start + burst >= n_cols;
                        let last_overall = emitted == total_tiles;

                        let st = if last_overall {
                            self.buffer_rank.saturating_add(1)
                        } else if last_in_tile_row {
                            self.buffer_rank.saturating_add(1)
                        } else if last_in_tile {
                            self.buffer_rank
                        } else {
                            0
                        };

                        self.output_queue.push_back(Message::Tile(TaggedTile {
                            tile: orig.tile,
                            st,
                            t_st: 0,
                            end: last_overall && self.retile_saw_end,
                        }));
                    }
                }
            }
        }
    }

    /// Main loop for retile mode: ingest all input, retile, emit.
    fn run_retile(&mut self) {
        // Phase 1: ingest all tiles into row_chains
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
                PeekResult::Nothing(t) => {
                    advance_on_nothing(&self.time, t);
                }
                PeekResult::Closed => break,
            }
        }

        // Flush any partial row that wasn't terminated by a stop token
        if !self.retile_current_row.is_empty() {
            let row = std::mem::take(&mut self.retile_current_row);
            self.row_chains.push(row);
        }

        // Phase 2: produce retiled output
        self.retile_emit();

        // Phase 3: drain output
        while let Some(msg) = self.output_queue.pop_front() {
            enqueue_now(&self.time, &self.data_output, msg);
            self.time.incr_cycles(1);
        }
        if self.retile_saw_end {
            enqueue_now(&self.time, &self.data_output, Message::End);
            self.time.incr_cycles(1);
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
            if matches!(dp, PeekResult::Closed) && matches!(tp, PeekResult::Closed) {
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

    fn tile_msg(val: u128, st: u8, end: bool) -> Message {
        Message::Tile(TaggedTile {
            tile: Tile { data: val },
            st,
            t_st: 0,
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
                input_msgs.push(tile_msg(val, st, end));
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
            }),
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
                input_msgs.push(tile_msg(val, st, end));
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
            }),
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
                input_msgs.push(tile_msg(val, st, end));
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
            }),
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
                input_msgs.push(tile_msg(val, st, end));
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
            }),
        ));
        dead_sender(&mut pb, s_tok1_req);
        dead_receiver(&mut pb, r_tok1_rsp);

        // Buffer 2: scatter 4x4 → 1x1
        // buffer_rank=1 → st≥1 delimits tiles (16 elements each) from buf1
        // n_heads=16 (one per tile in a tile-row), burst=4 (sub-row width)
        // Reading burst=4 from each of 16 heads reconstructs one full 64-col row.
        pb.add_child(BufferNode::new(
            1,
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
            }),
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
}
