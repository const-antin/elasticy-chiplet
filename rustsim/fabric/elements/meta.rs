//! `ReconfigurableMetaUnit` (`src/SCU/elements/ReconfigurableMetaUnit.bsv`).
//!
//! Stream-manipulation element. Selects one of the 22 BSV meta operators
//! (`ReconfigurableMetaUnitConfig`'s variants) and routes logical ports to
//! physical FIFOs.
//!
//! Multithreading: all per-stream state (repeat counter, counter, round-robin
//! toggle, end-token flag) is banked per thread. Each cycle the element finds
//! which threads can make progress on the configured operator, asks its
//! [`SchedulerPolicy`] which one to run, and services that thread's head-most
//! message using that thread's register bank.

use super::super::configs::{ReassembleConfig, ReconfigurableMetaUnitConfig as Cfg};
use super::super::params::{MAX_SCAN_CONTEXTS, NUM_PORTS, NUM_THREADS, TILE_SIZE};
use super::super::threading::head_per_thread;
use super::super::types::{ChannelMessage, ChannelMessageBody, Data, GlobalPortID, Tile};
use bsv_runtime::{
    Availability, Fifo, Module, Reg, RegFile, RoundRobin, SchedulerPolicy, Simulation, ThreadId,
};
use std::cell::RefCell;
use std::rc::Rc;

fn reassemble_bucket_for(cfg: &ReassembleConfig, sel_pos: u8) -> Option<usize> {
    if sel_pos < cfg.idx_lo || sel_pos > cfg.idx_hi {
        return None;
    }
    let num_inputs = cfg.num_inputs as usize;
    for b in 0..num_inputs {
        let lo = if b == 0 {
            cfg.idx_lo
        } else {
            cfg.partition_indices[b - 1]
        };
        let hi = if b + 1 < num_inputs {
            cfg.partition_indices[b] - 1
        } else {
            cfg.idx_hi
        };
        if sel_pos >= lo && sel_pos <= hi {
            return Some(b);
        }
    }
    None
}

fn partition_active_outputs(output_idx: &[Option<usize>; NUM_PORTS]) -> Vec<usize> {
    output_idx.iter().filter_map(|o| *o).collect()
}

/// Physical ports the currently-selected operator actually claims, as either
/// an input or an output (`ReconfigurableMetaUnit.bsv`'s `input_selector`/
/// `output_selector`). Every other physical port -- including every port
/// when `cfg` is `None` -- is free for [`MetaUnit::eval`]'s generic
/// passthrough (`notForUnit`/`enqueue_outputs`'s "not claimed by the active
/// operator, forward the physical port unchanged" rule), so a group that
/// only wires up some of its meta-unit stages doesn't stall data queued for
/// an unconfigured or partially-used one.
///
/// BSV's `enqueue_outputs` actually lets an unclaimed *input* arriving on
/// port `i` preempt the operator's own claimed *output* to that same port
/// for one cycle (passthrough is tried before `sel_inverse`). Also treating
/// output claims as exempt from passthrough gives up that narrow win-once
/// case in exchange for never needing to arbitrate two writers of the same
/// physical output FIFO in the same cycle.
fn claimed_ports(cfg: &Cfg) -> [bool; NUM_PORTS] {
    let mut claimed = [false; NUM_PORTS];
    let mut mark = |i: usize| {
        if i < NUM_PORTS {
            claimed[i] = true;
        }
    };
    match cfg {
        Cfg::Broadcast(c) => {
            mark(c.input_idx);
            c.output_idx.iter().flatten().for_each(|&i| mark(i));
        }
        Cfg::Promote(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        Cfg::Flatten(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        Cfg::RepeatStatic(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        Cfg::Printer(c) => mark(c.input_idx),
        Cfg::Counter(c) => {
            if let Some(i) = c.input_idx {
                mark(i);
            }
            mark(c.output_idx);
        }
        Cfg::Rotate(c) => {
            mark(c.input_idx);
            c.output_idx.iter().for_each(|&i| mark(i));
        }
        Cfg::ParallelHelper(c) => {
            mark(c.input_idx);
            c.output_idx.iter().for_each(|&i| mark(i));
        }
        Cfg::Deparallelize(c) => {
            c.input_idx.iter().for_each(|&i| mark(i));
            mark(c.output_idx);
        }
        Cfg::ExpandRef(c) => {
            mark(c.input_data);
            mark(c.input_ref);
            mark(c.output_idx);
        }
        Cfg::RepeatRef(c) => {
            mark(c.input_data);
            mark(c.input_ref);
            mark(c.output_idx);
        }
        Cfg::PromoteOuter(c) => {
            c.input_idx.iter().for_each(|&i| mark(i));
            mark(c.output_idx);
        }
        Cfg::Reassemble(c) => {
            c.input_idx.iter().flatten().for_each(|&i| mark(i));
            mark(c.sel_fifo_idx);
            mark(c.output_idx);
        }
        Cfg::ParallelSync(c) => {
            c.input_idx.iter().for_each(|&i| mark(i));
            c.output_idx.iter().for_each(|&i| mark(i));
        }


        Cfg::Threshold(c) => {
            mark(c.input_idx);
            mark(c.data_output_idx);
            mark(c.pred_output_idx);
        }
        Cfg::Reshape(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        Cfg::TiledReshape(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        Cfg::Partition(c) => {
            mark(c.input_idx);
            mark(c.sel_idx);
            c.output_idx.iter().flatten().for_each(|&i| mark(i));
        }
        Cfg::Parallelize(c) => {
            mark(c.input_idx);
            c.output_idx.iter().flatten().for_each(|&i| mark(i));
        }
        Cfg::EagerMerge(c) => {
            c.data_inputs.iter().for_each(|&i| mark(i));
            c.selector_inputs.iter().flatten().for_each(|&i| mark(i));
            mark(c.output_idx);
            mark(c.selector_output_idx);
        }
        Cfg::Select(c) => {
            if c.ragged_tile_fold == 0 {
                mark(c.trigger_input_idx);
            }
            mark(c.ctr_max_input_idx);
            mark(c.feedback_input_idx);
            mark(c.output_idx);
            // GH#3: the optional per-step index port. Unclaimed lanes are
            // free for other operators, so omitting this would let the
            // placer hand the same lane to someone else.
            if let Some(i) = c.index_output_idx { mark(i); }
        }
        Cfg::TakeLast(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
    }
    claimed
}

/// Per-thread scratch state for the 13 meta operators ported after the
/// initial 9 (`Cfg::Broadcast` .. `Cfg::Deparallelize`). Bundled into one
/// struct so `MetaUnit::new()` takes one extra parameter instead of ~15 —
/// see `docs/superpowers/specs/2026-06-30-missing-meta-units-design.md`.
pub struct MetaUnitExtra {
    pub partition_held_sel: [Rc<Reg<Option<u128>>>; NUM_THREADS],
    pub reshape_counter: [Rc<Reg<u16>>; NUM_THREADS],
    pub reshape_is_padding: [Rc<Reg<bool>>; NUM_THREADS],
    pub reshape_pad_remaining: [Rc<Reg<u16>>; NUM_THREADS],
    pub reshape_held_stop: [Rc<Reg<u8>>; NUM_THREADS],
    pub reshape_held_end: [Rc<Reg<u8>>; NUM_THREADS],
    pub tr_count: [Rc<Reg<u8>>; NUM_THREADS],
    pub tr_row: [Rc<Reg<u8>>; NUM_THREADS],
    pub tr_col: [Rc<Reg<u8>>; NUM_THREADS],
    pub tr_started_padding: [Rc<Reg<bool>>; NUM_THREADS],
    /// `(tile, st, t_st)` of the most recently routed flit per lane.
    #[allow(clippy::type_complexity)]
    pub par_held: [[Rc<Reg<Option<(Tile, u8, u8)>>>; NUM_PORTS]; NUM_THREADS],
    pub par_i: [Rc<Reg<u16>>; NUM_THREADS],
    pub par_j: [Rc<Reg<u16>>; NUM_THREADS],
    pub par_flushing: [Rc<Reg<bool>>; NUM_THREADS],
    pub threshold_count: [Rc<Reg<u32>>; NUM_THREADS],
    pub em_locked_idx: [Rc<Reg<Option<u8>>>; NUM_THREADS],
    pub em_rr: [Rc<Reg<bool>>; NUM_THREADS],
    pub em_input_ended: [[Rc<Reg<bool>>; 2]; NUM_THREADS],
    pub em_any_data_output: [Rc<Reg<bool>>; NUM_THREADS],
    /// `Select`'s control state, per (thread, context): a `Scan` whose
    /// carried state spans multiple physical tiles gets `S =
    /// SelectConfig::num_contexts` independent control contexts, dealt
    /// arriving messages round-robin (`docs/scan-multi-physical-tile-state-design.md`
    /// §6). Banks are `RegFile`s of `NUM_THREADS * MAX_SCAN_CONTEXTS`
    /// entries, indexed `t * MAX_SCAN_CONTEXTS + ctx` (`RegFile` commit
    /// cost is O(staged writes), so the headroom is free when idle).
    ///
    /// `sel_awaiting_discard` == the `SelectPhase` register (`Select.bsv`):
    /// `false` = `ReadyForTrigger` (step 0, or mid-invocation stepping),
    /// `true` = `AwaitingDiscard` (this context's invocation is done; one
    /// stale `feedback` tile still needs discarding before its next
    /// invocation -- or before it goes permanently quiet, if
    /// `sel_truly_done`).
    pub sel_awaiting_discard: Rc<RegFile<bool>>,
    /// Current step index within the context's invocation (`cur_idx` in
    /// `Select.bsv`): `0` means "next real action is step 0" (joint
    /// trigger+ctr_max read + init emission); `1..ctr_max-1` are the real
    /// steps read from `feedback`.
    pub sel_idx: Rc<RegFile<u16>>,
    /// The context's current trip count, captured from `ctr_max_input_idx`
    /// at its step 0 (`max_idx` in `Select.bsv`) -- can differ invocation
    /// to invocation (but not across concurrently-active contexts;
    /// asserted in the `Cfg::Select` arm).
    pub sel_max_idx: Rc<RegFile<u16>>,
    /// The context's trigger end-flag, captured at its step 0
    /// (`captured_trigger_et` in `Select.bsv`), applied to the real last
    /// step's own output end flag once we get there.
    pub sel_captured_et: Rc<RegFile<u8>>,
    /// Latches once the context's real last step has ever closed with
    /// `captured_et == 1` (`truly_done` in `Select.bsv`) -- from then on
    /// that context never processes another invocation (still allowed
    /// exactly one more `AwaitingDiscard`, for its final invocation's own
    /// stale feedback tile).
    pub sel_truly_done: Rc<RegFile<bool>>,
    /// Which context owns the next OUTPUT slot (`output position mod S`):
    /// advanced on every init/forward emission, NOT on discards.
    pub sel_out_ctx: [Rc<Reg<u16>>; NUM_THREADS],
    /// Which context owns the next FEEDBACK tile (`feedback index mod S`,
    /// valid because feedback message k is the fold of output k): advanced
    /// on every feedback consumption -- forwards AND discards.
    pub sel_fb_ctx: [Rc<Reg<u16>>; NUM_THREADS],
}

impl MetaUnitExtra {
    pub fn new(sim: &mut Simulation) -> Self {
        MetaUnitExtra {
            partition_held_sel: sim.reg_bank::<Option<u128>, NUM_THREADS>(None),
            reshape_counter: sim.reg_bank::<u16, NUM_THREADS>(0),
            reshape_is_padding: sim.reg_bank::<bool, NUM_THREADS>(false),
            reshape_pad_remaining: sim.reg_bank::<u16, NUM_THREADS>(0),
            reshape_held_stop: sim.reg_bank::<u8, NUM_THREADS>(0),
            reshape_held_end: sim.reg_bank::<u8, NUM_THREADS>(0),
            tr_count: sim.reg_bank::<u8, NUM_THREADS>(0),
            tr_row: sim.reg_bank::<u8, NUM_THREADS>(0),
            tr_col: sim.reg_bank::<u8, NUM_THREADS>(0),
            tr_started_padding: sim.reg_bank::<bool, NUM_THREADS>(false),
            par_held: std::array::from_fn(|_| {
                sim.reg_bank::<Option<(Tile, u8, u8)>, NUM_PORTS>(None)
            }),
            par_i: sim.reg_bank::<u16, NUM_THREADS>(0),
            par_j: sim.reg_bank::<u16, NUM_THREADS>(0),
            par_flushing: sim.reg_bank::<bool, NUM_THREADS>(false),
            threshold_count: sim.reg_bank::<u32, NUM_THREADS>(0),
            em_locked_idx: sim.reg_bank::<Option<u8>, NUM_THREADS>(None),
            em_rr: sim.reg_bank::<bool, NUM_THREADS>(false),
            em_input_ended: std::array::from_fn(|_| sim.reg_bank::<bool, 2>(false)),
            em_any_data_output: sim.reg_bank::<bool, NUM_THREADS>(false),
            sel_awaiting_discard: sim.regfile::<bool>(NUM_THREADS * MAX_SCAN_CONTEXTS, false),
            sel_idx: sim.regfile::<u16>(NUM_THREADS * MAX_SCAN_CONTEXTS, 0),
            sel_max_idx: sim.regfile::<u16>(NUM_THREADS * MAX_SCAN_CONTEXTS, 0),
            sel_captured_et: sim.regfile::<u8>(NUM_THREADS * MAX_SCAN_CONTEXTS, 0),
            sel_truly_done: sim.regfile::<bool>(NUM_THREADS * MAX_SCAN_CONTEXTS, false),
            sel_out_ctx: sim.reg_bank::<u16, NUM_THREADS>(0),
            sel_fb_ctx: sim.reg_bank::<u16, NUM_THREADS>(0),
        }
    }

    fn reset(&self) {
        for t in 0..NUM_THREADS {
            self.partition_held_sel[t].force(None);
            self.reshape_counter[t].force(0);
            self.reshape_is_padding[t].force(false);
            self.reshape_pad_remaining[t].force(0);
            self.reshape_held_stop[t].force(0);
            self.reshape_held_end[t].force(0);
            self.tr_count[t].force(0);
            self.tr_row[t].force(0);
            self.tr_col[t].force(0);
            self.tr_started_padding[t].force(false);
            for p in 0..NUM_PORTS {
                self.par_held[t][p].force(None);
            }
            self.par_i[t].force(0);
            self.par_j[t].force(0);
            self.par_flushing[t].force(false);
            self.threshold_count[t].force(0);
            self.em_locked_idx[t].force(None);
            self.em_rr[t].force(false);
            self.em_input_ended[t][0].force(false);
            self.em_input_ended[t][1].force(false);
            self.em_any_data_output[t].force(false);
            self.sel_out_ctx[t].force(0);
            self.sel_fb_ctx[t].force(0);
        }
        self.sel_awaiting_discard.force_fill(false);
        self.sel_idx.force_fill(0);
        self.sel_max_idx.force_fill(0);
        self.sel_captured_et.force_fill(0);
        self.sel_truly_done.force_fill(false);
    }
}

pub struct MetaUnit {
    cfg: RefCell<Option<Cfg>>,
    repeat_count: [Rc<Reg<u16>>; NUM_THREADS],
    counter_next: [Rc<Reg<u16>>; NUM_THREADS],
    toggle: [Rc<Reg<bool>>; NUM_THREADS],
    end_seen: [Rc<Reg<bool>>; NUM_THREADS],
    extra: MetaUnitExtra,
    /// True once a thread has been serviced at least once. Unstarted threads
    /// never block completion.
    started: RefCell<[bool; NUM_THREADS]>,
    inputs: Vec<Rc<Fifo<ChannelMessage>>>,
    outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    /// Records elements consumed by a configured Printer.
    pub printer_log: Rc<RefCell<Vec<ChannelMessage>>>,
    id: RefCell<GlobalPortID>,
    policy: Box<dyn SchedulerPolicy>,
}

impl MetaUnit {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        repeat_count: [Rc<Reg<u16>>; NUM_THREADS],
        counter_next: [Rc<Reg<u16>>; NUM_THREADS],
        toggle: [Rc<Reg<bool>>; NUM_THREADS],
        end_seen: [Rc<Reg<bool>>; NUM_THREADS],
        extra: MetaUnitExtra,
        inputs: Vec<Rc<Fifo<ChannelMessage>>>,
        outputs: Vec<Rc<Fifo<ChannelMessage>>>,
        printer_log: Rc<RefCell<Vec<ChannelMessage>>>,
        id: GlobalPortID,
    ) -> Self {
        MetaUnit {
            cfg: RefCell::new(None),
            repeat_count,
            counter_next,
            toggle,
            end_seen,
            extra,
            started: RefCell::new([false; NUM_THREADS]),
            inputs,
            outputs,
            printer_log,
            id: RefCell::new(id),
            policy: Box::new(RoundRobin::new()),
        }
    }

    pub fn reconfigure(&self, cfg: Option<Cfg>) {
        let selected = cfg.is_some();
        *self.cfg.borrow_mut() = cfg;
        for t in 0..NUM_THREADS {
            self.repeat_count[t].force(0);
            self.counter_next[t].force(0);
            self.toggle[t].force(false);
            self.end_seen[t].force(!selected);
        }
        self.extra.reset();
        *self.started.borrow_mut() = [false; NUM_THREADS];
    }

    pub fn set_id(&self, id: GlobalPortID) {
        *self.id.borrow_mut() = id;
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

    fn note_end(&self, t: ThreadId, end: u8) {
        if end == 1 {
            self.end_seen[t].write(true);
        }
    }

    /// Select a thread for a single-input operator reading `self.inputs[in_idx]`.
    /// A thread is runnable iff `runnable(thread, head_message)` holds for its
    /// head-most buffered message. Returns the chosen thread, its head index, and
    /// the buffered snapshot (so the caller can read the message).
    fn pick_single(
        &self,
        in_idx: usize,
        runnable: impl Fn(ThreadId, &ChannelMessage) -> bool,
    ) -> Option<(ThreadId, usize, Vec<ChannelMessage>)> {
        let buf = self.inputs[in_idx].buffered();
        let head = head_per_thread(&buf);
        let mut avail = Availability::none();
        for t in 0..NUM_THREADS {
            if let Some(i) = head[t] {
                if runnable(t, &buf[i]) {
                    avail.set(t);
                }
            }
        }
        let t = self.policy.select(&avail)?;
        let idx = head[t].expect("selected thread has a head message");
        Some((t, idx, buf))
    }
}

impl Module for MetaUnit {
    fn eval(&self) {
        let cfg = self.cfg.borrow().clone();
        let claimed = match &cfg {
            Some(c) => claimed_ports(c),
            None => [false; NUM_PORTS],
        };
        let my_id = *self.id.borrow();
        for i in 0..NUM_PORTS {
            if claimed[i] || i >= self.inputs.len() || i >= self.outputs.len() {
                continue;
            }
            if !self.inputs[i].not_empty() || !self.outputs[i].not_full() {
                continue;
            }
            let msg = self.inputs[i].first();
            if let ChannelMessageBody::Inner((_, _, end, _)) = &msg.body {
                if msg.id.sid == my_id.sid {
                    self.note_end(msg.thread, *end);
                    self.mark_started(msg.thread);
                    self.outputs[i].enq(msg);
                    self.inputs[i].deq();
                }
            }
        }
        let cfg = match cfg {
            Some(c) => c,
            None => return,
        };
        match cfg {
            Cfg::Broadcast(c) => {
                let lanes: Vec<usize> = c.output_idx.iter().filter_map(|m| *m).collect();
                if lanes.is_empty() {
                    return;
                }
                let lanes_ok = lanes.iter().all(|&l| self.outputs[l].not_full());
                let pick = self.pick_single(c.input_idx, |_t, m| {
                    lanes_ok && matches!(m.body, ChannelMessageBody::Inner(_))
                });
                let (t, idx, buf) = match pick {
                    Some(v) => v,
                    None => return,
                };
                let v = &buf[idx];
                if let ChannelMessageBody::Inner((_, _, end, _)) = &v.body {
                    self.note_end(t, *end);
                }
                for &l in &lanes {
                    self.outputs[l].enq(v.clone());
                }
                self.mark_started(t);
                self.inputs[c.input_idx].deq_index(idx);
            }
            Cfg::Promote(c) => self.rewrite_st(c.input_idx, c.output_idx, |st| {
                if st >= c.rank {
                    st.wrapping_add(1)
                } else {
                    st
                }
            }),
            Cfg::Flatten(c) => self.rewrite_st(c.input_idx, c.output_idx, |st| {
                if st >= c.rank {
                    st.wrapping_sub(1)
                } else {
                    st
                }
            }),
            Cfg::RepeatStatic(c) => {
                if c.num_repeats == 0 {
                    return;
                }
                // An out-of-range `output_idx` means the port is unconnected:
                // `codegen_config` emits `RESERVED_NEIGHBOR_PORT` (== NUM_PORTS)
                // for a channel nothing consumes, which is exactly what the
                // graph's final sink looks like (moe_timeshare's terminal
                // RepeatStatic). Such a port never backpressures and its
                // payload is dropped, matching `ScalarUnit::out_ready` /
                // `ScalarUnit::emit`; the `note_end`/`deq_index` bookkeeping
                // below still runs, so the stream terminates normally.
                let out = self.outputs.get(c.output_idx);
                let out_ok = out.map(|o| o.not_full()).unwrap_or(true);
                let pick = self.pick_single(c.input_idx, |_t, m| {
                    out_ok && matches!(m.body, ChannelMessageBody::Inner(_))
                });
                let (t, idx, buf) = match pick {
                    Some(v) => v,
                    None => return,
                };
                let msg = &buf[idx];
                if let ChannelMessageBody::Inner((d, st, end, t_st)) = &msg.body {
                    let count = self.repeat_count[t].read();
                    let last = count + 1 >= c.num_repeats;
                    let (os, oe) = if last { (*st, *end) } else { (0, 0) };
                    if last {
                        self.note_end(t, *end);
                    }
                    // A repeated read-back token must mark every copy but the
                    // last `dealloc = false`, so only the final replay consumes
                    // the stored stream and terminates it. Forwarding the
                    // payload verbatim let every copy inherit `dealloc = true`:
                    // the first read would consume the stream and the remaining
                    // copies replay nothing. Mirrors dfsim's
                    // `ref_message_for_repeat` (`buffer.rs`) and `RepeatRef`
                    // below. Non-`Ref` payloads are unaffected.
                    let out_data = match d {
                        Data::Ref(r) => Data::Ref((r.0, if last { r.1 } else { false })),
                        other => other.clone(),
                    };
                    if let Some(out) = out {
                        out.enq(
                            ChannelMessage::inner(out_data, os, oe, *t_st, msg.id).with_thread(t),
                        );
                    }
                    self.mark_started(t);
                    if last {
                        self.repeat_count[t].write(0);
                        self.inputs[c.input_idx].deq_index(idx);
                    } else {
                        self.repeat_count[t].write(count + 1);
                    }
                }
            }
            Cfg::Printer(c) => {
                let pick = self.pick_single(c.input_idx, |_t, _m| true);
                let (t, idx, buf) = match pick {
                    Some(v) => v,
                    None => return,
                };
                let m = buf[idx].clone();
                if let ChannelMessageBody::Inner((_, _, end, _)) = &m.body {
                    self.note_end(t, *end);
                }
                self.printer_log.borrow_mut().push(m);
                self.mark_started(t);
                self.inputs[c.input_idx].deq_index(idx);
            }
            Cfg::Counter(c) => {
                // Source: single-threaded (thread 0), no input to select on.
                let out = &self.outputs[c.output_idx];
                let i = self.counter_next[0].read();
                if i >= c.max || !out.not_full() {
                    return;
                }
                let end = if i + 1 >= c.max { 1u8 } else { 0 };
                self.note_end(0, end);
                out.enq(ChannelMessage::inner(
                    Data::Tile(Tile::from_scalar(i as i64)),
                    0,
                    end,
                    0,
                    *self.id.borrow(),
                ));
                self.mark_started(0);
                self.counter_next[0].write(i + 1);
            }
            // Rotate / ParallelHelper: alternate each input element between two
            // outputs in flip-flop order (per thread).
            Cfg::Rotate(c) => self.rotate(c.input_idx, c.output_idx),
            Cfg::ParallelHelper(c) => self.rotate(c.input_idx, c.output_idx),
            // Deparallelize: merge two inputs by strict alternation A,B,A,B
            // (per thread). A's elements get stop token 0; B's preserve theirs.
            Cfg::Deparallelize(c) => {
                // A thread's needed input depends on its own toggle, so build
                // availability per thread over the two inputs.
                let bufs = [
                    self.inputs[c.input_idx[0]].buffered(),
                    self.inputs[c.input_idx[1]].buffered(),
                ];
                let heads = [head_per_thread(&bufs[0]), head_per_thread(&bufs[1])];
                let out = &self.outputs[c.output_idx];
                let out_ok = out.not_full();
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    let pick = self.toggle[t].read() as usize;
                    if out_ok && heads[pick][t].is_some() {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let pick = self.toggle[t].read() as usize;
                let idx = heads[pick][t].expect("selected thread present in chosen input");
                let msg = &bufs[pick][idx];
                if let ChannelMessageBody::Inner((d, st, end, t_st)) = &msg.body {
                    let (os, oe) = if pick == 0 { (0u8, 0u8) } else { (*st, *end) };
                    self.note_end(t, oe);
                    out.enq(ChannelMessage::inner(d.clone(), os, oe, *t_st, msg.id).with_thread(t));
                }
                self.mark_started(t);
                self.inputs[c.input_idx[pick]].deq_index(idx);
                self.toggle[t].write(pick == 0);
            }
            Cfg::ExpandRef(c) => {
                let buf_data = self.inputs[c.input_data].buffered();
                let buf_ref = self.inputs[c.input_ref].buffered();
                let head_data = head_per_thread(&buf_data);
                let head_ref = head_per_thread(&buf_ref);
                let out = &self.outputs[c.output_idx];
                let out_ok = out.not_full();
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    if out_ok && head_data[t].is_some() && head_ref[t].is_some() {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let idata = head_data[t].expect("selected thread present in data input");
                let iref = head_ref[t].expect("selected thread present in ref input");
                let mdata = buf_data[idata].clone();
                let mref = &buf_ref[iref];
                if let (
                    ChannelMessageBody::Inner((data, _, _, t_st_data)),
                    ChannelMessageBody::Inner((_, st_ref, end_ref, _)),
                ) = (&mdata.body, &mref.body)
                {
                    let consume_data = *st_ref >= c.rank || *end_ref == 1;
                    let out_data = match data {
                        Data::Ref((loc, _)) => Data::Ref((*loc, consume_data)),
                        other => other.clone(),
                    };
                    self.note_end(t, *end_ref);
                    out.enq(
                        ChannelMessage::inner(out_data, *st_ref, *end_ref, *t_st_data, mref.id)
                            .with_thread(t),
                    );
                    self.mark_started(t);
                    self.inputs[c.input_ref].deq_index(iref);
                    if consume_data {
                        self.inputs[c.input_data].deq_index(idata);
                    }
                }
            }
            Cfg::RepeatRef(c) => {
                let buf_data = self.inputs[c.input_data].buffered();
                let buf_ref = self.inputs[c.input_ref].buffered();
                let head_data = head_per_thread(&buf_data);
                let head_ref = head_per_thread(&buf_ref);
                let out = &self.outputs[c.output_idx];
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    if head_data[t].is_some() && head_ref[t].is_some() {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let idata = head_data[t].expect("selected thread present in data input");
                let iref = head_ref[t].expect("selected thread present in ref input");
                let mdata = buf_data[idata].clone();
                let mref = &buf_ref[iref];
                if let (
                    ChannelMessageBody::Inner((data, data_st, data_end, data_t_st)),
                    ChannelMessageBody::Inner((_, ref_st, _, _)),
                ) = (&mdata.body, &mref.body)
                {
                    use std::cmp::Ordering;
                    match ref_st.cmp(&c.rank) {
                        Ordering::Equal => {
                            if !out.not_full() {
                                return;
                            }
                            let out_data = match data {
                                Data::Ref((loc, _)) => Data::Ref((*loc, false)),
                                other => other.clone(),
                            };
                            out.enq(
                                ChannelMessage::inner(out_data, 0, 0, *data_t_st, mref.id)
                                    .with_thread(t),
                            );
                            self.mark_started(t);
                            self.inputs[c.input_ref].deq_index(iref);
                        }
                        Ordering::Greater => {
                            if !out.not_full() {
                                return;
                            }
                            let out_data = match data {
                                Data::Ref((loc, _)) => Data::Ref((*loc, true)),
                                other => other.clone(),
                            };
                            self.note_end(t, *data_end);
                            out.enq(
                                ChannelMessage::inner(
                                    out_data,
                                    data_st.wrapping_add(1),
                                    *data_end,
                                    *data_t_st,
                                    mdata.id,
                                )
                                .with_thread(t),
                            );
                            self.mark_started(t);
                            self.inputs[c.input_data].deq_index(idata);
                            self.inputs[c.input_ref].deq_index(iref);
                        }
                        Ordering::Less => {
                            self.mark_started(t);
                            self.inputs[c.input_ref].deq_index(iref);
                        }
                    }
                }
            }
            Cfg::PromoteOuter(c) => {
                let bufs = [
                    self.inputs[c.input_idx[0]].buffered(),
                    self.inputs[c.input_idx[1]].buffered(),
                ];
                let heads = [head_per_thread(&bufs[0]), head_per_thread(&bufs[1])];
                let out = &self.outputs[c.output_idx];
                let out_ok = out.not_full();
                let mut avail = Availability::none();
                for (t, toggle) in self.toggle.iter().enumerate() {
                    let active = toggle.read() as usize;
                    if out_ok && heads[active][t].is_some() {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let active = self.toggle[t].read() as usize;
                let other = 1 - active;
                let iactive = heads[active][t].expect("selected thread present in active input");
                let iother = heads[other][t];
                let mactive = bufs[active][iactive].clone();
                let other_msg = iother.map(|i| bufs[other][i].clone());

                let (out_data, out_st, out_end, out_t_st, dequeue_other) =
                    if let ChannelMessageBody::Inner((adata, ast, aend, a_t_st)) = &mactive.body {
                        if *aend == 1 {
                            (adata.clone(), ast.wrapping_add(1), 1u8, *a_t_st, false)
                        } else if let Some(om) = &other_msg {
                            if let ChannelMessageBody::Inner((Data::EndToken, _, oend, _)) =
                                &om.body
                            {
                                (adata.clone(), ast.wrapping_add(1), *oend, *a_t_st, true)
                            } else {
                                (adata.clone(), *ast, *aend, *a_t_st, false)
                            }
                        } else {
                            (adata.clone(), *ast, *aend, *a_t_st, false)
                        }
                    } else {
                        return;
                    };

                self.note_end(t, out_end);
                out.enq(
                    ChannelMessage::inner(out_data, out_st, out_end, out_t_st, mactive.id)
                        .with_thread(t),
                );
                self.mark_started(t);
                self.inputs[c.input_idx[active]].deq_index(iactive);
                if dequeue_other {
                    self.inputs[c.input_idx[other]]
                        .deq_index(iother.expect("dequeue_other implies other head present"));
                }
                self.toggle[t].write(active == 0);
            }
            Cfg::Reassemble(c) => {
                let buf_sel = self.inputs[c.sel_fifo_idx].buffered();
                let head_sel = head_per_thread(&buf_sel);
                let out = &self.outputs[c.output_idx];
                let out_ok = out.not_full();

                let mut picked: [Option<(usize, usize, usize)>; NUM_THREADS] = [None; NUM_THREADS];
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    let isel = match head_sel[t] {
                        Some(i) => i,
                        None => continue,
                    };
                    let sel_pos = match &buf_sel[isel].body {
                        ChannelMessageBody::Inner((Data::Mask128(mask), _, _, _)) if *mask != 0 => {
                            mask.trailing_zeros() as u8
                        }
                        _ => continue,
                    };
                    let bucket = match reassemble_bucket_for(&c, sel_pos) {
                        Some(b) => b,
                        None => continue,
                    };
                    let phys = match c.input_idx[bucket] {
                        Some(p) => p,
                        None => continue,
                    };
                    let buf_data = self.inputs[phys].buffered();
                    let idata = match head_per_thread(&buf_data)[t] {
                        Some(i) => i,
                        None => continue,
                    };
                    if out_ok {
                        avail.set(t);
                    }
                    picked[t] = Some((isel, phys, idata));
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let (isel, phys, idata) = picked[t]
                    .expect("availability only marks threads with a resolved (isel, phys, idata)");
                let mdata = self.inputs[phys].buffered()[idata].clone();
                if let ChannelMessageBody::Inner((data, st, end, t_st)) = &mdata.body {
                    self.note_end(t, *end);
                    out.enq(
                        ChannelMessage::inner(data.clone(), *st, *end, *t_st, mdata.id)
                            .with_thread(t),
                    );
                    self.mark_started(t);
                    self.inputs[phys].deq_index(idata);
                    self.inputs[c.sel_fifo_idx].deq_index(isel);
                }
            }
            Cfg::ParallelSync(c) => {
                let buf_a = self.inputs[c.input_idx[0]].buffered();
                let buf_b = self.inputs[c.input_idx[1]].buffered();
                let head_a = head_per_thread(&buf_a);
                let head_b = head_per_thread(&buf_b);
                let out0 = &self.outputs[c.output_idx[0]];
                let out1 = &self.outputs[c.output_idx[1]];
                let outs_ok = out0.not_full() && out1.not_full();
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    if outs_ok && head_a[t].is_some() && head_b[t].is_some() {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let ia = head_a[t].expect("selected thread present in input A");
                let ib = head_b[t].expect("selected thread present in input B");
                let ma = &buf_a[ia];
                let mb = &buf_b[ib];
                if let (
                    ChannelMessageBody::Inner((adata, _, _, a_t_st)),
                    ChannelMessageBody::Inner((bdata, bst, bend, b_t_st)),
                ) = (&ma.body, &mb.body)
                {
                    self.note_end(t, *bend);
                    out0.enq(
                        ChannelMessage::inner(adata.clone(), *bst, *bend, *a_t_st, ma.id)
                            .with_thread(t),
                    );
                    out1.enq(
                        ChannelMessage::inner(bdata.clone(), *bst, *bend, *b_t_st, mb.id)
                            .with_thread(t),
                    );
                    self.mark_started(t);
                    self.inputs[c.input_idx[0]].deq_index(ia);
                    self.inputs[c.input_idx[1]].deq_index(ib);
                }
            }


            Cfg::Threshold(c) => {
                let data_out = &self.outputs[c.data_output_idx];
                let pred_out = &self.outputs[c.pred_output_idx];
                let pick = self.pick_single(c.input_idx, |_t, m| {
                    if let ChannelMessageBody::Inner((_, st, _, _)) = &m.body {
                        if !data_out.not_full() {
                            return false;
                        }
                        if *st >= c.rank {
                            pred_out.not_full()
                        } else {
                            true
                        }
                    } else {
                        false
                    }
                });
                let (t, idx, buf) = match pick {
                    Some(v) => v,
                    None => return,
                };
                let msg = &buf[idx];
                if let ChannelMessageBody::Inner((data, st, end, t_st)) = &msg.body {
                    self.note_end(t, *end);
                    data_out.enq(
                        ChannelMessage::inner(data.clone(), *st, *end, *t_st, msg.id)
                            .with_thread(t),
                    );
                    let count = self.extra.threshold_count[t].read();
                    if *st >= c.rank {
                        let over = (count as u64) + 1 >= c.threshold as u64;
                        let bitmask = if over { 2i64 } else { 1i64 };
                        pred_out.enq(
                            ChannelMessage::inner(
                                Data::Tile(Tile::from_scalar(bitmask)),
                                *st,
                                *end,
                                *t_st,
                                msg.id,
                            )
                            .with_thread(t),
                        );
                        self.extra.threshold_count[t].write(0);
                    } else {
                        self.extra.threshold_count[t].write(count + 1);
                    }
                    self.mark_started(t);
                    self.inputs[c.input_idx].deq_index(idx);
                }
            }
            Cfg::Reshape(c) => {
                let out = &self.outputs[c.output_idx];
                let out_ok = out.not_full();
                let buf = self.inputs[c.input_idx].buffered();
                let head = head_per_thread(&buf);
                let mut avail = Availability::none();
                for (t, h) in head.iter().enumerate() {
                    if !out_ok {
                        continue;
                    }
                    if self.extra.reshape_is_padding[t].read() || h.is_some() {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };

                if self.extra.reshape_is_padding[t].read() {
                    let pad_value = c
                        .pad_value
                        .expect("Reshape padding requires a configured pad_value");
                    let remaining = self.extra.reshape_pad_remaining[t].read();
                    let last = remaining <= 1;
                    let (out_st, out_end) = if last {
                        (
                            self.extra.reshape_held_stop[t].read(),
                            self.extra.reshape_held_end[t].read(),
                        )
                    } else {
                        (0u8, 0u8)
                    };
                    self.note_end(t, out_end);
                    out.enq(
                        ChannelMessage::inner(
                            Data::Tile(Tile::from_scalar(pad_value)),
                            out_st,
                            out_end,
                            0,
                            *self.id.borrow(),
                        )
                        .with_thread(t),
                    );
                    self.mark_started(t);
                    if last {
                        self.extra.reshape_is_padding[t].write(false);
                        self.extra.reshape_pad_remaining[t].write(0);
                        if let Some(i) = head[t] {
                            self.inputs[c.input_idx].deq_index(i);
                        }
                    } else {
                        self.extra.reshape_pad_remaining[t].write(remaining - 1);
                    }
                    return;
                }

                let idx = head[t].expect("selected thread has a head message");
                let msg = &buf[idx];
                let (data, st, end, t_st) = match &msg.body {
                    ChannelMessageBody::Inner((d, st, end, t_st)) => (d.clone(), *st, *end, *t_st),
                    _ => return,
                };

                if c.split_dim == 0 {
                    let counter = self.extra.reshape_counter[t].read();
                    let next = counter + 1;
                    self.mark_started(t);
                    if st == 0 && end == 0 {
                        if next == c.chunk_size {
                            out.enq(ChannelMessage::inner(data, 1, 0, t_st, msg.id).with_thread(t));
                            self.extra.reshape_counter[t].write(0);
                        } else {
                            out.enq(ChannelMessage::inner(data, 0, 0, t_st, msg.id).with_thread(t));
                            self.extra.reshape_counter[t].write(next);
                        }
                        self.inputs[c.input_idx].deq_index(idx);
                    } else if next == c.chunk_size {
                        self.note_end(t, end);
                        out.enq(
                            ChannelMessage::inner(data, st.wrapping_add(1), end, t_st, msg.id)
                                .with_thread(t),
                        );
                        self.extra.reshape_counter[t].write(0);
                        self.inputs[c.input_idx].deq_index(idx);
                    } else {
                        out.enq(ChannelMessage::inner(data, 0, 0, t_st, msg.id).with_thread(t));
                        self.extra.reshape_counter[t].write(0);
                        self.extra.reshape_is_padding[t].write(true);
                        self.extra.reshape_pad_remaining[t].write(c.chunk_size - next);
                        self.extra.reshape_held_stop[t].write(st.wrapping_add(1));
                        self.extra.reshape_held_end[t].write(end);
                    }
                } else if st == 0 {
                    self.note_end(t, end);
                    out.enq(ChannelMessage::inner(data, 0, end, t_st, msg.id).with_thread(t));
                    self.mark_started(t);
                    self.inputs[c.input_idx].deq_index(idx);
                } else if st >= c.split_dim {
                    let counter = self.extra.reshape_counter[t].read();
                    let next = counter + 1;
                    self.mark_started(t);
                    self.note_end(t, end);
                    if next == c.chunk_size {
                        out.enq(
                            ChannelMessage::inner(data, st.wrapping_add(1), end, t_st, msg.id)
                                .with_thread(t),
                        );
                        self.extra.reshape_counter[t].write(0);
                    } else {
                        out.enq(ChannelMessage::inner(data, st, end, t_st, msg.id).with_thread(t));
                        self.extra.reshape_counter[t].write(next);
                    }
                    self.inputs[c.input_idx].deq_index(idx);
                } else {
                    self.note_end(t, end);
                    out.enq(ChannelMessage::inner(data, st, end, t_st, msg.id).with_thread(t));
                    self.mark_started(t);
                    self.inputs[c.input_idx].deq_index(idx);
                }
            }
            Cfg::TiledReshape(c) => {
                let out = &self.outputs[c.output_idx];
                let out_ok = out.not_full();
                let buf = self.inputs[c.input_idx].buffered();
                let head = head_per_thread(&buf);
                let mut avail = Availability::none();
                for (t, h) in head.iter().enumerate() {
                    if !out_ok {
                        continue;
                    }
                    if self.extra.tr_started_padding[t].read() || h.is_some() {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };

                let advance = |col: u8, row: u8, count: u8| -> (u8, u8, u8) {
                    let mut col = col + 1;
                    let mut row = row;
                    let mut count = count;
                    if col >= c.num_cols {
                        col = 0;
                        row += 1;
                        if row >= c.num_rows {
                            row = 0;
                            count += 1;
                        }
                    }
                    (col, row, count)
                };

                if self.extra.tr_started_padding[t].read() {
                    let pad_value = c
                        .pad_value
                        .expect("TiledReshape padding requires a configured pad_value");
                    let col = self.extra.tr_col[t].read();
                    let row = self.extra.tr_row[t].read();
                    let count = self.extra.tr_count[t].read();
                    let (ncol, nrow, ncount) = advance(col, row, count);
                    let is_final_cell = ncol + 1 == c.num_cols
                        && nrow + 1 == c.num_rows
                        && ncount + 1 == c.chunk_size;
                    let out_st = if is_final_cell {
                        3u8
                    } else if ncol + 1 == c.num_cols && nrow + 1 == c.num_rows {
                        2u8
                    } else if ncol + 1 == c.num_cols {
                        1u8
                    } else {
                        0u8
                    };
                    let out_end = if is_final_cell { 1u8 } else { 0u8 };
                    self.note_end(t, out_end);
                    out.enq(
                        ChannelMessage::inner(
                            Data::Tile(Tile::from_scalar(pad_value)),
                            out_st,
                            out_end,
                            0,
                            *self.id.borrow(),
                        )
                        .with_thread(t),
                    );
                    self.mark_started(t);
                    self.extra.tr_col[t].write(ncol);
                    self.extra.tr_row[t].write(nrow);
                    self.extra.tr_count[t].write(ncount);
                    if is_final_cell {
                        self.extra.tr_started_padding[t].write(false);
                        self.extra.tr_col[t].write(0);
                        self.extra.tr_row[t].write(0);
                        self.extra.tr_count[t].write(0);
                        if let Some(i) = head[t] {
                            self.inputs[c.input_idx].deq_index(i);
                        }
                    }
                    return;
                }

                let idx = head[t].expect("selected thread has a head message");
                let msg = &buf[idx];
                let (data, st, end) = match &msg.body {
                    ChannelMessageBody::Inner((d, st, end, _)) => (d.clone(), *st, *end),
                    _ => return,
                };
                let col = self.extra.tr_col[t].read();
                let row = self.extra.tr_row[t].read();
                let count = self.extra.tr_count[t].read();

                // TiledReshape always emits t_st=0, even for real (non-padding)
                // data — mirrors `SCU/Operators/TiledReshape.bsv`, where every
                // `tuple4(...)` output hardcodes the 4th field to 0 rather than
                // forwarding the input's t_st (unlike `Reshape`).
                self.mark_started(t);
                if (st == 0 || st == 1) && end == 0 {
                    out.enq(ChannelMessage::inner(data, st, end, 0, msg.id).with_thread(t));
                    let ncol = if st == 1 { 0 } else { (col + 1) % c.num_cols };
                    let nrow = if st == 1 { (row + 1) % c.num_rows } else { row };
                    self.extra.tr_col[t].write(ncol);
                    self.extra.tr_row[t].write(nrow);
                    self.inputs[c.input_idx].deq_index(idx);
                } else if st == 2 && end == 0 {
                    let next_count = count + 1;
                    let out_st = if next_count == c.chunk_size { 3u8 } else { 2u8 };
                    out.enq(ChannelMessage::inner(data, out_st, end, 0, msg.id).with_thread(t));
                    self.extra.tr_col[t].write(0);
                    self.extra.tr_row[t].write(0);
                    self.extra.tr_count[t].write(if next_count == c.chunk_size {
                        0
                    } else {
                        next_count
                    });
                    self.inputs[c.input_idx].deq_index(idx);
                } else {
                    let at_natural_boundary = (col == 0 && row == 0 && count == 0)
                        || (col + 1 == c.num_cols
                            && row + 1 == c.num_rows
                            && count + 1 == c.chunk_size);
                    if at_natural_boundary {
                        self.note_end(t, end);
                        out.enq(
                            ChannelMessage::inner(data, st.wrapping_add(1), end, 0, msg.id)
                                .with_thread(t),
                        );
                        self.extra.tr_col[t].write(0);
                        self.extra.tr_row[t].write(0);
                        self.extra.tr_count[t].write(0);
                        self.inputs[c.input_idx].deq_index(idx);
                    } else {
                        let (ncol, nrow, ncount) = advance(col, row, count);
                        self.extra.tr_started_padding[t].write(true);
                        self.extra.tr_col[t].write(ncol);
                        self.extra.tr_row[t].write(nrow);
                        self.extra.tr_count[t].write(ncount);
                        out.enq(ChannelMessage::inner(data, 2, 0, 0, msg.id).with_thread(t));
                    }
                }
            }
            Cfg::Partition(c) => {
                let active = partition_active_outputs(&c.output_idx);
                let buf_data = self.inputs[c.input_idx].buffered();
                let head_data = head_per_thread(&buf_data);
                let buf_sel = self.inputs[c.sel_idx].buffered();
                let head_sel = head_per_thread(&buf_sel);

                #[allow(clippy::type_complexity)]
                let mut plan: [Option<(usize, Option<usize>, u128, bool)>;
                    NUM_THREADS] = [None; NUM_THREADS];
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    let idata = match head_data[t] {
                        Some(i) => i,
                        None => continue,
                    };
                    let held = self.extra.partition_held_sel[t].read();
                    let (sel_value, isel) = match held {
                        Some(v) => (v, None),
                        None => match head_sel[t] {
                            Some(i) => match &buf_sel[i].body {
                                ChannelMessageBody::Inner((Data::Mask128(mask), _, _, _)) => {
                                    (*mask, Some(i))
                                }
                                _ => continue,
                            },
                            None => continue,
                        },
                    };
                    let is_end = matches!(
                        &buf_data[idata].body,
                        ChannelMessageBody::Inner((_, _, 1, _))
                    );
                    let width = active.len().min(NUM_PORTS) as u32;
                    let local_mask = if width == 0 {
                        0u128
                    } else {
                        (sel_value >> (c.min_sel_idx as u32)) & ((1u128 << width) - 1)
                    };
                    let room_ok = if is_end {
                        active.iter().all(|&p| self.outputs[p].not_full())
                    } else {
                        (0..active.len()).all(|b| {
                            (local_mask >> b) & 1 == 0 || self.outputs[active[b]].not_full()
                        })
                    };
                    if room_ok {
                        avail.set(t);
                        plan[t] = Some((idata, isel, sel_value, is_end));
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let (idata, isel, sel_value, is_end) =
                    plan[t].expect("availability only marks threads with a resolved plan");
                let mdata = buf_data[idata].clone();
                let (data, st, end, t_st) = match &mdata.body {
                    ChannelMessageBody::Inner((d, st, end, t_st)) => (d.clone(), *st, *end, *t_st),
                    _ => return,
                };
                let width = active.len().min(NUM_PORTS) as u32;
                let local_mask = if width == 0 {
                    0u128
                } else {
                    (sel_value >> (c.min_sel_idx as u32)) & ((1u128 << width) - 1)
                };

                self.note_end(t, end);
                for (b, &phys) in active.iter().enumerate() {
                    let selected = (local_mask >> b) & 1 == 1;
                    if is_end {
                        if selected {
                            self.outputs[phys].enq(
                                ChannelMessage::inner(data.clone(), st, end, t_st, mdata.id)
                                    .with_thread(t),
                            );
                        } else {
                            self.outputs[phys].enq(
                                ChannelMessage::inner(Data::EndToken, 0, 1, 0, mdata.id)
                                    .with_thread(t),
                            );
                        }
                    } else if selected {
                        self.outputs[phys].enq(
                            ChannelMessage::inner(data.clone(), st, end, t_st, mdata.id)
                                .with_thread(t),
                        );
                    }
                }
                self.mark_started(t);
                self.inputs[c.input_idx].deq_index(idata);
                if let Some(i) = isel {
                    self.inputs[c.sel_idx].deq_index(i);
                }
                if st >= c.hold_rank {
                    self.extra.partition_held_sel[t].write(None);
                } else {
                    self.extra.partition_held_sel[t].write(Some(sel_value));
                }
            }
            Cfg::Parallelize(c) => {
                let par_factor = c.par_factor.max(1) as u16;
                let buf = self.inputs[c.input_idx].buffered();
                let head = head_per_thread(&buf);
                let mut avail = Availability::none();
                for (t, h) in head.iter().enumerate() {
                    if self.extra.par_flushing[t].read() {
                        let all_ok = (0..par_factor as usize)
                            .filter_map(|lane| c.output_idx[lane])
                            .all(|phys| self.outputs[phys].not_full());
                        if all_ok {
                            avail.set(t);
                        }
                    } else if let Some(idx) = *h {
                        if matches!(&buf[idx].body, ChannelMessageBody::Inner(_)) {
                            let i = self.extra.par_i[t].read();
                            let lane = (i % par_factor) as usize;
                            let room_ok = match c.output_idx[lane] {
                                Some(phys) => {
                                    self.extra.par_held[t][lane].read().is_none()
                                        || self.outputs[phys].not_full()
                                }
                                None => false,
                            };
                            if room_ok {
                                avail.set(t);
                            }
                        }
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };

                if self.extra.par_flushing[t].read() {
                    self.mark_started(t);
                    for lane in 0..par_factor as usize {
                        if let Some(phys) = c.output_idx[lane] {
                            if let Some((tile, st, t_st)) = self.extra.par_held[t][lane].read() {
                                self.outputs[phys].enq(
                                    ChannelMessage::inner(
                                        Data::Tile(tile),
                                        st,
                                        1,
                                        t_st,
                                        *self.id.borrow(),
                                    )
                                    .with_thread(t),
                                );
                            }
                            self.extra.par_held[t][lane].write(None);
                        }
                    }
                    self.extra.par_flushing[t].write(false);
                    self.note_end(t, 1);
                    return;
                }

                let idx = head[t].expect("selected thread has a head message");
                let msg = &buf[idx];
                let (tile, end, t_st) = match &msg.body {
                    ChannelMessageBody::Inner((Data::Tile(tile), _, end, t_st)) => {
                        (tile.clone(), *end, *t_st)
                    }
                    ChannelMessageBody::Inner((_, _, end, t_st)) => (Tile::zero(), *end, *t_st),
                    _ => return,
                };
                let i = self.extra.par_i[t].read();
                let j = self.extra.par_j[t].read();
                let lane = (i % par_factor) as usize;
                let phys = c.output_idx[lane].expect("availability only marks configured lanes");

                let row_end = i + par_factor >= c.grid_cols;
                let grid_end = row_end && j + 1 >= c.grid_rows;
                // Grid corner: physical st is re-derived from t_st (BSV
                // `Parallelize.bsv`: "t_st + 2 at the final corner").
                let out_st = if grid_end {
                    t_st.wrapping_add(2)
                } else if row_end {
                    1u8
                } else {
                    0u8
                };

                if let Some((held_tile, held_st, held_t_st)) = self.extra.par_held[t][lane].read() {
                    self.outputs[phys].enq(
                        ChannelMessage::inner(Data::Tile(held_tile), held_st, 0, held_t_st, msg.id)
                            .with_thread(t),
                    );
                }
                self.extra.par_held[t][lane].write(Some((tile, out_st, t_st)));
                self.mark_started(t);
                self.inputs[c.input_idx].deq_index(idx);

                let next_i = if i + 1 >= c.grid_cols { 0 } else { i + 1 };
                let next_j = if i + 1 >= c.grid_cols {
                    if j + 1 >= c.grid_rows {
                        0
                    } else {
                        j + 1
                    }
                } else {
                    j
                };
                self.extra.par_i[t].write(next_i);
                self.extra.par_j[t].write(next_j);
                if end == 1 {
                    self.extra.par_flushing[t].write(true);
                }
            }
            Cfg::EagerMerge(c) => {
                let bufs = [
                    self.inputs[c.data_inputs[0]].buffered(),
                    self.inputs[c.data_inputs[1]].buffered(),
                ];
                let heads = [head_per_thread(&bufs[0]), head_per_thread(&bufs[1])];
                let out = &self.outputs[c.output_idx];
                let idx_out = &self.outputs[c.selector_output_idx];

                // (chosen_side, optional pre-resolved selector-stream head index,
                //  needs_index_pulse_this_cycle, is_bare_end_token_fallback)
                #[allow(clippy::type_complexity)]
                let mut plan: [Option<(usize, Option<usize>, bool, bool)>;
                    NUM_THREADS] = [None; NUM_THREADS];
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    let input_ended = [
                        self.extra.em_input_ended[t][0].read(),
                        self.extra.em_input_ended[t][1].read(),
                    ];
                    let has_end = [
                        heads[0][t].is_some_and(|h| {
                            matches!(&bufs[0][h].body, ChannelMessageBody::Inner((_, _, 1, _)))
                        }),
                        heads[1][t].is_some_and(|h| {
                            matches!(&bufs[1][h].body, ChannelMessageBody::Inner((_, _, 1, _)))
                        }),
                    ];
                    let done = [input_ended[0] || has_end[0], input_ended[1] || has_end[1]];
                    let selectable = [
                        heads[0][t].is_some() && !input_ended[0] && (!has_end[0] || done[1]),
                        heads[1][t].is_some() && !input_ended[1] && (!has_end[1] || done[0]),
                    ];

                    let stored_lock = self.extra.em_locked_idx[t].read();
                    let locked = match stored_lock {
                        Some(li) if has_end[li as usize] && !done[1 - li as usize] => None,
                        other => other,
                    };
                    let rr = self.extra.em_rr[t].read() as usize;
                    let chosen = match locked {
                        Some(li) if selectable[li as usize] => Some(li as usize),
                        _ if selectable[rr] => Some(rr),
                        _ if selectable[1 - rr] => Some(1 - rr),
                        _ => None,
                    };

                    if let Some(side) = chosen {
                        let needs_index = locked.is_none();
                        let mut sel_head: Option<usize> = None;
                        let selector_ready = if !needs_index {
                            true
                        } else if let Some(sel_phys) = c.selector_inputs[side] {
                            let buf_sel = self.inputs[sel_phys].buffered();
                            sel_head = head_per_thread(&buf_sel)[t];
                            sel_head.is_some()
                        } else {
                            true
                        };
                        let idx_ok = !needs_index || idx_out.not_full();
                        if out.not_full() && idx_ok && selector_ready {
                            avail.set(t);
                            plan[t] = Some((side, sel_head, needs_index, false));
                        }
                    } else if !self.extra.em_any_data_output[t].read()
                        && done[0]
                        && done[1]
                        && !input_ended[0]
                        && !input_ended[1]
                        && out.not_full()
                    {
                        avail.set(t);
                        plan[t] = Some((rr, None, false, true));
                    }
                }

                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let (side, sel_head, needs_index, is_bare_end_fallback) =
                    plan[t].expect("availability only marks threads with a resolved plan");

                if is_bare_end_fallback {
                    self.note_end(t, 1);
                    out.enq(
                        ChannelMessage::inner(Data::EndToken, 0, 1, 0, *self.id.borrow())
                            .with_thread(t),
                    );
                    self.extra.em_input_ended[t][0].write(true);
                    self.extra.em_input_ended[t][1].write(true);
                    self.extra.em_locked_idx[t].write(None);
                    self.extra.em_rr[t].write(!self.extra.em_rr[t].read());
                    self.mark_started(t);
                    return;
                }

                let other = 1 - side;
                let other_done = self.extra.em_input_ended[t][other].read();

                let didx = heads[side][t].expect("selectable side has a head message");
                let msg = bufs[side][didx].clone();
                let (data, st, this_ends, t_st) = match &msg.body {
                    ChannelMessageBody::Inner((d, st, end, t_st)) => {
                        (d.clone(), *st, *end == 1, *t_st)
                    }
                    _ => return,
                };
                let out_end = if this_ends && other_done { 1u8 } else { 0u8 };
                self.note_end(t, out_end);
                out.enq(ChannelMessage::inner(data, st, out_end, t_st, msg.id).with_thread(t));
                self.extra.em_any_data_output[t].write(true);

                if needs_index {
                    let idx_value = match c.selector_inputs[side] {
                        Some(sel_phys) => {
                            let hi = sel_head.expect("selector_ready guaranteed a selector head");
                            let buf_sel = self.inputs[sel_phys].buffered();
                            let v = match &buf_sel[hi].body {
                                ChannelMessageBody::Inner((Data::Tile(tile), _, _, _)) => {
                                    tile.vals[0]
                                }
                                _ => 0,
                            };
                            self.inputs[sel_phys].deq_index(hi);
                            v
                        }
                        None => 1i64 << c.input_offsets[side],
                    };
                    // Synthesized index pulse: t_st = 0 (BSV `EagerMerge.bsv`).
                    idx_out.enq(
                        ChannelMessage::inner(
                            Data::Tile(Tile::from_scalar(idx_value)),
                            0,
                            out_end,
                            0,
                            msg.id,
                        )
                        .with_thread(t),
                    );
                }

                self.mark_started(t);
                self.inputs[c.data_inputs[side]].deq_index(didx);
                if this_ends {
                    self.extra.em_input_ended[t][side].write(true);
                }
                if st >= c.merge_rank {
                    self.extra.em_locked_idx[t].write(None);
                    self.extra.em_rr[t].write(!self.extra.em_rr[t].read());
                } else {
                    self.extra.em_locked_idx[t].write(Some(side as u8));
                }
            }
            // `Scan`-loop feedback register (`Select.bsv`), with
            // `c.num_contexts` independent control contexts per thread --
            // one per physical tile of the carried state, dealt
            // messages round-robin (`docs/scan-multi-physical-tile-state-design.md`
            // §6; `MetaUnitExtra::sel_awaiting_discard`'s doc for the
            // banking). Two mod-S counters schedule everything:
            // `sel_out_ctx` owns the next OUTPUT slot (init or forward),
            // `sel_fb_ctx` owns the next FEEDBACK tile (forward or
            // discard) -- valid because feedback message k is the fold of
            // output k. `num_contexts == 1` reduces exactly to the
            // original single-loop behaviour. Per (thread, context):
            // `sel_awaiting_discard` == the SelectPhase register
            // (false = ReadyForTrigger, true = AwaitingDiscard);
            // `sel_idx` == `cur_idx` (0 means "next action is step 0", a
            // joint trigger+ctr_max read plus init emission -- see
            // `SelectConfig`'s doc comment and `Select.bsv`'s own `compute`
            // rule, which this mirrors 1:1 instead of DAM's channel-driven
            // sequential phases).
            Cfg::Select(c) => {
                let s = (c.num_contexts as u16).max(1);
                let bank = |t: usize, ctx: u16| t * MAX_SCAN_CONTEXTS + ctx as usize;
                let out = &self.outputs[c.output_idx];
                let out_ix = c.index_output_idx.map(|i| &self.outputs[i]);
                if c.ragged_tile_fold > 0 {
                    // Zero-padding ragged Reduce mode (mirrors MetaComplexControl.bsv):
                    // sel_idx[b0] = out_pos, sel_max_idx[b0] = total_out,
                    // sel_out_ctx[t] = fb_finals_left, sel_fb_ctx[t] = empty_finals_left,
                    // sel_captured_et[b0] = trig_et, sel_truly_done[b0] = truly_done.
                    let ctr_buf = self.inputs[c.ctr_max_input_idx].buffered();
                    let fb_buf = self.inputs[c.feedback_input_idx].buffered();
                    let ctr_head = head_per_thread(&ctr_buf);
                    let fb_head = head_per_thread(&fb_buf);
                    let ix_ok = out_ix.map_or(true, |o| o.not_full());

                    let final_fb_ready = |t: usize| -> bool {
                        self.extra.sel_out_ctx[t].read() > 0 && fb_head[t].is_some() && ix_ok
                    };
                    let final_empty_ready = |t: usize| -> bool {
                        self.extra.sel_out_ctx[t].read() == 0
                            && self.extra.sel_fb_ctx[t].read() > 0
                            && ix_ok
                    };
                    let emit_ready = |t: usize| -> bool {
                        let b0 = bank(t, 0);
                        if self.extra.sel_truly_done.read(b0) || !out.not_full() {
                            return false;
                        }
                        let pos = self.extra.sel_idx.read(b0);
                        let finals_clear = self.extra.sel_out_ctx[t].read() == 0
                            && self.extra.sel_fb_ctx[t].read() == 0;
                        if pos == 0 {
                            if let Some(ci) = ctr_head[t] {
                                if let ChannelMessageBody::Inner((Data::Tile(tile), _, _, _)) = &ctr_buf[ci].body {
                                    let total = (tile.vals[0] as u16).saturating_mul(c.ragged_tile_fold);
                                    return total > 1 || finals_clear;
                                }
                            }
                            false
                        } else if pos < s {
                            let total = self.extra.sel_max_idx.read(b0);
                            pos + 1 < total || finals_clear
                        } else {
                            let total = self.extra.sel_max_idx.read(b0);
                            self.extra.sel_out_ctx[t].read() == 0
                                && fb_head[t].is_some()
                                && (pos + 1 < total || finals_clear)
                        }
                    };

                    let mut avail = Availability::none();
                    for t in 0..NUM_THREADS {
                        if final_fb_ready(t) || final_empty_ready(t) || emit_ready(t) {
                            avail.set(t);
                        }
                    }
                    let t = match self.policy.select(&avail) {
                        Some(t) => t,
                        None => return,
                    };
                    if final_fb_ready(t) {
                        let fi = fb_head[t].expect("fb_head present");
                        let left = self.extra.sel_out_ctx[t].read();
                        let b0 = bank(t, 0);
                        let last_final = left == 1
                            && self.extra.sel_fb_ctx[t].read() == 0
                            && self.extra.sel_truly_done.read(b0);
                        if let Some(o) = out_ix {
                            let mut msg = fb_buf[fi].clone().with_thread(t);
                            if last_final {
                                if let ChannelMessageBody::Inner((d, st, _, t_st)) = msg.body {
                                    msg.body = ChannelMessageBody::Inner((d, st, 1, t_st));
                                }
                            }
                            o.enq(msg);
                        }
                        self.inputs[c.feedback_input_idx].deq_index(fi);
                        self.extra.sel_out_ctx[t].write(left - 1);
                        return;
                    }
                    if final_empty_ready(t) {
                        let left = self.extra.sel_fb_ctx[t].read();
                        let b0 = bank(t, 0);
                        let last_final = left == 1 && self.extra.sel_truly_done.read(b0);
                        if let Some(o) = out_ix {
                            o.enq(
                                ChannelMessage::inner(
                                    Data::Tile(Tile::from_scalar(c.init_value as i64)),
                                    c.init_st,
                                    if last_final { 1 } else { 0 },
                                    c.init_t_st,
                                    *self.id.borrow(),
                                )
                                .with_thread(t),
                            );
                        }
                        self.extra.sel_fb_ctx[t].write(left - 1);
                        return;
                    }
                    let b0 = bank(t, 0);
                    let pos = self.extra.sel_idx.read(b0);
                    let (total, trig_et) = if pos == 0 {
                        let ci = ctr_head[t].expect("ctr_head present");
                        let (n, tet): (u16, u8) = match &ctr_buf[ci].body {
                            ChannelMessageBody::Inner((Data::Tile(tile), _, end, _)) => (tile.vals[0] as u16, *end),
                            _ => return,
                        };
                        assert!(n > 0, "Select: ragged ctr_max must be at least 1, got 0");
                        self.inputs[c.ctr_max_input_idx].deq_index(ci);
                        let tot = n * c.ragged_tile_fold;
                        self.extra.sel_max_idx.write(b0, tot);
                        self.extra.sel_captured_et.write(b0, tet);
                        (tot, tet)
                    } else {
                        (self.extra.sel_max_idx.read(b0), self.extra.sel_captured_et.read(b0))
                    };
                    let is_last = pos + 1 >= total;
                    let out_end = if is_last { trig_et } else { 0 };
                    self.note_end(t, out_end);
                    if pos < s {
                        out.enq(
                            ChannelMessage::inner(
                                Data::Tile(Tile::from_scalar(c.init_value as i64)),
                                c.init_st,
                                out_end,
                                c.init_t_st,
                                *self.id.borrow(),
                            )
                            .with_thread(t),
                        );
                    } else {
                        let fi = fb_head[t].expect("fb_head present");
                        let msg = fb_buf[fi].clone();
                        if let ChannelMessageBody::Inner((d, st, _, t_st)) = &msg.body {
                            out.enq(
                                ChannelMessage::inner(d.clone(), *st, out_end, *t_st, msg.id)
                                    .with_thread(t),
                            );
                        }
                        self.inputs[c.feedback_input_idx].deq_index(fi);
                    }
                    self.mark_started(t);
                    if is_last {
                        let fb_finals = total.min(s);
                        self.extra.sel_idx.write(b0, 0);
                        self.extra.sel_out_ctx[t].write(fb_finals);
                        self.extra.sel_fb_ctx[t].write(s - fb_finals);
                        if trig_et == 1 {
                            self.extra.sel_truly_done.write(b0, true);
                        }
                    } else {
                        self.extra.sel_idx.write(b0, pos + 1);
                    }
                    return;
                }
                // GH#3: the index port emits in lockstep with the data port,
                // so a step may only fire when BOTH have room. Gating on the
                // data port alone would emit data, drop the index, and leave
                // the streams off by one -- which a downstream zip turns into
                // a deadlock, not a wrong number.
                let out_ok = out.not_full()
                    && if c.emit_final {
                        true
                    } else {
                        out_ix.map_or(true, |o| o.not_full())
                    };
                let trig_buf = self.inputs[c.trigger_input_idx].buffered();
                let ctr_buf = self.inputs[c.ctr_max_input_idx].buffered();
                let fb_buf = self.inputs[c.feedback_input_idx].buffered();
                let trig_head = head_per_thread(&trig_buf);
                let ctr_head = head_per_thread(&ctr_buf);
                let fb_head = head_per_thread(&fb_buf);

                // Per-thread readiness: a discard for the feedback-owning
                // context takes priority; otherwise the output-owning
                // context's next step. The two never contend for the same
                // feedback tile (distinct counters), and an emission at
                // step >= 1 additionally requires the feedback owner to BE
                // the output owner -- which the global schedule guarantees
                // eventually holds (any earlier-owned feedback is either
                // already forwarded or a stale tile the discard rule
                // clears first).
                let discard_ready = |t: usize| -> bool {
                    fb_head[t].is_some()
                        && self.extra.sel_awaiting_discard.read(bank(t, self.extra.sel_fb_ctx[t].read()))
                        && (!c.emit_final || out_ix.map_or(true, |o| o.not_full()))
                };
                let emit_ready = |t: usize| -> bool {
                    let ctx = self.extra.sel_out_ctx[t].read();
                    let b = bank(t, ctx);
                    if self.extra.sel_awaiting_discard.read(b) {
                        // Its own stale tile must be discarded first
                        // (handled by the discard rule when it reaches the
                        // feedback head).
                        return false;
                    }
                    if self.extra.sel_truly_done.read(b) {
                        // `Select.bsv`'s `compute` guard, per context: once
                        // truly done AND back in ReadyForTrigger, never
                        // fire again. The final context latches this only
                        // at the globally-last output, so it cannot starve
                        // the others (they finished earlier in the round).
                        return false;
                    }
                    if self.extra.sel_idx.read(b) == 0 {
                        out_ok && trig_head[t].is_some() && ctr_head[t].is_some()
                    } else {
                        out_ok
                            && fb_head[t].is_some()
                            && self.extra.sel_fb_ctx[t].read() == ctx
                    }
                };

                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    if discard_ready(t) || emit_ready(t) {
                        avail.set(t);
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };

                if discard_ready(t) {
                    let fb_ctx = self.extra.sel_fb_ctx[t].read();
                    let idx = fb_head[t].expect("discard-ready thread has a feedback tile");
                    if c.emit_final {
                        if let Some(o) = out_ix {
                            o.enq(fb_buf[idx].clone().with_thread(t));
                        }
                    }
                    self.inputs[c.feedback_input_idx].deq_index(idx);
                    self.extra.sel_awaiting_discard.write(bank(t, fb_ctx), false);
                    self.extra.sel_fb_ctx[t].write((fb_ctx + 1) % s);
                    return;
                }

                let ctx = self.extra.sel_out_ctx[t].read();
                let b = bank(t, ctx);
                let idx_now = self.extra.sel_idx.read(b);
                if idx_now == 0 {
                    let ti = trig_head[t].expect("selected thread has a trigger tile");
                    let ci = ctr_head[t].expect("selected thread has a ctr_max tile");
                    let trig_et = match &trig_buf[ti].body {
                        ChannelMessageBody::Inner((_, _, end, _)) => *end,
                        _ => return,
                    };
                    let mx: u16 = match &ctr_buf[ci].body {
                        ChannelMessageBody::Inner((Data::Tile(tile), _, _, _)) => {
                            tile.vals[0] as u16
                        }
                        _ => return,
                    };
                    assert!(mx > 0, "Select: ctr_max must be at least 1, got 0");
                    // Concurrently-active contexts must share a trip count
                    // (the interleaved physical tile stream cannot express
                    // anything else -- see the dfsim `select.rs` module
                    // doc); trip counts may still differ across sequential
                    // rounds.
                    for o in 0..s {
                        let ob = bank(t, o);
                        if o != ctx
                            && self.extra.sel_idx.read(ob) > 0
                        {
                            assert_eq!(
                                self.extra.sel_max_idx.read(ob), mx,
                                "Select: concurrent invocations with different trip counts \
                                 (context {ctx} got ctr_max={mx}, context {o} is mid-loop)",
                            );
                        }
                    }
                    self.inputs[c.trigger_input_idx].deq_index(ti);
                    self.inputs[c.ctr_max_input_idx].deq_index(ci);

                    let is_last_step = mx == 1;
                    let out_end = if is_last_step { trig_et } else { 0 };
                    self.note_end(t, out_end);
                    out.enq(
                        ChannelMessage::inner(
                            Data::Tile(Tile::from_scalar(c.init_value as i64)),
                            c.init_st,
                            out_end,
                            c.init_t_st,
                            *self.id.borrow(),
                        )
                        .with_thread(t),
                    );
                    // Step 0 of context `ctx` carries global index `0*S + ctx`.
                    if !c.emit_final {
                        if let Some(o) = out_ix {
                            o.enq(
                                ChannelMessage::inner(
                                    Data::Tile(Tile::from_scalar(ctx as i64)),
                                    c.init_st,
                                    out_end,
                                    c.init_t_st,
                                    *self.id.borrow(),
                                )
                                .with_thread(t),
                            );
                        }
                    }
                    self.mark_started(t);

                    self.extra.sel_max_idx.write(b, mx);
                    self.extra.sel_captured_et.write(b, trig_et);
                    self.extra.sel_truly_done.write(b, is_last_step && trig_et == 1);
                    self.extra.sel_idx.write(b, if is_last_step { 0 } else { 1 });
                    self.extra.sel_awaiting_discard.write(b, is_last_step);
                    self.extra.sel_out_ctx[t].write((ctx + 1) % s);
                } else {
                    let fi = fb_head[t].expect("selected thread has a feedback tile");
                    debug_assert_eq!(
                        self.extra.sel_fb_ctx[t].read(),
                        ctx,
                        "Select: forward step's feedback tile must be owned by the emitting context"
                    );
                    let msg = fb_buf[fi].clone();
                    let mx = self.extra.sel_max_idx.read(b);
                    let is_last_step = idx_now + 1 == mx;
                    if let ChannelMessageBody::Inner((d, st, _fb_end, t_st)) = &msg.body {
                        let captured_et = self.extra.sel_captured_et.read(b);
                        let out_end = if is_last_step { captured_et } else { 0 };
                        self.note_end(t, out_end);
                        out.enq(
                            ChannelMessage::inner(d.clone(), *st, out_end, *t_st, msg.id)
                                .with_thread(t),
                        );
                        // Context `ctx` at step `idx_now` carries global index
                        // `idx_now*S + ctx` -- a pure function of two values
                        // Select already tracks, which is why the BSV needs no
                        // new registers for this.
                        if !c.emit_final {
                            if let Some(o) = out_ix {
                                o.enq(
                                    ChannelMessage::inner(
                                        Data::Tile(Tile::from_scalar(
                                            (idx_now as i64) * (s as i64) + ctx as i64,
                                        )),
                                        *st,
                                        out_end,
                                        *t_st,
                                        msg.id,
                                    )
                                    .with_thread(t),
                                );
                            }
                        }
                        self.mark_started(t);
                    }
                    self.inputs[c.feedback_input_idx].deq_index(fi);
                    self.extra.sel_fb_ctx[t].write((self.extra.sel_fb_ctx[t].read() + 1) % s);

                    let captured_et = self.extra.sel_captured_et.read(b);
                    self.extra.sel_truly_done.write(b, is_last_step && captured_et == 1);
                    self.extra.sel_idx.write(b, if is_last_step { 0 } else { idx_now + 1 });
                    self.extra.sel_awaiting_discard.write(b, is_last_step);
                    self.extra.sel_out_ctx[t].write((ctx + 1) % s);
                }
            }
            // `TakeLast.bsv`: keep the tiles of the last LOGICAL tile on the
            // stream. A tile qualifies iff its `t_st >= rank`, an absolute
            // per-tile test like every other boundary-detecting operator's.
            // `t_st` closes logical levels only, so it is identical across
            // all the physical tiles of one logical tile -- which is the
            // set that must survive, since downtiling makes each physical tile an
            // independent loop carry. `st` cannot express that: it counts
            // physical rollovers, so it repeats within every step and the
            // final step's leading physical tiles look interior.
            Cfg::TakeLast(c) => {
                let out = &self.outputs[c.output_idx];
                let pick = self.pick_single(c.input_idx, |_t, m| {
                    let needs_out = match &m.body {
                        ChannelMessageBody::Inner((_, _, end, t_st)) => {
                            *end == 1 || *t_st >= c.rank
                        }
                        _ => false,
                    };
                    !needs_out || out.not_full()
                });
                let (t, idx, buf) = match pick {
                    Some(v) => v,
                    None => return,
                };
                let msg = &buf[idx];
                if let ChannelMessageBody::Inner((d, st, end, t_st)) = &msg.body {
                    self.note_end(t, *end);
                    if *end == 1 || *t_st >= c.rank {
                        out.enq(
                            ChannelMessage::inner(d.clone(), *st, *end, *t_st, msg.id)
                                .with_thread(t),
                        );
                    }
                    self.mark_started(t);
                    self.inputs[c.input_idx].deq_index(idx);
                }
            }
        }
    }

    fn name(&self) -> &str {
        "MetaUnit"
    }
}

impl MetaUnit {
    /// Round-robin a single input across two outputs in flip-flop order, per
    /// thread (each thread keeps its own A/B phase via `toggle[t]`).
    fn rotate(&self, in_idx: usize, out_idx: [usize; 2]) {
        let pick = self.pick_single(in_idx, |t, m| {
            let lane = self.toggle[t].read() as usize;
            self.outputs[out_idx[lane]].not_full() && matches!(m.body, ChannelMessageBody::Inner(_))
        });
        let (t, idx, buf) = match pick {
            Some(v) => v,
            None => return,
        };
        let lane = self.toggle[t].read() as usize;
        let mut msg = buf[idx].clone();
        if let ChannelMessageBody::Inner((_, _, end, _)) = &msg.body {
            self.note_end(t, *end);
        }
        msg.thread = t;
        self.outputs[out_idx[lane]].enq(msg);
        self.mark_started(t);
        self.inputs[in_idx].deq_index(idx);
        self.toggle[t].write(lane == 0);
    }

    fn rewrite_st(&self, in_idx: usize, out_idx: usize, f: impl Fn(u8) -> u8) {
        let out_ok = self.outputs[out_idx].not_full();
        let pick = self.pick_single(in_idx, |_t, m| {
            out_ok && matches!(m.body, ChannelMessageBody::Inner(_))
        });
        let (t, idx, buf) = match pick {
            Some(v) => v,
            None => return,
        };
        let msg = &buf[idx];
        if let ChannelMessageBody::Inner((d, st, end, t_st)) = &msg.body {
            self.note_end(t, *end);
            self.outputs[out_idx]
                .enq(ChannelMessage::inner(d.clone(), f(*st), *end, *t_st, msg.id).with_thread(t));
        }
        self.mark_started(t);
        self.inputs[in_idx].deq_index(idx);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::RepeatStaticConfig;
    use crate::compiler::elasticy::groups::adapters::Layer;
    use crate::compiler::elasticy::types::{ComputeType, StreamID};
    use bsv_runtime::{Commit, Simulation};

    fn gid() -> GlobalPortID {
        GlobalPortID {
            sid: StreamID { id: 0, compute_type: ComputeType::PMU },
            pid: 0,
        }
    }

    fn build(sim: &mut Simulation) -> (Rc<MetaUnit>, Layer, Layer) {
        let inputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo::<ChannelMessage>()).collect();
        let outputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo::<ChannelMessage>()).collect();
        let extra = MetaUnitExtra::new(sim);
        let unit = Rc::new(MetaUnit::new(
            sim.reg_bank::<u16, NUM_THREADS>(0),
            sim.reg_bank::<u16, NUM_THREADS>(0),
            sim.reg_bank::<bool, NUM_THREADS>(false),
            sim.reg_bank::<bool, NUM_THREADS>(true),
            extra,
            inputs.clone(),
            outputs.clone(),
            Rc::new(RefCell::new(Vec::new())),
            gid(),
        ));
        (unit, inputs, outputs)
    }

    /// Repeating a read-back token must mark every copy but the last
    /// `dealloc = false`, so only the final replay consumes the stored stream
    /// and terminates it.
    ///
    /// dfsim does this explicitly (`buffer.rs`'s `ref_message_for_repeat`:
    /// `if last { rr.dealloc = base.dealloc } else { rr.dealloc = false }`).
    /// `RepeatRef` already matches; `RepeatStatic` forwarded the payload with
    /// `d.clone()`, so every copy inherited `dealloc = true` -- the first read
    /// would consume the stream and the remaining copies would replay nothing.
    #[test]
    fn repeat_static_clears_dealloc_on_all_but_the_last_copy() {
        let mut sim = Simulation::new();
        let (unit, inputs, outputs) = build(&mut sim);
        unit.reconfigure(Some(Cfg::RepeatStatic(RepeatStaticConfig {
            input_idx: 0,
            output_idx: 0,
            num_repeats: 3,
        })));
        sim.add_module(unit.clone());

        // A deallocating read-back token.
        inputs[0].enq(ChannelMessage::inner(Data::Ref((7, true)), 1, 1, 0, gid()));
        inputs[0].commit();

        let mut seen = Vec::new();
        for _ in 0..40 {
            sim.run(1);
            if outputs[0].not_empty() {
                seen.push(outputs[0].first());
                outputs[0].deq();
                outputs[0].commit();
            }
        }
        assert_eq!(seen.len(), 3, "three copies for num_repeats=3");
        let deallocs: Vec<bool> = seen
            .iter()
            .map(|m| match &m.body {
                ChannelMessageBody::Inner((Data::Ref(r), _, _, _)) => r.1,
                other => panic!("expected a Ref, got {other:?}"),
            })
            .collect();
        assert_eq!(
            deallocs,
            vec![false, false, true],
            "only the last copy may deallocate; got {deallocs:?}"
        );
    }

    // -------------------- Select / TakeLast --------------------
    //
    // Ports for `Select`: trigger=0, ctr_max=1, feedback=2, output=3
    // (`NUM_PORTS == 4`). Ports for `TakeLast`: input=0, output=1.
    //
    // Default `build()` FIFOs are depth 2 (`bsv_runtime`'s `DEFAULT_DEPTH`),
    // too shallow to preload a whole multi-tile stream at once the way these
    // tests want to (mirroring the DAM reference tests in `select.rs`/
    // `take_last.rs`, which hand a whole stream to a `GeneratorContext` up
    // front) -- so these use wider FIFOs and preload everything before
    // running, then drain the output afterward.
    mod select_take_last {
        use super::*;
        use crate::compiler::elasticy::configs::{SelectConfig, TakeLastConfig};

        fn build_wide(sim: &mut Simulation, cap: usize) -> (Rc<MetaUnit>, Layer, Layer) {
            let inputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo_with_capacity(cap)).collect();
            let outputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo_with_capacity(cap)).collect();
            let extra = MetaUnitExtra::new(sim);
            let unit = Rc::new(MetaUnit::new(
                sim.reg_bank::<u16, NUM_THREADS>(0),
                sim.reg_bank::<u16, NUM_THREADS>(0),
                sim.reg_bank::<bool, NUM_THREADS>(false),
                sim.reg_bank::<bool, NUM_THREADS>(true),
                extra,
                inputs.clone(),
                outputs.clone(),
                Rc::new(RefCell::new(Vec::new())),
                gid(),
            ));
            (unit, inputs, outputs)
        }

        fn tile_msg(data: i64, end: u8) -> ChannelMessage {
            ChannelMessage::inner(Data::Tile(Tile::from_scalar(data)), 0, end, 0, gid())
        }

        /// Preload every message of `stream` onto `port` at once (the wide
        /// FIFOs from [`build_wide`] have plenty of room), each committed
        /// immediately so it's visible from cycle 0.
        fn preload(port: &Fifo<ChannelMessage>, stream: Vec<ChannelMessage>) {
            for m in stream {
                port.enq(m);
                port.commit();
            }
        }

        /// Run until `outputs[port]` has produced `n` real `(data, end)`
        /// pairs (or `max_cycles` elapses -- a bug that stalls forever fails
        /// loudly instead of hanging the test).
        fn drain(outputs: &Layer, port: usize, sim: &mut Simulation, n: usize) -> Vec<(i64, u8)> {
            let mut got = Vec::new();
            for _ in 0..n {
                let progressed = sim.run_until(2000, || outputs[port].not_empty());
                assert!(progressed, "timed out waiting for output #{}", got.len());
                let msg = outputs[port].first();
                outputs[port].deq();
                outputs[port].commit();
                match msg.body {
                    ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
                        got.push((t.vals[0], end));
                    }
                    other => panic!("expected an Inner Tile, got {other:?}"),
                }
            }
            got
        }

        /// `ctr_max=4`, single (final) invocation: forwards init then 3 real
        /// feedback values, the last one closing with the inline end flag --
        /// mirrors `select.rs`'s test of the same name, minus DAM's separate
        /// terminal `Message::End` (rustsim's end token is inline on the
        /// real last tile itself, not a 5th message).
        #[test]
        fn select_forwards_init_then_feedback_and_ends_on_final_trigger() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::Select(SelectConfig {
                emit_final: false,
                ragged_tile_fold: 0,
                trigger_input_idx: 0,
                ctr_max_input_idx: 1,
                feedback_input_idx: 2,
                output_idx: 3,
                init_value: 100,
                init_st: 0,
                init_t_st: 0,
                num_contexts: 1,
                index_output_idx: None,
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], vec![tile_msg(0, 1)]); // one trigger, final
            preload(&inputs[1], vec![tile_msg(4, 0)]); // ctr_max = 4
            // 3 real reads (steps 1..3) + 1 extra fold (the discard).
            preload(&inputs[2], vec![tile_msg(1, 0), tile_msg(2, 0), tile_msg(3, 0), tile_msg(999, 0)]);

            let got = drain(&outputs, 3, &mut sim, 4);
            assert_eq!(
                got,
                vec![(100, 0), (1, 0), (2, 0), (3, 1)],
                "init then 3 real feedback values, last one closes the stream"
            );
            sim.run(5); // let the trailing discard actually happen
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[3].not_empty(), "no extra output beyond the 4 real tiles");
        }

        /// `ctr_max=1`, single (final) invocation: the seed is the real last
        /// step, so it alone carries the end flag -- but a real upstream
        /// fold still leaves one extra `feedback` tile to discard even
        /// though `Select` never reads `feedback` for stepping at all.
        /// Mirrors `select.rs`'s test of the same name.
        #[test]
        fn select_singleton_still_discards_one_extra_fold_on_final_trigger() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::Select(SelectConfig {
                emit_final: false,
                ragged_tile_fold: 0,
                trigger_input_idx: 0,
                ctr_max_input_idx: 1,
                feedback_input_idx: 2,
                output_idx: 3,
                init_value: 42,
                init_st: 0,
                init_t_st: 0,
                num_contexts: 1,
                index_output_idx: None,
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], vec![tile_msg(0, 1)]);
            preload(&inputs[1], vec![tile_msg(1, 0)]);
            preload(&inputs[2], vec![tile_msg(999, 0)]); // the one extra fold to discard

            let got = drain(&outputs, 3, &mut sim, 1);
            assert_eq!(got, vec![(42, 1)], "the seed alone, closing the stream");
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[3].not_empty());
        }

        /// Two invocations off one static config: the first (not final)
        /// leaves its own real steps open (`end=0` throughout) and still
        /// discards its extra fold before the second invocation's trigger
        /// is even read; the second (final) invocation closes on its own
        /// real last step. Mirrors `select.rs`'s test of the same name.
        #[test]
        fn select_runs_multiple_invocations_ending_only_on_the_final_trigger() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::Select(SelectConfig {
                emit_final: false,
                ragged_tile_fold: 0,
                trigger_input_idx: 0,
                ctr_max_input_idx: 1,
                feedback_input_idx: 2,
                output_idx: 3,
                init_value: 100,
                init_st: 0,
                init_t_st: 0,
                num_contexts: 1,
                index_output_idx: None,
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], vec![tile_msg(0, 0), tile_msg(0, 1)]); // inv1 not final, inv2 final
            preload(&inputs[1], vec![tile_msg(3, 0), tile_msg(3, 0)]); // ctr_max=3 both times
            // ctr_max=3: each invocation needs 2 real feedback tiles (steps
            // 1,2) + 1 extra fold to discard = 6 total.
            preload(
                &inputs[2],
                vec![
                    tile_msg(200, 0), tile_msg(300, 0), tile_msg(999, 0), // inv1
                    tile_msg(400, 0), tile_msg(500, 0), tile_msg(888, 0), // inv2
                ],
            );

            let got = drain(&outputs, 3, &mut sim, 6);
            assert_eq!(
                got,
                vec![(100, 0), (200, 0), (300, 0), (100, 0), (400, 0), (500, 1)],
                "inv1 stays open throughout; inv2 closes on its own real last step"
            );
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[3].not_empty());
        }

        /// The direct proof this is genuinely dynamic, not just
        /// wired-but-fixed: two invocations off the SAME `Select` config
        /// with DIFFERENT trip counts (4 then 2), each delivered via its own
        /// `ctr_max` tile. Mirrors `select.rs`'s test of the same name.
        #[test]
        fn select_handles_different_trip_counts_across_invocations() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::Select(SelectConfig {
                emit_final: false,
                ragged_tile_fold: 0,
                trigger_input_idx: 0,
                ctr_max_input_idx: 1,
                feedback_input_idx: 2,
                output_idx: 3,
                init_value: 100,
                init_st: 0,
                init_t_st: 0,
                num_contexts: 1,
                index_output_idx: None,
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], vec![tile_msg(0, 0), tile_msg(0, 1)]);
            preload(&inputs[1], vec![tile_msg(4, 0), tile_msg(2, 0)]);
            preload(
                &inputs[2],
                vec![
                    tile_msg(10, 0), tile_msg(20, 0), tile_msg(30, 0), tile_msg(999, 0), // inv1 (ctr_max=4)
                    tile_msg(40, 0), tile_msg(888, 0),                                   // inv2 (ctr_max=2)
                ],
            );

            let got = drain(&outputs, 3, &mut sim, 6);
            assert_eq!(
                got,
                vec![(100, 0), (10, 0), (20, 0), (30, 0), (100, 0), (40, 1)],
                "inv1 (ctr_max=4) then inv2 (ctr_max=2), each with its own trip count"
            );
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[3].not_empty());
        }

        /// Shared driver for the multi-context tests below: configures a
        /// `Select` with `num_contexts` contexts, preloads the three input
        /// streams, drains `n_out` outputs, runs a few settling cycles for
        /// trailing discards, and asserts full quiescence.
        #[allow(clippy::too_many_arguments)]
        fn run_select_contexts(
            num_contexts: u16,
            triggers: Vec<ChannelMessage>,
            ctr_maxes: Vec<ChannelMessage>,
            feedback: Vec<ChannelMessage>,
            init_value: u16,
            n_out: usize,
        ) -> Vec<(i64, u8)> {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 32);
            unit.reconfigure(Some(Cfg::Select(SelectConfig {
                emit_final: false,
                ragged_tile_fold: 0,
                trigger_input_idx: 0,
                ctr_max_input_idx: 1,
                feedback_input_idx: 2,
                output_idx: 3,
                init_value,
                init_st: 0,
                init_t_st: 0,
                num_contexts,
                index_output_idx: None,
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], triggers);
            preload(&inputs[1], ctr_maxes);
            preload(&inputs[2], feedback);

            let got = drain(&outputs, 3, &mut sim, n_out);
            sim.run(20); // let trailing stale-fold discards happen
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[3].not_empty(), "no output beyond the {n_out} real tiles");
            assert!(!inputs[2].not_empty(), "all feedback (incl. stale folds) consumed");
            got
        }

        // ============ GH#3 / M2: per-step index port ============

        /// The index port, on the cycle-level mirror of `Select.bsv`.
        ///
        /// S=2, ctr_max=3, one invocation per context: the data stream is
        /// `[init, init, fb0, fb1, fb2, fb3]` and the index stream must be
        /// `[0,1,2,3,4,5]` -- context `c` at step `k` carrying global index
        /// `k*S + c`. Deliberately multi-context: at S=1 the index collapses
        /// to a plain step counter and a wrong implementation still looks
        /// right, the same degeneracy that hid a chunking bug before.
        #[test]
        fn select_index_port_emits_global_strided_index() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 32);
            unit.reconfigure(Some(Cfg::Select(SelectConfig {
                emit_final: false,
                ragged_tile_fold: 0,
                trigger_input_idx: 0,
                ctr_max_input_idx: 1,
                feedback_input_idx: 2,
                output_idx: 3,
                init_value: 100,
                init_st: 0,
                init_t_st: 0,
                num_contexts: 2,
                index_output_idx: Some(2),
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], vec![tile_msg(0, 0), tile_msg(0, 1)]);
            preload(&inputs[1], vec![tile_msg(3, 0), tile_msg(3, 0)]);
            preload(&inputs[2], vec![
                tile_msg(10, 0), tile_msg(20, 0), tile_msg(30, 0),
                tile_msg(40, 0), tile_msg(998, 0), tile_msg(999, 0),
            ]);

            // Drain the two ports in lockstep: the unit only fires a step
            // when BOTH have room, so draining one to completion first would
            // stall on the other's depth rather than test anything.
            let mut data = Vec::new();
            let mut index = Vec::new();
            for i in 0..6 {
                assert!(
                    sim.run_until(2000, || outputs[3].not_empty() && outputs[2].not_empty()),
                    "timed out waiting for paired output #{i}"
                );
                for (port, sink) in [(3usize, &mut data), (2usize, &mut index)] {
                    let msg = outputs[port].first();
                    outputs[port].deq();
                    outputs[port].commit();
                    match msg.body {
                        ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
                            sink.push((t.vals[0], end))
                        }
                        other => panic!("expected an Inner Tile, got {other:?}"),
                    }
                }
            }

            assert_eq!(
                data,
                vec![(100, 0), (100, 0), (10, 0), (20, 0), (30, 0), (40, 1)],
                "data stream must be unchanged by the presence of the index port"
            );
            assert_eq!(
                index.iter().map(|(v, _)| *v).collect::<Vec<i64>>(),
                vec![0, 1, 2, 3, 4, 5],
                "context c at step k must carry global index k*S + c"
            );
            // End markers must line up too, or a downstream zip sees the two
            // streams close at different points.
            assert_eq!(
                data.iter().map(|(_, e)| *e).collect::<Vec<u8>>(),
                index.iter().map(|(_, e)| *e).collect::<Vec<u8>>(),
                "index end-tokens must mirror the data port's"
            );

            sim.run(20);
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[3].not_empty(), "no data beyond the 6 real tiles");
            assert!(!outputs[2].not_empty(), "no index beyond the 6 real tiles");
        }

        /// Backpressure on the INDEX port alone must stall the whole step,
        /// not just that port. If the unit emitted data anyway, the streams
        /// would drift apart by one and a downstream zip would pair index
        /// `k` with data `k+1` -- silently wrong, then wedged.
        ///
        /// Needs a SHALLOW index port against DEEP inputs, so it builds its
        /// own unit rather than using `build_wide` (one capacity for every
        /// port -- preloading more messages than that overflows the input).
        #[test]
        fn select_index_port_backpressure_stalls_the_data_port_too() {
            let mut sim = Simulation::new();
            const IX: usize = 2;
            const IX_CAP: usize = 2;
            let inputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo_with_capacity(16)).collect();
            let outputs: Vec<_> = (0..NUM_PORTS)
                .map(|i| sim.fifo_with_capacity(if i == IX { IX_CAP } else { 16 }))
                .collect();
            let extra = MetaUnitExtra::new(&mut sim);
            let unit = Rc::new(MetaUnit::new(
                sim.reg_bank::<u16, NUM_THREADS>(0),
                sim.reg_bank::<u16, NUM_THREADS>(0),
                sim.reg_bank::<bool, NUM_THREADS>(false),
                sim.reg_bank::<bool, NUM_THREADS>(true),
                extra,
                inputs.clone(),
                outputs.clone(),
                Rc::new(RefCell::new(Vec::new())),
                gid(),
            ));
            unit.reconfigure(Some(Cfg::Select(SelectConfig {
                emit_final: false,
                ragged_tile_fold: 0,
                trigger_input_idx: 0,
                ctr_max_input_idx: 1,
                feedback_input_idx: 2,
                output_idx: 3,
                init_value: 100,
                init_st: 0,
                init_t_st: 0,
                num_contexts: 1,
                index_output_idx: Some(IX),
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], vec![tile_msg(0, 1)]);
            preload(&inputs[1], vec![tile_msg(8, 0)]);
            preload(&inputs[2], (0..8).map(|i| tile_msg(10 + i, 0)).collect());

            // Drain ONLY the data port. Once the index port is full the unit
            // must stop, so the data port cannot run away from it.
            let mut n_data = 0;
            for _ in 0..60 {
                sim.run(1);
                if outputs[3].not_empty() {
                    outputs[3].deq();
                    outputs[3].commit();
                    n_data += 1;
                }
            }
            assert!(
                n_data <= IX_CAP + 1,
                "with the index port capped at {IX_CAP}, the data port emitted \
                 {n_data} tiles -- the ports must advance together, or a \
                 downstream zip pairs index k with data k+1"
            );
            assert!(
                n_data >= 1,
                "expected SOME progress before the index port filled, got {n_data}"
            );
        }

        /// S=2 contexts, one invocation each, ctr_max=3: output position p
        /// belongs to context p mod 2, feedback tile k is the fold of
        /// output k -- expected `[init, init, fb0, fb1, fb2, fb3]`, with
        /// fb4/fb5 (each context's stale final fold) discarded at the
        /// drain. Mirrors the dfsim `select.rs` test of the same name; the
        /// single-context chaining would have produced
        /// `[init, fb0, fb1, init, fb3, fb4]` (the §5 physical tile mixing bug).
        #[test]
        fn select_two_contexts_interleave_round_robin() {
            let got = run_select_contexts(
                2,
                vec![tile_msg(0, 0), tile_msg(0, 1)],
                vec![tile_msg(3, 0), tile_msg(3, 0)],
                vec![
                    tile_msg(10, 0), tile_msg(20, 0), tile_msg(30, 0),
                    tile_msg(40, 0), tile_msg(998, 0), tile_msg(999, 0),
                ],
                100,
                6,
            );
            assert_eq!(
                got,
                vec![(100, 0), (100, 0), (10, 0), (20, 0), (30, 0), (40, 1)],
                "round-robin interleave; the final trigger's end flag rides the last real step"
            );
        }

        /// S=2 contexts, TWO rounds each (4 triggers), ctr_max=2: exercises
        /// the mid-schedule stale-fold discard (each context clears its
        /// previous invocation's extra fold, in feedback-FIFO order, before
        /// its next step 0 fires). fb2/fb3 (round-0 stales) and fb6/fb7
        /// (round-1 stales) discarded; fb4/fb5 forwarded. Mirrors the
        /// dfsim test of the same name.
        #[test]
        fn select_two_contexts_discard_stale_folds_between_rounds() {
            let got = run_select_contexts(
                2,
                vec![tile_msg(0, 0), tile_msg(0, 0), tile_msg(0, 0), tile_msg(0, 1)],
                vec![tile_msg(2, 0); 4],
                vec![
                    tile_msg(0, 0), tile_msg(1, 0), tile_msg(902, 0), tile_msg(903, 0),
                    tile_msg(4, 0), tile_msg(5, 0), tile_msg(906, 0), tile_msg(907, 0),
                ],
                100,
                8,
            );
            assert_eq!(
                got,
                vec![
                    (100, 0), (100, 0), (0, 0), (1, 0),
                    (100, 0), (100, 0), (4, 0), (5, 1),
                ],
            );
        }

        /// S=2, ctr_max=1: every step 0 is also a real last step; both
        /// contexts' single folds are stale (discarded), and the end flag
        /// rides the second context's (only) output.
        #[test]
        fn select_two_contexts_singleton_invocations() {
            let got = run_select_contexts(
                2,
                vec![tile_msg(0, 0), tile_msg(0, 1)],
                vec![tile_msg(1, 0), tile_msg(1, 0)],
                vec![tile_msg(901, 0), tile_msg(902, 0)],
                42,
                2,
            );
            assert_eq!(got, vec![(42, 0), (42, 1)]);
        }

        /// `TakeLast` keeps only the tile that already carries the real
        /// inline end token; everything before it is silently dropped.
        /// Mirrors `take_last.rs`'s `keeps_only_the_final_real_tile`.
        #[test]
        fn take_last_keeps_only_the_final_real_tile() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::TakeLast(TakeLastConfig {
                input_idx: 0,
                output_idx: 1,
                rank: 1,
            })));
            sim.add_module(unit.clone());

            preload(
                &inputs[0],
                vec![
                    tile_msg(10, 0), tile_msg(11, 0), tile_msg(12, 0), tile_msg(13, 1),
                ],
            );

            let got = drain(&outputs, 1, &mut sim, 1);
            assert_eq!(got, vec![(13, 1)], "only the final, end-carrying tile is forwarded");
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[1].not_empty(), "every earlier tile was dropped, not forwarded");
        }

        /// A one-tile stream: that tile already carries the end flag, so
        /// it's forwarded (there's nothing to drop). Mirrors `take_last.rs`'s
        /// `singleton_stream_forwards_its_one_tile`.
        #[test]
        fn take_last_singleton_stream_forwards_its_one_tile() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::TakeLast(TakeLastConfig {
                input_idx: 0,
                output_idx: 1,
                rank: 1,
            })));
            sim.add_module(unit.clone());

            preload(&inputs[0], vec![tile_msg(42, 1)]);

            let got = drain(&outputs, 1, &mut sim, 1);
            assert_eq!(got, vec![(42, 1)]);
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
        }

        /// A 3-invocation Scan fold output (4 single-tile steps each): each
        /// invocation's final step closes a logical level (`t_st` 1) and the
        /// global end closes one deeper, so one tile per invocation comes
        /// out. `st` is uniform here to show the verdict does not depend on
        /// it. Mirrors `take_last.rs`'s
        /// `keeps_the_final_tile_of_each_invocation`; this is the
        /// multi-invocation decode-layer shape where the old only-on-end
        /// behavior emitted 1 of 3 and starved downstream.
        #[test]
        fn take_last_keeps_the_final_tile_of_each_invocation() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::TakeLast(TakeLastConfig {
                input_idx: 0,
                output_idx: 1,
                rank: 1,
            })));
            sim.add_module(unit.clone());

            let tile_msg_t_st = |data: i64, t_st: u8, end: u8| {
                ChannelMessage::inner(Data::Tile(Tile::from_scalar(data)), 2, end, t_st, gid())
            };
            preload(
                &inputs[0],
                vec![
                    tile_msg_t_st(10, 0, 0), tile_msg_t_st(11, 0, 0), tile_msg_t_st(12, 0, 0), tile_msg_t_st(13, 1, 0),
                    tile_msg_t_st(20, 0, 0), tile_msg_t_st(21, 0, 0), tile_msg_t_st(22, 0, 0), tile_msg_t_st(23, 1, 0),
                    tile_msg_t_st(30, 0, 0), tile_msg_t_st(31, 0, 0), tile_msg_t_st(32, 0, 0), tile_msg_t_st(33, 2, 1),
                ],
            );

            let got = drain(&outputs, 1, &mut sim, 3);
            assert_eq!(
                got,
                vec![(13, 0), (23, 0), (33, 1)],
                "one tile per invocation, end flag only on the global last"
            );
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[1].not_empty(), "interior tiles were dropped, not forwarded");
        }

        /// A downtiled multi-context Scan output (`out_shape (1,3,2,2)`):
        /// every step's 2x2 logical tile arrives as 4 physical tiles,
        /// one per control context, so `st` repeats 0,1,0,2 within each step
        /// while `t_st` stays constant across the step. All four physical tiles of
        /// the final step must come out, since each is an independent loop
        /// carry. Judging by `st` instead read the interior drops as six
        /// invocation closes and over-fed a writer expecting four, which is
        /// what deadlocked flash attention's `multictx_s4`. Mirrors
        /// `take_last.rs`'s `keeps_every_physical_tile_of_the_final_logical_tile`.
        #[test]
        fn take_last_keeps_every_physical_tile_of_the_final_logical_tile() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::TakeLast(TakeLastConfig {
                input_idx: 0,
                output_idx: 1,
                rank: 1,
            })));
            sim.add_module(unit.clone());

            let sub = |data: i64, st: u8, t_st: u8, end: u8| {
                ChannelMessage::inner(Data::Tile(Tile::from_scalar(data)), st, end, t_st, gid())
            };
            preload(
                &inputs[0],
                vec![
                    sub(10, 0, 0, 0), sub(11, 1, 0, 0), sub(12, 0, 0, 0), sub(13, 2, 0, 0),
                    sub(20, 0, 0, 0), sub(21, 1, 0, 0), sub(22, 0, 0, 0), sub(23, 2, 0, 0),
                    sub(30, 0, 2, 0), sub(31, 1, 2, 0), sub(32, 0, 2, 0), sub(33, 4, 2, 1),
                ],
            );

            let got = drain(&outputs, 1, &mut sim, 4);
            assert_eq!(
                got,
                vec![(30, 0), (31, 0), (32, 0), (33, 1)],
                "the final logical tile's 4 physical tiles, end flag only on the last"
            );
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
            assert!(!outputs[1].not_empty(), "no interior physical tile leaked out");
        }

        /// Rustsim's inline-end model has no separate "empty stream" case
        /// the way DAM's terminal-`Message::End`-only model does (see
        /// `take_last.rs`'s `empty_stream_forwards_only_end`) -- there is no
        /// message at all without a real tile riding along, so the closest
        /// analogue is a stream whose only tile is a non-`Tile` end marker
        /// (`Data::EndToken`, as synthesized elsewhere in this file for
        /// genuinely empty upstream inputs -- see e.g. `Cfg::RepeatRef`).
        /// The end-carrying rule is data-kind-agnostic, so it's still
        /// forwarded verbatim.
        #[test]
        fn take_last_forwards_a_bare_end_token_when_upstream_was_empty() {
            let mut sim = Simulation::new();
            let (unit, inputs, outputs) = build_wide(&mut sim, 16);
            unit.reconfigure(Some(Cfg::TakeLast(TakeLastConfig {
                input_idx: 0,
                output_idx: 1,
                rank: 1,
            })));
            sim.add_module(unit.clone());

            inputs[0].enq(ChannelMessage::inner(Data::EndToken, 0, 1, 0, gid()));
            inputs[0].commit();

            let progressed = sim.run_until(2000, || outputs[1].not_empty());
            assert!(progressed, "timed out waiting for the forwarded end token");
            let msg = outputs[1].first();
            outputs[1].deq();
            outputs[1].commit();
            assert!(
                matches!(msg.body, ChannelMessageBody::Inner((Data::EndToken, _, 1, _))),
                "expected the bare end token forwarded verbatim, got {:?}",
                msg.body
            );
            sim.run(5);
            assert!(unit.all_outputs_end_token_dequeued());
        }
    }
}
