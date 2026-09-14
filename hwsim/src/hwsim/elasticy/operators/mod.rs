//! Ported SCU operators, restructured for the wire-free dataflow engine.
//!
//! Each operator reads its input FIFO(s), computes, and produces to its output
//! FIFO(s). The BSV combinational `SendCommit`/`RecvCommit` handshake becomes a
//! `Fifo` boundary, so each operator adds one cycle of latency relative to the
//! original combinational datapath — the data stream (values, stop tokens, end
//! tokens) is identical.

pub mod accum;
pub mod binary_map;
pub mod broadcast;
pub mod stream_ops;
pub mod unary_map;

pub use accum::Accum;
pub use binary_map::BinaryMap;
pub use broadcast::Broadcast;
pub use stream_ops::{Counter, Flatten, Printer, Promote, RepeatStatic};
pub use unary_map::UnaryMap;
