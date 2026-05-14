# SMU — Storage / Memory Unit (PMU Subsystem)

## Purpose

The SMU directory implements the **Pattern Memory Unit (PMU)**, the on-chip distributed memory subsystem of the Elasticy architecture. Each PMU is a node in a 2D mesh of memory units. A PMU stores streams of tiles (small 2D data blocks), serves them back on demand via token-based flow control, and coordinates with other PMUs when local capacity is exhausted. The PMU supports a three-tier storage hierarchy: on-chip BRAM (fast), other PMU's on-chip BRAM (multi-hop via XY routing), and off-chip DRAM (slow, credit-gated).

**Critical property**: A PMU's fixed on-chip capacity does NOT limit how much data it can accept. When local BRAM sets are exhausted, the PMU transparently spills to neighbor PMUs (which may be multiple hops away) and then to off-chip DRAM. From the producer's perspective, the PMU never stops accepting data — it always finds space somewhere in the hierarchy.

## Key Concepts

- **Virtual Pointer (VP) indirection**: Streams are addressed by `VirtualPointer`, which maps through a per-PMU translation table (`virtual_to_physical`) to a `VPMapping` of `{LocKind, PMUSetId}`. This decouples logical stream identity from physical storage location, enabling transparent migration (e.g., eviction from on-chip to off-chip).
- **Sets and Frames**: Physical storage is organized as `SETS` sets of `FRAMES_PER_SET` frames each (on-chip), plus `OFFCHIP_SETS` sets of `OFFCHIP_FRPS` frames (off-chip). Frames within a set are linked via `NextKind` metadata (`NEXT_FRAME` for intra-set, `NEXT_SET` for cross-set chaining, `NEXT_NONE` for end-of-stream, `NEXT_PENDING` for uninitialized).
- **StopToken flow control**: Each tile carries a `StopToken` counter that encodes hierarchical stream boundaries. Streams represent tensors of arbitrary shape (including ragged). When `processStopToken(st, rank)` yields `emit=True`, the PMU emits a token out, signaling that a complete sub-stream at the configured rank level has been stored. The rank is configurable per-PMU and determines which level of the tensor hierarchy triggers token emission.
- **CommitIfc handshake**: Data and tokens enter/exit the PMU via `RecvCommit`/`SendCommit` interfaces (see `src/Handshake/`). The `data_in` port receives tiles; `token_in` receives read-back requests; `data_out` emits loaded tiles; `token_out` emits completion tokens.
- **Inter-PMU mesh**: PMUs communicate over 4 directional channels (N/S/E/W) carrying typed messages: space requests/responses, deallocation, link updates, data requests, and bulk store/load via a NoC channel. Routing uses XY dimension-order routing. Messages can traverse multiple hops — neighbor storage is not limited to adjacent PMUs.
- **Eviction**: When a PMU runs out of on-chip sets and needs space, it can evict a lower-priority on-chip set to off-chip storage. Eviction candidates are tracked in a per-rank doubly-linked list (`evict_chain`).
- **Accumulation**: An optional RMW (read-modify-write) mode where incoming tiles are element-wise added to already-stored tiles. Used for operations like attention score accumulation. Controlled by `rg_accum_rank`.
- **Internal repeat**: Allows a stored stream to be replayed multiple times without a token round-trip, reducing latency for weight-stationary patterns.

## File Inventory

| File | Description |
|------|-------------|
| `BSV_PMU.bsv` | The main PMU module (`mkBSV_PMU`). ~2200 lines implementing the complete PMU state machine: tile store, load, space allocation (local → neighbor → off-chip), eviction, accumulation RMW, token handling, inter-PMU message routing, reconfiguration, and performance counters. |
| `PMUTypes.bsv` | All PMU-specific type definitions: `VirtualPointer`, `VPMapping`, `VPReference`, `VPStorageLoc`, `PMUTaggedTile`, `NextKind`, `StopEval`, inter-PMU message structs (`MsgStoreLoad`, `MsgReqLoad`, `MsgSpace`, `MsgDealloc`, `MsgUpdNext`), and message constructor functions. |
| `BankedMemoryIfc.bsv` | The `BankedMemory_IFC` interface: `write(set, frame, tile)`, `readReq(set, frame)`, `readRsp() -> PMUTaggedTile`. Defines the `EntryT` storage word type. |
| `PMUFreeList.bsv` | Linked-list free list for physical set allocation (`PMUFreeList#(maxSets)`). Provides `alloc()`, `free_set()`, `free_safe()`, `num_free()`. Synthesized variants: `mkPMUOnChipFreeList` (for `SETS`) and `mkPMUOffChipFreeList` (for `OFFCHIP_SETS`). |
| `VPFreeList.bsv` | Bitmap-based free list for virtual pointer allocation (`VPFreeListIfc#(maxVPs)`). Uses lowest-set-bit extraction for O(1) allocation. Synthesized as `mkPMUVPFreeList` (for `TOTAL_VP_SPACE = SETS + OFFCHIP_SETS`). |

## Key Interfaces

```
BSV_PMU_IFC:
  data_in   : RecvCommit#(ChannelMessageBits)        -- tiles in from compute
  token_in  : RecvCommit#(ChannelMessageBits)        -- read-back tokens in
  data_out  : SendCommit#(Maybe#(ChannelMessageBits)) -- tiles out to compute
  token_out : SendCommit#(Maybe#(ChannelMessageBits)) -- completion tokens out

  out_*/in_* : Vector#(4, Get/Put) per message type  -- inter-PMU mesh (N/S/E/W)
  noc_out/noc_in : Get/Put#(PMUNocBits)              -- bulk data NoC channel

  reconfigure(rank, evict_priority, accum_rank, internal_repeat)
  offchip_read_credit_wanted / offchip_write_credit_wanted
  offchip_read_credit_grant  / offchip_write_credit_grant
```

## Dependencies

- `src/Handshake/` — `CommitIfc` (SendCommit, RecvCommit)
- `src/Parameters.bsv` — compile-time parameters (SETS, FRAMES_PER_SET, OFFCHIP_SETS, TILE_SIZE, etc.)
- `src/Types.bsv` — `Tile`, `StopToken`, `EndToken`, `ChannelMessage`, `ChannelMessageBits`, `ConfiguredState`

## Design Decisions

- **VP indirection over direct physical addressing**: Allows transparent eviction and neighbor storage without the producer needing to know where data physically resides. The cost is a vector of ConfigRegs (`TOTAL_VP_SPACE` entries) for the translation table, creating large MUX trees in synthesis.
- **Separate on-chip and off-chip free lists**: On-chip uses a linked-list free list (O(1) alloc/free, RegFile-based), off-chip uses the same structure. VPs are managed by a separate bitmap-based free list to avoid coupling physical and virtual allocation.
- **BRAM portA for writes, portB for reads**: The PMU carefully partitions BRAM port usage to allow concurrent store (portA) and load (portB) paths, achieving higher throughput. Accumulation RMW uses portB for read and portA for write-back.
- **Eviction doubly-linked list per rank**: Enables O(1) insertion and removal of eviction candidates. Rank-based ordering ensures lower-priority data is evicted first. Chain updates are deferred via FIFOs to avoid multi-write conflicts.
- **Credit-gated off-chip access**: Off-chip reads and writes require explicit credit grants from the system level, modeling DRAM bandwidth constraints.
- **Load buffer (`load_buf`) for interconnect non-clogging**: When loading data back from a neighbor PMU or off-chip, the PMU first receives the entire set into `load_buf` before writing it to BRAM. This guarantees that the requesting PMU has space reserved for the incoming data, so the transfer never stalls mid-stream and clogs the interconnect. The load buffer must be at least as large as the number of sets (i.e., one full set worth of frames).
- **Prefetch double-buffering**: `rg_prefetch_free` pre-allocates the next set while the current one is being filled, hiding allocation latency on stream boundaries.
- **Token lookahead**: `rg_token_lookahead_loc` accepts a second token while the current stream is still being read out, enabling back-to-back stream processing without gaps.
