# Interconnect — On-Chip Communication Fabric

## Purpose

The Interconnect directory implements a parameterized 2D mesh Network-on-Chip (NoC) that routes `ChannelMessage` data between SCU tiles and PMU memory units. Each node in the mesh corresponds to a physical (x, y) grid location. The fabric provides credit-based flow control, deterministic XY routing, and optional virtual-channel (VC) support with dual-width mesh links for higher bandwidth.

## Key Concepts

- **XY Routing**: All messages are routed dimension-ordered — first along the X axis, then along the Y axis. This guarantees deadlock freedom without requiring additional turn restrictions.
- **Flit-Based Transport**: Data travels as `Flit` structs carrying a payload, source coordinates `(src_x, src_y)`, and destination coordinates `(x, y)`. Virtual-channel variants (`VCFlit`) add a `vc` field to multiplex independent streams over shared physical links.
- **Credit-Based Flow Control**: Each input unit tracks credits for its downstream destination. A flit is only injected when credits are available. Output units return credits to the source after consuming a flit. Cancel/terminate and unblock messages bypass the credit system (`credit-free`).
- **Dual-Lane Mesh Links (VC variant)**: The VC interconnect carries up to 2 flits per cycle per physical mesh link via `WideVCFlit`. Two independent arbitration lanes (lane 0 and lane 1) per direction select from the same input pool; lane 1 skips whatever lane 0 selected to avoid double-dequeue.
- **Full link utilization guarantee**: The router is designed so that if *any* flit wants to traverse a link, it will — every cycle. This is achieved through several interlocking mechanisms:
  1. **`(* fire_when_enabled *)`** on all routing rules: BSC guarantees a routing rule fires whenever its guard is satisfied (i.e., at least one input FIFO has a flit destined for that direction).
  2. **Dual-lane arbitration with skip logic**: Each mesh direction has two independent output lanes. Lane 0 picks a winner from all eligible input FIFOs. Lane 1 reads lane 0's winner via an `RWire` and *skips* that FIFO, selecting a different source. This means if 2+ flits want the same direction, both lanes fire, achieving 2 flits/cycle per physical link.
  3. **PulseWireOR-based dequeues**: Each input FIFO's dequeue is driven by a `PulseWireOR`, which is conflict-free across rules. This allows lane 0 and lane 1 to dequeue from different FIFOs in the same cycle without scheduling conflicts.
  4. **Independent per-lane ack wires**: Each lane has its own output `RWire` and ack `PulseWire`, so the two lanes never contend with each other.
- **Round-Robin Fairness**: VC arbitration rotates across virtual channels (`vc_prio`) and alternates external-vs-directional priority (`ext_prio`) each cycle to prevent starvation.
- **Routing Translation**: Virtual stream IDs are resolved to physical (x, y) coordinates via the `RoutingTranslator`, which caches lookup results and supports explicit NoC bypass routing via `Tag_NoC` messages.
- **Position (0, 0) Special Case**: The top-left corner node is excluded from the credit system because the preemption unit there sends to multiple targets.

## File Inventory

| File | Description |
|------|-------------|
| `InterconnectTypes.bsv` | Shared type definitions: `DataWithTarget`, `Flit`, `VCFlit`, `WideVCFlit`, `Credit`, VCID, and credit slot constants. |
| `Interconnect.bsv` | Base single-channel mesh interconnect. Defines `mkRouter` (XY routing), `mkInputUnit` (credit-gated injection), `mkOutputUnit` (delivery + credit return), and `mkInterconnect` (full grid assembly with horizontal/vertical connections). |
| `Routing.bsv` | `mkRoutingTranslator` — translates virtual `GlobalPortID` stream addresses to physical (x, y) coordinates by issuing lookup requests and caching entries. Supports invalidation and explicit NoC target bypass. |
| `NeighborInterconnect.bsv` | The PMU NoC: an XY mesh of 5-port crossbar routers over the neighbor grid carrying `PMUNocBits` (stores, load responses, accumulation traffic). One rule moves every router's flits per cycle, so each router forwards on all outputs at once. Backpressured, credit-free; every slot has a router, holes included. Routers use chip-wide coordinates; edge ports (`SpillLane`) join adjacent DAM nodes. |
| `SynthNeighborMesh.bsv` | Tiled synthesis wrapper for `mkNeighborMesh_PMUGrid`: assembles the PMU NoC from reusable synthesized `3x2` (`mkFreezeNeighborCell`/`mkFreezeNeighborCellOdd`) and `3x1` (`mkFreezeNeighborBottom`/`mkFreezeNeighborBottomOdd`) tiles (with `1x1` fallback tiles for non-3×2-aligned slices) instead of a monolithic mesh. |
| `VCInterconnect.bsv` | Virtual-channel interconnect with 4 VCs per node. Implements `mkVCRouter4` (dual-lane per-VC XY router with 36 input FIFOs per node), `mkVCInputUnit`/`mkVCOutputUnit` (credit-managed injection/delivery with per-VC tracking), and `mkVCInterconnect` (full grid assembly). Includes built-in link utilization and contention statistics. |
| `VCInterconnectTiled.bsv` | Hierarchical tiled assembly for large grids. Defines `mkVCTile2x2` (2×2 tile with exposed edge links) and top-level modules `mkTiledVCInterconnect2x2` (4×4 grid from four tiles) and `mkTiledVCInterconnect5x4` (5×4 grid using tiles for columns 0–3 plus a standalone column 4). |

## Key Interfaces

- **`InterconnectIfc#(width, height)`** — Primary interface for the base interconnect. Exposes `recv` (2D vector of `RecvCommit#(DataWithTarget)` for injection) and `get`/`get_maybe` (2D vector of `SendCommit` for delivery) indexed by `[y][x]`.
- **`VCInterconnectIfc#(width, height, num_ports)`** — VC interconnect interface. Same structure as above but with an additional port dimension `[y][x][port]`, supporting `num_ports` (typically 4) independent virtual channels per grid node.
- **`Router#(data_t)`** — Single-node XY router with 5 bidirectional ports: `top`, `bottom`, `left`, `right`, `ext`. Methods are `put_*` for injection and `into_*` for extraction.
- **`VCRouterIfc#(data_t, num_vcs)`** — VC router with dual-lane outputs per mesh direction (`out_top_0`/`out_top_1`, etc.), 4 single-flit ext outputs, per-sublane input methods, and contention/demand statistics.
- **`RoutingTranslator`** — Provides a `Get#(DataWithTarget)` interface (resolved data with physical coordinates) and a `RecvCommit` interface accepting raw `(ChannelMessageBits, Bool)` tuples from compute units.
- **`InputUnitIfc` / `VCInputUnitIfc`** — Credit-gated input stage accepting `DataWithTarget` via `RecvCommit` and producing flits for the router.
- **`OutputUnitIfc` / `VCOutputUnitIfc`** — Delivery stage buffering flits from the router and presenting them via `SendCommit` to compute units, returning credits upstream.

## Dependencies

| Directory | Usage |
|-----------|-------|
| `src/Types/` | `ChannelMessage`, `ChannelMessageBits`, `XLoc`, `YLoc`, `GlobalPortID`, `StreamID`, `Coords`, `ChannelMessage` body tags (`Tag_Terminate`, `Tag_NoC`, `Tag_Unblock`). |
| `src/Parameters/` | Grid dimensions (`NUM_PMUS_X`, `NUM_PMUS_Y`, `NUM_PORTS`), type-level numerics. |
| `src/Handshake/` | `CommitIfc` (`SendCommit`, `RecvCommit`) — the handshake protocol used for all injection/delivery interfaces. |
| `src/DebugFlags.bsv` | Compile-time debug toggles (`DEBUG_INTERCONNECT`, `DEBUG_ROUTING`, `DEBUG_IC_STATS`). |

## Design Decisions

- **Separate data and credit networks**: The base interconnect instantiates a parallel mesh of credit routers alongside the data routers. Credits travel backwards through the same XY routing topology, keeping the two flows decoupled and avoiding deadlock between data and credit paths.
- **Credit reset on target change**: When an input unit detects a new destination `(x, y)`, it resets its credit counter to `initial_credit - 1` rather than waiting for old credits to drain. This allows fast stream switching at the cost of potentially over-buffering at the old destination.
- **Position (0, 0) bypasses credits**: The preemption unit at the top-left corner fans out to multiple targets. Since it never exceeds the buffering capacity of any single target, it is unconditionally allowed to inject without credit checks, simplifying the control logic.
- **VC router uses flat FIFO arrays, not Vector**: The 36 per-node input FIFOs and their dequeue PulseWires are declared individually rather than as `Vector` elements. This avoids BSC scheduling issues with indexed vector methods inside combinational arbitration logic and gives the compiler maximum flexibility for per-FIFO optimization.
- **Tiled hierarchical assembly**: Large grids (4×4, 5×4) are built from synthesized 2×2 tiles with exposed edge links. This reduces BSC elaboration time and enables separate synthesis of each tile, at the cost of an extra cycle of latency at tile boundaries.
- **Dual-lane arbitration with skip logic**: Each mesh direction in the VC router supports two flits per cycle. Lane 1 reads lane 0's winner via an RWire and skips that source, avoiding double-dequeue without requiring a two-phase arbitration pipeline.
- **Cancel/terminate messages are credit-free**: `Tag_Terminate` and `Tag_Unblock` messages bypass credit checks at injection and do not generate return credits at delivery, ensuring control signals are never blocked by data backpressure.
