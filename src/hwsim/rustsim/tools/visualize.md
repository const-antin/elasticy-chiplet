# Visualizing a simulation run

`elasticy/tools/visualize.py` turns a `{dag, trace}` JSON log into a
self-contained HTML page: a dagre.js DAG of every placed config, overlaid
with the interconnect delivery trace (every packet the mesh delivered to a
destination node, cycle-stamped). It's the tool to reach for whenever a run
hangs, times out, or produces the wrong output and you need to see *where*
in the mesh things actually stalled — not just that they did.

The JSON is produced by Rust directly (`elasticy::trace`/`elasticy::viz`);
the Python side does no parsing of its own, just rendering.

## Quick start

```sh
cargo run -p elasticy --example packed_configs
python3 elasticy/tools/visualize.py packed_configs_trace.json -o out.html
open out.html   # or: xdg-open out.html
```

`cargo run` writes the trace log to the current directory (path is printed
at the end of the run). `visualize.py` prints a quick text summary before
writing the HTML:

```
15 nodes, 28 edges
2747 trace events
  configuring: 3, pending: 4, active: 4, idle: 5
```

Two traced examples exist today:

- `packed_configs` — the reference 15-config GEMM pipeline.
- `packed_configs_pmu_printers` — the same program, but PMU0-3's data is
  diverted to printers instead of forwarded to the GEMM stage, for
  inspecting that stage in isolation. See its module doc.

## Reading the page

**The graph** (top): one box per placed config, laid out by dagre.js, edges
following each config's `targets`. Box color = compute type (IO/PMU/MMU/CU);
border/glow color = status:

| Status | Meaning |
|---|---|
| **idle** (gray) | Never received a single packet — not even a config fragment |
| **configuring** (purple) | Only control traffic (config fragments / resolve requests) arrived, no data yet |
| **active** (blue) | Data flowing, not yet closed |
| **pending** (amber, glowing) | A data stream is open but never saw its closing token — usually the flag for "something's stuck here" |
| **terminated** (green) | Cleanly closed |

A synthetic `(0,0) Scheduler` node appears if any control-plane traffic
(`Request`/`Response`) ever targeted the scheduler itself — useful since
that's the resolution path for any `ready=false` stream.

**Hovering a node** shows:
- the full config dump — every slot, every field, straight from the live
  Rust struct (no abbreviation);
- a per-port summary: reconstructed tensor shape (from the run of stop
  tokens), completed-vs-pending counts, data/end-token counts;
- control-traffic counts (`Request`/`Response`/`ConfigFragment`/`Divider`);
- targets (where this node's own outputs are wired);
- the **last 20 raw deliveries**, cycle-stamped and human-readable — e.g.
  `[c700] Request from (1,5) req_pid=2`. This is usually where the actual
  answer lives; the aggregate stats above it are a summary, not the full
  picture.

**Node detail cards** below the graph repeat the same information as a
static, scrollable list — better for `Ctrl+F`-ing across every node at once
than hovering one at a time.

**Edge labels** show `p{out}->p{in} [count]`; edges with zero delivered
packets are drawn thin and faint, so line weight alone tells you which paths
in the DAG actually carried traffic during the run.

## Partial / killed runs

Traced examples overwrite their log at the end of every checkpoint, not
just once at the end — so killing a run early (`Ctrl+C`, or even `kill -9`)
still leaves a valid, loadable log. A stream that's mid-flight when the log
was cut just renders as `active`/`pending` rather than `terminated`, which
is the correct picture for a deadlock investigation anyway — no special
handling needed on your part.

## Querying the JSON directly

The HTML is good for a first look, but the tooltip/card text is necessarily
abbreviated. For anything deeper, query the JSON straight from Python — this
is how the actual GEMM-cascade deadlock in `packed_configs` was traced down
to a specific failing scheduler request:

```python
import sys, json
sys.path.insert(0, "elasticy/tools")
import visualize as V

log = json.load(open("packed_configs_trace.json"))
node_map, edges = V.build_graph(log["dag"])
summary = V.summarize(node_map, log["trace"])

# Per-node status/counts, keyed by "x,y" coordinate:
for coord, s in summary.items():
    print(coord, s["status"], s["total"], s["control"])

# Every packet ever addressed to a specific stream, any port, any destination
# (e.g. to follow one stream's resolve-request/response handshake end to end):
hits = [ev for ev in log["trace"] if ev["msg"]["id"]["sid"] == {"id": 2, "compute_type": "MMU"}]
```

Useful entry points in `visualize.py`:

- `build_graph(dag) -> (node_map, edges)` — nodes keyed by `"x,y"` coordinate
  string, edges resolved from each node's logical `targets`.
- `summarize(node_map, trace) -> {coord: {...}}` — per-node status, per-pid
  shape reconstruction, control-traffic counts, recent-deliveries log.
- `reconstruct_shape(stop_tokens) -> (shape, n_complete, pending)` — generic
  tensor-shape reconstruction from a run of stop tokens.
- Every raw trace event is `{"cycle", "to": {"x","y"}, "msg": {"body", "id", "thread"}}`
  — `id` is the `GlobalPortID` the packet carries (for `Request`/`Response`,
  this is the port being *resolved*, not necessarily the asker — see the
  `ChannelMessageBody` doc comments in `elasticy/src/types.rs`).

## Adding tracing to your own example

```rust
use elasticy::trace::{Tracer, write_log};
use elasticy::viz::build_dag_manifest;

let tracer = Tracer::new();
let fabric = Fabric::build_traced_with_grids(
    sim, mesh_w, mesh_h, io_grid, cu_grid, mmu_grid, pmu_grid, tracer.clone(),
);

let instrs = instructions(); // Vec<(&str, bool, ReconfigurableAnyConfig)>
let dag = build_dag_manifest(&instrs);
for (name, ready, cfg) in instrs {
    fabric.dispatch(cfg, ready);
}
fabric.start();

// ... run the simulation, calling write_log("my_trace.json", &dag, &tracer)
// periodically (e.g. once per checkpoint) so a manual kill still leaves a
// usable log ...
```

`Fabric::build`/`Fabric::build_with_grids` are unchanged and remain
zero-cost (no tracer attached) for any example that doesn't opt in.
