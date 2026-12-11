# SCU/elements — Reconfigurable Element Wrappers

## Purpose

Each file defines a **reconfigurable element**, composed by `Groups/` into SCU tiles. Elements map logical ports to physical FIFOs and handle passthrough for other streams. The MU uses one shared, bufferless control datapath; arithmetic elements select among their compute resources. See the [shared MU design](../../../docs/shared-meta-datapath.md) for the datapath and instruction encoding.

## Key Concepts

- **Logical vs. physical ports**: Each element has `NUM_PORTS` (4) physical input/output FIFOs shared with the interconnect. Configuration maps logical operator ports (e.g., "A input", "B input") to physical FIFO indices via `input_selector` / `output_selector` vectors. This allows flexible port assignment without hardware changes.
- **Stage position**: Each operator is instantiated with a `stage_position` (4-bit ID) used at configuration time. Message routing within elements is handled by port selectors, not by a field in `Tag_Data`.
- **End-token tracking**: All elements track whether an end token has been produced and acknowledged on each output, exposed via `all_outputs_end_token_dequeued()`. The scheduler uses this to know when a computation phase is complete and the element can be reconfigured.
- **Shared MU control**: One `mkUnifiedMeta` decodes configuration into reusable control fields. It stores narrow counters, masks and acknowledgement bits; payloads remain in the upstream FIFOs until consumed.

## File Inventory

| File | Description |
|------|-------------|
| `ReconfigurableIOUnit.bsv` | Off-chip IO element. Contains 7 sub-units: `mkAR_Linear` (linear address reader with 8D nested loop walker and ragged dimension support), `mkAR_Dynamic` (pulse-triggered reader), `mkAR_Random` (address-driven random reader with scale_row/scale_col block expansion), `mkAW_Linear` (linear writer to hex files), `mkAW_Random` (address-driven random writer), `mkSelectGen` (reads selector tables from files), `mkMetaDataGen` (reads metadata tables). The top wrapper `mkReconfigurableIOUnit` demuxes to the selected sub-unit. Off-chip credit gating controls read/write bandwidth. |
| `ReconfigurableMemoryUnit.bsv` | Wraps a `BSV_PMU` instance (from `src/SMU/`) for in-pipeline buffering. Manages the `storage_limit` (max concurrent streams), `rank` (StopToken threshold), accumulation mode, and self-loop repeat. Handles tile-in/token-in presentation to the PMU and token-out/data-out collection. Exposes all PMU inter-mesh and NoC interfaces for connection to the PMU mesh. |
| `ReconfigurableScalarUnit.bsv` | Element-wise compute: `mkAccum` shares its accumulator between reduction and retile packing; `mkAccumLogicalTile`, unary/binary ALUs, row/column append and retile extraction provide the remaining CU operations. |
| `ReconfigurableMatmulUnit.bsv` | Matrix multiply element. Contains `mkBinaryMap` (for simple pairwise ops) and `mkGemmNode` (systolic-style GEMM with A, B, C inputs and pass-through outputs). Uses separate ALUs for product and accumulation with BF16 arithmetic. Supports up to 3 input and 3 output logical ports. |
| `ReconfigurableMetaUnit.bsv` | One `mkUnifiedMeta` shared datapath for routing, stop-token editing, predicates, repeat/count, reshape padding and selector/context sequencing. Four logical inputs/outputs, no internal payload storage. |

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

- **Shared MU resources**: Configuration selects control primitives and parameters in one datapath; it does not enable a separate instance per legacy operator.
- **Shared 3-rule pattern (attach_inputs / enqueue_outputs / dequeue_inputs)**: Separating input presentation, output collection, and dequeue into distinct rules avoids circular implicit conditions between operators and FIFOs. Pass-through happens in `enqueue_outputs`.
- **Credit gating for IO and memory**: Both `ReconfigurableIOUnit` and `ReconfigurableMemoryUnit` expose `offchip_read_credit_wanted/grant` and `offchip_write_credit_wanted/grant` for system-level DRAM bandwidth management.
