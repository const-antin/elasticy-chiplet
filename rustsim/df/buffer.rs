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

use crate::compiler::{
    graph::nodes::RetileConfig,
    df::{
        data::{Message, Ref, TaggedTile},
        operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
    },
};

#[derive(Debug, Clone, Copy)]
struct DrainState {
    id: usize,
    token_st: u8,
    /// `t_st` carried on the triggering `Ref`. When
    /// [`BufferNode::token_promotes_t_st_level`] is set, the drained last tile
    /// receives `stored.t_st + token_t_st` so an outer logical iteration on
    /// the token loop (e.g. a user-authored RepeatRef replaying Q over K)
    /// appears as a new logical level downstream. Otherwise unused.
    token_t_st: u8,
    dealloc: bool,
}

/// In-flight expansion of one `Ref` into `token_ref_repeats` messages (same semantics as
/// `repeat_static::RepeatStatic` for `Message::Ref`).
#[derive(Debug, Clone)]
struct RefRepeatState {
    base: Ref,
    repeat_idx: u16,
}

/// Whether this buffer fuses retile with the PMU chunk-and-replay path.
///
/// Today's two-node downtiler subgraphs can be lowered to a single fused
/// [`BufferNode`]:
///
/// * `GatherThenPmu`: forward retile (gather) feeds chunk-and-replay PMU.
///   External `data_input` → retile (forward) → internal bridge → PMU →
///   external `data_output`. `accum_rank` must be `None`.
/// * `PmuThenScatter`: PMU (optionally with accum) feeds inverse retile
///   (scatter). External `data_input` → PMU → internal bridge → retile
///   (inverse) → external `data_output`. `accum_rank` may be set.
/// * `None`: pure PMU **or** pure retile (today's behavior).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FusedMode {
    None,
    GatherThenPmu,
    PmuThenScatter,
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
    token_ref_repeats: u16,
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
    /// until the terminating tile's st reaches the effective accum threshold
    /// (see `accum_ingest`), then the sum is emitted with st decremented by 1.
    accum_rank: Option<u8>,
    /// When `true` (with `accum_rank.is_some()`), overwrite the stored tile
    /// instead of adding (PMU-backed TakeLast, t_st-free).
    accum_overwrite: bool,
    /// When `accum_rank` is set and this is true, the dim being reduced is a
    /// logical (t_st-level) dim, so the drained tile's `t_st` is also
    /// decremented by 1 — making the reduced level disappear from the
    /// downstream filtered-t_st shape. See `accum_ingest` for the transform.
    accum_reduces_t_st_level: bool,
    /// When true, the chunk-and-replay path promotes the drained last tile's
    /// `t_st` by the Ref's `token_st` (same delta as `st_out = buffer_rank +
    /// token_st`), so an outer logical iteration on the token loop
    /// (e.g. a user-authored RepeatRef replaying Q over K) becomes a new
    /// logical level downstream. Default `false` preserves the existing
    /// physical-scatter behavior used by `Downtiler::visit_matmul` /
    /// `visit_accum` per-lane Bufferizes. See `materialize_drains` for the
    /// transform and `T_ST.md` §5 for the rule.
    token_promotes_t_st_level: bool,
    /// Running accumulator: tiles summed so far for the current accum group.
    accum_buf: Vec<TaggedTile>,
    /// Current write position within accum_buf (wraps at sub-piece boundaries).
    accum_pos: usize,
    /// Logical stop of the latest accepted contribution (including RMW).
    accum_last_t_st: u8,

    // --- Retile mode state ---
    retile_config: Option<RetileConfig>,
    /// Retile-phase rank: row closes when `t.st >= retile_rank`, and the
    /// gather emit adds levels at `retile_rank`, `retile_rank+1`,
    /// `retile_rank+2`. Equals `retile_config.rank` when retile is active.
    retile_rank: u8,
    /// Per-row storage of ingested tiles (populated during retile ingest).
    row_chains: Vec<Vec<TaggedTile>>,
    /// Tiles being accumulated for the current row during retile ingest.
    retile_current_row: Vec<TaggedTile>,
    /// Whether the retile sub-phase has observed `Message::End` on its input
    /// source (real `data_input` in pure retile / GatherThenPmu, or the
    /// internal bridge in PmuThenScatter).
    retile_saw_end: bool,
    /// Whether the PMU sub-phase has observed `Message::End` on its input
    /// source (real `data_input` in pure PMU / PmuThenScatter, or the internal
    /// bridge in GatherThenPmu).
    data_input_ended: bool,
    /// Whether the `token_request` stream has delivered its trailing `Message::End`.
    token_request_ended: bool,
    /// Whether the trailing `Message::End` has already been pushed to `token_response`.
    token_response_end_emitted: bool,
    /// Whether the trailing `Message::End` has already been pushed to `data_output`.
    data_output_end_emitted: bool,
    /// Index of the next tile-row in `row_chains` that still needs to be
    /// retile-emitted. Used by the streaming retile path so that completed
    /// `n_heads`-row blocks can be emitted as soon as we have rows beyond
    /// them (so we know they are not the final block).
    retile_emit_row_start: usize,

    // --- Fused-mode state ---
    /// Fusion mode (derived at construction from retile/accum/self_loop fields).
    fused: FusedMode,
    /// Bridge queue between phases when `fused != None`. The producer phase
    /// pushes Tile/End messages here; the consumer phase pops them as if they
    /// were `data_input`. Unused (always empty) when `fused == None`.
    retile_bridge: VecDeque<Message>,
    /// Set once the producer phase has forwarded its terminating `End` token
    /// into `retile_bridge`. Used by both fused directions to drive
    /// termination of the consumer phase.
    bridge_end_forwarded: bool,
}

impl BufferNode {
    /// Construct a new buffer node.
    ///
    /// * `buffer_rank` — PMU/chunk rank (`st >= buffer_rank` closes a chunk).
    ///   Ignored by the retile sub-phase; that phase uses `retile_config.rank`.
    /// * `self_loop_repeat` — number of times to replay each `Ref` on
    ///   `token_response`. `0` means "no PMU replay activity"; any value
    ///   `>= 1` means RepeatStatic replay is active and adds an axis, even
    ///   for count 1. With count 0 references pass through without promotion.
    /// * `retile_config` — when set, a retile sub-phase runs. When also
    ///   combined with active PMU (`self_loop_repeat > 0` or
    ///   `accum_rank.is_some()`), the node enters **fused** mode and the
    ///   direction follows `retile_config.inverse`.
    /// * `accum_rank` — when set, PMU runs in accumulation mode. Only
    ///   permitted together with retile when `retile_config.inverse == true`
    ///   (the PmuThenScatter direction).
    /// * `accum_reduces_t_st_level` — when `accum_rank` is set, controls
    ///   whether the drained tile's `t_st` is decremented (true for logical-
    ///   dim accumulators lowered by `Downtiler::visit_accum`, false for
    ///   purely physical accumulators like the K_hw partial-sum loop).
    /// * `token_promotes_t_st_level` — when the chunk-and-replay path drains
    ///   on a token Ref whose `st` got incremented (i.e. the outer iteration
    ///   boundary set by an upstream/external `RepeatRef`/`RepeatStatic` or
    ///   the internal `self_loop_repeat`), controls whether the same
    ///   increment is also applied to the drained last tile's `t_st`. Set
    ///   `true` for user-authored Bufferize→RepeatRef chains where the
    ///   replay is a *logical* iteration (e.g. broadcasting Q over the N
    ///   axis of K); leave `false` for purely physical scatter/replay
    ///   inserted by `Downtiler::visit_matmul` / `visit_accum`. See
    ///   `materialize_drains` for the transform.
    pub fn new(
        buffer_rank: u8,
        data_input: Receiver<Message>,
        data_output: Sender<Message>,
        token_request: Receiver<Message>,
        token_response: Sender<Message>,
        self_loop_repeat: u16,
        retile_config: Option<RetileConfig>,
        accum_rank: Option<u8>,
        accum_reduces_t_st_level: bool,
        token_promotes_t_st_level: bool,
    ) -> Self {
        if let Some(cfg) = &retile_config {
            // n_heads=0 makes try_retile_emit_pending_into's block loop spin
            // forever without advancing retile_emit_row_start (silent
            // deadlock, not a panic) — see the `have_full = block_size ==
            // n_heads` vacuous-truth trap when n_heads=0. burst=0 would panic
            // inside `Iterator::step_by`, but with a message that doesn't
            // point at the real cause, so we catch it here too.
            assert!(
                cfg.n_heads > 0,
                "BufferNode: RetileConfig.n_heads must be > 0 (got 0) — a zero n_heads makes the \
                 retile-emit loop spin forever without making progress instead of failing fast."
            );
            assert!(
                cfg.burst > 0,
                "BufferNode: RetileConfig.burst must be > 0 (got 0) — a zero burst either panics \
                 inside Iterator::step_by or (depending on call order) never advances the retile \
                 emit loop."
            );
        }
        let token_ref_repeats = self_loop_repeat.max(0);
        let retile_rank = retile_config.map_or(0, |c| c.rank);
        let pmu_active = self_loop_repeat > 0 || accum_rank.is_some();
        let fused = match retile_config {
            Some(cfg) if pmu_active && !cfg.inverse => FusedMode::GatherThenPmu,
            Some(cfg) if pmu_active && cfg.inverse => FusedMode::PmuThenScatter,
            _ => FusedMode::None,
        };
        debug_assert!(
            !(matches!(fused, FusedMode::GatherThenPmu) && accum_rank.is_some()),
            "BufferNode: GatherThenPmu does not support accum_rank in v1"
        );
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
            accum_overwrite: false,
            accum_reduces_t_st_level,
            token_promotes_t_st_level,
            accum_buf: Vec::new(),
            accum_pos: 0,
            accum_last_t_st: 0,
            retile_config,
            retile_rank,
            row_chains: Vec::new(),
            retile_current_row: Vec::new(),
            retile_saw_end: false,
            data_input_ended: false,
            token_request_ended: false,
            token_response_end_emitted: false,
            data_output_end_emitted: false,
            retile_emit_row_start: 0,
            fused,
            retile_bridge: VecDeque::new(),
            bridge_end_forwarded: false,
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
        // Carry the chunk's own logical level (`last.t_st`) on the Ref so any
        // downstream `RepeatRef` / `RepeatStatic` that preserves `t_st` (audit
        // ✅) can pass it back through `token_request`. The drain path uses
        // it together with `token_promotes_t_st_level` to optionally promote
        // the drained tile's `t_st` for outer-iteration boundaries. (Audit
        // bug A2 fixed: previously hardcoded to 0, which silently dropped
        // the chunk's logical level for every user-authored Bufferize→Repeat
        // chain.)
        self.pending_refs.push_back(Ref {
            id,
            st: last.st.saturating_sub(self.buffer_rank),
            t_st: last.t_st,
            stop: true,
            dealloc: true,
        });
    }

    // -----------------------------------------------------------------------
    // Accumulation mode
    // -----------------------------------------------------------------------

    /// Ingest one tile in accumulation mode.
    ///
    pub fn with_accum_overwrite(mut self, overwrite: bool) -> Self {
        self.accum_overwrite = overwrite;
        self
    }

    /// Configured `accum_rank` is one above the stop-token thresholds (same as
    /// BSV PMU `rg_accum_rank`: fill while `st < ar`, drain when `st >= ar` after
    /// the first sub-piece is stored). Comparisons use `ar - 1` so e.g.
    /// `accum_rank = 2` matches the old sim behavior of `accum_rank = 1`.
    ///
    /// *Fill*:  the first sub-piece (tiles until the sub-piece boundary) is
    ///          stored verbatim in `accum_buf`.
    /// *RMW*:   subsequent sub-pieces are element-wise added into `accum_buf`
    ///          at the same positions (position wraps at sub-piece boundaries).
    /// *Drain*: when the drain threshold is reached, the last tile is added,
    ///          its `st` is set to `st - 1`, and the chunk is finalized.
    fn accum_ingest(&mut self, t: TaggedTile, ar: u8) {
        self.accum_last_t_st = t.t_st;
        let eff = ar.saturating_sub(1);
        // eff=0 only when ar=1; keep drain at st>=1 so we do not drain every tile.
        let drain_at = if eff == 0 { 1 } else { eff };
        let subpiece_at = drain_at.saturating_sub(1);

        if self.accum_pos < self.accum_buf.len() {
            if self.accum_overwrite {
                self.accum_buf[self.accum_pos].tile = t.tile;
            } else {
                self.accum_buf[self.accum_pos].tile.data =
                    self.accum_buf[self.accum_pos].tile.data.wrapping_add(t.tile.data);
            }
        } else {
            self.accum_buf.push(t);
        }

        // HWSIM_DF_ACCUM_DRAIN_ON_TST=1 keys the drain on `t_st` instead of `st`
        // when this accumulator collapses a LOGICAL level.
        //
        // Why: the drain condition is `t.st >= drain_at`, purely physical, but a
        // flash-decode merge reduction collapses the CHUNK axis, which is a
        // logical level tracked in `t_st` -- and `accum_reduces_t_st_level` is
        // already set on exactly these accumulators to say so. Measured on the L4
        // region at C=2 (regions=4, finals=8): the finals stream's `st` is
        // {2:7, 4:1}, so the available drain counts are {8, 1, 0} and the needed
        // 4 is NOT among them at any `accum_rank`. The same stream's `t_st` DOES
        // carry a level with exactly 4. So no st-keyed rank can express this
        // reduction; the key itself is wrong.
        //
        // Mirrors the BSV question in `PMUTypes.bsv:152 processStopToken(st, rank)`,
        // which is likewise st-keyed -- so if this is the right semantics the BSV
        // PMU needs the same treatment, not just the simulator.
        let drain_key = if self.accum_reduces_t_st_level
            && std::env::var("HWSIM_DF_ACCUM_DRAIN_ON_TST").map(|v| v == "1").unwrap_or(false)
        {
            t.t_st
        } else {
            t.st
        };
        if drain_key >= drain_at {
            // Drain: set the output st to (incoming_st - 1) and finalize.
            // The drained tile inherits the drain trigger's `t_st`. When this
            // accumulator collapses a *logical* (t_st-tracked) dim
            // (`accum_reduces_t_st_level`), the inherited `t_st` is also
            // decremented so the reduced level disappears from the inferred
            // logical shape downstream. See `T_ST.md` §5 for the full rule.
            let last = self.accum_buf.last_mut().expect("accum_buf non-empty");
            last.st = t.st - 1;
            last.t_st = if self.accum_reduces_t_st_level {
                t.t_st.saturating_sub(1)
            } else {
                t.t_st
            };
            self.current_chunk = std::mem::take(&mut self.accum_buf);
            self.finalize_chunk();
            self.accum_pos = 0;
        } else if drain_key >= subpiece_at {
            // Sub-piece boundary: wrap position back to 0 for the next piece.
            self.accum_pos = 0;
        } else {
            self.accum_pos += 1;
        }
    }

    /// End closes a pending arithmetic reduction just as BSV_PMU's
    /// nonparallel forced drain: virtual stop npDrain(ar)+1, then remove
    /// one physical level. Preserve the latest store's logical stop, with
    /// the normal logical-reduction transform when enabled. Inner tiles
    /// retain their existing boundaries. Empty drains are a no-op.
    fn force_drain_accum_on_close(&mut self) {
        let Some(ar) = self.accum_rank else { return };
        if self.accum_buf.is_empty() {
            return;
        }
        let last = self.accum_buf.last_mut().expect("accum_buf non-empty");
        last.st = ar.saturating_sub(1).max(1);
        last.t_st = if self.accum_reduces_t_st_level {
            self.accum_last_t_st.saturating_sub(1)
        } else {
            self.accum_last_t_st
        };
        self.current_chunk = std::mem::take(&mut self.accum_buf);
        self.finalize_chunk();
        self.accum_pos = 0;
    }

    /// Greedily accept every available message on `data_input` and
    /// `token_request` without touching any sender (so this never blocks).
    ///
    /// `Message::End` on `data_input` flips [`Self::data_input_ended`] and is
    /// otherwise dropped (it is the operator's responsibility to emit the
    /// trailing End on `data_output` / the bridge once all downstream work
    /// is flushed). `Message::End` on `token_request` flips
    /// [`Self::token_request_ended`].
    fn accept_all_inputs(&mut self) -> bool {
        let mut any = false;
        // Bounds how many rounds this call can spend draining `data_input`
        // and `token_request` together. Without a cap, a `data_input`
        // producer that never goes idle (i.e. `data_input.peek()` keeps
        // returning `Something` round after round) keeps `progressed` true
        // forever on its own, so the loop never falls through to return —
        // even though `token_request` is separately checked each round, the
        // *caller* (e.g. `run_pmu`'s outer loop, which sends new
        // `token_response` refs and flushes `data_output` between calls)
        // never gets a turn either. Since sending a new ref is often exactly
        // what would give the token self-loop something new to echo back on
        // `token_request`, this created a real deadlock: `data_output`
        // silently stalls forever downstream once its self-loop partner
        // stops receiving anything to reply to, while `data_input` keeps
        // flowing and finalizing chunks that never get replayed. Capping the
        // rounds guarantees the caller's outer loop always gets a turn.
        const MAX_GREEDY_ROUNDS: usize = 4096;
        for _ in 0..MAX_GREEDY_ROUNDS {
            let mut progressed = false;

            if !self.data_input_ended {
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
                            self.data_input_ended = true;
                            // In accum mode, an end-of-stream while the
                            // running accumulator still has unflushed data is
                            // treated like a virtual drain trigger with
                            // `st = accum_rank` (one rank higher than the
                            // configured drain threshold `ar - 1`). The
                            // partial accumulator is finalised and emitted —
                            // see [`Self::force_drain_accum_on_close`] —
                            // mirroring what would have happened if the
                            // upstream had sent a real drain token before
                            // closing.
                            self.force_drain_accum_on_close();
                            // Unterminated partial chunk on close is still a
                            // graph error in non-accum mode.
                            if !self.current_chunk.is_empty() {
                                panic!(
                                    "BufferNode: data_input ended with {} pending tiles in current chunk (no terminating st >= buffer_rank)",
                                    self.current_chunk.len()
                                );
                            }
                            if !self.accum_buf.is_empty() {
                                panic!(
                                    "BufferNode: data_input ended with {} pending tiles in accum buffer",
                                    self.accum_buf.len()
                                );
                            }
                        }
                        Message::Ref(_) => panic!("BufferNode: unexpected Ref on data_input"),
                    }
                    self.time.incr_cycles(1);
                    progressed = true;
                }
            }

            if !self.token_request_ended {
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
                                token_t_st: r.t_st,
                                dealloc: r.dealloc,
                            });
                        }
                        Message::End => {
                            self.token_request_ended = true;
                        }
                        Message::Tile(_) => {
                            panic!("BufferNode: unexpected Tile on token_request")
                        }
                    }
                    self.time.incr_cycles(1);
                    progressed = true;
                }
            }

            if !progressed {
                break;
            }
            any = true;
        }
        any
    }

    /// Variant of [`Self::accept_all_inputs`] used by GatherThenPmu fused mode:
    /// the PMU consumer reads its data tiles from the internal `retile_bridge`
    /// (filled by the retile sub-phase) instead of `data_input`. Token requests
    /// are still drained from `token_request`. Bridge reads do not advance time
    /// (the bridge is in-memory); only `token_request` reads incur a cycle.
    fn accept_all_inputs_from_bridge(&mut self) -> bool {
        let mut any = false;
        // See the matching cap + comment in `accept_all_inputs`: a
        // `retile_bridge` that never runs dry (the retile/gather producer
        // phase keeps feeding it) would otherwise let this loop run forever
        // without ever returning to the caller's Phase D/E, starving the
        // token self-loop and `data_output` the same way.
        const MAX_GREEDY_ROUNDS: usize = 4096;
        for _ in 0..MAX_GREEDY_ROUNDS {
            let mut progressed = false;

            if let Some(m) = self.retile_bridge.pop_front() {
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
                        // Gather has already delivered every complete tile;
                        // flush PMU arithmetic before any reference End can
                        // retire this phase, exactly as direct data input.
                        self.force_drain_accum_on_close();
                        self.data_input_ended = true;
                    }
                    Message::Ref(_) => {
                        panic!("BufferNode (GatherThenPmu): unexpected Ref on bridge")
                    }
                }
                progressed = true;
            }

            if !self.token_request_ended {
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
                                token_t_st: r.t_st,
                                dealloc: r.dealloc,
                            });
                        }
                        Message::End => {
                            self.token_request_ended = true;
                        }
                        Message::Tile(_) => {
                            panic!("BufferNode: unexpected Tile on token_request")
                        }
                    }
                    self.time.incr_cycles(1);
                    progressed = true;
                }
            }

            if !progressed {
                break;
            }
            any = true;
        }
        any
    }

    fn ref_message_for_repeat(base: &Ref, repeat_idx: u16, num_repeats: u16) -> Message {
        let last = repeat_idx.saturating_add(1) >= num_repeats;
        let mut rr = base.clone();
        if last {
            rr.stop = true;
            // Every configured RepeatStatic adds an axis, including count 1.
            // The identity case is count 0 and bypasses this helper entirely.
            // Match the external RepeatStatic operator and BSV repeat_promotes.
            rr.st = base.st.saturating_add(1);
            rr.dealloc = base.dealloc;
        } else {
            rr.stop = false;
            rr.dealloc = false;
            rr.st = 0;
        }
        Message::Ref(rr)
    }

    /// Expand every pending drain into concrete replay tiles. The destination
    /// is `output_queue` in pure-PMU / GatherThenPmu modes, and `retile_bridge`
    /// in PmuThenScatter mode (so the scatter retile sub-phase can consume
    /// them as if from `data_input`).
    fn materialize_drains(&mut self) {
        let to_bridge = matches!(self.fused, FusedMode::PmuThenScatter);
        while let Some(d) = self.pending_drains.pop_front() {
            // Take ownership of the chunk so the borrow on `self.buffers`
            // doesn't conflict with the mutable push into the sink below.
            let vec: Vec<TaggedTile> = if d.dealloc {
                self.buffers.remove(&d.id).unwrap_or_else(|| {
                    panic!("BufferNode: drain id {} not in buffers", d.id);
                })
            } else {
                self.buffers
                    .get(&d.id)
                    .unwrap_or_else(|| {
                        panic!("BufferNode: drain id {} not in buffers", d.id)
                    })
                    .clone()
            };
            let len = vec.len();
            for (idx, t) in vec.iter().enumerate() {
                let last_tile = idx == len - 1;
                let st_out = if last_tile && d.dealloc {
                    self.buffer_rank.saturating_add(d.token_st)
                } else if last_tile {
                    self.buffer_rank
                } else {
                    t.st
                };
                // `t_st`:
                //   * Default (downtiler-created scatter / per-lane partial-
                //     sum Bufferizes): pass through verbatim — the replay is
                //     a hardware iteration, not a new logical dim.
                //   * `token_promotes_t_st_level` (user-authored Bufferize
                //     closed by an external RepeatRef/RepeatStatic): the
                //     drained last tile of a dealloc'ing chunk gets the
                //     same delta that `st_out` adds *above the chunk's
                //     natural last-tile `st`*. That delta —
                //     `(st_out - t.st) = (buffer_rank + token_st - t.st)` —
                //     is exactly the number of outer logical levels added
                //     by the Repeat\* on the token loop (each cycle bumps
                //     the Ref's `st` by 1 on its last copy); it is `0`
                //     when the chunk simply closed past its rank without
                //     any outer iteration. Using `(st_out - t.st)` as the
                //     promotion preserves the `t_st <= st` invariant even
                //     when the input stream itself supplied `t.t_st == t.st`
                //     (which is legal for inner-most-of-everything tiles).
                //     `token_t_st` is captured for future use by Repeat
                //     operators that bump `t_st` on Refs directly; for now
                //     the delta lives entirely in `(st_out - t.st)`
                //     (mirroring how RepeatRef/RepeatStatic bump only the
                //     Ref's `st`).
                //
                // The K_log accum case (accum_rank.is_some()) is handled in
                // `accum_ingest` instead (see `accum_reduces_t_st_level`
                // flag and T_ST.md §5).
                // let _ = d.token_t_st;

                // let t_st_out = if d.dealloc && self.token_promotes_t_st_level && (t.t_st >= self.buffer_rank - 2) && d.token_st > 0 {
                //     t.t_st.saturating_add(1)
                // } else {
                //     t.t_st
                // };

                let t_st_out = if self.token_promotes_t_st_level && d.dealloc && (t.t_st >= self.buffer_rank.saturating_sub(2)) {
                    self.buffer_rank.saturating_add(d.token_st).saturating_sub(2)
                } else if self.token_promotes_t_st_level && (t.t_st >= self.buffer_rank.saturating_sub(2)) {
                    self.buffer_rank.saturating_sub(2)
                } else {
                    t.t_st
                };
                // let t_st_out = t.t_st;

                // let t_st_out = if last_tile && d.dealloc && self.token_promotes_t_st_level {
                //     // let delta = st_out.saturating_sub(t.st);
                //     // t.t_st.saturating_add(1)
                //     t.t_st
                // } else {
                //     t.t_st
                // };
                let msg = Message::Tile(TaggedTile {
                    tile: t.tile,
                    st: st_out,
                    t_st: t_st_out,
                });
                if to_bridge {
                    self.retile_bridge.push_back(msg);
                } else {
                    self.output_queue.push_back(msg);
                }
            }
        }
    }

    // -----------------------------------------------------------------------
    // Retile mode
    // -----------------------------------------------------------------------

    /// Ingest one tile into per-row storage. When a row is complete (signalled
    /// by `st >= retile_rank`), finalize it and push to `row_chains`.
    fn retile_ingest(&mut self, t: TaggedTile) {
        self.retile_current_row.push(t);
        if t.st >= self.retile_rank {
            let row = std::mem::take(&mut self.retile_current_row);
            self.row_chains.push(row);
        }
    }

    /// Streaming retile-emit: push as many ready blocks as possible into
    /// `output_queue` without waiting for the full input to arrive. See
    /// [`Self::try_retile_emit_pending_into`] for the implementation.
    fn try_retile_emit_pending(&mut self, finalize: bool) {
        // Take output_queue out so we can pass &mut to the inner fn alongside
        // &self.row_chains.
        let mut sink = std::mem::take(&mut self.output_queue);
        self.try_retile_emit_pending_into(&mut sink, finalize);
        self.output_queue = sink;
    }

    /// Same as [`Self::try_retile_emit_pending`] but pushes the produced
    /// tiles into the caller-provided `sink` instead of `self.output_queue`.
    ///
    /// Used by fused mode to route the retile sub-phase's emit into the
    /// internal `retile_bridge` (GatherThenPmu) or into `output_queue`
    /// (pure retile / PmuThenScatter).
    fn try_retile_emit_pending_into(
        &mut self,
        sink: &mut VecDeque<Message>,
        finalize: bool,
    ) {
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
        let retile_rank = self.retile_rank;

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

                        // Row/col-group boundaries for the *this block* (as
                        // opposed to `last_in_tile*` above, which are keyed
                        // on the configured `n_heads`/`burst` and only mean
                        // "last" for a full, non-trailing block). Used below
                        // by the inverse/fold formula, which needs to know
                        // about the last row of a possibly-partial trailing
                        // block.
                        let inv_last_in_burst = b == burst_in_block - 1;
                        let inv_last_row =
                            head == block_size - 1 && inv_last_in_burst;
                        let inv_last_row_and_col =
                            inv_last_row && col_start + burst >= n_cols;

                        let st = if is_inverse {
                            // Scatter: does not reorder data, only re-unites
                            // the n_heads×burst grouping a matching gather
                            // would have added — i.e. `[ty, tx, y, x] →
                            // [ty*y, tx*x]`, folding the tile-size factor
                            // (`n_heads`) back into the axis it tiles rather
                            // than keeping it as its own output dimension.
                            // That fold is *why* an ordinary burst-chunk
                            // completion (any row) and a row completion (any
                            // col-group) share the same low-level boundary
                            // (1): downstream shape inference is meant to
                            // recover one merged axis, not `n_heads` as a
                            // separate dim.
                            //
                            // That merge is only meaningful when `burst > 1`
                            // gives it something to merge with; when
                            // `burst == 1`, every tile trivially completes
                            // its own 1-element "chunk", so that signal alone
                            // can't distinguish an ordinary tile from a row
                            // boundary. In that case only the last row of the
                            // block (not yet the last col-group) gets the "1"
                            // marker, so downstream shape inference can still
                            // recover the row dimension instead of seeing a
                            // spurious boundary on every single tile.
                            //
                            // The block's very last chunk (last row, last
                            // col-group) folds in `orig.st` with the 2 levels
                            // a gather would have added stripped back out, so
                            // outer boundaries (including the very last tile
                            // of the whole stream) survive the fold instead
                            // of being flattened to the same value as every
                            // other block boundary.
                            if inv_last_row_and_col {
                                orig.st.saturating_sub(2)
                            } else if inv_last_in_burst && (burst > 1 || inv_last_row) {
                                1
                            } else {
                                0
                            }
                        } else if last_in_tile_row {
                            // Preserve higher-level stop-token structure from
                            // the input. The last col of the last row in a
                            // block carries the row terminator's `st` (>=
                            // `retile_rank`); shifting by +2 accounts for the
                            // two inner levels added by the gather. For an
                            // inner-only row end this yields `retile_rank +
                            // 2` (no change). For row ends that also close
                            // higher dims, this propagates those extra wrap
                            // levels — without this, all intermediate higher
                            // boundaries are flattened into a single "super-
                            // row" dim in the downstream shape inference.
                            // `.max` is defensive against rows flushed without
                            // a terminator on a closing `data_input`.
                            orig.st.max(retile_rank) + 2
                        } else if last_in_tile {
                            retile_rank + 1
                        } else if last_in_burst {
                            retile_rank
                        } else {
                            0
                        };

                        sink.push_back(Message::Tile(TaggedTile {
                            tile: orig.tile,
                            st,
                            t_st: orig.t_st,
                        }));
                    }
                }
            }

            self.retile_emit_row_start += block_size;
        }
    }

    /// Main loop for **pure retile** mode (today's behavior):
    /// `data_input` → retile → `data_output`.
    fn run_retile(&mut self) {
        loop {
            // ---- Phase 1: greedily ingest all available tiles ----
            loop {
                if self.retile_saw_end {
                    break;
                }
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
                    PeekResult::Nothing(_) => break,
                    PeekResult::Closed => {
                        panic!("BufferNode retile: data_input closed without Message::End");
                    }
                }
            }

            // On End, flush any partial row that didn't get a terminating
            // stop token before emitting trailers.
            if self.retile_saw_end && !self.retile_current_row.is_empty() {
                let row = std::mem::take(&mut self.retile_current_row);
                self.row_chains.push(row);
            }

            // ---- Phase 2: emit any blocks that are now ready ----
            self.try_retile_emit_pending(self.retile_saw_end);

            // ---- Phase 3: send one output tile per iteration (may block) ----
            if let Some(msg) = self.output_queue.pop_front() {
                enqueue_now(&self.time, &self.data_output, msg);
                self.time.incr_cycles(1);
                continue;
            }

            // ---- Termination: input ended and everything emitted ----
            if self.retile_saw_end
                && self.retile_emit_row_start == self.row_chains.len()
                && self.output_queue.is_empty()
            {
                if !self.data_output_end_emitted {
                    enqueue_now(&self.time, &self.data_output, Message::End);
                    self.data_output_end_emitted = true;
                    self.time.incr_cycles(1);
                }
                return;
            }

            // ---- Idle: advance time toward earliest proof ----
            if !self.retile_saw_end {
                if let PeekResult::Nothing(t) = self.data_input.peek() {
                    advance_on_nothing(&self.time, t);
                } else {
                    self.time.incr_cycles(1);
                }
            } else {
                self.time.incr_cycles(1);
            }
        }
    }

    /// Pure-PMU main loop: drains `data_input` and `token_request`,
    /// finalizes chunks, replays via `materialize_drains`, and emits to
    /// `data_output` / `token_response`.
    ///
    /// Refs and output tiles are drained in bulk after each input batch so
    /// that accumulated results flow concurrently with ongoing upstream
    /// compute (rather than queuing until the input stream ends).
    fn run_pmu(&mut self) {
        loop {
            // ---- Phase 1: greedily accept all available inputs (never blocks) ----
            self.accept_all_inputs();

            // ---- Phase 2: turn pending drains into output tiles (local only) ----
            self.materialize_drains();

            // ---- Phase 3: emit one pending Ref on token_response ----
            // Yield to the receive side between sends: a folded token loop
            // can be this same context's bounded channel.
            let sent_ref = self.try_send_one_ref_or_repeat();

            // Once data_input has ended AND every Ref / repeat has been emitted,
            // push the trailing End on token_response.
            if self.data_input_ended
                && !sent_ref
                && self.pending_refs.is_empty()
                && self.ref_repeat.is_none()
                && !self.token_response_end_emitted
            {
                enqueue_now(&self.time, &self.token_response, Message::End);
                self.token_response_end_emitted = true;
                self.time.incr_cycles(1);
            }

            // ---- Phase 4: accept Refs that arrived via self-loop, materialize ----
            self.accept_all_inputs();
            self.materialize_drains();

            // ---- Phase 5: drain ALL pending output tiles ----
            let mut sent_output = false;
            while let Some(msg) = self.output_queue.pop_front() {
                enqueue_now(&self.time, &self.data_output, msg);
                self.time.incr_cycles(1);
                sent_output = true;
            }
            if sent_output {
                continue;
            }

            // ---- Termination ----
            let internal_idle = self.pmu_internal_idle();
            if self.data_input_ended && self.token_request_ended && internal_idle {
                if !self.token_response_end_emitted {
                    enqueue_now(&self.time, &self.token_response, Message::End);
                    self.token_response_end_emitted = true;
                    self.time.incr_cycles(1);
                }
                if !self.data_output_end_emitted {
                    enqueue_now(&self.time, &self.data_output, Message::End);
                    self.data_output_end_emitted = true;
                    self.time.incr_cycles(1);
                }
                if !self.current_chunk.is_empty() {
                    panic!("BufferNode: terminated with partial chunk");
                }
                if !self.buffers.is_empty() {
                    panic!(
                        "BufferNode: terminated with {} unreplayed buffer(s)",
                        self.buffers.len()
                    );
                }
                return;
            }
            // Wait for the replay loop's End acknowledgement. An idle PMU
            // may still have an external Repeat forwarding that End; exiting
            // early closes its destination channel while it is still sending.

            // ---- Idle: advance time toward earliest proof ----
            let dp = self.data_input.peek();
            let tp = self.token_request.peek();
            let mut proof = None;
            if !self.data_input_ended {
                if let PeekResult::Nothing(t) = dp {
                    proof = Some(t);
                }
            }
            if !self.token_request_ended {
                if let PeekResult::Nothing(t) = tp {
                    proof = Some(match proof {
                        Some(u) => if u.time() <= t.time() { u } else { t },
                        None => t,
                    });
                }
            }
            if let Some(t) = proof {
                advance_on_nothing(&self.time, t);
            } else {
                self.time.incr_cycles(1);
            }
        }
    }

    /// True iff PMU sub-state holds no in-flight work.
    fn pmu_internal_idle(&self) -> bool {
        self.current_chunk.is_empty()
            && self.accum_buf.is_empty()
            && self.buffers.is_empty()
            && self.pending_refs.is_empty()
            && self.pending_drains.is_empty()
            && self.output_queue.is_empty()
            && self.ref_repeat.is_none()
    }

    /// Try to send one Ref (or one step of an in-flight ref repeat) on
    /// `token_response`. Returns `true` if something was sent (caller should
    /// `continue` the main loop) or `false` if there were no pending refs.
    fn try_send_one_ref_or_repeat(&mut self) -> bool {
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
            return true;
        }
        if let Some(r) = self.pending_refs.pop_front() {
            if self.token_ref_repeats == 0 {
                enqueue_now(&self.time, &self.token_response, Message::Ref(r));
            } else {
                self.ref_repeat = Some(RefRepeatState {
                    base: r,
                    repeat_idx: 0,
                });
            }
            self.time.incr_cycles(1);
            return true;
        }
        false
    }

    /// Fused **GatherThenPmu**: retile (forward) feeds PMU chunk-and-replay.
    ///
    /// External `data_input` → retile (forward) → `retile_bridge` → PMU →
    /// external `data_output`. `token_request` / `token_response` are the
    /// real external channels driving the PMU self-loop.
    fn run_gather_then_pmu(&mut self) {
        loop {
            // ---- Phase A: drain data_input into retile rows ----
            loop {
                if self.retile_saw_end {
                    break;
                }
                match self.data_input.peek() {
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.data_input.dequeue(&self.time).unwrap().data;
                        match m {
                            Message::Tile(t) => self.retile_ingest(t),
                            Message::End => self.retile_saw_end = true,
                            Message::Ref(_) => {
                                panic!("BufferNode (GatherThenPmu): unexpected Ref on data_input")
                            }
                        }
                        self.time.incr_cycles(1);
                    }
                    PeekResult::Nothing(_) => break,
                    PeekResult::Closed => panic!(
                        "BufferNode (GatherThenPmu): data_input closed without Message::End"
                    ),
                }
            }

            if self.retile_saw_end && !self.retile_current_row.is_empty() {
                let row = std::mem::take(&mut self.retile_current_row);
                self.row_chains.push(row);
            }

            // ---- Phase B: emit ready retile blocks into the bridge ----
            let mut bridge = std::mem::take(&mut self.retile_bridge);
            self.try_retile_emit_pending_into(&mut bridge, self.retile_saw_end);
            self.retile_bridge = bridge;
            if self.retile_saw_end
                && self.retile_emit_row_start == self.row_chains.len()
                && !self.bridge_end_forwarded
            {
                self.retile_bridge.push_back(Message::End);
                self.bridge_end_forwarded = true;
            }

            // ---- Phase C: PMU consumes from the bridge + token_request ----
            self.accept_all_inputs_from_bridge();
            self.materialize_drains();

            // ---- Phase D: emit one pending Ref on token_response ----
            // Yield to the receive side between sends: a folded token loop
            // can be this same context's bounded channel.
            let sent_ref = self.try_send_one_ref_or_repeat();

            // Push the trailing End on token_response once all Refs have
            // drained and the PMU sub-phase's input has ended.
            if self.data_input_ended
                && !sent_ref
                && self.pending_refs.is_empty()
                && self.ref_repeat.is_none()
                && !self.token_response_end_emitted
            {
                enqueue_now(&self.time, &self.token_response, Message::End);
                self.token_response_end_emitted = true;
                self.time.incr_cycles(1);
            }

            // ---- Phase E: accept any self-loop replies the sends above
            // just triggered, then drain ALL pending output tiles.
            // Unconditional (never gated behind Phase D's ref-send via an
            // early `continue`, as it previously was) so a continuously
            // refilled `pending_refs` backlog on the token self-loop can't
            // starve `data_output` forever while the self-loop keeps
            // spinning.
            self.accept_all_inputs_from_bridge();
            self.materialize_drains();
            let mut sent_output = false;
            while let Some(msg) = self.output_queue.pop_front() {
                enqueue_now(&self.time, &self.data_output, msg);
                self.time.incr_cycles(1);
                sent_output = true;
            }
            if sent_output {
                continue;
            }

            // ---- Termination ----
            let producer_drained = self.retile_saw_end
                && self.retile_emit_row_start == self.row_chains.len()
                && self.retile_current_row.is_empty();
            let bridge_drained = self.retile_bridge.is_empty();
            let pmu_idle = self.pmu_internal_idle();
            let token_done = self.token_request_ended && pmu_idle;
            if producer_drained && bridge_drained && self.data_input_ended && token_done {
                if !self.token_response_end_emitted {
                    enqueue_now(&self.time, &self.token_response, Message::End);
                    self.token_response_end_emitted = true;
                    self.time.incr_cycles(1);
                }
                if !self.data_output_end_emitted {
                    enqueue_now(&self.time, &self.data_output, Message::End);
                    self.data_output_end_emitted = true;
                    self.time.incr_cycles(1);
                }
                if !self.current_chunk.is_empty() {
                    panic!(
                        "BufferNode (GatherThenPmu): terminated with partial chunk"
                    );
                }
                if !self.buffers.is_empty() {
                    panic!(
                        "BufferNode (GatherThenPmu): terminated with {} unreplayed buffer(s)",
                        self.buffers.len()
                    );
                }
                return;
            }

            // ---- Idle: advance time toward earliest external proof ----
            let mut proof = None;
            if !self.retile_saw_end {
                if let PeekResult::Nothing(t) = self.data_input.peek() {
                    proof = Some(t);
                }
            }
            if !self.token_request_ended {
                if let PeekResult::Nothing(t) = self.token_request.peek() {
                    proof = Some(match proof {
                        Some(u) => if u.time() <= t.time() { u } else { t },
                        None => t,
                    });
                }
            }
            if let Some(t) = proof {
                advance_on_nothing(&self.time, t);
            } else {
                self.time.incr_cycles(1);
            }
        }
    }

    /// Drain `retile_bridge` into retile-phase row chains. Bridge reads are
    /// time-free (in-memory). End on the bridge sets `retile_saw_end` but
    /// does *not* re-set `bridge_end_forwarded` — only the producer side
    /// flips that flag.
    fn retile_drain_bridge(&mut self) {
        while let Some(m) = self.retile_bridge.pop_front() {
            match m {
                Message::Tile(t) => self.retile_ingest(t),
                Message::End => self.retile_saw_end = true,
                Message::Ref(_) => {
                    panic!("BufferNode (PmuThenScatter): unexpected Ref on bridge")
                }
            }
        }
    }

    /// True iff PMU sub-state holds no in-flight producer work. Stricter
    /// than [`Self::pmu_internal_idle`] only insofar as it also requires
    /// `pending_refs` to be drained (i.e. all chunks have already been
    /// announced via Refs). Output_queue is *not* checked because in
    /// PmuThenScatter mode the PMU sub-phase emits into `retile_bridge`,
    /// not `output_queue`.
    fn pmu_producer_idle(&self) -> bool {
        self.current_chunk.is_empty()
            && self.accum_buf.is_empty()
            && self.buffers.is_empty()
            && self.pending_refs.is_empty()
            && self.pending_drains.is_empty()
            && self.ref_repeat.is_none()
    }

    /// Fused **PmuThenScatter**: PMU (with optional accum) feeds inverse retile.
    ///
    /// External `data_input` → PMU (chunk/accum + replay) → `retile_bridge`
    /// → retile (inverse / scatter) → external `data_output`. The PMU
    /// `token_request` / `token_response` are the real external channels
    /// driving the PMU self-loop; the retile phase sees the bridge in place
    /// of `data_input`.
    fn run_pmu_then_scatter(&mut self) {
        loop {
            // ---- Phase A: PMU consumes data_input + token_request ----
            self.accept_all_inputs();
            self.materialize_drains();

            // ---- Phase B: emit one pending Ref on token_response ----
            // Yield to the receive side between sends: a folded token loop
            // can be this same context's bounded channel.
            let sent_ref = self.try_send_one_ref_or_repeat();

            // Push the trailing End on token_response once all Refs have
            // drained and the PMU sub-phase's input (data_input) has ended.
            if self.data_input_ended
                && !sent_ref
                && self.pending_refs.is_empty()
                && self.ref_repeat.is_none()
                && !self.token_response_end_emitted
            {
                enqueue_now(&self.time, &self.token_response, Message::End);
                self.token_response_end_emitted = true;
                self.time.incr_cycles(1);
            }

            // ---- Phase B': push Message::End into the bridge once the PMU
            //                producer is fully drained, so the scatter
            //                sub-phase knows no more tiles will arrive.
            if self.data_input_ended && self.pmu_producer_idle() && !self.bridge_end_forwarded {
                self.retile_bridge.push_back(Message::End);
                self.bridge_end_forwarded = true;
            }

            // ---- Phase C: scatter retile consumes the bridge ----
            self.retile_drain_bridge();
            if self.retile_saw_end && !self.retile_current_row.is_empty() {
                let row = std::mem::take(&mut self.retile_current_row);
                self.row_chains.push(row);
            }

            // ---- Phase D: emit ready retile blocks into output_queue ----
            let mut sink = std::mem::take(&mut self.output_queue);
            self.try_retile_emit_pending_into(&mut sink, self.retile_saw_end);
            self.output_queue = sink;

            // ---- Phase E: drain ALL pending output tiles. Unconditional
            // (never gated behind Phase B's ref-send above via an early
            // `continue`, as it previously was) so a continuously refilled
            // `pending_refs` backlog on the token self-loop can't starve
            // `data_output` forever while the self-loop keeps spinning —
            // see the GatherThenPmu twin of this bug.
            let mut sent_output = false;
            while let Some(msg) = self.output_queue.pop_front() {
                enqueue_now(&self.time, &self.data_output, msg);
                self.time.incr_cycles(1);
                sent_output = true;
            }
            if sent_output {
                continue;
            }

            // ---- Termination ----
            let producer_idle = self.pmu_producer_idle();
            let retile_drained = self.retile_emit_row_start == self.row_chains.len()
                && self.retile_current_row.is_empty();
            let token_done = self.token_request_ended;
            if self.data_input_ended
                && producer_idle
                && self.retile_saw_end
                && self.retile_bridge.is_empty()
                && retile_drained
                && self.output_queue.is_empty()
                && token_done
            {
                if !self.token_response_end_emitted {
                    enqueue_now(&self.time, &self.token_response, Message::End);
                    self.token_response_end_emitted = true;
                    self.time.incr_cycles(1);
                }
                if !self.data_output_end_emitted {
                    enqueue_now(&self.time, &self.data_output, Message::End);
                    self.data_output_end_emitted = true;
                    self.time.incr_cycles(1);
                }
                if !self.current_chunk.is_empty() {
                    panic!(
                        "BufferNode (PmuThenScatter): terminated with partial chunk"
                    );
                }
                if !self.buffers.is_empty() {
                    panic!(
                        "BufferNode (PmuThenScatter): terminated with {} unreplayed buffer(s)",
                        self.buffers.len()
                    );
                }
                return;
            }

            // ---- Idle: advance time toward earliest external proof ----
            let mut proof = None;
            if !self.data_input_ended {
                if let PeekResult::Nothing(t) = self.data_input.peek() {
                    proof = Some(t);
                }
            }
            if !self.token_request_ended {
                if let PeekResult::Nothing(t) = self.token_request.peek() {
                    proof = Some(match proof {
                        Some(u) => if u.time() <= t.time() { u } else { t },
                        None => t,
                    });
                }
            }
            if let Some(t) = proof {
                advance_on_nothing(&self.time, t);
            } else {
                self.time.incr_cycles(1);
            }
        }
    }
}

impl Context for BufferNode {
    fn init(&mut self) {}

    fn run(&mut self) {
        match self.fused {
            FusedMode::None if self.retile_config.is_some() => self.run_retile(),
            FusedMode::None => self.run_pmu(),
            FusedMode::GatherThenPmu => self.run_gather_then_pmu(),
            FusedMode::PmuThenScatter => self.run_pmu_then_scatter(),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::println;

use super::*;
    use dam::simulation::{ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;
    use graphviz_rust::print;
    use crate::compiler::df::data::Tile;
use crate::compiler::df::test_utils::test_utils::*;

    fn accum_fixture(ar: u8, logical: bool) -> BufferNode {
        let mut pb = ProgramBuilder::default();
        let (_, rd) = pb.unbounded::<Message>();
        let (so, _) = pb.unbounded::<Message>();
        let (st, rt) = pb.unbounded::<Message>();
        BufferNode::new(1, rd, so, rt, st, 0, None, Some(ar), logical, false)
    }

    fn tagged(data: u128, st: u8, t_st: u8) -> TaggedTile {
        TaggedTile {tile: Tile {data, ..Default::default() }, st, t_st}
    }

    #[test]
    fn accum_end_flush_uses_latest_logical_stop_and_preserves_inner_boundaries() {
        for logical in [false, true] {
            let mut node = accum_fixture(4, logical);
            for t in [tagged(1, 1, 1), tagged(2, 2, 2),
                      tagged(10, 1, 6), tagged(20, 2, 7)] {
                node.accum_ingest(t, 4);
            }
            node.force_drain_accum_on_close();
            assert_eq!(node.buffers[&0], vec![tagged(11,1,1), tagged(22,3,if logical {6} else {7})]);
            assert!(node.accum_buf.is_empty());
            assert_eq!(node.pending_refs.len(), 1);
            node.force_drain_accum_on_close();
            assert_eq!(node.pending_refs.len(), 1, "End must not duplicate a drain");
        }
    }

    #[test]
    fn accum_end_flush_rank_one_retains_minimum_drain_boundary() {
        let mut node = accum_fixture(1, false);
        node.accum_ingest(tagged(3,0,4),1);
        node.accum_ingest(tagged(5,0,6),1);
        node.force_drain_accum_on_close();
        assert_eq!(node.buffers[&0], vec![tagged(8,1,6)]);
    }

    #[test]
    fn accum_end_flush_from_gather_bridge_precedes_reference_retirement() {
        let mut node = accum_fixture(4, false);
        // This unit fixture exercises only the in-memory data bridge.
        node.token_request_ended = true;
        node.retile_bridge.extend([Message::Tile(tagged(3,2,4)),
            Message::Tile(tagged(5,2,6)), Message::End]);
        assert!(node.accept_all_inputs_from_bridge());
        assert!(node.data_input_ended);
        assert!(node.accum_buf.is_empty());
        assert_eq!(node.buffers[&0], vec![tagged(8,3,6)]);
        assert_eq!(node.pending_refs.len(),1);
        assert!(!node.token_response_end_emitted);
        assert!(!node.data_output_end_emitted);
    }

    #[test]
    fn accum_end_flush_empty_creates_no_reference() {
        let mut node = accum_fixture(4,false);
        node.force_drain_accum_on_close();
        assert!(node.buffers.is_empty());
        assert!(node.pending_refs.is_empty());
    }

    #[test]
    fn internal_repeat_preserves_singleton_axis() {
        // RepeatStatic(1) adds an axis just like RepeatStatic(2). Zero is
        // the separate identity/no-repeat configuration.
        for count in [1u16, 2] {
            let mut pb = ProgramBuilder::default();
            let (sd, rd) = pb.unbounded::<Message>();
            let (so, ro) = pb.unbounded::<Message>();
            let (st, rt) = pb.unbounded::<Message>();
            pb.add_child(GeneratorContext::new(
                || Box::new(data_then_end(gen_stream(&[2, 2, 4])).into_iter()), sd,
            ));
            let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
            pb.add_child(Collector::new(ro, results.clone()));
            pb.add_child(BufferNode::new(2, rd, so, rt, st, count, None, None, false, true));
            let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
            assert!(executed.passed());
            let results = results.lock().unwrap();
            let got = extract_tiles_with_st(&results);
            assert_eq!(got.len(), 16 * count as usize);
            for (i, (_, st)) in got.iter().enumerate() {
                let expected = if (i + 1) % (8 * count as usize) == 0 {
                    if i + 1 == got.len() { 4 } else { 3 }
                } else if (i + 1) % 8 == 0 { 2 }
                else if (i + 1) % 4 == 0 { 1 } else { 0 };
                assert_eq!(*st, expected, "count={count}, tile={i}");
            }
        }
    }

    #[test]
    fn empty_buffer_waits_for_external_replay_end() {
        use crate::compiler::df::operators::RepeatStatic;
        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_refs, r_refs) = pb.unbounded::<Message>();
        let (s_requests, r_requests) = pb.unbounded::<Message>();
        pb.add_child(GeneratorContext::new(
            || Box::new(std::iter::once(Message::End)), s_data,
        ));
        dead_receiver(&mut pb, r_out);
        pb.add_child(RepeatStatic::new(2, r_refs, s_requests));
        pb.add_child(BufferNode::new(
            1, r_data, s_out, r_requests, s_refs, 1, None, None, false, true,
        ));
        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        assert!(executed.passed(), "replay loop must deliver its trailing End before buffer exits");
    }


    /// Accumulate along the rank-3 dimension (size 5) of a `[4, 5, 4, 4]`
    /// input, cutting that dim out of the stream entirely.
    ///
    /// Input:  4×5×4×4 = 320 tiles, data = flat index 0..319
    /// Output: 4×4×4   =  64 tiles (the size-5 dim at rank 3 is summed away)
    ///
    /// `buffer_rank = 2` → PMU chunks of 4×4 = 16 tiles (one inner
    /// sub-piece). `accum_rank = 4` → effective sub-piece boundary at
    /// `st ≥ 2`, drain at `st ≥ 3` (the configured rank is one above the
    /// stop-token level being folded; see `accum_ingest`).
    ///
    /// Sub-piece size = 4×4 = 16 tiles.  Each accum group has 5 sub-pieces
    /// (summed element-wise into the same `accum_buf` positions).  4 groups
    /// total (outer dim = 4).
    ///
    /// Output stop tokens reflect the post-fold shape `[4, 4, 4]`:
    ///   st=1 every 4 tiles (inner dim), st=2 every 16 tiles (mid dim),
    ///   st=3 at the very last tile (outer dim end, bumped by the final
    ///   drain).
    #[test]
    fn accum_higher_order() {
        const SHAPE: [u32; 4] = [4, 5, 4, 4];
        let total: u32 = SHAPE.iter().product();
        assert_eq!(total, 320);

        let input_msgs = gen_stream(&SHAPE);

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,           // no repeat axis: drain each accumulation once
            None,        // no retile
            Some(4),     // accum_rank = 4 (fold stop level 3)
            false,       // accum_reduces_t_st_level (physical accum in test)
            false,       // token_promotes_t_st_level (physical self-loop replay)
        ));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);

        // Build the expected stream programmatically. Each accum group sums
        // 5 sub-pieces of 16 tiles, replayed once. The chunk's last tile
        // (position 15 within the chunk) gets its st bumped on replay:
        //   * groups 0..2: drain trigger `st = 3`, `last.st = 3-1 = 2`,
        //     `Ref.st = 2 - buffer_rank = 0`, replay last `st = 2 + 0 = 2`
        //     — coincides with the interior `st=2` so no visible change.
        //   * group 3: drain trigger `st = 4` (also closes the outer dim),
        //     `last.st = 4-1 = 3`, `Ref.st = 3 - buffer_rank = 1`, replay
        //     last `st = 2 + 1 = 3` — the only `st = 3` in the whole
        //     output, encoding the outer `[4, ...]` dim boundary.
        const SUBPIECE: u32 = 16;
        const ACCUM: u32 = 5;
        const GROUPS: u32 = 4;
        let mut expected: Vec<(u128, u8)> = Vec::with_capacity((GROUPS * SUBPIECE) as usize);
        for g in 0..GROUPS {
            for k in 0..SUBPIECE {
                let mut data: u128 = 0;
                for j in 0..ACCUM {
                    let pos = g * ACCUM * SUBPIECE + j * SUBPIECE + k;
                    data = data.wrapping_add(pos as u128);
                }
                let st: u8 = if k + 1 == SUBPIECE {
                    // Last tile of chunk: drain-bumped to encode the
                    // mid-dim end (st=2) or, for the final group, the
                    // outer-dim end (st=3).
                    if g + 1 == GROUPS { 3 } else { 2 }
                } else if (k + 1) % 4 == 0 {
                    // Inner-dim (size 4) boundary, preserved from the
                    // first sub-piece's push into accum_buf.
                    1
                } else {
                    0
                };
                expected.push((data, st));
            }
        }

        assert_eq!(got.len(), 64, "output should be 4×4×4 = 64 tiles");
        assert_eq!(got, expected, "accum on [4,5,4,4] → [4,4,4] mismatch");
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
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,
            Some(RetileConfig {
                n_heads: 2,
                burst: 2,
                source_tile: 1,
                target_tile: 2,
                inverse: false,
                rank: 1,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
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
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,
            Some(RetileConfig {
                n_heads: 4,
                burst: 4,
                source_tile: 1,
                target_tile: 4,
                inverse: false,
                rank: 1,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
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
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,
            Some(RetileConfig {
                n_heads: T as u16,
                burst: T as u16,
                source_tile: 1,
                target_tile: T as u16,
                inverse: false,
                rank: 1,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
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
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,
            Some(RetileConfig {
                n_heads: T as u16,
                burst: T as u16,
                source_tile: 1,
                target_tile: T as u16,
                inverse: false,
                rank: 1,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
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
            0,
            Some(RetileConfig {
                n_heads: TILES_PER_DIM as u16,
                burst: T as u16,
                source_tile: T as u16,
                target_tile: 1,
                inverse: false,
                rank: 2,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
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

    /// Input: Column-Wise Retile of [1, 1, 8, 2, 1] → retile back to [1, 1, 2, 8].
    ///
    #[test]
    fn test_infer_shape_from_st() {
        // Test that we can infer shape from st sequence.
        // The inferred shape may differ from original (especially in dimension order or implicit singletons),
        // but total element count must always match.
        let test_cases = vec![
            vec![1, 1, 8, 2, 1],
            vec![2, 3, 4, 5],
            vec![4, 4],
            vec![1, 16],
        ];

        for original in test_cases {
            let stream = gen_stream(&original);
            let st_seq = extract_st(&stream);
            let inferred = infer_shape_from_st(&st_seq);

            let total_original: u32 = original.iter().product();
            let total_inferred: u32 = inferred.iter().product();

            println!(
                "Original shape: {:?} (total: {}), Inferred from st: {:?} (total: {})",
                original, total_original, inferred, total_inferred
            );

            // The key invariant: total element count is preserved
            assert_eq!(
                total_inferred, total_original,
                "Total element count mismatch: original {:?} has {}, inferred {:?} has {}",
                original, total_original, inferred, total_inferred
            );
        }
    }

    #[test]
    fn retile_col() {

        let mut pb = ProgramBuilder::default();
        
        let BEFORE_RETILE_COL_LENGTH = 1;
        let RETILE_COL_LENGTH = 8;
        // burst=1: read a single column at a time across all 8 row-heads so
        // the shared retile loop actually interleaves the rows (a genuine
        // transpose); a burst spanning the full row width would just
        // concatenate each head's row in place (no reordering).
        let NON_RETILE_ROW_WIDTH = 1;

        let (s_in, r_in) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();

        // Dead token channels for both buffers (unused in retile mode)
        let (s_tok1_req, r_tok1_req) = pb.unbounded::<Message>();
        let (s_tok1_rsp, r_tok1_rsp) = pb.unbounded::<Message>();

        // Create input with column-wise interleaving: first row gets even indices, second row gets odd
        let input_msgs = gen_stream(&[8, 1, 8, 2, 1]);
        let input_shape_st = extract_st(&input_msgs);
        let input_shape = infer_shape_from_st(&input_shape_st);

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
            s_in,
        ));

        pb.add_child(BufferNode::new(
            1,
            r_in,
            s_out,
            r_tok1_req,
            s_tok1_rsp,
            0,
            Some(RetileConfig {
                n_heads: RETILE_COL_LENGTH as u16,
                burst: NON_RETILE_ROW_WIDTH as u16,
                source_tile: NON_RETILE_ROW_WIDTH as u16,
                target_tile: BEFORE_RETILE_COL_LENGTH as u16,
                inverse: true,
                rank: 2,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));
        dead_sender(&mut pb, s_tok1_req);
        dead_receiver(&mut pb, r_tok1_rsp);

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));;
        pb.add_child(Collector::new(r_out, results.clone()));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        let got = extract_tiles(&res);
        let output_st = extract_st(&res);
        let out_shape = infer_shape_from_st(&output_st);

        // Transpose of 8×2 matrix to 2×8, read in row-major order
        let expected = [0, 2, 4, 6, 8, 10, 12, 14, 1, 3, 5, 7, 9, 11, 13, 15];
        let shape_expected = [8, 2, 8];
        println!("=== Retile Result ===");
        println!("Input shape: {:?}", input_shape);
        println!("Output shape (inferred): {:?}", out_shape);
        println!("Output: 2×8 transposed matrix, read row-major");
        println!("Data: {:?}", got);
        println!("Stop tokens: {:?}", output_st);

        assert_eq!(got[0..expected.len()], expected, "retile inverse transpose [1,1,8,2,1] failed");
        assert_eq!(out_shape, shape_expected, "retile inverse transpose output shape mismatch");
        
    }

    #[test]
    fn retile_row() {

        let mut pb = ProgramBuilder::default();
        
        let BEFORE_RETILE_ROW_LENGTH = 2;
        let RETILE_COL_LENGTH = 2;
        let AFTER_RETILE_ROW_LENGTH = 4;

        let (s_in, r_in) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();

        // Dead token channels for both buffers (unused in retile mode)
        let (s_tok1_req, r_tok1_req) = pb.unbounded::<Message>();
        let (s_tok1_rsp, r_tok1_rsp) = pb.unbounded::<Message>();

        // 16 rows of 4 elements each (rows close every 4 elements per the
        // shape's stop tokens, at rank=2)
        let input_msgs = gen_stream(&[8, 1, 2, 1, 2, 2]);
        let input_shape_st = extract_st(&input_msgs);
        let input_shape = infer_shape_from_st(&input_shape_st);

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
            s_in,
        ));

        pb.add_child(BufferNode::new(
            1,
            r_in,
            s_out,
            r_tok1_req,
            s_tok1_rsp,
            0,
            Some(RetileConfig {
                n_heads: BEFORE_RETILE_ROW_LENGTH as u16,
                // burst=2 < n_cols(4): the shared retile loop steps through
                // columns 2 at a time, emitting both heads' 2-element chunk
                // before moving to the next chunk — folding the [n_heads=2,
                // burst=2] structure of [8,1,2,1,2,2] into [8,1,4,2].
                burst: RETILE_COL_LENGTH as u16,
                source_tile: RETILE_COL_LENGTH as u16,
                target_tile: AFTER_RETILE_ROW_LENGTH as u16,
                inverse: true,
                rank: 2,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));
        dead_sender(&mut pb, s_tok1_req);
        dead_receiver(&mut pb, r_tok1_rsp);

        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));

        let executed = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        let got = extract_tiles(&res);
        let output_st = extract_st(&res);
        let out_shape = infer_shape_from_st(&output_st);

        // Inverse fold [8,1,2,1,2,2] -> [8,1,4,2]: for each pair of adjacent
        // width-4 rows, take 2-element chunks from each row in turn
        // (head0's chunk, head1's chunk, next chunk, ...).
        let expected = [0, 1, 4, 5, 2, 3, 6, 7];
        println!("=== Retile Result ===");
        println!("Input shape: {:?}", input_shape);
        println!("Output shape (inferred): {:?}", out_shape);
        println!("Output: [8,1,2,1,2,2] folded into [8,1,4,2]");
        println!("Data: {:?}", got);
        println!("Stop tokens: {:?}", output_st);

        assert_eq!(out_shape, vec![8, 1, 4, 2], "retile inverse fold [8,1,2,1,2,2] -> [8,1,4,2] shape mismatch");
        assert_eq!(got[0..expected.len()], expected, "retile inverse fold [8,1,2,1,2,2] -> [8,1,4,2] data mismatch");
        
    }
    
    /// Retile an 8×8 stream of physical tiles (already at hw granularity) into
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
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,
            Some(RetileConfig {
                n_heads: N_HEADS as u16,
                burst: BURST as u16,
                source_tile: 1,
                target_tile: N_HEADS as u16,
                inverse: false,
                rank: 1,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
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

    /// Feed an [8, 4] grid of physical tiles row-major, retile to [4, 2, 2, 2].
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
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,
            Some(RetileConfig {
                n_heads: N_HEADS as u16,
                burst: BURST as u16,
                source_tile: 1,
                target_tile: N_HEADS as u16,
                inverse: false,
                rank: 1,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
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
    ///       since `n_cols = burst = 2`): `st = orig.st + 2`, where `orig`
    ///       is the last input tile of the block's last row (input position
    ///       `4k + 3` for block `k`). This propagates higher-level
    ///       boundaries from the input — without it, all intermediate
    ///       higher-dim closes would be flattened to a single
    ///       `buffer_rank + 2 = 3`, collapsing the upstream tensor
    ///       hierarchy in downstream shape inference.
    ///     - For the rank-8 input with shape `[1,1,1,4,2,8,2,2]` this
    ///       yields the following `st_last` per block `k` (each block
    ///       consumes 2 rows × 2 cols = 4 input tiles):
    ///         * `st_last = 4` for ordinary blocks (only `d6` and `d7`
    ///           wrap at `pos = 4k+3`)
    ///         * `st_last = 5` every 8 blocks when `d5` also wraps
    ///         * `st_last = 6` every 16 blocks when `d4` also wraps
    ///         * `st_last = 10` for the very final block, which carries
    ///           the full singleton-dim carry (`orig.st = 8`).
    #[test]
    fn retile_rank8_stream_self_loop_tokens() {
        const SHAPE: [u32; 8] = [1, 1, 1, 4, 2, 8, 2, 2];
        let total: u32 = SHAPE.iter().product();
        assert_eq!(total, 256);

        let input_msgs = gen_stream(&SHAPE);
        // Sanity: last input element hit the full carry up the singleton dims.
        assert!(matches!(input_msgs.last(), Some(Message::Tile(t)) if t.st == 8));

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        // Self-loop: same channel acts as both token_response (sender side)
        // and token_request (receiver side) for the buffer.
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,
            Some(RetileConfig {
                n_heads: 2,
                burst: 2,
                source_tile: 2,
                target_tile: 1,
                inverse: false,
                rank: 1,
            }),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);

        // 64 tiles × 4 elements; identity values; st pattern [0,1,0,X]
        // per tile, where X is the block's `last_in_tile_row` st. With the
        // higher-dim-preserving emit semantics, X = orig.st + 2 where orig
        // is the input tile at position `4k + 3` for block `k` (the last
        // col of the last row consumed by that block).
        let mut expected: Vec<(u128, u8)> = Vec::with_capacity(256);
        for tile in 0..64u128 {
            let base = tile * 4;
            expected.push((base, 0));
            expected.push((base + 1, 1));
            expected.push((base + 2, 0));
            // Recompute the input tile's st at position 4k+3 by unfolding
            // the position back into multi-dim indices. We reuse `stop_of`
            // / `SHAPE` so the expected stays in lock-step with whatever
            // input the generator above produced.
            let mut idx = [0u32; 8];
            let mut p = (tile as u32) * 4 + 3;
            for d in (0..8).rev() {
                idx[d] = p % SHAPE[d];
                p /= SHAPE[d];
            }
            let orig_st = stop_of(&idx, &SHAPE);
            let st_last = orig_st + 2;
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
    /// accum_rank  = 4  →  effective sub-piece boundary at st ≥ 2, drain at st ≥ 3
    ///   (configured rank is one above the stop-token level being folded; see
    ///   `accum_ingest`).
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
    fn accum_rank4_shape_2_3_2_2() {
        const SHAPE: [u32; 4] = [2, 3, 2, 2];
        let total: u32 = SHAPE.iter().product();
        assert_eq!(total, 24);

        let input_msgs = gen_stream(&SHAPE);

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,           // accumulation only; no repeat axis
            None,        // no retile
            Some(4),     // accum_rank = 4 (fold stop level 3)
            false,       // accum_reduces_t_st_level (physical accum in test)
            false,       // token_promotes_t_st_level (physical self-loop replay)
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
        assert_eq!(got, expected, "accum_rank=4 on [2,3,2,2] mismatch");
    }

    #[test]
    fn accum_rank_4_shape_1_1_2_16_1_8() {
        const SHAPE: [u32; 6] = [1, 1, 2, 16, 1, 8];

        let input_msgs = gen_stream(&SHAPE);

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,           // accumulation only; no repeat axis
            None,        // no retile
            Some(4),     // accum_rank = 4 (fold stop level 3)
            true,       // accum_reduces_t_st_level (physical accum in test)
            true,       // token_promotes_t_st_level (physical self-loop replay)
        ));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);
        let shape = infer_shape_from_st(&extract_st(&res));
        let shape_exp = [1, 1, 2, 1, 8];

        println!("=== Accum Result ===");
        println!("Input shape: {:?}", SHAPE);
        println!("Output shape (inferred): {:?}", shape);
        println!("got (data, st): {:?}", got);
        assert_eq!(shape, shape_exp, "inferred shape mismatch");
    }

        #[test]
    fn accum_rank_4_shape_1_32_1_2_8_1_1() {
        const SHAPE: [u32; 7] = [1, 32, 1, 2, 8, 1, 1];

        let input_msgs = gen_stream(&SHAPE);

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,           // accumulation only; no repeat axis
            None,        // no retile
            Some(4),     // accum_rank = 4 (fold stop level 3)
            true,       // accum_reduces_t_st_level (physical accum in test)
            true,       // token_promotes_t_st_level (physical self-loop replay)
        ));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);
        let shape = infer_shape_from_st(&extract_st(&res));
        let shape_exp = [1, 32, 1, 2, 1, 1];

        println!("=== Accum Result ===");
        println!("Input shape: {:?}", SHAPE);
        println!("Output shape (inferred): {:?}", shape);
        println!("got (data, st): {:?}", got);
        assert_eq!(shape, shape_exp, "inferred shape mismatch");
    }

    #[test]
    fn accum_rank_4_shape_1_1_32_8_1_1() {
                const SHAPE: [u32; 6] = [1, 1, 32, 8, 1, 1];

        let input_msgs = gen_stream(&SHAPE);

        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok, r_tok) = pb.unbounded::<Message>();

        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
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
            0,           // accumulation only; no repeat axis
            None,        // no retile
            Some(4),     // accum_rank = 4 (fold stop level 3)
            true,       // accum_reduces_t_st_level (physical accum in test)
            true,       // token_promotes_t_st_level (physical self-loop replay)
        ));

        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();

        let res = results.lock().unwrap();
        let got = extract_tiles_with_st(&res);
        let shape = infer_shape_from_st(&extract_st(&res));
        let shape_exp = [1, 1, 32, 1, 1];

        println!("=== Accum Result ===");
        println!("Input shape: {:?}", SHAPE);
        println!("Output shape (inferred): {:?}", shape);
        println!("got (data, st): {:?}", got);
        assert_eq!(shape, shape_exp, "inferred shape mismatch");
    }


    // -----------------------------------------------------------------------
    // Fused-mode equivalence tests
    //
    // These tests build two pipelines:
    //   * a "two-node" baseline matching today's downtiler subgraph, and
    //   * a single fused `BufferNode` configured with the equivalent
    //     `RetileConfig` + PMU settings,
    // feed both with identical inputs, and assert their outputs match.
    // -----------------------------------------------------------------------

    /// Run one pipeline (no fission of `input_msgs`) and return the collected
    /// `(data, st, end)` tuples emitted on the data_output channel.
    fn run_one_buffer(
        buffer_rank: u8,
        self_loop_repeat: u16,
        retile: Option<RetileConfig>,
        accum_rank: Option<u8>,
    /// When `true` (with `accum_rank.is_some()`), overwrite the stored tile
    /// instead of adding (PMU-backed TakeLast, t_st-free).
    accum_overwrite: bool,
        input_msgs: Vec<Message>,
    ) -> Vec<(u128, u8)> {
        let mut pb = ProgramBuilder::default();
        let (s_data, r_data) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok, r_tok) = pb.bounded::<Message>(1);
        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
            s_data,
        ));
        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));
        pb.add_child(BufferNode::new(
            buffer_rank,
            r_data,
            s_out,
            r_tok,
            s_tok,
            self_loop_repeat,
            retile,
            accum_rank,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));
        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        res.iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some((t.tile.data, t.st)),
                _ => None,
            })
            .collect()
    }

    /// Run a two-node pipeline: Generator → Buffer_A (retile only) →
    /// mid_ch → Buffer_B (PMU chunk-and-replay) → Collector.
    fn run_two_node_gather_then_pmu(
        retile_buffer_rank: u8,
        retile: RetileConfig,
        pmu_buffer_rank: u8,
        pmu_self_loop_repeat: u16,
        input_msgs: Vec<Message>,
    ) -> Vec<(u128, u8)> {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded::<Message>();
        let (s_mid, r_mid) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok_a, r_tok_a) = pb.unbounded::<Message>();
        let (s_tok_a_rsp, r_tok_a_rsp) = pb.unbounded::<Message>();
        let (s_tok_b, r_tok_b) = pb.unbounded::<Message>();
        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
            s_in,
        ));
        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));
        dead_sender(&mut pb, s_tok_a);
        dead_receiver(&mut pb, r_tok_a_rsp);
        // A: pure retile
        pb.add_child(BufferNode::new(
            retile_buffer_rank,
            r_in,
            s_mid,
            r_tok_a,
            s_tok_a_rsp,
            0, // self_loop_repeat=0 → pure retile
            Some(retile),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));
        // B: pure PMU chunk-and-replay (self-loop token channel)
        pb.add_child(BufferNode::new(
            pmu_buffer_rank,
            r_mid,
            s_out,
            r_tok_b,
            s_tok_b,
            pmu_self_loop_repeat,
            None,
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));
        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        res.iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some((t.tile.data, t.st)),
                _ => None,
            })
            .collect()
    }

    /// Run a two-node pipeline: Generator → Buffer_A (PMU accum + replay) →
    /// mid_ch → Buffer_B (inverse retile) → Collector.
    fn run_two_node_pmu_then_scatter(
        pmu_buffer_rank: u8,
        pmu_self_loop_repeat: u16,
        pmu_accum_rank: Option<u8>,
        scatter_buffer_rank: u8,
        scatter: RetileConfig,
        input_msgs: Vec<Message>,
    ) -> Vec<(u128, u8)> {
        let mut pb = ProgramBuilder::default();
        let (s_in, r_in) = pb.unbounded::<Message>();
        let (s_mid, r_mid) = pb.unbounded::<Message>();
        let (s_out, r_out) = pb.unbounded::<Message>();
        let (s_tok_a, r_tok_a) = pb.unbounded::<Message>();
        let (s_tok_b, r_tok_b) = pb.unbounded::<Message>();
        let (s_tok_b_rsp, r_tok_b_rsp) = pb.unbounded::<Message>();
        pb.add_child(GeneratorContext::new(
            move || Box::new(data_then_end(input_msgs).into_iter()),
            s_in,
        ));
        let results = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_out, results.clone()));
        dead_sender(&mut pb, s_tok_b);
        dead_receiver(&mut pb, r_tok_b_rsp);
        // A: PMU chunk-and-replay (with optional accum), self-loop
        pb.add_child(BufferNode::new(
            pmu_buffer_rank,
            r_in,
            s_mid,
            r_tok_a,
            s_tok_a,
            pmu_self_loop_repeat,
            None,
            pmu_accum_rank,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));
        // B: pure scatter retile
        pb.add_child(BufferNode::new(
            scatter_buffer_rank,
            r_mid,
            s_out,
            r_tok_b,
            s_tok_b_rsp,
            0, // self_loop_repeat=0 → pure retile
            Some(scatter),
            None,
            false,
            false, // token_promotes_t_st_level (auto-added by test migration)
        ));
        let executed = pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default());
        executed.elapsed_cycles();
        let res = results.lock().unwrap();
        res.iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some((t.tile.data, t.st)),
                _ => None,
            })
            .collect()
    }

    /// GatherThenPmu fusion is functionally equivalent to two cascaded nodes:
    /// pure forward retile followed by pure PMU chunk-and-replay.
    #[test]
    fn fused_gather_then_pmu_matches_two_node() {
        // 4×4 input grid, row-major, with st=1 at row ends and st=8 at the
        // very last element (mimics what address_readers produces for tiny
        // 4D shapes). Retile gathers 2×2 tiles; PMU chunks at st≥3 (which is
        // what the gather emits at tile-row ends) and replays each chunk
        // twice (so the replays are tagged with the post-PMU st pattern).
        let mut input: Vec<Message> = Vec::new();
        for row in 0..4 {
            for col in 0..4 {
                let val = (row * 4 + col) as u128;
                let end = row == 3 && col == 3;
                let st: u8 = if end {
                    8
                } else if col == 3 {
                    1
                } else {
                    0
                };
                input.push(tile_msg(val, st, 0, end));
            }
        }

        let retile = RetileConfig {
            n_heads: 2,
            burst: 2,
            source_tile: 1,
            target_tile: 2,
            inverse: false,
            rank: 1,
        };

        let two = run_two_node_gather_then_pmu(1, retile, 3, 2, input.clone());
        let one = run_one_buffer(3, 2, Some(retile), None, input);

        assert_eq!(one.len(), two.len(), "tile count mismatch");
        assert_eq!(one, two, "fused GatherThenPmu must match two-node baseline");
    }

    /// Reduction input contracts used by the parallel hardware regressions.
    /// Retile consumes these reduced blocked-order tiles afterwards; its
    /// addressing must not change the accumulator's rank convention.
    #[test]
    fn parallel_accumulation_input_contract() {
        let order = [0_u128, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15];
        let stops = [0_u8, 1, 0, 2, 0, 1, 0, 3, 0, 1, 0, 2, 0, 1, 0, 4];
        for copies in 1..=4 {
            for subblocks in [false, true] {
                let mut input = Vec::new();
                let piece_size = if subblocks { 4 } else { 16 };
                let accum_rank = if subblocks { 4 } else { 6 };
                for piece in 0..(16 / piece_size) {
                    for copy in 0..copies {
                        for offset in 0..piece_size {
                            let idx = piece * piece_size + offset;
                            let st = if offset + 1 == piece_size {
                                if copy + 1 == copies { stops[idx] + 1 }
                                else { accum_rank - 2 }
                            } else { stops[idx] };
                            input.push(tile_msg(order[idx], st, 0, false));
                        }
                    }
                }
                let actual = run_one_buffer(2, 0, None, Some(accum_rank), input);
                let expected: Vec<_> = order.iter().zip(stops).map(|(&v, st)|
                    (v * copies as u128, st)).collect();
                assert_eq!(actual, expected, "copies={copies}, subblocks={subblocks}");
            }
        }
    }

    /// PmuThenScatter fusion is functionally equivalent to two cascaded nodes:
    /// PMU (with accum) followed by pure inverse retile.
    #[test]
    fn fused_pmu_then_scatter_matches_two_node() {
        // 8 sub-pieces of 4 elements each, mimicking the output side of the
        // downtiler-style hierarchy: accum_rank=6 drains when st ≥ 5 (configured
        // rank is one above the stop level under test).
        //
        // Stop tokens: st=0 within a 4-element sub-piece, st=4 at each sub-piece
        // end, and st=5 on the last element (accum drain).
        const N_SUBPIECES: u32 = 8;
        const SUBPIECE_LEN: u32 = 4;
        let total = N_SUBPIECES * SUBPIECE_LEN;
        let mut input: Vec<Message> = Vec::new();
        for i in 0..total {
            let in_sub = i % SUBPIECE_LEN;
            let last_in_sub = in_sub + 1 == SUBPIECE_LEN;
            let last_overall = i + 1 == total;
            let st: u8 = if last_overall {
                5
            } else if last_in_sub {
                4
            } else {
                0
            };
            input.push(tile_msg(i as u128, st, 0, last_overall));
        }

        let scatter = RetileConfig {
            n_heads: 2,
            burst: 1,
            source_tile: 4,
            target_tile: 1,
            inverse: true,
            rank: 1,
        };

        let two = run_two_node_pmu_then_scatter(
            2,           // PMU buffer_rank
            1,           // self_loop_repeat
            Some(6),     // accum_rank (drain at st ≥ 5)
            1,           // scatter buffer_rank (ignored: retile_rank is from cfg)
            scatter,
            input.clone(),
        );
        let one = run_one_buffer(2, 1, Some(scatter), Some(6), input);

        assert_eq!(one.len(), two.len(), "tile count mismatch");
        assert_eq!(one, two, "fused PmuThenScatter must match two-node baseline");
    }
}
