//! fabric_builder.rs
//! Translates shared config enums (from codegen_config.rs) to rustsim builder API calls.
//! Converts MetaCfg/IOCfg/ComputeCfg/PMUCfg/MMUCfg to corresponding ReconfigurableAnyConfig variants.

use std::collections::HashMap;
use std::rc::Rc;

use bsv_runtime::Simulation;
use crate::hwsim::elasticy::configs::ReconfigurableAnyConfig;
use crate::hwsim::elasticy::fabric::Fabric;
use crate::hwsim::elasticy::groups::ComputeDirect;
use crate::hwsim::elasticy::types::{Location, StreamID};

// Re-export config enums from the codegen_config module
use crate::hwsim::passes::codegen_config::{
    MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg, ParallelCfg,
};

/// Converts a MetaCfg enum to rustsim ReconfigurableMetaUnitConfig (Mu).
/// Stub implementation — returns unimplemented for each variant.
pub fn meta_cfg_to_mu_config(_cfg: &MetaCfg) -> crate::hwsim::elasticy::configs::ReconfigurableMetaUnitConfig {
    unimplemented!("meta_cfg_to_mu_config: mapping MetaCfg variants to Mu configs")
}

/// Converts a ComputeCfg enum to rustsim ReconfigurableComputeUnitConfig (Cu).
/// Stub implementation — returns unimplemented for each variant.
pub fn compute_cfg_to_cu_config(_cfg: &ComputeCfg) -> crate::hwsim::elasticy::configs::ReconfigurableComputeUnitConfig {
    unimplemented!("compute_cfg_to_cu_config: mapping ComputeCfg variants to Cu configs")
}

/// Converts an IOCfg enum to appropriate IO configuration.
/// Stub implementation — returns unimplemented.
pub fn io_cfg_to_config(_cfg: &IOCfg) -> ReconfigurableAnyConfig {
    unimplemented!("io_cfg_to_config: mapping IOCfg variants to config types")
}

/// Converts a PMUCfg enum to appropriate PMU configuration.
/// Stub implementation — returns unimplemented.
pub fn pmu_cfg_to_config(_cfg: &PMUCfg) -> ReconfigurableAnyConfig {
    unimplemented!("pmu_cfg_to_config: mapping PMUCfg variants to config types")
}

/// Converts an MMUCfg enum to appropriate MMU configuration.
/// Stub implementation — returns unimplemented.
pub fn mmu_cfg_to_config(_cfg: &MMUCfg) -> ReconfigurableAnyConfig {
    unimplemented!("mmu_cfg_to_config: mapping MMUCfg variants to config types")
}

/// Builds a Group from the provided configuration maps.
///
/// # Arguments
/// * `sim` - Mutable simulation context for fabric operations
/// * `fabric` - Mutable fabric reference for placement
/// * `location` - Grid location for group placement
/// * `group_id` - Stream ID for this group
/// * `node_ids` - IDs of nodes in this group
/// * `meta_by` - Map of node IDs to MetaCfg configurations
/// * `comp_by` - Map of node IDs to ComputeCfg configurations
/// * `io_by` - Map of node IDs to IOCfg configurations
/// * `pmu_by` - Map of node IDs to PMUCfg configurations
/// * `mmu_by` - Map of node IDs to MMUCfg configurations
///
/// # Returns
/// A configured Group instance placed at the given location in the fabric.
pub fn build_group_from_configs(
    sim: &mut Simulation,
    _fabric: &mut Fabric,
    _location: Location,
    _group_id: StreamID,
    _node_ids: &[usize],
    _meta_by: &HashMap<usize, MetaCfg>,
    _comp_by: &HashMap<usize, ComputeCfg>,
    _io_by: &HashMap<usize, IOCfg>,
    _pmu_by: &HashMap<usize, PMUCfg>,
    _mmu_by: &HashMap<usize, MMUCfg>,
) -> Rc<ComputeDirect> {
    // Stub: build a basic ComputeDirect group using the builder pattern
    // (pattern from fabric_demo.rs: group = ComputeDirect::build(&mut sim))
    ComputeDirect::build(sim)
}

/// Builds a complete Simulation with all groups, placement, and routing.
///
/// # Arguments
/// * `node_ids` - All node IDs in the design
/// * `meta_by` - Per-node MetaCfg maps (per group)
/// * `comp_by` - Per-node ComputeCfg maps (per group)
/// * `io_by` - Per-node IOCfg maps (per group)
/// * `pmu_by` - Per-node PMUCfg maps (per group)
/// * `mmu_by` - Per-node MMUCfg maps (per group)
/// * `nodes` - List of node IDs grouped by stream ID / location
/// * `placement` - Mapping from group ID to Location
/// * `ch_k` - Channel output lanes (producer output ports)
/// * `ch_to_dst` - Channel destinations (group ID, port)
///
/// # Returns
/// A configured Simulation instance ready to run.
pub fn build_simulation_from_configs(
    _node_ids: Vec<usize>,
    _meta_by: Vec<HashMap<usize, MetaCfg>>,
    _comp_by: Vec<HashMap<usize, ComputeCfg>>,
    _io_by: Vec<HashMap<usize, IOCfg>>,
    _pmu_by: Vec<HashMap<usize, PMUCfg>>,
    _mmu_by: Vec<HashMap<usize, MMUCfg>>,
    _nodes: Vec<Vec<usize>>,
    _placement: HashMap<usize, Location>,
    _ch_k: HashMap<usize, u32>,
    _ch_to_dst: HashMap<usize, (usize, u32)>,
) -> Simulation {
    // Stub implementation:
    // 1. Create Simulation::new()
    // 2. Create Fabric::build(&mut sim, width, height)
    // 3. For each group:
    //    - Build group using ComputeDirect::build() or specialized builder
    //    - Place in fabric at specified location
    //    - Dispatch configurations to fabric
    // 4. Return sim

    let sim = Simulation::new();
    // Stub: return empty simulation
    // TODO: implement full simulation building when converter functions are complete
    sim
}
