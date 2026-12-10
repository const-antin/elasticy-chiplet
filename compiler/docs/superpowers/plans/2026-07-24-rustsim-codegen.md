# RustSim Direct Builder Instantiation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Create a fabric instantiator that directly calls rustsim builder functions (like `Fabric::build()`, `ComputeDirect::build()`) to assemble a single-chip simulation, using the same fabric definitions as `packed_codegen.rs`.

**Architecture:** Reuse config collection (MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg) from packed_codegen. A new `fabric_builder.rs` takes the same inputs and calls the appropriate rustsim builders (mirroring `fabric_demo.rs` pattern) to construct groups and wire them. No code generation — just direct builder API calls that produce a runnable Simulation.

**Tech Stack:** Rust, rustsim builder pattern (Fabric::build, Group::build, dispatch), bsv_runtime Simulation.

## Global Constraints

- Reuse MetaCfg/IOCfg/ComputeCfg/PMUCfg/MMUCfg enums from packed_codegen.rs (extract to shared module)
- No code generation — call builders directly
- Use same builder API as `fabric_demo.rs` (Fabric::build, dispatch, place)
- Single-chip fabric (no MultiChipSystem)
- Same port assignment and channel routing as packed_codegen.rs
- Simulation object returned ready to run (or auto-run)
- No breaking changes to existing packed_codegen.rs

---

### Task 1: Extract shared config enums to a new module

**Files:**
- Create: `hwsim/src/hwsim/passes/codegen_config.rs`
- Modify: `hwsim/src/hwsim/passes/mod.rs`
- Modify: `hwsim/src/hwsim/passes/packed_codegen.rs`

**Interfaces:**
- Produces: `MetaCfg`, `IOCfg`, `ComputeCfg`, `PMUCfg`, `MMUCfg` enums
- Produces: `collect_*_cfg_for_group()` functions

- [ ] **Step 1: Create `codegen_config.rs` with config enums and collection functions**

Copy from packed_codegen.rs (lines 21-63, 418-563, 566-694, 700-856, 860-958):

```rust
// hwsim/src/hwsim/passes/codegen_config.rs
use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;
use crate::hwsim::graph::function::TypelessFunction;
use crate::hwsim::graph::tile::SymTileDim;
use crate::hwsim::{graph::nodes, graph::nodes::Node};

const MAX_PORTS: u32 = 4;

#[derive(Clone, Debug)]
pub enum MetaCfg { /* ... */ }

#[derive(Clone, Debug)]
pub enum IOCfg { /* ... */ }

#[derive(Clone, Debug)]
pub enum ComputeCfg { /* ... */ }

#[derive(Clone, Debug)]
pub struct ParallelCfg { /* ... */ }

#[derive(Clone, Debug)]
pub enum PMUCfg { /* ... */ }

#[derive(Clone, Debug)]
pub enum MMUCfg { /* ... */ }

pub fn collect_meta_cfg_for_group(...) -> HashMap<usize, MetaCfg> { /* ... */ }
pub fn collect_io_cfg_for_group(...) -> HashMap<usize, IOCfg> { /* ... */ }
pub fn collect_compute_cfg_for_group(...) -> HashMap<usize, ComputeCfg> { /* ... */ }
pub fn collect_pmu_cfg_for_group(...) -> HashMap<usize, PMUCfg> { /* ... */ }
pub fn collect_mmu_cfg_for_group(...) -> HashMap<usize, MMUCfg> { /* ... */ }

// Helper functions
pub fn opcode_tok(...) -> &'static str { /* ... */ }
pub fn op_is_matmul(...) -> bool { /* ... */ }
// ... etc
```

- [ ] **Step 2: Update packed_codegen.rs to import from codegen_config**

```rust
use crate::hwsim::passes::codegen_config::{
    MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg, ParallelCfg,
    collect_meta_cfg_for_group, /* ... */
};
```

Remove the duplicated definitions from packed_codegen.rs.

- [ ] **Step 3: Update mod.rs to export codegen_config**

```rust
pub mod codegen_config;
```

- [ ] **Step 4: Test packed_codegen still works**

```bash
cd hwsim && cargo test packed_codegen --lib
```

- [ ] **Step 5: Commit**

```bash
git add hwsim/src/hwsim/passes/codegen_config.rs hwsim/src/hwsim/passes/packed_codegen.rs hwsim/src/hwsim/passes/mod.rs
git commit -m "refactor: extract shared codegen config enums to codegen_config module"
```

---

### Task 2: Create fabric builder that translates configs to builder calls

**Files:**
- Create: `hwsim/src/hwsim/rustsim/fabric_builder.rs` (new file)

**Interfaces:**
- Consumes: MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg enums, nodes, groups, placement
- Produces: Rust Simulation instance with fully wired fabric
- Produces: `build_simulation_from_configs()` public function

- [ ] **Step 1: Create `fabric_builder.rs` skeleton**

```rust
// hwsim/src/hwsim/rustsim/fabric_builder.rs
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::cell::RefCell;

use dam::channel::ChannelID;
use bsv_runtime::Simulation;

use crate::hwsim::graph::nodes::{Node, self as nodes};
use crate::hwsim::graph::tile::SymTileDim;
use crate::hwsim::passes::codegen_config::{
    MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg,
    collect_meta_cfg_for_group, collect_io_cfg_for_group,
    collect_compute_cfg_for_group, collect_pmu_cfg_for_group,
    collect_mmu_cfg_for_group,
};
use crate::hwsim::passes::nodetype::NodeType;
use crate::hwsim::passes::port_assignment;

/// Build a rustsim Simulation from fabric definitions (configs, placement, routing)
pub fn build_simulation_from_configs(
    nodes: &Vec<Box<dyn Node>>,
    groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
    placement: &HashMap<usize, (usize, usize)>,
    ch_k: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
) -> Simulation {
    let mut sim = Simulation::new();
    
    // 1. Build fabric
    let fabric = Fabric::build(&mut sim, 8, 8); // TODO: infer grid size from placement
    
    // 2. For each group, collect configs and build group using appropriate builder
    let group_refs = Vec::new();
    for (gid, (gname, node_ids, nts)) in groups.iter().enumerate() {
        let meta_by = collect_meta_cfg_for_group(&nodes, node_ids, ch_k, &in_lane);
        let comp_by = collect_compute_cfg_for_group(&nodes, node_ids, ch_k, &in_lane);
        let io_by = collect_io_cfg_for_group(&nodes, node_ids, ch_k, &in_lane, ch_to_dst, gid);
        let pmu_by = collect_pmu_cfg_for_group(&nodes, node_ids, ch_k, &in_lane, gid);
        let mmu_by = collect_mmu_cfg_for_group(&nodes, node_ids, ch_k, ch_to_dst, gid);
        
        let group = build_group_from_configs(
            &mut sim,
            gid,
            gname,
            node_ids,
            nts,
            &nodes,
            &meta_by,
            &comp_by,
            &io_by,
            &pmu_by,
            &mmu_by,
        );
        group_refs.push((gid, group));
    }
    
    // 3. Place each group
    for (gid, group) in group_refs {
        let (row, col) = placement.get(&gid).unwrap_or(&(0, 0));
        fabric.place(
            &mut sim,
            Location { x: *col as u32, y: *row as u32 },
            group.recvs.clone(),
            group.sends.clone(),
            group.id.clone(),
        );
    }
    
    // 4. Dispatch configs for each group (wire targets and internal configs)
    for (gid, (gname, node_ids, nts)) in groups.iter().enumerate() {
        let cfg = build_group_config_from_templates(
            gid,
            gname,
            node_ids,
            nts,
            &nodes,
            groups,
            placement,
            ch_k,
            ch_to_dst,
        );
        fabric.dispatch(&mut sim, cfg, true); // auto-enable
    }
    
    sim
}

/// Build a group using the appropriate builder based on node types
fn build_group_from_configs(
    sim: &mut Simulation,
    gid: usize,
    gname: &str,
    node_ids: &[usize],
    nts: &[NodeType],
    nodes: &[Box<dyn Node>],
    meta_by: &HashMap<usize, MetaCfg>,
    comp_by: &HashMap<usize, ComputeCfg>,
    io_by: &HashMap<usize, IOCfg>,
    pmu_by: &HashMap<usize, PMUCfg>,
    mmu_by: &HashMap<usize, MMUCfg>,
) -> Group {
    // Determine group type from node types and call appropriate builder
    if nts.iter().any(|n| matches!(n, NodeType::IO)) {
        IOGroup::build(sim)  // or similar
    } else if nts.iter().any(|n| matches!(n, NodeType::Matmul)) {
        MatmulGroup::build(sim)
    } else if nts.iter().any(|n| matches!(n, NodeType::PMU)) {
        PMUGroup::build(sim)
    } else {
        ComputeDirect::build(sim)
    }
}

/// Build a ReconfigurableAnyConfig from collected configs
fn build_group_config_from_templates(
    gid: usize,
    gname: &str,
    node_ids: &[usize],
    nts: &[NodeType],
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    placement: &HashMap<usize, (usize, usize)>,
    ch_k: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
) -> ReconfigurableAnyConfig {
    // Similar to packed_codegen's convert_to_bluespec logic:
    // 1. Determine canonical template name
    // 2. Collect port targets (cross-group routing)
    // 3. Collect internal configs
    // 4. Return ReconfigurableAnyConfig::TemplateName(TemplateNameConfig { ... })
    
    let canonical = if nts.iter().any(|n| matches!(n, NodeType::IO)) {
        "IO_3META"
    } else if nts.iter().any(|n| matches!(n, NodeType::Matmul)) {
        "MATMUL_0PRE_0POST"
    } else if nts.iter().any(|n| matches!(n, NodeType::PMU)) {
        "PMU_3META_COMPUTE"
    } else {
        "COMPUTE_DIRECT"
    };
    
    let (row, col) = placement.get(&gid).unwrap_or(&(0, 0));
    let location = Location { x: *col as u32, y: *row as u32 };
    
    // Build targets vector (cross-group routing)
    let mut targets = [None; NUM_PORTS];
    for &pidx in node_ids {
        for ch in nodes[pidx].get_outputs() {
            if let Some(&(dst_gid, dst_pid)) = ch_to_dst.get(&ch) {
                if let Some(&src_pid) = ch_k.get(&ch) {
                    if dst_gid != gid {
                        // Cross-group channel
                        let dst_sid = StreamID { /* compute type from group */ };
                        targets[src_pid as usize] = Some(GlobalPortID { sid: dst_sid, pid: dst_pid as u32 });
                    }
                }
            }
        }
    }
    
    // Dispatch the appropriate config type (ComputeDirect, IO_3META, etc.)
    match canonical {
        "COMPUTE_DIRECT" => {
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: StreamID { id: gid as u32, compute_type: ComputeType::CU },
                targets,
                // cu1, cu2, mu1, placement, order_index populated from configs
                cu1: None,  // TODO: extract from comp_by
                cu2: None,
                mu1: None,
                placement: Some(location),
                order_index: 0,
            })
        }
        // ... other templates
        _ => panic!("Unhandled template {}", canonical),
    }
}
```

- [ ] **Step 2: Verify it compiles**

```bash
cd hwsim && cargo check
```

There will be type errors (missing types like Fabric, Location, etc.) but the structure is in place.

- [ ] **Step 3: Commit**

```bash
git add hwsim/src/hwsim/rustsim/fabric_builder.rs
git commit -m "feat: add fabric_builder that calls rustsim builders from configs"
```

---

### Task 3: Flesh out group config building from MetaCfg enums

**Files:**
- Modify: `hwsim/src/hwsim/rustsim/fabric_builder.rs`

**Interfaces:**
- Consumes: MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg enums (fully populated)
- Produces: Properly filled ReconfigurableAnyConfig variant structs

- [ ] **Step 1: Implement config translation for ComputeDirect**

For a group with ComputeCfg and MetaCfg nodes, build ComputeDirectConfig:

```rust
fn build_compute_direct_config(
    gid: usize,
    node_ids: &[usize],
    nts: &[NodeType],
    nodes: &[Box<dyn Node>],
    meta_by: &HashMap<usize, MetaCfg>,
    comp_by: &HashMap<usize, ComputeCfg>,
    placement: &HashMap<usize, (usize, usize)>,
    targets: &[Option<GlobalPortID>; NUM_PORTS],
) -> ComputeDirectConfig {
    let mut cu1_config = None;
    let mut cu2_config = None;
    let mut mu1_config = None;
    
    // Extract first compute node → cu1, second → cu2
    let compute_nodes: Vec<_> = node_ids.iter()
        .filter(|&&nid| comp_by.contains_key(&nodes[nid].get_id()))
        .collect();
    
    if let Some(&&nid1) = compute_nodes.get(0) {
        let id = nodes[nid1].get_id();
        if let Some(cfg) = comp_by.get(&id) {
            cu1_config = Some(meta_cfg_to_cu_config(cfg));
        }
    }
    
    if let Some(&&nid2) = compute_nodes.get(1) {
        let id = nodes[nid2].get_id();
        if let Some(cfg) = comp_by.get(&id) {
            cu2_config = Some(meta_cfg_to_cu_config(cfg));
        }
    }
    
    // Extract first meta node → mu1
    let meta_nodes: Vec<_> = node_ids.iter()
        .filter(|&&nid| meta_by.contains_key(&nodes[nid].get_id()))
        .collect();
    
    if let Some(&&nid1) = meta_nodes.get(0) {
        let id = nodes[nid1].get_id();
        if let Some(cfg) = meta_by.get(&id) {
            mu1_config = Some(meta_cfg_to_mu_config(cfg));
        }
    }
    
    let (row, col) = placement.get(&gid).unwrap_or(&(0, 0));
    
    ComputeDirectConfig {
        id: StreamID { id: gid as u32, compute_type: ComputeType::CU },
        targets: targets.clone(),
        cu1: cu1_config,
        cu2: cu2_config,
        mu1: mu1_config,
        placement: Some(Location { x: *col as u32, y: *row as u32 }),
        order_index: 0,
    }
}

fn meta_cfg_to_cu_config(cfg: &ComputeCfg) -> Cu {
    match cfg {
        ComputeCfg::UnaryMap { opc_tok, input_idx, output_idx, .. } => {
            Cu::UnaryMap(UnaryMapConfig {
                opc: string_to_opcode(opc_tok),
                input_idx: *input_idx as u32,
                output_idx: *output_idx as u32,
            })
        }
        ComputeCfg::BinaryMap { opc_tok, input_idx, output_idx } => {
            Cu::BinaryMap(BinaryMapConfig {
                opc: string_to_opcode(opc_tok),
                input_idx: [input_idx[0] as u32, input_idx[1] as u32],
                output_idx: *output_idx as u32,
            })
        }
        // ... Accum, AccumBigTile
        _ => panic!("Unhandled ComputeCfg variant"),
    }
}

fn meta_cfg_to_mu_config(cfg: &MetaCfg) -> Mu {
    match cfg {
        MetaCfg::Broadcast { input_idx, output_idx } => {
            let mut out = [None; NUM_PORTS];
            for (i, &port) in output_idx.iter().enumerate().take(NUM_PORTS as usize) {
                out[i] = port.map(|p| p as u32);
            }
            Mu::Broadcast(BroadcastConfig {
                input_idx: *input_idx as u32,
                output_idx: out,
            })
        }
        MetaCfg::Flatten { input_idx, output_idx, rank } => {
            Mu::Flatten(FlattenConfig {
                input_idx: *input_idx as u32,
                output_idx: *output_idx as u32,
                rank: *rank,
            })
        }
        // ... etc for other MetaCfg variants
        _ => panic!("Unhandled MetaCfg variant for Mu config"),
    }
}

fn string_to_opcode(tok: &str) -> Opcode {
    match tok {
        "ADD_BF16" => Opcode::AddBf16,
        "SUB_BF16" => Opcode::SubBf16,
        "MUL_BF16" => Opcode::MulBf16,
        "DIV_BF16" => Opcode::DivBf16,
        // ... etc
        _ => panic!("Unknown opcode: {}", tok),
    }
}
```

- [ ] **Step 2: Do the same for PMUGroup, IOGroup, MatmulGroup**

Implement similar functions:
- `build_pmu_group_config()` → `PMU_3META_COMPUTE_Config`
- `build_io_group_config()` → `IO_3META_Config`
- `build_matmul_group_config()` → `MATMUL_0PRE_0POST_Config`

- [ ] **Step 3: Test compilation**

```bash
cargo check
```

- [ ] **Step 4: Commit**

```bash
git add hwsim/src/hwsim/rustsim/fabric_builder.rs
git commit -m "feat: implement config-to-ReconfigurableAnyConfig translation"
```

---

### Task 4: Wire cross-group targets and complete fabric assembly

**Files:**
- Modify: `hwsim/src/hwsim/rustsim/fabric_builder.rs`

**Interfaces:**
- Consumes: Full routing table (ch_k, ch_to_dst, placement)
- Produces: Correctly populated `targets` array for each group's config

- [ ] **Step 1: Implement cross-group channel routing**

Complete the `targets` population logic:

```rust
fn compute_group_targets(
    gid: usize,
    node_ids: &[usize],
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    placement: &HashMap<usize, (usize, usize)>,
    ch_k: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
) -> [Option<GlobalPortID>; NUM_PORTS] {
    let mut targets = [None; NUM_PORTS as usize];
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    
    for (gid_iter, (_, nids, _)) in groups.iter().enumerate() {
        for &nid in nids {
            node_to_group.insert(nid, gid_iter);
        }
    }
    
    for &pidx in node_ids {
        for ch in nodes[pidx].get_outputs() {
            if let Some(&src_port) = ch_k.get(&ch) {
                if let Some(&(dst_gid, dst_pid)) = ch_to_dst.get(&ch) {
                    if dst_gid != gid {
                        // Cross-group: compute dst StreamID from dst_gid
                        let dst_compute_type = groups[dst_gid].0.parse_compute_type();
                        targets[src_port as usize] = Some(GlobalPortID {
                            sid: StreamID {
                                id: dst_gid as u32,
                                compute_type: dst_compute_type,
                            },
                            pid: dst_pid as u32,
                        });
                    }
                }
            }
        }
    }
    
    targets
}

fn parse_compute_type_from_template(template_name: &str) -> ComputeType {
    if template_name.contains("IO") {
        ComputeType::IO
    } else if template_name.contains("MATMUL") {
        ComputeType::MMU
    } else if template_name.contains("PMU") {
        ComputeType::PMU
    } else {
        ComputeType::CU
    }
}
```

- [ ] **Step 2: Integrate into build_group_config_from_templates**

Call `compute_group_targets()` to populate the targets array before building the config.

- [ ] **Step 3: Test with fabric_demo.rs as reference**

Compare generated configs against fabric_demo.rs's manual construction. Verify:
- targets arrays match expected routing
- compute types are correct
- port indices are consistent

- [ ] **Step 4: Commit**

```bash
git add hwsim/src/hwsim/rustsim/fabric_builder.rs
git commit -m "feat: complete cross-group channel routing and target computation"
```

---

### Task 5: Export builder and create integration entry point

**Files:**
- Modify: `hwsim/src/hwsim/rustsim/lib.rs`
- Optional: Modify pipeline entry point to call builder

**Interfaces:**
- Exports: `build_simulation_from_configs()` from lib
- Produces: Runnable Simulation instance ready for .eval() cycles

- [ ] **Step 1: Add fabric_builder to lib.rs**

```rust
pub mod fabric_builder;
pub use fabric_builder::build_simulation_from_configs;
```

- [ ] **Step 2: Create convenience function for quick simulation**

Add to fabric_builder.rs:

```rust
/// One-call simulation builder: load graph → place → instantiate → return Simulation
pub fn load_and_build_simulation(
    protobuf_path: &str,
    tile_size: usize,
) -> Simulation {
    // Use phased_pnr to get nodes, groups, placement, port assignments
    let (nodes, groups, placement, port_assignment) = 
        crate::hwsim::rustsim::phased_pnr::run_phased_placement_for_single_chip(
            protobuf_path, 
            tile_size,
        );
    
    build_simulation_from_configs(
        &nodes,
        &groups,
        &placement,
        &port_assignment.ch_to_port,
        &port_assignment.ch_to_dst,
    )
}
```

- [ ] **Step 3: Verify lib compiles**

```bash
cargo check --lib
```

- [ ] **Step 4: Commit**

```bash
git add hwsim/src/hwsim/rustsim/lib.rs hwsim/src/hwsim/rustsim/fabric_builder.rs
git commit -m "feat: export fabric builder and add convenience load function"
```

---

### Task 6: Test end-to-end with fabric_demo comparison

**Files:**
- Create: `hwsim/tests/fabric_builder_integration_test.rs`

**Interfaces:**
- Validates: Generated Simulation matches manual fabric_demo.rs construction
- Validates: Simulation runs without panics

- [ ] **Step 1: Create side-by-side comparison test**

```rust
#[test]
fn test_fabric_builder_matches_demo() {
    use hwsim::hwsim::rustsim::fabric_builder;
    
    // Build using old manual way (from fabric_demo.rs)
    let manual_sim = build_demo_simulation();
    
    // Build using new builder from configs
    let (nodes, groups, placement, port_assign) = load_test_fabric();
    let built_sim = fabric_builder::build_simulation_from_configs(
        &nodes,
        &groups,
        &placement,
        &port_assign.ch_to_port,
        &port_assign.ch_to_dst,
    );
    
    // Compare: both should have same number of groups, channels, etc.
    assert_eq!(manual_sim.num_groups(), built_sim.num_groups());
    assert_eq!(manual_sim.num_channels(), built_sim.num_channels());
}
```

- [ ] **Step 2: Run the test**

```bash
cargo test fabric_builder_integration_test
```

Expected: Test passes, both simulations have identical structure.

- [ ] **Step 3: Run a few cycles to verify both execute identically**

```rust
#[test]
fn test_fabric_builder_execution_matches_demo() {
    let manual_sim = build_demo_simulation();
    let built_sim = fabric_builder::build_simulation_from_configs(...);
    
    // Run both 100 cycles
    for _ in 0..100 {
        manual_sim.eval();
        built_sim.eval();
    }
    
    // Verify outputs match (or at least both completed without panics)
    assert!(manual_sim.is_valid());
    assert!(built_sim.is_valid());
}
```

- [ ] **Step 4: Commit test**

```bash
git add hwsim/tests/fabric_builder_integration_test.rs
git commit -m "test: add fabric_builder integration tests matching fabric_demo"
```

---

### Task 7: Create CLI runner and documentation

**Files:**
- Create: `hwsim/src/bin/rustsim_runner.rs` (CLI)
- Create: `hwsim/docs/RUSTSIM_FABRIC_BUILDER.md` (documentation)

**Interfaces:**
- Produces: Runnable CLI that builds and runs simulation
- Produces: Usage documentation

- [ ] **Step 1: Create rustsim_runner.rs CLI**

```rust
// hwsim/src/bin/rustsim_runner.rs
use std::env;
use hwsim::hwsim::rustsim::fabric_builder;

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 2 {
        eprintln!("Usage: {} <protobuf_path> [max_cycles]", args[0]);
        eprintln!("Example: {} fabric.pb 10000", args[0]);
        std::process::exit(1);
    }

    let pb_path = &args[1];
    let max_cycles = args.get(2)
        .and_then(|s| s.parse::<u64>().ok())
        .unwrap_or(10000);

    eprintln!("Loading fabric from {}", pb_path);
    let mut sim = fabric_builder::load_and_build_simulation(pb_path, 64);
    
    eprintln!("Running simulation for {} cycles...", max_cycles);
    for cycle in 0..max_cycles {
        sim.eval();
        
        if cycle % 1000 == 0 {
            eprintln!("Cycle {}/{}", cycle, max_cycles);
        }
        
        if sim.is_done() {
            eprintln!("Simulation completed at cycle {}", cycle);
            break;
        }
    }
    
    eprintln!("Simulation finished. Total cycles: {}", sim.cycle_count());
}
```

Add to Cargo.toml:
```toml
[[bin]]
name = "rustsim_runner"
path = "src/bin/rustsim_runner.rs"
```

- [ ] **Step 2: Write RUSTSIM_FABRIC_BUILDER.md documentation**

```markdown
# RustSim Fabric Builder

Directly instantiate and run rustsim simulations from fabric definitions using builder APIs.

## Quick Start

```bash
cargo build --release --bin rustsim_runner
./target/release/rustsim_runner fabric.pb 10000
```

## How It Works

The fabric builder:

1. **Config Collection** — Reuses the same logic as `packed_codegen.rs`:
   - Collect MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg from graph nodes
   - Same port assignments and channel routing

2. **Builder Calls** — Mirrors `fabric_demo.rs` pattern:
   - Call `Fabric::build()` to create mesh
   - Call `Group::build()` (ComputeDirect, PMUGroup, etc.) per group type
   - Call `fabric.place()` to place groups at coordinates
   - Call `fabric.dispatch()` to configure each group

3. **Execution** — Run Simulation in-process:
   - Call `.eval()` per cycle
   - Collect results/stats as needed

## Programmatic Usage

```rust
use hwsim::hwsim::rustsim::fabric_builder;

// Build simulation from configs
let sim = fabric_builder::load_and_build_simulation("fabric.pb", 64);

// Run cycles
for cycle in 0..10000 {
    sim.eval();
    if sim.is_done() { break; }
}

println!("Ran {} cycles", sim.cycle_count());
```

## Advantages over Bluespec Codegen

- **No code generation** — Direct builder API calls
- **Immediate execution** — No compilation step
- **Same fabric definitions** — Reuse packed_codegen configs
- **Interactive** — Can inspect/modify Simulation at runtime
```

- [ ] **Step 3: Commit CLI and docs**

```bash
git add hwsim/src/bin/rustsim_runner.rs hwsim/docs/RUSTSIM_FABRIC_BUILDER.md Cargo.toml
git commit -m "feat: add rustsim_runner CLI and RUSTSIM_FABRIC_BUILDER documentation"
```

---

### Task 8: Validate and polish

**Files:**
- Modify: `hwsim/src/hwsim/rustsim/fabric_builder.rs` (cleanup/polish)

**Interfaces:**
- Validates: All config types are handled
- Validates: No panics on real fabrics

- [ ] **Step 1: Run on a known fabric**

```bash
cargo run --release --bin rustsim_runner -- \
  hwsim/src/hwsim/rustsim/examples/fabric_4x4_attention_layernorm_p1_phased.pb 1000
```

Expected: Simulation runs 1000 cycles without panics.

- [ ] **Step 2: Add error handling**

Wrap panics with better error messages:

```rust
fn build_group_from_configs(...) -> Result<Group, String> {
    // Return Err instead of panic
}
```

- [ ] **Step 3: Add clippy cleanup**

```bash
cargo clippy --bin rustsim_runner --lib
cargo fmt
```

- [ ] **Step 4: Final commit**

```bash
git add hwsim/src/hwsim/rustsim/fabric_builder.rs
git commit -m "polish: add error handling and clean up fabric_builder"
```

---

## Summary

This plan creates a **direct fabric builder** that:

1. **Reuses config logic** — MetaCfg/IOCfg/etc. from packed_codegen (shared module)
2. **Calls builder APIs** — Mirrors `fabric_demo.rs` pattern (Fabric::build, dispatch, place)
3. **Single-chip** — Complete wiring for one chip (no MultiChipSystem complexity)
4. **Immediate execution** — Returns Simulation ready to .eval() cycles

**Total effort:** ~6-8 hours across 8 tasks. Much simpler than code generation because:
- No file I/O or string building
- Direct rustsim builder API calls
- Leverages existing fabric_demo.rs patterns
- Easier debugging (inspect live Simulation objects)

**Usage:**
- CLI: `rustsim_runner fabric.pb 10000`
- Programmatic: `fabric_builder::load_and_build_simulation(path, tile_size)`
