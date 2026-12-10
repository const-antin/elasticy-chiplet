//! `mkBroadcast` (`src/SCU/Operators/Broadcast.bsv`) — 1-to-N replicator.
//!
//! Replicates each input element to the configured set of active output lanes.
//! The input is consumed only once *every* active output has room (all-or-
//! nothing), matching the BSV "wait for all active downstream consumers to
//! acknowledge before accepting the next input" behaviour.

use super::super::configs::BroadcastConfig;
use super::super::params::NUM_PORTS;
use super::super::types::ChannelMessage;
use bsv_runtime::{Fifo, Module};
use std::cell::RefCell;
use std::rc::Rc;

pub struct Broadcast {
    cfg: RefCell<Option<BroadcastConfig>>,
    inp: Rc<Fifo<ChannelMessage>>,
    outs: Vec<Rc<Fifo<ChannelMessage>>>,
}

impl Broadcast {
    /// `outs` must have length `NUM_PORTS` (one physical output FIFO per lane).
    pub fn new(inp: Rc<Fifo<ChannelMessage>>, outs: Vec<Rc<Fifo<ChannelMessage>>>) -> Self {
        assert_eq!(outs.len(), NUM_PORTS, "Broadcast needs NUM_PORTS outputs");
        Broadcast {
            cfg: RefCell::new(None),
            inp,
            outs,
        }
    }

    pub fn reconfigure(&self, cfg: Option<BroadcastConfig>) {
        *self.cfg.borrow_mut() = cfg;
    }

    fn active_lanes(&self) -> Vec<usize> {
        match self.cfg.borrow().as_ref() {
            Some(c) => c.output_idx.iter().filter_map(|m| *m).collect(),
            None => Vec::new(),
        }
    }
}

impl Module for Broadcast {
    fn eval(&self) {
        if self.cfg.borrow().is_none() {
            return;
        }
        if !self.inp.not_empty() {
            return;
        }
        let lanes = self.active_lanes();
        if lanes.is_empty() {
            return;
        }
        // All-or-nothing: every active output must have room.
        if !lanes.iter().all(|&l| self.outs[l].not_full()) {
            return;
        }
        let v = self.inp.first();
        for &l in &lanes {
            self.outs[l].enq(v.clone());
        }
        self.inp.deq();
    }

    fn name(&self) -> &str {
        "Broadcast"
    }
}
