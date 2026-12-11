# SCU — Streaming Compute Unit

## Purpose

The SCU directory contains all compute-side logic of the Elasticy architecture. It is organized in three layers: individual **Operators** (the atomic compute/manipulation primitives), **elements** (reconfigurable wrappers that multiplex operators), and **Groups** (compositions of elements into complete SCU tiles that sit on the 2D mesh). Together, these implement the reconfigurable dataflow compute fabric that processes streams of tiles (small 2D BF16 data blocks).

## Subdirectory Inventory

| Subdirectory | Description |
|------|-------------|
| `Operators/` | ~27 individual operator implementations: arithmetic (Accum, UnaryMap, BinaryMap), matrix multiply (GemmNode, SystolicArray), and stream manipulation (Broadcast, Reshape, Rotate, Promote, Partition, Reassemble, Flatten, RepeatStatic, RepeatRef, ExpandRef, TiledReshape, TiledRetileStreamify, AccumRetile, AccumLogicalTile, ParallelSync, Deparallelize, Threshold, EagerMerge, Printer, HwSimCounter). Each operator uses CommitIfc handshake and is configurable. |
| `elements/` | 5 reconfigurable element wrappers that each instantiate all operator variants of a given type and select the active one via configuration: ReconfigurableIOUnit (off-chip IO), ReconfigurableMemoryUnit (PMU wrapper), ReconfigurableScalarUnit (element-wise ALU), ReconfigurableMatmulUnit (GEMM), ReconfigurableMetaUnit (stream manipulation). |
| `Groups/` | ~6 compositions of elements into complete SCU tile configurations. Each group defines which elements are present, how their FIFOs are connected, and how configurations are dispatched to sub-elements. These are the units that get placed on the 2D mesh grid. |

## How Subdirectories Compose

```
Operators/  -->  elements/  -->  Groups/  -->  (placed on 2D mesh by System/)
  (atoms)      (multiplexed    (composed
                wrappers)       tiles)
```

1. Each **Operator** is a standalone module with `RecvCommit`/`SendCommit` data ports and a `set_new_config` method.
2. An **element** instantiates all operators of its type. The `attach_inputs` / `enqueue_outputs` / `dequeue_inputs` rule pattern demuxes physical FIFO ports to logical operator ports based on configuration.
3. A **Group** instantiates multiple elements (e.g., 1 PMU + 3 Meta + 1 Compute), creates the shared inter-element FIFOs, and wires up the configuration dispatch so the scheduler can program each element independently.

## Key Interfaces

Groups expose:
- `set_new_config(...)` — dispatches per-element configs from packed configuration words
- `all_outputs_end_token_dequeued()` — True when all elements have completed their current phase
- PMU mesh interfaces (for groups containing a ReconfigurableMemoryUnit)
- Off-chip credit request/grant methods

## Dependencies

- `src/SMU/` — BSV_PMU (used inside ReconfigurableMemoryUnit)
- `src/Handshake/` — CommitIfc protocol
- `src/Types.bsv`, `src/Parameters.bsv` — core types and compile-time parameters
- `Configs` package — configuration tagged unions

## Design Decisions

- **Three-layer decomposition**: Separating operators from wrappers from compositions allows adding new operators without changing the composition logic, and adding new tile configurations without modifying operators.
- **All-instantiated, config-selected**: Every element instantiates all its operator variants. Only the configured operator's `accept` fires. This trades area for reconfiguration simplicity (no dynamic module creation).
- **Shared physical FIFOs**: Elements within a group share `NUM_PORTS` (4) input/output FIFOs. The logical-to-physical port mapping is part of the per-element configuration, allowing flexible routing within a tile.
