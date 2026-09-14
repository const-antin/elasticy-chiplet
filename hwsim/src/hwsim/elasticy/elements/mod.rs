//! Reconfigurable element wrappers (`src/SCU/elements/`).
//!
//! Each element owns `NUM_PORTS` physical input and output FIFOs and selects
//! one active operator via configuration, mapping the operator's logical ports
//! to physical FIFO indices (the `input_idx`/`output_idx` fields of the
//! config). This merges the BSV "instantiate-all, select-one" element with its
//! operators into a single per-cycle dispatch — functionally identical, and a
//! natural fit for the wire-free model.

pub mod io_unit;
pub mod matmul;
pub mod memory_unit;
pub mod meta;
pub mod scalar;

pub use io_unit::{IoUnit, OffchipCredit};
pub use matmul::{MatmulGemmState, MatmulUnit};
pub use memory_unit::MemoryUnit;
pub use meta::{MetaUnit, MetaUnitExtra};
pub use scalar::ScalarUnit;
