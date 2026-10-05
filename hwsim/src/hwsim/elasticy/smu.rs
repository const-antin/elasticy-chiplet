//! PMU — Pattern Memory Unit (`src/SMU/`).
//!
//! Behavioural model of `mkBSV_PMU`'s core data path:
//!
//! - **Store**: incoming tiles are appended to the in-progress stream. When a
//!   tile arrives whose stop token reaches the configured `rank`
//!   (`processStopToken` emits), the stream is finalised, assigned a virtual
//!   pointer (token), and the token is emitted on `token_out`.
//! - **Virtual pointer indirection**: tokens are opaque `VirtualPointer`s mapping
//!   to stored streams via a translation table (`store`), exactly as the BSV
//!   `virtual_to_physical` table decouples logical identity from physical
//!   location.
//! - **Load**: a token arriving on `token_in` triggers read-back of the stored
//!   stream onto `data_out`, replaying the original `(tile, stop, end)` sequence
//!   (optionally `self_loop_repeat` times).
//! - **Accumulation RMW**: when `accum_rank` is set, an incoming tile is
//!   element-wise added into the matching stored tile rather than appended.
//!
//! The three-tier storage hierarchy (on-chip BRAM -> neighbor PMU -> off-chip
//! DRAM), eviction chains, inter-PMU NoC and credit gating are abstracted: the
//! store has unbounded behavioural capacity, preserving the architectural
//! invariant that "the PMU never stops accepting data". Physical tiering and
//! the mesh transport are provided by the [`crate::interconnect`] model and the
//! off-chip credit arbiter in [`crate::scheduler`].

use super::configs::{BufferizeConfig, ParallelConfig, ParallelMode};
use super::types::{
    add_tile, sat_sub_tile_st, ChannelMessage, ChannelMessageBody, Data, GlobalPortID, StopToken,
    Tile, TileSt,
};
use bsv_runtime::{Fifo, Module};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::collections::VecDeque;
use std::rc::Rc;

type StreamElem = (Tile, StopToken, u8, TileSt);

/// `drainTileSt` (`src/SMU/BSV_PMU.bsv:94`): adjusts a stored tile's t_st on
/// read-back when the token loop promotes a logical level. `dealloc` is true
/// only on the pass that actually frees the stream (the final
/// `self_loop_repeat` iteration); `token_st` is the read-request token's own
/// stop token.
fn drain_tile_st(
    promotes: bool,
    dealloc: bool,
    rank: StopToken,
    token_st: StopToken,
    t_st_in: TileSt,
) -> TileSt {
    let thr = sat_sub_tile_st(rank, 2);
    if promotes && dealloc && t_st_in >= thr {
        sat_sub_tile_st(rank + token_st, 2)
    } else if promotes && t_st_in >= thr {
        thr
    } else {
        t_st_in
    }
}

/// The parallel head-capture rank (`BSV_PMU.bsv` phase7_store/phase8_issue_load_rsp):
/// 1 for `Linear_To_Blocked` (a row boundary), 2 for `Blocked_To_Linear` (a
/// sub-block boundary). Fixed by the mode, independent of the configured
/// `BufferizeConfig.rank` -- BSV ignores `rank` for parallel store gating
/// entirely (using this instead), reserving `rank` for the self-loop-repeat
/// section boundary on read-back.
fn eff_rank(mode: ParallelMode) -> StopToken {
    match mode {
        ParallelMode::LinearToBlocked => 1,
        ParallelMode::BlockedToLinear => 2,
    }
}

/// How many separate `eff_rank`-gated head boundaries (rows for L2B,
/// sub-blocks for B2L) must arrive before one matrix is complete (BSV's
/// `heads_per_mg * rg_parallel_m`, `BSV_PMU.bsv` phase7_store).
fn heads_per_matrix(cfg: &ParallelConfig) -> usize {
    let per_mgroup = match cfg.mode {
        ParallelMode::LinearToBlocked => cfg.rows_per_mgroup,
        ParallelMode::BlockedToLinear => cfg.n,
    };
    per_mgroup as usize * cfg.m as usize
}

/// Reorders a finalized stream between row-major ("linear") and blocked
/// order for parallel read-back (`Maybe#(ParallelConfig) parallel` in
/// `BufferizeConfig`), mirroring the head-capture/replay traversal in
/// `BSV_PMU.bsv`'s parallel read path (`rg_parallel_active`,
/// `rg_parallel_linear_to_blocked`, `phase8_issue_load_rsp`).
///
/// This models the LOGICAL permutation only: the real hardware distributes
/// rows/chunks across a mesh of PMUs and chases per-row "heads" across
/// neighbors (out of scope here, per the module's existing single-PMU,
/// no-neighbor simplification). Since the whole stream already lives in one
/// `Vec`, the mesh machinery collapses to a plain reindex over a logical
/// `rows x cols` grid (`rows = m * rows_per_mgroup`, `cols = n *
/// cols_per_chunk`). `LinearToBlocked` walks a row-major-stored stream out in
/// blocked order (mgroup, then chunk-column, then row-in-mgroup, then
/// tile-in-chunk), re-deriving stop tokens at each nesting boundary exactly
/// as `phase8_issue_load_rsp` does. `BlockedToLinear` is implemented as its
/// exact inverse permutation (a stream already stored in that blocked shape,
/// walked back out row-major) — the two modes are declared complements in
/// BSV, and a mesh-specific literal port of the B2L read isn't meaningful for
/// a single, neighborless PMU.
///
/// The block-local nesting above tops out at st=4 (L2B) / st=2 (B2L) — it has
/// no way to see dimensions ABOVE this one retiled matrix. `outer_boost`
/// re-sums those from the raw stop token of the tile that completed this
/// matrix (`stream.last()`, BSV's `store_st`/`rg_par_matrix_head_st`): BSV
/// reduces it by `eff_rank` once at store time (a token's own stop level is
/// always relative to whatever rank finalized it) and again at read time
/// (`outer_boost`, phase8_issue_load_rsp) — the same two-step reduction, just
/// derived directly from the raw value here since this model stores the
/// whole matrix in one shot instead of chasing per-row heads.
///
/// `head_override`, when `Some((head_st, last_end))`, replaces the
/// `stream.last()`-derived `(head_st, last_end)` pair above. Used exclusively
/// by the combined parallel+accumulate store path (BSV's "PmuThenScatter"):
/// there, the value that plays the role of `rg_par_matrix_head_st` at read
/// time is `drain_st` (`raw stop token of the tile that closed the final
/// reduce copy - accum_rank + 2`), computed in `phase7_accum_drain_rsp` from
/// a *different* tile (the accumulate drain's own closing tile) than
/// whichever tile happened to close the fill copy, and BSV only reduces it
/// by `eff_rank` ONCE more at read time (it's already a once-reduced value,
/// unlike a truly raw stop token). The caller compensates by passing
/// `drain_st + eff_rank(mode)` so this function's existing two-subtraction
/// `outer_boost` math (unchanged here) reproduces BSV's single subtraction
/// without needing a second code path. All other (non-accum) callers pass
/// `None` and get exactly today's `stream.last()`-derived behavior.
fn retile(
    stream: &[StreamElem],
    cfg: &ParallelConfig,
    head_override: Option<(StopToken, u8)>,
) -> Vec<StreamElem> {
    let (n, m, rows_per_mgroup, cols_per_chunk) = (
        cfg.n as usize,
        cfg.m as usize,
        cfg.rows_per_mgroup as usize,
        cfg.cols_per_chunk as usize,
    );
    if n == 0 || m == 0 || rows_per_mgroup == 0 || cols_per_chunk == 0 {
        return stream.to_vec();
    }
    let rows = m * rows_per_mgroup;
    let cols = n * cols_per_chunk;
    let total = rows * cols;
    if total == 0 || total != stream.len() {
        // Shape doesn't match the stored stream -- leave unretiled rather
        // than misindex on a malformed config.
        return stream.to_vec();
    }

    // `l2b_order[p]` = source row-major index read at Linear_To_Blocked
    // output position `p`; `l2b_st[p]` = that position's re-derived stop
    // token.
    let mut l2b_order = Vec::with_capacity(total);
    let mut l2b_st = Vec::with_capacity(total);
    for mgroup in 0..m {
        let last_mg = mgroup + 1 == m;
        for chunk_col in 0..n {
            let last_cc = chunk_col + 1 == n;
            for row_in_mgroup in 0..rows_per_mgroup {
                let last_head = row_in_mgroup + 1 == rows_per_mgroup;
                let row = mgroup * rows_per_mgroup + row_in_mgroup;
                for tile_in_chunk in 0..cols_per_chunk {
                    let last_tic = tile_in_chunk + 1 == cols_per_chunk;
                    let col = chunk_col * cols_per_chunk + tile_in_chunk;
                    let st: StopToken = if last_tic && last_head && last_cc && last_mg {
                        4
                    } else if last_tic && last_head && last_cc {
                        3
                    } else if last_tic && last_head {
                        2
                    } else if last_tic {
                        1
                    } else {
                        0
                    };
                    l2b_order.push(row * cols + col);
                    l2b_st.push(st);
                }
            }
        }
    }

    let (head_st, last_end) = match head_override {
        Some((hs, le)) => (hs, le),
        None => (
            stream.last().map(|e| e.1).unwrap_or(0),
            stream.last().map(|e| e.2).unwrap_or(0),
        ),
    };
    let er = eff_rank(cfg.mode);
    let outer_boost = head_st.saturating_sub(er).saturating_sub(er);

    match cfg.mode {
        ParallelMode::LinearToBlocked => l2b_order
            .iter()
            .zip(l2b_st.iter())
            .enumerate()
            .map(|(p, (&src, &st))| {
                let (tile, _, _, t_st) = &stream[src];
                let last = p + 1 == total;
                let end = if last { last_end } else { 0 };
                let st = if last { st + outer_boost } else { st };
                (tile.clone(), st, end, *t_st)
            })
            .collect(),
        ParallelMode::BlockedToLinear => {
            // Invert: `inv[j]` is the stored (blocked-order) index holding
            // row-major position `j`.
            let mut inv = vec![0usize; total];
            for (p, &src) in l2b_order.iter().enumerate() {
                inv[src] = p;
            }
            (0..total)
                .map(|out_pos| {
                    let (tile, _, _, t_st) = &stream[inv[out_pos]];
                    let last = out_pos + 1 == total;
                    let end_of_row = (out_pos % cols) + 1 == cols;
                    let st: StopToken = if last {
                        2 + outer_boost
                    } else if end_of_row {
                        1
                    } else {
                        0
                    };
                    let end = if last { last_end } else { 0 };
                    (tile.clone(), st, end, *t_st)
                })
                .collect()
        }
    }
}

/// Scatter-phase (Blocked_To_Linear un-blocking) row-cut threshold used by
/// the combined parallel+accumulate store path: a row closes whenever an
/// accum-reduced tile's own stop token reaches this rank. Fixed at 1,
/// mirroring `elasticy-integrated`'s `hwsim/src/hwsim/hwsim-df/buffer.rs`
/// (`RetileConfig.rank` for the scatter/`inverse: true` direction, per
/// `passes/downtiler.rs`'s real construction pattern for this role) --
/// distinct from `BufferizeConfig.rank`, which plays no part in this path.
const SCATTER_RETILE_RANK: StopToken = 1;

/// Emits ready `n_heads`-row blocks from `row_chains` into `sink`, applying
/// hwsim-df's scatter (Blocked_To_Linear inverse-retile) stop-token
/// transform (`BufferNode::try_retile_emit_pending_into`'s `is_inverse`
/// branch, ported verbatim): each stored tile's own stop token is reused,
/// shifted down by 3 (or by 2 -- `-3` then `+1` -- at a block's trailing
/// row) to undo the two extra nesting levels a prior blocking/gather stage
/// added. Unlike `retile`'s Blocked_To_Linear branch (purely positional,
/// single whole-stream `outer_boost`), this preserves whatever outer
/// nesting each individual accum-reduced tile's own stop token carries --
/// required because the combined parallel+accumulate path's reduce groups
/// don't align with a single fixed-size matrix (see `State::accum_buf`
/// doc). A block is only emitted once it's full AND rows exist beyond it
/// (so it's known not to be the trailing partial block), or when
/// `finalize` is set (the stream's last tile has arrived).
fn scatter_emit_pending(
    row_chains: &[Vec<StreamElem>],
    emit_row_start: &mut usize,
    n_heads: usize,
    burst: usize,
    sink: &mut Vec<StreamElem>,
    finalize: bool,
) {
    if n_heads == 0 || burst == 0 {
        return;
    }
    loop {
        let total_rows = row_chains.len();
        let row_start = *emit_row_start;
        if row_start >= total_rows {
            break;
        }
        let block_size = (total_rows - row_start).min(n_heads);
        let have_full = block_size == n_heads;
        let have_more_after = row_start + block_size < total_rows;
        if !((have_full && have_more_after) || finalize) {
            break;
        }
        let n_cols = row_chains[row_start].len();
        let mut col_start = 0;
        while col_start < n_cols {
            let burst_in_block = (n_cols - col_start).min(burst);
            for head in 0..block_size {
                let row = row_start + head;
                let last_in_block_row = head + 1 == block_size;
                for b in 0..burst_in_block {
                    let col = col_start + b;
                    let (tile, orig_st, orig_end, t_st) = &row_chains[row][col];
                    let stop = if last_in_block_row {
                        orig_st.saturating_sub(3).saturating_add(1)
                    } else {
                        orig_st.saturating_sub(3)
                    };
                    sink.push((tile.clone(), stop, *orig_end, *t_st));
                }
            }
            col_start += burst;
        }
        *emit_row_start += block_size;
    }
}

struct State {
    cfg: Option<BufferizeConfig>,
    /// In-progress store stream.
    building: Vec<StreamElem>,
    /// Finalised streams, addressed by virtual pointer, paired with an
    /// optional `retile()` `head_override` (`Some` only for streams
    /// finalized via the combined parallel+accumulate path below; see
    /// `retile`'s doc comment).
    store: HashMap<u64, (Vec<StreamElem>, Option<(StopToken, u8)>)>,
    next_token: u64,
    /// Read-back queue currently being emitted on `data_out`.
    reading: VecDeque<StreamElem>,
    /// Parallel storage only: how many `eff_rank`-gated head boundaries
    /// (rows for L2B, sub-blocks for B2L) have accumulated into `building`
    /// so far, toward `heads_per_matrix` (BSV's `rg_par_head_in_mgroup` +
    /// `rg_parallel_mgroup_idx`). Reset to 0 once a matrix finalizes.
    par_heads_seen: usize,
    /// Any `accum_rank.is_some()` store path (both the combined
    /// parallel(Blocked_To_Linear)+accumulate store, e.g.
    /// `packed_configs.rs`'s `config_10`/`config_11`, and the plain
    /// non-parallel accumulate store, e.g. `config_12`/`config_13`):
    /// running position-cycling accumulator, ported from
    /// `elasticy-integrated`'s `hwsim/src/hwsim/hwsim-df/buffer.rs`
    /// (`BufferNode::accum_buf` / `accum_ingest`) per the user's explicit
    /// direction to treat that simulator as authoritative. An incoming tile
    /// is RMW-added into `accum_buf[accum_pos]` if that position already
    /// holds a value from an earlier pass through this reduce group's
    /// positions, or pushed as a new position otherwise -- there is no
    /// separate "fill" vs "drain" mode, just a position cursor that wraps at
    /// each pass boundary. See `accum_pos`.
    accum_buf: Vec<StreamElem>,
    /// Current write/RMW position within `accum_buf`. Wraps to 0 whenever
    /// an incoming tile's own stop token reaches the sub-piece threshold
    /// (`accum_rank - 2`), and resets to 0 (with `accum_buf` drained) once
    /// a tile reaches the drain threshold (`accum_rank - 1`) -- mirroring
    /// `BufferNode::accum_pos`/`accum_ingest` exactly.
    accum_pos: usize,
    /// Combined parallel(Blocked_To_Linear)+accumulate store only: tiles
    /// accumulated so far for the row currently being cut out of the
    /// accum-reduced tile stream (`BufferNode::retile_current_row`). A row
    /// closes -- and is pushed onto `row_chains` -- whenever a tile's own
    /// stop token reaches 1, mirroring hwsim-df's fixed scatter-phase
    /// `retile_rank` for this construction (see `downtiler.rs`'s
    /// `RetileConfig{ rank: 1, inverse: true, .. }` for the un-blocking
    /// direction).
    retile_current_row: Vec<StreamElem>,
    /// Combined parallel(Blocked_To_Linear)+accumulate store only: rows
    /// completed so far for the matrix currently being assembled, in
    /// arrival order (`BufferNode::row_chains`). Drained by
    /// `scatter_emit_pending` as soon as a full `rows_per_mgroup`-row block
    /// is available.
    row_chains: Vec<Vec<StreamElem>>,
    /// Combined parallel(Blocked_To_Linear)+accumulate store only: index
    /// into `row_chains` of the next row still needing scatter-emission
    /// (`BufferNode::retile_emit_row_start`).
    retile_emit_row_start: usize,
}

pub struct Pmu {
    st: RefCell<State>,
    id: RefCell<GlobalPortID>,
    pub data_in: Rc<Fifo<ChannelMessage>>,
    pub token_in: Rc<Fifo<ChannelMessage>>,
    pub data_out: Rc<Fifo<ChannelMessage>>,
    pub token_out: Rc<Fifo<ChannelMessage>>,
    /// Read-back path cycle counters, since the last [`Self::reconfigure`] --
    /// diagnostic aid for characterizing a weight/data-supply chain, not part
    /// of the behavioural model itself. `busy`: a tile was actually pushed
    /// onto `data_out` this cycle. `idle_backpressure`: `reading` had a tile
    /// ready but `data_out` was full (downstream/mesh congestion).
    /// `idle_loading`: spent the cycle consuming `token_in` and staging a
    /// freshly loaded stream into `reading` (productive, but not itself a
    /// `data_out` push). `idle_starved`: both `reading` and `token_in` were
    /// empty -- nothing to do, waiting on upstream (the store side, or the
    /// self-loop token round trip).
    readback_busy: Cell<u64>,
    readback_idle_backpressure: Cell<u64>,
    readback_idle_loading: Cell<u64>,
    readback_idle_starved: Cell<u64>,
    /// Cycles where `data_in` already had something waiting at the start of
    /// the cycle vs. was completely empty -- see the comment at the top of
    /// [`Module::eval`]'s body.
    store_input_available: Cell<u64>,
    store_input_starved: Cell<u64>,
}

impl Pmu {
    pub fn new(
        id: GlobalPortID,
        data_in: Rc<Fifo<ChannelMessage>>,
        token_in: Rc<Fifo<ChannelMessage>>,
        data_out: Rc<Fifo<ChannelMessage>>,
        token_out: Rc<Fifo<ChannelMessage>>,
    ) -> Self {
        Pmu {
            st: RefCell::new(State {
                cfg: None,
                building: Vec::new(),
                store: HashMap::new(),
                next_token: 1,
                reading: VecDeque::new(),
                par_heads_seen: 0,
                accum_buf: Vec::new(),
                accum_pos: 0,
                retile_current_row: Vec::new(),
                row_chains: Vec::new(),
                retile_emit_row_start: 0,
            }),
            id: RefCell::new(id),
            data_in,
            token_in,
            data_out,
            token_out,
            readback_busy: Cell::new(0),
            readback_idle_backpressure: Cell::new(0),
            readback_idle_loading: Cell::new(0),
            readback_idle_starved: Cell::new(0),
            store_input_available: Cell::new(0),
            store_input_starved: Cell::new(0),
        }
    }

    /// Retag which `GlobalPortID` this PMU's own emitted tokens/data carry --
    /// mirrors `IoUnit::set_id`/`MetaUnit::set_id`. Must be called on every
    /// reconfigure, since every downstream stage's `matches_id`-style gate
    /// (`Egress`, and `MetaUnit`/`ScalarUnit`'s unconfigured-port passthrough)
    /// drops traffic whose `msg.id.sid` doesn't match the group's
    /// currently-configured `StreamID`.
    pub fn set_id(&self, id: GlobalPortID) {
        *self.id.borrow_mut() = id;
    }

    /// `reconfigure(rank, evict_priority, accum_rank, internal_repeat)`.
    pub fn reconfigure(&self, cfg: Option<BufferizeConfig>) {
        let mut st = self.st.borrow_mut();
        st.cfg = cfg;
        st.building.clear();
        st.reading.clear();
        st.par_heads_seen = 0;
        st.accum_buf.clear();
        st.accum_pos = 0;
        st.retile_current_row.clear();
        st.row_chains.clear();
        st.retile_emit_row_start = 0;
    }

    /// Number of finalised streams currently stored.
    pub fn stored_streams(&self) -> usize {
        self.st.borrow().store.len()
    }

    /// `(busy, idle_backpressure, idle_loading, idle_starved)` -- see the
    /// field docs on `readback_busy` etc. for exactly what each counts.
    /// Diagnostic aid, not reset by [`Self::reconfigure`] (this PMU's store
    /// persists across reconfigures too -- see the module doc).
    pub fn readback_utilization(&self) -> (u64, u64, u64, u64) {
        (
            self.readback_busy.get(),
            self.readback_idle_backpressure.get(),
            self.readback_idle_loading.get(),
            self.readback_idle_starved.get(),
        )
    }

    /// `(available, starved)` -- see `store_input_available`/`store_input_starved`.
    pub fn store_input_availability(&self) -> (u64, u64) {
        (
            self.store_input_available.get(),
            self.store_input_starved.get(),
        )
    }
}

impl Module for Pmu {
    fn eval(&self) {
        let mut st = self.st.borrow_mut();
        let cfg = match st.cfg.clone() {
            Some(c) => c,
            None => return,
        };

        // Store-side supply check (diagnostic only, doesn't affect
        // behaviour): whether *anything* had arrived on `data_in` by the
        // start of this cycle, regardless of whether the store path below
        // manages to consume it this same cycle. Distinguishes "upstream
        // hasn't delivered yet" from "delivered, but something downstream of
        // here is the slow part".
        if self.data_in.not_empty() {
            self.store_input_available
                .set(self.store_input_available.get() + 1);
        } else {
            self.store_input_starved
                .set(self.store_input_starved.get() + 1);
        }

        // ---- Read-back path: drain the active read stream to data_out. ----
        if !st.reading.is_empty() {
            if self.data_out.not_full() {
                let (tile, stop, end, t_st) = st.reading.pop_front().unwrap();
                self.data_out.enq(ChannelMessage::inner(
                    Data::Tile(tile),
                    stop,
                    end,
                    t_st,
                    *self.id.borrow(),
                ));
                self.readback_busy.set(self.readback_busy.get() + 1);
            } else {
                self.readback_idle_backpressure
                    .set(self.readback_idle_backpressure.get() + 1);
            }
        } else if self.token_in.not_empty() {
            // Accept a read-back token and load the referenced stream.
            let tok_msg = self.token_in.first();
            if let ChannelMessageBody::Inner((Data::Ref((tok, dealloc_ref)), token_st, _, _)) =
                &tok_msg.body
            {
                // A read-back token *consumes* its stream unless it explicitly
                // asks to keep it. `Ref`'s second field is that deallocate flag
                // (`types::RefT`), which this ignored -- it always cloned, so a
                // stream was never freed and a token presented twice replayed
                // it again, re-emitting the stream's end token. A duplicated
                // end makes the consumer believe the stream finished, so it
                // terminates early and stops draining, deadlocking everything
                // upstream (attention's g7 -> g15 -> 21-group tail).
                //
                // dfsim's `BufferNode` does exactly this
                // (`buffer.rs`: `if d.dealloc { self.buffers.remove(&d.id) }
                // else { self.buffers.get(&d.id) }`) and defaults `Ref.dealloc`
                // to `true`. Match that: consume by default, keep only when the
                // token says to.
                let keep = !*dealloc_ref;
                let taken = if keep {
                    st.store.get(tok).cloned()
                } else {
                    st.store.remove(tok)
                };
                if let Some((stream, head_override)) = taken {
                    let is_parallel = cfg.parallel.is_some();
                    let retiled = match &cfg.parallel {
                        Some(pcfg) => retile(&stream, pcfg, head_override),
                        None => stream,
                    };
                    let repeats = cfg.self_loop_repeat.max(1) as usize;
                    if is_parallel {
                        // Parallel read-back only (BSV_PMU.bsv
                        // phase8_issue_load_rsp's `rg_pr_saved_reading`
                        // branch): the retiled stream is cut into sections at
                        // each tile whose own stop token reaches the
                        // self-loop's rank (an mgroup boundary, or the outer
                        // matrix boundary if `rank` sits there instead) --
                        // BSV replays each such section `self_loop_repeat`
                        // times immediately, independently, before moving on
                        // to the next section, rather than replaying the
                        // whole retiled stream as one atomic block. When
                        // `rank` coincides with the outer matrix boundary
                        // there's only one section and the two behave
                        // identically; when `rank` sits at an intermediate
                        // mgroup boundary (as in `packed_configs.rs`'s real
                        // PMU0-3 configs) they diverge.
                        let mut start = 0;
                        for (idx, (_, tstop, _, _)) in retiled.iter().enumerate() {
                            let is_last_tile = idx + 1 == retiled.len();
                            if *tstop >= cfg.rank || is_last_tile {
                                let section = &retiled[start..=idx];
                                for pass in 0..repeats {
                                    // Only the final repeat pass "deallocates"
                                    // (drainTileSt's dealloc semantics) --
                                    // earlier passes replay without collapsing
                                    // the promoted logical level.
                                    let dealloc = pass + 1 == repeats;
                                    for (tile, tstop, tend, t_st_in) in section.iter().cloned() {
                                        let t_st_out = drain_tile_st(
                                            cfg.token_promotes_t_st_level,
                                            dealloc,
                                            cfg.rank,
                                            *token_st,
                                            t_st_in,
                                        );
                                        // Cross-validated against
                                        // `elasticy-integrated`'s
                                        // `hwsim/src/hwsim/hwsim-df/buffer.rs`
                                        // (`BufferNode`'s fused `GatherThenPmu`
                                        // path: `materialize_drains` +
                                        // `ref_message_for_repeat`). A section
                                        // whose own stop token reaches the
                                        // self-loop's rank is this section's
                                        // terminator; ITS token-relative level
                                        // is `0` on every non-final replay
                                        // pass (each pass is a fresh Ref
                                        // carrying `st=0` until the LAST
                                        // pass), so the terminator's emitted
                                        // stop token is FLATTENED down to
                                        // exactly `cfg.rank` on every pass but
                                        // the last, discarding whatever
                                        // outer-nesting excess its own
                                        // (possibly outer-boosted) `tstop`
                                        // carried -- that excess only
                                        // resurfaces on the final pass, via
                                        // `rg_repeat_promotes`'s `+1` applied
                                        // to the tile's real `tstop`. Interior
                                        // (non-terminator) tiles of the
                                        // section are unaffected on every
                                        // pass (BSV/hwsim-df both pass those
                                        // through unchanged regardless of
                                        // pass). `self_loop_promotes=false`
                                        // disables this whole transform:
                                        // every pass replays the section's
                                        // natural retiled stop tokens as-is,
                                        // an intentionally identical replay
                                        // with no logical-iteration marking.
                                        let is_terminator = tstop >= cfg.rank;
                                        let stop_out = if !cfg.self_loop_promotes {
                                            tstop
                                        } else if dealloc {
                                            if is_terminator {
                                                tstop.saturating_add(1)
                                            } else {
                                                tstop
                                            }
                                        } else if is_terminator {
                                            cfg.rank
                                        } else {
                                            tstop
                                        };
                                        // The stream's end token belongs to the LAST emission of the
                                        // last replay pass of the *deallocating* read-back.
                                        // `dealloc` covers the pass; `!keep` covers the token --
                                        // a repeated token's non-final copies carry
                                        // `Ref.dealloc = false` (see `RepeatRef`/`RepeatStatic`,
                                        // and dfsim's `ref_message_for_repeat`) and must replay
                                        // the data without terminating the stream. dfsim gates the
                                        // same way (`buffer.rs`: `if last_tile && d.dealloc`).
                                        let end_out = if dealloc && !keep { tend } else { 0 };
                                        st.reading.push_back((tile, stop_out, end_out, t_st_out));
                                    }
                                }
                                start = idx + 1;
                            }
                        }
                    } else {
                        let last_idx = retiled.len().saturating_sub(1);
                        for pass in 0..repeats {
                            let dealloc = pass + 1 == repeats;
                            for (idx, (tile, tstop, tend, t_st_in)) in
                                retiled.iter().cloned().enumerate()
                            {
                                let t_st_out = drain_tile_st(
                                    cfg.token_promotes_t_st_level,
                                    dealloc,
                                    cfg.rank,
                                    *token_st,
                                    t_st_in,
                                );
                                // One end token for the whole replay, not one per
                                // pass — same guard the parallel path applies
                                // above. Leaking an end on a non-final pass makes
                                // the consumer believe the stream finished, so it
                                // terminates early and stops draining, and
                                // everything still pushing into it deadlocks.
                                // The stream's end token belongs to the LAST emission of the
                                        // last replay pass of the *deallocating* read-back.
                                        // `dealloc` covers the pass; `!keep` covers the token --
                                        // a repeated token's non-final copies carry
                                        // `Ref.dealloc = false` (see `RepeatRef`/`RepeatStatic`,
                                        // and dfsim's `ref_message_for_repeat`) and must replay
                                        // the data without terminating the stream. dfsim gates the
                                        // same way (`buffer.rs`: `if last_tile && d.dealloc`).
                                        let end_out = if dealloc && !keep { tend } else { 0 };
                                // The replayed chunk's LAST stop token is
                                // rewritten from the read request rather than
                                // replayed verbatim: it is the chunk's
                                // terminator, so its level must describe where
                                // this replay sits in the token loop, not where
                                // the tile sat when it was stored. dfsim's
                                // `BufferNode::materialize_drains` is the
                                // reference:
                                //
                                //   st_out = if last && dealloc { rank + token_st }
                                //            else if last       { rank }
                                //            else               { t.st }
                                //
                                // Replaying `tstop` verbatim (as this did) never
                                // marks the outer level the token loop adds, so
                                // everything downstream sees a stop-token
                                // hierarchy one level too shallow -- and every
                                // accumulating Bufferize below, which drains at
                                // `accum_rank - 1`, never reaches its threshold.
                                // That is attention's stall: the graph ran, the
                                // mesh went idle, and 21 of 52 groups never
                                // finished.
                                //
                                // `dealloc && !keep` is the same "final emission
                                // of the final pass" condition `end_out` uses, so
                                // the promoted terminator and the end token land
                                // together, as in dfsim.
                                //
                                // Only promoting repeats add a level. A closed
                                // identity loop also uses count=1 internally,
                                // but preserves the original stop hierarchy.
                                // A promoting replay folds an external
                                // `RepeatStatic` on the token loop into
                                // this PMU. dfsim keeps that node, and its `Ref`
                                // handling (`repeat_static.rs`, mirrored by
                                // `ref_message_for_repeat`) bumps the final
                                // copy's `st` by one while zeroing the others --
                                // folding the node away has to reproduce that
                                // bump. With nothing folded (the loop runs
                                // through a real `RepeatRef` meta-unit, e.g.
                                // attention's g7) the arriving Ref already
                                // carries the bumped `st`, and adding another
                                // would double-count.
                                let folded_repeat_bump =
                                    if cfg.self_loop_repeat > 0 && cfg.self_loop_promotes { 1 } else { 0 };
                                let is_last = idx == last_idx;
                                let stop_out = if !is_last {
                                    tstop
                                } else if dealloc && !keep {
                                    cfg.rank
                                        .saturating_add(*token_st)
                                        .saturating_add(folded_repeat_bump)
                                } else {
                                    cfg.rank
                                };
                                st.reading.push_back((tile, stop_out, end_out, t_st_out));
                            }
                        }
                    }
                }
            }
            self.token_in.deq();
            self.readback_idle_loading
                .set(self.readback_idle_loading.get() + 1);
        } else {
            self.readback_idle_starved
                .set(self.readback_idle_starved.get() + 1);
        }

        // ---- Store path: append incoming tiles, emit token on rank boundary. ----
        if self.data_in.not_empty() {
            let msg = self.data_in.first();
            if let ChannelMessageBody::Inner((Data::Tile(t), stp, end, t_st_in)) = &msg.body {
                // Combined parallel(Blocked_To_Linear) + accumulate store
                // (`packed_configs.rs`'s `config_10`/`config_11`): K copies
                // of an already-blocked matrix are summed position-by-
                // position, then the reduced result is un-blocked
                // (scattered) back to row-major order. This is a distinct
                // third path from the two below -- neither the plain
                // parallel path (no accum_rank) nor the non-parallel accum
                // path (single running accumulator, no positional structure
                // to preserve) is touched by it.
                //
                // Ported directly from `elasticy-integrated`'s
                // `hwsim/src/hwsim/hwsim-df/buffer.rs` (`BufferNode`'s fused
                // `PmuThenScatter` mode: `accum_ingest` + `retile_ingest` +
                // `try_retile_emit_pending_into`), per the user's explicit
                // direction to treat that simulator as authoritative for
                // Linear_To_Blocked/Blocked_To_Linear behavior. This
                // replaces an earlier from-scratch "fill pass records
                // positions, drain pass RMW-adds, then one whole-matrix
                // `retile()` call with a single `head_override`" design: that
                // design's fill/drain toggle assumed reduce groups align
                // with fixed `rows_per_mgroup*cols_per_chunk`-sized
                // sub-blocks, which real upstream producers (e.g. PMU0's own
                // `Linear_To_Blocked` + `self_loop_repeat` replay) don't
                // respect -- a replayed section can itself span multiple
                // such sub-blocks, desynchronizing the fill/drain toggle
                // mid-section. hwsim-df's model instead cycles a single
                // position counter (`accum_pos`) purely off each incoming
                // tile's own stop token, with no separate fill/drain mode,
                // which handles arbitrary upstream section sizes correctly,
                // and bypasses `store`/`token_out`/`token_in` entirely
                // (`self_loop_repeat` is always 0 for every real config
                // using this path, making that round trip a no-op) in favor
                // of pushing directly to `st.reading`.
                if let (Some(pcfg), Some(arank)) = (cfg.parallel, cfg.accum_rank) {
                    let stp = *stp;
                    let end = *end;
                    let t_st_in = *t_st_in;

                    // `accum_ingest`'s thresholds: `accum_rank` is one above
                    // the drain point (matching BSV's `rg_accum_rank`); the
                    // sub-piece (pass) boundary sits one below that.
                    let eff = arank.saturating_sub(1);
                    let drain_at = if eff == 0 { 1 } else { eff };
                    let subpiece_at = drain_at.saturating_sub(1);

                    if st.accum_pos < st.accum_buf.len() {
                        let idx = st.accum_pos;
                        st.accum_buf[idx].0 = add_tile(&st.accum_buf[idx].0, t);
                    } else {
                        st.accum_buf.push((t.clone(), stp, end, t_st_in));
                    }

                    if stp >= drain_at {
                        // Drain: this tile closes the current reduce group.
                        // Set the group's own last tile's stop token to
                        // `stp - 1` (one below the raw closing token, same
                        // "once-reduced" convention as the old design's
                        // `drain_st`) and hand the whole reduced chunk to
                        // the scatter retile-ingest phase below.
                        if let Some(last) = st.accum_buf.last_mut() {
                            last.1 = stp.saturating_sub(1);
                            last.2 = end;
                            last.3 = if cfg.accum_reduces_t_st_level {
                                sat_sub_tile_st(t_st_in, 1)
                            } else {
                                t_st_in
                            };
                        }
                        let chunk = std::mem::take(&mut st.accum_buf);
                        st.accum_pos = 0;

                        for elem in chunk {
                            let closes_row = elem.1 >= SCATTER_RETILE_RANK;
                            st.retile_current_row.push(elem);
                            if closes_row {
                                let row = std::mem::take(&mut st.retile_current_row);
                                st.row_chains.push(row);
                            }
                        }

                        let n_heads = pcfg.rows_per_mgroup as usize;
                        let burst = pcfg.cols_per_chunk as usize;
                        let mut ready = Vec::new();
                        let state = &mut *st;
                        scatter_emit_pending(
                            &state.row_chains,
                            &mut state.retile_emit_row_start,
                            n_heads,
                            burst,
                            &mut ready,
                            end != 0,
                        );
                        state.reading.extend(ready);

                        if end != 0 {
                            st.row_chains.clear();
                            st.retile_emit_row_start = 0;
                        }
                    } else if stp >= subpiece_at {
                        st.accum_pos = 0;
                    } else {
                        st.accum_pos += 1;
                    }
                    self.data_in.deq();
                    return;
                }

                // Accumulation RMW (non-parallel only -- the combined
                // parallel+accumulate path above already returned): tiles
                // fold position-by-position into `accum_buf`, exactly like
                // the combined path above minus its parallel-specific
                // scatter/retile step. There is no separate "fill" vs
                // "drain" mode, just a position cursor that wraps at each
                // sub-piece boundary -- this replaces an earlier design that
                // only ever folded into a single running `building.last()`
                // slot, which silently collapsed every position of a
                // multi-element reduce group into one, and finalized on the
                // unrelated `cfg.rank` boundary instead of the accum group's
                // own drain threshold.
                //
                // Ported from `elasticy-integrated`'s
                // `hwsim/src/hwsim/hwsim-df/buffer.rs`
                // (`BufferNode::accum_ingest`, run from its non-fused
                // `accept_all_inputs` path): every drain finalizes the
                // reduced chunk as its own stored stream immediately,
                // regardless of `cfg.rank` -- `cfg.rank` only re-enters when
                // computing the emitted token's own outward stop token
                // (`finalize_chunk`'s `last.st.saturating_sub(buffer_rank)`),
                // same as the ordinary non-accum store path below.
                if cfg.parallel.is_none() {
                    if let Some(arank) = cfg.accum_rank {
                        let stp = *stp;
                        let end = *end;
                        let t_st_in = *t_st_in;

                        let eff = arank.saturating_sub(1);
                        let drain_at = if eff == 0 { 1 } else { eff };
                        let subpiece_at = drain_at.saturating_sub(1);
                        let will_drain = stp >= drain_at;

                        // A drain finalizes a token; stall (without
                        // consuming the tile or touching `accum_buf`) if
                        // there's no room to emit it, mirroring the ordinary
                        // non-accum store path's `token_out` backpressure
                        // below. Non-draining tiles never touch `token_out`,
                        // so they're always accepted, preserving "the PMU
                        // never stops accepting data".
                        if !will_drain || self.token_out.not_full() {
                            if st.accum_pos < st.accum_buf.len() {
                                let idx = st.accum_pos;
                                st.accum_buf[idx].0 = add_tile(&st.accum_buf[idx].0, t);
                            } else {
                                st.accum_buf.push((t.clone(), stp, end, t_st_in));
                            }

                            if will_drain {
                                if let Some(last) = st.accum_buf.last_mut() {
                                    last.1 = stp.saturating_sub(1);
                                    last.2 = end;
                                    last.3 = if cfg.accum_reduces_t_st_level {
                                        sat_sub_tile_st(t_st_in, 1)
                                    } else {
                                        t_st_in
                                    };
                                }
                                let chunk = std::mem::take(&mut st.accum_buf);
                                st.accum_pos = 0;

                                let (last_stp, tok_t_st) =
                                    chunk.last().map(|e| (e.1, e.3)).unwrap_or((stp, t_st_in));
                                let token = st.next_token;
                                st.next_token += 1;
                                st.store.insert(token, (chunk, None));
                                self.token_out.enq(ChannelMessage::inner(
                                    // `true` = this read-back consumes the stream (dfsim's default).
                                    Data::Ref((token, true)),
                                    last_stp.saturating_sub(cfg.rank),
                                    end,
                                    tok_t_st,
                                    *self.id.borrow(),
                                ));
                            } else if stp >= subpiece_at {
                                st.accum_pos = 0;
                            } else {
                                st.accum_pos += 1;
                            }
                            self.data_in.deq();
                        }
                        return;
                    }
                }

                st.building.push((t.clone(), *stp, *end, *t_st_in));

                // Parallel storage ignores `rank` for finalization entirely
                // (BSV_PMU.bsv phase7_store's `eff_rank`, gated on the mode,
                // not the configured rank): a matrix isn't complete until
                // `heads_per_matrix` separate eff_rank-gated head boundaries
                // (rows for L2B, sub-blocks for B2L) have arrived. Compute
                // without mutating `par_heads_seen` yet, since a `token_out`
                // stall below must be able to retry this same tile unchanged.
                let (matrix_complete, head_crossed) = match &cfg.parallel {
                    Some(pcfg) => {
                        let crossed = *stp >= eff_rank(pcfg.mode);
                        let complete = crossed && st.par_heads_seen + 1 >= heads_per_matrix(pcfg);
                        (complete, crossed)
                    }
                    None => (*stp >= cfg.rank, false),
                };

                if matrix_complete {
                    if self.token_out.not_full() {
                        if cfg.parallel.is_some() {
                            st.par_heads_seen = 0;
                        }
                        let tok_rank = match &cfg.parallel {
                            Some(pcfg) => eff_rank(pcfg.mode),
                            None => cfg.rank,
                        };
                        let token = st.next_token;
                        st.next_token += 1;
                        let stream = std::mem::take(&mut st.building);
                        let tok_t_st = stream.last().map(|e| e.3).unwrap_or(0);
                        st.store.insert(token, (stream, None));
                        self.token_out.enq(ChannelMessage::inner(
                            // `true` = this read-back consumes the stream (dfsim's default).
                            Data::Ref((token, true)),
                            stp.saturating_sub(tok_rank),
                            *end,
                            tok_t_st,
                            *self.id.borrow(),
                        ));
                        self.data_in.deq();
                    }
                    // else: stall (token_out full) — leave building and
                    // par_heads_seen as-is (the pushed tile stays; we already
                    // pushed, so undo it) so a retry re-derives the same
                    // matrix_complete result next cycle.
                    else {
                        st.building.pop();
                    }
                } else {
                    if head_crossed {
                        st.par_heads_seen += 1;
                    }
                    self.data_in.deq();
                }
            } else {
                self.data_in.deq();
            }
        }
    }

    fn name(&self) -> &str {
        "PMU"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::elasticy::types::{ComputeType, StreamID};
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
            token_output_idx: 0,
            token_input_idx: 0,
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

    #[test]
    fn nonparallel_identity_repeat_respects_promotes_flag() {
        for (count, promotes, expected_stop) in [(0, false, 2), (1, false, 2), (1, true, 3)] {
            let mut sim = Simulation::new();
            let data_in = sim.fifo::<ChannelMessage>();
            let token_in = sim.fifo::<ChannelMessage>();
            let data_out = sim.fifo::<ChannelMessage>();
            let token_out = sim.fifo::<ChannelMessage>();
            let pmu = Rc::new(Pmu::new(gid(), data_in.clone(), token_in.clone(),
                data_out.clone(), token_out.clone()));
            let mut config = cfg();
            config.self_loop_repeat = count;
            config.self_loop_promotes = promotes;
            config.storage_limit = 5;
            pmu.reconfigure(Some(config));
            sim.add_module(pmu);
            for (i, (stop, end)) in [(0,0),(2,1)].into_iter().enumerate() {
                data_in.enq(ChannelMessage::inner(Data::Tile(Tile::from_scalar(i as i64)),
                    stop,end,7,gid()));
                data_in.commit(); sim.run(2);
            }
            assert!(token_out.not_empty());
            token_in.enq(token_out.first()); token_in.commit();
            token_out.deq(); token_out.commit();
            let mut observed = Vec::new();
            for _ in 0..60 {
                sim.run(1);
                if data_out.not_empty() {
                    observed.push(data_out.first()); data_out.deq(); data_out.commit();
                }
            }
            assert_eq!(observed.len(),2);
            for (i,msg) in observed.iter().enumerate() {
                let ChannelMessageBody::Inner((Data::Tile(tile),stop,end,tst))=&msg.body else {panic!("expected tile")};
                assert_eq!(*tile,Tile::from_scalar(i as i64));
                assert_eq!(*stop,if i==1 {expected_stop} else {0},"count={count}, promotes={promotes}");
                assert_eq!(*end,if i==1 {1} else {0});
                assert_eq!(*tst,7);
            }
        }
    }

    #[test]
    /// A `self_loop_repeat` replay must emit exactly ONE end token for the whole
    /// stream, not one per pass — a premature end makes the consumer think the
    /// stream finished, terminate early, and stop draining, which deadlocks
    /// everything still trying to push into it.
    ///
    /// The parallel read-back path already guards this (`end_out = if dealloc {
    /// tend } else { 0 }`); this covers the non-parallel path (`parallel: None`),
    /// which is what real Bufferize configs like swiglu's g19 use.
    fn non_parallel_repeat_emits_one_end_token_not_one_per_pass() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.self_loop_repeat = 2; // replay the buffered stream twice
        c.parallel = None; // non-parallel read-back path
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        for (i, (st, end)) in [(0u8, 0u8), (0, 0), (1, 1)].iter().enumerate() {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                *st,
                *end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        assert!(token_out.not_empty(), "token emitted on rank boundary");
        let tok = token_out.first();
        token_out.deq();
        token_out.commit();

        token_in.enq(tok);
        token_in.commit();

        let d = data_out.clone();
        let mut seen = Vec::new();
        for _ in 0..60 {
            sim.run(1);
            if d.not_empty() {
                seen.push(d.first());
                d.deq();
                d.commit();
            }
        }
        assert_eq!(seen.len(), 6, "two passes over a 3-tile stream");
        let ends = seen
            .iter()
            .filter(|m| matches!(&m.body, ChannelMessageBody::Inner((_, _, e, _)) if *e != 0))
            .count();
        assert_eq!(
            ends, 1,
            "exactly one end token for the whole replay, got {} (one per pass)",
            ends
        );
        // And it must be the very last flit, not the end of the first pass.
        if let ChannelMessageBody::Inner((_, _, e, _)) = &seen[5].body {
            assert_eq!(*e, 1, "the end token lands on the final flit");
        }
    }

    #[test]
    /// A repeated read-back token replays the stream once per copy, and only the
    /// FINAL copy may carry the stream's end token.
    ///
    /// `RepeatRef`/`RepeatStatic` mark the non-final copies `dealloc = false`
    /// and the last one `true` (mirroring dfsim's `ref_message_for_repeat`), so
    /// the read-back must gate the end on that flag -- dfsim does
    /// (`buffer.rs`: `if last_tile && d.dealloc`). Emitting it on every read
    /// gives one end per copy; the consumer believes the stream finished on the
    /// first, terminates early and stops draining, and everything upstream
    /// deadlocks. This is attention's g7: one stored stream read twice, two ends.
    fn end_token_only_on_the_deallocating_readback() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        pmu.reconfigure(Some(cfg()));
        sim.add_module(pmu.clone());

        for (i, (st, end)) in [(0u8, 0u8), (0, 0), (1, 1)].iter().enumerate() {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                *st,
                *end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        let tok = token_out.first();
        token_out.deq();
        token_out.commit();
        let tok_id = match &tok.body {
            ChannelMessageBody::Inner((Data::Ref((loc, _)), _, _, _)) => *loc,
            other => panic!("expected a Ref token, got {other:?}"),
        };
        let with_dealloc = |d: bool| {
            ChannelMessage::inner(Data::Ref((tok_id, d)), 0, 0, 0, gid())
        };
        let drain = |sim: &mut Simulation| {
            let mut seen = Vec::new();
            for _ in 0..40 {
                sim.run(1);
                if data_out.not_empty() {
                    seen.push(data_out.first());
                    data_out.deq();
                    data_out.commit();
                }
            }
            seen
        };
        let ends = |v: &Vec<ChannelMessage>| {
            v.iter()
                .filter(|m| matches!(&m.body, ChannelMessageBody::Inner((_, _, e, _)) if *e != 0))
                .count()
        };

        // Non-final copy: replays the data, keeps the stream, no end token.
        token_in.enq(with_dealloc(false));
        token_in.commit();
        let keep_pass = drain(&mut sim);
        assert_eq!(keep_pass.len(), 3, "a keeping read-back still replays the stream");
        assert_eq!(
            ends(&keep_pass),
            0,
            "a keeping read-back must NOT emit the end token, got {}",
            ends(&keep_pass)
        );

        // Final copy: replays and terminates.
        token_in.enq(with_dealloc(true));
        token_in.commit();
        let dealloc_pass = drain(&mut sim);
        assert_eq!(dealloc_pass.len(), 3, "the deallocating read-back replays the stream");
        assert_eq!(ends(&dealloc_pass), 1, "and carries the single end token");
        assert_eq!(
            ends(&keep_pass) + ends(&dealloc_pass),
            1,
            "exactly one end token across the whole repeat"
        );
    }

    #[test]
    /// A read-back rewrites the replayed chunk's LAST stop token to
    /// `rank + token_st` (deallocating read) or `rank` (keeping read); interior
    /// tiles replay unchanged. This is how the outer loop level that the token
    /// loop adds gets marked on the data stream.
    ///
    /// dfsim's `BufferNode::materialize_drains` is the reference:
    /// ```text
    /// st_out = if last_tile && d.dealloc { buffer_rank + d.token_st }
    ///          else if last_tile         { buffer_rank }
    ///          else                      { t.st }
    /// ```
    ///
    /// The non-parallel path used to replay `tstop` verbatim, so the promotion
    /// never happened and every downstream consumer saw a stop-token hierarchy
    /// one level too shallow. In attention that starved every accumulating
    /// Bufferize below it (their drain threshold is never reached) and 21 of
    /// 52 groups never drained.
    fn readback_rewrites_last_stop_token_from_rank_and_token_st() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let c = cfg(); // rank = 1, parallel: None, self_loop_repeat: 0
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        // Chunk of 3, closed by a terminator whose own st (2) sits ABOVE the
        // rank (1) -- so "replay verbatim" and "rewrite" give different answers.
        for (i, (st, end)) in [(0u8, 0u8), (0, 0), (2, 1)].iter().enumerate() {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                *st,
                *end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        let tok = token_out.first();
        token_out.deq();
        token_out.commit();
        let tok_id = match &tok.body {
            ChannelMessageBody::Inner((Data::Ref((loc, _)), _, _, _)) => *loc,
            other => panic!("expected a Ref token, got {other:?}"),
        };
        let drain = |sim: &mut Simulation| {
            let mut seen = Vec::new();
            for _ in 0..40 {
                sim.run(1);
                if data_out.not_empty() {
                    if let ChannelMessageBody::Inner((_, st, _, _)) = &data_out.first().body {
                        seen.push(*st);
                    }
                    data_out.deq();
                    data_out.commit();
                }
            }
            seen
        };

        // Keeping read-back (a non-final Repeat copy): the terminator flattens
        // down to the rank -- this replay is not the outer iteration's last.
        token_in.enq(ChannelMessage::inner(Data::Ref((tok_id, false)), 0, 0, 0, gid()));
        token_in.commit();
        assert_eq!(
            drain(&mut sim),
            vec![0, 0, 1],
            "keeping read-back: last stop token flattens to rank"
        );

        // Deallocating read-back carrying token_st = 2: the terminator is
        // promoted to rank + token_st = 3, marking the outer level.
        token_in.enq(ChannelMessage::inner(Data::Ref((tok_id, true)), 2, 0, 0, gid()));
        token_in.commit();
        assert_eq!(
            drain(&mut sim),
            vec![0, 0, 3],
            "deallocating read-back: last stop token is rank + token_st"
        );
    }

    #[test]
    /// A stored stream is consumed by its read-back token. Presenting the same
    /// token twice must not replay it again -- doing so re-emits the stream's
    /// end token, and a duplicated end makes the consumer believe the stream
    /// finished, terminate early and stop draining, deadlocking everything
    /// upstream.
    ///
    /// dfsim's `BufferNode` removes the chunk on a `dealloc` read-back
    /// (`buffer.rs`'s `if d.dealloc { self.buffers.remove(..) }`) and defaults
    /// `Ref.dealloc` to `true`; elasticy hardcoded the flag to `false` and
    /// always cloned, so nothing was ever freed.
    fn replayed_token_does_not_re_emit_the_stream() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        pmu.reconfigure(Some(cfg()));
        sim.add_module(pmu.clone());

        for (i, (st, end)) in [(0u8, 0u8), (0, 0), (1, 1)].iter().enumerate() {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                *st,
                *end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        assert!(token_out.not_empty(), "token emitted on rank boundary");
        let tok = token_out.first();
        token_out.deq();
        token_out.commit();

        // Feed the SAME token twice.
        let drain = |sim: &mut Simulation| {
            let mut seen = Vec::new();
            for _ in 0..30 {
                sim.run(1);
                if data_out.not_empty() {
                    seen.push(data_out.first());
                    data_out.deq();
                    data_out.commit();
                }
            }
            seen
        };
        token_in.enq(tok.clone());
        token_in.commit();
        let first = drain(&mut sim);
        token_in.enq(tok);
        token_in.commit();
        let second = drain(&mut sim);

        let ends = |v: &Vec<ChannelMessage>| {
            v.iter()
                .filter(|m| matches!(&m.body, ChannelMessageBody::Inner((_, _, e, _)) if *e != 0))
                .count()
        };
        assert_eq!(first.len(), 3, "first read-back replays the stored stream");
        assert_eq!(ends(&first), 1, "and carries its single end token");
        assert_eq!(
            second.len(),
            0,
            "the stream was consumed; a repeated token must replay nothing, got {} flit(s)",
            second.len()
        );
        assert_eq!(
            ends(&first) + ends(&second),
            1,
            "exactly one end token across both read-backs"
        );
    }

    #[test]
    fn store_emits_token_then_readback_replays_stream() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        pmu.reconfigure(Some(cfg()));
        sim.add_module(pmu.clone());

        // Store a 3-tile stream; last tile (st=1) reaches rank and finalises it.
        for (i, (st, end)) in [(0u8, 0u8), (0, 0), (1, 1)].iter().enumerate() {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                *st,
                *end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }

        // A completion token should have been emitted.
        assert!(token_out.not_empty(), "token emitted on rank boundary");
        let tok = token_out.first();
        token_out.deq();
        token_out.commit();
        assert_eq!(pmu.stored_streams(), 1);

        // Feed the token back to read the stream out.
        token_in.enq(tok);
        token_in.commit();

        let d = data_out.clone();
        let mut seen = Vec::new();
        for _ in 0..30 {
            sim.run(1);
            if d.not_empty() {
                seen.push(d.first());
                d.deq();
                d.commit();
            }
        }
        assert_eq!(seen.len(), 3, "read back all three stored tiles");
        if let ChannelMessageBody::Inner((_, _, end, _)) = &seen[2].body {
            assert_eq!(*end, 1, "end token preserved on read-back");
        }
    }

    #[test]
    fn drain_tile_st_matches_bsv_formula() {
        // promotes=false: pass-through regardless of dealloc/threshold.
        assert_eq!(drain_tile_st(false, true, 5, 3, 7), 7);
        // promotes=true, below threshold (rank-2=3): unchanged.
        assert_eq!(drain_tile_st(true, true, 5, 3, 1), 1);
        // promotes=true, at/above threshold, dealloc=true: rank + token_st - 2.
        assert_eq!(drain_tile_st(true, true, 5, 3, 4), 6);
        // promotes=true, at/above threshold, dealloc=false: clamps to the threshold.
        assert_eq!(drain_tile_st(true, false, 5, 3, 4), 3);
    }

    fn labelled_stream(n: usize) -> Vec<StreamElem> {
        (0..n)
            .map(|i| {
                (
                    Tile::from_scalar(i as i64),
                    0u8,
                    if i + 1 == n { 1u8 } else { 0u8 },
                    0u8,
                )
            })
            .collect()
    }

    #[test]
    fn retile_linear_to_blocked_reorders_rows_into_chunk_major_blocks() {
        // A 2-row x 4-col row-major stream (values 0..8, row0=[0,1,2,3],
        // row1=[4,5,6,7]), retiled into 2 column-chunks x 1 row-group.
        let stream = labelled_stream(8);
        let cfg = ParallelConfig {
            n: 2,
            m: 1,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::LinearToBlocked,
        };
        let out = retile(&stream, &cfg, None);
        let vals: Vec<i64> = out.iter().map(|(t, _, _, _)| t.vals[0]).collect();
        let sts: Vec<u8> = out.iter().map(|(_, st, _, _)| *st).collect();
        let ends: Vec<u8> = out.iter().map(|(_, _, e, _)| *e).collect();
        assert_eq!(
            vals,
            vec![0, 1, 4, 5, 2, 3, 6, 7],
            "chunk-col-major, then row, then within-row tile order"
        );
        assert_eq!(
            sts,
            vec![0, 1, 0, 2, 0, 1, 0, 4],
            "stop tokens close at each nesting boundary"
        );
        assert_eq!(
            ends,
            vec![0, 0, 0, 0, 0, 0, 0, 1],
            "end token only on the final retiled element"
        );
    }

    #[test]
    fn retile_blocked_to_linear_inverts_linear_to_blocked() {
        let stream = labelled_stream(8);
        let cfg_l2b = ParallelConfig {
            n: 2,
            m: 1,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::LinearToBlocked,
        };
        let blocked = retile(&stream, &cfg_l2b, None);
        let cfg_b2l = ParallelConfig {
            mode: ParallelMode::BlockedToLinear,
            ..cfg_l2b
        };
        let back = retile(&blocked, &cfg_b2l, None);
        let vals: Vec<i64> = back.iter().map(|(t, _, _, _)| t.vals[0]).collect();
        assert_eq!(
            vals,
            (0..8).collect::<Vec<_>>(),
            "Blocked_To_Linear undoes Linear_To_Blocked"
        );
        let sts: Vec<u8> = back.iter().map(|(_, st, _, _)| *st).collect();
        assert_eq!(
            sts,
            vec![0, 0, 0, 1, 0, 0, 0, 2],
            "row-major stop tokens: 1 at row end, 2 at the final tile"
        );
    }

    #[test]
    fn readback_applies_retile_before_replaying() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 4; // finalize once all 8 tiles of the 2x4 grid have arrived
        c.parallel = Some(ParallelConfig {
            n: 2,
            m: 1,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::LinearToBlocked,
        });
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        for i in 0..8u8 {
            let st = if i == 3 {
                1
            } else if i == 7 {
                4
            } else {
                0
            };
            let end = if i == 7 { 1 } else { 0 };
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                st,
                end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        assert!(token_out.not_empty());
        let tok = token_out.first();
        token_out.deq();
        token_out.commit();

        token_in.enq(tok);
        token_in.commit();
        let mut seen = Vec::new();
        for _ in 0..30 {
            sim.run(1);
            if data_out.not_empty() {
                seen.push(data_out.first());
                data_out.deq();
                data_out.commit();
            }
        }
        let vals: Vec<i64> = seen
            .iter()
            .map(|m| match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t.vals[0],
                _ => panic!("expected a tile"),
            })
            .collect();
        assert_eq!(
            vals,
            vec![0, 1, 4, 5, 2, 3, 6, 7],
            "read-back replays in retiled order, not storage order"
        );
    }

    /// Cross-validated against the reference BSV simulator
    /// (`const-antin/elasticy-asic@debug-pmu-deadlock-packedconfigs`,
    /// `test/PMUParallelMultiBlockTest.bsv`, built and run with `bsc`/Bluesim):
    /// two 4x4 matrices (n=2, m=2, rows_per_mgroup=2, cols_per_chunk=2) stacked
    /// under an outer dimension of size 2. `rank` is deliberately set far from
    /// `eff_rank` (1 for L2B) to prove parallel store gating ignores it
    /// entirely, exactly as BSV's `phase7_store` does.
    #[test]
    fn parallel_l2b_multi_block_nests_the_outer_dimension() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 7; // must play no role in parallel store gating
        c.parallel = Some(ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::LinearToBlocked,
        });
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        const NUM_BLOCKS: u32 = 2;
        const TILES_PER_BLOCK: u32 = 16;
        const TOTAL: u32 = NUM_BLOCKS * TILES_PER_BLOCK;
        let input_st = |i: u32| -> u8 {
            let local = i % TILES_PER_BLOCK;
            let blk = i / TILES_PER_BLOCK;
            let col = local % 4;
            let row = local / 4;
            let last_col = col == 3;
            let last_row_blk = row == 3;
            let last_blk = blk == NUM_BLOCKS - 1;
            if last_col && last_row_blk && last_blk {
                3
            } else if last_col && last_row_blk {
                2
            } else if last_col {
                1
            } else {
                0
            }
        };

        for i in 0..TOTAL {
            let end = if i + 1 == TOTAL { 1 } else { 0 };
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                input_st(i),
                end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        assert_eq!(
            pmu.stored_streams(),
            NUM_BLOCKS as usize,
            "one token per completed matrix"
        );

        // Drain both matrices' tokens/data in order, exactly as a self-loop
        // would feed them back one at a time.
        let mut seen = Vec::new();
        for _ in 0..NUM_BLOCKS {
            assert!(token_out.not_empty());
            let tok = token_out.first();
            token_out.deq();
            token_out.commit();

            token_in.enq(tok);
            token_in.commit();
            for _ in 0..30 {
                sim.run(1);
                if data_out.not_empty() {
                    seen.push(data_out.first());
                    data_out.deq();
                    data_out.commit();
                }
            }
        }

        assert_eq!(seen.len(), TOTAL as usize);
        let blocked_order = [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15];
        for (i, m) in seen.iter().enumerate() {
            let i = i as u32;
            let local = i % TILES_PER_BLOCK;
            let base = (i / TILES_PER_BLOCK) * TILES_PER_BLOCK;
            let exp_idx = (base + blocked_order[local as usize]) as i64;
            let last_blk = (i / TILES_PER_BLOCK) == NUM_BLOCKS - 1;
            let exp_st: u8 = match local {
                1 | 5 | 9 | 13 => 1,
                3 | 11 => 2,
                7 => 3,
                // The last tile of a non-final matrix closes the matrix only
                // (st=4); the last tile of the final matrix also closes the
                // outer dimension (st=5) -- this is the outer_boost this fix
                // adds; without it every matrix's terminator would be
                // indistinguishable at st=4.
                15 => {
                    if last_blk {
                        5
                    } else {
                        4
                    }
                }
                _ => 0,
            };
            let exp_et: u8 = if i + 1 == TOTAL { 1 } else { 0 };
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, _)) => {
                    assert_eq!(t.vals[0], exp_idx, "tile {i}: index");
                    assert_eq!(*st, exp_st, "tile {i}: stop token");
                    assert_eq!(
                        *et, exp_et,
                        "tile {i}: end token (exactly one across both matrices)"
                    );
                }
                other => panic!("tile {i}: expected a Tile, got {other:?}"),
            }
        }
    }

    /// The inverse-direction counterpart of
    /// `parallel_l2b_multi_block_nests_the_outer_dimension`, cross-validated
    /// against the reference BSV simulator (`test/PMUParallelB2LMultiBlockTest.bsv`,
    /// built and run with `bsc`/Bluesim, hard-gated -- not "reported only"):
    /// two 4x4 matrices stored in *blocked* order (n=2, m=2, rows_per_mgroup=2,
    /// cols_per_chunk=2) drain in row-major order, and the outer dimension
    /// closes only on the final matrix's terminator (st=3), not every
    /// matrix's (st=2) -- confirming `Blocked_To_Linear` does the opposite of
    /// `Linear_To_Blocked` for the outer nesting too.
    #[test]
    fn parallel_b2l_multi_block_nests_the_outer_dimension() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 9; // must play no role in parallel store gating
        c.parallel = Some(ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::BlockedToLinear,
        });
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        const NUM_BLOCKS: u32 = 2;
        const TILES_PER_BLOCK: u32 = 16;
        const TOTAL: u32 = NUM_BLOCKS * TILES_PER_BLOCK;
        // Tiles arrive in blocked order; data value = logical row-major index.
        let blocked_order = [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15];
        let input_idx = |i: u32| -> i64 {
            let local = i % TILES_PER_BLOCK;
            let base = (i / TILES_PER_BLOCK) * TILES_PER_BLOCK;
            (base + blocked_order[local as usize]) as i64
        };
        let input_st = |i: u32| -> u8 {
            let local = i % TILES_PER_BLOCK;
            let last_blk = (i / TILES_PER_BLOCK) == NUM_BLOCKS - 1;
            match local {
                1 | 5 | 9 | 13 => 1,
                3 => 2,
                7 => 3,
                11 => 2,
                15 => {
                    if last_blk {
                        5
                    } else {
                        4
                    }
                }
                _ => 0,
            }
        };

        for i in 0..TOTAL {
            let end = if i + 1 == TOTAL { 1 } else { 0 };
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(input_idx(i))),
                input_st(i),
                end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        assert_eq!(
            pmu.stored_streams(),
            NUM_BLOCKS as usize,
            "one token per completed matrix"
        );

        let mut seen = Vec::new();
        for _ in 0..NUM_BLOCKS {
            assert!(token_out.not_empty());
            let tok = token_out.first();
            token_out.deq();
            token_out.commit();

            token_in.enq(tok);
            token_in.commit();
            for _ in 0..30 {
                sim.run(1);
                if data_out.not_empty() {
                    seen.push(data_out.first());
                    data_out.deq();
                    data_out.commit();
                }
            }
        }

        assert_eq!(seen.len(), TOTAL as usize);
        for (i, m) in seen.iter().enumerate() {
            let i = i as u32;
            let local = i % TILES_PER_BLOCK;
            let last_blk = (i / TILES_PER_BLOCK) == NUM_BLOCKS - 1;
            let col = local % 4;
            let row = local / 4;
            let last_in_matrix = col == 3 && row == 3;
            let exp_st: u8 = if last_in_matrix {
                if last_blk {
                    3
                } else {
                    2
                }
            } else if col == 3 {
                1
            } else {
                0
            };
            let exp_et: u8 = if i + 1 == TOTAL { 1 } else { 0 };
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, _)) => {
                    assert_eq!(t.vals[0], i as i64, "tile {i}: row-major index");
                    assert_eq!(*st, exp_st, "tile {i}: stop token");
                    assert_eq!(
                        *et, exp_et,
                        "tile {i}: end token (exactly one across both matrices)"
                    );
                }
                other => panic!("tile {i}: expected a Tile, got {other:?}"),
            }
        }
    }

    /// Two 4x4 matrices (n=2, m=2, rows_per_mgroup=2, cols_per_chunk=2), each
    /// replayed twice via `self_loop_repeat` with `self_loop_promotes` gated
    /// on the self-loop's own rank (4) -- the same field as `rank`, per this
    /// module's established rank/self-loop-rank collapse (see
    /// `BufferizeConfig::self_loop_repeat` docs). Exercises promote
    /// interacting with the outer_boost from the previous test, and confirms
    /// self_loop_repeat still emits exactly one end token per matrix (not one
    /// per repeat pass).
    ///
    /// Cross-validated against `elasticy-integrated`'s
    /// `hwsim/src/hwsim/hwsim-df/buffer.rs` (`BufferNode`'s fused
    /// `GatherThenPmu` mode, matching `passes/downtiler.rs`'s real
    /// two-stage retile-then-chunk-and-replay construction for this
    /// architectural role): rank=4 sits AT the outer matrix boundary here, so
    /// there is only one PMU chunk per matrix (no intra-matrix section
    /// split) -- but that one chunk's terminator (mat_b's, which also closes
    /// the whole stream) is STILL flattened to `rank` (4) on its non-final
    /// repeat pass, discarding the `outer_boost` its own `tstop` (5) would
    /// otherwise carry; only the FINAL pass's `+1` re-exposes that excess
    /// (giving 6, not the naive `5+1`). See `Pmu::eval`'s `token_in` handling
    /// for the mechanism this pins (`materialize_drains` +
    /// `ref_message_for_repeat` in the referenced `buffer.rs`).
    #[test]
    fn parallel_l2b_repeat_promote_rank4_across_two_matrices() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 4;
        c.self_loop_repeat = 2;
        c.self_loop_promotes = true;
        c.parallel = Some(ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::LinearToBlocked,
        });
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        const INPUT_TILES: u32 = 32; // two 4x4 matrices, row-major
        const OUT_TILES: u32 = 64; // 2 matrices x 16 unique x 2 repeats
        let input_st = |i: u32| -> u8 {
            let local = i % 16;
            let col = local % 4;
            let row = local / 4;
            let mat_b = i >= 16;
            if col == 3 && row == 3 {
                if mat_b {
                    3
                } else {
                    2
                }
            } else if col == 3 {
                1
            } else {
                0
            }
        };

        for i in 0..INPUT_TILES {
            let end = if i + 1 == INPUT_TILES { 1 } else { 0 };
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                input_st(i),
                end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        assert_eq!(pmu.stored_streams(), 2, "one token per matrix");

        let mut seen = Vec::new();
        for _ in 0..2 {
            assert!(token_out.not_empty());
            let tok = token_out.first();
            token_out.deq();
            token_out.commit();

            token_in.enq(tok);
            token_in.commit();
            for _ in 0..60 {
                sim.run(1);
                if data_out.not_empty() {
                    seen.push(data_out.first());
                    data_out.deq();
                    data_out.commit();
                }
            }
        }

        assert_eq!(seen.len(), OUT_TILES as usize);
        let mg0_idx = [0, 1, 4, 5, 2, 3, 6, 7];
        let mg1_idx = [8, 9, 12, 13, 10, 11, 14, 15];
        for (o, m) in seen.iter().enumerate() {
            let o = o as u32;
            let mat_b = o >= 32;
            let in_mat = o % 32;
            let last_rep = (in_mat / 16) == 1;
            let pos16 = in_mat % 16;
            let is_mg1 = pos16 >= 8;
            let pos8 = pos16 % 8;
            let base = if is_mg1 {
                mg1_idx[pos8 as usize]
            } else {
                mg0_idx[pos8 as usize]
            };
            let exp_idx = (if mat_b { base + 16 } else { base }) as i64;

            let outer: u8 = if mat_b { 1 } else { 0 };
            let term: u8 = if is_mg1 { 4 + outer } else { 3 };
            // Only a genuine terminator (`term >= rank(4)`, i.e. mg1 here --
            // mg0's own `term=3` never reaches rank at this config) is ever
            // transformed: promoted (+1) on the final pass, flattened down
            // to bare `rank` on every earlier pass (see this test's doc
            // comment).
            let is_terminator = term >= 4;
            let promoted = if !is_terminator {
                term
            } else if last_rep {
                term + 1
            } else {
                4
            };
            let exp_st: u8 = match pos8 {
                1 | 5 => 1,
                3 => 2,
                7 => promoted,
                _ => 0,
            };
            let exp_et: u8 = if o + 1 == OUT_TILES { 1 } else { 0 };
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, _)) => {
                    assert_eq!(t.vals[0], exp_idx, "tile {o}: index");
                    assert_eq!(
                        *st, exp_st,
                        "tile {o}: stop token (promote + outer nesting)"
                    );
                    assert_eq!(
                        *et, exp_et,
                        "tile {o}: end token (exactly one across both matrices x both repeats)"
                    );
                }
                other => panic!("tile {o}: expected a Tile, got {other:?}"),
            }
        }
    }

    /// Regression test for `packed_configs.rs`'s real PMU0 (`config_2`:
    /// rank=3, self_loop_repeat=2, self_loop_promotes=true, parallel L2B
    /// n=2/m=2/rows_per_mgroup=2/cols_per_chunk=1) -- a single 4x4 matrix
    /// (here n=2, m=2, rows_per_mgroup=2, cols_per_chunk=2; the doubled
    /// `cols_per_chunk` only changes tile count per row, not the mg0/mg1
    /// section structure) whose self-loop rank (3) sits at an INTERMEDIATE
    /// mgroup boundary rather than the outer matrix boundary (4): mg0's own
    /// terminator is st=3 (== rank exactly), mg1's is st=4 (rank+1, from
    /// `outer_boost`).
    ///
    /// Two things are pinned here:
    ///
    /// 1. Each retiled section (delimited by a tile whose own stop token
    ///    reaches `rank`) is replayed `self_loop_repeat` times immediately,
    ///    on its own, before moving on to the next section -- producing
    ///    `mg0, mg0, mg1, mg1` -- rather than replaying the *whole* retiled
    ///    stream as one atomic block `self_loop_repeat` times (which would
    ///    produce the wrong `mg0, mg1, mg0, mg1` order; see
    ///    `parallel_l2b_repeat_promote_rank4_across_two_matrices` above for
    ///    the rank==outer-boundary case where the two interpretations
    ///    coincide and this distinction is invisible).
    /// 2. `self_loop_promotes`'s `+1` (`rg_repeat_promotes`) applies only on
    ///    a section's OWN final repeat pass; on every earlier pass, that
    ///    section's terminator (the one tile whose own `tstop` reaches
    ///    `rank`) is *flattened* down to exactly `rank` -- so mg0 here goes
    ///    `3, 4` (flatten is a no-op since its natural value already equals
    ///    `rank`) while mg1 goes `3 (flattened from its natural 4), 5`
    ///    (`4 + 1`), NOT `4, 5`. Interior (non-terminator) tiles of a
    ///    section are unaffected on every pass.
    ///
    /// Verified two ways:
    /// * Directly against `elasticy-integrated`'s
    ///   `hwsim/src/hwsim/hwsim-df/buffer.rs` (`BufferNode`'s fused
    ///   `GatherThenPmu` mode -- `materialize_drains` +
    ///   `ref_message_for_repeat` -- run via a purpose-built
    ///   `cargo test --lib` in that crate, matching `passes/downtiler.rs`'s
    ///   real two-stage retile-then-chunk-and-replay construction for this
    ///   architectural role: `RetileConfig{n_heads:2, burst:1, rank:1}` +
    ///   `buffer_rank=3, self_loop_repeat=2`).
    /// * End-to-end via `elasticy/examples/pmu0_retile_repro.rs`, which
    ///   replays PMU0's real captured 512-tile production input (from
    ///   `packed_configs.rs`'s `config_2`) through this exact `Pmu` in
    ///   isolation: the resulting stop-token histogram
    ///   (`{1:512, 2:256, 3:128, 4:64, 5:48, 6:12, 7:3, 9:1}`) and
    ///   reconstructed shape (`[1,4,4,4,2,2,2,2,1]`, clean/non-ragged)
    ///   match hwsim-df's own measured output for the identical input bit
    ///   for bit.
    ///
    /// Note this "flatten on non-final passes" behavior is NARROWER than
    /// what a from-scratch, isolated `bsc`/Bluesim build of
    /// `PMUParallelRepeatPromoteTest.bsv` (a single 4x4 matrix, no
    /// production-scale self-loop chaining) shows in isolation -- that
    /// small-scale repro leaves every pass's terminator at its natural
    /// (unflattened) value, i.e. mg0 goes `3, 4` and mg1 goes `4, 5` there.
    /// hwsim-df's dfsim model (not BSV) is the acceptance target for this
    /// specific behavior; see `Pmu::eval`'s `token_in` handling for the
    /// mechanism this pins.
    ///
    /// BSV keeps the store-finalization rank and the self-loop/promote rank
    /// as two separate `BufferizeConfig` fields (1 and 3 respectively, in
    /// `PMUParallelRepeatPromoteTest.bsv`'s `repeat_cfg: RepeatConfig {
    /// count: 2, rank: 3, promotes: True }`); this Rust port collapses both
    /// into one `BufferizeConfig.rank`. Parallel store-gating ignores `rank`
    /// entirely (`eff_rank`, see this file's store-path doc comments), so
    /// the single collapsed field here is set to 3 -- the self-loop/promote
    /// rank -- since that's the only one of the two BSV fields with any
    /// observable effect once `parallel` is `Some`.
    #[test]
    fn parallel_l2b_repeat_promote_rank3_splits_intramatrix_sections() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 3;
        c.self_loop_repeat = 2;
        c.self_loop_promotes = true;
        c.parallel = Some(ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::LinearToBlocked,
        });
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        const INPUT_TILES: u32 = 16; // one 4x4 matrix, row-major
        const OUT_TILES: u32 = 32; // 16 unique x 2 repeats
                                   // Row-major input over one 4x4: st=1 at end of each row, st=2 at the
                                   // end of the matrix (also the stream end) -- matches the BSV test's
                                   // `input_st`.
        let input_st = |i: u32| -> u8 {
            let col = i % 4;
            let row = i / 4;
            if col == 3 && row == 3 {
                2
            } else if col == 3 {
                1
            } else {
                0
            }
        };

        for i in 0..INPUT_TILES {
            let end = if i + 1 == INPUT_TILES { 1 } else { 0 };
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                input_st(i),
                end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        assert_eq!(pmu.stored_streams(), 1, "one token for the whole matrix");

        assert!(token_out.not_empty());
        let tok = token_out.first();
        token_out.deq();
        token_out.commit();

        token_in.enq(tok);
        token_in.commit();
        let mut seen = Vec::new();
        for _ in 0..60 {
            sim.run(1);
            if data_out.not_empty() {
                seen.push(data_out.first());
                data_out.deq();
                data_out.commit();
            }
        }

        assert_eq!(seen.len(), OUT_TILES as usize);
        let mg0_idx = [0, 1, 4, 5, 2, 3, 6, 7];
        let mg1_idx = [8, 9, 12, 13, 10, 11, 14, 15];
        for (o, m) in seen.iter().enumerate() {
            let o = o as u32;
            // Sections replay immediately: mg0 pass1, mg0 pass2, mg1 pass1,
            // mg1 pass2 -- not mg0 pass1, mg1 pass1, mg0 pass2, mg1 pass2.
            let section = o / 8; // 0=mg0 pass1, 1=mg0 pass2, 2=mg1 pass1, 3=mg1 pass2
            let is_mg1 = section >= 2;
            let last_rep = section % 2 == 1;
            let pos8 = o % 8;
            let exp_idx = (if is_mg1 {
                mg1_idx[pos8 as usize]
            } else {
                mg0_idx[pos8 as usize]
            }) as i64;

            let term: u8 = if is_mg1 { 4 } else { 3 };
            // Every section's own terminator is promoted (+1) on its final
            // pass, but flattened to bare `rank` (3) on every earlier pass
            // -- mg0 goes 3,4 (flatten is a no-op: its natural value already
            // equals rank); mg1 goes 3 (flattened from its natural 4), 5.
            // See this test's doc comment for how this was established.
            let promoted = if last_rep { term + 1 } else { 3 };
            let exp_st: u8 = match pos8 {
                1 | 5 => 1,
                3 => 2,
                7 => promoted,
                _ => 0,
            };
            let exp_et: u8 = if o + 1 == OUT_TILES { 1 } else { 0 };
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, _)) => {
                    assert_eq!(t.vals[0], exp_idx, "tile {o}: index");
                    assert_eq!(
                        *st, exp_st,
                        "tile {o}: stop token (section-local repeat/promote)"
                    );
                    assert_eq!(
                        *et, exp_et,
                        "tile {o}: end token (exactly one, on the very last tile)"
                    );
                }
                other => panic!("tile {o}: expected a Tile, got {other:?}"),
            }
        }
    }

    /// Regression test for the combined parallel(Blocked_To_Linear)+
    /// accumulate store path (`parallel.is_some() && accum_rank.is_some()`),
    /// ported from `elasticy-integrated`'s `hwsim/src/hwsim/hwsim-df/
    /// buffer.rs` (`BufferNode`'s fused `PmuThenScatter` mode) per the
    /// user's explicit direction to treat that simulator as authoritative
    /// for Linear_To_Blocked/Blocked_To_Linear behavior -- superseding an
    /// earlier BSV-cross-validated version of this test, whose expected
    /// values were derived from a fill/drain state machine that assumed
    /// reduce groups always align with fixed `rows_per_mgroup*
    /// cols_per_chunk`-sized sub-blocks (see `scatter_emit_pending`'s doc
    /// comment for why that assumption doesn't hold in general).
    ///
    /// K=2 copies of a 4x4 matrix (n=2, m=2, rows_per_mgroup=2,
    /// cols_per_chunk=2, Blocked_To_Linear) are sent whole-copy-then-
    /// whole-copy in BLOCKED storage order, with `accum_rank=5` sitting one
    /// level above the matrix close (raw stop token 4). Expected output
    /// verified directly against `elasticy-integrated`'s `BufferNode` fed
    /// the identical input (`RetileConfig{n_heads:2, burst:2, rank:1,
    /// inverse:true}`, `accum_rank:5`).
    #[test]
    fn parallel_b2l_accum_sums_two_copies_then_retiles() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 2; // bufferize rank -- irrelevant to this path
        c.accum_rank = Some(5);
        c.parallel = Some(ParallelConfig {
            n: 2,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 2,
            mode: ParallelMode::BlockedToLinear,
        });
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        // Blocked-storage-order -> logical (row-major) index for a 4x4
        // matrix.
        let blocked_logical_idx = [0i64, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15];
        // Blocked-order stop tokens within one matrix copy (matrix close =
        // st 4).
        let blocked_st = [0u8, 1, 0, 2, 0, 1, 0, 3, 0, 1, 0, 2, 0, 1, 0, 4];

        // Copy 0 (fill): matrix close at st=4, no end token.
        for i in 0..16usize {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(blocked_logical_idx[i])),
                blocked_st[i],
                0,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }
        // Copy 1 (drain): identical values; final tile closes the reduce
        // axis (st=5) and carries the stream end token.
        for i in 0..16usize {
            let st = if i == 15 { 5 } else { blocked_st[i] };
            let end = if i == 15 { 1 } else { 0 };
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(blocked_logical_idx[i])),
                st,
                end,
                0,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }

        // This path bypasses `store`/`token_out`/`token_in` entirely
        // (self_loop_repeat=0 makes that round trip a no-op) -- output
        // lands on `data_out` directly as soon as full retile blocks are
        // available.
        let mut seen = Vec::new();
        for _ in 0..40 {
            sim.run(1);
            if data_out.not_empty() {
                seen.push(data_out.first());
                data_out.deq();
                data_out.commit();
            }
        }

        let expected: [(i64, u8, u8); 16] = [
            (8, 0, 0),
            (10, 0, 0),
            (16, 1, 0),
            (18, 1, 0),
            (12, 0, 0),
            (14, 0, 0),
            (20, 1, 0),
            (22, 1, 0),
            (8, 0, 0),
            (10, 0, 0),
            (16, 1, 0),
            (18, 1, 0),
            (12, 0, 0),
            (14, 0, 0),
            (20, 1, 0),
            (22, 2, 1),
        ];
        assert_eq!(seen.len(), expected.len(), "16 retiled output tiles");
        for (i, (m, (exp_val, exp_st, exp_et))) in seen.iter().zip(expected.iter()).enumerate() {
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, _)) => {
                    assert_eq!(t.vals[0], *exp_val, "tile {i}: summed value");
                    assert_eq!(*st, *exp_st, "tile {i}: stop token");
                    assert_eq!(*et, *exp_et, "tile {i}: end token");
                }
                other => panic!("tile {i}: expected a Tile, got {other:?}"),
            }
        }
    }

    /// The EXACT `packed_configs.rs` `config_10`/`config_11` parameters
    /// (`accum_rank=3`, `n=4, m=2, rows_per_mgroup=2, cols_per_chunk=1`,
    /// Blocked_To_Linear, `self_loop_repeat=0`), with the K=2 reduce copies
    /// interleaved PER SUB-BLOCK -- fill(sb0), drain(sb0), fill(sb1),
    /// drain(sb1), ... -- rather than whole-copy-then-whole-copy. This is
    /// the direct regression test for the real `packed_configs.rs` deadlock
    /// / wrong-shape bug this path's rewrite resolves (PMU4/PMU5,
    /// `config_10`/`config_11`).
    ///
    /// Ported from `elasticy-integrated`'s `hwsim/src/hwsim/hwsim-df/
    /// buffer.rs` (`BufferNode`'s fused `PmuThenScatter` mode) per the
    /// user's explicit direction to treat that simulator as authoritative;
    /// expected output verified directly against `elasticy-integrated`'s
    /// `BufferNode` fed the identical input (`RetileConfig{n_heads:2,
    /// burst:1, rank:1, inverse:true}`, `accum_rank:3`) -- superseding an
    /// earlier BSV-cross-validated version of this test (see
    /// `parallel_b2l_accum_sums_two_copies_then_retiles`'s doc comment for
    /// why the old fill/drain model was replaced).
    #[test]
    fn parallel_b2l_accum_subblock_interleaved_matches_config_10() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 2;
        c.accum_rank = Some(3);
        c.parallel = Some(ParallelConfig {
            n: 4,
            m: 2,
            rows_per_mgroup: 2,
            cols_per_chunk: 1,
            mode: ParallelMode::BlockedToLinear,
        });
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        // Blocked-storage-order -> logical (row-major) index for a 4x4
        // matrix with n=4, m=2, rows_per_mgroup=2, cols_per_chunk=1; 8
        // sub-blocks of 2 tiles each.
        let blk_n4_logical_idx = [0i64, 4, 1, 5, 2, 6, 3, 7, 8, 12, 9, 13, 10, 14, 11, 15];
        // Observed per-sub-block reduce-close (drain) raw stop-token
        // pattern, cycling every 4 sub-blocks.
        let subblk_drain_st = |s: u32| -> u8 { [3u8, 4, 4, 5][(s % 4) as usize] };

        for last_matrix in [false, true] {
            for sb in 0..8u32 {
                // k0 fill: both tiles at fixed stop tokens, no accumulation
                // folding.
                for (pair, st, et) in [(0u32, 1u8, 0u8), (1, 2, 0)] {
                    let idx = blk_n4_logical_idx[(2 * sb + pair) as usize];
                    data_in.enq(ChannelMessage::inner(
                        Data::Tile(Tile::from_scalar(idx)),
                        st,
                        et,
                        0,
                        gid(),
                    ));
                    data_in.commit();
                    sim.run(2);
                }
                // k1 drain: identical logical values; the second tile closes
                // this sub-block's reduce group per `subblk_drain_st`.
                let is_last_tile = last_matrix && sb == 7;
                for (pair, st, et) in [
                    (0u32, 1u8, 0u8),
                    (1, subblk_drain_st(sb), if is_last_tile { 1 } else { 0 }),
                ] {
                    let idx = blk_n4_logical_idx[(2 * sb + pair) as usize];
                    data_in.enq(ChannelMessage::inner(
                        Data::Tile(Tile::from_scalar(idx)),
                        st,
                        et,
                        0,
                        gid(),
                    ));
                    data_in.commit();
                    sim.run(2);
                }
            }
        }

        let mut seen = Vec::new();
        for _ in 0..80 {
            sim.run(1);
            if data_out.not_empty() {
                seen.push(data_out.first());
                data_out.deq();
                data_out.commit();
            }
        }

        #[rustfmt::skip]
        let expected: [(i64, u8, u8); 32] = [
            (4, 0, 0), (4, 1, 0), (6, 0, 0), (6, 1, 0), (8, 0, 0), (8, 1, 0), (10, 0, 0), (10, 2, 0),
            (20, 0, 0), (20, 1, 0), (22, 0, 0), (22, 1, 0), (24, 0, 0), (24, 1, 0), (26, 0, 0), (26, 2, 0),
            (4, 0, 0), (4, 1, 0), (6, 0, 0), (6, 1, 0), (8, 0, 0), (8, 1, 0), (10, 0, 0), (10, 2, 0),
            (20, 0, 0), (20, 1, 0), (22, 0, 0), (22, 1, 0), (24, 0, 0), (24, 1, 0), (26, 0, 0), (26, 2, 1),
        ];
        assert_eq!(
            seen.len(),
            expected.len(),
            "32 retiled output tiles (16 per matrix x 2 matrices)"
        );
        for (i, (m, (exp_val, exp_st, exp_et))) in seen.iter().zip(expected.iter()).enumerate() {
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, _)) => {
                    assert_eq!(t.vals[0], *exp_val, "tile {i}: summed value");
                    assert_eq!(*st, *exp_st, "tile {i}: stop token");
                    assert_eq!(*et, *exp_et, "tile {i}: end token");
                }
                other => panic!("tile {i}: expected a Tile, got {other:?}"),
            }
        }
    }

    /// Regression test for the plain (non-parallel) accumulate store path
    /// (`parallel.is_none() && accum_rank.is_some()`, e.g.
    /// `packed_configs.rs`'s `config_12`/`config_13`). The old
    /// implementation only ever folded an incoming tile into a single
    /// running `building.last()` slot and finalized on the unrelated
    /// `cfg.rank` boundary, which silently collapsed every position of a
    /// multi-element reduce group into one and produced a garbage output
    /// shape end-to-end (`packed_configs.rs`'s PMU6 emitted `[1,1,2]`
    /// instead of `[1,4,4,4,2]`). This drives the exact `config_12`
    /// parameters (`rank=2`, `accum_rank=Some(3)`,
    /// `accum_reduces_t_st_level=true`) over two reduce groups (an outer
    /// dim of size 2) each summing K=2 passes of a 2-element sub-piece --
    /// small enough to hand-verify against `elasticy-integrated`'s
    /// `hwsim/src/hwsim/hwsim-df/buffer.rs` (`BufferNode::accum_ingest`)
    /// directly, the same reference the sibling combined parallel+accumulate
    /// path above is ported from.
    #[test]
    fn plain_accum_sums_positionally_matches_config_12() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 2;
        c.accum_rank = Some(3);
        c.accum_reduces_t_st_level = true;
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        // (value, stp, end, t_st_in) for each of 2 groups x 2 passes x 2
        // sub-piece positions, in arrival order. Only the drain-closing
        // tile of each group (last pass, last position) carries a nonzero
        // `t_st_in`, to exercise `accum_reduces_t_st_level`'s decrement.
        #[rustfmt::skip]
        let inputs: [(i64, u8, u8, u8); 8] = [
            (0, 0, 0, 0), (1, 1, 0, 0), // group 0, pass 0 (fill)
            (2, 0, 0, 0), (3, 2, 0, 1), // group 0, pass 1 (drain, mid-stream)
            (4, 0, 0, 0), (5, 1, 0, 0), // group 1, pass 0 (fill)
            (6, 0, 0, 0), (7, 3, 1, 1), // group 1, pass 1 (drain, stream end)
        ];
        for (val, st, end, t_st) in inputs {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(val)),
                st,
                end,
                t_st,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }

        assert_eq!(
            pmu.stored_streams(),
            2,
            "one finalized stream per accum group"
        );

        let mut seen = Vec::new();
        for _ in 0..2 {
            assert!(token_out.not_empty(), "token emitted on each accum drain");
            let tok = token_out.first();
            token_out.deq();
            token_out.commit();
            token_in.enq(tok);
            token_in.commit();
            for _ in 0..10 {
                sim.run(1);
                if data_out.not_empty() {
                    seen.push(data_out.first());
                    data_out.deq();
                    data_out.commit();
                }
            }
        }

        // Position 0 sums the two passes' first element (0+2, 4+6);
        // position 1 (the drain trigger) sums the second (1+3, 5+7) and
        // carries the group's own stop/end tokens, with `t_st` decremented
        // by one per `accum_reduces_t_st_level` (1 -> 0 in both groups).
        //
        // Each group's LAST stop token is the read-back's rewrite,
        // `rank + token_st`, not the tile's stored `st`:
        //   group 0: accum sets `last.st = 2-1 = 1`, so the token carries
        //            `st = 1 - rank(2) -> 0` and the replay emits `2 + 0 = 2`.
        //   group 1: `last.st = 3-1 = 2`, token `st = 2 - 2 = 0`, replay `2`.
        // This expected `1` for group 0, which is what the PMU produced while
        // its non-parallel read-back replayed stored stop tokens verbatim.
        // dfsim -- the reference this path is ported from -- emits
        // `[(2,0), (4,2), (10,0), (12,2)]` for exactly these parameters
        // (`BufferNode::new(2, .., 0, None, Some(3), true, false)` driven with
        // this input stream), per `materialize_drains`'s
        // `st_out = buffer_rank + d.token_st` on the chunk's last tile.
        #[rustfmt::skip]
        let expected: [(i64, u8, u8, u8); 4] = [
            (2, 0, 0, 0), (4, 2, 0, 0),
            (10, 0, 0, 0), (12, 2, 1, 0),
        ];
        assert_eq!(
            seen.len(),
            expected.len(),
            "4 reduced output tiles (2 positions x 2 groups)"
        );
        for (i, (m, (exp_val, exp_st, exp_et, exp_t_st))) in
            seen.iter().zip(expected.iter()).enumerate()
        {
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, t_st)) => {
                    assert_eq!(t.vals[0], *exp_val, "tile {i}: summed value");
                    assert_eq!(*st, *exp_st, "tile {i}: stop token");
                    assert_eq!(*et, *exp_et, "tile {i}: end token");
                    assert_eq!(
                        *t_st, *exp_t_st,
                        "tile {i}: t_st (accum_reduces_t_st_level decrement)"
                    );
                }
                other => panic!("tile {i}: expected a Tile, got {other:?}"),
            }
        }
    }

    /// Same plain (non-parallel) accumulate path as
    /// `plain_accum_sums_positionally_matches_config_12`, but reducing a
    /// genuine *middle* dimension of a 4-D shape `[outer=2, extra=1,
    /// reduced=3, inner=2]` (12 tiles in) -- `extra` is a trivial (size-1)
    /// dimension sitting *between* `outer` and `reduced`, so it closes
    /// automatically every time `reduced` does, pushing every raw stop token
    /// at-or-above the reduce boundary one level higher than
    /// `plain_accum_sums_positionally_matches_config_12`'s bare 3-D case
    /// (drain: st=3, not 2; drain+outer-close: st=4, not 3). This confirms
    /// two things `accum_ingest` must get right together: (1) `accum_pos`
    /// still cycles through the multi-position sub-piece (`inner=2`) across
    /// `reduced=3` passes correctly regardless of how much nesting sits
    /// above the reduce axis, since drain is gated on `stp >= drain_at`, not
    /// `stp == drain_at`; and (2) the drained tile's own output stop token
    /// is `stp - 1` *unconditionally* (never clamped to `drain_at`), so the
    /// extra `extra`-dim closure passes straight through the reduce
    /// untouched -- exactly `elasticy-integrated`'s
    /// `hwsim/src/hwsim/hwsim-df/buffer.rs` `accum_higher_order` test's
    /// "group 3" case (drain trigger carries an outer-dim close on top of
    /// the reduce boundary; only the trailing `-1` is applied, never a clamp
    /// down to the bare drain threshold).
    #[test]
    fn plain_accum_reduces_a_middle_dimension_of_a_4d_shape() {
        let mut sim = Simulation::new();
        let data_in = sim.fifo::<ChannelMessage>();
        let token_in = sim.fifo::<ChannelMessage>();
        let data_out = sim.fifo::<ChannelMessage>();
        let token_out = sim.fifo::<ChannelMessage>();
        let pmu = Rc::new(Pmu::new(
            gid(),
            data_in.clone(),
            token_in.clone(),
            data_out.clone(),
            token_out.clone(),
        ));
        let mut c = cfg();
        c.rank = 2;
        c.accum_rank = Some(3);
        c.accum_reduces_t_st_level = true;
        pmu.reconfigure(Some(c));
        sim.add_module(pmu.clone());

        // `[outer=2, extra=1, reduced=3, inner=2]`, row-major (outer
        // slowest, inner fastest), flat value = the tile's own index within
        // the `[outer, reduced, inner]` iteration (`extra` never advances).
        // Raw stop tokens: 1 when only `inner` closes; 3 when
        // `extra`+`reduced`+`inner` close together (the accum drain --
        // still `>= drain_at(2)`, one higher than the bare-3-D case because
        // `extra` rides along); 4 when `outer` also closes (only the very
        // last tile). Only the two drain tiles (`reduced`'s last pass)
        // carry a nonzero `t_st_in`, to exercise
        // `accum_reduces_t_st_level`'s decrement.
        #[rustfmt::skip]
        let inputs: [(i64, u8, u8, u8); 12] = [
            (0, 0, 0, 0), (1, 1, 0, 0),
            (2, 0, 0, 0), (3, 1, 0, 0),
            (4, 0, 0, 0), (5, 3, 0, 1), // outer=0, reduced=2 (last pass): drain (+extra)
            (6, 0, 0, 0), (7, 1, 0, 0),
            (8, 0, 0, 0), (9, 1, 0, 0),
            (10, 0, 0, 0), (11, 4, 1, 1), // outer=1, reduced=2: drain (+extra) + stream end
        ];
        for (val, st, end, t_st) in inputs {
            data_in.enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(val)),
                st,
                end,
                t_st,
                gid(),
            ));
            data_in.commit();
            sim.run(2);
        }

        assert_eq!(
            pmu.stored_streams(),
            2,
            "one finalized stream per outer index"
        );

        let mut seen = Vec::new();
        for _ in 0..2 {
            assert!(token_out.not_empty(), "token emitted on each accum drain");
            let tok = token_out.first();
            token_out.deq();
            token_out.commit();
            token_in.enq(tok);
            token_in.commit();
            for _ in 0..10 {
                sim.run(1);
                if data_out.not_empty() {
                    seen.push(data_out.first());
                    data_out.deq();
                    data_out.commit();
                }
            }
        }

        // Position 0 (inner=0) sums the 3 reduced-axis passes at inner=0
        // (0+2+4, 6+8+10); position 1 (inner=1, the drain trigger) sums the
        // passes at inner=1 (1+3+5, 7+9+11), carrying the group's own
        // stop/end tokens with `t_st` decremented by one (1 -> 0). The
        // drain tile's own stop token is the raw trigger `stp - 1`
        // *unconditionally* -- 3-1=2 (not clamped to the bare drain
        // threshold of 1) and 4-1=3 (not 2) -- so `extra`'s automatic
        // closure rides through the reduce untouched.
        #[rustfmt::skip]
        let expected: [(i64, u8, u8, u8); 4] = [
            (6, 0, 0, 0), (9, 2, 0, 0),
            (24, 0, 0, 0), (27, 3, 1, 0),
        ];
        assert_eq!(
            seen.len(),
            expected.len(),
            "4 reduced output tiles (2 inner positions x 2 outer indices)"
        );
        for (i, (m, (exp_val, exp_st, exp_et, exp_t_st))) in
            seen.iter().zip(expected.iter()).enumerate()
        {
            match &m.body {
                ChannelMessageBody::Inner((Data::Tile(t), st, et, t_st)) => {
                    assert_eq!(t.vals[0], *exp_val, "tile {i}: summed value");
                    assert_eq!(*st, *exp_st, "tile {i}: stop token");
                    assert_eq!(*et, *exp_et, "tile {i}: end token");
                    assert_eq!(
                        *t_st, *exp_t_st,
                        "tile {i}: t_st (accum_reduces_t_st_level decrement)"
                    );
                }
                other => panic!("tile {i}: expected a Tile, got {other:?}"),
            }
        }
    }
}

#[cfg(test)]
mod parallel256_physical_smu_contract {
    use super::*;
    #[test]
    fn parallel256_4096x256_chunk64_origin_stop_end() {
        let input:Vec<StreamElem>=(0..4096).map(|i|(Tile::from_scalar(i as i64), if i+1==4096 {5} else if (i+1)%16==0 {1} else {0},u8::from(i+1==4096),0)).collect();
        let cfg=ParallelConfig{n:4,m:1,rows_per_mgroup:256u16 as _,cols_per_chunk:4,mode:ParallelMode::LinearToBlocked};
        let output=retile(&input,&cfg,None);
        assert_eq!(output.len(),4096);
        for (index,(tile,st,end,_)) in output.iter().enumerate() {
            let chunk=index/1024;let row=(index/4)%256;let column=index%4;
            assert_eq!(tile.vals[0],(row*16+chunk*4+column) as i64,"SMU_256_ORIGIN index={index}");
            let expected=if index+1==4096 {7} else if column==3 && row==255 {2} else if column==3 {1} else {0};
            assert_eq!(*st,expected,"SMU_256_STOP index={index}");
            assert_eq!(*end,u8::from(index+1==4096),"SMU_256_END index={index}");
        }
        println!("PARALLEL256_PHYSICAL_SMU_ORIGIN_STOP_END_PASS tiles=4096");
    }
}
