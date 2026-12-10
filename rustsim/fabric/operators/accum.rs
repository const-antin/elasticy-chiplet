//! `mkAccum` (`src/SCU/Operators/Accum.bsv`) — reduction accumulator.
//!
//! Accumulates tiles with a binary op until the incoming stop token reaches the
//! configured `rank`, then emits the accumulated result (with stop token
//! `st - rank`, preserving the end token) and clears the accumulator.
//!
//! Wire-free restructuring: the BSV `run_accum`/`update_acc` rules + the
//! `send`/`recv` commit handshake collapse into a single `eval` over an input
//! and an output FIFO. An output element appears in the output FIFO one cycle
//! after the triggering input is consumed (the added latency we allow for).
//!
//! Multithreading: the accumulator is banked per thread (`acc[t]`). Each cycle
//! the operator finds which threads have a buffered tile to service (and room to
//! emit when they would complete a reduction), asks its [`SchedulerPolicy`]
//! which thread to run, then accumulates into that thread's bank and services
//! that thread's head-most message.

use super::super::configs::{compute_binary, AccumulateConfig};
use super::super::params::NUM_THREADS;
use super::super::threading::head_per_thread;
use super::super::types::{ChannelMessage, ChannelMessageBody, Data, Tile};
use bsv_runtime::{Availability, Fifo, Module, Reg, RoundRobin, SchedulerPolicy};
use std::cell::RefCell;
use std::rc::Rc;

pub struct Accum {
    cfg: RefCell<Option<AccumulateConfig>>,
    acc: [Rc<Reg<Option<Tile>>>; NUM_THREADS],
    inp: Rc<Fifo<ChannelMessage>>,
    out: Rc<Fifo<ChannelMessage>>,
    policy: Box<dyn SchedulerPolicy>,
}

impl Accum {
    pub fn new(
        acc: [Rc<Reg<Option<Tile>>>; NUM_THREADS],
        inp: Rc<Fifo<ChannelMessage>>,
        out: Rc<Fifo<ChannelMessage>>,
    ) -> Self {
        Accum {
            cfg: RefCell::new(None),
            acc,
            inp,
            out,
            policy: Box::new(RoundRobin::new()),
        }
    }

    /// `set_new_config`: load (or clear) the operator config. Clears every
    /// accumulator bank, matching the BSV reconfigure path.
    pub fn reconfigure(&self, cfg: Option<AccumulateConfig>) {
        *self.cfg.borrow_mut() = cfg;
        for r in &self.acc {
            r.force(None);
        }
    }
}

impl Module for Accum {
    fn eval(&self) {
        let cfg = match self.cfg.borrow().clone() {
            Some(c) => c,
            None => return, // NOT_SELECTED: inert
        };

        // Per-thread availability: the head-most buffered message for each
        // thread, runnable iff it is a tile and servicing it does not need
        // output room it lacks.
        let buffered = self.inp.buffered();
        let head_idx = head_per_thread(&buffered);
        let mut avail = Availability::none();
        for t in 0..NUM_THREADS {
            if let Some(i) = head_idx[t] {
                if let ChannelMessageBody::Inner((Data::Tile(_), st, _, _)) = &buffered[i].body {
                    // Output room is only needed when this element completes the
                    // reduction (st >= rank). Accumulate-only steps never stall.
                    if *st < cfg.rank || self.out.not_full() {
                        avail.set(t);
                    }
                }
            }
        }

        let t = match self.policy.select(&avail) {
            Some(t) => t,
            None => return,
        };
        let idx = head_idx[t].expect("selected thread must have a head message");
        let msg = &buffered[idx];
        let (in_tile, st, end, t_st) = match &msg.body {
            ChannelMessageBody::Inner((Data::Tile(tile), st, end, t_st)) => {
                (tile.clone(), *st, *end, *t_st)
            }
            _ => unreachable!("availability only marks Inner tile messages"),
        };

        let new_acc = match self.acc[t].read() {
            Some(prev) => compute_binary(&prev, &in_tile, cfg.opc),
            None => in_tile,
        };

        if st >= cfg.rank {
            // Output room is guaranteed by the availability check above.
            let out_msg =
                ChannelMessage::inner(Data::Tile(new_acc), st - cfg.rank, end, t_st, msg.id)
                    .with_thread(t);
            self.out.enq(out_msg);
            self.acc[t].write(None);
            self.inp.deq_index(idx);
        } else {
            // Accumulate and consume input; no output this element.
            self.acc[t].write(Some(new_acc));
            self.inp.deq_index(idx);
        }
    }

    fn name(&self) -> &str {
        "Accum"
    }
}
