//! Stateful primitives for the wire-free synchronous dataflow engine.
//!
//! Every primitive uses interior mutability so that modules can hold shared
//! `Rc<_>` handles to the same state. The engine runs a strict two-phase
//! update each cycle:
//!
//!   1. `eval` (in modules): read *committed* (start-of-cycle) state, stage updates.
//!   2. `commit` (here): latch staged updates into committed state.
//!
//! Because reads only ever observe committed state, the order in which modules
//! are evaluated within a cycle does not affect the result.

use std::cell::RefCell;

/// Anything the [`crate::sim::Simulation`] must latch at the end of a cycle.
pub trait Commit {
    /// Latch staged updates into committed state.
    fn commit(&self);
}

/// A clocked register: `read()` returns the committed value, `write()` stages
/// a new value, and `commit()` latches it. Exactly one producer is expected to
/// write a given register per cycle, so a staged write is never contended.
pub struct Reg<T> {
    committed: RefCell<T>,
    next: RefCell<Option<T>>,
}

impl<T: Clone> Reg<T> {
    pub fn new(init: T) -> Self {
        Reg {
            committed: RefCell::new(init),
            next: RefCell::new(None),
        }
    }

    /// Read the committed (start-of-cycle) value.
    pub fn read(&self) -> T {
        self.committed.borrow().clone()
    }

    /// Stage a new value to be latched at the end of the cycle.
    pub fn write(&self, v: T) {
        *self.next.borrow_mut() = Some(v);
    }

    /// True if a write has been staged this cycle (useful for assertions).
    pub fn written(&self) -> bool {
        self.next.borrow().is_some()
    }

    /// Force the committed value immediately (no staging). Intended for
    /// configuration-time resets that are not part of the clocked dataflow
    /// (e.g. clearing an accumulator when a new config is loaded).
    pub fn force(&self, v: T) {
        *self.committed.borrow_mut() = v;
        *self.next.borrow_mut() = None;
    }
}

impl<T: Clone> Commit for Reg<T> {
    fn commit(&self) {
        if let Some(v) = self.next.borrow_mut().take() {
            *self.committed.borrow_mut() = v;
        }
    }
}

/// A register file / simple BRAM model. Reads observe committed contents;
/// writes are staged and applied at commit. Multiple distinct addresses may be
/// written in the same cycle; writing the same address twice in one cycle keeps
/// the last staged write (a usage bug, but defined).
pub struct RegFile<T> {
    committed: RefCell<Vec<T>>,
    writes: RefCell<Vec<(usize, T)>>,
}

impl<T: Clone> RegFile<T> {
    /// Create a register file of `size` entries initialised to `init`.
    pub fn new(size: usize, init: T) -> Self {
        RegFile {
            committed: RefCell::new(vec![init; size]),
            writes: RefCell::new(Vec::new()),
        }
    }

    pub fn len(&self) -> usize {
        self.committed.borrow().len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Read committed contents at `addr`.
    pub fn read(&self, addr: usize) -> T {
        self.committed.borrow()[addr].clone()
    }

    /// Stage a write to `addr`.
    pub fn write(&self, addr: usize, v: T) {
        self.writes.borrow_mut().push((addr, v));
    }

    /// Immediately overwrite every entry (bypassing the staged-write
    /// commit), discarding any staged writes — the reset-path counterpart
    /// of [`Reg::force`].
    pub fn force_fill(&self, v: T) {
        self.writes.borrow_mut().clear();
        for slot in self.committed.borrow_mut().iter_mut() {
            *slot = v.clone();
        }
    }
}

impl<T: Clone> Commit for RegFile<T> {
    fn commit(&self) {
        let mut mem = self.committed.borrow_mut();
        for (addr, v) in self.writes.borrow_mut().drain(..) {
            mem[addr] = v;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reg_read_is_committed_until_commit() {
        let r = Reg::new(0u32);
        assert_eq!(r.read(), 0);
        r.write(5);
        // Still sees the old value within the same cycle.
        assert_eq!(r.read(), 0);
        r.commit();
        assert_eq!(r.read(), 5);
    }

    #[test]
    fn reg_no_write_keeps_value() {
        let r = Reg::new(7u32);
        r.commit();
        assert_eq!(r.read(), 7);
    }

    #[test]
    fn regfile_writes_apply_on_commit() {
        let rf = RegFile::new(4, 0u32);
        rf.write(1, 11);
        rf.write(3, 33);
        assert_eq!(rf.read(1), 0);
        assert_eq!(rf.read(3), 0);
        rf.commit();
        assert_eq!(rf.read(1), 11);
        assert_eq!(rf.read(3), 33);
        assert_eq!(rf.read(0), 0);
    }
}
