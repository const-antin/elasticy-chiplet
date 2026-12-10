//! `ReconfigurableMatmulUnit` (`src/SCU/elements/ReconfigurableMatmulUnit.bsv`).
//!
//! Matrix-multiply element. Supports `BinaryMap` (pairwise op, used for the
//! matmul compute in the current `TILE_SIZE = 1` configuration) and a
//! behavioural `GemmNode` systolic processing element, ported from
//! `Operators/GemmNode.bsv`'s `load_weights`/`compute`/`accept` rules:
//!
//! - **Weight (B) pipeline**: continuously drains `b_input_idx` regardless of
//!   whether a computation is in flight. Forwards every load but the last of
//!   `num_weight_loads` onward (systolic cascade to the next column); the
//!   last either fills `stored_weight` (if empty) or the `WEIGHT_BUF_DEPTH`-deep
//!   prefetch ring (if already computing), so loading the *next* tile's weight
//!   overlaps with computing on the *current* one. Once this thread's own
//!   C-output has ended, a full ring can never rotate again (that only
//!   happens alongside a live compute) -- further loads are drained and
//!   discarded instead of stalling forever, matching `load_weights`'s
//!   `rg_end_c[0]` branch.
//! - **Compute**: fires once a weight is stored and `a_input_idx` has data.
//!   `is_left` nodes have no external C to accumulate into -- they
//!   synthesize `C' = A*B^T` from scratch and never touch `c_input_idx`.
//!   Non-`is_left` nodes require `c_input_idx` too and emit `C' = A*B^T + C`.
//!   `is_top` nodes don't forward A onward (`a_output_idx` stays untouched);
//!   every other node passes A through unchanged after `size` computations
//!   share one stored weight before rotating in the next buffered one.
//!
//! Multithreading: all GemmNode pipeline state (`stored_weight`, the prefetch
//! ring, the load counter, the phase counter) plus the end-token flag are
//! banked per thread, matching every other element in this port.

use super::super::configs::{compute_binary, ReconfigurableMatmulUnitConfig as Cfg};
use super::super::params::NUM_THREADS;
use super::super::threading::head_per_thread;
use super::super::types::{add_tile, matmul_t_tile, ChannelMessage, ChannelMessageBody, Data, Tile};
use bsv_runtime::{
    Availability, Fifo, Module, Reg, RoundRobin, SchedulerPolicy, Simulation, ThreadId,
};
use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::rc::Rc;

/// `GemmNode.bsv`'s `weight_buf_depth` -- covers cascade latency so a node
/// prefetching its next weight never stalls waiting for weight rotation.
/// Sized at 32 (up from an original 8) because the upstream PMU's
/// `self_loop_repeat` read-back replay delivers weight tiles in bursts (e.g.
/// `packed_configs.rs`'s PMU2/PMU3 push a 16-tile burst per finalized
/// matrix): a ring shallower than one burst forces `MatmulUnit`'s B-pipeline
/// to refuse mid-burst once full, backing pressure all the way up to the
/// supplying PMU's own output FIFO. See [`MatmulUnit::max_ring_len`].
const WEIGHT_BUF_DEPTH: usize = 32;

/// GemmNode-only pipeline state, bundled the same way `MetaUnitExtra` bundles
/// the meta-unit operators' scratch registers -- keeps `MatmulUnit::new`'s
/// parameter list from growing for a config variant `BinaryMap` never uses.
pub struct MatmulGemmState {
    stored_weight: [Rc<Reg<Option<Tile>>>; NUM_THREADS],
    weight_buf: [Rc<Reg<VecDeque<Tile>>>; NUM_THREADS],
    load_weights_ctr: [Rc<Reg<u8>>; NUM_THREADS],
    phase: [Rc<Reg<u8>>; NUM_THREADS],
}

impl MatmulGemmState {
    pub fn new(sim: &mut Simulation) -> Self {
        MatmulGemmState {
            stored_weight: sim.reg_bank::<Option<Tile>, NUM_THREADS>(None),
            weight_buf: sim.reg_bank::<VecDeque<Tile>, NUM_THREADS>(VecDeque::new()),
            load_weights_ctr: sim.reg_bank::<u8, NUM_THREADS>(0),
            phase: sim.reg_bank::<u8, NUM_THREADS>(0),
        }
    }

    fn reset(&self) {
        for t in 0..NUM_THREADS {
            self.stored_weight[t].force(None);
            self.weight_buf[t].force(VecDeque::new());
            self.load_weights_ctr[t].force(0);
            self.phase[t].force(0);
        }
    }
}

/// Why the compute path didn't fire on an idle cycle -- see
/// [`MatmulUnit::utilization_breakdown`].
#[derive(Clone, Copy)]
enum IdleReason {
    /// `GemmNode` only: this thread has no weight loaded into
    /// `stored_weight` yet -- still draining/prefetching via the B-pipeline.
    NoWeight,
    /// An operand (`BinaryMap`'s A/B, or `GemmNode`'s A/C) hasn't arrived
    /// from upstream yet.
    WaitOperand,
    /// Every needed operand was ready, but the output FIFO this cycle would
    /// enqueue into was full.
    Backpressure,
}

pub struct MatmulUnit {
    cfg: RefCell<Option<Cfg>>,
    end_seen: [Rc<Reg<bool>>; NUM_THREADS],
    started: RefCell<[bool; NUM_THREADS]>,
    inputs: Vec<Rc<Fifo<ChannelMessage>>>,
    outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    policy: Box<dyn SchedulerPolicy>,
    gemm: MatmulGemmState,
    b_policy: Box<dyn SchedulerPolicy>,
    /// Cycles, since the last [`Self::reconfigure`], where the compute path
    /// (the `BinaryMap` multiply or the `GemmNode` A*B accumulate -- not the
    /// `GemmNode` weight-prefetch pipeline, which is plumbing rather than
    /// matmul work) actually produced a result.
    busy_cycles: Cell<u64>,
    /// Cycles, since the last [`Self::reconfigure`], where `eval` ran (the
    /// unit is configured and not yet [`Self::all_outputs_end_token_dequeued`])
    /// but the compute path above did not fire.
    idle_cycles: Cell<u64>,
    /// Idle-cycle breakdown by [`IdleReason`]; these three always sum to
    /// `idle_cycles`.
    idle_no_weight: Cell<u64>,
    idle_wait_operand: Cell<u64>,
    idle_backpressure: Cell<u64>,
    /// Whether the compute path has fired at least once since the last
    /// [`Self::reconfigure`] -- lets [`Self::idle_no_weight_after_first_compute`]
    /// separate one-time pipeline-fill latency from a recurring weight-supply
    /// stall.
    first_busy_seen: Cell<bool>,
    /// Of `idle_no_weight`, how many cycles happened *after* the first
    /// compute -- i.e. the weight-prefetch ring ran dry mid-run rather than
    /// this just being initial fill latency.
    idle_no_weight_after_first_compute: Cell<u64>,
    /// See [`Self::max_ring_len`].
    max_ring_len: Cell<usize>,
}

impl MatmulUnit {
    pub fn new(
        end_seen: [Rc<Reg<bool>>; NUM_THREADS],
        inputs: Vec<Rc<Fifo<ChannelMessage>>>,
        outputs: Vec<Rc<Fifo<ChannelMessage>>>,
        gemm: MatmulGemmState,
    ) -> Self {
        MatmulUnit {
            cfg: RefCell::new(None),
            end_seen,
            started: RefCell::new([false; NUM_THREADS]),
            inputs,
            outputs,
            policy: Box::new(RoundRobin::new()),
            gemm,
            b_policy: Box::new(RoundRobin::new()),
            busy_cycles: Cell::new(0),
            idle_cycles: Cell::new(0),
            idle_no_weight: Cell::new(0),
            idle_wait_operand: Cell::new(0),
            idle_backpressure: Cell::new(0),
            first_busy_seen: Cell::new(false),
            idle_no_weight_after_first_compute: Cell::new(0),
            max_ring_len: Cell::new(0),
        }
    }

    pub fn reconfigure(&self, cfg: Option<Cfg>) {
        let selected = cfg.is_some();
        *self.cfg.borrow_mut() = cfg;
        for t in 0..NUM_THREADS {
            self.end_seen[t].force(!selected);
        }
        *self.started.borrow_mut() = [false; NUM_THREADS];
        self.gemm.reset();
        self.busy_cycles.set(0);
        self.idle_cycles.set(0);
        self.idle_no_weight.set(0);
        self.idle_wait_operand.set(0);
        self.idle_backpressure.set(0);
        self.first_busy_seen.set(false);
        self.idle_no_weight_after_first_compute.set(0);
        self.max_ring_len.set(0);
    }

    /// `(busy, idle)` cycle counts since the last [`Self::reconfigure`] --
    /// see the field docs on `busy_cycles`/`idle_cycles` for exactly what
    /// counts as "busy". Both freeze once
    /// [`Self::all_outputs_end_token_dequeued`] goes true, so this reports
    /// utilization over the unit's own active lifetime, not wall-clock
    /// simulation time.
    pub fn utilization(&self) -> (u64, u64) {
        (self.busy_cycles.get(), self.idle_cycles.get())
    }

    /// `(busy, idle_no_weight, idle_wait_operand, idle_backpressure)` --
    /// same window as [`Self::utilization`], with the idle cycles split by
    /// [`IdleReason`]. The three idle buckets always sum to
    /// `self.utilization().1`.
    pub fn utilization_breakdown(&self) -> (u64, u64, u64, u64) {
        (
            self.busy_cycles.get(),
            self.idle_no_weight.get(),
            self.idle_wait_operand.get(),
            self.idle_backpressure.get(),
        )
    }

    /// Of the `idle_no_weight` bucket, how many cycles occurred after the
    /// compute path had already fired at least once -- i.e. a recurring
    /// weight-supply stall rather than one-time pipeline-fill latency before
    /// the first weight tile ever arrived.
    pub fn idle_no_weight_after_first_compute(&self) -> u64 {
        self.idle_no_weight_after_first_compute.get()
    }

    /// Highest `weight_buf` (the `WEIGHT_BUF_DEPTH`-deep prefetch ring)
    /// length observed across any thread since the last
    /// [`Self::reconfigure`] -- diagnostic aid for telling "the ring is too
    /// small" (it would routinely fill up near `WEIGHT_BUF_DEPTH`) apart
    /// from "the ring is never even partly full" (supply never outruns
    /// demand enough to build any backlog, so a bigger ring buys nothing).
    pub fn max_ring_len(&self) -> usize {
        self.max_ring_len.get()
    }

    fn record_busy(&self) {
        self.busy_cycles.set(self.busy_cycles.get() + 1);
        self.first_busy_seen.set(true);
    }

    fn record_idle(&self, reason: IdleReason) {
        self.idle_cycles.set(self.idle_cycles.get() + 1);
        match reason {
            IdleReason::NoWeight => {
                self.idle_no_weight.set(self.idle_no_weight.get() + 1);
                if self.first_busy_seen.get() {
                    self.idle_no_weight_after_first_compute
                        .set(self.idle_no_weight_after_first_compute.get() + 1);
                }
            }
            IdleReason::WaitOperand => self.idle_wait_operand.set(self.idle_wait_operand.get() + 1),
            IdleReason::Backpressure => {
                self.idle_backpressure.set(self.idle_backpressure.get() + 1)
            }
        };
    }

    /// Done iff: NOT_SELECTED, or the element has begun processing and every
    /// started thread has seen its end token. See `ScalarUnit` for rationale.
    pub fn all_outputs_end_token_dequeued(&self) -> bool {
        if self.cfg.borrow().is_none() {
            return true;
        }
        let started = self.started.borrow();
        let any_started = (0..NUM_THREADS).any(|t| started[t]);
        any_started && (0..NUM_THREADS).all(|t| !started[t] || self.end_seen[t].read())
    }

    fn mark_started(&self, t: ThreadId) {
        self.started.borrow_mut()[t] = true;
    }
}

impl Module for MatmulUnit {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return,
        };
        if self.all_outputs_end_token_dequeued() {
            return;
        }
        match cfg {
            Cfg::BinaryMap(c) => {
                let a = &self.inputs[c.input_idx[0]];
                let b = &self.inputs[c.input_idx[1]];
                let out = &self.outputs[c.output_idx];
                let buf_a = a.buffered();
                let buf_b = b.buffered();
                let head_a = head_per_thread(&buf_a);
                let head_b = head_per_thread(&buf_b);
                let out_ready = out.not_full();
                let mut avail = Availability::none();
                let mut any_pair_ready = false;
                for t in 0..NUM_THREADS {
                    if head_a[t].is_some() && head_b[t].is_some() {
                        any_pair_ready = true;
                        if out_ready {
                            avail.set(t);
                        }
                    }
                }
                match self.policy.select(&avail) {
                    Some(t) => {
                        let ia = head_a[t].expect("selected thread present in A");
                        let ib = head_b[t].expect("selected thread present in B");
                        let ma = &buf_a[ia];
                        let mb = &buf_b[ib];
                        if let (
                            ChannelMessageBody::Inner((Data::Tile(ta), sta, ea, t_st_a)),
                            ChannelMessageBody::Inner((Data::Tile(tb), _, _, _)),
                        ) = (&ma.body, &mb.body)
                        {
                            let r = compute_binary(ta, tb, c.opc);
                            if *ea == 1 {
                                self.end_seen[t].write(true);
                            }
                            out.enq(
                                ChannelMessage::inner(Data::Tile(r), *sta, *ea, *t_st_a, ma.id)
                                    .with_thread(t),
                            );
                        }
                        self.mark_started(t);
                        a.deq_index(ia);
                        b.deq_index(ib);
                        self.record_busy();
                    }
                    None => {
                        // `any_pair_ready` but not selected only happens when
                        // `out_ready` was false (else `avail` would hold that
                        // thread and `RoundRobin` always picks from a
                        // non-empty `Availability`).
                        self.record_idle(if any_pair_ready {
                            IdleReason::Backpressure
                        } else {
                            IdleReason::WaitOperand
                        });
                    }
                }
            }
            Cfg::GemmNode(c) => {
                let num_weight_loads = c.num_weight_loads.max(1);
                let size = c.size.max(1);

                // The B-pipeline below may decide to push a freshly-arrived
                // weight tile into the prefetch ring; the compute path further
                // below may *also* rotate (pop) the ring this same cycle, when
                // `size` computations on the current weight just completed.
                // Both would otherwise stage a write to the same
                // `weight_buf[t]` register from independent stale (start-of-
                // cycle) reads -- and since the engine allows only one writer
                // per register per cycle, whichever write runs later would
                // silently clobber the other, permanently losing a
                // just-arrived weight whenever a push and a rotation land on
                // the same cycle. `GemmNode.bsv` avoids this by storing the
                // ring in a real Vector of registers addressed by separate
                // read/write pointers (push and pop almost always touch
                // different cells); collect the push here and fold it into
                // the rotation's read-modify-write below instead, which
                // gets the same effect from this port's single `VecDeque`
                // register.
                let mut ring_push: Vec<Option<Tile>> = vec![None; NUM_THREADS];

                // --- Weight (B) pipeline: independent of the compute path
                // below (disjoint ports), so it runs every cycle regardless
                // of whether a computation is also happening this cycle.
                {
                    let b = &self.inputs[c.b_input_idx];
                    let b_out = &self.outputs[c.b_output_idx];
                    let buf_b = b.buffered();
                    let head_b = head_per_thread(&buf_b);
                    let mut avail = Availability::none();
                    for t in 0..NUM_THREADS {
                        if self.gemm.load_weights_ctr[t].read() >= num_weight_loads {
                            continue;
                        }
                        if let Some(i) = head_b[t] {
                            if matches!(buf_b[i].body, ChannelMessageBody::Inner(_)) {
                                avail.set(t);
                            }
                        }
                    }
                    if let Some(t) = self.b_policy.select(&avail) {
                        let ib = head_b[t].expect("selected thread has a head b message");
                        let mb = &buf_b[ib];
                        if let ChannelMessageBody::Inner((Data::Tile(tile), st, end, t_st)) =
                            &mb.body
                        {
                            let ctr = self.gemm.load_weights_ctr[t].read();
                            if ctr + 1 < num_weight_loads {
                                if b_out.not_full() {
                                    b_out.enq(
                                        ChannelMessage::inner(
                                            Data::Tile(tile.clone()),
                                            *st,
                                            *end,
                                            *t_st,
                                            mb.id,
                                        )
                                        .with_thread(t),
                                    );
                                    self.gemm.load_weights_ctr[t].write(ctr + 1);
                                    b.deq_index(ib);
                                }
                            } else if self.gemm.stored_weight[t].read().is_none() {
                                self.gemm.stored_weight[t].write(Some(tile.clone()));
                                self.gemm.load_weights_ctr[t].write(0);
                                b.deq_index(ib);
                            } else {
                                let wb = self.gemm.weight_buf[t].read();
                                if wb.len() < WEIGHT_BUF_DEPTH {
                                    ring_push[t] = Some(tile.clone());
                                    self.gemm.load_weights_ctr[t].write(0);
                                    b.deq_index(ib);
                                } else if self.end_seen[t].read() {
                                    // Ring full, but this thread's own C-output
                                    // has already ended: `accept`'s rotation
                                    // only ever runs alongside a live compute,
                                    // so no slot will ever free up. Keep
                                    // draining and discarding incoming B tiles
                                    // to clear backpressure instead of stalling
                                    // forever -- `GemmNode.bsv`'s `load_weights`
                                    // rule's `rg_end_c[0]` drain branch.
                                    self.gemm.load_weights_ctr[t].write(0);
                                    b.deq_index(ib);
                                }
                                // else: prefetch ring full and still computing;
                                // wait for a rotation to free a slot.
                            }
                        }
                    }
                }

                // --- Compute: needs a stored weight and an A input; C is
                // needed too unless `is_left` (which has no incoming partial
                // sum and just synthesizes C from this node's own product).
                let a = &self.inputs[c.a_input_idx];
                let cc = &self.inputs[c.c_input_idx];
                let a_out = &self.outputs[c.a_output_idx];
                let c_out = &self.outputs[c.c_output_idx];
                let buf_a = a.buffered();
                let buf_c = cc.buffered();
                let head_a = head_per_thread(&buf_a);
                let head_c = head_per_thread(&buf_c);
                for t in 0..NUM_THREADS {
                    let len = self.gemm.weight_buf[t].read().len();
                    if len > self.max_ring_len.get() {
                        self.max_ring_len.set(len);
                    }
                }
                let mut avail = Availability::none();
                let mut cat_no_weight = false;
                let mut cat_wait_operand = false;
                let mut cat_backpressure = false;
                for t in 0..NUM_THREADS {
                    if self.end_seen[t].read() {
                        continue; // this thread is done; not a blocker
                    }
                    if self.gemm.stored_weight[t].read().is_none() {
                        cat_no_weight = true;
                        continue;
                    }
                    let a_ready = head_a[t].is_some();
                    let c_ready = c.is_left || head_c[t].is_some();
                    let outs_ok = c_out.not_full() && (c.is_top || a_out.not_full());
                    if a_ready && c_ready && outs_ok {
                        avail.set(t);
                    } else if !a_ready || !c_ready {
                        cat_wait_operand = true;
                    } else {
                        cat_backpressure = true;
                    }
                }
                let computed = if let Some(t) = self.policy.select(&avail) {
                    let ia = head_a[t].expect("A present");
                    let ma = buf_a[ia].clone();
                    if let ChannelMessageBody::Inner((Data::Tile(ta), sta, ea, t_st_a)) = &ma.body {
                        let weight = self.gemm.stored_weight[t]
                            .read()
                            .expect("checked in availability");
                        let prod = matmul_t_tile(ta, &weight);
                        if c.is_left {
                            if *ea == 1 {
                                self.end_seen[t].write(true);
                            }
                            c_out.enq(
                                ChannelMessage::inner(Data::Tile(prod), *sta, *ea, *t_st_a, ma.id)
                                    .with_thread(t),
                            );
                        } else {
                            let ic = head_c[t].expect("checked in availability");
                            let mc = buf_c[ic].clone();
                            if let ChannelMessageBody::Inner((Data::Tile(tc), stc, ec, t_st_c)) =
                                &mc.body
                            {
                                let acc = add_tile(&prod, tc);
                                if *ec == 1 {
                                    self.end_seen[t].write(true);
                                }
                                c_out.enq(
                                    ChannelMessage::inner(
                                        Data::Tile(acc),
                                        *stc,
                                        *ec,
                                        *t_st_c,
                                        mc.id,
                                    )
                                    .with_thread(t),
                                );
                            }
                            cc.deq_index(ic);
                        }
                        if !c.is_top {
                            a_out.enq(
                                ChannelMessage::inner(
                                    Data::Tile(ta.clone()),
                                    *sta,
                                    *ea,
                                    *t_st_a,
                                    ma.id,
                                )
                                .with_thread(t),
                            );
                        }
                        self.mark_started(t);
                        a.deq_index(ia);

                        let phase = self.gemm.phase[t].read();
                        if phase + 1 >= size {
                            self.gemm.phase[t].write(0);
                            let mut wb = self.gemm.weight_buf[t].read();
                            if let Some(tile) = ring_push[t].take() {
                                wb.push_back(tile);
                            }
                            let popped = wb.pop_front();
                            self.gemm.stored_weight[t].write(popped);
                            self.gemm.weight_buf[t].write(wb);
                        } else {
                            self.gemm.phase[t].write(phase + 1);
                        }
                    }
                    true
                } else {
                    false
                };

                // Flush any ring push not folded into a same-cycle rotation
                // above (the rotation above ran for a different thread, or no
                // rotation happened at all this cycle).
                for t in 0..NUM_THREADS {
                    if let Some(tile) = ring_push[t].take() {
                        let mut wb = self.gemm.weight_buf[t].read();
                        wb.push_back(tile);
                        self.gemm.weight_buf[t].write(wb);
                    }
                }

                if computed {
                    self.record_busy();
                } else if cat_no_weight {
                    self.record_idle(IdleReason::NoWeight);
                } else if cat_wait_operand {
                    self.record_idle(IdleReason::WaitOperand);
                } else if cat_backpressure {
                    self.record_idle(IdleReason::Backpressure);
                } else {
                    // Every thread was already end_seen; shouldn't happen
                    // since `all_outputs_end_token_dequeued` would have
                    // returned early above in that case.
                    self.record_idle(IdleReason::WaitOperand);
                }
            }
        }
    }

    fn name(&self) -> &str {
        "MatmulUnit"
    }
}
