# Elasticy Logging Framework & Visualizer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement opt-in flit injection/delivery logging for elasticy simulator with a Python visualizer that mirrors dfsim's design.

**Architecture:** Extend the existing `Tracer` struct with inject/deliver event recording, serialize to JSONL, and adapt `visualize_df_sim.py` to read elasticy's format. Groups are treated as nodes, (group, port) pairs as channels. Environment variables control enabling.

**Tech Stack:** Rust (serde_json), Python 3 (argparse, json, defaultdict), dagre.js (existing visualization template)

## Global Constraints

- Tracing is opt-in via `HWSIM_ELASTICY_TRACE=true` (default: disabled)
- Trace output files: `elasticy_dag.json` and `elasticy_trace.jsonl` (paths configurable via env vars)
- Zero overhead when tracing is disabled — no allocations, no tracer initialization
- Message format uses existing `ChannelMessage` (includes `st`, `t_st`, and `Message::End`)
- Backward compatible: existing `Tracer` and `write_log()` unchanged

---

## File Structure

**Rust files to modify:**
- `src/hwsim/elasticy/trace.rs`: Add `InjectEvent`, `DeliverEvent` types, extend `Tracer`, update `write_log()`
- `src/hwsim/elasticy/interconnect.rs`: Record deliver events in `Mesh::eval`
- `src/hwsim/elasticy/fabric.rs`: Record inject events at packet injection points

**Python file to create:**
- `tools/visualize_elasticy.py`: Adapt `visualize_df_sim.py` for elasticy format

---

## Task 1: Define Event Types in trace.rs

**Files:**
- Modify: `src/hwsim/elasticy/trace.rs`
- Test: Inline in `trace.rs` (existing pattern)

**Interfaces:**
- Produces: `struct InjectEvent { tick: u64, src_group: u32, src_port: u32, msg: ChannelMessage }`
- Produces: `struct DeliverEvent { tick: u64, dst_group: u32, dst_port: u32, msg: ChannelMessage }`
- Produces: Modified `Tracer` struct with `injections: RefCell<Vec<InjectEvent>>` and `deliveries: RefCell<Vec<DeliverEvent>>`

**Steps:**

- [ ] **Step 1: Add event type definitions**

In `trace.rs`, after the existing `TraceEvent` struct, add:

```rust
#[derive(Clone, Debug, serde::Serialize)]
pub struct InjectEvent {
    pub tick: u64,
    pub src_group: u32,
    pub src_port: u32,
    pub msg: ChannelMessage,
}

#[derive(Clone, Debug, serde::Serialize)]
pub struct DeliverEvent {
    pub tick: u64,
    pub dst_group: u32,
    pub dst_port: u32,
    pub msg: ChannelMessage,
}
```

- [ ] **Step 2: Extend Tracer struct**

Modify the `Tracer` struct definition to add two new fields after `events`:

```rust
pub struct Tracer {
    events: RefCell<Vec<TraceEvent>>,
    cycle: Cell<u64>,
    injections: RefCell<Vec<InjectEvent>>,
    deliveries: RefCell<Vec<DeliverEvent>>,
}
```

- [ ] **Step 3: Update Tracer::new() and Default implementation**

Modify both to initialize the new fields:

```rust
impl Tracer {
    pub fn new() -> Rc<Tracer> {
        Rc::new(Tracer {
            events: RefCell::new(Vec::new()),
            cycle: Cell::new(0),
            injections: RefCell::new(Vec::new()),
            deliveries: RefCell::new(Vec::new()),
        })
    }
}

impl Default for Tracer {
    fn default() -> Self {
        Tracer {
            events: RefCell::new(Vec::new()),
            cycle: Cell::new(0),
            injections: RefCell::new(Vec::new()),
            deliveries: RefCell::new(Vec::new()),
        }
    }
}
```

- [ ] **Step 4: Commit**

```bash
git add src/hwsim/elasticy/trace.rs
git commit -m "feat(trace): add InjectEvent and DeliverEvent types to Tracer"
```

---

## Task 2: Implement Event Recording Methods

**Files:**
- Modify: `src/hwsim/elasticy/trace.rs`
- Test: Inline unit tests

**Interfaces:**
- Consumes: `InjectEvent`, `DeliverEvent` types from Task 1
- Produces: `fn record_inject(&self, src_group: u32, src_port: u32, msg: &ChannelMessage)` 
- Produces: `fn record_deliver(&self, dst_group: u32, dst_port: u32, msg: &ChannelMessage)`
- Produces: `fn injections(&self) -> Ref<'_, Vec<InjectEvent>>`
- Produces: `fn deliveries(&self) -> Ref<'_, Vec<DeliverEvent>>`

**Steps:**

- [ ] **Step 1: Add record_inject method**

In `trace.rs`, add to the `impl Tracer` block after the `record()` method:

```rust
/// Record a packet injected from a group into the mesh.
pub fn record_inject(&self, src_group: u32, src_port: u32, msg: &ChannelMessage) {
    self.injections.borrow_mut().push(InjectEvent {
        tick: self.cycle.get(),
        src_group,
        src_port,
        msg: msg.clone(),
    });
}
```

- [ ] **Step 2: Add record_deliver method**

In the same `impl Tracer` block:

```rust
/// Record a packet delivered to a group from the mesh.
pub fn record_deliver(&self, dst_group: u32, dst_port: u32, msg: &ChannelMessage) {
    self.deliveries.borrow_mut().push(DeliverEvent {
        tick: self.cycle.get(),
        dst_group,
        dst_port,
        msg: msg.clone(),
    });
}
```

- [ ] **Step 3: Add getter methods**

In the same `impl Tracer` block:

```rust
/// Borrow the injections recorded so far.
pub fn injections(&self) -> Ref<'_, Vec<InjectEvent>> {
    self.injections.borrow()
}

/// Borrow the deliveries recorded so far.
pub fn deliveries(&self) -> Ref<'_, Vec<DeliverEvent>> {
    self.deliveries.borrow()
}
```

- [ ] **Step 4: Write unit test for inject**

In the `#[cfg(test)] mod tests` section at the end of `trace.rs`, add:

```rust
#[test]
fn records_inject_events_with_cycle_stamps() {
    let tracer = Tracer::new();
    let msg = ChannelMessage::data(
        Data::Tile(Tile::from_scalar(7)),
        0, 1, 0,
        GlobalPortID {
            sid: StreamID { id: 0, compute_type: ComputeType::CU },
            pid: 0,
        },
    );
    
    tracer.tick();
    tracer.record_inject(3, 0, &msg);
    tracer.tick();
    tracer.record_inject(5, 1, &msg);
    
    let injects = tracer.injections();
    assert_eq!(injects.len(), 2);
    assert_eq!(injects[0].tick, 1);
    assert_eq!(injects[0].src_group, 3);
    assert_eq!(injects[0].src_port, 0);
    assert_eq!(injects[1].tick, 2);
    assert_eq!(injects[1].src_group, 5);
    assert_eq!(injects[1].src_port, 1);
}
```

- [ ] **Step 5: Write unit test for deliver**

Add to the same `mod tests`:

```rust
#[test]
fn records_deliver_events_with_cycle_stamps() {
    let tracer = Tracer::new();
    let msg = ChannelMessage::data(
        Data::Tile(Tile::from_scalar(42)),
        0, 1, 0,
        GlobalPortID {
            sid: StreamID { id: 1, compute_type: ComputeType::CU },
            pid: 0,
        },
    );
    
    tracer.tick();
    tracer.record_deliver(7, 2, &msg);
    
    let delivers = tracer.deliveries();
    assert_eq!(delivers.len(), 1);
    assert_eq!(delivers[0].tick, 1);
    assert_eq!(delivers[0].dst_group, 7);
    assert_eq!(delivers[0].dst_port, 2);
}
```

- [ ] **Step 6: Run tests to verify they pass**

```bash
cd /Users/konstantinhossfeld/git/kunle/hwsim-elasticy-v2-with-rebuttal/hwsim
cargo test elasticy::trace --lib
```

Expected: Both tests PASS

- [ ] **Step 7: Commit**

```bash
git add src/hwsim/elasticy/trace.rs
git commit -m "feat(trace): add record_inject and record_deliver methods"
```

---

## Task 3: Update write_log() to Serialize New Events

**Files:**
- Modify: `src/hwsim/elasticy/trace.rs`
- Test: Inline unit test

**Interfaces:**
- Consumes: `Tracer::injections()`, `Tracer::deliveries()` from Task 2
- Produces: Modified `write_log(path, dag, tracer)` that writes JSONL with both old and new events

**Steps:**

- [ ] **Step 1: Create a unified event enum for serialization**

Add before the `write_log` function:

```rust
#[derive(serde::Serialize)]
#[serde(tag = "dir")]
enum LogEvent<'a> {
    #[serde(rename = "send")]
    Send {
        tick: u64,
        to: Location,
        msg: &'a ChannelMessage,
    },
    #[serde(rename = "inject")]
    Inject {
        tick: u64,
        src_group: u32,
        src_port: u32,
        msg: &'a ChannelMessage,
    },
    #[serde(rename = "deliver")]
    Deliver {
        tick: u64,
        dst_group: u32,
        dst_port: u32,
        msg: &'a ChannelMessage,
    },
}
```

- [ ] **Step 2: Rewrite write_log() to output JSONL**

Replace the existing `write_log` function:

```rust
/// Write DAG manifest and trace events (existing and new inject/deliver) to files.
/// 
/// Writes:
/// - DAG to `<path>.json` (or configured via env var)
/// - Trace events to `<path>.jsonl` (or configured via env var)
pub fn write_log(dag_path: &str, dag: &super::viz::DagManifest, tracer: &Tracer) -> io::Result<()> {
    // Write DAG manifest
    let dag_file = std::fs::File::create(dag_path)?;
    serde_json::to_writer_pretty(dag_file, dag)?;
    
    // Determine trace output file from env var or derive from dag_path
    let trace_path = std::env::var("HWSIM_ELASTICY_TRACE_FILE")
        .unwrap_or_else(|_| {
            dag_path
                .strip_suffix(".json")
                .map(|s| format!("{}_trace.jsonl", s))
                .unwrap_or_else(|| format!("{}.jsonl", dag_path))
        });
    
    // Write trace events to JSONL
    let trace_file = std::fs::File::create(&trace_path)?;
    let mut writer = std::io::BufWriter::new(trace_file);
    
    // Write existing events (delivered messages)
    for event in tracer.events().iter() {
        let log_event = LogEvent::Send {
            tick: event.cycle,
            to: event.to,
            msg: &event.msg,
        };
        serde_json::to_writer(&mut writer, &log_event)?;
        writeln!(&mut writer)?;
    }
    
    // Write inject events
    for event in tracer.injections().iter() {
        let log_event = LogEvent::Inject {
            tick: event.tick,
            src_group: event.src_group,
            src_port: event.src_port,
            msg: &event.msg,
        };
        serde_json::to_writer(&mut writer, &log_event)?;
        writeln!(&mut writer)?;
    }
    
    // Write deliver events
    for event in tracer.deliveries().iter() {
        let log_event = LogEvent::Deliver {
            tick: event.tick,
            dst_group: event.dst_group,
            dst_port: event.dst_port,
            msg: &event.msg,
        };
        serde_json::to_writer(&mut writer, &log_event)?;
        writeln!(&mut writer)?;
    }
    
    Ok(())
}
```

- [ ] **Step 3: Add io::Write import**

At the top of `trace.rs`, add to the imports if not present:

```rust
use std::io::Write;
```

- [ ] **Step 4: Write unit test for write_log with inject/deliver events**

In the `#[cfg(test)] mod tests` section, add:

```rust
#[test]
fn writes_inject_deliver_events_to_jsonl() {
    use std::fs;
    use std::path::Path;
    
    let tracer = Tracer::new();
    let msg = ChannelMessage::data(
        Data::Tile(Tile::from_scalar(99)),
        0, 1, 0,
        GlobalPortID {
            sid: StreamID { id: 2, compute_type: ComputeType::CU },
            pid: 0,
        },
    );
    
    tracer.tick();
    tracer.record_inject(10, 0, &msg);
    tracer.tick();
    tracer.record_deliver(11, 1, &msg);
    
    let dag = super::super::viz::DagManifest { nodes: vec![] };
    let test_file = "/tmp/test_elasticy_trace";
    let dag_file = format!("{}_dag.json", test_file);
    
    write_log(&dag_file, &dag, &tracer).unwrap();
    
    let trace_file = format!("{}_dag_trace.jsonl", test_file);
    let contents = fs::read_to_string(&trace_file).unwrap();
    let lines: Vec<&str> = contents.lines().collect();
    
    assert!(lines.len() >= 2);
    assert!(lines[0].contains("\"inject\""));
    assert!(lines[0].contains("\"src_group\":10"));
    assert!(lines[1].contains("\"deliver\""));
    assert!(lines[1].contains("\"dst_group\":11"));
    
    // Cleanup
    let _ = fs::remove_file(&dag_file);
    let _ = fs::remove_file(&trace_file);
}
```

- [ ] **Step 5: Run tests to verify they pass**

```bash
cargo test elasticy::trace --lib -- --nocapture
```

Expected: PASS (including the new write_log test)

- [ ] **Step 6: Commit**

```bash
git add src/hwsim/elasticy/trace.rs
git commit -m "feat(trace): extend write_log to serialize inject/deliver events to JSONL"
```

---

## Task 4: Add Environment Variable Control

**Files:**
- Modify: `src/hwsim/elasticy/interconnect.rs` (or fabric builder)
- Modify: `src/hwsim/elasticy/fabric.rs` (where Mesh and Tracer are built)

**Interfaces:**
- Consumes: Existing `Mesh::build()` and `Fabric::build()` builders
- Produces: Helper function to check if tracing is enabled
- Produces: Optional Tracer only when enabled

**Steps:**

- [ ] **Step 1: Add a helper function to check tracing enablement**

In `trace.rs`, add a public function before or after `write_log()`:

```rust
/// Check if elasticy tracing is enabled via environment variable.
pub fn tracing_enabled() -> bool {
    std::env::var("HWSIM_ELASTICY_TRACE")
        .map(|v| v == "true" || v == "1" || v == "yes")
        .unwrap_or(false)
}

/// Get the configured DAG output file path, or default to "elasticy_dag.json".
pub fn dag_output_path() -> String {
    std::env::var("HWSIM_ELASTICY_DAG_FILE")
        .unwrap_or_else(|_| "elasticy_dag.json".to_string())
}

/// Get the configured trace output file path, or default based on DAG path.
pub fn trace_output_path(dag_path: &str) -> String {
    std::env::var("HWSIM_ELASTICY_TRACE_FILE")
        .unwrap_or_else(|_| {
            dag_path
                .strip_suffix(".json")
                .map(|s| format!("{}_trace.jsonl", s))
                .unwrap_or_else(|| format!("{}.jsonl", dag_path))
        })
}
```

- [ ] **Step 2: Document usage in a module doc comment**

Add to the top of `trace.rs`:

```rust
//! Opt-in interconnect delivery trace, for debugging deadlocks/stalls.
//!
//! Enabled by setting environment variable `HWSIM_ELASTICY_TRACE=true`.
//! Configure output files with `HWSIM_ELASTICY_DAG_FILE` and `HWSIM_ELASTICY_TRACE_FILE`.
//!
//! Captures every packet delivered to a destination node, every injection from a group,
//! cycle-stamped. This covers every [`super::types::ChannelMessage`] kind.
//!
//! Disabled by default: no Tracer is created if not enabled, so existing simulations
//! pay zero cost.
```

- [ ] **Step 3: Run tests to verify helpers work**

```bash
cargo test elasticy::trace --lib
```

Expected: PASS

- [ ] **Step 4: Commit**

```bash
git add src/hwsim/elasticy/trace.rs
git commit -m "feat(trace): add environment variable control for tracing"
```

---

## Task 5: Wire Up Inject Event Recording in Fabric

**Files:**
- Modify: `src/hwsim/elasticy/fabric.rs`

**Interfaces:**
- Consumes: `Tracer::record_inject()` from Task 2, env var checks from Task 4
- Produces: Calls to `tracer.record_inject()` when packets are injected from groups

**Steps:**

- [ ] **Step 1: Identify injection points in fabric.rs**

Read `src/hwsim/elasticy/fabric.rs` and find where `Packet`s are created and handed to the mesh (typically in `Uplink` or per-group output paths). Look for calls to `lane.enq()` or `inject()` methods. Note the group ID and port information available at that point.

- [ ] **Step 2: Add tracer parameter to injection functions**

Modify the relevant function signatures to accept an optional `Rc<Tracer>`:

Example (find actual location in your code):
```rust
fn inject_from_group(
    tracer: Option<Rc<Tracer>>,
    group_id: u32,
    port: u32,
    pkt: &Packet,
    mesh: &Mesh,
) {
    if let Some(t) = &tracer {
        t.record_inject(group_id, port, &pkt.msg);
    }
    // ... existing injection logic
}
```

- [ ] **Step 3: Pass tracer through to injection calls**

Modify the `Fabric` struct or builder to carry an optional `Tracer`, and pass it through all paths that lead to packet injection. If the `Fabric::build()` or similar method doesn't already take a tracer, make it optional:

```rust
pub fn build_with_tracer(
    // ... existing parameters ...
    tracer: Option<Rc<Tracer>>,
) -> Self {
    // Store tracer and use it in injection paths
}
```

- [ ] **Step 4: Add unit test for inject recording**

This will be integration-level; add to an existing example or test that creates a small fabric with tracing enabled, runs one tick, and verifies an inject event was recorded.

Example structure (actual test depends on your existing test setup):
```rust
#[test]
fn records_inject_events_from_group_output() {
    // Set env var
    std::env::set_var("HWSIM_ELASTICY_TRACE", "true");
    
    let tracer = Tracer::new();
    // Create a small fabric and inject a packet
    // Run one tick
    // Assert tracer.injections().len() > 0
}
```

- [ ] **Step 5: Run tests**

```bash
cargo test elasticy --lib
```

Expected: New test PASS, existing tests still PASS

- [ ] **Step 6: Commit**

```bash
git add src/hwsim/elasticy/fabric.rs
git commit -m "feat(fabric): record inject events when packets enter mesh from groups"
```

---

## Task 6: Wire Up Deliver Event Recording in Interconnect

**Files:**
- Modify: `src/hwsim/elasticy/interconnect.rs`

**Interfaces:**
- Consumes: `Tracer::record_deliver()` from Task 2
- Produces: Calls to `tracer.record_deliver()` when packets are delivered to group inputs

**Steps:**

- [ ] **Step 1: Locate Mesh::eval delivery point**

Read `Mesh::eval()` and find where `OutPort::Deliver` is processed — this is where a packet reaches its destination node. Note: This may already be instrumented with `tracer.record()` for backwards-compatible tracing; we add a second call for deliver events.

- [ ] **Step 2: Determine dst_group and dst_port at delivery**

At the delivery point, the packet's `target` location is known. Map that location to a group ID (this may require looking up group placement info passed to the Mesh). Similarly, determine which input port the packet is bound for (this may be encoded in the message or known from the routing logic).

Example (pseudo-code, adapt to actual structure):
```rust
// In Mesh::eval, at OutPort::Deliver processing:
if let Some(tracer) = &self.tracer {
    let dst_group = location_to_group_id(pkt.target); // TODO: implement lookup
    let dst_port = pkt.msg.destination_port(); // TODO: adjust based on message type
    tracer.record_deliver(dst_group, dst_port, &pkt.msg);
}
```

- [ ] **Step 3: Add group placement lookup to Mesh**

If not already present, add a method or field to `Mesh` that maps `Location` to group ID. This is essential for recording which group received the packet.

Example:
```rust
// In Mesh struct or constructor:
location_to_group: HashMap<Location, u32>,

// Helper method:
pub fn get_group_at_location(&self, loc: Location) -> Option<u32> {
    self.location_to_group.get(&loc).copied()
}
```

- [ ] **Step 4: Modify Mesh::eval to record deliver events**

In the `OutPort::Deliver` handler of `Mesh::eval()`, add the deliver recording:

```rust
OutPort::Deliver { to, pkt } => {
    if let Some(tracer) = &self.tracer {
        if let Some(dst_group) = self.get_group_at_location(to) {
            // Determine destination port (may vary by message type)
            let dst_port = 0; // TODO: extract from message or routing info
            tracer.record_deliver(dst_group, dst_port, pkt);
        }
    }
    // ... existing deliver logic
}
```

- [ ] **Step 5: Add unit test for deliver recording**

Add to elasticy tests (or integrate with Task 5's test):
```rust
#[test]
fn records_deliver_events_when_packets_reach_destination() {
    std::env::set_var("HWSIM_ELASTICY_TRACE", "true");
    
    let tracer = Tracer::new();
    // Create a small mesh with groups at known locations
    // Inject a packet and route it to a destination
    // Run until it is delivered
    // Assert tracer.deliveries().len() > 0 and contains expected group/port
}
```

- [ ] **Step 6: Run tests**

```bash
cargo test elasticy --lib
```

Expected: PASS

- [ ] **Step 7: Commit**

```bash
git add src/hwsim/elasticy/interconnect.rs
git commit -m "feat(interconnect): record deliver events when packets reach destination groups"
```

---

## Task 7: Create visualize_elasticy.py

**Files:**
- Create: `tools/visualize_elasticy.py`

**Interfaces:**
- Consumes: DAG JSON file (elasticy_dag.json) with groups as nodes
- Consumes: Trace JSONL file (elasticy_trace.jsonl) with inject/deliver events
- Produces: Interactive HTML visualization

**Steps:**

- [ ] **Step 1: Copy visualize_df_sim.py as template**

```bash
cp /Users/konstantinhossfeld/git/kunle/hwsim-elasticy-v2-with-rebuttal/hwsim/tools/visualize_df_sim.py \
   /Users/konstantinhossfeld/git/kunle/hwsim-elasticy-v2-with-rebuttal/hwsim/tools/visualize_elasticy.py
```

- [ ] **Step 2: Update module docstring and usage**

Replace the top docstring with:

```python
"""Visualize elasticy simulator: groups + trace overlay.

Usage:
  python3 tools/visualize_elasticy.py --graph elasticy_dag.json -o elasticy_viz.html
  python3 tools/visualize_elasticy.py --graph elasticy_dag.json --trace elasticy_trace.jsonl -o elasticy_viz.html

Graph JSON is the elasticy DAG manifest (generated when HWSIM_ELASTICY_DAG_FILE is set).

Trace JSONL lines are emitted with:
  HWSIM_ELASTICY_TRACE=true
  optional: HWSIM_ELASTICY_TRACE_FILE=/path/to/elasticy_trace.jsonl

Each trace line is a JSON object:
  {"tick": <u64>, "dir": "inject", "src_group": <u32>, "src_port": <u32>, "msg": {...}}
  {"tick": <u64>, "dir": "deliver", "dst_group": <u32>, "dst_port": <u32>, "msg": {...}}

The visualizer treats (group_id, port_id) pairs as "channels" and aggregates activity
per group and port, showing status (pending, terminated, active, idle, error) and
flit counts.
"""
```

- [ ] **Step 3: Adapt build_dag function for elasticy**

Replace `build_dag()` with elasticy-specific logic. The elasticy DAG manifest has `nodes` (groups), not operators or edge_rows. Adapt:

```python
def build_dag(nodes: list) -> tuple[dict, list]:
    """Return node_map keyed by ``g0``…``g{n-1}`` (JSON array index).
    
    For elasticy, nodes are groups with placement and port info.
    """
    node_map = {f"g{i}": n for i, n in enumerate(nodes)}
    
    dag_edges = []
    # Elasticy doesn't have explicit DAG edges; they're implicit via mesh routing.
    # For now, edges can be inferred from traffic in the trace.
    # Return empty list; trace parsing will populate implicit edges.
    
    return node_map, dag_edges
```

- [ ] **Step 4: Adapt load_trace_jsonl to handle inject/deliver**

Replace the trace parsing logic:

```python
def load_trace_jsonl(path: str) -> tuple[list[dict], list[dict]]:
    """Return (inject_records, deliver_records)."""
    injects: list[dict] = []
    delivers: list[dict] = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if not TRACE_JSON_RE.match(line):
                continue
            try:
                o = json.loads(line)
            except json.JSONDecodeError:
                continue
            d = o.get("dir")
            if d == "inject":
                if "src_group" not in o or "tick" not in o:
                    continue
                msg = o.get("msg")
                st, t_st, end_flag = _msg_st_t_st_and_end_flag(msg)
                injects.append({
                    "tick": int(o["tick"]),
                    "src_group": int(o["src_group"]),
                    "src_port": int(o.get("src_port", 0)),
                    "msg": msg,
                    "st": st,
                    "t_st": t_st,
                    "end_flag": end_flag,
                })
            elif d == "deliver":
                if "dst_group" not in o or "tick" not in o:
                    continue
                msg = o.get("msg")
                st, t_st, end_flag = _msg_st_t_st_and_end_flag(msg)
                delivers.append({
                    "tick": int(o["tick"]),
                    "dst_group": int(o["dst_group"]),
                    "dst_port": int(o.get("dst_port", 0)),
                    "msg": msg,
                    "st": st,
                    "t_st": t_st,
                    "end_flag": end_flag,
                })
    return injects, delivers
```

- [ ] **Step 5: Adapt merge_trace to route by group instead of by channel**

Replace `merge_trace()` to aggregate inject/deliver events per (group, port) pair:

```python
def merge_trace(node_map: dict, injects: list, delivers: list) -> dict:
    """Per group, aggregate port activity from inject and deliver events."""
    summary = {}
    
    for nid, n in node_map.items():
        ports = defaultdict(list)
        
        # Aggregate deliver events for this group by port
        for ev in delivers:
            if ev["dst_group"] == int(nid[1:]):  # g0 -> 0
                port = ev["dst_port"]
                ports[port].append(ev)
        
        pids = {}
        for port, recs in sorted(ports.items()):
            if recs:
                st_sum = _channel_token_summary(recs, "st")
                t_sum = _channel_t_st_summary(recs)
                nd = sum(1 for r in recs if r["end_flag"] == 0)
                ne = sum(1 for r in recs if r["end_flag"] != 0)
                pids[str(port)] = {
                    "shape": st_sum["shape"],
                    "shape_s": st_sum["shape_s"],
                    "n_complete": st_sum["n_complete"],
                    "pending": st_sum["pending"],
                    "n_data": nd,
                    "n_end": ne,
                    "total": len(recs),
                    "expected_flits": st_sum["expected_flits"],
                    "shape_ok": st_sum["shape_ok"],
                    "shape_detail": st_sum["shape_detail"],
                    "first_tick": recs[0]["tick"] if recs else None,
                    "last_tick": recs[-1]["tick"] if recs else None,
                    "end_tail": st_sum["token_tail"],
                    "t_shape": t_sum["shape"],
                    "t_shape_s": t_sum["shape_s"],
                    "t_n_complete": t_sum["n_complete"],
                    "t_pending": t_sum["pending"],
                    "t_expected_flits": t_sum["expected_flits"],
                    "t_shape_ok": t_sum["shape_ok"],
                    "t_shape_detail": t_sum["shape_detail"],
                    "t_st_tail": t_sum["token_tail"],
                    "t_st_filtered_count": t_sum.get("filtered_count", 0),
                    "t_st_count_summary": t_sum.get("token_count_summary", ""),
                    "t_st_all_flit_count": t_sum.get("all_flit_count", 0),
                }
        
        total = sum(p["total"] for p in pids.values())
        has_pending = any(p["pending"] > 0 or p.get("t_pending", 0) > 0 for p in pids.values())
        has_shape_anomaly = any(not p["shape_ok"] or not p.get("t_shape_ok", True) for p in pids.values())
        terminated = all(p["n_end"] > 0 for p in pids.values()) if pids else False
        
        summary[nid] = {
            "pids": pids,
            "total": total,
            "out_total": 0,  # TODO: aggregate from inject events if desired
            "has_trace": total > 0,
            "has_pending": has_pending,
            "has_shape_anomaly": has_shape_anomaly,
            "terminated": terminated,
            "errors": [],
            "has_error": False,
            "error_lines": [],
            "shape_anomaly_lines": [],
        }
    
    return summary
```

- [ ] **Step 6: Adapt generate_html for group nodes**

Modify the `generate_html()` call to pass `legend_operator="Group"` and `badge_label="Group"`:

```python
html = generate_html(
    node_map, 
    dag_edges, 
    summary,
    title="elasticy simulator — groups + trace",
    subtitle="Groups as nodes, (group, port) pairs as channels. Status colors show activity and termination.",
    legend_operator="Group",
    badge_label="Group",
    page_title="elasticy viz",
)
```

- [ ] **Step 7: Adapt main() for elasticy file naming**

Update `main()` to use elasticy defaults:

```python
ap.add_argument("--graph", "-g", required=True, help="JSON from HWSIM_ELASTICY_DAG_FILE")
ap.add_argument("--trace", "-t", default="", help="JSONL trace (optional)")
ap.add_argument("-o", "--output", default="elasticy_viz.html")
```

- [ ] **Step 8: Test the visualizer with manual invocation**

Once Rust code is complete and produces output files, run:

```bash
python3 tools/visualize_elasticy.py \
  --graph elasticy_dag.json \
  --trace elasticy_trace.jsonl \
  -o elasticy_viz.html
```

Verify it produces valid HTML without errors.

- [ ] **Step 9: Commit**

```bash
git add tools/visualize_elasticy.py
git commit -m "feat(viz): add visualize_elasticy.py adapted from visualize_df_sim.py"
```

---

## Task 8: Integration Test — End-to-End Tracing and Visualization

**Files:**
- Modify: Existing elasticy example or create a small test
- Test: Verify output files and visualizer

**Steps:**

- [ ] **Step 1: Identify or create a small elasticy example**

Find a minimal elasticy program in `examples/` or `tests/` that:
- Places at least one group
- Sends and receives packets
- Completes in a small number of ticks

If none exists, create a minimal one that just injects and delivers a few packets.

- [ ] **Step 2: Run with tracing enabled**

Execute the example with environment variables set:

```bash
export HWSIM_ELASTICY_TRACE=true
export HWSIM_ELASTICY_DAG_FILE=/tmp/test_dag.json
export HWSIM_ELASTICY_TRACE_FILE=/tmp/test_trace.jsonl
cd /Users/konstantinhossfeld/git/kunle/hwsim-elasticy-v2-with-rebuttal/hwsim
cargo run --example <example_name> --release
```

- [ ] **Step 3: Verify output files exist**

Check that the files were created:

```bash
ls -lh /tmp/test_dag.json /tmp/test_trace.jsonl
```

Expected: Both files exist, sizes > 0

- [ ] **Step 4: Spot-check trace file format**

```bash
head -5 /tmp/test_trace.jsonl
```

Expected: Lines contain `"inject"` or `"deliver"`, `"tick"`, `"src_group"` or `"dst_group"`, `"msg"`

- [ ] **Step 5: Run visualizer**

```bash
python3 tools/visualize_elasticy.py \
  --graph /tmp/test_dag.json \
  --trace /tmp/test_trace.jsonl \
  -o /tmp/elasticy_viz.html
```

Expected: No errors, output file created

- [ ] **Step 6: Inspect generated HTML**

```bash
file /tmp/elasticy_viz.html
wc -l /tmp/elasticy_viz.html
```

Expected: HTML file with hundreds of lines (includes embedded JS/CSS)

- [ ] **Step 7: Spot-check HTML contains expected data**

```bash
grep -c "\"inject\"" /tmp/elasticy_viz.html || grep -c "\"deliver\"" /tmp/elasticy_viz.html
```

Expected: Matches found (trace data was embedded)

- [ ] **Step 8: Commit test results (if adding a test to the suite)**

If you created a formal test, commit it:

```bash
git add tests/elasticy_trace_integration_test.rs
git commit -m "test(elasticy): add end-to-end tracing and visualization integration test"
```

---

## Summary of Commits

By the end, your git history should include:

1. `feat(trace): add InjectEvent and DeliverEvent types to Tracer`
2. `feat(trace): add record_inject and record_deliver methods`
3. `feat(trace): extend write_log to serialize inject/deliver events to JSONL`
4. `feat(trace): add environment variable control for tracing`
5. `feat(fabric): record inject events when packets enter mesh from groups`
6. `feat(interconnect): record deliver events when packets reach destination groups`
7. `feat(viz): add visualize_elasticy.py adapted from visualize_df_sim.py`
8. `test(elasticy): add end-to-end tracing and visualization integration test` (optional)

---

## Rollback & Testing Strategy

- **Rollback:** Each task is independently committable. If a task fails, revert just that commit and fix before re-committing.
- **Testing:** Run `cargo test elasticy --lib` after each Rust task to catch regressions early.
- **Manual testing:** After Task 7, run a real elasticy program with tracing and load the HTML in a browser to verify interaction (zoom, pan, highlighting).

---

## Notes

- **Group ID mapping:** Task 6 will need a way to map mesh `Location` to group ID. This may already exist in your fabric builder or may need to be added to Mesh. Clarify during Task 5/6 implementation.
- **Port numbering:** The source and destination ports are assumed to be simple integers (0, 1, 2, ...). If your groups have named ports or more complex routing, adapt the serialization format and visualizer accordingly.
- **Shape reconstruction:** The visualizer reuses dfsim's shape reconstruction algorithm (via `_channel_token_summary` and `_channel_t_st_summary`), assuming elasticy's `ChannelMessage` carries `st` and `t_st` fields. If the format differs, the visualizer will gracefully degrade to showing only activity/termination without shapes.
