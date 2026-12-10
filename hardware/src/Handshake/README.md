# Handshake — Connection Setup and Data Routing Protocol

## Purpose

The Handshake directory implements the protocol layer that establishes logical connections between compute/memory units before data flows. When a producer wants to send data to a consumer, it doesn't know the consumer's physical location on the chip. The output handshake sends a location request to the scheduler, receives the physical coordinates, and then tags outgoing data with those coordinates for the interconnect to route. The input handshake receives those requests and responds with its own location.

**Architecture-wide note**: The current Elasticy design never preempts streams mid-execution. All streams run to completion before reconfiguration occurs. The handshake code retains `Idle`-state logic from an earlier design that supported mid-stream preemption, but this logic is not exercised at runtime. This no-preemption property holds across the entire codebase, not just the handshake layer.

## Key Concepts

- **Virtual-to-physical address resolution**: Producers know the *logical* port ID (`GlobalPortID`) of their target but not its physical `Location` (x, y coordinates). The output handshake resolves this at runtime by querying the scheduler.
- **Three-phase protocol**: (1) Output unit sends a `RequestChannel` to the scheduler, (2) scheduler returns a `ResponseChannel` with the target's physical location, (3) output unit tags all subsequent data with physical coordinates (`DataWithPTarget`) for the interconnect.
- **End-token lifecycle**: Both handshake units track end tokens (`EndToken`) to know when a stream is complete. On seeing an end token, the output unit transitions back to `Idle` and can be reconfigured for a new connection. **Note**: In the current design, streams are never preempted mid-execution, so the `Idle` transition paths (and associated logic) are effectively unused at runtime. The code is not wrong, but reflects an older design where mid-stream preemption was possible.
- **Request caching**: The input handshake caches an early-arriving request if it hasn't been configured yet, replaying it once reconfiguration occurs.

## File Inventory

| File | Description |
|------|-------------|
| `HandshakeTypes.bsv` | Type definitions for the handshake protocol: `RequestType` (request ID + location + counter), `RequestChannel` (tagged union: `Tag_Request` / `Tag_Terminate`), `ResponseChannel` (tagged union: `Tag_Response` / `Tag_Reject`), and type aliases mapping `ChannelMessageBits` to `DataWithVTarget` (virtual-targeted) and `DataWithTarget` to `DataWithPTarget` (physical-targeted). |
| `HandshakeOutput.bsv` | Output handshake unit (`mkOutputHandshake`). State machine: `Idle` → `WaitingForResponse` → `Configured`. In `Idle`, first incoming data triggers a scheduler request. In `WaitingForResponse`, it stalls until the scheduler responds. In `Configured`, it tags data with physical coordinates and forwards it. Uses `CommitIfc` (`SendCommit`/`RecvCommit`) for the data path — combinational pass-through in steady state. (The `Idle` state and transitions back to it exist but are not exercised at runtime since streams are never preempted mid-execution.) |
| `HandshakeInput.bsv` | Input handshake unit (`mkInputHandshake`). Takes references to external input/output FIFOs (not internally buffered). In `Idle`, matches incoming requests against its configured `GlobalPortID` and responds with its `Location`. In `Active`, forwards data from input FIFO to output FIFO until an end token resets it to `Idle`. (Same caveat: the `Idle` re-entry path is legacy from when mid-stream preemption was supported.) |

## Key Interfaces

```
OutputHandshake_IFC:
  reconfigure(Maybe#(GlobalPortID))          -- set target logical ID
  put_response(ResponseChannel)              -- scheduler delivers location
  get_next_request_to_scheduler()            -- dequeue pending request
  has_next_request_to_scheduler()            -- poll for pending request
  snd : SendCommit#(DataWithPTarget)         -- physically-tagged data out
  rcv : RecvCommit#(DataWithVTarget)         -- virtually-tagged data in

InputHandshake_IFC:
  reconfigure(GlobalPortID)                  -- set own logical ID
  can_reconfigure()                          -- True when Idle
  get_response() / has_response()            -- location response to requester
  ready_for_new_data()                       -- True when Idle
```

## Dependencies

- `src/Types.bsv` — `ChannelMessage`, `ChannelMessageBits`, `GlobalPortID`, `StreamID`
- `src/Parameters.bsv` — compile-time parameters
- `src/Interconnect/InterconnectTypes.bsv` — `Location`, `DataWithTarget`
- `CommitIfc` (BSV library) — `SendCommit`, `RecvCommit`

## Design Decisions

- **Combinational pass-through in steady state**: Once configured, the output handshake adds zero latency — data flows through wires in a single cycle. The setup cost is paid only once per stream.
- **Scheduler-mediated routing**: Physical locations are not hardcoded; the scheduler can remap connections between reconfigurations, enabling dynamic dataflow graphs.
- **External FIFO ownership for input**: `mkInputHandshake` takes FIFO references as module parameters rather than creating internal buffers, allowing the instantiator to control buffering depth and type.
