//! `ReconfigurableScalarUnit` (`src/SCU/elements/ReconfigurableScalarUnit.bsv`).
//!
//! Element-wise compute element: selects one of UnaryMap / BinaryMap / Accum and
//! routes its logical ports to the physical input/output FIFO vectors. End-token
//! completion is tracked so the group can detect "done".
//!
//! Multithreading: the accumulator and end-token state are banked per thread.
//! Each cycle the element computes which threads can make progress on the
//! configured operator, asks its [`SchedulerPolicy`] which one to run, and
//! services that thread's head-most message using that thread's register bank.

use super::super::configs::{compute_binary, compute_unary, ReconfigurableComputeUnitConfig};
use super::super::params::{NUM_PORTS, NUM_THREADS};
use super::super::threading::head_per_thread;
use super::super::types::{ChannelMessage, ChannelMessageBody, Data, GlobalPortID, Tile};
use bsv_runtime::{Availability, Fifo, Module, Reg, RoundRobin, SchedulerPolicy, ThreadId};
use std::cell::RefCell;
use std::rc::Rc;

/// Physical ports the currently-selected operator actually claims, as either
/// an input or an output -- see `super::super::elements::meta::claimed_ports`'s doc
/// for why every other port needs generic passthrough instead of stalling,
/// and why output claims are also exempted from it.
fn claimed_ports(cfg: &ReconfigurableComputeUnitConfig) -> [bool; NUM_PORTS] {
    let mut claimed = [false; NUM_PORTS];
    let mut mark = |i: usize| {
        if i < NUM_PORTS {
            claimed[i] = true;
        }
    };
    match cfg {
        ReconfigurableComputeUnitConfig::UnaryMap(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        ReconfigurableComputeUnitConfig::BinaryMap(c) => {
            c.input_idx.iter().for_each(|&i| mark(i));
            mark(c.output_idx);
        }
        ReconfigurableComputeUnitConfig::Accum(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        ReconfigurableComputeUnitConfig::AccumBigTile(c) => {
            mark(c.input_idx);
            mark(c.partial_input_idx);
            mark(c.partial_output_idx);
            mark(c.output_idx);
        }
    }
    claimed
}

pub struct ScalarUnit {
    cfg: RefCell<Option<ReconfigurableComputeUnitConfig>>,
    acc: [Rc<Reg<Option<Tile>>>; NUM_THREADS],
    /// True once the configured operator's end token has been emitted, per thread.
    end_seen: [Rc<Reg<bool>>; NUM_THREADS],
    /// True once a thread has been serviced at least once. A thread that never
    /// receives traffic stays unstarted and so never blocks completion.
    started: RefCell<[bool; NUM_THREADS]>,
    inputs: Vec<Rc<Fifo<ChannelMessage>>>,
    outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    id: RefCell<GlobalPortID>,
    policy: Box<dyn SchedulerPolicy>,
}

impl ScalarUnit {
    pub fn new(
        acc: [Rc<Reg<Option<Tile>>>; NUM_THREADS],
        end_seen: [Rc<Reg<bool>>; NUM_THREADS],
        inputs: Vec<Rc<Fifo<ChannelMessage>>>,
        outputs: Vec<Rc<Fifo<ChannelMessage>>>,
        id: GlobalPortID,
    ) -> Self {
        ScalarUnit {
            cfg: RefCell::new(None),
            acc,
            end_seen,
            started: RefCell::new([false; NUM_THREADS]),
            inputs,
            outputs,
            id: RefCell::new(id),
            policy: Box::new(RoundRobin::new()),
        }
    }

    /// Retag which `GlobalPortID` this unit's own generated messages carry,
    /// and which stream ID a passed-through message must match to be
    /// eligible -- mirrors `MetaUnit::set_id`.
    pub fn set_id(&self, id: GlobalPortID) {
        *self.id.borrow_mut() = id;
    }

    pub fn reconfigure(&self, cfg: Option<ReconfigurableComputeUnitConfig>) {
        let selected = cfg.is_some();
        *self.cfg.borrow_mut() = cfg;
        for t in 0..NUM_THREADS {
            self.acc[t].force(None);
            // NOT_SELECTED elements are "done" by definition (nothing to drain).
            self.end_seen[t].force(!selected);
        }
        *self.started.borrow_mut() = [false; NUM_THREADS];
    }

    /// Done iff: NOT_SELECTED (nothing to drain), or the element has begun
    /// processing and every thread that started has seen its end token. The
    /// `started` requirement keeps a freshly-configured element "not done" until
    /// its stream arrives (matching the single-thread end-token semantics);
    /// threads that never receive traffic do not block completion.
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

    fn emit(&self, t: ThreadId, out_idx: usize, msg: ChannelMessage) {
        if let ChannelMessageBody::Inner((_, _, end, _)) = &msg.body {
            if *end == 1 {
                self.end_seen[t].write(true);
            }
        }
        self.outputs[out_idx].enq(msg);
    }
}

impl Module for ScalarUnit {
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
                    if *end == 1 {
                        self.end_seen[msg.thread].write(true);
                    }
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
            ReconfigurableComputeUnitConfig::UnaryMap(c) => {
                let inp = &self.inputs[c.input_idx];
                let out = &self.outputs[c.output_idx];
                let buf = inp.buffered();
                let head = head_per_thread(&buf);
                let mut avail = Availability::none();
                if out.not_full() {
                    for t in 0..NUM_THREADS {
                        if let Some(i) = head[t] {
                            if matches!(buf[i].body, ChannelMessageBody::Inner(_)) {
                                avail.set(t);
                            }
                        }
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let idx = head[t].expect("selected thread has a head message");
                let msg = &buf[idx];
                if let ChannelMessageBody::Inner((Data::Tile(tile), st, end, t_st)) = &msg.body {
                    let r = compute_unary(tile, c.opc);
                    self.emit(
                        t,
                        c.output_idx,
                        ChannelMessage::inner(Data::Tile(r), *st, *end, *t_st, msg.id)
                            .with_thread(t),
                    );
                }
                self.mark_started(t);
                inp.deq_index(idx);
            }
            ReconfigurableComputeUnitConfig::BinaryMap(c) => {
                let a = &self.inputs[c.input_idx[0]];
                let b = &self.inputs[c.input_idx[1]];
                let out = &self.outputs[c.output_idx];
                let buf_a = a.buffered();
                let buf_b = b.buffered();
                let head_a = head_per_thread(&buf_a);
                let head_b = head_per_thread(&buf_b);
                let mut avail = Availability::none();
                if out.not_full() {
                    for t in 0..NUM_THREADS {
                        if head_a[t].is_some() && head_b[t].is_some() {
                            avail.set(t);
                        }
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
                    ChannelMessageBody::Inner((Data::Tile(ta), sta, ea, t_st_a)),
                    ChannelMessageBody::Inner((Data::Tile(tb), _stb, _eb, _t_st_b)),
                ) = (&ma.body, &mb.body)
                {
                    let r = compute_binary(ta, tb, c.opc);
                    self.emit(
                        t,
                        c.output_idx,
                        ChannelMessage::inner(Data::Tile(r), *sta, *ea, *t_st_a, ma.id)
                            .with_thread(t),
                    );
                }
                self.mark_started(t);
                a.deq_index(ia);
                b.deq_index(ib);
            }
            ReconfigurableComputeUnitConfig::Accum(c) => {
                let inp = &self.inputs[c.input_idx];
                let out = &self.outputs[c.output_idx];
                let buf = inp.buffered();
                let head = head_per_thread(&buf);
                let mut avail = Availability::none();
                for t in 0..NUM_THREADS {
                    if let Some(i) = head[t] {
                        if let ChannelMessageBody::Inner((Data::Tile(_), st, _, _)) = &buf[i].body {
                            if *st < c.rank || out.not_full() {
                                avail.set(t);
                            }
                        }
                    }
                }
                let t = match self.policy.select(&avail) {
                    Some(t) => t,
                    None => return,
                };
                let idx = head[t].expect("selected thread has a head message");
                let msg = &buf[idx];
                let (in_tile, st, end, t_st) = match &msg.body {
                    ChannelMessageBody::Inner((Data::Tile(tile), st, end, t_st)) => {
                        (tile.clone(), *st, *end, *t_st)
                    }
                    _ => unreachable!("availability only marks Inner tile messages"),
                };
                let new_acc = match self.acc[t].read() {
                    Some(prev) => compute_binary(&prev, &in_tile, c.opc),
                    None => in_tile,
                };
                self.mark_started(t);
                if st >= c.rank {
                    // Output room guaranteed by the availability check.
                    self.emit(
                        t,
                        c.output_idx,
                        ChannelMessage::inner(Data::Tile(new_acc), st - c.rank, end, t_st, msg.id)
                            .with_thread(t),
                    );
                    self.acc[t].write(None);
                    inp.deq_index(idx);
                } else {
                    self.acc[t].write(Some(new_acc));
                    inp.deq_index(idx);
                }
            }
            ReconfigurableComputeUnitConfig::AccumBigTile(_) => {
                // PMU-backed; modelled in the SMU subsystem todo.
            }
        }
    }

    fn name(&self) -> &str {
        "ScalarUnit"
    }
}
