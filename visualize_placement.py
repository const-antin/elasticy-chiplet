#!/usr/bin/env python3
"""Usage: python3 visualize_placement.py <PackedConfigs.bsv> [-o output.html]

Parses a PackedConfigs.bsv file and generates an interactive HTML visualization
showing physical grid placement of compute units and the wiring between them,
with Manhattan distance annotations on each connection.
"""

import re, sys, json
from collections import defaultdict

# ═══════════════════════════════════════════════════════════════════════════
# BSV Config Parsing
# ═══════════════════════════════════════════════════════════════════════════

CONFIG_BLOCK_RE = re.compile(
    r"(Reconfigurable\w+Config)\s+config_\d+\s*=\s*\1\s*\{(.*?)\};", re.DOTALL)
ID_RE = re.compile(r"id:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\}")
PLACEMENT_RE = re.compile(
    r"placement:\s*tagged\s+Valid\s+Location\s*\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)\s*\}")
OPERATOR_RE = re.compile(r"tagged\s+Valid\s+\(tagged\s+(Tag_\w+)\s")
TARGET_RE = re.compile(
    r"tagged\s+Valid\s+(?:TargetLoc\s*\{\s*gpid:\s*)?GlobalPortID\s*\{\s*"
    r"sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\},\s*"
    r"pid:\s*(\d+)\s*\}")
SELF_LOOP_RE = re.compile(r"repeat_cfg:\s*RepeatConfig\s*\{\s*count:\s*(\d+)")

CT_SHORT = {
    "ComputeType_MMU": "MMU", "ComputeType_PMU": "PMU",
    "ComputeType_CU": "CU", "ComputeType_SU": "SU", "ComputeType_IO": "IO",
}
OP_SHORT = {
    "Tag_Bufferize": "Buf", "Tag_BinaryMap": "BinMap", "Tag_UnaryMap": "UMap",
    "Tag_Accum": "Acc", "Tag_AccumBigTile": "AccBig",
    "Tag_Broadcast": "Bcast", "Tag_RepeatStatic": "RepS",
    "Tag_RepeatRef": "RepRef", "Tag_AR_Linear": "AR", "Tag_AR_Dynamic": "AR_D",
    "Tag_AW_Linear": "AW", "Tag_Printer": "Print",
    "Tag_GemmNode": "Gemm", "Tag_Flatten": "Flat",
}


def parse_config(path):
    """Returns list of unit dicts and list of edge dicts."""
    with open(path) as f:
        text = f.read()

    units = []
    uid_to_pos = {}

    for m in CONFIG_BLOCK_RE.finditer(text):
        body = m.group(2)
        id_m = ID_RE.search(body)
        if not id_m:
            continue
        sid, ct = int(id_m.group(1)), id_m.group(2)
        ct_short = CT_SHORT.get(ct, ct)
        uid = f"{ct_short}:{sid}"

        plc_m = PLACEMENT_RE.search(body)
        if not plc_m:
            continue
        x, y = int(plc_m.group(1)), int(plc_m.group(2))

        ops_raw = OPERATOR_RE.findall(body)
        seen, ops = set(), []
        for o in ops_raw:
            if o not in seen:
                seen.add(o)
                ops.append(OP_SHORT.get(o, o.replace("Tag_", "")))

        targets_raw = TARGET_RE.findall(body)
        targets = []
        for t_sid, t_ct, t_pid in targets_raw:
            t_ct_short = CT_SHORT.get(t_ct, t_ct)
            targets.append({
                "uid": f"{t_ct_short}:{t_sid}",
                "pid": int(t_pid),
            })

        slr_m = SELF_LOOP_RE.search(body)
        has_self_loop = slr_m and int(slr_m.group(1)) > 0
        already_has_self_target = any(t["uid"] == uid for t in targets)
        if has_self_loop and not already_has_self_target:
            targets.append({"uid": uid, "pid": -1})

        unit = {"uid": uid, "ct": ct_short, "sid": sid, "x": x, "y": y,
                "ops": ops, "targets": targets}
        units.append(unit)
        uid_to_pos[uid] = (x, y)

    edges = []
    seen_edges = set()
    for u in units:
        src = u["uid"]
        sx, sy = u["x"], u["y"]
        for t in u["targets"]:
            dst = t["uid"]
            if dst in uid_to_pos:
                dx, dy = uid_to_pos[dst]
                manhattan = abs(dx - sx) + abs(dy - sy)
                edge_key = (src, dst)
                if edge_key not in seen_edges:
                    seen_edges.add(edge_key)
                    edges.append({
                        "src": src, "dst": dst,
                        "sx": sx, "sy": sy, "dx": dx, "dy": dy,
                        "manhattan": manhattan,
                    })

    return units, edges


def generate_html(units, edges):
    return HTML_TEMPLATE \
        .replace("/*__UNITS__*/", json.dumps(units)) \
        .replace("/*__EDGES__*/", json.dumps(edges))


HTML_TEMPLATE = r"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Placement &amp; Wiring Visualization</title>
<style>
* { box-sizing: border-box; margin: 0; padding: 0; }
body { font-family: 'SF Mono','Menlo','Consolas', monospace; background: #0e0e1f; color: #e0e0e0; }
.header { padding: 16px 24px 8px; }
.header h2 { font-size: 20px; color: #fff; margin-bottom: 4px; }
.subtitle { color: #888; font-size: 12px; line-height: 1.6; }
.controls { padding: 8px 24px 12px; display: flex; align-items: center; gap: 16px; flex-wrap: wrap; }
.controls label { color: #aaa; font-size: 12px; cursor: pointer; }
.controls input[type="checkbox"] { margin-right: 4px; }
.controls select { background: #1a1a30; color: #e0e0e0; border: 1px solid #333;
  border-radius: 4px; padding: 4px 8px; font-family: inherit; font-size: 12px; }
.cu-legend { display: flex; gap: 14px; font-size: 11px; flex-wrap: wrap; padding: 0 24px 12px; }
.cu-legend span { display: inline-flex; align-items: center; gap: 4px; }
.cu-legend .sw { width: 12px; height: 12px; border-radius: 2px; }
.grid-wrap { overflow: auto; border: 1px solid #333; border-radius: 8px; margin: 0 24px 16px;
  background: #0a0a18; padding: 20px; }
svg { display: block; }
.tooltip { position: fixed; padding: 8px 12px; background: #1e1e2e; color: #e0e0e0; font-size: 11px;
  border-radius: 6px; pointer-events: none; display: none; z-index: 100; white-space: pre;
  max-width: 500px; line-height: 1.5; box-shadow: 0 4px 16px rgba(0,0,0,.5); border: 1px solid #333; }
.summary-row { display: flex; gap: 24px; padding: 0 24px 16px; flex-wrap: wrap; }
.summary-card { background: #16213e; border-radius: 8px; padding: 10px 16px; border: 1px solid #333;
  min-width: 170px; }
.summary-card .label { color: #888; font-size: 11px; }
.summary-card .value { color: #fff; font-size: 20px; font-weight: 700; margin-top: 2px; }
.summary-card .sub { color: #666; font-size: 11px; }
.detail-panel { margin: 0 24px 24px; background: #16213e; border-radius: 8px; padding: 16px;
  border: 1px solid #333; min-height: 60px; }
.detail-panel h3 { margin: 0 0 8px; font-size: 14px; color: #ccc; }
.detail-panel .row { font-size: 12px; color: #aaa; line-height: 1.8; }
.detail-panel .val { color: #7ec8e3; font-weight: 600; }
.detail-panel .hot { color: #d9534f; }
.detail-panel .warn { color: #ffc107; }
.search-box { background: #1a1a30; color: #e0e0e0; border: 1px solid #333;
  border-radius: 4px; padding: 4px 8px; font-family: inherit; font-size: 12px; width: 180px; }
.search-box::placeholder { color: #555; }
</style></head><body>
<div class="header">
  <h2>Physical Placement &amp; Wiring</h2>
  <p class="subtitle">Arrows show dataflow direction. Parallel arrows between the same tiles are bundled &mdash;
    the &times;N badge shows how many flows share that physical path. Hover an arrow for details.</p>
</div>
<div class="cu-legend">
  <span><span class="sw" style="background:#9b59b6"></span>IO</span>
  <span><span class="sw" style="background:#d9534f"></span>PMU</span>
  <span><span class="sw" style="background:#4a90d9"></span>MMU</span>
  <span><span class="sw" style="background:#5cb85c"></span>CU</span>
  <span><span class="sw" style="background:#e67e22"></span>SU</span>
  <span style="margin-left: 12px; color: #555">Bundled arrows share a physical path | hover for flow info</span>
</div>
<div class="controls">
  <label><input type="checkbox" id="chk-labels" checked> Distance labels</label>
  <label><input type="checkbox" id="chk-empty"> Show empty tiles</label>
  <label>Color by: <select id="color-mode">
    <option value="flow">Flow (unique per edge)</option>
    <option value="distance">Distance (green→red)</option>
  </select></label>
  <label>Highlight type: <select id="filter-type">
    <option value="all">All</option>
    <option value="IO">IO</option>
    <option value="PMU">PMU</option>
    <option value="MMU">MMU</option>
    <option value="CU">CU</option>
    <option value="SU">SU</option>
  </select></label>
  <input type="text" class="search-box" id="search-box" placeholder="Search unit (e.g. PMU:4)">
</div>
<div class="summary-row" id="summary-row"></div>
<div id="tooltip" class="tooltip"></div>
<div class="grid-wrap"><svg id="grid-svg"></svg></div>
<div class="detail-panel" id="detail-panel">
  <h3>Click a unit for connection details</h3>
</div>

<script>
const NS = 'http://www.w3.org/2000/svg';
const units = /*__UNITS__*/;
const edges = /*__EDGES__*/;

const ctColors = { IO:'#9b59b6', PMU:'#d9534f', MMU:'#4a90d9', CU:'#5cb85c', SU:'#e67e22' };

const flowPalette = [
  '#7ec8e3','#ff6b6b','#ffd93d','#6bcb77','#c084fc',
  '#f97316','#06d6a0','#e879f9','#38bdf8','#fb923c',
  '#a3e635','#f472b6','#22d3ee','#facc15','#818cf8',
  '#34d399','#f87171','#a78bfa','#fbbf24','#2dd4bf',
];
edges.forEach((e, i) => { e._flowIdx = i; });

function directedTileKey(e) {
  return `${e.sx},${e.sy}|${e.dx},${e.dy}`;
}
function undirectedTileKey(e) {
  const a = `${e.sx},${e.sy}`, b = `${e.dx},${e.dy}`;
  return a <= b ? `${a}|${b}` : `${b}|${a}`;
}

let maxX = 0, maxY = 0;
units.forEach(u => { maxX = Math.max(maxX, u.x); maxY = Math.max(maxY, u.y); });
const W = maxX + 1, H = maxY + 1;

const posToCUs = {};
const uidToUnit = {};
units.forEach(u => {
  const k = `${u.x},${u.y}`;
  if (!posToCUs[k]) posToCUs[k] = [];
  posToCUs[k].push(u);
  uidToUnit[u.uid] = u;
});

const outEdges = {};
const inEdges = {};
edges.forEach(e => {
  if (!outEdges[e.src]) outEdges[e.src] = [];
  outEdges[e.src].push(e);
  if (!inEdges[e.dst]) inEdges[e.dst] = [];
  inEdges[e.dst].push(e);
});

const maxManhattan = edges.length > 0 ? Math.max(...edges.map(e => e.manhattan)) : 1;
const totalUnits = units.length;
const avgDist = edges.length > 0
  ? (edges.reduce((s, e) => s + e.manhattan, 0) / edges.length).toFixed(1) : 0;
const maxDist = edges.length > 0 ? maxManhattan : 0;
const occupiedTiles = Object.keys(posToCUs).length;
const totalTiles = W * H;

const CELL = 110, LANE = 50, PAD = 40;
const STEP = CELL + LANE;
const svgW = PAD * 2 + W * CELL + Math.max(0, W - 1) * LANE;
const svgH = PAD * 2 + H * CELL + Math.max(0, H - 1) * LANE;

const svg = document.getElementById('grid-svg');
svg.setAttribute('width', svgW);
svg.setAttribute('height', svgH);
svg.setAttribute('viewBox', `0 0 ${svgW} ${svgH}`);

const tip = document.getElementById('tooltip');
const detailPanel = document.getElementById('detail-panel');
const summaryRow = document.getElementById('summary-row');

function tileX(x) { return PAD + x * STEP; }
function tileY(y) { return PAD + y * STEP; }
function tileCX(x) { return tileX(x) + CELL / 2; }
function tileCY(y) { return tileY(y) + CELL / 2; }

function distColor(d) {
  if (maxManhattan <= 0) return '#2d6a4f';
  const frac = d / maxManhattan;
  if (frac < 0.33) return lerpColor('#2d6a4f', '#ffc107', frac / 0.33);
  return lerpColor('#ffc107', '#d9534f', (frac - 0.33) / 0.67);
}
function lerpColor(a, b, t) {
  t = Math.max(0, Math.min(1, t));
  const [ar,ag,ab] = [1,3,5].map(i => parseInt(a.slice(i,i+2),16));
  const [br,bg,bb] = [1,3,5].map(i => parseInt(b.slice(i,i+2),16));
  const mix = (x,y) => Math.round(x+(y-x)*t).toString(16).padStart(2,'0');
  return '#' + mix(ar,br) + mix(ag,bg) + mix(ab,bb);
}

let selectedUID = null;
let highlightedUIDs = new Set();

function render() {
  svg.innerHTML = '';
  const defs = document.createElementNS(NS, 'defs');
  const filterEl = document.createElementNS(NS, 'filter');
  filterEl.setAttribute('id', 'glow');
  filterEl.innerHTML = `<feGaussianBlur stdDeviation="3" result="blur"/>
    <feMerge><feMergeNode in="blur"/><feMergeNode in="SourceGraphic"/></feMerge>`;
  defs.appendChild(filterEl);
  svg.appendChild(defs);

  const _markerIds = {};
  function getMarker(color) {
    const key = color.replace('#', '');
    if (!_markerIds[key]) {
      const m = document.createElementNS(NS, 'marker');
      m.setAttribute('id', `ah-${key}`);
      m.setAttribute('markerWidth', '12');
      m.setAttribute('markerHeight', '10');
      m.setAttribute('refX', '10');
      m.setAttribute('refY', '5');
      m.setAttribute('orient', 'auto');
      m.setAttribute('markerUnits', 'userSpaceOnUse');
      const p = document.createElementNS(NS, 'polygon');
      p.setAttribute('points', '0 0, 12 5, 0 10');
      p.setAttribute('fill', color);
      m.appendChild(p);
      defs.appendChild(m);
      _markerIds[key] = `ah-${key}`;
    }
    return `url(#${_markerIds[key]})`;
  }

  const showLabels = document.getElementById('chk-labels').checked;
  const showEmpty = document.getElementById('chk-empty').checked;
  const filterType = document.getElementById('filter-type').value;
  const colorMode = document.getElementById('color-mode').value;
  const searchTerm = document.getElementById('search-box').value.trim().toUpperCase();

  highlightedUIDs.clear();
  let filtering = false;
  if (filterType !== 'all' || searchTerm) {
    filtering = true;
    units.forEach(u => {
      let match = true;
      if (filterType !== 'all' && u.ct !== filterType) match = false;
      if (searchTerm && !u.uid.toUpperCase().includes(searchTerm)
          && !u.ops.some(o => o.toUpperCase().includes(searchTerm))) match = false;
      if (match) highlightedUIDs.add(u.uid);
    });
  }

  const selectedRelated = new Set();
  if (selectedUID) {
    selectedRelated.add(selectedUID);
    (outEdges[selectedUID] || []).forEach(e => selectedRelated.add(e.dst));
    (inEdges[selectedUID] || []).forEach(e => selectedRelated.add(e.src));
  }

  // Draw empty tile backgrounds
  if (showEmpty) {
    for (let y = 0; y < H; y++) {
      for (let x = 0; x < W; x++) {
        const k = `${x},${y}`;
        if (posToCUs[k]) continue;
        const rect = document.createElementNS(NS, 'rect');
        rect.setAttribute('x', tileX(x)); rect.setAttribute('y', tileY(y));
        rect.setAttribute('width', CELL); rect.setAttribute('height', CELL);
        rect.setAttribute('rx', '6'); rect.setAttribute('fill', '#0a0a14');
        rect.setAttribute('stroke', '#1a1a28'); rect.setAttribute('stroke-width', '0.5');
        svg.appendChild(rect);
        const lbl = document.createElementNS(NS, 'text');
        lbl.setAttribute('x', tileX(x) + CELL/2); lbl.setAttribute('y', tileY(y) + CELL/2 + 3);
        lbl.setAttribute('text-anchor', 'middle'); lbl.setAttribute('font-size', '8');
        lbl.setAttribute('fill', '#222'); lbl.setAttribute('font-family', "'SF Mono','Menlo',monospace");
        lbl.textContent = `${x},${y}`;
        svg.appendChild(lbl);
      }
    }
  }

  // ── Bundle edges by undirected tile pair (for layout), directed (for counting) ──
  const layoutBundles = {};
  edges.forEach(e => {
    if (!uidToUnit[e.src] || !uidToUnit[e.dst]) return;
    const k = undirectedTileKey(e);
    if (!layoutBundles[k]) layoutBundles[k] = [];
    layoutBundles[k].push(e);
  });
  const directedBundles = {};
  edges.forEach(e => {
    if (!uidToUnit[e.src] || !uidToUnit[e.dst]) return;
    const k = directedTileKey(e);
    if (!directedBundles[k]) directedBundles[k] = [];
    directedBundles[k].push(e);
  });

  const SPREAD = 12;

  Object.values(layoutBundles).forEach(bundle => {
    const n = bundle.length;
    const e0 = bundle[0];
    const srcU0 = uidToUnit[e0.src], dstU0 = uidToUnit[e0.dst];
    const sameTile = (srcU0.x === dstU0.x && srcU0.y === dstU0.y);

    // Normalized axis for the bundle (consistent regardless of edge direction)
    const ka = `${e0.sx},${e0.sy}`, kb = `${e0.dx},${e0.dy}`;
    const norm = ka <= kb;
    const ax = norm ? e0.sx : e0.dx, ay = norm ? e0.sy : e0.dy;
    const bx = norm ? e0.dx : e0.sx, by = norm ? e0.dy : e0.sy;
    const cax = tileCX(ax), cay = tileCY(ay);
    const cbx = tileCX(bx), cby = tileCY(by);

    const adx = cbx - cax, ady = cby - cay;
    const alen = Math.sqrt(adx * adx + ady * ady) || 1;
    const px = -(ady / alen), py = (adx / alen);

    // Background pipe for multi-edge bundles
    if (n > 1 && !sameTile) {
      const pipeW = (n - 1) * SPREAD + 10;
      const pipe = document.createElementNS(NS, 'line');
      pipe.setAttribute('x1', cax); pipe.setAttribute('y1', cay);
      pipe.setAttribute('x2', cbx); pipe.setAttribute('y2', cby);
      pipe.setAttribute('stroke', '#fff');
      pipe.setAttribute('stroke-width', pipeW);
      pipe.setAttribute('opacity', '0.035');
      pipe.setAttribute('stroke-linecap', 'round');
      svg.appendChild(pipe);
    }

    // Draw individual arrows within the bundle
    bundle.forEach((e, i) => {
      const srcU = uidToUnit[e.src], dstU = uidToUnit[e.dst];
      let opacity = 0.8;
      if (filtering && !highlightedUIDs.has(e.src) && !highlightedUIDs.has(e.dst)) opacity = 0.08;
      if (selectedUID && !selectedRelated.has(e.src) && !selectedRelated.has(e.dst)) opacity = 0.06;

      const col = colorMode === 'flow'
        ? flowPalette[e._flowIdx % flowPalette.length]
        : distColor(e.manhattan);

      // Same-tile connections: draw a small arc loop
      if (sameTile) {
        const tx = tileX(srcU.x), ty = tileY(srcU.y);
        const arcR = 18 + i * 10;
        const sx = tx + CELL + 2, sy = ty + CELL / 2 - 12 - i * 3;
        const ex = tx + CELL + 2, ey = ty + CELL / 2 + 12 + i * 3;
        const path = document.createElementNS(NS, 'path');
        path.setAttribute('d', `M${sx},${sy} A${arcR},${arcR} 0 1 1 ${ex},${ey}`);
        path.setAttribute('fill', 'none');
        path.setAttribute('stroke', col);
        path.setAttribute('stroke-width', '2');
        path.setAttribute('opacity', opacity);
        path.setAttribute('marker-end', getMarker(col));
        svg.appendChild(path);
        if (showLabels && opacity > 0.1) {
          const lbl = document.createElementNS(NS, 'text');
          lbl.setAttribute('x', tx + CELL + arcR + 8);
          lbl.setAttribute('y', ty + CELL / 2 + 4);
          lbl.setAttribute('font-size', '8'); lbl.setAttribute('fill', col);
          lbl.setAttribute('text-anchor', 'start');
          lbl.setAttribute('pointer-events', 'none');
          lbl.setAttribute('font-family', "'SF Mono','Menlo',monospace");
          lbl.setAttribute('opacity', Math.min(opacity + 0.2, 1));
          lbl.textContent = `${e.src}\u2192${e.dst}`;
          svg.appendChild(lbl);
        }
        return;
      }

      const offset = (i - (n - 1) / 2) * SPREAD;
      const cx1 = tileCX(srcU.x) + px * offset;
      const cy1 = tileCY(srcU.y) + py * offset;
      const cx2 = tileCX(dstU.x) + px * offset;
      const cy2 = tileCY(dstU.y) + py * offset;

      // Shorten lines so arrows start/end at tile edges
      const edx = cx2 - cx1, edy = cy2 - cy1;
      const elen = Math.sqrt(edx * edx + edy * edy) || 1;
      const shrinkSrc = CELL / 2 - 2;
      const shrinkDst = CELL / 2 + 4;
      let x1, y1, x2, y2;
      if (elen > shrinkSrc + shrinkDst + 10) {
        x1 = cx1 + (edx / elen) * shrinkSrc;
        y1 = cy1 + (edy / elen) * shrinkSrc;
        x2 = cx2 - (edx / elen) * shrinkDst;
        y2 = cy2 - (edy / elen) * shrinkDst;
      } else {
        x1 = cx1; y1 = cy1; x2 = cx2; y2 = cy2;
      }

      // Wider invisible hit area for hover interaction
      const hit = document.createElementNS(NS, 'line');
      hit.setAttribute('x1', x1); hit.setAttribute('y1', y1);
      hit.setAttribute('x2', x2); hit.setAttribute('y2', y2);
      hit.setAttribute('stroke', 'transparent');
      hit.setAttribute('stroke-width', '14');
      hit.style.cursor = 'pointer';

      // Visible arrow line
      const line = document.createElementNS(NS, 'line');
      line.setAttribute('x1', x1); line.setAttribute('y1', y1);
      line.setAttribute('x2', x2); line.setAttribute('y2', y2);
      line.setAttribute('stroke', col);
      line.setAttribute('stroke-width', '2.5');
      line.setAttribute('opacity', opacity);
      line.setAttribute('marker-end', getMarker(col));

      svg.appendChild(line);
      svg.appendChild(hit);

      // Edge hover events
      const dirKey = directedTileKey(e);
      const sameDir = (directedBundles[dirKey] || []).length;

      hit.addEventListener('mouseenter', ev => {
        line.setAttribute('stroke-width', '4');
        line.setAttribute('opacity', Math.min(opacity + 0.3, 1));
        let info = `${e.src} \u2192 ${e.dst}   dist = ${e.manhattan} hops`;
        if (sameDir > 1) info += `\n${sameDir} flows in this direction share this path`;
        tip.textContent = info;
        tip.style.display = 'block';
      });
      hit.addEventListener('mousemove', ev => {
        tip.style.left = (ev.clientX + 14) + 'px';
        tip.style.top = (ev.clientY + 14) + 'px';
      });
      hit.addEventListener('mouseleave', () => {
        line.setAttribute('stroke-width', '2.5');
        line.setAttribute('opacity', opacity);
        tip.style.display = 'none';
      });

      // Distance label on the arrow
      if (showLabels && e.manhattan > 0 && opacity > 0.1) {
        const mx = (x1 + x2) / 2, my = (y1 + y2) / 2;
        const ldx = x2 - x1, ldy = y2 - y1;
        const llen = Math.sqrt(ldx * ldx + ldy * ldy) || 1;
        const perpLX = -(ldy / llen) * 10;
        const perpLY = (ldx / llen) * 10;
        const txt = document.createElementNS(NS, 'text');
        txt.setAttribute('x', mx + perpLX); txt.setAttribute('y', my + perpLY + 3);
        txt.setAttribute('font-size', '9'); txt.setAttribute('fill', col);
        txt.setAttribute('text-anchor', 'middle');
        txt.setAttribute('pointer-events', 'none');
        txt.setAttribute('font-family', "'SF Mono','Menlo',monospace");
        txt.setAttribute('opacity', Math.min(opacity + 0.2, 1));
        txt.textContent = e.manhattan;
        svg.appendChild(txt);
      }
    });

    // Per-direction bundle count badges
    if (!sameTile) {
      const dirGroups = {};
      bundle.forEach(e => {
        const dk = directedTileKey(e);
        if (!dirGroups[dk]) dirGroups[dk] = [];
        dirGroups[dk].push(e);
      });
      Object.values(dirGroups).forEach(grp => {
        if (grp.length < 2) return;
        let bOpacity = 0.7;
        const anyVisible = grp.some(e =>
          (!filtering || highlightedUIDs.has(e.src) || highlightedUIDs.has(e.dst)) &&
          (!selectedUID || selectedRelated.has(e.src) || selectedRelated.has(e.dst)));
        if (!anyVisible) bOpacity = 0.1;
        const g0 = grp[0];
        const gsx = tileCX(uidToUnit[g0.src].x), gsy = tileCY(uidToUnit[g0.src].y);
        const gdx = tileCX(uidToUnit[g0.dst].x), gdy = tileCY(uidToUnit[g0.dst].y);
        const gmx = (gsx + gdx) / 2, gmy = (gsy + gdy) / 2;
        const badgeOff = ((n - 1) / 2 * SPREAD) + 16;
        const bxp = gmx + px * badgeOff, byp = gmy + py * badgeOff;
        const bg = document.createElementNS(NS, 'rect');
        bg.setAttribute('x', bxp - 12); bg.setAttribute('y', byp - 8);
        bg.setAttribute('width', 24); bg.setAttribute('height', 16);
        bg.setAttribute('rx', 3);
        bg.setAttribute('fill', '#1a1a30'); bg.setAttribute('stroke', '#444');
        bg.setAttribute('stroke-width', '0.5'); bg.setAttribute('opacity', bOpacity);
        svg.appendChild(bg);
        const badge = document.createElementNS(NS, 'text');
        badge.setAttribute('x', bxp); badge.setAttribute('y', byp + 4);
        badge.setAttribute('text-anchor', 'middle'); badge.setAttribute('font-size', '9');
        badge.setAttribute('fill', '#aaa'); badge.setAttribute('pointer-events', 'none');
        badge.setAttribute('font-family', "'SF Mono','Menlo',monospace");
        badge.setAttribute('opacity', bOpacity);
        badge.textContent = `\u00d7${grp.length}`;
        svg.appendChild(badge);
      });
    }
  });

  // ── Draw unit tiles (on top of edges) ──
  units.forEach(u => {
    let opacity = 1;
    if (filtering && !highlightedUIDs.has(u.uid)) opacity = 0.15;
    if (selectedUID && !selectedRelated.has(u.uid)) opacity = 0.2;

    const tx = tileX(u.x), ty = tileY(u.y);
    const col = ctColors[u.ct] || '#555';
    const isSelected = (u.uid === selectedUID);

    const grp = document.createElementNS(NS, 'g');
    grp.style.cursor = 'pointer';
    grp.setAttribute('opacity', opacity);

    const rect = document.createElementNS(NS, 'rect');
    rect.setAttribute('x', tx); rect.setAttribute('y', ty);
    rect.setAttribute('width', CELL); rect.setAttribute('height', CELL);
    rect.setAttribute('rx', '8');
    rect.setAttribute('fill', col + '20');
    rect.setAttribute('stroke', isSelected ? '#fff' : col);
    rect.setAttribute('stroke-width', isSelected ? '2.5' : '1.5');
    if (isSelected) rect.setAttribute('filter', 'url(#glow)');
    grp.appendChild(rect);

    const FONT = "'SF Mono','Menlo','Consolas',monospace";

    const coordLbl = document.createElementNS(NS, 'text');
    coordLbl.setAttribute('x', tx + 5); coordLbl.setAttribute('y', ty + 11);
    coordLbl.setAttribute('font-size', '8'); coordLbl.setAttribute('fill', '#555');
    coordLbl.setAttribute('pointer-events', 'none'); coordLbl.setAttribute('font-family', FONT);
    coordLbl.textContent = `(${u.x},${u.y})`;
    grp.appendChild(coordLbl);

    const typeLbl = document.createElementNS(NS, 'text');
    typeLbl.setAttribute('x', tx + CELL/2); typeLbl.setAttribute('y', ty + 32);
    typeLbl.setAttribute('text-anchor', 'middle');
    typeLbl.setAttribute('font-size', '14'); typeLbl.setAttribute('font-weight', '700');
    typeLbl.setAttribute('fill', col);
    typeLbl.setAttribute('pointer-events', 'none'); typeLbl.setAttribute('font-family', FONT);
    typeLbl.textContent = u.ct;
    grp.appendChild(typeLbl);

    const sidLbl = document.createElementNS(NS, 'text');
    sidLbl.setAttribute('x', tx + CELL/2); sidLbl.setAttribute('y', ty + 48);
    sidLbl.setAttribute('text-anchor', 'middle');
    sidLbl.setAttribute('font-size', '10'); sidLbl.setAttribute('fill', '#bbb');
    sidLbl.setAttribute('pointer-events', 'none'); sidLbl.setAttribute('font-family', FONT);
    sidLbl.textContent = `s${u.sid}`;
    grp.appendChild(sidLbl);

    if (u.ops.length > 0) {
      const opsLbl = document.createElementNS(NS, 'text');
      opsLbl.setAttribute('x', tx + CELL/2); opsLbl.setAttribute('y', ty + 64);
      opsLbl.setAttribute('text-anchor', 'middle');
      opsLbl.setAttribute('font-size', '8'); opsLbl.setAttribute('fill', '#888');
      opsLbl.setAttribute('pointer-events', 'none'); opsLbl.setAttribute('font-family', FONT);
      const opsText = u.ops.join(' ');
      opsLbl.textContent = opsText.length > 16 ? opsText.slice(0, 15) + '\u2026' : opsText;
      grp.appendChild(opsLbl);
    }

    const nOut = (outEdges[u.uid] || []).length;
    const nIn = (inEdges[u.uid] || []).length;
    const connLbl = document.createElementNS(NS, 'text');
    connLbl.setAttribute('x', tx + CELL/2); connLbl.setAttribute('y', ty + CELL - 8);
    connLbl.setAttribute('text-anchor', 'middle');
    connLbl.setAttribute('font-size', '8'); connLbl.setAttribute('fill', '#666');
    connLbl.setAttribute('pointer-events', 'none'); connLbl.setAttribute('font-family', FONT);
    connLbl.textContent = `\u2190${nIn} \u2192${nOut}`;
    grp.appendChild(connLbl);

    const colocated = (posToCUs[`${u.x},${u.y}`] || []).length;
    if (colocated > 1) {
      const badge = document.createElementNS(NS, 'text');
      badge.setAttribute('x', tx + CELL - 5); badge.setAttribute('y', ty + 11);
      badge.setAttribute('text-anchor', 'end');
      badge.setAttribute('font-size', '8'); badge.setAttribute('fill', '#ffc107');
      badge.setAttribute('pointer-events', 'none'); badge.setAttribute('font-family', FONT);
      badge.textContent = `\u00d7${colocated}`;
      grp.appendChild(badge);
    }

    grp.addEventListener('mouseenter', ev => {
      const oEdges = outEdges[u.uid] || [];
      const iEdges = inEdges[u.uid] || [];
      let lines = [`${u.ct} s${u.sid}  (${u.x}, ${u.y})`];
      if (u.ops.length) lines.push(`Ops: ${u.ops.join(', ')}`);
      lines.push('');
      if (oEdges.length) {
        lines.push(`Outputs (${oEdges.length}):`);
        oEdges.forEach(e => {
          const du = uidToUnit[e.dst];
          lines.push(`  \u2192 ${e.dst} at (${du.x},${du.y})  dist=${e.manhattan}`);
        });
      }
      if (iEdges.length) {
        lines.push(`Inputs (${iEdges.length}):`);
        iEdges.forEach(e => {
          const su = uidToUnit[e.src];
          lines.push(`  \u2190 ${e.src} at (${su.x},${su.y})  dist=${e.manhattan}`);
        });
      }
      tip.textContent = lines.join('\n');
      tip.style.display = 'block';
    });
    grp.addEventListener('mousemove', ev => {
      tip.style.left = (ev.clientX + 14) + 'px';
      tip.style.top = (ev.clientY + 14) + 'px';
    });
    grp.addEventListener('mouseleave', () => { tip.style.display = 'none'; });
    grp.addEventListener('click', () => {
      selectedUID = (selectedUID === u.uid) ? null : u.uid;
      render();
      if (selectedUID) showDetail(u);
      else detailPanel.innerHTML = '<h3>Click a unit for connection details</h3>';
    });

    svg.appendChild(grp);
  });

  // ── Summary cards ──
  const typeCounts = {};
  units.forEach(u => { typeCounts[u.ct] = (typeCounts[u.ct] || 0) + 1; });
  const typeStr = Object.entries(typeCounts).map(([k,v]) => `${v} ${k}`).join(', ');

  const distBuckets = { '0 (same tile)': 0, '1-2': 0, '3-5': 0, '6+': 0 };
  edges.forEach(e => {
    if (e.manhattan === 0) distBuckets['0 (same tile)']++;
    else if (e.manhattan <= 2) distBuckets['1-2']++;
    else if (e.manhattan <= 5) distBuckets['3-5']++;
    else distBuckets['6+']++;
  });
  const distStr = Object.entries(distBuckets).filter(([,v]) => v > 0)
    .map(([k,v]) => `${k}: ${v}`).join(', ');

    const bundleCount = Object.keys(directedBundles).length;
    const sharedPaths = Object.values(directedBundles).filter(b => b.length > 1).length;

  summaryRow.innerHTML = '';
  [
    { label: 'Compute Units', value: totalUnits, sub: typeStr },
    { label: 'Connections', value: edges.length, sub: distStr },
    { label: 'Avg Distance', value: avgDist, sub: 'Manhattan hops' },
    { label: 'Max Distance', value: maxDist, sub: 'Manhattan hops' },
    { label: 'Shared Paths', value: sharedPaths, sub: `${bundleCount} unique paths total` },
    { label: 'Grid Utilization', value: `${occupiedTiles}/${totalTiles}`,
      sub: `${(occupiedTiles/totalTiles*100).toFixed(0)}% occupied` },
  ].forEach(c => {
    const div = document.createElement('div');
    div.className = 'summary-card';
    div.innerHTML = `<div class="label">${c.label}</div><div class="value">${c.value}</div><div class="sub">${c.sub}</div>`;
    summaryRow.appendChild(div);
  });
}

function showDetail(u) {
  const oEdges = outEdges[u.uid] || [];
  const iEdges = inEdges[u.uid] || [];
  const col = ctColors[u.ct] || '#555';

  let html = `<h3 style="color:${col}">${u.ct} s${u.sid} &mdash; (${u.x}, ${u.y})</h3>`;
  if (u.ops.length)
    html += `<div class="row"><b>Operators:</b> ${u.ops.join(', ')}</div>`;

  if (oEdges.length) {
    html += `<div class="row" style="margin-top:6px"><b>Outgoing connections (${oEdges.length}):</b></div>`;
    oEdges.sort((a, b) => a.manhattan - b.manhattan).forEach(e => {
      const du = uidToUnit[e.dst];
      const dCol = ctColors[du.ct] || '#555';
      const cls = e.manhattan > 5 ? 'hot' : e.manhattan > 2 ? 'warn' : 'val';
      const fCol = flowPalette[e._flowIdx % flowPalette.length];
      html += `<div class="row">&nbsp; <span style="display:inline-block;width:8px;height:8px;background:${fCol};border-radius:2px;vertical-align:middle;margin-right:4px"></span>`
            + `\u2192 <span style="color:${dCol}">${e.dst}</span> `
            + `at (${du.x},${du.y}) &mdash; dist=<span class="${cls}">${e.manhattan}</span></div>`;
    });
  }

  if (iEdges.length) {
    html += `<div class="row" style="margin-top:6px"><b>Incoming connections (${iEdges.length}):</b></div>`;
    iEdges.sort((a, b) => a.manhattan - b.manhattan).forEach(e => {
      const su = uidToUnit[e.src];
      const sCol = ctColors[su.ct] || '#555';
      const cls = e.manhattan > 5 ? 'hot' : e.manhattan > 2 ? 'warn' : 'val';
      const fCol = flowPalette[e._flowIdx % flowPalette.length];
      html += `<div class="row">&nbsp; <span style="display:inline-block;width:8px;height:8px;background:${fCol};border-radius:2px;vertical-align:middle;margin-right:4px"></span>`
            + `\u2190 <span style="color:${sCol}">${e.src}</span> `
            + `at (${su.x},${su.y}) &mdash; dist=<span class="${cls}">${e.manhattan}</span></div>`;
    });
  }

  const colocated = (posToCUs[`${u.x},${u.y}`] || []).filter(uu => uu.uid !== u.uid);
  if (colocated.length) {
    html += `<div class="row" style="margin-top:6px"><b>Co-located units at (${u.x},${u.y}):</b></div>`;
    colocated.forEach(uu => {
      const cCol = ctColors[uu.ct] || '#555';
      html += `<div class="row">&nbsp; <span style="color:${cCol}">${uu.uid}</span> [${uu.ops.join(', ')}]</div>`;
    });
  }

  detailPanel.innerHTML = html;
}

document.getElementById('chk-labels').addEventListener('change', render);
document.getElementById('chk-empty').addEventListener('change', render);
document.getElementById('filter-type').addEventListener('change', render);
document.getElementById('color-mode').addEventListener('change', render);
document.getElementById('search-box').addEventListener('input', render);
render();
</script>
</body></html>"""


def main():
    import argparse
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("config", help="PackedConfigs.bsv file (or any BSV with placement configs)")
    ap.add_argument("-o", "--output", default=None)
    args = ap.parse_args()

    if args.output is None:
        import os
        base = os.path.splitext(os.path.basename(args.config))[0]
        args.output = base + ".html"

    print(f"Parsing {args.config}...")
    units, edges = parse_config(args.config)
    print(f"  {len(units)} compute units, {len(edges)} connections")

    if not units:
        print("No placed units found. Check that the file has placement: tagged Valid ...")
        sys.exit(1)

    xs = [u["x"] for u in units]
    ys = [u["y"] for u in units]
    print(f"  Grid spans x=[{min(xs)},{max(xs)}] y=[{min(ys)},{max(ys)}]")

    dists = [e["manhattan"] for e in edges]
    if dists:
        print(f"  Distance: avg={sum(dists)/len(dists):.1f}, max={max(dists)}, "
              f"median={sorted(dists)[len(dists)//2]}")

    html = generate_html(units, edges)
    with open(args.output, "w") as f:
        f.write(html)
    print(f"Written to {args.output}")


if __name__ == "__main__":
    main()
