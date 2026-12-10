//! Connection conventions over [`Fifo`].
//!
//! The BSV `SendCommit`/`RecvCommit` handshake collapses to a plain FIFO here:
//! a producer "sends" by `enq` when `not_full`; a consumer "recv"s by
//! reading `first`/`deq` when `not_empty`. This module also provides the
//! reusable arbiter/broadcast building blocks that BSV expressed in
//! `src/System/FIFONto1.bsv`.

use crate::fifo::Fifo;
use crate::module::Module;
use std::rc::Rc;

/// N-to-1 arbiter with priority to the first non-empty input
/// (`mkFIFO_Nto1` / `mkCommit_Nto1_CommitToFIFOF`). Each cycle, if the output
/// FIFO has room, it moves one item from the lowest-indexed non-empty input.
pub struct NtoOne<T> {
    pub inputs: Vec<Rc<Fifo<T>>>,
    pub out: Rc<Fifo<T>>,
}

impl<T: Clone> NtoOne<T> {
    pub fn new(inputs: Vec<Rc<Fifo<T>>>, out: Rc<Fifo<T>>) -> Self {
        NtoOne { inputs, out }
    }
}

impl<T: Clone> Module for NtoOne<T> {
    fn eval(&self) {
        if !self.out.not_full() {
            return;
        }
        for inp in &self.inputs {
            if inp.not_empty() {
                self.out.enq(inp.first());
                inp.deq();
                break;
            }
        }
    }

    fn name(&self) -> &str {
        "NtoOne"
    }
}

/// N-to-1 arbiter that also tags the winning input index onto the output
/// (`outWithIndex`).
pub struct NtoOneIndexed<T> {
    pub inputs: Vec<Rc<Fifo<T>>>,
    pub out: Rc<Fifo<(usize, T)>>,
}

impl<T: Clone> NtoOneIndexed<T> {
    pub fn new(inputs: Vec<Rc<Fifo<T>>>, out: Rc<Fifo<(usize, T)>>) -> Self {
        NtoOneIndexed { inputs, out }
    }
}

impl<T: Clone> Module for NtoOneIndexed<T> {
    fn eval(&self) {
        if !self.out.not_full() {
            return;
        }
        for (i, inp) in self.inputs.iter().enumerate() {
            if inp.not_empty() {
                self.out.enq((i, inp.first()));
                inp.deq();
                break;
            }
        }
    }

    fn name(&self) -> &str {
        "NtoOneIndexed"
    }
}

/// 1-to-N broadcast (`mkBroadcast_1toN`): replicate the single input to all N
/// outputs. The input is only consumed once *every* output has room, so no
/// consumer misses an element (all-or-nothing fan-out).
pub struct Broadcast1toN<T> {
    pub inp: Rc<Fifo<T>>,
    pub outputs: Vec<Rc<Fifo<T>>>,
}

impl<T: Clone> Broadcast1toN<T> {
    pub fn new(inp: Rc<Fifo<T>>, outputs: Vec<Rc<Fifo<T>>>) -> Self {
        Broadcast1toN { inp, outputs }
    }
}

impl<T: Clone> Module for Broadcast1toN<T> {
    fn eval(&self) {
        if !self.inp.not_empty() {
            return;
        }
        if !self.outputs.iter().all(|o| o.not_full()) {
            return;
        }
        let v = self.inp.first();
        for o in &self.outputs {
            o.enq(v.clone());
        }
        self.inp.deq();
    }

    fn name(&self) -> &str {
        "Broadcast1toN"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::primitives::Commit;
    use crate::sim::Simulation;
    use std::cell::RefCell;

    #[test]
    fn nto1_priority_lowest_index() {
        let mut sim = Simulation::new();
        let i0 = sim.fifo::<u32>();
        let i1 = sim.fifo::<u32>();
        let out = sim.fifo::<u32>();
        // Preload both inputs.
        i0.enq(100);
        i0.commit();
        i1.enq(200);
        i1.commit();
        let arb = Rc::new(NtoOne::new(vec![i0.clone(), i1.clone()], out.clone()));
        sim.add_module(arb);
        let log = Rc::new(RefCell::new(Vec::new()));
        // Drain out manually each tick.
        sim.run(1);
        // After one tick, lowest-index input (i0) item should be at out.
        assert!(out.not_empty());
        assert_eq!(out.first(), 100);
        log.borrow_mut().push(out.first());
    }

    #[test]
    fn broadcast_all_or_nothing() {
        let mut sim = Simulation::new();
        let inp = sim.fifo::<u32>();
        let o0 = sim.fifo::<u32>();
        let o1 = sim.fifo::<u32>();
        inp.enq(7);
        inp.commit();
        let bc = Rc::new(Broadcast1toN::new(
            inp.clone(),
            vec![o0.clone(), o1.clone()],
        ));
        sim.add_module(bc);
        sim.run(1);
        assert_eq!(o0.first(), 7);
        assert_eq!(o1.first(), 7);
        assert!(!inp.not_empty());
    }
}
