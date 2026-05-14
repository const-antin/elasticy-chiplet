# Scheduler

## Purpose

The Scheduler subsystem manages virtual-to-physical resource mapping for the Elasticy accelerator. Each stream configuration (identified by a `StreamID`) includes a **compiler-assigned placement hint** specifying which physical resource it should run on. The scheduler does not dynamically select idle resources — placement is determined statically by the compiler, and the scheduler honors these hints. Its runtime job is to dispatch reconfiguration packets to the specified resources over the interconnect fabric, enforce ordering constraints between dependent streams on the same resource, and forward any buffered handshake requests.

**Note**: The scheduler hardware retains the ability to select idle resources dynamically, but this capability is not exercised in the current system. All placement decisions come from the compiler.

## Subdirectory Inventory

| Subdirectory | Description |
|------|-------------|
| `Synth/` | Deprecated synthesis wrappers and import stubs. Scheduler synthesis boundaries are now in `SchedulerImport.bsv` at this level. |

## Files at This Level

| File | Description |
|------|-------------|
| `Scheduler.bsv` | Core scheduling engine (`mkSchedulerCore`). Parameterized over resource count, slot count, and config type. Implements request handling, timestamp-priority scheduling, ordered promotion, and pending-request flushing. |
| `SchedulerImport.bsv` | Concrete synthesizable scheduler instantiations (`mkIOScheduler`, `mkCUScheduler`, `mkMMUScheduler`, `mkPMUScheduler`) and coordinate-vector builders that map resource indices to 2D grid positions. |
| `Stack.bsv` | Generic hardware stack (`mkStack`) with `push`/`pop`/`top` interface, implemented as a shift-register of `Maybe#(t)` elements. |

## How Subdirectories Compose

`Synth/` is vestigial. The active synthesis path is:

1. `Scheduler.bsv` defines `mkSchedulerCore`, a fully generic module parameterized by `num_resources`, `num_slots`, and `config_type`.
2. `SchedulerImport.bsv` imports `mkSchedulerCore` and stamps out four concrete `(* synthesize *)` modules — one per compute type — passing the appropriate coordinate functions and `ComputeType` tag.
3. `ModernHeteroSystem.bsv` (in `src/System/`) instantiates these four schedulers and wires them to the fabric and resource units.

## Key Interfaces

### `Scheduler#(num_resources, num_slots, config_type)`

The primary scheduler interface, defined in `Scheduler.bsv`:

| Method | Signature | Description |
|--------|-----------|-------------|
| `write_config` | `Action write_config(config_type cfg, Bool ready)` | Load a stream configuration into the scheduler before `start()`. |
| `start` | `Action start()` | Begin scheduling — transitions from config-loading to runtime mode. |
| `is_finished` | `Bool is_finished` | True when all resources are idle, all ready queues are drained, and no order-blocked entries remain. |
| `dones` | `Vector#(num_resources, Done)` | Per-resource done signals; the system calls `put_done()` when a resource completes its current stream. |
| `to_fabric` | `ActionValue#(DataWithTarget) to_fabric()` | Dequeues the next reconfiguration or request packet to inject into the VC interconnect. |
| `put_request` | `Action put_request(Tuple2#(Location, RequestChannel) rq)` | Enqueue an incoming request (from the handshake layer) for scheduling. |

### `Stack#(depth, t)`

| Method | Description |
|--------|-------------|
| `push(t)` | Push an item (blocks if full). |
| `pop()` | Pop the top item (blocks if empty). |
| `top()` / `topMaybe()` | Peek at the top element. |
| `notFull()` / `notEmpty()` | Capacity queries. |

## Dependencies

- **BSV libraries**: `Vector`, `FIFO`, `FIFOF`, `GetPut`, `RegFile`, `StmtFSM`, `DReg`
- **Project packages**: `Types`, `Parameters`, `InterconnectTypes`, `Configs`, `Reconfigurable_Any`, `HandshakeTypes`, `ModernHeteroSystemImports`

## Design Decisions

- **Static placement via compiler hints**: Each configuration carries a placement field (accessed via the `HasPlacement` typeclass). The scheduler reads this to determine which physical resource to target. Dynamic idle-resource selection logic exists in the hardware but is unused — the compiler is the sole authority on placement.
- **Timestamp-priority scheduling**: When multiple streams are ready for the same resource, the scheduler picks the one with the highest timestamp (`ready_counter`). This gives priority to streams that have been waiting longest, preventing starvation.
- **Order-index constraints**: Streams can carry an `OrderIndex` that enforces sequential scheduling on a resource. A stream with order index `z` cannot be scheduled until all streams with lower order indices have completed on that resource. This is used for phased execution (e.g., QKV before attention).
- **Two-phase pipeline**: The `choose_ready_winner` rule selects the best candidate across all resources each cycle, then `schedule_execute` performs the actual mapping and config injection. This split avoids a monolithic combinational path.
- **Pending-request flushing**: When a stream is newly mapped to a resource, any requests that arrived before the mapping was established are buffered in `pending_request` RegFiles. The `flush_pending_requests` state machine drains these one port per cycle after scheduling.
- **Generic over config type**: `mkSchedulerCore` uses typeclasses (`HasStreamID`, `HasPlacement`, `HasOrderIndex`, `ToReconfigurableAnyConfig`) so the same logic handles IO, CU, MMU, and PMU configurations without code duplication.
