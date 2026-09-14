//! `bsv_runtime` — a wire-free, latency-insensitive synchronous dataflow engine.
//!
//! Hardware is modelled as a set of [`Module`]s that communicate only through
//! depth-2 [`Fifo`]s and clocked [`Reg`]s. Each cycle the [`Simulation`] runs a
//! two-phase update: every module's `eval` reads committed (start-of-cycle)
//! state and stages updates, then every primitive's `commit` latches them.
//! Because `eval` never observes another module's same-cycle update, module
//! evaluation order does not affect results — there is no rule scheduler and no
//! combinational settling loop.

pub mod conn;
pub mod fifo;
pub mod module;
pub mod primitives;
pub mod scheduling;
pub mod sim;
pub mod trace;

pub use conn::{Broadcast1toN, NtoOne, NtoOneIndexed};
pub use fifo::Fifo;
pub use module::Module;
pub use primitives::{Commit, Reg, RegFile};
pub use scheduling::{Availability, RoundRobin, SchedulerPolicy, ThreadId};
pub use sim::{Simulation, SimStats};
pub use trace::{Tracer, TraceEvent, analyze_trace};
