# RustSim Fabric Builder Documentation

## Overview

The RustSim Fabric Builder provides a complete Rust port of the Elasticy accelerator, running on top of the `bsv_runtime` wire-free dataflow engine. It supports building, configuring, and simulating complex hardware fabrics with multiple group types, interconnects, and scheduling mechanisms.

## Key Features

- **Config-based Fabric Instantiation**: Load hardware configurations from protobuf and automatically build equivalent simulations
- **Multiple Group Types**: Support for ComputeDirect, Io3Meta, Pmu3MetaCompute, Matmul0Pre0Post, and MetaChain3 groups
- **Hierarchical Scheduling**: Priority/order-based scheduler for coordinating multi-fragment configuration bursts
- **Mesh-based Interconnect**: Credit-gated routing between placed groups on a configurable grid
- **Meta-unit Framework**: Rich set of meta-units (Broadcast, Flatten, Promote, Reassemble, etc.) for dataflow control

## Entry Points

### 1. `build_simulation_from_configs()`

Build a complete simulation directly from configuration maps.

```rust
use elasticy::build_simulation_from_configs;
use std::collections::HashMap;

let simulation = build_simulation_from_configs(
    &all_nodes,              // All hardware nodes
    meta_by,                 // Per-node MetaCfg maps (by group)
    comp_by,                 // Per-node ComputeCfg maps (by group)
    io_by,                   // Per-node IOCfg maps (by group)
    pmu_by,                  // Per-node PMUCfg maps (by group)
    mmu_by,                  // Per-node MMUCfg maps (by group)
    &groups,                 // [(name, node_ids, node_types)]
    placement,               // group_id -> Location
    &ch_k,                   // channel_id -> source_port
    &ch_to_dst,              // channel_id -> (dst_group, dst_port)
);

// Now you can run the simulation
simulation.run(1000);  // Run 1000 cycles
```

### 2. `load_and_build_simulation()`

Load a graph from protobuf and build a ready-to-run simulation.

```rust
use elasticy::load_and_build_simulation;

let mut simulation = load_and_build_simulation(
    "path/to/config.pb",  // Protobuf file path
    64,                   // Tile size
);

// Run the simulation
simulation.run(500);
```

### 3. `simulate_fabric()`

Convenience function to load, build, and run a simulation in one call.

```rust
use elasticy::simulate_fabric;

let cycles_executed = simulate_fabric(
    "path/to/config.pb",  // Protobuf file path
    1000,                 // Max cycles to run
);

println!("Executed {} cycles", cycles_executed);
```

## CLI Tool

### Building the CLI

```bash
cd hwsim/src/hwsim/rustsim
cargo build --release --bin rustsim_runner
```

### Usage

```bash
./target/release/rustsim_runner <protobuf_path> [max_cycles]
```

### Examples

Run simulation with default 1000 cycles:
```bash
./target/release/rustsim_runner config.pb
```

Run simulation with custom cycle count:
```bash
./target/release/rustsim_runner config.pb 500
```

### Output

```
Loading fabric from: config.pb
Loaded fabric successfully
Running 500 cycles...
Complete at cycle 500

Simulation Statistics:
  Total cycles run: 500
  Status: SUCCESS
```

## Group Types

### ComputeDirect

A compute group with two compute units (CU1, CU2) and one meta unit (MU1).

```rust
use elasticy::groups::ComputeDirect;

let group = ComputeDirect::build(&mut sim);
```

Supported operations:
- Compute Units: UnaryMap, BinaryMap, Accum, AccumBigTile
- Meta Units: Broadcast, Flatten, Promote, etc.

### Io3Meta

An I/O group with one I/O unit and up to three meta units.

```rust
use elasticy::groups::Io3Meta;

let group = Io3Meta::build(&mut sim);
```

Supported I/O operations:
- ARLinear, ARDynamic, ARRandom (reads)
- AWLinear, AWRandom (writes)
- SelectGen, MetaDataGen

### Pmu3MetaCompute

A processing module unit group combining PMU, meta, and compute capabilities.

```rust
use elasticy::groups::Pmu3MetaCompute;

let group = Pmu3MetaCompute::build(&mut sim);
```

Supported operations:
- PMU: Bufferize (with optional parallelization)
- Meta Units: Broadcast, Flatten, etc.
- Compute Units: UnaryMap, BinaryMap, Accum

### Matmul0Pre0Post

A matrix multiplication group with pre and post-processing.

```rust
use elasticy::groups::Matmul0Pre0Post;

let group = Matmul0Pre0Post::build(&mut sim);
```

### MetaChain3

A meta-only group with three meta units (MU1, MU2, MU3).

```rust
use elasticy::groups::MetaChain3;

let group = MetaChain3::build(&mut sim);
```

## Configuration Conversion

The fabric builder automatically converts high-level configuration enums to rustsim-compatible configurations:

- `MetaCfg` → `ReconfigurableMetaUnitConfig` (Mu)
- `ComputeCfg` → `ReconfigurableComputeUnitConfig` (Cu)
- `IOCfg` → `ReconfigurableIoUnitConfig` (Io)
- `PMUCfg` → `BufferizeConfig` (Pmu)
- `MMUCfg` → `ReconfigurableMatmulUnitConfig` (Mm)

All conversions handle index mapping, array sizing, and fallback opcodes automatically.

## Fabric Placement and Routing

Groups are placed on a 2D mesh grid:

```rust
use elasticy::types::Location;

let location = Location { x: 1, y: 2 };
fabric.place(&mut sim, location, group_recvs, group_sends, group_id);
```

Cross-group routing is configured via the `targets` field in each group's configuration:

```rust
use elasticy::types::GlobalPortID;
use elasticy::params::NUM_PORTS;

let mut targets = [None; NUM_PORTS];
targets[0] = Some(GlobalPortID {
    sid: StreamID { id: 1, compute_type: ComputeType::CU },
    pid: 0,
});
```

## Testing

Run the integration tests:

```bash
cd hwsim/src/hwsim/rustsim
cargo test fabric_builder_integration
```

Tests verify:
- Manual fabric builder vs. instantiator equivalence
- Group and channel counts
- Placement correctness
- Stable simulation for 100+ cycles
- All three entry points are callable

## Performance Notes

- Simulation performance scales with fabric size and cycle count
- Typical throughput: 10M-100M cycles/second for small fabrics
- Use `--release` builds for production runs

## Troubleshooting

### Protobuf Loading Fails
Ensure the protobuf file exists and is in the correct format expected by `simple_step_perf_parser`.

### Simulation Panics
Check that all group placements are within the fabric grid bounds (0..grid_size).

### Slow Simulation
Use `cargo build --release` for optimized builds. Profile with `perf` or `flamegraph`.

## Architecture

```
┌─────────────────────────────────────────────┐
│ load_and_build_simulation()                 │
│ (Protobuf → Configs → Simulation)           │
└──────────────────┬──────────────────────────┘
                   │
                   v
┌─────────────────────────────────────────────┐
│ build_simulation_from_configs()             │
│ (Configs → Groups → Fabric → Placement)     │
└──────────────────┬──────────────────────────┘
                   │
                   v
┌──────────────────────────────────────────────────────────┐
│                  Fabric (bsv_runtime)                   │
│  ┌───────────┐  ┌───────────┐  ┌───────────┐            │
│  │ Group A   │  │ Group B   │  │ Group C   │  ...       │
│  │ (ComputeD)│  │ (Io3Meta) │  │ (Pmu3MC)  │            │
│  └─────┬─────┘  └─────┬─────┘  └─────┬─────┘            │
│        │               │               │                 │
│        └───────────────┴───────────────┘                 │
│        Mesh Interconnect (Credit-gated)                 │
└──────────────────────────────────────────────────────────┘
```

## Further Reading

- `src/lib.rs` - Module exports and public API
- `src/fabric_builder.rs` - Config conversion and simulation building
- `src/fabric.rs` - Fabric mesh implementation
- `src/groups/*` - Group implementations
- `examples/fabric_demo.rs` - Runnable example of manual fabric building
- `tests/fabric_builder_integration_test.rs` - Integration tests
