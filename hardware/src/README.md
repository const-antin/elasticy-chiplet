# src/ — Elasticy Architecture Source

## Purpose

This is the root source directory for the Elasticy hardware architecture, a reconfigurable spatial accelerator for machine learning workloads (attention, GEMM, layernorm, etc.). The architecture consists of a 2D mesh of heterogeneous compute and memory tiles connected by a packet-switched interconnect, with a centralized scheduler that programs group configurations phase by phase. All source is written in BSV (Bluespec SystemVerilog).

## Architecture Overview

```
                    ┌─────────────────────────────────────────┐
                    │              Scheduler                   │
                    │  (resolves virtual→physical ports,       │
                    │   dispatches configs, manages phases)    │
                    └────────────────┬────────────────────────┘
                                     │ configs + routing
                    ┌────────────────▼────────────────────────┐
                    │           Interconnect                    │
                    │  (2D mesh, XY routing, virtual channels) │
                    └──┬────┬────┬────┬────┬────┬────┬────┬───┘
                       │    │    │    │    │    │    │    │
                    ┌──▼──┐ │ ┌──▼──┐ │ ┌──▼──┐ │ ┌──▼──┐
                    │ SCU │ │ │ SCU │ │ │ SCU │ │ │ SCU │  ← compute tiles
                    │tile │ │ │tile │ │ │tile │ │ │tile │    (Groups of elements)
                    └──┬──┘ │ └──┬──┘ │ └──┬──┘ │ └──┬──┘
                       │    │    │    │    │    │    │    │
                    ┌──▼──┐ │ ┌──▼──┐ │ ┌──▼──┐ │ ┌──▼──┐
                    │ PMU │◄┼►│ PMU │◄┼►│ PMU │◄┼►│ PMU │  ← memory tiles
                    │     │ │ │     │ │ │     │ │ │     │    (2D PMU mesh)
                    └──┬──┘   └──┬──┘   └──┬──┘   └──┬──┘
                       │         │         │         │
                    ┌──▼─────────▼─────────▼─────────▼──┐
                    │          OffChip / DRAM             │
                    │  (credit-gated bandwidth shaper)    │
                    └────────────────────────────────────┘
```

## Fabric Layout (GRID_N = 4)

The VC interconnect grid is **9 wide × 10 tall** (`HETERO_IC_WIDTH = 2*GRID_N+1`, `HETERO_IC_HEIGHT = 2*GRID_N+2`). Four tile types occupy the grid in a fixed interleaving pattern. IO units line three edges; MMU and CU tiles alternate on a checkerboard in the interior; PMUs fill the remaining positions across all interior rows.

```
       x=0   x=1   x=2   x=3   x=4   x=5   x=6   x=7   x=8
y=0  [ sch]   IO    .      IO    .      IO    .      IO    .
y=1    IO    MMU   PMU    MMU   PMU    MMU   PMU    MMU   PMU
y=2    .     PMU    CU    PMU    CU    PMU    CU    PMU    CU
y=3    IO    MMU   PMU    MMU   PMU    MMU   PMU    MMU   PMU
y=4    .     PMU    CU    PMU    CU    PMU    CU    PMU    CU
y=5    IO    MMU   PMU    MMU   PMU    MMU   PMU    MMU   PMU
y=6    .     PMU    CU    PMU    CU    PMU    CU    PMU    CU
y=7    IO    MMU   PMU    MMU   PMU    MMU   PMU    MMU   PMU
y=8    .     PMU    CU    PMU    CU    PMU    CU    PMU    CU
y=9    .      IO   PMU     IO   PMU     IO   PMU     IO   PMU
```

| Tile type | Group module | Count | Grid positions |
|-----------|-------------|-------|----------------|
| IO | `Reconfigurable_IO_3META` | 12 (3×GRID_N) | Top edge (odd x, y=0), left edge (x=0, odd y), bottom edge (odd x, y=9) |
| MMU | `Reconfigurable_MATMUL_2BUF_1BUF` | 16 (GRID_N²) | Odd x, odd y in the interior (y=1,3,5,7) |
| CU | `Reconfigurable_COMPUTE_DIRECT` | 16 (GRID_N²) | Even x, even y in the interior (y=2,4,6,8) |
| PMU | `Reconfigurable_PMU_3META_COMPUTE` | 36 (GRID_N × (2×GRID_N+1)) | All remaining interior positions — checkerboard complement of MMU/CU |
| (0,0) | — | 1 | Scheduler injection point; all config packets enter the fabric here |

**Coordinate functions** mapping linear indices to (x,y) positions are defined in `System/ModernHeteroSystemImports.bsv`: `io_x/io_y`, `mmu_x/mmu_y`, `cu_x/cu_y`, `pmu_gx/pmu_gy`, with corresponding inverse functions `*_coords_to_id`.

## Subdirectory Inventory

| Subdirectory | Description |
|------|-------------|
| `SCU/` | **Streaming Compute Unit** — all compute-side logic in three layers: `Operators/` (atomic compute primitives), `elements/` (reconfigurable wrappers), `Groups/` (composed tiles). Implements arithmetic, GEMM, and ~20 stream-manipulation operators. |
| `SMU/` | **Storage/Memory Unit (PMU)** — the distributed memory subsystem. Each PMU stores/loads streams of tiles with virtual pointer indirection, three-tier storage (on-chip BRAM → neighbor PMU → off-chip DRAM), eviction, accumulation RMW, and token-based flow control. |
| `Interconnect/` | **On-chip communication fabric** — packet-switched 2D mesh with XY dimension-order routing. Routes `ChannelMessage` data between compute tiles, memory tiles, and IO. |
| `Handshake/` | **Connection setup protocol** — resolves virtual port IDs to physical (x,y) coordinates via the scheduler before data flows. Combinational pass-through in steady state. |
| `Scheduler/` | **Reconfiguration and routing** — centralized scheduler that maps virtual port IDs to physical locations, dispatches per-element configurations, and manages phase transitions (waiting for end tokens before reconfiguring). |
| `System/` | **Top-level composition** — instantiates the full 2D grid of SCU tiles and PMUs, the interconnect fabric, the scheduler, and the off-chip interface. Contains the synthesizable top module. |
| `OffChip/` | **Off-chip memory interface** — credit-based off-chip bandwidth shaper (token-bucket arbitration) that gates read/write access across all PMU and IO requestors. Cycle-accurate DRAM timing is integrated via Ramulator2 in `hardware/sim/ramulator_io/` and enabled via `offchip_memory` in `designs/*.json`. |
| `Misc/` | **Utilities** — helper modules (file readers, routing helpers, etc.) used across the codebase. |

## Files at This Level

| File | Description |
|------|-------------|
| `Types.bsv` | Core type definitions used everywhere: `Tile` (TILE_SIZE x TILE_SIZE packed BF16 scalars), `Scalar` (Int#(16)), `StopToken` (UInt#(8)), `EndToken` (Bit#(1)), `Data` (tagged union: Tile/Ref/Scalar/EndToken), `ChannelMessage` (body + GlobalPortID + counter), `ChannelMessageBits`, `ConfiguredState` enum, `Location`/`Coords`, tile arithmetic functions (`add_tile`, `mul_tile`, `matmul_t_tile`, etc.). |
| `Parameters.bsv` | Compile-time architecture parameters: `TILE_SIZE` (4), `SETS` (128 on-chip sets), `FRAMES_PER_SET` (8), `OFFCHIP_SETS` (1024), `GRID_N` (4, determines mesh size), `NUM_PORTS` (4 per element), `NUM_STAGES` (4 pipeline stages per tile), `SCALAR_W` (16-bit), `BFS_DEPTH` (2, neighbor search depth), `OFFCHIP_LATENCY` (4 cycles), Ramulator configuration, interconnect dimensions. |
| `Operation.bsv` | Legacy `Operation_IFC` interface (put/get pattern) and debug printing helpers. Contains `mkTileReader` for file-based tile loading. Mostly used by older test infrastructure. |
| `DebugFlags.bsv` | Centralized debug-flag header (included via `` `include ``). Each subsystem has a `DEBUG_*` define that toggles `$display` calls. Also provides `get_time()` helper. |
| `SelectGenHelper.bsv` | File-backed selector table reader/writer. `mkSelectGenReader` loads a hex file into a 64-entry register table for single-cycle random reads. `mkSelectGenEncoder` writes selector tables to hex files. Used by the IO unit's SelectGen operator. |

## Key Data Flow

1. **Configuration phase**: Scheduler sends packed configs to each tile's Group, which dispatches to its elements' `set_new_config` methods.
2. **Execution phase**: IO units generate input streams (tiles with StopTokens). Tiles flow through the interconnect to compute elements (Scalar/Matmul/Meta units), through PMUs for buffering, and back out. StopTokens encode hierarchical stream boundaries; EndTokens signal phase completion.
3. **Completion**: When all elements report `all_outputs_end_token_dequeued() == True`, the scheduler can reconfigure for the next phase.

**No mid-stream preemption**: In the current design, streams always run to completion before reconfiguration. No stream is ever preempted mid-execution. Some modules retain idle/preemption-related code paths from an earlier design, but these are not exercised at runtime.

## Dependencies

- `bsc-contrib/` — BSV standard library extensions (AMBA fabrics, etc.)
- `sim/ramulator_io/` — optional Ramulator2 cycle-accurate DRAM timing bridge (built on demand via `hardware/sim/ramulator_io/build_ramulator.py`)
- `CommitIfc` — BSV library package for the commit handshake protocol
