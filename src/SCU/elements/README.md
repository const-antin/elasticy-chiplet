# SCU/elements — Reconfigurable Element Wrappers

## Purpose

Each file in this directory defines a **reconfigurable element**: a hardware unit that instantiates all possible operator variants of a given type and uses configuration to select which one is active at runtime. These elements are the building blocks composed by the `Groups/` directory into complete SCU (Streaming Compute Unit) tiles. All five elements share a common structural pattern: demux inputs via logical-to-physical port selectors, fan data into all instantiated operators (only the configured one consumes), collect outputs, and handle pass-through for messages not addressed to this element.

## Key Concepts

- **Logical vs. physical ports**: Each element has `NUM_PORTS` (4) physical input/output FIFOs shared with the interconnect. Configuration maps logical operator ports (e.g., "A input", "B input") to physical FIFO indices via `input_selector` / `output_selector` vectors. This allows flexible port assignment without hardware changes.
- **Stage position and message routing**: Each element has a `stage_position` (a 4-bit ID). Messages carry an `InnerPosition` counter (`inner_count`) that is compared against `stage_position` to determine if a message is addressed to this element. Messages not for this element are passed through with an incremented counter.
- **End-token tracking**: All elements track whether an end token has been produced and acknowledged on each output, exposed via `all_outputs_end_token_dequeued()`. The scheduler uses this to know when a computation phase is complete and the element can be reconfigured.
- **Operator-always-instantiated pattern**: All operator variants are instantiated regardless of which is active. Only the configured one's `accept` signal fires, so inactive operators are quiescent. This avoids dynamic instantiation but costs area.

## File Inventory

| File | Description |
|------|-------------|
| `ReconfigurableIOUnit.bsv` | Off-chip IO element. Contains 7 sub-units: `mkAR_Linear` (linear address reader with 8D nested loop walker and ragged dimension support), `mkAR_Dynamic` (pulse-triggered reader), `mkAR_Random` (address-driven random reader with scale_row/scale_col block expansion), `mkAW_Linear` (linear writer to hex files), `mkAW_Random` (address-driven random writer), `mkSelectGen` (reads selector tables from files), `mkMetaDataGen` (reads metadata tables). The top wrapper `mkReconfigurableIOUnit` demuxes to the selected sub-unit. Off-chip credit gating controls read/write bandwidth. |
| `ReconfigurableMemoryUnit.bsv` | Wraps a `BSV_PMU` instance (from `src/SMU/`) for in-pipeline buffering. Manages the `storage_limit` (max concurrent streams), `rank` (StopToken threshold), accumulation mode, and self-loop repeat. Handles tile-in/token-in presentation to the PMU and token-out/data-out collection. Exposes all PMU inter-mesh and NoC interfaces for connection to the PMU mesh. |
| `ReconfigurableScalarUnit.bsv` | Element-wise compute. Contains `mkAccum` (reduction accumulator), `mkAccumBigTile` (large-tile accumulation with partial sums), `mkUnaryMap` (unary ALU ops), and `mkBinaryMap` (binary ALU ops on two input streams). Each gets its own ALU instance to avoid port conflicts. |
| `ReconfigurableMatmulUnit.bsv` | Matrix multiply element. Contains `mkBinaryMap` (for simple pairwise ops) and `mkGemmNode` (systolic-style GEMM with A, B, C inputs and pass-through outputs). Uses separate ALUs for product and accumulation with BF16 arithmetic. Supports up to 3 input and 3 output logical ports. |
| `ReconfigurableMetaUnit.bsv` | Stream-manipulation element. Contains ~20 operators: `Broadcast`, `Promote`, `PromoteOuter`, `Reassemble`, `RepeatStatic`, `RepeatRef`, `Reshape`, `TiledReshape`, `Retile` (AccumRetile), `TiledRetileStreamify`, `Rotate`, `Flatten`, `Partition`, `ExpandRef`, `ParallelSync`, `Deparallelize`, `Threshold`, `EagerMerge`, `Printer` (debug), `Counter` (HwSimCounter). Up to 4 logical inputs and 4 logical outputs. |

## Key Interfaces

All elements share a common pattern:
```
set_new_config(Maybe#(Reconfigurable*Config) cfg, ...)  -- configure which operator is active
all_outputs_end_token_dequeued() -> Bool                 -- True when computation complete
```

`ReconfigurableMemoryUnit` additionally exposes the full PMU mesh interfaces (`pmu_out_*`, `pmu_in_*`, `pmu_noc_out`, `pmu_noc_in`) and off-chip credit methods.

## Dependencies

- `src/SCU/Operators/` — all individual operator implementations (Accum, BinaryMap, GemmNode, Broadcast, Reshape, etc.)
- `src/SMU/` — `BSV_PMU` (used by ReconfigurableMemoryUnit)
- `src/Handshake/` — `CommitIfc` (SendCommit, RecvCommit)
- `src/Types.bsv`, `src/Parameters.bsv` — core types and compile-time parameters
- `Configs` package — configuration tagged unions for each element type

## Design Decisions

- **All operators always instantiated**: Simplifies the reconfiguration path (just flip a selector) at the cost of silicon area. In practice the BSC compiler can optimize quiescent logic.
- **Shared 3-rule pattern (attach_inputs / enqueue_outputs / dequeue_inputs)**: Separating input presentation, output collection, and dequeue into distinct rules avoids circular implicit conditions between operators and FIFOs. Pass-through happens in `enqueue_outputs`.
- **Credit gating for IO and memory**: Both `ReconfigurableIOUnit` and `ReconfigurableMemoryUnit` expose `offchip_read_credit_wanted/grant` and `offchip_write_credit_wanted/grant` for system-level DRAM bandwidth management.
