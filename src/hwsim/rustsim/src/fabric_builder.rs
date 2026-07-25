//! fabric_builder.rs
//! Translates shared config enums (from codegen_config.rs) to rustsim builder API calls.
//! Converts MetaCfg/IOCfg/ComputeCfg/PMUCfg/MMUCfg to corresponding ReconfigurableAnyConfig variants.
//!
//! Note: This module is maintained in sync with the elasticy/fabric_builder.rs in the main hwsim crate.
//! The actual config type conversions are implemented in the main hwsim crate's elasticy module,
//! which has access to both the config enums and the elasticy types.

use bsv_runtime::Simulation;
use crate::fabric::Fabric;
use crate::groups::ComputeDirect;
use crate::types::{Location, StreamID};

/// Builds a complete Simulation with all groups, placement, and routing.
///
/// Stub implementation for the elasticy crate itself. Full implementation with config
/// conversion is in the main hwsim crate's elasticy module (elasticy/fabric_builder.rs).
pub fn build_simulation(
    _width: u32,
    _height: u32,
) -> Simulation {
    // Stub: create empty simulation with fabric
    let mut sim = Simulation::new();
    let _fabric = Fabric::build(&mut sim, _width as usize, _height as usize);
    sim
}
