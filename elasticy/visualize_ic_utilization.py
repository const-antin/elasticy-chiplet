#!/usr/bin/env python3
"""Usage: python3 visualize_ic_utilization.py <logfile> --config <PackedConfigs.bsv> [-o output.html]

Parses IC_STATS lines from a simulation log, overlays compute unit placements
from PackedConfigs.bsv, and generates an interactive HTML heatmap with
directional link arrows and per-tile CU type labels.
"""

import re, sys, json, math
from collections import defaultdict

# ═══════════════════════════════════════════════════════════════════════════
# BSV Config Parsing (placement + type extraction)
# ═══════════════════════════════════════════════════════════════════════════

CONFIG_BLOCK_RE = re.compile(
    r"(Reconfigurable\w+Config)\s+config_\d+\s*=\s*\1\s*\{(.*?)\};", re.DOTALL)
ID_RE = re.compile(r"id:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\}")
PLACEMENT_RE = re.compile(
    r"placement:\s*tagged\s+Valid\s+Location\s*\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)\s*\}")
OPERATOR_RE = re.compile(r"tagged\s+Valid\s+\(tagged\s+(Tag_\w+)\s")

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


def parse_placements(path):
    """Returns dict mapping (x,y) -> list of {ct_short, sid, ops}"""
    with open(path) as f:
        text = f.read()
    grid = defaultdict(list)
    for m in CONFIG_BLOCK_RE.finditer(text):
        body = m.group(2)
        id_m = ID_RE.search(body)
        if not id_m:
            continue
        sid, ct = int(id_m.group(1)), id_m.group(2)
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
        grid[(x, y)].append({
            "ct": CT_SHORT.get(ct, ct), "sid": sid, "ops": ops,
        })
    return dict(grid)


# ═══════════════════════════════════════════════════════════════════════════
# IC_STATS Log Parsing
# ═══════════════════════════════════════════════════════════════════════════

LINK_RE = re.compile(
    r"\[IC_STATS CC:(\d+)\] LINK (\d+) (\d+) "
    r"R:(\d+) L:(\d+) D:(\d+) U:(\d+) "
    r"E0:(\d+) E1:(\d+) E2:(\d+) E3:(\d+)")

OUTPUT_RE = re.compile(
    r"\[IC_STATS CC:(\d+)\] OUTPUT (\d+) (\d+) (\d+) "
    r"STARVED:(\d+) DELIVERED:(\d+)")

INPUT_RE = re.compile(
    r"\[IC_STATS CC:(\d+)\] INPUT (\d+) (\d+) (\d+) "
    r"BLOCKED:(\d+)")


def parse_log(path):
    snapshots = {}
    with open(path) as f:
        for line in f:
            m = LINK_RE.search(line)
            if m:
                cc = int(m.group(1))
                x, y = int(m.group(2)), int(m.group(3))
                snap = snapshots.setdefault(cc, {"link": {}, "output": {}, "input": {}})
                snap["link"][(x, y)] = {
                    "R": int(m.group(4)), "L": int(m.group(5)),
                    "D": int(m.group(6)), "U": int(m.group(7)),
                    "E0": int(m.group(8)), "E1": int(m.group(9)),
                    "E2": int(m.group(10)), "E3": int(m.group(11)),
                }
                continue
            m = OUTPUT_RE.search(line)
            if m:
                cc = int(m.group(1))
                x, y, p = int(m.group(2)), int(m.group(3)), int(m.group(4))
                snap = snapshots.setdefault(cc, {"link": {}, "output": {}, "input": {}})
                snap["output"][(x, y, p)] = {
                    "starved": int(m.group(5)), "delivered": int(m.group(6)),
                }
                continue
            m = INPUT_RE.search(line)
            if m:
                cc = int(m.group(1))
                x, y, p = int(m.group(2)), int(m.group(3)), int(m.group(4))
                snap = snapshots.setdefault(cc, {"link": {}, "output": {}, "input": {}})
                snap["input"][(x, y, p)] = {"blocked": int(m.group(5))}
    return snapshots


def compute_deltas(snapshots):
    sorted_ccs = sorted(snapshots.keys())
    if len(sorted_ccs) < 2:
        return [], 0, 0
    width = max(x for cc in sorted_ccs for (x, y) in snapshots[cc]["link"].keys()) + 1 if sorted_ccs else 0
    height = max(y for cc in sorted_ccs for (x, y) in snapshots[cc]["link"].keys()) + 1 if sorted_ccs else 0

    periods = []
    for i in range(1, len(sorted_ccs)):
        prev_cc, curr_cc = sorted_ccs[i - 1], sorted_ccs[i]
        prev, curr = snapshots[prev_cc], snapshots[curr_cc]
        duration = curr_cc - prev_cc
        if duration <= 0:
            continue

        link_delta = {}
        for key in curr["link"]:
            c = curr["link"][key]
            p = prev["link"].get(key, {k: 0 for k in c})
            link_delta[key] = {k: c[k] - p.get(k, 0) for k in c}

        output_delta = {}
        for key in curr["output"]:
            c = curr["output"][key]
            p = prev["output"].get(key, {k: 0 for k in c})
            output_delta[key] = {k: c[k] - p.get(k, 0) for k in c}

        input_delta = {}
        for key in curr["input"]:
            c = curr["input"][key]
            p = prev["input"].get(key, {k: 0 for k in c})
            input_delta[key] = {k: c[k] - p.get(k, 0) for k in c}

        periods.append({
            "start": prev_cc, "end": curr_cc, "duration": duration,
            "link": link_delta, "output": output_delta, "input": input_delta,
            "link_cum": curr["link"],
            "output_cum": curr["output"],
            "input_cum": curr["input"],
        })

    return periods, width, height


def generate_html(periods, width, height, placements):
    periods_json = []
    for period in periods:
        pj = {
            "start": period["start"], "end": period["end"],
            "duration": period["duration"],
            "link": {f"{x},{y}": v for (x, y), v in period["link"].items()},
            "output": {f"{x},{y},{p}": v for (x, y, p), v in period["output"].items()},
            "input": {f"{x},{y},{p}": v for (x, y, p), v in period["input"].items()},
            "link_cum": {f"{x},{y}": v for (x, y), v in period["link_cum"].items()},
            "output_cum": {f"{x},{y},{p}": v for (x, y, p), v in period["output_cum"].items()},
            "input_cum": {f"{x},{y},{p}": v for (x, y, p), v in period["input_cum"].items()},
        }
        periods_json.append(pj)

    placements_json = {}
    for (x, y), units in placements.items():
        placements_json[f"{x},{y}"] = units

    return HTML_TEMPLATE \
        .replace("/*__PERIODS__*/", json.dumps(periods_json)) \
        .replace("/*__PLACEMENTS__*/", json.dumps(placements_json)) \
        .replace("/*__WIDTH__*/", str(width)) \
        .replace("/*__HEIGHT__*/", str(height))


HTML_TEMPLATE = r"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>IC Utilization Heatmap</title>
<style>
* { box-sizing: border-box; }
body { margin:0; font-family: 'SF Mono','Menlo','Consolas', monospace; background:#0e0e1f; color:#e0e0e0; }
.header { padding:16px 24px 8px; }
.header h2 { margin:0 0 6px; font-size:20px; color:#fff; }
.subtitle { color:#888; font-size:12px; line-height:1.6; margin-bottom:8px; }
.controls { padding:0 24px 12px; display:flex; align-items:center; gap:16px; flex-wrap:wrap; }
.controls label { color:#aaa; font-size:12px; }
.controls select { background:#1a1a30; color:#e0e0e0; border:1px solid #333;
  border-radius:4px; padding:4px 8px; font-family:inherit; font-size:12px; }
.legend-bar { display:flex; align-items:center; gap:4px; font-size:11px; color:#888; }
.legend-bar .grad { width:200px; height:12px; border-radius:3px;
  background: linear-gradient(to right, #1a1a30, #2d6a4f, #ffc107, #d9534f); }
.grid-wrap { overflow:auto; border:1px solid #333; border-radius:8px; margin:0 24px 16px;
  background:#0a0a18; padding:20px; }
svg { display:block; }
.detail-panel { margin:0 24px 24px; background:#16213e; border-radius:8px; padding:16px;
  border:1px solid #333; min-height:80px; }
.detail-panel h3 { margin:0 0 8px; font-size:14px; color:#ccc; }
.detail-panel .row { font-size:12px; color:#aaa; line-height:1.8; }
.detail-panel .val { color:#7ec8e3; font-weight:600; }
.detail-panel .warn { color:#ffc107; }
.detail-panel .hot { color:#d9534f; }
.tooltip { position:fixed; padding:8px 12px; background:#1e1e2e; color:#e0e0e0; font-size:11px;
  border-radius:6px; pointer-events:none; display:none; z-index:100; white-space:pre;
  max-width:500px; line-height:1.5; box-shadow:0 4px 16px rgba(0,0,0,.5); border:1px solid #333; }
.summary-row { display:flex; gap:24px; padding:0 24px 16px; flex-wrap:wrap; }
.summary-card { background:#16213e; border-radius:8px; padding:10px 16px; border:1px solid #333;
  min-width:180px; }
.summary-card .label { color:#888; font-size:11px; }
.summary-card .value { color:#fff; font-size:20px; font-weight:700; margin-top:2px; }
.summary-card .sub { color:#666; font-size:11px; }
.cu-legend { display:flex; gap:14px; font-size:11px; flex-wrap:wrap; padding:0 24px 12px; }
.cu-legend span { display:inline-flex; align-items:center; gap:4px; }
.cu-legend .sw { width:12px; height:12px; border-radius:2px; }
</style></head><body>
<div class="header">
<h2>VC Interconnect Utilization</h2>
<p class="subtitle">Every tile is a switchbox (router). CUs attach to specific switchboxes via ext ports.
  All traffic flows SB&rarr;SB through the mesh. Hover for detail, click a tile for breakdown.</p>
</div>
<div class="cu-legend">
  <span><span class="sw" style="background:#222235; border:1px solid #3a3a50"></span>All tiles = Switchbox (router)</span>
  <span style="margin-left:8px; color:#555">Attached CU types:</span>
  <span><span class="sw" style="background:#9b59b6"></span>IO</span>
  <span><span class="sw" style="background:#d9534f"></span>PMU</span>
  <span><span class="sw" style="background:#4a90d9"></span>MMU</span>
  <span><span class="sw" style="background:#5cb85c"></span>CU</span>
  <span style="margin-left:12px; color:#555">&updownarrow; = ext port traffic (CU&harr;SB)</span>
</div>

<div class="controls">
  <label>Period: <select id="period-sel"></select></label>
  <label>View: <select id="view-sel">
    <option value="link_util">Link utilization %</option>
    <option value="link_total">Link total flits</option>
    <option value="output_starved">Output starvation</option>
    <option value="output_delivered">Output delivered</option>
    <option value="input_blocked">Input blocked</option>
  </select></label>
  <div class="legend-bar">0% <div class="grad"></div> 100%</div>
</div>

<div class="summary-row" id="summary-row"></div>
<div id="tooltip" class="tooltip"></div>
<div class="grid-wrap"><svg id="grid-svg"></svg></div>
<div class="detail-panel" id="detail-panel">
  <h3>Click a router tile for details</h3>
</div>

<script>
const NS = 'http://www.w3.org/2000/svg';
const periods = /*__PERIODS__*/;
const placements = /*__PLACEMENTS__*/;
const W = /*__WIDTH__*/;
const H = /*__HEIGHT__*/;

const CELL = 110, LANE = 60, PAD = 50;
const STEP = CELL + LANE;
const svgW = PAD * 2 + W * CELL + (W - 1) * LANE;
const svgH = PAD * 2 + H * CELL + (H - 1) * LANE;

const ctColors = {
  IO:'#9b59b6', PMU:'#d9534f', MMU:'#4a90d9', CU:'#5cb85c', SU:'#e67e22',
};

const svg = document.getElementById('grid-svg');
svg.setAttribute('width', svgW);
svg.setAttribute('height', svgH);
svg.setAttribute('viewBox', `0 0 ${svgW} ${svgH}`);

const periodSel = document.getElementById('period-sel');
const viewSel = document.getElementById('view-sel');
const tip = document.getElementById('tooltip');
const detailPanel = document.getElementById('detail-panel');
const summaryRow = document.getElementById('summary-row');

periods.forEach((p, i) => {
  const opt = document.createElement('option');
  opt.value = i;
  opt.textContent = `CC ${p.start}\u2013${p.end} (${p.duration} cyc)`;
  periodSel.appendChild(opt);
});
if (periods.length > 0) periodSel.value = periods.length - 1;

function tileX(x) { return PAD + x * STEP; }
function tileY(y) { return PAD + y * STEP; }

function heatColor(frac) {
  frac = Math.max(0, Math.min(1, frac));
  if (frac < 0.01) return '#222235';
  if (frac < 0.33) return lerpColor('#222235', '#2d6a4f', frac / 0.33);
  if (frac < 0.66) return lerpColor('#2d6a4f', '#ffc107', (frac - 0.33) / 0.33);
  return lerpColor('#ffc107', '#d9534f', (frac - 0.66) / 0.34);
}
function lerpColor(a, b, t) {
  const [ar,ag,ab] = [1,3,5].map(i => parseInt(a.slice(i,i+2),16));
  const [br,bg,bb] = [1,3,5].map(i => parseInt(b.slice(i,i+2),16));
  const mix = (x,y) => Math.round(x+(y-x)*t).toString(16).padStart(2,'0');
  return '#' + mix(ar,br) + mix(ag,bg) + mix(ab,bb);
}

function drawArrow(x1,y1,x2,y2,color,width,label,labelColor) {
  const dx = x2-x1, dy = y2-y1;
  const len = Math.sqrt(dx*dx+dy*dy);
  if (len < 1) return;
  const ux = dx/len, uy = dy/len;
  const headLen = 8, headW = 4;
  const ex = x2 - ux*2, ey = y2 - uy*2;
  const hx = ex - ux*headLen, hy = ey - uy*headLen;
  const px = -uy, py = ux;

  const line = document.createElementNS(NS, 'line');
  line.setAttribute('x1', x1.toFixed(1)); line.setAttribute('y1', y1.toFixed(1));
  line.setAttribute('x2', hx.toFixed(1)); line.setAttribute('y2', hy.toFixed(1));
  line.setAttribute('stroke', color); line.setAttribute('stroke-width', width.toFixed(1));
  line.setAttribute('stroke-linecap', 'round');
  svg.appendChild(line);

  const head = document.createElementNS(NS, 'polygon');
  head.setAttribute('points',
    `${ex.toFixed(1)},${ey.toFixed(1)} ` +
    `${(hx+px*headW).toFixed(1)},${(hy+py*headW).toFixed(1)} ` +
    `${(hx-px*headW).toFixed(1)},${(hy-py*headW).toFixed(1)}`);
  head.setAttribute('fill', color);
  svg.appendChild(head);

  if (label) {
    const mx = (x1+x2)/2, my = (y1+y2)/2;
    const offx = px * 8, offy = py * 8;
    const txt = document.createElementNS(NS, 'text');
    txt.setAttribute('x', (mx+offx).toFixed(1)); txt.setAttribute('y', (my+offy+3).toFixed(1));
    txt.setAttribute('font-size', '9'); txt.setAttribute('fill', labelColor || '#888');
    txt.setAttribute('text-anchor', 'middle'); txt.setAttribute('pointer-events', 'none');
    txt.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
    txt.textContent = label;
    svg.appendChild(txt);
  }
}

let selectedTile = null;

function render() {
  svg.innerHTML = '';
  // arrow defs
  svg.innerHTML = `<defs>
    <filter id="tile-shadow" x="-10%" y="-10%" width="120%" height="120%">
      <feDropShadow dx="0" dy="1" stdDeviation="2" flood-color="#000" flood-opacity="0.4"/>
    </filter>
  </defs>`;

  const pi = parseInt(periodSel.value);
  if (pi < 0 || pi >= periods.length) return;
  const p = periods[pi];
  const view = viewSel.value;
  const dur = p.duration;

  // Draw directional link arrows
  // Arrow color/thickness = per-period rate; label = cumulative total flits
  const ZERO_LNK = {R:0,L:0,D:0,U:0,E0:0,E1:0,E2:0,E3:0};
  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      const key = `${x},${y}`;
      const lnk = p.link[key] || ZERO_LNK;
      const cum = (p.link_cum && p.link_cum[key]) || ZERO_LNK;

      // Right arrow from (x,y) to (x+1,y)
      if (x < W - 1) {
        const frac = dur > 0 ? lnk.R / dur : 0;
        const col = heatColor(frac);
        const w = Math.max(1.2, frac * 5 + 1);
        const lbl = cum.R > 0 ? String(cum.R) : '';
        const y1 = tileY(y) + CELL/2 - 5;
        drawArrow(tileX(x)+CELL+2, y1, tileX(x+1)-2, y1, col, w, lbl, col);
      }
      // Left arrow from (x+1,y) to (x,y)
      if (x < W - 1) {
        const nkey = `${x+1},${y}`;
        const nlnk = p.link[nkey] || ZERO_LNK;
        const ncum = (p.link_cum && p.link_cum[nkey]) || ZERO_LNK;
        const frac = dur > 0 ? nlnk.L / dur : 0;
        const col = heatColor(frac);
        const w = Math.max(1.2, frac * 5 + 1);
        const lbl = ncum.L > 0 ? String(ncum.L) : '';
        const y1 = tileY(y) + CELL/2 + 5;
        drawArrow(tileX(x+1)-2, y1, tileX(x)+CELL+2, y1, col, w, lbl, col);
      }
      // Down arrow from (x,y) to (x,y+1)
      if (y < H - 1) {
        const frac = dur > 0 ? lnk.D / dur : 0;
        const col = heatColor(frac);
        const w = Math.max(1.2, frac * 5 + 1);
        const lbl = cum.D > 0 ? String(cum.D) : '';
        const x1 = tileX(x) + CELL/2 - 5;
        drawArrow(x1, tileY(y)+CELL+2, x1, tileY(y+1)-2, col, w, lbl, col);
      }
      // Up arrow from (x,y+1) to (x,y)
      if (y < H - 1) {
        const nkey = `${x},${y+1}`;
        const nlnk = p.link[nkey] || ZERO_LNK;
        const ncum = (p.link_cum && p.link_cum[nkey]) || ZERO_LNK;
        const frac = dur > 0 ? nlnk.U / dur : 0;
        const col = heatColor(frac);
        const w = Math.max(1.2, frac * 5 + 1);
        const lbl = ncum.U > 0 ? String(ncum.U) : '';
        const x1 = tileX(x) + CELL/2 + 5;
        drawArrow(x1, tileY(y+1)-2, x1, tileY(y)+CELL+2, col, w, lbl, col);
      }
    }
  }

  // Draw router tiles
  let totalDelivered = 0, totalStarved = 0, totalBlocked = 0;
  let hotLink = '', hotLinkVal = 0;

  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      const key = `${x},${y}`;
      const lnk = p.link[key] || {R:0,L:0,D:0,U:0,E0:0,E1:0,E2:0,E3:0};
      const units = placements[key] || [];

      const maxDir = Math.max(lnk.R, lnk.L, lnk.D, lnk.U);
      if (maxDir > hotLinkVal) { hotLinkVal = maxDir; hotLink = `(${x},${y})`; }

      let portStarved = 0, portDelivered = 0, portBlocked = 0;
      for (let pp = 0; pp < 4; pp++) {
        const okey = `${x},${y},${pp}`;
        const od = p.output[okey] || {starved:0, delivered:0};
        const id = p.input[okey] || {blocked:0};
        portStarved += od.starved;
        portDelivered += od.delivered;
        portBlocked += id.blocked;
      }
      totalDelivered += portDelivered;
      totalStarved += portStarved;
      totalBlocked += portBlocked;

      const hasCU = (units.length > 0);
      const cuColor = hasCU ? (ctColors[units[0].ct] || '#555') : null;
      const cum = (p.link_cum && p.link_cum[key]) || ZERO_LNK;
      const linkTotal = cum.R + cum.L + cum.D + cum.U;
      const extTotal = cum.E0 + cum.E1 + cum.E2 + cum.E3;
      const linkDelta = lnk.R + lnk.L + lnk.D + lnk.U;

      // Tile background: all tiles are switchboxes
      let tileBg = '#0f0f1c';
      if (view === 'output_starved') {
        const frac = dur*4 > 0 ? portStarved / (dur*4) : 0;
        tileBg = heatColor(frac);
      } else if (view === 'output_delivered') {
        const frac = dur*4 > 0 ? portDelivered / (dur*4) : 0;
        tileBg = heatColor(frac);
      } else if (view === 'input_blocked') {
        const frac = dur*4 > 0 ? portBlocked / (dur*4) : 0;
        tileBg = heatColor(frac);
      } else if (linkDelta > 0) {
        const frac = dur > 0 ? Math.min(linkDelta / (dur * 4), 1) : 0;
        tileBg = lerpColor('#0f0f1c', '#1a1a30', Math.min(frac * 3, 1));
      }

      const grp = document.createElementNS(NS, 'g');
      grp.style.cursor = 'pointer';
      const tx = tileX(x), ty = tileY(y);
      const FONT = "'SF Mono','Menlo','Consolas',monospace";

      // -- Outer switchbox rect (every tile) --
      const rect = document.createElementNS(NS, 'rect');
      rect.setAttribute('x', tx); rect.setAttribute('y', ty);
      rect.setAttribute('width', CELL); rect.setAttribute('height', CELL);
      rect.setAttribute('rx', '6'); rect.setAttribute('fill', tileBg);
      rect.setAttribute('stroke', selectedTile === key ? '#7ec8e3' : (hasCU ? '#3a3a50' : '#222235'));
      rect.setAttribute('stroke-width', selectedTile === key ? '2.5' : '1');
      grp.appendChild(rect);

      // -- "SB" + coords label (top-left, always) --
      const sbLbl = document.createElementNS(NS, 'text');
      sbLbl.setAttribute('x', tx + 4); sbLbl.setAttribute('y', ty + 10);
      sbLbl.setAttribute('font-size', '7'); sbLbl.setAttribute('fill', '#444');
      sbLbl.setAttribute('pointer-events', 'none'); sbLbl.setAttribute('font-family', FONT);
      sbLbl.textContent = `SB ${x},${y}`;
      grp.appendChild(sbLbl);

      // -- Link throughput summary (bottom of switchbox, always) --
      const linkLbl = document.createElementNS(NS, 'text');
      linkLbl.setAttribute('x', tx + CELL/2); linkLbl.setAttribute('y', ty + CELL - 4);
      linkLbl.setAttribute('font-size', '7'); linkLbl.setAttribute('text-anchor', 'middle');
      linkLbl.setAttribute('pointer-events', 'none'); linkLbl.setAttribute('font-family', FONT);
      if (linkTotal > 0) {
        linkLbl.setAttribute('fill', '#666');
        linkLbl.textContent = `\u2194${linkTotal}`;
      } else {
        linkLbl.setAttribute('fill', '#2a2a3a');
        linkLbl.textContent = '\u00b7';
      }
      grp.appendChild(linkLbl);

      // -- CU badge (inner colored rect + labels, only if CU attached) --
      if (hasCU) {
        const pad = 6;
        const bx = tx + pad, by = ty + 14;
        const bw = CELL - pad*2, bh = CELL - 32;

        const badge = document.createElementNS(NS, 'rect');
        badge.setAttribute('x', bx); badge.setAttribute('y', by);
        badge.setAttribute('width', bw); badge.setAttribute('height', bh);
        badge.setAttribute('rx', '4');
        badge.setAttribute('fill', cuColor + '18');
        badge.setAttribute('stroke', cuColor); badge.setAttribute('stroke-width', '1.2');
        grp.appendChild(badge);

        // CU type
        const typeLbl = document.createElementNS(NS, 'text');
        typeLbl.setAttribute('x', bx + 4); typeLbl.setAttribute('y', by + 13);
        typeLbl.setAttribute('font-size', '11'); typeLbl.setAttribute('font-weight', '700');
        typeLbl.setAttribute('fill', cuColor);
        typeLbl.setAttribute('pointer-events', 'none'); typeLbl.setAttribute('font-family', FONT);
        const typeStr = units.map(u => u.ct).filter((v,i,a) => a.indexOf(v) === i).join('+');
        typeLbl.textContent = typeStr;
        grp.appendChild(typeLbl);

        // Stream IDs
        const sidLbl = document.createElementNS(NS, 'text');
        sidLbl.setAttribute('x', bx + 4); sidLbl.setAttribute('y', by + 25);
        sidLbl.setAttribute('font-size', '8'); sidLbl.setAttribute('fill', '#aaa');
        sidLbl.setAttribute('pointer-events', 'none'); sidLbl.setAttribute('font-family', FONT);
        sidLbl.textContent = units.map(u => 's' + u.sid).join(' ');
        grp.appendChild(sidLbl);

        // Operators
        const allOps = [];
        units.forEach(u => u.ops.forEach(o => { if (!allOps.includes(o)) allOps.push(o); }));
        if (allOps.length > 0) {
          const opsLbl = document.createElementNS(NS, 'text');
          opsLbl.setAttribute('x', bx + 4); opsLbl.setAttribute('y', by + 36);
          opsLbl.setAttribute('font-size', '7'); opsLbl.setAttribute('fill', '#777');
          opsLbl.setAttribute('pointer-events', 'none'); opsLbl.setAttribute('font-family', FONT);
          opsLbl.textContent = allOps.join(' ');
          grp.appendChild(opsLbl);
        }

        // Ext traffic (CU ↔ SB) shown at bottom of badge
        if (extTotal > 0) {
          const extLbl = document.createElementNS(NS, 'text');
          extLbl.setAttribute('x', bx + bw - 2); extLbl.setAttribute('y', by + bh - 3);
          extLbl.setAttribute('font-size', '7'); extLbl.setAttribute('text-anchor', 'end');
          extLbl.setAttribute('fill', '#7ec8e3');
          extLbl.setAttribute('pointer-events', 'none'); extLbl.setAttribute('font-family', FONT);
          extLbl.textContent = `\u21c5${extTotal}`;
          grp.appendChild(extLbl);
        }

        // Starved/blocked indicator on badge border
        if (portStarved > dur * 0.2) {
          badge.setAttribute('stroke', '#ffc107');
        }
        if (portBlocked > dur * 0.2) {
          badge.setAttribute('stroke-dasharray', '3,2');
        }
      }

      grp.addEventListener('mouseenter', ev => {
        const lk = p.link[key] || ZERO_LNK;
        const ck = (p.link_cum && p.link_cum[key]) || ZERO_LNK;
        let lines = [];
        lines.push(`Switchbox (${x},${y})`);
        if (units.length > 0) {
          const unitDesc = units.map(u => `${u.ct} s${u.sid} [${u.ops.join(',')}]`).join(' | ');
          lines.push(`  Attached CU: ${unitDesc}`);
        }
        lines.push(`CC ${p.start}\u2013${p.end}  (${dur} cyc)`);
        lines.push('');
        lines.push(`Mesh links  (total cumulative / this period):`);
        lines.push(`  \u2192R: ${ck.R} total  (+${lk.R} = ${dur>0?(lk.R/dur*100).toFixed(0):'0'}%)`);
        lines.push(`  \u2190L: ${ck.L} total  (+${lk.L} = ${dur>0?(lk.L/dur*100).toFixed(0):'0'}%)`);
        lines.push(`  \u2193D: ${ck.D} total  (+${lk.D} = ${dur>0?(lk.D/dur*100).toFixed(0):'0'}%)`);
        lines.push(`  \u2191U: ${ck.U} total  (+${lk.U} = ${dur>0?(lk.U/dur*100).toFixed(0):'0'}%)`);
        if (units.length > 0) {
          const et = ck.E0+ck.E1+ck.E2+ck.E3;
          lines.push('');
          lines.push(`Ext ports (CU\u2194SB): ${et} total`);
          lines.push(`  E0:${ck.E0}  E1:${ck.E1}  E2:${ck.E2}  E3:${ck.E3}`);
        }
        lines.push('');
        for (let pp = 0; pp < 4; pp++) {
          const ok = `${x},${y},${pp}`;
          const oc = (p.output_cum && p.output_cum[ok]) || {starved:0,delivered:0};
          const ic = (p.input_cum && p.input_cum[ok]) || {blocked:0};
          if (oc.delivered > 0 || oc.starved > 0 || ic.blocked > 0)
            lines.push(`Port ${pp}: delivered=${oc.delivered}  starved=${oc.starved}  blocked=${ic.blocked}`);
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
        selectedTile = key;
        showDetail(x, y, p);
        render();
      });

      svg.appendChild(grp);
    }
  }

  // Summary cards
  summaryRow.innerHTML = '';
  [{label:'Total Delivered', value:totalDelivered, sub:'flits across all ports'},
   {label:'Total Starved', value:totalStarved, sub:'cyc\u00d7ports waiting to recv'},
   {label:'Total Blocked', value:totalBlocked, sub:'cyc\u00d7ports waiting to send'},
   {label:'Hottest Link', value:hotLinkVal, sub:`at ${hotLink} (${dur>0?(hotLinkVal/dur*100).toFixed(1):'0'}%)`},
   {label:'Period', value:p.duration, sub:`CC ${p.start}\u2013${p.end}`},
  ].forEach(c => {
    const div = document.createElement('div');
    div.className = 'summary-card';
    div.innerHTML = `<div class="label">${c.label}</div><div class="value">${c.value.toLocaleString()}</div><div class="sub">${c.sub}</div>`;
    summaryRow.appendChild(div);
  });
}

function showDetail(x, y, p) {
  const key = `${x},${y}`;
  const lnk = p.link[key] || {R:0,L:0,D:0,U:0,E0:0,E1:0,E2:0,E3:0};
  const units = placements[key] || [];
  const dur = p.duration;
  const unitDesc = units.map(u => `<b>${u.ct}</b> s${u.sid} [${u.ops.join(', ')}]`).join(' &middot; ');
  let html = `<h3>Switchbox (${x}, ${y}) \u2014 CC ${p.start}\u2013${p.end}</h3>`;
  if (units.length > 0)
    html += `<div class="row"><b>Attached CU:</b> ${unitDesc}</div>`;

  const cum = (p.link_cum && p.link_cum[key]) || {R:0,L:0,D:0,U:0,E0:0,E1:0,E2:0,E3:0};
  html += '<div class="row"><b>Mesh links (SB\u2194SB):</b> total flits / this-period rate</div>';
  const dirs = [
    ['R', '\u2192 Right'], ['L', '\u2190 Left'], ['D', '\u2193 Down'], ['U', '\u2191 Up']
  ];
  dirs.forEach(([d, label]) => {
    const v = lnk[d]; const c = cum[d];
    const pct = dur > 0 ? (v / dur * 100).toFixed(1) : '0.0';
    const cls = v/dur > 0.8 ? 'hot' : (v/dur > 0.4 ? 'warn' : 'val');
    html += `<div class="row">&nbsp; ${label}: <span class="val">${c}</span> total (+<span class="${cls}">${v}</span> = ${pct}%)</div>`;
  });
  const extCum = cum.E0+cum.E1+cum.E2+cum.E3;
  html += `<div class="row"><b>Ext ports (CU\u2194SB):</b>${units.length === 0 ? ' <i>no CU attached</i>' : ` ${extCum} total`}</div>`;
  for (let pp = 0; pp < 4; pp++)
    html += `<div class="row">&nbsp; E${pp}: <span class="val">${cum['E'+pp]}</span> total</div>`;
  html += '<div class="row"><b>Per-port stats (cumulative):</b></div>';
  for (let pp = 0; pp < 4; pp++) {
    const ok = `${x},${y},${pp}`;
    const oc = (p.output_cum && p.output_cum[ok]) || {starved:0,delivered:0};
    const ic = (p.input_cum && p.input_cum[ok]) || {blocked:0};
    const sCls = oc.starved > dur * 0.5 ? 'hot' : (oc.starved > dur * 0.2 ? 'warn' : 'val');
    const bCls = ic.blocked > dur * 0.5 ? 'hot' : (ic.blocked > dur * 0.2 ? 'warn' : 'val');
    html += `<div class="row">&nbsp; Port ${pp}: delivered=<span class="val">${oc.delivered}</span> ` +
            `starved=<span class="${sCls}">${oc.starved}</span> ` +
            `blocked=<span class="${bCls}">${ic.blocked}</span></div>`;
  }
  detailPanel.innerHTML = html;
}

periodSel.addEventListener('change', render);
viewSel.addEventListener('change', render);
render();
</script>
</body></html>"""


def main():
    import argparse
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("logfile", help="Simulation log file with IC_STATS lines")
    ap.add_argument("--config", "-c", required=True, help="PackedConfigs.bsv file")
    ap.add_argument("-o", "--output", default="ic_utilization.html")
    args = ap.parse_args()

    print(f"Parsing placements from {args.config}...")
    placements = parse_placements(args.config)
    print(f"  {len(placements)} tiles with compute units")

    print(f"Parsing {args.logfile}...")
    snapshots = parse_log(args.logfile)
    print(f"  Found {len(snapshots)} dump snapshots")

    if not snapshots:
        print("No IC_STATS lines found. Make sure DEBUG_IC_STATS is enabled.")
        sys.exit(1)

    periods, width, height = compute_deltas(snapshots)
    print(f"  Grid: {width}x{height}, {len(periods)} periods")

    if not periods:
        print("Need at least 2 snapshots to compute deltas.")
        sys.exit(1)

    total_link = sum(
        sum(v.get(d, 0) for d in ['R','L','D','U'])
        for p in periods for v in p["link"].values()
    )
    total_delivered = sum(
        v.get("delivered", 0)
        for p in periods for v in p["output"].values()
    )
    print(f"  Total link flits: {total_link:,}")
    print(f"  Total delivered: {total_delivered:,}")

    html = generate_html(periods, width, height, placements)
    with open(args.output, "w") as f:
        f.write(html)
    print(f"Written to {args.output}")


if __name__ == "__main__":
    main()
