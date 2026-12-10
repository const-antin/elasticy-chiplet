# Elasticy Logging Framework & Visualizer Design

**Date:** 2026-07-25  
**Author:** Claude Code  
**Status:** Draft

## Overview

Add opt-in logging and visualization to the elasticy simulator, mirroring the proven design of dfsim's `visualize_df_sim.py`. The elasticy tracer will emit flit injection/delivery events (when packets leave/enter groups via the mesh), write a log file with configuration and trace data, and a Python visualizer will render an interactive HTML DAG showing which groups are active, their port traffic, and any stalls or errors.

## Problem Statement

Currently, elasticy lacks visibility into flit flow through groups and the mesh. The dfsim subsimulator has an excellent logging + visualization pipeline that:
- Captures per-channel flit activity with nesting-rank metadata
- Reconstructs tensor shapes from flit sequences
- Shows which operators are active/stalled/terminated/errored
- Provides interactive graph visualization with zoom, pan, and per-node detail

We want the same for elasticy, with minimal conceptual changes: treat groups as nodes (like dfsim's DAG operators) and their ports as channels.

## Solution

### 1. Rust: Extended Tracing in Interconnect

**File:** `src/hwsim/elasticy/interconnect.rs`

Extend the existing [`Tracer`](trace.rs) to record two new event types:

- **Inject events**: when a group's `OutputHandshake` injects a packet into the mesh at a node's output lane
- **Deliver events**: when the mesh delivers a packet to a group's input (before `InputHandshake` / `Demux` routing)

Each event captures:
- `tick`: cycle counter (same as existing trace)
- `src_group_id` / `dst_group_id`: the group sending or receiving (encoded in packet's `target` or source)
- `src_port` / `dst_port`: which output port of the source group, or which input port of the destination group
- `msg`: the full `ChannelMessage` payload

**Implementation approach:**
- Extend `Tracer` struct with new `Vec<InjectEvent>` and `Vec<DeliverEvent>` fields (or merge into existing `TraceEvent` with a unified format)
- Call `tracer.record_inject()` in [`fabric.rs`](fabric.rs)'s `SchedulerInjector` or per-group uplink when a packet is admitted to the mesh
- Call `tracer.record_deliver()` in [`interconnect.rs`](interconnect.rs)'s `Mesh::eval` when a packet reaches its destination node (existing `OutPort::Deliver` point)
- Capture the group ID via the packet's target location or a new metadata field

### 2. Rust: Logging to File

**Files:** `src/hwsim/elasticy/trace.rs`, simulation entry points (e.g., `main` or fabric builders)

Extend the existing `write_log()` function to serialize both the DAG manifest and trace events to a single JSON file (like dfsim), or split into separate files (DAG JSON + trace JSONL) for dfsim compatibility.

**Format (aligned with dfsim):**
- **`elasticy_dag.json`**: DAG manifest (existing `viz.rs` output)
- **`elasticy_trace.jsonl`**: One JSON object per line, each with fields:
  ```json
  {"tick": 42, "dir": "inject", "src_group": 3, "src_port": 0, "msg": {...}}
  {"tick": 43, "dir": "deliver", "dst_group": 5, "dst_port": 1, "msg": {...}}
  ```

**Environment variables** (control from simulation harness):
- `HWSIM_ELASTICY_TRACE=true`: enable tracing
- `HWSIM_ELASTICY_TRACE_FILE=/path/to/elasticy_trace.jsonl`: output file (default: `./elasticy_trace.jsonl`)
- `HWSIM_ELASTICY_DAG_FILE=/path/to/elasticy_dag.json`: DAG output file (default: `./elasticy_dag.json`)

### 3. Python: Visualizer

**File:** `tools/visualize_elasticy.py`

Copy and adapt `tools/visualize_df_sim.py`:

**Key adaptations:**
1. **Graph parsing**: Read elasticy's DAG manifest instead of dfsim's graph JSON
   - Groups become nodes (instead of operators)
   - Port connections become edges (or implicit via group placement)

2. **Trace parsing**: Handle inject/deliver events instead of send events
   - Route inject/deliver events to their source/destination groups
   - Treat (group_id, port_id) pairs as "channels" for per-port aggregation
   - Reuse shape-reconstruction logic if the message format matches

3. **Visualization**: Reuse the existing HTML/JS template
   - Nodes = groups (instead of DAG operators)
   - Edges = inter-group communication
   - Status colors: pending (active sends), terminated (no pending), idle (no traffic), error

4. **Command-line interface** (match dfsim):
   ```bash
   python3 tools/visualize_elasticy.py --graph elasticy_dag.json -o elasticy_viz.html
   python3 tools/visualize_elasticy.py --graph elasticy_dag.json --trace elasticy_trace.jsonl -o elasticy_viz.html
   ```

## Data Flow

```
Simulation runs
  ↓
group injects packet into mesh
  → Tracer.record_inject(tick, src_group, src_port, msg)
  ↓
mesh routes packet through interconnect
  ↓
mesh delivers packet to destination
  → Tracer.record_deliver(tick, dst_group, dst_port, msg)
  ↓
Simulation ends
  ↓
write_log() serializes DAG + trace to files
  ↓
visualize_elasticy.py reads files, aggregates per group/port
  ↓
generate_html() produces interactive HTML visualization
```

## Message Format Compatibility

The `ChannelMessage` type already carries metadata like nesting rank (`st`) and logical stop tokens (`t_st`) — these align with dfsim's payload format, so the shape-reconstruction algorithm can be reused directly if desirable.

If elasticy messages differ, the visualizer can gracefully degrade: it will still show per-port activity and termination (via `Message::End` tokens), just without tensor-shape inference.

## Backward Compatibility

- Tracing is **opt-in** via environment variables; existing simulations pay no cost
- Existing `Tracer` and `write_log()` remain unchanged; new events are additions
- If not enabled, the simulation behaves identically to today

## Testing

- Unit tests in `trace.rs` for new event serialization
- Integration test: run a small elasticy program with tracing enabled, verify DAG and trace files are written correctly and visualizer loads them without error

## Success Criteria

1. ✓ Elasticy simulator can emit inject/deliver events when tracing is enabled
2. ✓ Events are serialized to JSON/JSONL in dfsim-compatible format
3. ✓ `visualize_elasticy.py` reads files and generates HTML without errors
4. ✓ HTML shows groups as nodes, ports as channels, and traffic with status annotations
5. ✓ Interactive viz (zoom, pan, highlighting) works
6. ✓ No overhead when tracing is disabled
