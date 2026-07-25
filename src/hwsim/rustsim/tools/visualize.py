#!/usr/bin/env python3
"""Usage: python3 visualize.py <trace.json> [-o output.html]

Renders the `{dag, trace}` JSON produced by `elasticy::trace::write_log`
(see `elasticy/examples/packed_configs.rs`) as an HTML page: a dagre.js DAG of
every placed config, overlaid with the interconnect delivery trace (every
packet `elasticy::interconnect::Mesh` delivered to its destination node,
cycle-stamped -- all body kinds: Data/Inner/Request/Response/ConfigFragment/
Divider).

This is a trimmed port of `../elasticy-integrated/elasticy/visualize_interconnect.py`:
Rust already holds every config as a live, strongly-typed struct and emits it
as structured JSON directly, so none of that script's BSV-text/trace-regex
parsing is needed here -- this script starts from `json.load` and reuses the
(input-format-agnostic) dagre.js/tooltip/highlight HTML front end almost
as-is, plus the shape-reconstruction-from-stop-tokens and per-pid summary
logic (which operate on plain ints, not BSV text).
"""

import json

# ═══════════════════════════════════════════════════════════════════════════
# Node/edge graph, built directly from the JSON `dag.nodes` list -- no parsing.
# ═══════════════════════════════════════════════════════════════════════════

SCHED_COORD = "0,0"


def coord_key(loc):
    if loc is None:
        return None
    return f'{loc["x"]},{loc["y"]}'


def build_graph(dag):
    node_map = {}   # coord_key -> node dict (rendering shape)
    sid_to_coord = {}  # "sid_ct" -> coord_key, for resolving `targets`

    for n in dag["nodes"]:
        key = coord_key(n["coord"])
        if key is None:
            continue
        node_map[key] = {
            "id": key, "name": n["name"], "sid": n["sid"], "ct": n["ct"],
            "coord": n["coord"], "order_index": n["order_index"], "ready": n["ready"],
            "config": n["config"], "targets": n["targets"],
        }
        sid_to_coord[f'{n["sid"]}_{n["ct"]}'] = key

    edges = []
    for n in dag["nodes"]:
        src = coord_key(n["coord"])
        if src is None:
            continue
        for out_pid, target in n["targets"]:
            dst_key = f'{target["sid"]["id"]}_{target["sid"]["compute_type"]}'
            dst = sid_to_coord.get(dst_key)
            if dst is None:
                continue  # target not one of this program's placed configs
            edges.append({"src": src, "dst": dst, "out_pid": out_pid, "dst_pid": target["pid"]})

    return node_map, edges

# ═══════════════════════════════════════════════════════════════════════════
# Shape reconstruction (tensor shape from a run of stop tokens) -- generic
# over any (stop_token, end_token) sequence, not BSV-specific.
# ═══════════════════════════════════════════════════════════════════════════


def reconstruct_shape(stop_tokens):
    if not stop_tokens:
        return [], 0, 0
    mx = max(stop_tokens)
    if mx == 0:
        return [], 0, len(stop_tokens)
    dims = [0] * (mx + 1)
    shape = [None] * mx
    for st in stop_tokens:
        dims[0] += 1
        if st > 0:
            for lv in range(st):
                if shape[lv] is None:
                    shape[lv] = dims[lv]
                dims[lv + 1] += 1
                dims[lv] = 0
    return list(reversed(shape)), dims[mx], dims[0]

# ═══════════════════════════════════════════════════════════════════════════
# Trace summarization: per node, per pid (for Data/Inner), plus control-plane
# counts + a recent-events log (for Request/Response/ConfigFragment/Divider,
# and as a fallback view of Data/Inner too) -- this is the axis that can show
# a `ready=false` stream's configuration/resolution handshake stalling, which
# the sibling BSV visualizer's trace format never captured.
# ═══════════════════════════════════════════════════════════════════════════


def describe_data(d):
    if d is None:
        return "?"
    (kind, val), = d.items()
    if kind == "Tile":
        return f'Tile{val["vals"]}'
    if kind == "Ref":
        return f'Ref{tuple(val)}'
    if kind == "Scalar":
        return f'Scalar({val})'
    if kind == "EndToken":
        return "EndToken"
    if kind == "Mask128":
        return f'Mask128({val:#x})'
    return f'{kind}({val})'


def describe_event(ev):
    c = ev["cycle"]
    body = ev["msg"]["body"]
    if body == "Divider":
        return f'[c{c}] Divider'
    (kind, val), = body.items()
    if kind in ("Data", "Inner"):
        data, st, end, t_st = val
        return f'[c{c}] {kind.lower()} pid={ev["msg"]["id"]["pid"]}: {describe_data(data)} st={st} end={end} t_st={t_st}'
    if kind == "ConfigFragment":
        return f'[c{c}] ConfigFragment {val["idx"]}/{val["total"]}'
    if kind == "Request":
        r = val["requester"]
        return f'[c{c}] Request from ({r["x"]},{r["y"]}) req_pid={val["requester_pid"]}'
    if kind == "Response":
        loc = val["loc"]
        return f'[c{c}] Response -> ({loc["x"]},{loc["y"]}) req_pid={val["requester_pid"]}'
    return f'[c{c}] {kind}'


def summarize(node_map, trace):
    by_node = {}
    for ev in trace:
        by_node.setdefault(coord_key(ev["to"]), []).append(ev)

    summary = {}
    for key in list(node_map.keys()) + ([SCHED_COORD] if any(coord_key(e["to"]) == SCHED_COORD for e in trace) else []):
        events = by_node.get(key, [])
        control = {"Request": 0, "Response": 0, "ConfigFragment": 0, "Divider": 0}
        by_pid = {}
        for ev in events:
            body = ev["msg"]["body"]
            kind = "Divider" if body == "Divider" else next(iter(body))
            if kind in ("Data", "Inner"):
                pid = ev["msg"]["id"]["pid"]
                data, st, end, _t_st = body[kind]
                by_pid.setdefault(pid, []).append((st, end))
            else:
                control[kind] = control.get(kind, 0) + 1

        pids = {}
        for pid, recs in sorted(by_pid.items()):
            sts = [r[0] for r in recs]
            shape, n_complete, pending = reconstruct_shape(sts)
            n_data = sum(1 for r in recs if r[1] == 0)
            n_end = sum(1 for r in recs if r[1] != 0)
            shape_s = f'[{n_complete},{"x".join(str(s) for s in shape)}]' if shape else f'{len(recs)}?'
            pids[str(pid)] = {"shape_s": shape_s, "n_complete": n_complete, "pending": pending,
                               "n_data": n_data, "n_end": n_end, "total": len(recs)}

        has_pending = any(p["pending"] > 0 for p in pids.values())
        terminated = bool(pids) and not has_pending and all(p["n_end"] > 0 for p in pids.values())
        total = len(events)
        if has_pending:
            status = "pending"
        elif terminated:
            status = "terminated"
        elif pids:
            status = "active"
        elif total > 0:
            status = "configuring"  # control-plane traffic only, no data yet
        else:
            status = "idle"

        recent = [describe_event(ev) for ev in events[-20:]]
        summary[key] = {"pids": pids, "control": control, "total": total,
                         "status": status, "recent": recent}
    return summary

# ═══════════════════════════════════════════════════════════════════════════
# Emit data + HTML shell with dagre.js layout
# ═══════════════════════════════════════════════════════════════════════════


def cfg_summary(config):
    """One-line-per-slot summary of a node's full config dump, for the node
    body (`ops`) -- the tag name of every populated slot."""
    if not isinstance(config, dict):
        return ""
    (_variant, fields), = config.items()
    ops = []
    for key, val in fields.items():
        if key in ("id", "targets", "placement", "order_index"):
            continue
        if val is None:
            continue
        if isinstance(val, dict) and len(val) == 1:
            (tag, _inner), = val.items()
            ops.append(tag)
    return " | ".join(ops)


def generate_html(node_map, edges, summary):
    nodes_json = []
    for key, n in node_map.items():
        s = summary.get(key, {"pids": {}, "control": {}, "total": 0, "status": "idle", "recent": []})
        pid_lines = []
        for pid_s in sorted(s["pids"].keys(), key=int):
            p = s["pids"][pid_s]
            icon = "pending" if p["pending"] > 0 else ("done" if p["n_end"] > 0 else "...")
            pid_lines.append(f'p{pid_s}: {p["shape_s"]} {icon}  data:{p["n_data"]} end:{p["n_end"]}')
        ctrl = s["control"]
        ctrl_line = " ".join(f'{k}:{v}' for k, v in ctrl.items() if v) if any(ctrl.values()) else ""
        coord_s = f'({n["coord"]["x"]},{n["coord"]["y"]})' if n["coord"] else ""
        nodes_json.append({
            "id": key, "name": n["name"], "sid": n["sid"], "ct": n["ct"],
            "coord": coord_s, "order_index": n["order_index"], "ready": n["ready"],
            "ops": cfg_summary(n["config"]), "status": s["status"], "total": s["total"],
            "pid_lines": pid_lines, "control_line": ctrl_line, "recent": s["recent"],
            "config": n["config"],
            "targets": [f'p{pid}->{t["sid"]["compute_type"]} s{t["sid"]["id"]}.p{t["pid"]}' for pid, t in n["targets"]],
        })

    if SCHED_COORD in summary and SCHED_COORD not in node_map:
        s = summary[SCHED_COORD]
        nodes_json.append({
            "id": SCHED_COORD, "name": "Scheduler control", "sid": 0, "ct": "Scheduler",
            "coord": "(0,0)", "order_index": 0, "ready": True, "ops": "",
            "status": s["status"], "total": s["total"], "pid_lines": [],
            "control_line": " ".join(f'{k}:{v}' for k, v in s["control"].items() if v),
            "recent": s["recent"], "config": None, "targets": [],
        })

    edges_json = [{"src": e["src"], "dst": e["dst"], "out_pid": e["out_pid"], "dst_pid": e["dst_pid"],
                    "flits": summary.get(e["dst"], {}).get("total", 0)} for e in edges]

    return HTML_TEMPLATE.replace("/*__NODES__*/", json.dumps(nodes_json, indent=2)) \
                        .replace("/*__EDGES__*/", json.dumps(edges_json, indent=2))


HTML_TEMPLATE = r"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Elasticy Interconnect Trace</title>
<script src="https://cdn.jsdelivr.net/npm/dagre@0.8.5/dist/dagre.min.js"></script>
<style>
* { box-sizing: border-box; }
body { margin:0; font-family: 'SF Mono','Menlo','Consolas', monospace; background:#0e0e1f; color:#e0e0e0; }
.header { padding:16px 24px 8px; }
.header h2 { margin:0 0 6px; font-size:20px; color:#fff; }
.subtitle { color:#888; font-size:12px; line-height:1.6; margin-bottom:8px; }
.legend { display:flex; gap:16px; font-size:12px; flex-wrap:wrap; margin-bottom:12px; }
.legend span { display:inline-flex; align-items:center; gap:5px; }
.legend .sw { width:14px; height:14px; border-radius:3px; border:1px solid #555; }
.graph-wrap { overflow:auto; border:1px solid #333; border-radius:8px; margin:0 24px 24px;
              background:#0a0a18; }
svg { display:block; }
.tooltip { position:fixed; padding:10px 14px; background:#1e1e2e; color:#e0e0e0; font-size:11px;
           border-radius:6px; pointer-events:none; display:none; z-index:100; white-space:pre-line;
           max-width:480px; max-height:70vh; overflow:hidden; line-height:1.5; box-shadow:0 4px 16px rgba(0,0,0,.5);
           border:1px solid #333; }
.node-g { cursor:pointer; }
.node-g:hover rect.node-bg { stroke-width:2.5; filter:brightness(1.2); }
.edge-highlight { stroke:#ffc107 !important; stroke-width:2.5 !important; opacity:1 !important; }
.node-dim rect.node-bg { opacity:0.15; }
.node-dim text { opacity:0.15; }
.edge-dim { opacity:0.04 !important; }

h3 { font-size:16px; color:#ccc; margin:0 24px 12px; }
.cards { display:grid; grid-template-columns:repeat(auto-fill,minmax(780px,1fr)); gap:12px;
         padding:0 24px 32px; }
.card { background:#16213e; border-radius:8px; padding:12px 14px; border-left:4px solid #888; }
.card.st-pending { box-shadow:0 0 0 1px rgba(255,193,7,.4); }
.card.st-idle { opacity:.45; }
.card.st-terminated { box-shadow:0 0 0 1px rgba(82,183,136,.3); }
.card.st-configuring { box-shadow:0 0 0 1px rgba(126,200,227,.3); }
.card-hdr { display:flex; align-items:center; gap:10px; margin-bottom:4px; flex-wrap:wrap; }
.ct-badge { color:#fff; font-weight:700; font-size:11px; padding:2px 8px; border-radius:4px; }
.sid-lbl { font-weight:700; font-size:15px; }
.coord-lbl { color:#888; font-size:12px; }
.ops-lbl { color:#aaa; font-size:11px; font-style:italic; }
.flit-cnt { margin-left:auto; color:#888; font-size:12px; }
.tgt-row { color:#777; font-size:11px; margin-bottom:8px; }
.recent { font-size:10.5px; color:#9ad; white-space:pre-wrap; margin:4px 0; max-height:160px; overflow:auto; }
.no-trace { color:#555; font-style:italic; text-align:center; }
</style></head><body>
<div class="header">
<h2>Elasticy Interconnect Trace</h2>
<p class="subtitle">
  DAG from the program's own config list &middot; interconnect delivery trace overlaid &middot; layout by dagre.js
</p>
<div class="legend">
  <span><span class="sw" style="background:#9b59b6"></span>IO</span>
  <span><span class="sw" style="background:#d9534f"></span>PMU</span>
  <span><span class="sw" style="background:#4a90d9"></span>MMU</span>
  <span><span class="sw" style="background:#5cb85c"></span>CU</span>
  <span><span class="sw" style="background:#f0ad4e"></span>Scheduler</span>
  <span style="margin-left:16px"><span class="sw" style="background:#ffc107;border-color:#ffc107"></span>Pending</span>
  <span><span class="sw" style="background:#52b788;border-color:#52b788"></span>Terminated</span>
  <span><span class="sw" style="background:#7ec8e3;border-color:#7ec8e3"></span>Active</span>
  <span><span class="sw" style="background:#b39ddb;border-color:#b39ddb"></span>Configuring (control traffic only)</span>
  <span><span class="sw" style="background:#333;border-color:#555"></span>Idle</span>
</div>
</div>
<div id="tooltip" class="tooltip"></div>
<div class="graph-wrap"><svg id="dag-svg"></svg></div>
<h3>Node Detail</h3>
<div id="cards" class="cards"></div>

<script>
const NS = 'http://www.w3.org/2000/svg';
const ctColors = { IO:'#9b59b6', PMU:'#d9534f', MMU:'#4a90d9', CU:'#5cb85c', MU:'#5cb85c', Scheduler:'#f0ad4e' };
const statusColors = {
  pending: {stroke:'#ffc107', bg:'#2a2200'},
  terminated: {stroke:'#52b788', bg:'#152218'},
  active: {stroke:'#7ec8e3', bg:'#162236'},
  configuring: {stroke:'#b39ddb', bg:'#20182e'},
  idle: {stroke:'#333', bg:'#1a1a30'},
};

const nodes = /*__NODES__*/;
const edges = /*__EDGES__*/;

const nodeById = {};
nodes.forEach(n => nodeById[n.id] = n);

// ====== Dagre layout ======
const g = new dagre.graphlib.Graph();
g.setGraph({ rankdir:'TB', nodesep:22, ranksep:55, marginx:30, marginy:30 });
g.setDefaultEdgeLabel(() => ({}));

nodes.forEach(n => {
  const nPids = n.pid_lines.length + (n.control_line ? 1 : 0);
  const w = Math.max(180, 14 + Math.max(n.ops.length, (n.ct + ' s' + n.sid).length) * 7.5);
  const h = 52 + Math.max(0, nPids - 1) * 13;
  g.setNode(n.id, { width: w, height: h, ...n });
});
edges.forEach(e => {
  if (e.src !== e.dst) {
    g.setEdge(e.src, e.dst, { ...e });
  }
});
dagre.layout(g);

const svg = document.getElementById('dag-svg');
const graph = g.graph();
svg.setAttribute('width', graph.width + 60);
svg.setAttribute('height', graph.height + 60);
svg.setAttribute('viewBox', `0 0 ${graph.width+60} ${graph.height+60}`);

svg.innerHTML = `<defs>
  <marker id="arr" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5"
          orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#6a8"/></marker>
  <marker id="arr-active" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5"
          orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#7ec8e3"/></marker>
  <filter id="glow-pend" x="-30%" y="-30%" width="160%" height="160%">
    <feGaussianBlur stdDeviation="5" result="b"/>
    <feFlood flood-color="#ffc107" flood-opacity="0.25"/>
    <feComposite in2="b" operator="in"/>
    <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
  </filter>
</defs>`;

// Edges
g.edges().forEach(e => {
  const ed = g.edge(e);
  const pts = ed.points;
  const d = pts.map((p,j) => (j===0?'M':'L')+p.x.toFixed(1)+','+p.y.toFixed(1)).join(' ');
  const hasFlits = ed.flits > 0;
  const path = document.createElementNS(NS, 'path');
  path.setAttribute('d', d);
  path.setAttribute('fill', 'none');
  path.setAttribute('stroke', hasFlits ? '#4a7a6a' : '#2a2a3a');
  path.setAttribute('stroke-width', hasFlits ? Math.min(3, 1 + Math.log1p(ed.flits)/3).toFixed(1) : '0.8');
  path.setAttribute('opacity', hasFlits ? '0.6' : '0.2');
  path.setAttribute('marker-end', hasFlits ? 'url(#arr-active)' : 'url(#arr)');
  path.classList.add('dag-edge');
  path.dataset.src = e.v;
  path.dataset.dst = e.w;
  svg.appendChild(path);

  const mp = pts[Math.floor(pts.length/2)];
  const lbl = document.createElementNS(NS, 'text');
  lbl.setAttribute('x', mp.x + 6);
  lbl.setAttribute('y', mp.y - 4);
  lbl.setAttribute('font-size', '8');
  lbl.setAttribute('fill', hasFlits ? '#5a8a7a' : '#2a2a4a');
  lbl.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
  lbl.setAttribute('pointer-events', 'none');
  let lt = `p${ed.out_pid}->p${ed.dst_pid}`;
  if (ed.flits) lt += ` [${ed.flits}]`;
  lbl.textContent = lt;
  lbl.classList.add('dag-edge-lbl');
  lbl.dataset.src = e.v;
  lbl.dataset.dst = e.w;
  svg.appendChild(lbl);
});

// Nodes
g.nodes().forEach(id => {
  const n = g.node(id);
  const x = n.x - n.width/2, y = n.y - n.height/2;
  const color = ctColors[n.ct] || '#888';
  const sc = statusColors[n.status] || statusColors.idle;

  const grp = document.createElementNS(NS, 'g');
  grp.classList.add('node-g');
  grp.dataset.id = n.id;

  const rect = document.createElementNS(NS, 'rect');
  rect.classList.add('node-bg');
  rect.setAttribute('x', x); rect.setAttribute('y', y);
  rect.setAttribute('width', n.width); rect.setAttribute('height', n.height);
  rect.setAttribute('rx', '8'); rect.setAttribute('fill', sc.bg);
  rect.setAttribute('stroke', sc.stroke); rect.setAttribute('stroke-width', '1.5');
  if (n.status === 'pending') rect.setAttribute('filter', 'url(#glow-pend)');
  grp.appendChild(rect);

  const bar = document.createElementNS(NS, 'rect');
  bar.setAttribute('x', x); bar.setAttribute('y', y);
  bar.setAttribute('width', '5'); bar.setAttribute('height', n.height);
  bar.setAttribute('rx', '3'); bar.setAttribute('fill', color);
  grp.appendChild(bar);

  const title = document.createElementNS(NS, 'text');
  title.setAttribute('x', x + 12); title.setAttribute('y', y + 16);
  title.setAttribute('font-size', '12'); title.setAttribute('font-weight', '700');
  title.setAttribute('fill', color); title.setAttribute('pointer-events', 'none');
  title.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
  title.textContent = `${n.ct} s${n.sid}` + (n.order_index ? ` [o${n.order_index}]` : '') + (n.ready === false ? ' (lazy)' : '');
  grp.appendChild(title);

  const sub = document.createElementNS(NS, 'text');
  sub.setAttribute('x', x + 12); sub.setAttribute('y', y + 28);
  sub.setAttribute('font-size', '9'); sub.setAttribute('fill', '#888');
  sub.setAttribute('pointer-events', 'none');
  sub.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
  sub.textContent = n.ops || n.name || '-';
  grp.appendChild(sub);

  const lines = n.pid_lines.concat(n.control_line ? [n.control_line] : []);
  lines.forEach((line, i) => {
    const t = document.createElementNS(NS, 'text');
    t.setAttribute('x', x + 12); t.setAttribute('y', y + 42 + i * 13);
    t.setAttribute('font-size', '9');
    t.setAttribute('fill', line.includes('pending') ? '#ffc107' : (line.includes('done') ? '#7ec8e3' : '#9ad'));
    t.setAttribute('pointer-events', 'none');
    t.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
    t.textContent = line;
    grp.appendChild(t);
  });
  if (!lines.length) {
    const t = document.createElementNS(NS, 'text');
    t.setAttribute('x', x + 12); t.setAttribute('y', y + 42);
    t.setAttribute('font-size', '9'); t.setAttribute('fill', '#444');
    t.setAttribute('font-style', 'italic'); t.setAttribute('pointer-events', 'none');
    t.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
    t.textContent = 'no trace';
    grp.appendChild(t);
  }

  const dot = document.createElementNS(NS, 'circle');
  dot.setAttribute('cx', x + n.width - 10); dot.setAttribute('cy', y + 12);
  dot.setAttribute('r', '4'); dot.setAttribute('fill', sc.stroke);
  grp.appendChild(dot);

  if (n.total > 0) {
    const fc = document.createElementNS(NS, 'text');
    fc.setAttribute('x', x + n.width - 20); fc.setAttribute('y', y + 15);
    fc.setAttribute('font-size', '8'); fc.setAttribute('fill', '#666');
    fc.setAttribute('text-anchor', 'end'); fc.setAttribute('pointer-events', 'none');
    fc.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
    fc.textContent = n.total + 'p';
    grp.appendChild(fc);
  }

  svg.appendChild(grp);
});

// ====== Tooltip + hover highlight ======
const tip = document.getElementById('tooltip');
const allEdges = document.querySelectorAll('.dag-edge');
const allEdgeLbls = document.querySelectorAll('.dag-edge-lbl');
const allNodes = document.querySelectorAll('.node-g');

function highlight(nodeId) {
  const connected = new Set([nodeId]);
  edges.forEach(e => { if (e.src === nodeId || e.dst === nodeId) { connected.add(e.src); connected.add(e.dst); }});
  allNodes.forEach(el => el.classList.toggle('node-dim', !connected.has(el.dataset.id)));
  allEdges.forEach(el => {
    const match = el.dataset.src === nodeId || el.dataset.dst === nodeId;
    el.classList.toggle('edge-dim', !match);
    el.classList.toggle('edge-highlight', match);
  });
  allEdgeLbls.forEach(el => {
    el.style.display = (el.dataset.src === nodeId || el.dataset.dst === nodeId) ? '' : 'none';
  });
}
function unhighlight() {
  allNodes.forEach(el => el.classList.remove('node-dim'));
  allEdges.forEach(el => { el.classList.remove('edge-dim'); el.classList.remove('edge-highlight'); });
  allEdgeLbls.forEach(el => el.style.display = '');
}

allNodes.forEach(el => {
  el.addEventListener('mouseenter', ev => {
    const n = nodeById[el.dataset.id];
    if (!n) return;
    let html = `${n.ct} s${n.sid}  ${n.coord}  ${n.ops}\n`;
    html += `Status: ${n.status}  |  ${n.total} packets delivered\n`;
    if (n.pid_lines.length) html += '\n' + n.pid_lines.join('\n');
    if (n.control_line) html += '\n' + n.control_line;
    if (n.targets.length) html += '\n\nTargets: ' + n.targets.join(' | ');
    if (n.recent && n.recent.length) html += '\n\nRecent deliveries:\n' + n.recent.join('\n');
    tip.textContent = html;
    tip.style.display = 'block';
    highlight(el.dataset.id);
  });
  el.addEventListener('mousemove', ev => {
    tip.style.left = (ev.clientX + 14) + 'px';
    tip.style.top = (ev.clientY + 14) + 'px';
  });
  el.addEventListener('mouseleave', () => { tip.style.display = 'none'; unhighlight(); });
});

// ====== Detail cards ======
const cardsDiv = document.getElementById('cards');

function fmtCfgVal(v) {
  if (v === null) return 'null';
  if (Array.isArray(v)) return '[' + v.map(fmtCfgVal).join(', ') + ']';
  if (typeof v === 'object') return '{' + Object.entries(v).map(([k, x]) => k + ': ' + fmtCfgVal(x)).join(', ') + '}';
  return String(v);
}
function cfgHtml(n) {
  if (!n.config) return '';
  const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;');
  return `<div class="ops-lbl" style="margin:4px 0">${esc(fmtCfgVal(n.config))}</div>`;
}

nodes.forEach(n => {
  const color = ctColors[n.ct] || '#888';

  let pidHtml = '';
  const lines = n.pid_lines.concat(n.control_line ? [n.control_line] : []);
  if (lines.length) {
    pidHtml = lines.map(l => `<tr><td colspan="8" style="font-size:12px;color:#bbb;padding:3px 8px"><code>${l.replace(/</g,'&lt;')}</code></td></tr>`).join('');
  } else {
    pidHtml = '<tr><td colspan="8" class="no-trace">No trace data</td></tr>';
  }
  const recentHtml = (n.recent && n.recent.length)
    ? `<div class="recent">${n.recent.map(l => l.replace(/</g,'&lt;')).join('\n')}</div>` : '';

  const card = document.createElement('div');
  card.className = `card st-${n.status}`;
  card.style.borderLeftColor = color;
  card.innerHTML = `
    <div class="card-hdr">
      <span class="ct-badge" style="background:${color}">${n.ct}</span>
      <span class="sid-lbl">sid ${n.sid}</span>
      <span class="coord-lbl">${n.coord}</span>
      <span class="coord-lbl" style="color:#b0a0ff">order: ${n.order_index}${n.ready === false ? ' (lazy)' : ''}</span>
      <span class="ops-lbl">${n.ops}</span>
      <span class="flit-cnt">${n.total} packets</span>
    </div>
    <div class="tgt-row">-&gt; ${n.targets.length ? n.targets.join(' | ') : '(sink)'}</div>
    <table><tbody>${pidHtml}</tbody></table>
    ${recentHtml}
    ${cfgHtml(n)}
  `;
  cardsDiv.appendChild(card);
});
</script>
</body></html>"""

# ═══════════════════════════════════════════════════════════════════════════
# Main
# ═══════════════════════════════════════════════════════════════════════════


def main():
    import argparse
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("trace_json", help="{dag, trace} JSON written by elasticy::trace::write_log")
    p.add_argument("-o", "--output", default="trace_viz.html")
    args = p.parse_args()

    with open(args.trace_json) as f:
        log = json.load(f)

    node_map, edges = build_graph(log["dag"])
    print(f'{len(node_map)} nodes, {len(edges)} edges')

    trace = log["trace"]
    print(f'{len(trace)} trace events')

    summary = summarize(node_map, trace)
    counts = {}
    for s in summary.values():
        counts[s["status"]] = counts.get(s["status"], 0) + 1
    print("  " + ", ".join(f'{k}: {v}' for k, v in counts.items()))

    html = generate_html(node_map, edges, summary)
    with open(args.output, "w") as f:
        f.write(html)
    print(f"Written to {args.output}")


if __name__ == "__main__":
    main()
