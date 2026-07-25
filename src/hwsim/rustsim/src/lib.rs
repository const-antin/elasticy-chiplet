//! `elasticy` — a Rust port of the Elasticy accelerator, running on the
//! `bsv_runtime` wire-free dataflow engine.

pub mod configs;
pub mod elements;
pub mod fabric;
pub mod fabric_builder;
pub mod golden;
pub mod groups;
pub mod handshake;
pub mod interconnect;
pub mod multichip;
pub mod operators;
pub mod params;
pub mod scheduler;
pub mod smu;
pub mod system;
pub mod threading;
pub mod topology;
pub mod trace;
pub mod types;
pub mod viz;

pub use fabric_builder::{
    build_simulation_from_configs,
    load_and_build_simulation,
    simulate_fabric,
};
