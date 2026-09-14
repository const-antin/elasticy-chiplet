//! The `Simulation`: owns modules and stateful primitives and advances time.
//!
//! Usage:
//! ```ignore
//! let mut sim = Simulation::new();
//! let f = sim.fifo::<u32>();          // create + auto-register a FIFO
//! let r = sim.reg(0u32);              // create + auto-register a register
//! sim.add_module(Rc::new(MyModule { f, r }));
//! sim.run(100);                       // advance 100 cycles
//! ```

use crate::fifo::Fifo;
use crate::module::Module;
use crate::primitives::{Commit, Reg, RegFile};
use crate::trace::Tracer;
use std::rc::Rc;
use std::cell::Cell;

/// Simulation statistics tracked during execution.
#[derive(Debug, Clone, Copy)]
pub struct SimStats {
    pub total_flits: u64,
    pub cycles_run: u64,
}

pub struct Simulation {
    modules: Vec<Rc<dyn Module>>,
    state: Vec<Rc<dyn Commit>>,
    cycle: u64,
    total_flits: Rc<Cell<u64>>,
    tracer: Option<Rc<Tracer>>,
}

impl Simulation {
    pub fn new() -> Self {
        Simulation {
            modules: Vec::new(),
            state: Vec::new(),
            cycle: 0,
            total_flits: Rc::new(Cell::new(0)),
            tracer: None,
        }
    }

    /// Create a new simulation with optional tracing enabled.
    pub fn with_tracer(tracer: Rc<Tracer>) -> Self {
        Simulation {
            modules: Vec::new(),
            state: Vec::new(),
            cycle: 0,
            total_flits: Rc::new(Cell::new(0)),
            tracer: Some(tracer),
        }
    }

    /// Current cycle count (number of completed ticks).
    pub fn cycle(&self) -> u64 {
        self.cycle
    }

    /// Record a flit traversing the fabric.
    pub fn record_flit(&self) {
        self.total_flits.set(self.total_flits.get() + 1);
    }

    /// Get current simulation statistics.
    pub fn get_stats(&self) -> SimStats {
        SimStats {
            total_flits: self.total_flits.get(),
            cycles_run: self.cycle,
        }
    }

    /// Record a traced flit event (if tracing is enabled).
    pub fn trace_flit(&self, channel_id: usize, source_group: &str, dest_group: &str) {
        if let Some(tracer) = &self.tracer {
            tracer.record(channel_id, source_group, dest_group);
        }
    }

    /// Get the tracer for writing logs (if enabled).
    pub fn tracer(&self) -> Option<Rc<Tracer>> {
        self.tracer.clone()
    }

    /// Register a stateful primitive so the engine latches it each cycle.
    /// Returns the same handle for convenience.
    pub fn track<C: Commit + 'static>(&mut self, c: Rc<C>) -> Rc<C> {
        self.state.push(c.clone());
        c
    }

    /// Create and auto-register a FIFO of default depth (2).
    pub fn fifo<T: Clone + 'static>(&mut self) -> Rc<Fifo<T>> {
        let mut fifo = Fifo::<T>::new();
        let flits = self.total_flits.clone();
        let tracer = self.tracer.clone();
        let callback = Rc::new(move || {
            flits.set(flits.get() + 1);
            if let Some(tracer) = &tracer {
                tracer.record(0, "unknown", "unknown");
            }
        });
        fifo.set_deq_callback(callback);
        self.track(Rc::new(fifo))
    }

    /// Create and auto-register a FIFO of the given capacity.
    pub fn fifo_with_capacity<T: Clone + 'static>(&mut self, cap: usize) -> Rc<Fifo<T>> {
        let mut fifo = Fifo::<T>::with_capacity(cap);
        let flits = self.total_flits.clone();
        let tracer = self.tracer.clone();
        let callback = Rc::new(move || {
            flits.set(flits.get() + 1);
            if let Some(tracer) = &tracer {
                tracer.record(0, "unknown", "unknown");
            }
        });
        fifo.set_deq_callback(callback);
        self.track(Rc::new(fifo))
    }

    /// Create and auto-register a traced FIFO with channel metadata.
    pub fn fifo_with_trace<T: Clone + 'static>(
        &mut self,
        cap: usize,
        channel_id: usize,
        source_group: String,
        dest_group: String,
    ) -> Rc<Fifo<T>> {
        let mut fifo = Fifo::<T>::with_capacity(cap);
        let flits = self.total_flits.clone();
        let tracer = self.tracer.clone();
        let callback = Rc::new(move || {
            flits.set(flits.get() + 1);
            if let Some(tracer) = &tracer {
                tracer.record(channel_id, &source_group, &dest_group);
            }
        });
        fifo.set_deq_callback(callback);
        self.track(Rc::new(fifo))
    }

    /// Create and auto-register a register.
    pub fn reg<T: Clone + 'static>(&mut self, init: T) -> Rc<Reg<T>> {
        self.track(Rc::new(Reg::new(init)))
    }

    /// Create and auto-register a bank of `N` registers (one per thread
    /// context), each initialised to `init`. Each element is tracked for commit.
    pub fn reg_bank<T: Clone + 'static, const N: usize>(&mut self, init: T) -> [Rc<Reg<T>>; N] {
        std::array::from_fn(|_| self.reg(init.clone()))
    }

    /// Create and auto-register a register file.
    pub fn regfile<T: Clone + 'static>(&mut self, size: usize, init: T) -> Rc<RegFile<T>> {
        self.track(Rc::new(RegFile::new(size, init)))
    }

    /// Add a module to the eval set. Evaluation order does not affect results.
    pub fn add_module(&mut self, m: Rc<dyn Module>) {
        self.modules.push(m);
    }

    /// Advance exactly one cycle: eval all modules, then commit all state.
    pub fn tick(&mut self) {
        for m in &self.modules {
            m.eval();
        }
        for s in &self.state {
            s.commit();
        }
        self.cycle += 1;
        if let Some(tracer) = &self.tracer {
            tracer.tick();
        }
    }

    /// Advance `n` cycles.
    pub fn run(&mut self, n: u64) {
        for _ in 0..n {
            self.tick();
        }
    }

    /// Tick until `done()` returns true or `max_cycles` is reached.
    /// Returns `true` if `done()` fired before the cap.
    pub fn run_until<F: Fn() -> bool>(&mut self, max_cycles: u64, done: F) -> bool {
        for _ in 0..max_cycles {
            if done() {
                return true;
            }
            self.tick();
        }
        done()
    }
}

impl Default for Simulation {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fifo::Fifo;
    use crate::primitives::Reg;
    use std::cell::RefCell;
    use std::rc::Rc;

    /// Produces 0,1,2,... into `out` (one per cycle, respecting back-pressure).
    struct Counter {
        out: Rc<Fifo<u32>>,
        n: Rc<Reg<u32>>,
    }
    impl Module for Counter {
        fn eval(&self) {
            if self.out.not_full() {
                let v = self.n.read();
                self.out.enq(v);
                self.n.write(v + 1);
            }
        }
    }

    /// Drains `inp` into a shared log.
    struct Sink {
        inp: Rc<Fifo<u32>>,
        log: Rc<RefCell<Vec<u32>>>,
    }
    impl Module for Sink {
        fn eval(&self) {
            if self.inp.not_empty() {
                self.log.borrow_mut().push(self.inp.first());
                self.inp.deq();
            }
        }
    }

    fn build(reverse_module_order: bool) -> Vec<u32> {
        let mut sim = Simulation::new();
        let f = sim.fifo::<u32>();
        let n = sim.reg(0u32);
        let log = Rc::new(RefCell::new(Vec::new()));
        let counter = Rc::new(Counter {
            out: f.clone(),
            n: n.clone(),
        });
        let sink = Rc::new(Sink {
            inp: f.clone(),
            log: log.clone(),
        });
        if reverse_module_order {
            sim.add_module(sink);
            sim.add_module(counter);
        } else {
            sim.add_module(counter);
            sim.add_module(sink);
        }
        sim.run(50);
        let out = log.borrow().clone();
        out
    }

    #[test]
    fn pipeline_produces_sequence() {
        let out = build(false);
        // First few items should be 0,1,2,3,...
        assert_eq!(&out[..5], &[0, 1, 2, 3, 4]);
    }

    #[test]
    fn result_is_independent_of_module_order() {
        let a = build(false);
        let b = build(true);
        assert_eq!(a, b, "module evaluation order must not change results");
    }
}
