# SCU/Groups — Composed SCU Tile Configurations

## Purpose

Each file in this directory composes individual reconfigurable elements (from `src/SCU/elements/`) into a fixed-topology pipeline that serves as one tile in the SCU array. A "group" defines which element types are chained together, how many pipeline stages the tile has, and what external interfaces the tile exposes to the interconnect. The system instantiates one group module per tile position, and the specific group variant determines what workloads that tile can execute.

## Key Concepts

- **Internal pipeline**: Every group allocates a `Vector#(NUM_STAGES+1, Vector#(NUM_PORTS, FIFOF))` of pipeline-stage FIFOs. Adjacent element stages share a FIFO vector — stage *k* reads from `internal_fifos[k]` and writes to `internal_fifos[k+1]`, giving zero-copy handoff between stages.
- **Stage counter**: At ingress, `Tag_Data` messages are converted to `Tag_Inner` with a stage counter initialized to 0. Each element increments the counter. At egress, messages whose counter equals `NUM_STAGES` are converted back to `Tag_Data` and forwarded to the interconnect via output handshakes.
- **Port 0 configuration intercept**: Port 0 doubles as the configuration channel. The `intercept_config_port0` rule inspects incoming messages; if a message carries a `Tag_Reconfigurable_Any_Config` payload matching the group's variant tag, it is consumed as configuration rather than forwarded to the pipeline.
- **Done detection**: A group signals completion when every internal element reports `all_outputs_end_token_dequeued()`.
- **Uniform external interface**: All groups expose `recvs`/`sends` (CommitIfc vectors), `get_port_responses`/`public_output_handshakes` (scheduler request/response), and a `done` FIFO. Groups containing I/O or memory elements additionally expose off-chip credit or mesh interfaces.

## File Inventory

| File | Description |
|------|-------------|
| `Reconfigurable_Any.bsv` | Defines per-group configuration structs (e.g. `ReconfigurablePMU_3META_COMPUTE_Config`) and the `Reconfigurable_Any_Config` tagged union that unifies them. Also provides `HasStreamID`, `HasPlacement`, `HasOrderIndex`, and `ToReconfigurableAnyConfig` typeclass instances so the scheduler can manipulate configs generically. |
| `Reconfigurable_PMU_3META_COMPUTE.bsv` | 5-stage tile: **PMU → Meta → Meta → Meta → Compute**. The most complex group — additionally exposes `neighbor_in`/`neighbor_out` CommitIfc ports for the PMU's inter-tile data path, a full set of BFS 2D-mesh interfaces (`req_space`, `rsp_space`, `dealloc`, `upd`, `req_data` × `NUM_DIRS`), a NOC interface, and off-chip read/write credit methods. |
| `Reconfigurable_IO_3META.bsv` | 4-stage tile: **IOUnit → Meta → Meta → Meta**. Handles off-chip memory traffic (DMA reads/writes) followed by three metadata-processing stages. Exposes off-chip read/write credit want/grant methods; uses a CReg-based snapshot to decouple credit signals from reconfiguration scheduling. |
| `Reconfigurable_MATMUL_0PRE_0POST.bsv` | 2-stage tile: **MatmulUnit → Compute**. Minimal pipeline for matrix-multiply kernels with no pre- or post-processing meta stages. Introduces `mkCommitLink`, an explicit alternative to `mkConnection` that avoids `fire_when_enabled` assertions. |
| `Reconfigurable_COMPUTE_DIRECT.bsv` | 3-stage tile: **Compute → Compute → Meta**. Pure scalar ALU pipeline with a trailing meta stage for stream control. |
| `Reconfigurable_META_CHAIN_3.bsv` | 3-stage tile: **Meta → Meta → Meta**. Three chained meta units for stream control operations (repeat, stride-select, reorder, etc.) with no compute or memory elements. **Note**: This group is not currently instantiated on the fabric — it exists as a design artifact but is never placed on the grid. |

## Key Interfaces

All groups expose a common set of interfaces (parameterized by `NUM_PORTS`, currently 4):

```
recvs  : Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits))   -- input from interconnect
sends  : Vector#(NUM_PORTS, SendCommit#(DataWithPTarget))      -- output to interconnect
get_port_responses      : Vector#(NUM_PORTS, GetPortResponse)
public_output_handshakes: Vector#(NUM_PORTS, PublicOutputHandshake)
done   : FIFOF#(Bool)                                          -- signals kernel completion
```

Groups with off-chip access (`IO_3META`, `PMU_3META_COMPUTE`) add:

```
offchip_read_credit_wanted  / offchip_read_credit_grant
offchip_write_credit_wanted / offchip_write_credit_grant
```

The PMU group uniquely adds:

```
neighbor_in  : RecvCommit#(ChannelMessageBits)  -- inter-tile PMU data input
neighbor_out : SendCommit#(DataWithPTarget)     -- inter-tile PMU data output
bfs_out_*/bfs_in_* : Vector#(NUM_DIRS, Get/Put) -- 2D mesh network for BFS space management
bfs_noc_out/bfs_noc_in : Get/Put#(PMUNocBits)  -- NOC overlay
```

## Dependencies

| Directory | What is imported |
|-----------|-----------------|
| `src/SCU/elements/` | `ReconfigurableScalarUnit`, `ReconfigurableMatmulUnit`, `ReconfigurableMemoryUnit`, `ReconfigurableMetaUnit`, `ReconfigurableIOUnit` |
| `src/Handshake/` | `CommitIfc`, `CommitToFIFO`, `CommitToFIFO_DataPTarget`, `HandshakeTypes`, `HandshakeInput`, `HandshakeOutput` |
| `src/SMU/` | `PMUTypes` (PMU group only) |
| `src/` (root-level packages) | `Types`, `Parameters`, `Configs`, `InterconnectTypes`, `DebugFlags`, `ALU` |

## Design Decisions

- **Shared FIFO vectors instead of explicit wiring**: Adjacent stages share a `Vector#(NUM_PORTS, FIFOF)` rather than using point-to-point `mkConnection`. This keeps the composition mechanical — every element module takes `(input_fifos, output_fifos)` — and avoids combinational loops that `mkConnection` on CommitIfc can introduce.
- **`mkCommitLink` in the MATMUL group**: Standard `mkConnection` for `SendCommit`/`RecvCommit` adds `fire_when_enabled` assertions that can cause scheduling conflicts in certain pipeline configurations. `mkCommitLink` is a drop-in replacement with relaxed scheduling attributes.
- **Port 0 config intercept with preemption**: Configuration messages and data messages share port 0. The `intercept_config_port0` rule preempts `attach_out`/`accept_deq` to guarantee configs are consumed atomically before any data movement in the same cycle.
- **CReg snapshot for off-chip credits (IO_3META)**: The IO unit's `offchip_*_credit_wanted` methods conflict with `set_new_config` under BSC's scheduling model. A CReg-based snapshot (`rg_oc_rd_want`, `rg_oc_wr_want`) decouples the read and write domains so reconfiguration is never blocked by credit polling.
- **Stale-message drain in `accept_deq`**: Some groups (PMU, IO) include a third drain clause that dequeues messages with a wrong SID or incomplete stage counter, preventing deadlocks after reconfiguration when leftover messages from a previous kernel remain in the pipeline. **Note**: In the current design (no mid-stream preemption), this drain should never fire — it is a relic from when preemption could leave stale messages in flight. The logic is retained because it could become useful again if preemption or probabilistic routing is added in the future.
