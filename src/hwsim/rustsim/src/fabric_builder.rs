//! fabric_builder.rs
//! Entry points for building and simulating fabric configurations.
//!
//! Note: This module provides stub implementations for the elasticy crate.
//! The actual config type conversions are implemented in the main hwsim crate's elasticy module,
//! which has access to both the config enums and the elasticy types.

use crate::fabric::Fabric;
use bsv_runtime::Simulation;
use std::collections::HashMap;

/// Builds a complete Simulation with all groups, placement, and routing.
///
/// Stub implementation for the elasticy crate itself. Full implementation with config
/// conversion is in the main hwsim crate's elasticy module (elasticy/fabric_builder.rs).
pub fn build_simulation(_width: u32, _height: u32) -> Simulation {
    // Stub: create empty simulation with fabric
    let mut sim = Simulation::new();
    let _fabric = Fabric::build(&mut sim, _width as usize, _height as usize);
    sim
}

/// Builds a complete Simulation with all groups, placement, and routing from configuration maps.
///
/// # Arguments
/// * `_all_nodes` - All hardware nodes (unused in stub)
/// * `_meta_by` - Per-node MetaCfg maps (by group) (unused in stub)
/// * `_comp_by` - Per-node ComputeCfg maps (by group) (unused in stub)
/// * `_io_by` - Per-node IOCfg maps (by group) (unused in stub)
/// * `_pmu_by` - Per-node PMUCfg maps (by group) (unused in stub)
/// * `_mmu_by` - Per-node MMUCfg maps (by group) (unused in stub)
/// * `_groups` - Group info: (name, node_ids, node_types) (unused in stub)
/// * `_placement` - Mapping from group ID to Location (unused in stub)
/// * `_ch_k` - Channel output lanes (channel to source port) (unused in stub)
/// * `_ch_to_dst` - Channel destinations (channel to (dst_group, dst_port)) (unused in stub)
///
/// # Returns
/// A configured Simulation instance (stub: empty simulation).
pub fn build_simulation_from_configs(
    _all_nodes: &[Box<dyn std::any::Any>],
    _meta_by: Vec<HashMap<usize, Box<dyn std::any::Any>>>,
    _comp_by: Vec<HashMap<usize, Box<dyn std::any::Any>>>,
    _io_by: Vec<HashMap<usize, Box<dyn std::any::Any>>>,
    _pmu_by: Vec<HashMap<usize, Box<dyn std::any::Any>>>,
    _mmu_by: Vec<HashMap<usize, Box<dyn std::any::Any>>>,
    _groups: &[(String, Vec<usize>, Vec<u32>)],
    _placement: HashMap<usize, (u32, u32)>,
    _ch_k: &HashMap<u64, u32>,
    _ch_to_dst: &HashMap<u64, (usize, u32)>,
) -> Simulation {
    // Stub: create empty simulation
    Simulation::new()
}

/// Convenience function to load a graph from protobuf and build a simulation.
///
/// # Arguments
/// * `_protobuf_path` - Path to the protobuf file containing the graph
/// * `_tile_size` - Tile size parameter (reserved for future use)
///
/// # Returns
/// A configured Simulation instance (stub: empty simulation).
pub fn load_and_build_simulation(_protobuf_path: &str, _tile_size: usize) -> Simulation {
    // Stub: return a new empty simulation
    Simulation::new()
}

/// Convenience function to load a graph from protobuf and run a simulation.
///
/// # Arguments
/// * `_protobuf_path` - Path to the protobuf file containing the graph
/// * `max_cycles` - Maximum number of cycles to simulate
///
/// # Returns
/// The total number of cycles executed (stub: returns max_cycles).
pub fn simulate_fabric(_protobuf_path: &str, max_cycles: u64) -> u64 {
    // Stub: return the requested max_cycles
    max_cycles
}
