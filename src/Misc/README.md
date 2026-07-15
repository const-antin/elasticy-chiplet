# Misc — Utility Modules

## Purpose

General-purpose adapters and helper functions shared across the Elasticy hardware architecture. These modules bridge the CommitIfc handshake protocol with standard FIFO interfaces, provide tile-level data transformations, and support serialization/deserialization of configuration instructions through hex files.

## File Inventory

| File | Description |
|------|-------------|
| `CommitToFIFO.bsv` | Wire-based adapters between `RecvCommit`/`SendCommit` and `FIFOF` interfaces. Provides `mkRecvCommitToFIFOF` (receive-side) and `mkFIFOFToSendCommit` (send-side) with zero internal buffering beyond a pipeline FIFO. Includes synthesized specializations for `ChannelMessageBits`. |
| `CommitToFIFO_DataPTarget.bsv` | Variant of the FIFO-to-SendCommit bridge that converts `ChannelMessage` data into `DataWithPTarget` (data plus x/y routing coordinates) for interconnect routing. Extracts target location from NoC or Terminate message tags. |
| `Transpose_tile.bsv` | Pure combinational function `transpose_tile` that transposes a `TILE_SIZE × TILE_SIZE` matrix packed as a flat `Tile` bit vector. Includes a self-checking testbench `mkTransposeTileTest`. |
| `SerDesInstruction.bsv` | Encoder/decoder pair for serializing reconfiguration instructions to and from hex files. `mkInstructionEncoder` writes bit-vector instructions to `instructions.hex`; `mkInstructionDecoder` loads them back via `RegFile` at elaboration time. |

## Key Interfaces

- **`RecvCommitToFIFOF#(t)`** — Exposes a `RecvCommit#(t)` (handshake sink) and a `FIFOF#(t)` (consumer view). Data presented on `datain` becomes visible through `first`/`notEmpty`; calling `deq` asserts the `accept` acknowledgment.
- **`FIFOFToSendCommit#(t)`** — Exposes a `SendCommit#(t)` (blocking), a `SendCommit#(Maybe#(t))` (non-blocking / maybe-valid), and a `FIFOF#(t)` (producer view). Enqueued data appears on `dataout`; downstream `ack` dequeues the internal pipeline FIFO.
- **`SendCommitToFIFOF#(DataWithPTarget)`** — Same send-side pattern as above but outputs `DataWithPTarget` by converting from an internal `ChannelMessageBits` FIFO, attaching routing coordinates.
- **`InstructionEncoder#(t)`** — `writeInstruction(t)` appends a hex-encoded instruction; `close()` finalizes the count header.
- **`InstructionDecoder#(t, maxInstructions)`** — `readInstruction()` returns the next instruction; `hasMore()` indicates remaining entries. Backed by `RegFile` loaded from `instructions.hex`.

## Dependencies

- `CommitIfc` — `SendCommit`, `RecvCommit` handshake protocol
- `Types` — `ChannelMessage`, `ChannelMessageBits`, `Tile`, `Scalar`, `DataWithPTarget`, `XLoc`, `YLoc`
- `InterconnectTypes` / `HandshakeTypes` — routing and handshake type definitions (used by `CommitToFIFO_DataPTarget`)
- `Parameters` — design-wide constants (`TILE_SIZE`, etc.)
- `Configs` — reconfiguration config types (used by `SerDesInstruction`)
- BSV standard libraries: `FIFOF`, `SpecialFIFOs`, `Vector`, `StmtFSM`, `RegFile`
