# System

## Purpose

The System directory contains the top-level composition of the Elasticy accelerator. `mkModernHeteroSystem` instantiates every functional unit (IO, CU, MMU, PMU), the VC interconnect mesh, the PMU NoC mesh for PMU-to-PMU payloads, the off-chip credit arbiter, and all four per-type schedulers — then wires them together. It is the single entry point for both simulation (`mkModernHeteroSystemTest`) and synthesis.

## Subdirectory Inventory

| Subdirectory | Description |
|------|-------------|
| `Synth/` | Synthesizable wrapper modules for arbiters, broadcasts, the interconnect, and the instruction decoder. Provides explicit BSC synthesis boundaries to control Verilog module hierarchy. |

## Files at This Level

| File | Description |
|------|-------------|
| `ModernHeteroSystem.bsv` | Top-level system module (`mkModernHeteroSystem`) and testbench (`mkModernHeteroSystemTest`). Instantiates all resources, schedulers, interconnects, and off-chip credit management; wires everything together. |
| `ModernHeteroSystemImports.bsv` | Shared type definitions (resource counts, grid parameters, off-chip credit tuning knobs), coordinate-mapping functions (index ↔ grid position for each compute type), and helper functions (`locationToLinear`, `idToStorageLocation`, `storageLocationToId`). Imported by nearly every file in the project. |
| `FIFONto1.bsv` | Generic N-to-1 FIFO arbiter (`mkFIFO_Nto1`), commit-based N-to-1 arbiter (`mkCommit_Nto1_CommitToFIFOF`), 1-to-N demux (`mkFIFO1ToN`), and 1-to-N broadcast (`mkBroadcast_1toN`). Foundational building blocks for all inter-unit communication. |

## How Subdirectories Compose

1. **`FIFONto1.bsv`** defines the generic arbiter and broadcast primitives.
2. **`Synth/`** wraps those primitives at concrete resource counts (e.g., `mkRequestArbiter_IO` with `NUM_IO * NUM_PORTS` inputs) behind `(* synthesize *)` boundaries.
3. **`ModernHeteroSystemImports.bsv`** defines the numeric types (`NUM_IO`, `NUM_CU`, `NUM_PMU`, etc.), grid dimensions, coordinate functions, and off-chip credit parameters that parameterize everything.
4. **`ModernHeteroSystem.bsv`** imports all of the above plus the `Scheduler` and `Reconfigurable_*` packages, instantiates every unit, and generates the wiring rules (fabric connections, scheduler plumbing, request/response arbitration and broadcast, off-chip credit sampling, PMU neighbor/BFS/NoC channels).

## Key Interfaces

### `ModernHeteroSystem`

The top-level interface exposed by `mkModernHeteroSystem`:

| Method / Sub-interface | Type | Description |
|------------------------|------|-------------|
| `decoder` | `InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS)` | Instruction decoder for loading program configs from a serialized byte stream. |
| `sched_io` | `Scheduler#(NUM_IO, ...)` | IO scheduler — write configs, start, query finished. |
| `sched_compute` | `Scheduler#(NUM_CU, ...)` | Compute (CU) scheduler. |
| `sched_matmul` | `Scheduler#(NUM_MMU, ...)` | Matmul (MMU) scheduler. |
| `sched_pmu` | `Scheduler#(NUM_PMU, ...)` | PMU scheduler. |
| `is_initialized` | `Bool` | Always `True`; ready flag for the testbench. |
| `print_all_pmu_stats` | `Action` | Dump PMU performance counters to the simulation log. |

### External IO memory ports

`ModernHeteroSystem` exposes `memory_requests[io]` (`Get#(AddressRequest)`)
and `memory_responses[io]` (`Put#(Tile)`) for every `NUM_IO` group. The IO
index is the same index used by the system's IO placement and credit arbiter.
`MultiChipSystem` and `ChipletSystem` expose these interfaces as
`memory_requests[chip][io]` and `memory_responses[chip][io]`, where
`chip = cy * CHIPS_X + cx`.

These are direct interface forwards: requests and responses retain the IO
group's readiness, backpressure, and credit handling. An external memory
attachment must return each read response on the same `[chip][io]` port that
issued its request. Writes commit on request acceptance and do not take a
read response. No memory model, arbitration, or response routing is added
at the system boundary.

Compile with `SYNTHESIS` or `ADDRESS_STREAM_EXTERNAL_MEMORY` when attaching
external memory. Without either define, the existing file backend remains
attached for Bluesim; do not also drive the exposed memory interfaces in
that mode. The built-in system runner testbenches do not attach external
memory: external-memory mode requires a caller that services these ports.

For a package/type check of these exported interfaces:

```sh
system_memory_build=$(mktemp -d "${TMPDIR:-/tmp}/system-memory-reexport.XXXXXX")
LC_ALL=C bsc -u -cpp -Xcpp -Wno-invalid-pp-token -no-elab \
  -D ADDRESS_STREAM_EXTERNAL_MEMORY \
  -bdir "$system_memory_build" -info-dir "$system_memory_build" \
  -p 'src:src/Misc:src/SMU:src/Cache:src/OffChip:src/Handshake:src/SCU:src/SCU/Operators:src/SCU/Groups:src/SCU/elements:src/Scheduler:src/Scheduler/Synth:src/Interconnect:src/System:src/System/Synth:res:+' \
  src/System/ChipletSystem.bsv
```

This checks `ModernHeteroSystem.bsv`, `MultiChipSystem.bsv`, and
`ChipletSystem.bsv`, including the exported vector interfaces. It does not
establish full-system elaboration, scheduling, or runtime memory behavior.
See [address-stream verification](../../docs/address-stream.md#verification)
for the external-memory wrapper RTL and IO-group runtime tests.

### `FIFO_Nto1_IFC#(n, t)`

| Sub-interface | Description |
|---------------|-------------|
| `inputs_fifo` | `Vector#(n, FIFOF#(t))` — N input FIFOs to enqueue into. |
| `out` | `FIFOF#(t)` — Single output; dequeues from the first non-empty input. |
| `outWithIndex` | `FIFOF#(Tuple2#(UInt#(TLog#(n)), t))` — Output tagged with the winning input index. |

`mkFIFO_Nto1` uses fixed priority. `mkFairFIFO_Nto1` provides the same
interface with dequeue-driven round-robin selection for clients that require
bounded starvation freedom, including embedded local-scheduler ingress.

### `Broadcast_1toN_IFC#(n, t)`

| Sub-interface | Description |
|---------------|-------------|
| `in` | `FIFOF#(t)` — Single input FIFO. |
| `outputs` | `Vector#(n, SendCommit#(Maybe#(t)))` — N commit-based outputs; each consumer independently acknowledges. |

## Dependencies

- **BSV libraries**: `Vector`, `FIFOF`, `FIFO`, `GetPut`, `Connectable`, `StmtFSM`, `SpecialFIFOs`, `BuildVector`, `DReg`, `ConfigReg`
- **Interconnect**: `VCInterconnect`, `NeighborInterconnect`, `Routing`, `InterconnectTypes`
- **Resources**: `Reconfigurable_COMPUTE_DIRECT`, `Reconfigurable_MATMUL_2BUF_1BUF`, `Reconfigurable_PMU_3META_COMPUTE`, `Reconfigurable_IO_3META`
- **Scheduler**: `Scheduler`, `SchedulerImport`
- **Handshake/Config**: `Configs`, `Reconfigurable_Any`, `SerDesInstruction`, `CommitToFIFO`, `CommitIfc`, `HandshakeTypes`
- **PMU subsystem**: `PMUTypes`, `OffChipCredit`

## Design Decisions

- **Flat instantiation in a single module**: All resources and interconnects are instantiated inside `mkModernHeteroSystem` rather than in a hierarchy of sub-modules. This gives BSC full visibility for cross-module scheduling and optimization, at the cost of longer compile times for large grid sizes.
- **Per-client off-chip credit sampling**: Each IO unit and PMU gets its own `oc_sample_*` rule that writes a `ConfigReg` for read/write want bits. A central `mkOffChipCreditMultiArbiter` reads all want bits and issues grants. Splitting into per-client rules avoids a single monolithic rule whose guard would create a cross-product mux over all PMUs (multi-GB compile RAM).
- **Request demuxing by `ComputeType`**: Incoming handshake requests from all units are first merged into a single `requests_all` FIFO, then demultiplexed by `compute_type` into per-scheduler FIFOs. This keeps each scheduler's `put_request` interface clean and avoids N² wiring.
- **Fabric injection at (0,0)**: All scheduler-generated packets (reconfig commands, forwarded requests) are injected into the VC interconnect at grid node (0,0) through a 4-way arbiter. This simplifies routing — every scheduler output enters the fabric at the same origin.
- **PMU NoC mesh**: PMU-to-PMU payloads (stores, load responses, accumulation traffic) route XY over `mkNeighborMesh`, a 5-port crossbar router per neighbor-grid slot with an 8-entry arrival queue. The five BFS control channels stay point-to-point between adjacent endpoints and relay through the PMUs. PMU coordinates are chip-wide: `set_spill_origin` gives the node's neighbor-grid origin and adjacent nodes at relocation, and `spill_edge_*` export each edge port's NoC link and control channels as DAM spill lanes (sim/dam/node/NodeWorker.bsv).
- **Testbench FSM pattern**: `mkModernHeteroSystemTest` uses `mkAutoFSM` with a three-phase sequence: (1) decode and load all configs via the instruction decoder, (2) start all schedulers, (3) `await` all schedulers finished. This is the standard pattern for all Elasticy test harnesses.
