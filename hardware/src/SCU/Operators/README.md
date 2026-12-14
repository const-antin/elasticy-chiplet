# SCU/Operators — Individual Operator Implementations

## Purpose

This directory contains compute operators and standalone stream-operator reference implementations. The production MU instantiates only `UnifiedMeta.bsv`, whose shared control lives in `MetaInstructions`, `MetaDecode`, `MetaControlTypes`, `MetaControl` and `MetaComplexControl`. It forwards payloads without internal tile storage. See the [datapath and instruction design](../../../docs/shared-meta-datapath.md). AccumRetile is a compatibility wrapper around the CU accumulator; row/column append and retile extraction are CU operators.

## Key Concepts

- **ChannelMessage**: The universal data token flowing between operators. Its body is a tagged union containing a `Data` payload (tile, scalar, reference, or end-token), a `StopToken` counter, an inner count, and an `EndToken` flag.
- **StopToken**: An integer carried on each message that encodes the nesting depth of stream boundaries. A stop token of value *k* marks the end of a sub-stream at nesting level *k*. Operators like Flatten, Promote, and Reshape manipulate stop tokens to restructure stream hierarchies.
- **EndToken**: A flag (0 or 1) that marks the final element of an entire computation phase. All operators track when their EndToken has been consumed downstream via `all_outputs_end_token_dequeued`.
- **Tile**: A fixed-size bit-vector (`TILE_SIZE` scalars packed together) that serves as the basic compute granularity. ALU operations act on entire tiles in parallel.
- **Rank**: Many operators are parameterized by a "rank" that specifies which stop-token level triggers their behavior (e.g., accumulate until stop token ≥ rank, then emit).
- **CommitIfc (SendCommit/RecvCommit)**: A two-phase handshake—data is presented combinationally; the consumer asserts `ack`/`accept` to commit the transfer. All operators in this directory use this protocol for backpressure.
- **ConfiguredState**: Every operator has a `configured` register that gates its compute rule. Operators are inert (`NOT_SELECTED`) until `set_new_config` activates them with a matching tagged-union config variant.
- **Combinational datapath**: Most operators are fully combinational (no internal FIFOs). Data flows from `recv.datain` through a `compute` rule to `send.dataout` within a single clock cycle, with state updates gated on the downstream `ack`.

## File Inventory

### Arithmetic / ALU Operators

| File | Description |
|------|-------------|
| `UnaryMap.bsv` | Applies a configurable unary ALU operation (e.g., negate, identity) to each input tile. Single input, single output, parameterized by an opcode and an externally-supplied `compute_unary` function. |
| `BinaryMap.bsv` | Applies a configurable binary ALU operation (e.g., add, multiply) element-wise to two synchronized input tile streams. Two inputs, one output; validates that both inputs carry matching stop tokens. |
| `Accum.bsv` | Reduction accumulator: accumulates tiles using a binary ALU op until the stop token reaches the configured rank, then emits the accumulated result and resets. Internal accumulator stored as `Maybe#(Tile)`. |
| `AccumLogicalTile.bsv` | Three-phase PMU-backed accumulator for large reductions that exceed on-chip register capacity. Operates in Fill→Accum→Drain phases: fills a PMU buffer, accumulates incoming tiles against stored partial sums, then drains results. Has separate CommitIfc ports for external data and PMU access. |
| `AccumRetile.bsv` | Accumulates scalar-width tiles into full-width tiles by packing them into successive column positions via bit-shifting and OR. Emits the assembled tile when `TILE_SIZE` scalars have been collected or a stop token at the configured rank arrives. |
| `Scan.bsv` | Prefix-scan operator (stub). Interface defined with two inputs and one output; body is unimplemented (`TODO`). |

### GEMM (Systolic Array) Operators

| File | Description |
|------|-------------|
| `GemmNode.bsv` | Single processing element of a systolic GEMM array. Has three I/O channels (A=activations, B=weights, C=partial sums). Loads and buffers weights from the B channel (with an 8-deep prefetch ring buffer), computes `A×B` products, accumulates with C partial sums, and passes A downward / C rightward. Configurable for position in the array (`is_left`, `is_top`) and reduction size. |

### Stream Manipulation Operators

| File | Description |
|------|-------------|
| `Promote.bsv` | Increments the stop token by 1 for all messages whose stop token ≥ the configured rank, inserting a new nesting level into the stream hierarchy. Pure pass-through with stop-token rewriting. |
| `PromoteOuter.bsv` | Two-input promote that uses a lookahead stream (broadcast copy) to detect when the next element is an EndToken, and promotes the current element's stop token accordingly. Alternates which input is "delayed" to emulate peek-next behavior without buffering. |
| `Flatten.bsv` | Decrements the stop token by 1 for messages at or above the configured rank, collapsing one level of stream nesting. The inverse of Promote. |
| `Reshape.bsv` | General-purpose stream reshaper. In `split_dim==0` mode: splits the innermost dimension into fixed-size chunks, inserting stop tokens at chunk boundaries with optional pad-value fill for incomplete chunks. In `split_dim>0` mode: counts stop tokens at the specified level and promotes every `chunk_size`-th one. |
| `TiledReshape.bsv` | Tile-aware reshape for rank-3 streams. Tracks row/column/chunk position within a 3D tile grid and inserts/promotes stop tokens at tile-aligned boundaries. Supports padding with a configurable pad value when the stream doesn't fill the tile grid evenly. |
| `Broadcast.bsv` | Replicates a single input stream to multiple output ports (up to `NUM_PORTS`). Waits for all active downstream consumers to acknowledge before accepting the next input. Configured with a set of active output indices. |
| `Partition.bsv` | Selector-driven demux: routes each input element to one or more of `PARTITION_NUM_OUTPUTS` outputs based on a bitmask read from a separate selector stream. On EndToken, sends the data to the selected outputs and a bare EndToken to all other active outputs. Supports a `hold_rank` parameter that delays selector advancement. |
| `EagerMerge.bsv` | Two-input merge (mux) with round-robin arbitration. Interleaves elements from two input streams at a configurable rank boundary, producing a merged data output and an index output indicating which input was selected. Supports optional per-input selector streams for custom index encoding. Handles all-bare-end-token edge cases. |
| `Reassemble.bsv` | Selector-driven mux: given a bitmask selector stream and up to `REASSEMBLE_MAX_NUM_INPUTS` data inputs, selects the appropriate input to forward based on priority-encoding the first set bit. Maps global selector indices to local input ports via configurable partition boundaries. The inverse of Partition. |
| `RepeatStatic.bsv` | Repeats each input element a statically-configured number of times, inserting stop tokens (st=0) between copies and preserving the original stop/end tokens on the final copy. Handles `Tag_Ref` data by toggling the "last" flag appropriately. |
| `RepeatRef.bsv` | Reference-driven repeat: pairs a data stream with a reference stream and emits the data element once for each reference element. The data element advances only when the reference stop token exceeds the configured rank; otherwise the same data is re-emitted with a reset stop token. |
| `ExpandRef.bsv` | Holds the current data element and repeats it for every element in a reference stream. Output values come from the data stream; output stop structure comes from the reference stream. The data element is consumed only when the reference stream emits a stop token at or above `expand_rank`. |
| `Rotate.bsv` | Round-robin demux with two outputs. Alternates sending successive input elements to output 1 and output 2, flipping on each acknowledged transfer. Used as part of the PromoteOuter decomposition pattern. |
| `ParallelHelper.bsv` | Single-input, two-output alternating distributor. Sends each input element to one of two outputs in flip-flop order (output 0, then output 1, etc.). Similar to Rotate but uses a different ack/dequeue pattern. |
| `ParallelSync.bsv` | Two-input synchronization barrier. Waits for both inputs to present data, then forwards both simultaneously to two outputs (input A's data with input B's stop structure on output 0; input B's data with its own stop structure on output 1). Both outputs must be acknowledged before new inputs are consumed. |
| `Deparallelize.bsv` | Merges two inputs into a single output by strict alternation (A, B, A, B, ...). Input A's elements are emitted with stop token 0; input B's elements preserve their original stop/end tokens. Re-serializes a parallelized stream pair. |
| `TiledRetileStreamify.bsv` | Extracts individual scalar columns from a tile, cycling through column indices. Promotes row-level stops to tile-level stops. Used to "streamify" a tiled representation back into a scalar stream. |
| `Threshold.bsv` | Counts elements within a stream segment (between stop tokens at the configured rank) and emits a predicate bitmask alongside the forwarded data. The predicate indicates whether the count has reached the configured threshold. Dual output: data passthrough + predicate stream. |

### Debugging / Utility Operators

| File | Description |
|------|-------------|
| `Printer.bsv` | Debug-only sink that consumes a stream and prints each element via `$display` with a cycle-count timestamp. Has no send port—acts as a terminal consumer. |
| `HwSimCounter.bsv` | Generates a synthetic counting stream (0, 1, 2, ..., max−1) with configurable length. Can be free-running or triggered by an input token. Used for simulation and testing to produce index streams without external data. |

## Key Interfaces

All operators follow a common pattern with minor variations:

```bsv
interface <Operator>_IFC;
    // One or more input ports
    interface RecvCommit#(ChannelMessageBits) recv;
    // One or more output ports
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    // Configuration: accepts a tagged-union config; Invalid deactivates the operator
    method Action set_new_config(Maybe#(<ConfigUnion>) new_config);

    // Reconfiguration readiness: True once the EndToken has been consumed by all downstream ports
    method Bool all_outputs_end_token_dequeued();
endinterface
```

Multi-input operators (e.g., BinaryMap, GemmNode, Partition, Reassemble) expose a `Vector` of `RecvCommit` ports or named ports (`recv_a`, `recv_b`, `recv_selector`). Multi-output operators (e.g., Broadcast, Partition, Rotate) expose a `Vector` of `SendCommit` ports or named ports (`send_1`, `send_2`, `send_data`, `send_pred`).

Configuration is delivered through two tagged-union hierarchies:
- `ReconfigurableComputeUnitConfig` — for arithmetic operators (UnaryMap, BinaryMap, Accum, AccumLogicalTile, Scan)
- `ReconfigurableMetaUnitConfig` — for stream-manipulation operators (everything else)

GemmNode uses a dedicated `set_new_config_raw(Maybe#(GemmNodeConfig))` method instead.

## Dependencies

| Imported from | What it provides |
|---------------|------------------|
| `src/Types.bsv` | `ChannelMessage`, `Tile`, `Scalar`, `Data`, `StopToken`, `EndToken`, `Opcode`, tile arithmetic helpers (`add_tile`, `negate_tile`, `scalar_to_tile`) |
| `src/Parameters.bsv` | System-wide numeric parameters (`NUM_PORTS`, `TILE_SIZE`, `MAX_FANIN`, `MAX_PARTITION`, `REASSEMBLE_MAX_NUM_INPUTS`) |
| `src/Configs.bsv` | All configuration structs and tagged unions (`ReconfigurableComputeUnitConfig`, `ReconfigurableMetaUnitConfig`, `GemmNodeConfig`, `BinaryMapConfig`, `ConfiguredState`, individual operator configs) |
| `src/Handshake/CommitIfc.bsv` | `SendCommit`, `RecvCommit` interface definitions and helper functions (`maybe_channel_inner_stream_end`, `channel_message_inner_stream_end`) |
| `src/DebugFlags.bsv` | Compile-time debug flag definitions (`DEBUG_UNARYMAP`, `DEBUG_BINARYMAP`, etc.) |
| BSV standard library | `Vector`, `FIFOF`, `FIFO`, `FShow`, `StmtFSM`, `ConfigReg`, `Connectable`, `GetPut` |

## Design Decisions

- **No internal FIFOs**: Operators are deliberately kept combinational (Wire/DWire-based) rather than buffered. This minimizes area and latency at the cost of requiring the interconnect to provide backpressure-aware scheduling. The only stateful storage is for accumulation registers (Accum, AccumRetile) and the GemmNode weight buffer.

- **State updates gated on downstream ack**: Mutable state (counters, accumulators, phase registers) is only updated inside the `send.ack()` method or in rules conditioned on dequeue signals. This ensures that state advances only when the downstream consumer has committed to accepting the output, preventing data loss on backpressure.

- **CReg-based EndToken tracking**: Every operator uses a 2-port CReg for `rg_outputs_end_token_acked` so that the reconfiguration write (port 0) and the ack-time latch (port 1) don't conflict. This allows the reconfiguration controller to safely query `all_outputs_end_token_dequeued` while the datapath is still draining.

- **PromoteOuter decomposition**: Rather than implementing a costly peek-next mechanism, PromoteOuter is designed to receive two copies of the same stream (via an upstream Broadcast + Rotate) with one copy delayed by one element. This lets it look one element ahead without buffering.

- **GemmNode weight prefetch buffer**: The 8-deep circular buffer in GemmNode decouples weight loading from compute, absorbing the cascade latency of weight rotation through the systolic array so that compute never stalls waiting for the next weight tile.

- **Synthesize boundaries**: Most stream-manipulation operators are marked `(* synthesize *)` to create separate Verilog modules, giving the synthesis tool freedom to place and optimize them independently. Arithmetic operators (UnaryMap, BinaryMap, Accum) are *not* synthesized separately because they are parameterized by function arguments (`compute_unary`, `compute_binary`) that must be inlined by the BSV compiler.
