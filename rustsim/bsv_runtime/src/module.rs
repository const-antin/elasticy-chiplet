//! The `Module` trait.
//!
//! A module is a piece of combinational + staging logic. Its `eval` reads the
//! committed state of the registers and FIFOs it holds (`Rc<Reg<_>>`,
//! `Rc<Fifo<_>>`) and stages updates on them. It never mutates committed state
//! directly, so the engine can evaluate modules in any order within a cycle.

/// A clocked hardware block. Called once per cycle during the eval phase.
pub trait Module {
    /// Read committed inputs and stage updates for this cycle.
    fn eval(&self);

    /// Human-readable name, for debugging / tracing. Optional.
    fn name(&self) -> &str {
        "<module>"
    }
}
