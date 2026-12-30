//! `ReconfigurableMemoryUnit` (`src/SCU/elements/ReconfigurableMemoryUnit.bsv`).
//!
//! Group-standard wrapper around [`super::super::smu::Pmu`]: owns `NUM_PORTS`
//! physical input/output FIFOs and maps `BufferizeConfig`'s logical port
//! indices onto them, exactly like `ScalarUnit`/`MetaUnit`/`MatmulUnit`. Unlike
//! those, the wrapped [`Pmu`] holds state — its stored streams — that must
//! survive across reconfigurations (a token written under one config is read
//! back under a later one), so this wraps a single long-lived `Pmu` rather
//! than rebuilding one per `reconfigure()`. Since `Pmu`'s own ports are fixed
//! at construction, a one-FIFO-hop forward/return step (an inline
//! ingress/egress, like a group's own) re-targets them to whichever physical
//! port the current config selects.
//!
//! Per the project's current scope, this does not wire the PMU mesh/NoC
//! (`neighbor_in`/`neighbor_out`) or the BFS memory arbiter — `Pmu` already
//! abstracts physical tiering behind a single unbounded behavioural store.

use super::super::configs::{
    BufferizeConfig, ReconfigurableMemoryUnitConfig, RetileOpMode, RetileTransposeConfig,
};
use super::super::params::{NUM_PORTS, TILE_SIZE};
use super::super::smu::Pmu;
use super::super::types::{ChannelMessage, ChannelMessageBody, Data, GlobalPortID, Tile};
use bsv_runtime::{Fifo, Module, Reg};
use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;

const RETILE_BUF_SLOTS: usize = 2 * TILE_SIZE;

fn transpose_tile(tile: &Tile) -> Tile {
    let mut out = Tile::zero();
    for r in 0..TILE_SIZE {
        for c in 0..TILE_SIZE {
            out.vals[c * TILE_SIZE + r] = tile.vals[r * TILE_SIZE + c];
        }
    }
    out
}

fn accum2d_out_st(rank: u8, st: u8) -> u8 {
    if rank == 3 {
        if st >= 3 { st - 1 } else { 0 }
    } else if st >= rank {
        st - 1
    } else if st >= rank - 1 {
        st
    } else {
        0
    }
}

struct RetileTransposeState {
    banks: [[[i64; TILE_SIZE]; RETILE_BUF_SLOTS]; TILE_SIZE],
    slot_st: [u8; RETILE_BUF_SLOTS],
    slot_t_st: [u8; RETILE_BUF_SLOTS],
    slot_rows: [usize; RETILE_BUF_SLOTS],
    write_slot: usize,
    read_slot: usize,
    slots_used: usize,
    write_row: usize,
    read_row: usize,
    end_seen: bool,
    end_sent: bool,
    last_id: GlobalPortID,
    out_q: VecDeque<ChannelMessage>,
    // 2D-strided mem_bram double-buffered staging for rank >= 2
    mem_halves: [Vec<(Tile, u8, u8)>; 2],
    mem_half_ready: [bool; 2],
    mem_half_tokens: [usize; 2],
    mem_half_hidden: [usize; 2],
    mem_wr_half: usize,
    mem_rd_half: usize,
    mem_wr_t: usize,
    mem_wr_b: usize,
    mem_rd_t: usize,
    mem_rd_b: usize,
    mem_rep_idx: usize,
    blk_rep_idx: usize,
    blk_len_q: VecDeque<usize>,
}

impl RetileTransposeState {
    fn new(id: GlobalPortID) -> Self {
        Self {
            banks: [[[0; TILE_SIZE]; RETILE_BUF_SLOTS]; TILE_SIZE],
            slot_st: [0; RETILE_BUF_SLOTS],
            slot_t_st: [0; RETILE_BUF_SLOTS],
            slot_rows: [0; RETILE_BUF_SLOTS],
            write_slot: 0,
            read_slot: 0,
            slots_used: 0,
            write_row: 0,
            read_row: 0,
            end_seen: false,
            end_sent: false,
            last_id: id,
            out_q: VecDeque::new(),
            mem_halves: [Vec::new(), Vec::new()],
            mem_half_ready: [false; 2],
            mem_half_tokens: [0; 2],
            mem_half_hidden: [1; 2],
            mem_wr_half: 0,
            mem_rd_half: 0,
            mem_wr_t: 0,
            mem_wr_b: 0,
            mem_rd_t: 0,
            mem_rd_b: 0,
            mem_rep_idx: 0,
            blk_rep_idx: 0,
            blk_len_q: VecDeque::new(),
        }
    }

    fn reset(&mut self) {
        self.write_slot = 0;
        self.read_slot = 0;
        self.slots_used = 0;
        self.write_row = 0;
        self.read_row = 0;
        self.end_seen = false;
        self.end_sent = false;
        self.out_q.clear();
        self.mem_halves[0].clear();
        self.mem_halves[1].clear();
        self.mem_half_ready = [false; 2];
        self.mem_half_tokens = [0; 2];
        self.mem_half_hidden = [1; 2];
        self.mem_wr_half = 0;
        self.mem_rd_half = 0;
        self.mem_wr_t = 0;
        self.mem_wr_b = 0;
        self.mem_rd_t = 0;
        self.mem_rd_b = 0;
        self.mem_rep_idx = 0;
        self.blk_rep_idx = 0;
        self.blk_len_q.clear();
    }
}

pub struct MemoryUnit {
    cfg: RefCell<Option<ReconfigurableMemoryUnitConfig>>,
    rt_state: RefCell<RetileTransposeState>,
    pmu: Pmu,
    pmu_data_in: Rc<Fifo<ChannelMessage>>,
    pmu_token_in: Rc<Fifo<ChannelMessage>>,
    pmu_data_out: Rc<Fifo<ChannelMessage>>,
    pmu_token_out: Rc<Fifo<ChannelMessage>>,
    end_seen: Rc<Reg<bool>>,
    started: RefCell<bool>,
    inputs: Vec<Rc<Fifo<ChannelMessage>>>,
    outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    /// Unbounded spill buffer for a `passthrough` bufferize (the credit-less
    /// cross-chip ingress). Incoming flits are absorbed here unconditionally
    /// so the ingress never backpressures the mesh delivery queue (which would
    /// deadlock against the on-chip resolution handshake it's simultaneously
    /// waiting on), then drained to the output as fast as it accepts them.
    passthrough_buf: RefCell<VecDeque<ChannelMessage>>,
}

impl MemoryUnit {
    /// Resolve a configured port index to a physical FIFO.
    ///
    /// `None` means the port is **unconnected**: `codegen_config.rs` emits
    /// `reserved_neighbor_port` (== `NUM_PORTS`) for any channel that
    /// `port_assignment` gave no lane to, which happens exactly when nothing in
    /// the graph produces or consumes it. Indexing the port arrays with that
    /// sentinel would panic.
    fn port<'a>(
        &self,
        ports: &'a [Rc<Fifo<ChannelMessage>>],
        idx: usize,
    ) -> Option<&'a Rc<Fifo<ChannelMessage>>> {
        ports.get(idx)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn new(
        id: GlobalPortID,
        pmu_data_in: Rc<Fifo<ChannelMessage>>,
        pmu_token_in: Rc<Fifo<ChannelMessage>>,
        pmu_data_out: Rc<Fifo<ChannelMessage>>,
        pmu_token_out: Rc<Fifo<ChannelMessage>>,
        end_seen: Rc<Reg<bool>>,
        inputs: Vec<Rc<Fifo<ChannelMessage>>>,
        outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    ) -> Self {
        let pmu = Pmu::new(
            id,
            pmu_data_in.clone(),
            pmu_token_in.clone(),
            pmu_data_out.clone(),
            pmu_token_out.clone(),
        );
        MemoryUnit {
            cfg: RefCell::new(None),
            rt_state: RefCell::new(RetileTransposeState::new(id)),
            pmu,
            pmu_data_in,
            pmu_token_in,
            pmu_data_out,
            pmu_token_out,
            end_seen,
            started: RefCell::new(false),
            inputs,
            outputs,
            passthrough_buf: RefCell::new(VecDeque::new()),
        }
    }

    /// Retag which `GlobalPortID` this PMU's own emitted tokens/data carry --
    /// mirrors `IoUnit::set_id`/`MetaUnit::set_id`/`Pmu::set_id`.
    pub fn set_id(&self, id: GlobalPortID) {
        self.pmu.set_id(id);
    }

    /// Re-targets which physical ports feed/drain the PMU and applies the new
    /// `rank`/`evict_priority`/`accum_rank`/etc — but, unlike the other
    /// elements, never clears the PMU's stored streams (see module doc).
    /// Only the completion-tracking state (`end_seen`/`started`) resets.
    pub fn reconfigure(&self, cfg: Option<BufferizeConfig>) {
        self.reconfigure_mem(cfg.map(ReconfigurableMemoryUnitConfig::Bufferize));
    }

    pub fn reconfigure_mem(&self, cfg: Option<ReconfigurableMemoryUnitConfig>) {
        let selected = cfg.is_some();
        match &cfg {
            Some(ReconfigurableMemoryUnitConfig::Bufferize(b)) => {
                self.pmu.reconfigure(Some(b.clone()));
            }
            Some(ReconfigurableMemoryUnitConfig::RetileTranspose(_)) => {
                self.pmu.reconfigure(None);
                self.rt_state.borrow_mut().reset();
            }
            None => {
                self.pmu.reconfigure(None);
            }
        }
        *self.cfg.borrow_mut() = cfg;
        self.end_seen.force(!selected);
        *self.started.borrow_mut() = false;
        self.passthrough_buf.borrow_mut().clear();
    }

    pub fn all_outputs_end_token_dequeued(&self) -> bool {
        if self.cfg.borrow().is_none() {
            return true;
        }
        *self.started.borrow() && self.end_seen.read()
    }

    /// Number of streams currently held in the PMU's store (test/debug aid).
    pub fn stored_streams(&self) -> usize {
        self.pmu.stored_streams()
    }

    /// See [`Pmu::readback_utilization`].
    pub fn readback_utilization(&self) -> (u64, u64, u64, u64) {
        self.pmu.readback_utilization()
    }

    /// See [`Pmu::store_input_availability`].
    pub fn store_input_availability(&self) -> (u64, u64) {
        self.pmu.store_input_availability()
    }

    fn eval_retile_transpose(&self, rt: &RetileTransposeConfig) {
        let mut st_ref = self.rt_state.borrow_mut();
        let is_block_mode = matches!(
            rt.mode,
            RetileOpMode::RetileReblock | RetileOpMode::RetileUnblock
        );
        let is_accum2d = rt.mode == RetileOpMode::RetileAccumRows && rt.rank >= 3;
        let is_split2d =
            rt.mode == RetileOpMode::RetileSplitRows && rt.rank == 0 && rt.out_granularity <= 1;
        let use_mem_stage = (is_block_mode && rt.rank >= 2) || is_accum2d || is_split2d;

        // 1. Drain out_q to data_output_idx (1 beat/cycle II=1)
        if let Some(msg) = st_ref.out_q.front().cloned() {
            let can_send = match self.port(&self.outputs, rt.data_output_idx) {
                Some(dst) => {
                    if dst.not_full() {
                        dst.enq(msg.clone());
                        true
                    } else {
                        false
                    }
                }
                None => true,
            };
            if can_send {
                st_ref.out_q.pop_front();
                if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                    self.end_seen.write(true);
                }
            }
        }

        // 2. Read from 32-slot diagonal-banked buffer into out_q
        if st_ref.out_q.is_empty() {
            if is_block_mode {
                let blk = if rt.block_tiles == 0 { TILE_SIZE } else { rt.block_tiles.min(TILE_SIZE) };
                let blk_ready = if use_mem_stage {
                    st_ref.blk_len_q.front().is_some_and(|&len| st_ref.slots_used >= len)
                } else {
                    st_ref.slots_used >= blk || (st_ref.end_seen && st_ref.slots_used > 0)
                };
                if blk_ready {
                    let cur_blk = if use_mem_stage {
                        (*st_ref.blk_len_q.front().unwrap()).min(st_ref.slots_used)
                    } else {
                        blk.min(st_ref.slots_used)
                    };
                    let g_in = if rt.in_granularity == 0 { TILE_SIZE } else { rt.in_granularity.min(TILE_SIZE) };
                    let g_out = if rt.out_granularity == 0 { TILE_SIZE } else { rt.out_granularity.min(TILE_SIZE) };
                    let mut out_tile = Tile::zero();
                    for b in 0..TILE_SIZE {
                        let t = (b + TILE_SIZE * 2 - (st_ref.read_row % TILE_SIZE) - (st_ref.read_slot % TILE_SIZE)) % TILE_SIZE;
                        let s = (st_ref.read_slot + t) % RETILE_BUF_SLOTS;
                        if t < cur_blk && t < g_out {
                            let vec = st_ref.banks[b][s];
                            for c in 0..TILE_SIZE {
                                out_tile.vals[t * TILE_SIZE + c] = vec[c];
                            }
                        }
                    }
                    let next_row = st_ref.read_row + 1;
                    let block_done = next_row >= g_in;
                    let r_cnt = if use_mem_stage || rt.repeat_count == 0 { 1 } else { rt.repeat_count };
                    let rep_last = st_ref.blk_rep_idx + 1 == r_cnt;
                    let last_slot = (st_ref.read_slot + cur_blk - 1) % RETILE_BUF_SLOTS;
                    let raw_st = st_ref.slot_st[last_slot];
                    let out_st = if block_done {
                        if rep_last { raw_st } else { raw_st.max(1) }
                    } else {
                        0
                    };
                    let out_lt = if block_done { st_ref.slot_t_st[last_slot] } else { 0 };
                    let last_id = st_ref.last_id;
                    st_ref.out_q.push_back(ChannelMessage::inner(
                        Data::Tile(out_tile),
                        out_st,
                        0,
                        out_lt,
                        last_id,
                    ));
                    if block_done {
                        st_ref.read_row = 0;
                        if rep_last {
                            st_ref.read_slot = (st_ref.read_slot + cur_blk) % RETILE_BUF_SLOTS;
                            st_ref.slots_used -= cur_blk;
                            st_ref.blk_rep_idx = 0;
                            if use_mem_stage {
                                st_ref.blk_len_q.pop_front();
                            }
                        } else {
                            st_ref.blk_rep_idx += 1;
                        }
                    } else {
                        st_ref.read_row = next_row;
                    }
                } else if st_ref.end_seen
                    && !st_ref.end_sent
                    && st_ref.slots_used == 0
                    && (!use_mem_stage || (!st_ref.mem_half_ready[0] && !st_ref.mem_half_ready[1]))
                {
                    let last_id = st_ref.last_id;
                    st_ref.out_q.push_back(ChannelMessage::inner(
                        Data::Tile(Tile::zero()),
                        0,
                        1,
                        0,
                        last_id,
                    ));
                    st_ref.end_sent = true;
                }
            } else if st_ref.slots_used > 0 {
                let rs = st_ref.read_slot;
                if matches!(
                    rt.mode,
                    RetileOpMode::RetileSplitRows | RetileOpMode::RetileSplitCols
                ) {
                    let g_out = if rt.out_granularity == 0 { 1 } else { rt.out_granularity.min(TILE_SIZE) };
                    let total_rows = st_ref.slot_rows[rs];
                    let mut out_tile = Tile::zero();
                    for b in 0..TILE_SIZE {
                        let r = (b + TILE_SIZE - (rs % TILE_SIZE)) % TILE_SIZE;
                        if r >= st_ref.read_row && r < total_rows && (r - st_ref.read_row) < g_out {
                            let out_k = r - st_ref.read_row;
                            let vec = st_ref.banks[b][rs];
                            for c in 0..TILE_SIZE {
                                out_tile.vals[out_k * TILE_SIZE + c] = vec[c];
                            }
                        }
                    }
                    let next_row = st_ref.read_row + g_out;
                    let last_slice = next_row >= total_rows;
                    let raw_st = st_ref.slot_st[rs];
                    let out_st = if rt.mode == RetileOpMode::RetileSplitCols {
                        if last_slice { raw_st.max(2) } else { 2 }
                    } else if last_slice {
                        raw_st
                    } else {
                        0
                    };
                    let out_lt = if last_slice { st_ref.slot_t_st[rs] } else { 0 };
                    let last_id = st_ref.last_id;
                    st_ref.out_q.push_back(ChannelMessage::inner(
                        Data::Tile(out_tile),
                        out_st,
                        0,
                        out_lt,
                        last_id,
                    ));
                    if last_slice {
                        st_ref.read_slot = (rs + 1) % RETILE_BUF_SLOTS;
                        st_ref.read_row = 0;
                        st_ref.slots_used -= 1;
                    } else {
                        st_ref.read_row = next_row;
                    }
                } else {
                    let rows = st_ref.slot_rows[rs];
                    let mut out_tile = Tile::zero();
                    for b in 0..TILE_SIZE {
                        let r = (b + TILE_SIZE - (rs % TILE_SIZE)) % TILE_SIZE;
                        if r < rows {
                            let vec = st_ref.banks[b][rs];
                            for c in 0..TILE_SIZE {
                                if rt.mode == RetileOpMode::RetileAccumCols {
                                    out_tile.vals[c * TILE_SIZE + r] = vec[c];
                                } else {
                                    out_tile.vals[r * TILE_SIZE + c] = vec[c];
                                }
                            }
                        }
                    }
                    let out_st = st_ref.slot_st[rs];
                    let out_lt = st_ref.slot_t_st[rs];
                    let last_id = st_ref.last_id;
                    st_ref.out_q.push_back(ChannelMessage::inner(
                        Data::Tile(out_tile),
                        out_st,
                        0,
                        out_lt,
                        last_id,
                    ));
                    st_ref.read_slot = (rs + 1) % RETILE_BUF_SLOTS;
                    st_ref.slots_used -= 1;
                }
            } else if st_ref.end_seen
                && !st_ref.end_sent
                && st_ref.write_row == 0
                && (!use_mem_stage || (!st_ref.mem_half_ready[0] && !st_ref.mem_half_ready[1]))
            {
                let last_id = st_ref.last_id;
                st_ref.out_q.push_back(ChannelMessage::inner(
                    Data::Tile(Tile::zero()),
                    0,
                    1,
                    0,
                    last_id,
                ));
                st_ref.end_sent = true;
            }
        }

        // 2.5 Move 1 tile from 2D-strided mem_halves into 32-slot diagonal-banked buffer
        if use_mem_stage && st_ref.mem_half_ready[st_ref.mem_rd_half] && st_ref.slots_used < RETILE_BUF_SLOTS {
            let rd_h = st_ref.mem_rd_half;
            let n_tok = st_ref.mem_half_tokens[rd_h];
            let b_cnt = st_ref.mem_half_hidden[rd_h];
            let r_cnt = rt.repeat_count.max(1);
            let idx = if rt.mode == RetileOpMode::RetileUnblock || is_accum2d {
                st_ref.mem_rd_b * n_tok + st_ref.mem_rd_t
            } else if is_split2d {
                st_ref.mem_rd_t
            } else {
                st_ref.mem_rd_t * b_cnt + st_ref.mem_rd_b
            };
            let (in_tile, raw_st, lt) = st_ref.mem_halves[rd_h]
                .get(idx)
                .cloned()
                .unwrap_or_else(|| (Tile::zero(), 0, 0));
            let ws = st_ref.write_slot;
            let t_last = st_ref.mem_rd_t + 1 == n_tok;
            let b_last = st_ref.mem_rd_b + 1 == b_cnt;
            let batch_last = t_last && b_last;
            let rep_last = st_ref.mem_rep_idx + 1 == r_cnt;
            if is_accum2d {
                let g_out = if rt.out_granularity == 0 {
                    TILE_SIZE
                } else {
                    rt.out_granularity.min(TILE_SIZE)
                };
                for b in 0..TILE_SIZE {
                    let r = (b + TILE_SIZE - (ws % TILE_SIZE)) % TILE_SIZE;
                    for c in 0..TILE_SIZE {
                        st_ref.banks[b][ws][c] = in_tile.vals[r * TILE_SIZE + c];
                    }
                }
                st_ref.slot_st[ws] = if t_last { raw_st } else { 0 };
                st_ref.slot_t_st[ws] = if t_last { lt } else { 0 };
                st_ref.slot_rows[ws] = g_out;
                st_ref.write_slot = (ws + 1) % RETILE_BUF_SLOTS;
                st_ref.slots_used += 1;
            } else if is_split2d {
                let row_idx = st_ref.mem_rd_b;
                for b in 0..TILE_SIZE {
                    let r = (b + TILE_SIZE - (ws % TILE_SIZE)) % TILE_SIZE;
                    if r == 0 && row_idx < TILE_SIZE {
                        for c in 0..TILE_SIZE {
                            st_ref.banks[b][ws][c] = in_tile.vals[row_idx * TILE_SIZE + c];
                        }
                    } else {
                        st_ref.banks[b][ws] = [0; TILE_SIZE];
                    }
                }
                let row_st = raw_st.min(2);
                st_ref.slot_st[ws] = if t_last {
                    if b_last { raw_st } else { row_st }
                } else {
                    0
                };
                st_ref.slot_t_st[ws] = if t_last && b_last { lt } else { 0 };
                st_ref.slot_rows[ws] = 1;
                st_ref.write_slot = (ws + 1) % RETILE_BUF_SLOTS;
                st_ref.slots_used += 1;
            } else {
                let chunk_pos = st_ref.mem_rd_t % TILE_SIZE;
                let chunk_end = t_last || chunk_pos == TILE_SIZE - 1;
                let chunk_len = chunk_pos + 1;
                for b in 0..TILE_SIZE {
                    let r = (b + TILE_SIZE - (ws % TILE_SIZE)) % TILE_SIZE;
                    for c in 0..TILE_SIZE {
                        st_ref.banks[b][ws][c] = in_tile.vals[r * TILE_SIZE + c];
                    }
                }
                let blk_st = if batch_last {
                    if rep_last { raw_st } else { raw_st.max(1) }
                } else if chunk_end {
                    1
                } else {
                    0
                };
                st_ref.slot_st[ws] = blk_st;
                st_ref.slot_t_st[ws] = lt;
                st_ref.slot_rows[ws] = TILE_SIZE;
                st_ref.write_slot = (ws + 1) % RETILE_BUF_SLOTS;
                st_ref.slots_used += 1;
                if chunk_end {
                    st_ref.blk_len_q.push_back(chunk_len);
                }
            }
            if batch_last {
                if rep_last {
                    st_ref.mem_halves[rd_h].clear();
                    st_ref.mem_half_ready[rd_h] = false;
                    st_ref.mem_rd_half = 1 - rd_h;
                    st_ref.mem_rep_idx = 0;
                } else {
                    st_ref.mem_rep_idx += 1;
                }
                st_ref.mem_rd_t = 0;
                st_ref.mem_rd_b = 0;
            } else if t_last {
                st_ref.mem_rd_t = 0;
                st_ref.mem_rd_b += 1;
            } else {
                st_ref.mem_rd_t += 1;
            }
        }

        // 3. Write incoming beat into mem_halves or 32-slot diagonal-banked buffer (1 beat/cycle II=1)
        let can_write = if use_mem_stage {
            !st_ref.mem_half_ready[st_ref.mem_wr_half]
        } else {
            st_ref.slots_used < RETILE_BUF_SLOTS
        };
        if can_write {
            if let Some(src) = self.port(&self.inputs, rt.data_input_idx) {
                if src.not_empty() {
                    let msg = src.first();
                    src.deq();
                    *self.started.borrow_mut() = true;
                    st_ref.last_id = msg.id;
                    if let ChannelMessageBody::Inner((Data::Tile(in_tile), st, end_flag, lt)) = msg.body {
                        if use_mem_stage {
                            let wr_h = st_ref.mem_wr_half;
                            let blk = if rt.block_tiles == 0 { TILE_SIZE } else { rt.block_tiles.min(TILE_SIZE) };
                            if end_flag == 1 {
                                if is_accum2d {
                                    if st_ref.mem_wr_b == 0 {
                                        if st_ref.mem_wr_t > 0 {
                                            st_ref.mem_half_tokens[wr_h] = st_ref.mem_wr_t;
                                            st_ref.mem_half_hidden[wr_h] = 1;
                                            st_ref.mem_half_ready[wr_h] = true;
                                            st_ref.mem_wr_half = 1 - wr_h;
                                            st_ref.mem_wr_t = 0;
                                            st_ref.mem_wr_b = 0;
                                        }
                                    } else {
                                        st_ref.mem_half_hidden[wr_h] = 1;
                                        st_ref.mem_half_ready[wr_h] = true;
                                        st_ref.mem_wr_half = 1 - wr_h;
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b = 0;
                                    }
                                } else if st_ref.mem_wr_t > 0 || st_ref.mem_wr_b > 0 {
                                    if rt.mode == RetileOpMode::RetileUnblock {
                                        if st_ref.mem_wr_b == 0 && st_ref.mem_wr_t > 0 {
                                            st_ref.mem_half_tokens[wr_h] = st_ref.mem_wr_t;
                                        }
                                        st_ref.mem_half_hidden[wr_h] = st_ref.mem_wr_b + if st_ref.mem_wr_t > 0 { 1 } else { 0 };
                                    } else if is_split2d {
                                        let g_in = if rt.in_granularity == 0 { TILE_SIZE } else { rt.in_granularity.min(TILE_SIZE) };
                                        st_ref.mem_half_hidden[wr_h] = g_in;
                                        st_ref.mem_half_tokens[wr_h] = st_ref.mem_wr_t + if st_ref.mem_wr_b > 0 { 1 } else { 0 };
                                    } else {
                                        if st_ref.mem_wr_t == 0 && st_ref.mem_wr_b > 0 {
                                            st_ref.mem_half_hidden[wr_h] = st_ref.mem_wr_b;
                                        }
                                        st_ref.mem_half_tokens[wr_h] = st_ref.mem_wr_t + if st_ref.mem_wr_b > 0 { 1 } else { 0 };
                                    }
                                    st_ref.mem_half_ready[wr_h] = true;
                                    st_ref.mem_wr_half = 1 - wr_h;
                                    st_ref.mem_wr_t = 0;
                                    st_ref.mem_wr_b = 0;
                                }
                                st_ref.end_seen = true;
                            } else if is_accum2d {
                                let g_in = if rt.in_granularity == 0 { 1 } else { rt.in_granularity.min(TILE_SIZE) };
                                let g_out = if rt.out_granularity == 0 { TILE_SIZE } else { rt.out_granularity.min(TILE_SIZE) };
                                let inner_last = st >= 2;
                                let out_2d_st = accum2d_out_st(rt.rank, st);
                                if st_ref.mem_wr_b == 0 {
                                    let mut packed_t = Tile::zero();
                                    for k in 0..TILE_SIZE {
                                        if k < g_in && k < g_out {
                                            for c in 0..TILE_SIZE {
                                                packed_t.vals[k * TILE_SIZE + c] = in_tile.vals[k * TILE_SIZE + c];
                                            }
                                        }
                                    }
                                    let batch_last = inner_last && (g_in >= g_out || st >= rt.rank);
                                    st_ref.mem_halves[wr_h].push((
                                        packed_t,
                                        if batch_last { out_2d_st } else { 0 },
                                        if batch_last { lt } else { 0 },
                                    ));
                                    if inner_last {
                                        st_ref.mem_half_tokens[wr_h] = st_ref.mem_wr_t + 1;
                                    }
                                    if batch_last {
                                        st_ref.mem_half_hidden[wr_h] = 1;
                                        st_ref.mem_half_ready[wr_h] = true;
                                        st_ref.mem_wr_half = 1 - wr_h;
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b = 0;
                                    } else if inner_last {
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b = 1;
                                    } else {
                                        st_ref.mem_wr_t += 1;
                                    }
                                } else {
                                    let row_off = st_ref.mem_wr_b * g_in;
                                    let next_rows = row_off + g_in;
                                    let batch_last = inner_last && (next_rows >= g_out || st >= rt.rank);
                                    let t_idx = st_ref.mem_wr_t;
                                    if let Some((merged, entry_st, entry_lt)) = st_ref.mem_halves[wr_h].get_mut(t_idx) {
                                        for k in 0..TILE_SIZE {
                                            let dst_r = row_off + k;
                                            if k < g_in && dst_r < g_out {
                                                for c in 0..TILE_SIZE {
                                                    merged.vals[dst_r * TILE_SIZE + c] = in_tile.vals[k * TILE_SIZE + c];
                                                }
                                            }
                                        }
                                        *entry_st = if batch_last { out_2d_st } else { 0 };
                                        *entry_lt = if batch_last { lt } else { 0 };
                                    }
                                    if batch_last {
                                        st_ref.mem_half_hidden[wr_h] = 1;
                                        st_ref.mem_half_ready[wr_h] = true;
                                        st_ref.mem_wr_half = 1 - wr_h;
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b = 0;
                                    } else if inner_last {
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b += 1;
                                    } else {
                                        st_ref.mem_wr_t += 1;
                                    }
                                }
                            } else {
                                st_ref.mem_halves[wr_h].push((in_tile, st, lt));
                                let g_in = if rt.in_granularity == 0 { TILE_SIZE } else { rt.in_granularity.min(TILE_SIZE) };
                                let inner_last = st >= 1;
                                let is_unblock = rt.mode == RetileOpMode::RetileUnblock;
                                let batch_last = if is_unblock || is_split2d {
                                    inner_last && (is_split2d || st >= rt.rank)
                                } else {
                                    inner_last && (st_ref.mem_wr_t + 1 == blk || st >= rt.rank)
                                };
                                if is_unblock {
                                    if st_ref.mem_wr_b == 0 && inner_last {
                                        st_ref.mem_half_tokens[wr_h] = st_ref.mem_wr_t + 1;
                                    }
                                    if batch_last {
                                        st_ref.mem_half_hidden[wr_h] = st_ref.mem_wr_b + 1;
                                        st_ref.mem_half_ready[wr_h] = true;
                                        st_ref.mem_wr_half = 1 - wr_h;
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b = 0;
                                    } else if inner_last {
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b += 1;
                                    } else {
                                        st_ref.mem_wr_t += 1;
                                    }
                                } else {
                                    if !is_split2d && st_ref.mem_wr_t == 0 && inner_last {
                                        st_ref.mem_half_hidden[wr_h] = st_ref.mem_wr_b + 1;
                                    }
                                    if batch_last {
                                        if is_split2d {
                                            st_ref.mem_half_hidden[wr_h] = g_in;
                                        }
                                        st_ref.mem_half_tokens[wr_h] = st_ref.mem_wr_t + 1;
                                        st_ref.mem_half_ready[wr_h] = true;
                                        st_ref.mem_wr_half = 1 - wr_h;
                                        st_ref.mem_wr_t = 0;
                                        st_ref.mem_wr_b = 0;
                                    } else if inner_last {
                                        st_ref.mem_wr_b = 0;
                                        st_ref.mem_wr_t += 1;
                                    } else {
                                        if is_split2d {
                                            st_ref.mem_wr_t += 1;
                                        } else {
                                            st_ref.mem_wr_b += 1;
                                        }
                                    }
                                }
                            }
                        } else if end_flag == 1 {
                            st_ref.end_seen = true;
                            if !is_block_mode && st_ref.write_row != 0 {
                                let ws = st_ref.write_slot;
                                st_ref.slot_st[ws] = 0;
                                st_ref.slot_t_st[ws] = 0;
                                st_ref.slot_rows[ws] = st_ref.write_row;
                                st_ref.write_slot = (ws + 1) % RETILE_BUF_SLOTS;
                                st_ref.write_row = 0;
                                st_ref.slots_used += 1;
                            }
                        } else if is_block_mode {
                            let ws = st_ref.write_slot;
                            for b in 0..TILE_SIZE {
                                let r = (b + TILE_SIZE - (ws % TILE_SIZE)) % TILE_SIZE;
                                for c in 0..TILE_SIZE {
                                    st_ref.banks[b][ws][c] = in_tile.vals[r * TILE_SIZE + c];
                                }
                            }
                            st_ref.slot_st[ws] = st;
                            st_ref.slot_t_st[ws] = lt;
                            st_ref.slot_rows[ws] = TILE_SIZE;
                            st_ref.write_slot = (ws + 1) % RETILE_BUF_SLOTS;
                            st_ref.slots_used += 1;
                        } else {
                            let g_in = if rt.in_granularity == 0 { 1 } else { rt.in_granularity.min(TILE_SIZE) };
                            let g_out = if rt.out_granularity == 0 { TILE_SIZE } else { rt.out_granularity.min(TILE_SIZE) };
                            let slot_cap = if matches!(
                                rt.mode,
                                RetileOpMode::RetileSplitRows | RetileOpMode::RetileSplitCols
                            ) {
                                g_in
                            } else {
                                g_out
                            };
                            let src_tile = if rt.mode == RetileOpMode::RetileSplitCols {
                                transpose_tile(&in_tile)
                            } else {
                                in_tile
                            };
                            let ws = st_ref.write_slot;
                            for b in 0..TILE_SIZE {
                                let k = (b + TILE_SIZE * 2 - (st_ref.write_row % TILE_SIZE) - (ws % TILE_SIZE)) % TILE_SIZE;
                                if k < g_in && st_ref.write_row + k < slot_cap {
                                    for c in 0..TILE_SIZE {
                                        st_ref.banks[b][ws][c] = src_tile.vals[k * TILE_SIZE + c];
                                    }
                                }
                            }
                            let next_row = st_ref.write_row + g_in;
                            if next_row >= slot_cap || st >= rt.rank {
                                let out_st = if matches!(
                                    rt.mode,
                                    RetileOpMode::RetileSplitRows | RetileOpMode::RetileSplitCols
                                ) {
                                    st
                                } else if st >= rt.rank {
                                    st - rt.rank
                                } else {
                                    0
                                };
                                st_ref.slot_st[ws] = out_st;
                                st_ref.slot_t_st[ws] = lt;
                                st_ref.slot_rows[ws] = next_row.min(slot_cap);
                                st_ref.write_slot = (ws + 1) % RETILE_BUF_SLOTS;
                                st_ref.write_row = 0;
                                st_ref.slots_used += 1;
                            } else {
                                st_ref.write_row = next_row;
                            }
                        }
                    }
                }
            }
        }
    }
}

impl Module for MemoryUnit {
    fn eval(&self) {
        let mem_cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            // Unconfigured PMU stage: pass every physical port straight through
            // (input i -> output i), exactly like the sibling `MetaUnit`/
            // `ScalarUnit` (`claimed_ports` empty => generic passthrough) and
            // like a BSV `Invalid` PMU stage. A group that uses a *later* stage
            // (e.g. a printer on `mu1`) but leaves the PMU stage `Invalid` must
            // still let its input reach that stage rather than stalling here.
            None => {
                for i in 0..self.inputs.len().min(self.outputs.len()) {
                    let src = &self.inputs[i];
                    let dst = &self.outputs[i];
                    if src.not_empty() && dst.not_full() {
                        dst.enq(src.first());
                        src.deq();
                    }
                }
                return;
            }
        };

        if let ReconfigurableMemoryUnitConfig::RetileTranspose(rt) = mem_cfg {
            self.eval_retile_transpose(&rt);
            for i in 0..NUM_PORTS {
                if i == rt.data_input_idx || i == rt.data_output_idx {
                    continue;
                }
                if i >= self.inputs.len() || i >= self.outputs.len() {
                    continue;
                }
                let src = &self.inputs[i];
                let dst = &self.outputs[i];
                if src.not_empty() && dst.not_full() {
                    dst.enq(src.first());
                    src.deq();
                }
            }
            return;
        }

        let cfg = match mem_cfg {
            ReconfigurableMemoryUnitConfig::Bufferize(b) => b,
            ReconfigurableMemoryUnitConfig::RetileTranspose(_) => unreachable!(),
        };

        // Passthrough bufferize (credit-less cross-chip ingress): absorb the
        // incoming stream from `data_input_idx` into an unbounded spill buffer
        // *unconditionally* (never backpressuring the mesh — see
        // `passthrough_buf` doc), then drain it to `data_output_idx` as fast as
        // that port accepts. Ready immediately; tears down once the stream's
        // end token has been *emitted* downstream. The PMU store is bypassed.
        if cfg.passthrough {
            if let Some(src) = self.port(&self.inputs, cfg.data_input_idx) {
                if src.not_empty() {
                    self.passthrough_buf.borrow_mut().push_back(src.first());
                    src.deq();
                    *self.started.borrow_mut() = true;
                }
            }
            match self.port(&self.outputs, cfg.data_output_idx) {
                Some(dst) if !dst.not_full() => {}
                port => {
                    if let Some(msg) = self.passthrough_buf.borrow_mut().pop_front() {
                        if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                            self.end_seen.write(true);
                        }
                        if let Some(dst) = port {
                            dst.enq(msg);
                        }
                    }
                }
            }
            return;
        }

        // Ingress: group-physical input ports -> PMU's fixed ports. An
        // unconnected port (see `port` above) simply never supplies anything.
        if let Some(data_in) = self.port(&self.inputs, cfg.data_input_idx) {
            if data_in.not_empty() && self.pmu_data_in.not_full() {
                self.pmu_data_in.enq(data_in.first());
                data_in.deq();
                *self.started.borrow_mut() = true;
            }
        }
        let internal_tokens = cfg.self_loop_repeat > 0;
        if let Some(token_in) = self.port(&self.inputs, cfg.token_input_idx).filter(|_| !internal_tokens) {
            if token_in.not_empty() && self.pmu_token_in.not_full() {
                self.pmu_token_in.enq(token_in.first());
                token_in.deq();
                *self.started.borrow_mut() = true;
            }
        }

        // The PMU's own behavioural step (not separately registered with the
        // simulation — its ports are private to this wrapper, so calling it
        // directly here is exactly as safe/order-independent as it being its
        // own module).
        self.pmu.eval();

        // The PMU performs the repetitions itself, but still needs its stored
        // reference returned once. Mirror the BSV wrapper's internal capture:
        // no physical input/output FIFO or routing target is involved.
        if internal_tokens && self.pmu_token_out.not_empty() && self.pmu_token_in.not_full() {
            self.pmu_token_in.enq(self.pmu_token_out.first());
            self.pmu_token_out.deq();
        }

        // Egress: PMU's fixed ports -> group-physical output ports. A stream
        // whose port is unconnected is *discarded* rather than left to back up
        // -- nothing in the graph consumes it, and holding it would deadlock the
        // PMU behind a value no one will ever take. This matches `Egress`'s
        // `None => src.deq()` drain for an unmapped target lane.
        for (src, out_idx) in [
            (&self.pmu_data_out, cfg.data_output_idx),
            (&self.pmu_token_out, cfg.token_output_idx),
        ] {
            if internal_tokens && Rc::ptr_eq(src, &self.pmu_token_out) {
                continue;
            }
            if !src.not_empty() {
                continue;
            }
            match self.port(&self.outputs, out_idx) {
                Some(dst) if !dst.not_full() => continue,
                port => {
                    let msg = src.first();
                    if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
                        self.end_seen.write(true);
                    }
                    if let Some(dst) = port {
                        dst.enq(msg);
                    }
                    src.deq();
                }
            }
        }

        // Passthrough: physical ports this PMU's own `BufferizeConfig`
        // doesn't claim (as either an input or output) forward unchanged,
        // mirroring `MetaUnit::eval`'s `claimed_ports` passthrough loop --
        // `MetaUnit`/`ScalarUnit`/`MatmulUnit` all have this, but this
        // wrapper never did, so a group that chains a `MetaUnit` stage
        // after this one on a port the PMU doesn't touch (e.g.
        // `packed_configs.rs`'s `config_13`, whose `Deparallelize` reads
        // physical port 1 straight from an external producer while `pmu1`
        // only claims ports 2/3/0) stalled that port's traffic forever, one
        // stage short of the consumer that actually wants it.
        for i in 0..NUM_PORTS {
            if i == cfg.data_input_idx
                || i == cfg.data_output_idx
                || (!internal_tokens && (i == cfg.token_input_idx || i == cfg.token_output_idx))
            {
                continue;
            }
            if i >= self.inputs.len() || i >= self.outputs.len() {
                continue;
            }
            let src = &self.inputs[i];
            let dst = &self.outputs[i];
            if !src.not_empty() || !dst.not_full() {
                continue;
            }
            dst.enq(src.first());
            src.deq();
        }
    }

    fn name(&self) -> &str {
        "MemoryUnit"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::params::NUM_PORTS;
    use crate::compiler::elasticy::types::{ComputeType, Data, StreamID, Tile};
    use bsv_runtime::{Commit, Simulation};

    fn gid() -> GlobalPortID {
        GlobalPortID {
            sid: StreamID {
                id: 0,
                compute_type: ComputeType::PMU,
            },
            pid: 0,
        }
    }

    fn cfg() -> BufferizeConfig {
        BufferizeConfig {
            data_input_idx: 0,
            rank: 1,
            storage_limit: 16,
            token_output_idx: 1,
            token_input_idx: 1,
            data_output_idx: 0,
            evict_priority: None,
            accum_rank: None,
            self_loop_repeat: 0,
            self_loop_promotes: false,
            parallel: None,
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }
    }

    #[allow(clippy::type_complexity)]
    fn build(
        sim: &mut Simulation,
    ) -> (
        Rc<MemoryUnit>,
        Vec<Rc<Fifo<ChannelMessage>>>,
        Vec<Rc<Fifo<ChannelMessage>>>,
    ) {
        let inputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
        let outputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
        let mu = Rc::new(MemoryUnit::new(
            gid(),
            sim.fifo(),
            sim.fifo(),
            sim.fifo(),
            sim.fifo(),
            sim.reg(true),
            inputs.clone(),
            outputs.clone(),
        ));
        sim.add_module(mu.clone());
        (mu, inputs, outputs)
    }

    /// `codegen_config.rs` uses port index `NUM_PORTS` (its
    /// `reserved_neighbor_port`) to mean "this port is not connected to
    /// anything" -- emitted whenever a channel has no consumer and therefore no
    /// lane from `port_assignment`. Such a port must be treated as unconnected,
    /// not indexed into the physical port arrays.
    #[test]
    fn unconnected_port_index_is_tolerated() {
        let mut sim = Simulation::new();
        let (mu, inputs, outputs) = build(&mut sim);
        let mut c = cfg();
        c.token_output_idx = NUM_PORTS; // nothing consumes the token stream
        mu.reconfigure(Some(c));

        inputs[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(5)),
            1,
            1,
            0,
            gid(),
        ));
        inputs[0].commit();
        sim.run(3);

        // The unconnected token output is simply discarded; the connected data
        // path must keep working rather than the unit panicking.
        assert!(
            outputs.iter().all(|o| !o.not_empty()),
            "no physical port should carry the discarded token stream"
        );
        assert_eq!(mu.stored_streams(), 1, "the store still ran");
    }

    #[test]
    fn internal_pmu_loop_replays_without_claiming_physical_token_lanes() {
        for token_idx in [usize::MAX, 1] {
            let mut sim = Simulation::new();
            let (mu, inputs, outputs) = build(&mut sim);
            let mut c = cfg();
            c.self_loop_repeat = 3;
            c.self_loop_promotes = true;
            c.token_input_idx = token_idx;
            c.token_output_idx = token_idx;
            mu.reconfigure(Some(c));

            inputs[0].enq(ChannelMessage::inner(Data::Tile(Tile::from_scalar(7)), 1, 1, 0, gid()));
            inputs[0].commit();
            let bypass: Vec<_> = (1..NUM_PORTS).map(|i| {
                ChannelMessage::inner(Data::Ref((100 + i as u64, true)), 2, 1, 3, gid())
            }).collect();
            for i in 1..NUM_PORTS {
                inputs[i].enq(bypass[i - 1].clone());
                inputs[i].commit();
            }
            let mut data = Vec::new();
            for cycle in 0..60 {
                sim.run(1);
                // Backpressure on the replay output must not steal or corrupt
                // the unrelated same-stream references on reclaimed lanes.
                if cycle % 3 == 0 && outputs[0].not_empty() {
                    data.push(outputs[0].first());
                    outputs[0].deq();
                    outputs[0].commit();
                }
            }
            let expected: Vec<_> = (0..3).map(|r| {
                ChannelMessage::inner(Data::Tile(Tile::from_scalar(7)), if r == 2 { 2 } else { 1 },
                    if r == 2 { 1 } else { 0 }, 0, gid())
            }).collect();
            assert_eq!(data, expected, "exact replay payloads, stops and one end");
            assert_eq!(mu.stored_streams(), 0);
            assert!(mu.all_outputs_end_token_dequeued());
            for i in 1..NUM_PORTS {
                assert!(outputs[i].not_empty());
                assert_eq!(outputs[i].first(), bypass[i - 1]);
                assert!(!inputs[i].not_empty());
            }
        }
    }

    #[test]
    fn store_then_readback_through_group_physical_ports() {
        let mut sim = Simulation::new();
        let (mu, inputs, outputs) = build(&mut sim);
        mu.reconfigure(Some(cfg()));

        inputs[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(5)),
            1,
            1,
            0,
            gid(),
        ));
        inputs[0].commit();
        sim.run(3);

        assert!(
            outputs[1].not_empty(),
            "token emitted on the configured token_output_idx"
        );
        let tok = outputs[1].first();
        outputs[1].deq();
        outputs[1].commit();
        assert_eq!(mu.stored_streams(), 1);

        inputs[1].enq(tok);
        inputs[1].commit();
        let out0 = outputs[0].clone();
        let ok = sim.run_until(20, || out0.not_empty());
        assert!(ok, "read-back replays onto the configured data_output_idx");
        assert!(mu.all_outputs_end_token_dequeued());
    }

    #[test]
    fn store_persists_across_reconfigure() {
        let mut sim = Simulation::new();
        let (mu, inputs, _outputs) = build(&mut sim);
        mu.reconfigure(Some(cfg()));
        inputs[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(1)),
            1,
            1,
            0,
            gid(),
        ));
        inputs[0].commit();
        sim.run(3);
        assert_eq!(mu.stored_streams(), 1);

        // Reconfiguring (e.g. for the next program phase) must not wipe the
        // store — only a different `BufferizeConfig`'s I/O routing applies.
        mu.reconfigure(Some(cfg()));
        assert_eq!(
            mu.stored_streams(),
            1,
            "stored streams survive reconfiguration"
        );
    }

    #[test]
    fn retile_transpose_reblock_accum4_split8() {
        let mut sim = Simulation::new();
        let (mu, inputs, outputs) = build(&mut sim);
        let feed_and_drain = |sim: &mut Simulation, msgs: Vec<ChannelMessage>| -> Vec<ChannelMessage> {
            let mut got = Vec::new();
            let mut idx = 0;
            for step in 0..200 {
                if idx < msgs.len() && inputs[0].not_full() {
                    inputs[0].enq(msgs[idx].clone());
                    inputs[0].commit();
                    idx += 1;
                }
                if outputs[1].not_empty() {
                    got.push(outputs[1].first());
                    outputs[1].deq();
                    outputs[1].commit();
                }
                if idx == msgs.len() && mu.all_outputs_end_token_dequeued() && !outputs[1].not_empty() {
                    break;
                }
                sim.run(1);
            }
            got
        };

        // 1. RetileReblock: 2*TILE_SIZE tiles -> 2*TILE_SIZE transposed/reblocked tiles at II=1
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileReblock,
                in_granularity: TILE_SIZE,
                out_granularity: TILE_SIZE,
                rank: 1,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));
        let num_reblock_tiles = 2 * TILE_SIZE;
        let mut reblock_msgs = Vec::new();
        for t in 0..num_reblock_tiles {
            let mut tile = Tile::zero();
            for r in 0..TILE_SIZE {
                for c in 0..TILE_SIZE {
                    tile.vals[r * TILE_SIZE + c] = ((t << 8) | (r * TILE_SIZE + c)) as i64;
                }
            }
            reblock_msgs.push(ChannelMessage::inner(
                Data::Tile(tile),
                if t % TILE_SIZE == TILE_SIZE - 1 { 1 } else { 0 },
                0,
                0,
                gid(),
            ));
        }
        reblock_msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));
        let reblock_out = feed_and_drain(&mut sim, reblock_msgs);
        assert_eq!(reblock_out.len(), num_reblock_tiles + 1);
        for idx in 0..num_reblock_tiles {
            if let ChannelMessageBody::Inner((Data::Tile(got), _, end_flag, _)) = &reblock_out[idx].body {
                assert_eq!(*end_flag, 0);
                let blk = idx / TILE_SIZE;
                let row_in_blk = idx % TILE_SIZE;
                for t in 0..TILE_SIZE {
                    for c in 0..TILE_SIZE {
                        let exp = (((blk * TILE_SIZE + t) << 8) | (row_in_blk * TILE_SIZE + c)) as i64;
                        assert_eq!(got.vals[t * TILE_SIZE + c], exp);
                    }
                }
            } else {
                panic!("unexpected message");
            }
        }

        // 2. RetileAccumRows (G_in -> G_out + partial StopToken flush)
        let accum_g_in = if TILE_SIZE >= 4 { 4 } else { 1 };
        let beats_per_tile = TILE_SIZE / accum_g_in;
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileAccumRows,
                in_granularity: accum_g_in,
                out_granularity: TILE_SIZE,
                rank: 2,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));
        let total_beats = beats_per_tile + 1;
        let mut accum_msgs = Vec::new();
        for beat in 0..total_beats {
            let mut tile = Tile::zero();
            for r in 0..accum_g_in {
                for c in 0..TILE_SIZE {
                    tile.vals[r * TILE_SIZE + c] = (((beat * accum_g_in + r) << 4) | c) as i64;
                }
            }
            let st = if beat == beats_per_tile - 1 { 2 } else if beat == total_beats - 1 { 3 } else { 0 };
            accum_msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
        }
        accum_msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));
        let accum_out = feed_and_drain(&mut sim, accum_msgs);
        assert_eq!(accum_out.len(), 3);
        for idx in 0..2 {
            if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &accum_out[idx].body {
                assert_eq!(*st, if idx == 1 { 1 } else { 0 });
                let rows = if idx == 1 { accum_g_in } else { TILE_SIZE };
                let base = if idx == 0 { 0 } else { TILE_SIZE };
                for r in 0..rows {
                    for c in 0..TILE_SIZE {
                        assert_eq!(got.vals[r * TILE_SIZE + c], (((base + r) << 4) | c) as i64);
                    }
                }
            } else {
                panic!("unexpected accum4 msg");
            }
        }

        // 3. RetileSplitRows (G_in=TILE_SIZE -> G_out)
        let split_g_out = (TILE_SIZE / 2).max(1);
        let slices_per_tile = TILE_SIZE / split_g_out;
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileSplitRows,
                in_granularity: TILE_SIZE,
                out_granularity: split_g_out,
                rank: 2,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));
        let mut split_msgs = Vec::new();
        for t in 0..2 {
            let mut tile = Tile::zero();
            for r in 0..TILE_SIZE {
                for c in 0..TILE_SIZE {
                    tile.vals[r * TILE_SIZE + c] = ((t << 8) | (r * TILE_SIZE + c)) as i64;
                }
            }
            split_msgs.push(ChannelMessage::inner(Data::Tile(tile), 2, 0, 0, gid()));
        }
        split_msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));
        let split_out = feed_and_drain(&mut sim, split_msgs);
        assert_eq!(split_out.len(), 2 * slices_per_tile + 1);
        for idx in 0..(2 * slices_per_tile) {
            if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &split_out[idx].body {
                assert_eq!(*st, if idx % slices_per_tile == slices_per_tile - 1 { 2 } else { 0 });
                let src_t = idx / slices_per_tile;
                let half = idx % slices_per_tile;
                for r in 0..split_g_out {
                    for c in 0..TILE_SIZE {
                        assert_eq!(
                            got.vals[r * TILE_SIZE + c],
                            ((src_t << 8) | ((half * split_g_out + r) * TILE_SIZE + c)) as i64
                        );
                    }
                }
            } else {
                panic!("unexpected split8 msg");
            }
        }
    }

    #[test]
    fn retile_reblock_long2048_and_unblock_mem_stage() {
        let mut sim = Simulation::new();
        let (mu, ins, outs) = build(&mut sim);
        let feed_and_drain = |sim: &mut Simulation, msgs: Vec<ChannelMessage>| -> Vec<ChannelMessage> {
            let mut idx = 0usize;
            let mut got = Vec::new();
            for _ in 0..4000 {
                if idx < msgs.len() && ins[0].not_full() {
                    ins[0].enq(msgs[idx].clone());
                    ins[0].commit();
                    idx += 1;
                }
                if outs[1].not_empty() {
                    let m = outs[1].first();
                    outs[1].deq();
                    outs[1].commit();
                    let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
                    got.push(m);
                    if is_end {
                        return got;
                    }
                }
                sim.run(1);
            }
            got
        };

        // 1. RetileReblock with N_tokens=20 (!= TILE_SIZE), B_hidden=8 (t_hidden=2048), repeat_count=2
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileReblock,
                in_granularity: TILE_SIZE,
                out_granularity: TILE_SIZE,
                rank: 2,
                block_tiles: TILE_SIZE,
                repeat_count: 2,
            },
        )));
        let b_hidden = 8usize;
        let n_tokens = TILE_SIZE + 4;
        let mut msgs = Vec::new();
        for tok in 0..n_tokens {
            for b in 0..b_hidden {
                let src_idx = tok * b_hidden + b;
                let mut tile = Tile::zero();
                for r in 0..TILE_SIZE {
                    for c in 0..TILE_SIZE {
                        tile.vals[r * TILE_SIZE + c] = ((src_idx << 8) | (r * TILE_SIZE + c)) as i64;
                    }
                }
                let st = if tok == n_tokens - 1 && b == b_hidden - 1 {
                    2
                } else if b == b_hidden - 1 {
                    1
                } else {
                    0
                };
                msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
            }
        }
        msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));
        let out = feed_and_drain(&mut sim, msgs);
        let expected_per_batch = 2 * b_hidden * TILE_SIZE;
        let n_batches = (n_tokens + TILE_SIZE - 1) / TILE_SIZE;
        assert_eq!(out.len(), n_batches * expected_per_batch + 1);
        for idx in 0..(n_batches * expected_per_batch) {
            let batch = idx / expected_per_batch;
            let in_batch = idx % expected_per_batch;
            let b = (in_batch % (b_hidden * TILE_SIZE)) / TILE_SIZE;
            let r = in_batch % TILE_SIZE;
            let batch_toks = TILE_SIZE.min(n_tokens - batch * TILE_SIZE);
            let tok_base = batch * TILE_SIZE * b_hidden;
            if let ChannelMessageBody::Inner((Data::Tile(got), _, 0, _)) = &out[idx].body {
                for t in 0..TILE_SIZE {
                    for c in 0..TILE_SIZE {
                        let exp = if t < batch_toks {
                            let src_idx = tok_base + t * b_hidden + b;
                            ((src_idx << 8) | (r * TILE_SIZE + c)) as i64
                        } else {
                            0
                        };
                        assert_eq!(got.vals[t * TILE_SIZE + c], exp);
                    }
                }
            } else {
                panic!("unexpected reblock msg at {idx}");
            }
        }

        // 2. RetileUnblock with B_hidden=8, 128 tiles -> 128 packed 1x256 tiles
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileUnblock,
                in_granularity: TILE_SIZE,
                out_granularity: TILE_SIZE,
                rank: 2,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));
        let mut ub_msgs = Vec::new();
        for idx in 0..(b_hidden * TILE_SIZE) {
            let mut tile = Tile::zero();
            for r in 0..TILE_SIZE {
                for c in 0..TILE_SIZE {
                    tile.vals[r * TILE_SIZE + c] = ((idx << 8) | (r * TILE_SIZE + c)) as i64;
                }
            }
            let st = if idx == b_hidden * TILE_SIZE - 1 {
                2
            } else if idx % TILE_SIZE == TILE_SIZE - 1 {
                1
            } else {
                0
            };
            ub_msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
        }
        ub_msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));
        let ub_out = feed_and_drain(&mut sim, ub_msgs);
        assert_eq!(ub_out.len(), b_hidden * TILE_SIZE + 1);
        for idx in 0..(b_hidden * TILE_SIZE) {
            let b = idx / TILE_SIZE;
            let row_in_blk = idx % TILE_SIZE;
            let exp_st = if idx == b_hidden * TILE_SIZE - 1 {
                2
            } else if idx % TILE_SIZE == TILE_SIZE - 1 {
                1
            } else {
                0
            };
            if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &ub_out[idx].body {
                assert_eq!(*st, exp_st);
                for t in 0..TILE_SIZE {
                    for c in 0..TILE_SIZE {
                        let exp = (((b * TILE_SIZE + t) << 8) | (row_in_blk * TILE_SIZE + c)) as i64;
                        assert_eq!(got.vals[t * TILE_SIZE + c], exp);
                    }
                }
            } else {
                panic!("unexpected unblock msg at {idx}");
            }
        }
    }

    #[test]
    fn retile_split_cols_slot_mode_transposes_and_sets_st_ge_2() {
        let mut sim = Simulation::new();
        let (mu, ins, outs) = build(&mut sim);
        let split_g_out = (TILE_SIZE / 4).max(1);
        let slices_per_tile = TILE_SIZE / split_g_out;
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileSplitCols,
                in_granularity: TILE_SIZE,
                out_granularity: split_g_out,
                rank: 0,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));

        let input_sts = [1u8, 3u8];
        let mut msgs = Vec::new();
        for (t, &in_st) in input_sts.iter().enumerate() {
            let mut tile = Tile::zero();
            for r in 0..TILE_SIZE {
                for c in 0..TILE_SIZE {
                    tile.vals[r * TILE_SIZE + c] = ((t << 8) | (r * TILE_SIZE + c)) as i64;
                }
            }
            msgs.push(ChannelMessage::inner(Data::Tile(tile), in_st, 0, 0, gid()));
        }
        msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

        let mut idx = 0usize;
        let mut out = Vec::new();
        for _ in 0..400 {
            if idx < msgs.len() && ins[0].not_full() {
                ins[0].enq(msgs[idx].clone());
                ins[0].commit();
                idx += 1;
            }
            if outs[1].not_empty() {
                let m = outs[1].first();
                outs[1].deq();
                outs[1].commit();
                let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
                out.push(m);
                if is_end {
                    break;
                }
            }
            sim.run(1);
        }

        assert_eq!(out.len(), input_sts.len() * slices_per_tile + 1);
        for i in 0..(input_sts.len() * slices_per_tile) {
            let src_t = i / slices_per_tile;
            let slice = i % slices_per_tile;
            let last_slice = slice == slices_per_tile - 1;
            let exp_st = if last_slice { input_sts[src_t].max(2) } else { 2 };
            if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out[i].body {
                assert_eq!(*st, exp_st, "slice {i} st mismatch");
                for k in 0..split_g_out {
                    let orig_c = slice * split_g_out + k;
                    for orig_r in 0..TILE_SIZE {
                        let exp = ((src_t << 8) | (orig_r * TILE_SIZE + orig_c)) as i64;
                        assert_eq!(
                            got.vals[k * TILE_SIZE + orig_r],
                            exp,
                            "slice {i} ({k},{orig_r})"
                        );
                    }
                }
            } else {
                panic!("unexpected split_cols msg at {i}");
            }
        }
        assert!(matches!(
            out.last().unwrap().body,
            ChannelMessageBody::Inner((_, _, 1, _))
        ));
    }

    #[test]
    fn retile_accum2d_rank3_and_rank4_multi_col() {
        let mut sim = Simulation::new();
        let (mu, ins, outs) = build(&mut sim);
        let feed_and_drain = |sim: &mut Simulation, msgs: Vec<ChannelMessage>| -> Vec<ChannelMessage> {
            let mut idx = 0usize;
            let mut got = Vec::new();
            for _ in 0..1000 {
                if idx < msgs.len() && ins[0].not_full() {
                    ins[0].enq(msgs[idx].clone());
                    ins[0].commit();
                    idx += 1;
                }
                if outs[1].not_empty() {
                    let m = outs[1].first();
                    outs[1].deq();
                    outs[1].commit();
                    let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
                    got.push(m);
                    if is_end {
                        return got;
                    }
                }
                sim.run(1);
            }
            got
        };

        // 1. rank == 3, g_in = 4 (or 1), g_out = TILE_SIZE, 2 columns per row-group.
        // Batch 0: full TILE_SIZE rows (last beat st=2 -> out_2d_st=0).
        // Batch 1: partial 1 row-group (last beat st=3 -> out_2d_st=2).
        let g_in = if TILE_SIZE >= 4 { 4 } else { 1 };
        let groups_per_tile = TILE_SIZE / g_in;
        let n_cols = 2usize;
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileAccumRows,
                in_granularity: g_in,
                out_granularity: TILE_SIZE,
                rank: 3,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));

        let mut msgs = Vec::new();
        for row_grp in 0..(groups_per_tile + 1) {
            for col in 0..n_cols {
                let mut tile = Tile::zero();
                for k in 0..g_in {
                    for c in 0..TILE_SIZE {
                        tile.vals[k * TILE_SIZE + c] =
                            (((row_grp * g_in + k) << 8) | (col << 4) | c) as i64;
                    }
                }
                let st = if col == n_cols - 1 {
                    if row_grp == groups_per_tile { 3 } else { 2 }
                } else {
                    0
                };
                msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
            }
        }
        msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

        let out = feed_and_drain(&mut sim, msgs);
        assert_eq!(out.len(), 2 * n_cols + 1);
        for batch in 0..2 {
            let valid_rows = if batch == 0 { TILE_SIZE } else { g_in };
            let base_row = batch * TILE_SIZE;
            for col in 0..n_cols {
                let idx = batch * n_cols + col;
                let exp_st = if col == n_cols - 1 {
                    if batch == 1 { 2 } else { 0 }
                } else {
                    0
                };
                if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out[idx].body {
                    assert_eq!(*st, exp_st, "accum2d rank3 batch={batch} col={col}");
                    for r in 0..TILE_SIZE {
                        for c in 0..TILE_SIZE {
                            let exp = if r < valid_rows {
                                (((base_row + r) << 8) | (col << 4) | c) as i64
                            } else {
                                0
                            };
                            assert_eq!(got.vals[r * TILE_SIZE + c], exp);
                        }
                    }
                } else {
                    panic!("unexpected accum2d rank3 msg at {idx}");
                }
            }
        }

        // 2. rank == 4: verify out_2d_st for st=3 (== rank-1 -> keeps 3) and st=4 (== rank -> 3)
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileAccumRows,
                in_granularity: g_in,
                out_granularity: g_in,
                rank: 4,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));
        let mut msgs4 = Vec::new();
        for (batch, &end_st) in [2u8, 3u8, 4u8].iter().enumerate() {
            for col in 0..n_cols {
                let mut tile = Tile::zero();
                tile.vals[0] = (batch * 10 + col) as i64;
                let st = if col == n_cols - 1 { end_st } else { 0 };
                msgs4.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
            }
        }
        msgs4.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));
        let out4 = feed_and_drain(&mut sim, msgs4);
        assert_eq!(out4.len(), 3 * n_cols + 1);
        let exp_batch_sts = [0u8, 3u8, 3u8];
        for (batch, &exp_last_st) in exp_batch_sts.iter().enumerate() {
            for col in 0..n_cols {
                let idx = batch * n_cols + col;
                let exp_st = if col == n_cols - 1 { exp_last_st } else { 0 };
                if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out4[idx].body {
                    assert_eq!(*st, exp_st, "accum2d rank4 batch={batch} col={col}");
                    assert_eq!(got.vals[0], (batch * 10 + col) as i64);
                } else {
                    panic!("unexpected accum2d rank4 msg at {idx}");
                }
            }
        }
    }

    #[test]
    fn retile_split2d_rank0_multi_col_row_order_and_st() {
        let mut sim = Simulation::new();
        let (mu, ins, outs) = build(&mut sim);
        let g_in = (TILE_SIZE / 2).max(1);
        let n_cols = 2usize;
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileSplitRows,
                in_granularity: g_in,
                out_granularity: 1,
                rank: 0,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));

        // Two tile-rows, each with 2 column tiles.
        // Tile-row 0 ends with st=1; tile-row 1 ends with st=3.
        let row_end_sts = [1u8, 3u8];
        let mut msgs = Vec::new();
        for (tr, &end_st) in row_end_sts.iter().enumerate() {
            for col in 0..n_cols {
                let mut tile = Tile::zero();
                for r in 0..g_in {
                    for c in 0..TILE_SIZE {
                        tile.vals[r * TILE_SIZE + c] =
                            ((tr << 10) | (col << 8) | (r * TILE_SIZE + c)) as i64;
                    }
                }
                let st = if col == n_cols - 1 { end_st } else { 0 };
                msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
            }
        }
        msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

        let mut idx = 0usize;
        let mut out = Vec::new();
        for _ in 0..1000 {
            if idx < msgs.len() && ins[0].not_full() {
                ins[0].enq(msgs[idx].clone());
                ins[0].commit();
                idx += 1;
            }
            if outs[1].not_empty() {
                let m = outs[1].first();
                outs[1].deq();
                outs[1].commit();
                let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
                out.push(m);
                if is_end {
                    break;
                }
            }
            sim.run(1);
        }

        assert_eq!(out.len(), row_end_sts.len() * g_in * n_cols + 1);
        let mut pos = 0usize;
        for (tr, &end_st) in row_end_sts.iter().enumerate() {
            for r in 0..g_in {
                let last_row = r == g_in - 1;
                for col in 0..n_cols {
                    let last_col = col == n_cols - 1;
                    let exp_st = if last_col {
                        if last_row { end_st } else { end_st.min(2) }
                    } else {
                        0
                    };
                    if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out[pos].body {
                        assert_eq!(*st, exp_st, "split2d tr={tr} r={r} col={col}");
                        for c in 0..TILE_SIZE {
                            let exp = ((tr << 10) | (col << 8) | (r * TILE_SIZE + c)) as i64;
                            assert_eq!(got.vals[c], exp);
                        }
                        for rr in 1..TILE_SIZE {
                            for c in 0..TILE_SIZE {
                                assert_eq!(got.vals[rr * TILE_SIZE + c], 0);
                            }
                        }
                    } else {
                        panic!("unexpected split2d msg at {pos}");
                    }
                    pos += 1;
                }
            }
        }
        assert!(matches!(
            out.last().unwrap().body,
            ChannelMessageBody::Inner((_, _, 1, _))
        ));
    }

    #[test]
    fn retile_mem_stage_ragged_partial_batch_end_token_no_panic() {
        let mut sim = Simulation::new();
        let (mu, ins, outs) = build(&mut sim);
        mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
            RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 1,
                mode: RetileOpMode::RetileReblock,
                in_granularity: TILE_SIZE,
                out_granularity: TILE_SIZE,
                rank: 2,
                block_tiles: TILE_SIZE,
                repeat_count: 1,
            },
        )));

        // Token 0 has 3 hidden tiles (st=0,0,1); Token 1 has only 1 hidden tile (st=0)
        // followed immediately by EndToken — previously panicked with index out of bounds.
        let mut msgs = Vec::new();
        for (i, st) in [0u8, 0, 1, 0].into_iter().enumerate() {
            let mut tile = Tile::zero();
            tile.vals[0] = (i + 1) as i64;
            msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
        }
        msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

        let mut idx = 0usize;
        let mut saw_end = false;
        for _ in 0..1000 {
            if idx < msgs.len() && ins[0].not_full() {
                ins[0].enq(msgs[idx].clone());
                ins[0].commit();
                idx += 1;
            }
            if outs[1].not_empty() {
                let m = outs[1].first();
                outs[1].deq();
                outs[1].commit();
                if matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _))) {
                    saw_end = true;
                    break;
                }
            }
            sim.run(1);
        }
        assert!(saw_end, "ragged partial batch should flush cleanly to EndToken");
    }
}
