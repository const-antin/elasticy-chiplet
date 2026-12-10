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
2. `SchedulerImport.bsv` imports `mkSchedulerCore` and stamps out four concrete `(* synthesize *)` modules — one per compute type/config shape.
3. Each reconfigurable group instantiates the matching scheduler locally. Requests arrive through that group's fabric ports; eligible configurations are applied directly through `next_config.get()`.

## Key Interfaces

### `Scheduler#(num_slots, config_type)`

The primary scheduler interface, defined in `Scheduler.bsv`:

| Method | Signature | Description |
|--------|-----------|-------------|
| `write_config` | `Action write_config(config_type cfg, Bool ready)` | Load a stream configuration into the scheduler before `start()`. |
| `start` | `Action start()` | Begin scheduling — transitions from config-loading to runtime mode. |
| `is_finished` | `Bool is_finished` | True when all resources are idle, all ready queues are drained, and no order-blocked entries remain. |
| `put_done` | `Action put_done()` | Mark the local resource idle after its current stream completes. |
| `next_config` | `Get#(config_type)` | Transactionally dispatches the next eligible configuration to the owning group when the group can accept it. |
| `put_request` | `Action put_request(RequestChannel rq)` | Enqueue an incoming request for scheduling. |
| `delivery_port` | `Maybe#(PortID) delivery_port()` | Report the destination port of the next request ready for its input handshake. |
| `get_delivery` | `ActionValue#(Tuple2#(PortID, RequestType)) get_delivery()` | Dequeue a request ready for the mapped stream's input handshake. |

### `Stack#(depth, t)`

| Method | Description |
|--------|-------------|
| `push(t)` | Push an item (blocks if full). |
| `pop()` | Pop the top item (blocks if empty). |
| `top()` / `topMaybe()` | Peek at the top element. |
| `notFull()` / `notEmpty()` | Capacity queries. |

## Dependencies

- **BSV libraries**: `Vector`, `FIFO`, `FIFOF`, `GetPut`, `RegFile`, `BRAMCore`, `StmtFSM`, `DReg`
- **Project packages**: `Types`, `Parameters`, `InterconnectTypes`, `Configs`, `Reconfigurable_Any`, `HandshakeTypes`, `ModernHeteroSystemImports`

## Design Decisions

- **Static placement via compiler hints**: Each configuration carries a placement field (accessed via the `HasPlacement` typeclass). The scheduler reads this to determine which physical resource to target. Dynamic idle-resource selection logic exists in the hardware but is unused — the compiler is the sole authority on placement.
- **Timestamp-priority scheduling**: When multiple streams are ready for the same resource, the scheduler picks the one with the highest timestamp (`ready_counter`). This gives priority to streams that have been waiting longest, preventing starvation.
- **Order-index constraints**: Streams can carry an `OrderIndex` that enforces sequential scheduling on a resource. A stream with order index `z` cannot be scheduled until all streams with lower order indices have completed on that resource. This is used for phased execution (e.g., QKV before attention).
- **Transactional local dispatch**: `next_config.get()` atomically selects and marks a configuration busy only when the owning group can apply it. Backpressure therefore cannot lose a one-cycle configuration notification.
- **Pending-request flushing**: When a stream is newly mapped to a resource, any requests that arrived before the mapping was established are buffered in `pending_request` RegFiles. The `flush_pending_requests` state machine drains these one port per cycle after scheduling.
- **Generic over config type**: `mkSchedulerCore` uses typeclasses (`HasStreamID`, `HasPlacement`, `HasOrderIndex`, `ToReconfigurableAnyConfig`) so the same logic handles IO, CU, MMU, and PMU configurations without code duplication.

## Configuration RAM

All four concrete schedulers use the shared core's single-port synchronous
`mkBRAMCore1` configuration table. Writes occur only before `start`; runtime
reads share that port. The table stores the configuration payload alone, with
resettable per-slot validity bits outside RAM. It needs no memory initialization.

An eligible ready head triggers a one-cycle RAM read, followed by capture into
a single-entry response FIFO. The head stays in the ready queue while the
response waits for the owning group. Only `next_config.get()` consumes both,
marks the resource busy, advances ordering, and starts pending-request flushing.
One outstanding read and one buffered configuration bound the added storage;
consumer stalls cannot overwrite the response or commit dispatch early.

Run `python3 elasticy/test/RTLFreezeArithmetic/run.py TestSchedulerReady TestSchedulerBRAM`
from the repository root to check ordered contexts and every configured slot
of IO, CU, MMU, and PMU schedulers under consumer backpressure and request traffic.
