# System/Synth

## Purpose

This directory contains synthesizable wrapper modules for the interconnect infrastructure used by `mkModernHeteroSystem`. Each file stamps out a `(* synthesize *)` boundary around a generic arbiter, broadcast, or interconnect module, specialized to the concrete resource counts and port widths of the Elasticy architecture. This forces BSC to compile each as a separate Verilog module, improving compile times and enabling hierarchical place-and-route.

## Key Concepts

- **Per-type specialization**: Most wrappers are instantiated once per compute type (IO, CU, MU, MMU, PMU) and sometimes once for the top-level cross-type arbiter. The fanout (`n`) is typically `NUM_<type> * NUM_PORTS`.
- **N-to-1 arbiters**: Merge multiple input FIFOs into a single output, using priority-indexed selection (`findIndex` of first non-empty).
- **1-to-N broadcasts**: Fan a single input FIFO out to all consumers via `SendCommit#(Maybe#(t))`, where each consumer independently acknowledges.
- **Commit-based arbiters**: `Commit_Nto1` variants use the `RecvCommit` handshake protocol instead of bare FIFOs, for channels that require explicit commit/ack semantics.

## File Inventory

| File | Description |
|------|-------------|
| `SynthRequestArbiter.bsv` | N-to-1 request arbiters (`FIFO_Nto1_IFC`) for each compute type plus a 5-way top-level arbiter that merges per-type outputs. Carries `Tuple2#(Location, RequestChannel)`. |
| `SynthResponseArbiter.bsv` | N-to-1 response arbiters (`FIFO_Nto1_IFC`) for each compute type plus a 5-way top-level arbiter. Carries `ResponseChannel`. |
| `SynthResponseBroadcast.bsv` | 1-to-N response broadcasts (`Broadcast_1toN_IFC`) for each compute type. Fans a single `ResponseChannel` to all ports of all units of that type. |
| `SynthInvalidationArbiter.bsv` | 5-way commit-based arbiter (`Commit_Nto1_IFC`) that merges invalidation signals (`GlobalPortID`) from all compute-type groups. |
| `SynthInvalidationBroadcast.bsv` | 1-to-N invalidation broadcasts per compute type. Fans a single `GlobalPortID` invalidation to all ports of all units of that type. |
| `SynthUnblockArbiter.bsv` | N-to-1 commit-based unblock arbiters per compute type, plus a 5-way FIFO-based top-level arbiter. Carries `StreamID` unblock notifications. |
| `SynthInterconnect.bsv` | Synthesizes `mkVCInterconnect` at the system's grid dimensions (`HETERO_IC_WIDTH × HETERO_IC_HEIGHT`) with `NUM_PORTS` virtual channels and configurable credit slots. |
| `SynthInstructionDecoder.bsv` | Synthesizes `mkInstructionDecoder` specialized to `AnyGroupConfig` with `NUM_INSTRUCTIONS` capacity. Decodes serialized instruction streams into typed group configs. |

## Key Interfaces

| Interface | Used By | Description |
|-----------|---------|-------------|
| `FIFO_Nto1_IFC#(n, t)` | Request/Response/Unblock arbiters | N input FIFOs → 1 output FIFO with priority arbitration. |
| `Commit_Nto1_IFC#(n, t)` | Invalidation/Unblock arbiters | N `RecvCommit` inputs → 1 output FIFO with commit-handshake semantics. |
| `Broadcast_1toN_IFC#(n, t)` | Response/Invalidation broadcasts | 1 input FIFO → N `SendCommit#(Maybe#(t))` outputs. |
| `VCInterconnectIfc#(w, h, p)` | Interconnect | 2D virtual-channel mesh with `w × h` nodes and `p` ports per node. |
| `InstructionDecoder#(cfg, n)` | Instruction decoder | Deserializes a byte stream into up to `n` typed config instructions. |

## Dependencies

- **Project packages**: `Types`, `Parameters`, `InterconnectTypes`, `HandshakeTypes`, `FIFONto1`, `CommitToFIFO`, `VCInterconnect`, `Configs`, `Reconfigurable_Any`, `SerDesInstruction`, `ModernHeteroSystemImports`
- **BSV libraries**: Implicit via the generic modules being wrapped.

## Design Decisions

- **One synth boundary per type**: Rather than a single parameterized module instantiated at elaboration time, each compute-type variant gets its own `(* synthesize *)` module. This gives BSC and downstream synthesis tools explicit module boundaries, reducing peak compile memory and enabling per-module timing closure.
- **Commit vs. FIFO arbiters**: Invalidation and some unblock paths use `Commit_Nto1` (backed by `mkRecvCommitToFIFOF`) because their producers use the `SendCommit`/`RecvCommit` handshake protocol. Request and response paths use plain `FIFO_Nto1` because their producers enqueue into standard FIFOs.
- **Top-level arbiters**: The 5-way and 6-way top-level arbiters (e.g., `mkRequestArbiter_Top`, `mkResponseArbiter_Top`) merge the per-type outputs into a single stream for the scheduler or response distribution layer.
