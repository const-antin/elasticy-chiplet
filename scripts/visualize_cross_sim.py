#!/usr/bin/env python3
"""
Cross-simulator comparative visualizations.

Generates self-contained HTML files using Plotly.js CDN:
  1. Event timeline     (strip chart across step_perf / dfsim / elasticy)
  2. Channel heatmap    (dfsim DAM channel utilization over ticks)
  3. Dataflow waterfall  (dagre.js graph with per-node timing bands)
  4. Roofline model      (log-log chart, three simulator envelopes + operating points)

dfsim Map FLOPs use ``map_ops`` from ``dfsim_graph.json`` (``MatmulT``/``Matmul`` → 2·tile³;
``Mul``/``Add``/… → tile² each). Re-run dfsim after upgrading hwsim so the graph JSON includes ``map_ops``.

Usage:
  python3 scripts/visualize_cross_sim.py --out-dir example/out/tiny_linear
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
from collections import defaultdict
from pathlib import Path

_SCRIPTS = Path(__file__).resolve().parent
if str(_SCRIPTS) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS))

from example_out_layout import analysis_dir, hwsim_dir, step_dir

REPO_ROOT = Path(__file__).resolve().parent.parent

PLOTLY_CDN = "https://cdn.plot.ly/plotly-2.27.0.min.js"
DAGRE_CDN = "https://cdnjs.cloudflare.com/ajax/libs/dagre-d3/0.6.4/dagre-d3.min.js"
D3_CDN = "https://cdnjs.cloudflare.com/ajax/libs/d3/7.8.5/d3.min.js"


# ---------------------------------------------------------------------------
# Shared trace loaders
# ---------------------------------------------------------------------------

def load_dfsim_graph(path: Path) -> dict:
    return json.loads(path.read_text())


def load_dfsim_trace(path: Path) -> list[dict]:
    events = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line:
                events.append(json.loads(line))
    return events


def load_step_perf_trace(path: Path) -> list[dict]:
    events = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line:
                events.append(json.loads(line))
    return events


_AW_TRACE_RE = re.compile(
    r"\[AW_TRACE CC:(\d+) file_path_id:(-?\d+) "
    r"tensor_shape:(\d+(?:,\d+)*) st:(\d+) end:(\d+)\]"
)


def load_elasticy_log(path: Path) -> list[dict]:
    events = []
    for line in path.read_text().splitlines():
        m = _AW_TRACE_RE.search(line)
        if m:
            events.append({
                "cc": int(m.group(1)),
                "file_path_id": int(m.group(2)),
                "st": int(m.group(4)),
                "end": int(m.group(5)),
            })
    return events


def load_step_config(out_dir: Path) -> dict:
    p = step_dir(out_dir) / "config.json"
    return json.loads(p.read_text()) if p.exists() else {}


def load_golden(out_dir: Path) -> dict:
    p = step_dir(out_dir) / "golden.json"
    return json.loads(p.read_text()) if p.exists() else {}


def get_dfsim_tile_size(graph_data: dict) -> int:
    return graph_data.get("hardware_tile_size", 16)


def get_step_tile_sizes(config: dict) -> dict:
    return config.get("step_tile_sizes", {"m": 32, "k": 32, "n": 32})


def get_compute_bw(config: dict) -> int:
    return config.get("compute_bw", 1024)


def _build_ch_to_fpid(graph_data: dict) -> dict[int, int]:
    """Map DAM channel id → file_path_id for sink nodes."""
    mapping = {}
    for node in graph_data.get("nodes", []):
        op = node.get("operator", "")
        if op not in ("AddressWriter", "Printer", "OrphanOutPrinter"):
            continue
        fpid = node.get("file_path_id") or node.get("parent_file_path_id")
        if fpid is None:
            continue
        for ch in node.get("in_channels", []):
            mapping[int(ch)] = int(fpid)
    return mapping


# ---------------------------------------------------------------------------
# Shared HTML helpers
# ---------------------------------------------------------------------------

def _html_wrap(title: str, body: str, scripts: list[str] | None = None) -> str:
    script_tags = "\n".join(f'<script src="{s}"></script>' for s in (scripts or []))
    return f"""<!DOCTYPE html>
<html lang="en"><head>
<meta charset="utf-8"><title>{title}</title>
{script_tags}
<style>body{{font-family:system-ui,sans-serif;margin:20px;background:#fafafa}}</style>
</head><body>
{body}
</body></html>"""


# ===================================================================
# Visualization 1: Cross-simulator Event Timeline
# ===================================================================

def build_timeline(out_dir: Path, dest: Path) -> None:
    """Strip chart: one row per file_path_id, markers per simulator."""
    graph_path = hwsim_dir(out_dir) / "dfsim_graph.json"
    graph_data = load_dfsim_graph(graph_path) if graph_path.exists() else {"nodes": [], "edges": []}
    ch_to_fpid = _build_ch_to_fpid(graph_data)

    traces_js: list[str] = []

    sp_path = step_dir(out_dir) / "step_perf_aw_trace.jsonl"
    if sp_path.exists():
        sp_events = load_step_perf_trace(sp_path)
        if sp_events:
            xs = [e["cycle"] for e in sp_events]
            ys = [f"fpid {e['file_path_id']}" for e in sp_events]
            traces_js.append(json.dumps({
                "x": xs, "y": ys, "mode": "markers",
                "name": "step_perf", "marker": {"symbol": "circle", "size": 6, "color": "#1f77b4"},
                "type": "scatter",
            }))

    df_path = hwsim_dir(out_dir) / "dfsim_trace.jsonl"
    if df_path.exists():
        df_events = load_dfsim_trace(df_path)
        sink_events = [e for e in df_events if ch_to_fpid.get(e.get("ch")) is not None]
        if sink_events:
            xs = [e["tick"] for e in sink_events]
            ys = [f"fpid {ch_to_fpid[e['ch']]}" for e in sink_events]
            traces_js.append(json.dumps({
                "x": xs, "y": ys, "mode": "markers",
                "name": "dfsim", "marker": {"symbol": "diamond", "size": 6, "color": "#ff7f0e"},
                "type": "scatter",
            }))

    el_path = hwsim_dir(out_dir) / "elasticy_bluesim.log"
    if el_path.exists():
        el_events = load_elasticy_log(el_path)
        if el_events:
            xs = [e["cc"] for e in el_events]
            ys = [f"fpid {e['file_path_id']}" for e in el_events]
            traces_js.append(json.dumps({
                "x": xs, "y": ys, "mode": "markers",
                "name": "elasticy", "marker": {"symbol": "square", "size": 6, "color": "#2ca02c"},
                "type": "scatter",
            }))

    layout = json.dumps({
        "title": "Cross-Simulator Event Timeline",
        "xaxis": {"title": "Cycle / Tick / CC"},
        "yaxis": {"title": "Sink (file_path_id)", "type": "category"},
        "hovermode": "closest",
    })

    body = f"""<div id="timeline" style="width:100%;height:600px"></div>
<script src="{PLOTLY_CDN}"></script>
<script>
Plotly.newPlot('timeline', [{",".join(traces_js)}], {layout});
</script>"""
    dest.write_text(_html_wrap("Event Timeline", body))
    print(f"  [viz] wrote {dest}")


# ===================================================================
# Visualization 2: DAM Channel Utilization Heatmap
# ===================================================================

def build_heatmap(out_dir: Path, dest: Path) -> None:
    df_path = hwsim_dir(out_dir) / "dfsim_trace.jsonl"
    if not df_path.exists():
        print("  [viz] skipping heatmap: no dfsim_trace.jsonl")
        return

    events = load_dfsim_trace(df_path)
    if not events:
        return

    channels = sorted({e["ch"] for e in events})
    max_tick = max(e["tick"] for e in events)

    grid: dict[int, dict[int, int]] = {ch: defaultdict(int) for ch in channels}
    for e in events:
        grid[e["ch"]][e["tick"]] += 1

    ch_labels = [str(ch) for ch in channels]
    ticks = list(range(max_tick + 1))
    z = []
    for ch in channels:
        row = [grid[ch].get(t, 0) for t in ticks]
        z.append(row)

    trace = json.dumps({
        "z": z, "x": ticks, "y": ch_labels,
        "type": "heatmap", "colorscale": "YlOrRd",
        "colorbar": {"title": "Events"},
    })
    layout = json.dumps({
        "title": "DAM Channel Utilization (dfsim)",
        "xaxis": {"title": "Tick"},
        "yaxis": {"title": "Channel ID", "type": "category"},
    })

    body = f"""<div id="heatmap" style="width:100%;height:600px"></div>
<script src="{PLOTLY_CDN}"></script>
<script>
Plotly.newPlot('heatmap', [{trace}], {layout});
</script>"""
    dest.write_text(_html_wrap("Channel Heatmap", body))
    print(f"  [viz] wrote {dest}")


# ===================================================================
# Visualization 3: Dataflow Waterfall
# ===================================================================

def build_waterfall(out_dir: Path, dest: Path) -> None:
    graph_path = hwsim_dir(out_dir) / "dfsim_graph.json"
    df_trace_path = hwsim_dir(out_dir) / "dfsim_trace.jsonl"
    if not graph_path.exists() or not df_trace_path.exists():
        print("  [viz] skipping waterfall: missing dfsim_graph.json or dfsim_trace.jsonl")
        return

    graph_data = load_dfsim_graph(graph_path)
    events = load_dfsim_trace(df_trace_path)

    ch_timing: dict[int, tuple[int, int]] = {}
    for e in events:
        ch = e["ch"]
        tick = e["tick"]
        if ch not in ch_timing:
            ch_timing[ch] = (tick, tick)
        else:
            mn, mx = ch_timing[ch]
            ch_timing[ch] = (min(mn, tick), max(mx, tick))

    nodes = graph_data.get("nodes", [])
    edges_raw = graph_data.get("edges", [])

    node_ids = []
    node_labels = []
    node_timing = []
    for n in nodes:
        nid = n["graph_node_id"]
        op = n["operator"]
        in_chs = n.get("in_channels", [])
        out_chs = n.get("out_channels", [])
        all_chs = in_chs + out_chs
        mn = min((ch_timing.get(c, (0, 0))[0] for c in all_chs), default=0)
        mx = max((ch_timing.get(c, (0, 0))[1] for c in all_chs), default=0)
        node_ids.append(nid)
        node_labels.append(f"{op} ({nid})")
        node_timing.append({"start": mn, "end": mx})

    edges_list = []
    ch_to_src: dict[int, int] = {}
    ch_to_dst: dict[int, int] = {}
    for n in nodes:
        nid = n["graph_node_id"]
        for ch in n.get("out_channels", []):
            ch_to_src[ch] = nid
        for ch in n.get("in_channels", []):
            ch_to_dst[ch] = nid

    seen_edges = set()
    for ch in set(ch_to_src.keys()) & set(ch_to_dst.keys()):
        src = ch_to_src[ch]
        dst = ch_to_dst[ch]
        key = (src, dst)
        if key not in seen_edges:
            seen_edges.add(key)
            timing = ch_timing.get(ch, {})
            edges_list.append({"source": src, "target": dst, "ch": ch})

    graph_json = json.dumps({"nodes": node_ids, "labels": node_labels,
                              "timing": node_timing, "edges": edges_list})

    body = f"""<div id="waterfall" style="width:100%;overflow-x:auto"></div>
<script src="{D3_CDN}"></script>
<script src="{DAGRE_CDN}"></script>
<script>
(function() {{
  var data = {graph_json};
  var svg = d3.select('#waterfall').append('svg')
    .attr('width', 960).attr('height', 600);
  var g = new dagreD3.graphlib.Graph().setGraph({{}}).setDefaultEdgeLabel(function(){{return {{}}}});

  data.nodes.forEach(function(id, i) {{
    var t = data.timing[i];
    var label = data.labels[i] + '\\n[' + t.start + ' – ' + t.end + ']';
    var w = Math.max(120, label.length * 7);
    g.setNode(id, {{label: label, width: w, height: 40,
      style: 'fill: hsl(' + (t.start * 10 % 360) + ', 60%, 80%); stroke: #333'}});
  }});

  data.edges.forEach(function(e) {{
    g.setEdge(e.source, e.target, {{label: 'ch ' + e.ch, style: 'stroke: #666; fill: none', arrowheadStyle: 'fill: #666'}});
  }});

  var render = new dagreD3.render();
  var svgGroup = svg.append('g');
  render(svgGroup, g);

  var graphWidth = g.graph().width + 40;
  var graphHeight = g.graph().height + 40;
  svg.attr('width', graphWidth).attr('height', graphHeight);
  svgGroup.attr('transform', 'translate(20,20)');
}})();
</script>"""
    dest.write_text(_html_wrap("Dataflow Waterfall", body))
    print(f"  [viz] wrote {dest}")


# ===================================================================
# Visualization 4: Cross-Simulator Roofline
# ===================================================================

_MATMUL_MAP_OPS = frozenset({"MatmulT", "Matmul"})


def _map_flops_per_tile(node: dict, tile_size: int) -> int:
    """FLOPs for one Map tile firing from ``map_ops`` in dfsim_graph.json.

    ``MatmulT`` / ``Matmul`` → 2·tile_size³ (MAC-style).  All other ops (``Mul``, ``Add``, …)
    → tile_size² each.  Fused chains sum per op.  Missing ``map_ops`` defaults to tile_size².
    """
    ops = node.get("map_ops")
    if not ops:
        return tile_size ** 2
    total = 0
    for op in ops:
        if op in _MATMUL_MAP_OPS:
            total += 2 * (tile_size ** 3)
        else:
            total += tile_size ** 2
    return total


def _dfsim_flops_per_tile(node: dict, tile_size: int) -> int:
    """FLOPs credited per compute firing (peak ceiling and achieved trace)."""
    op = node.get("operator", "")
    if op == "Map":
        return _map_flops_per_tile(node, tile_size)
    if op in ("Accum", "AccumBigTile"):
        return tile_size ** 2
    return 0


def _canonical_compute_input_ch(node: dict) -> int | None:
    """Input channel to count for achieved FLOPs (one credit per operator firing).

    Binary ops (Map, AccumBigTile) receive one Tile per input channel per firing;
    attributing full FLOPs on every input channel double-counts work.
    """
    ins = [int(c) for c in node.get("in_channels", [])]
    if not ins:
        return None
    return min(ins)


def _dfsim_roofline(graph_data: dict, events: list[dict]) -> dict:
    """Compute dfsim roofline parameters from graph + trace."""
    tile_size = get_dfsim_tile_size(graph_data)
    nodes = graph_data.get("nodes", [])

    ch_to_node: dict[int, dict] = {}
    for n in nodes:
        for ch in n.get("in_channels", []):
            ch_to_node[int(ch)] = n

    num_readers = 0
    peak_compute = 0
    for n in nodes:
        peak_compute += _dfsim_flops_per_tile(n, tile_size)
        if n.get("operator") == "AddressReader":
            num_readers += 1

    peak_bw = num_readers * (tile_size ** 2) * 2  # BF16 = 2 bytes/element

    total_flops = 0
    for e in events:
        ch = e.get("ch")
        if ch is None:
            continue
        msg = e.get("msg", {})
        if msg.get("kind") != "Tile":
            continue
        node = ch_to_node.get(int(ch))
        if node is None:
            continue
        flops = _dfsim_flops_per_tile(node, tile_size)
        if flops == 0:
            continue
        canon = _canonical_compute_input_ch(node)
        if canon is None or int(ch) != canon:
            continue
        total_flops += flops

    max_tick = max((e.get("tick", 0) for e in events), default=1)
    if max_tick == 0:
        max_tick = 1

    reader_out_chs: set[int] = set()
    writer_in_chs: set[int] = set()
    for n in nodes:
        if n["operator"] == "AddressReader":
            for ch in n.get("out_channels", []):
                reader_out_chs.add(int(ch))
        elif n["operator"] == "AddressWriter":
            for ch in n.get("in_channels", []):
                writer_in_chs.add(int(ch))

    total_read_bytes = 0
    total_write_bytes = 0
    for e in events:
        ch = e.get("ch")
        if ch is None or e.get("msg", {}).get("kind") != "Tile":
            continue
        if int(ch) in reader_out_chs:
            total_read_bytes += (tile_size ** 2) * 2
        if int(ch) in writer_in_chs:
            total_write_bytes += (tile_size ** 2) * 2

    total_off_chip_bytes = total_read_bytes + total_write_bytes

    achieved_flops_per_cycle = total_flops / max_tick if max_tick > 0 else 0
    oi = total_flops / total_off_chip_bytes if total_off_chip_bytes > 0 else float("inf")

    return {
        "name": "dfsim",
        "tile_size": tile_size,
        "peak_compute": peak_compute,
        "peak_bw": peak_bw,
        "total_flops": total_flops,
        "total_bytes": total_off_chip_bytes,
        "cycles": max_tick,
        "achieved": achieved_flops_per_cycle,
        "oi": oi,
    }


def _step_roofline(config: dict, golden: dict, sp_events: list[dict]) -> dict:
    """Compute step_perf roofline parameters."""
    compute_bw = get_compute_bw(config)
    ts = get_step_tile_sizes(config)
    m, k, n = ts["m"], ts["k"], ts["n"]

    # Must match scripts/build_and_simulate.py HBMConfig (step_perf sim).
    hbm_channels = 48
    addr_offset = 64
    init_interval = 2
    per_ch_bw = addr_offset / init_interval
    peak_hbm_bw = hbm_channels * per_ch_bw

    total_flops = 2 * m * k * n
    cycles = golden.get("cycles", 1)
    if cycles == 0:
        cycles = 1

    total_bytes_read = (m * k + k * n) * 2  # BF16
    total_bytes_write = m * n * 2
    total_bytes = total_bytes_read + total_bytes_write

    achieved = total_flops / cycles
    oi = total_flops / total_bytes if total_bytes > 0 else float("inf")

    return {
        "name": "step_perf",
        "tile_size": max(m, k, n),
        "peak_compute": compute_bw,
        "peak_bw": peak_hbm_bw,
        "total_flops": total_flops,
        "total_bytes": total_bytes,
        "cycles": cycles,
        "achieved": achieved,
        "oi": oi,
    }


def _elasticy_roofline(graph_data: dict, dfsim_events: list[dict],
                        el_events: list[dict]) -> dict:
    """Compute elasticy roofline from chip parameters + dfsim tile counts.

    Uses hardware_tile_size (from the compiler) for FLOPs accounting --
    the same tile size as dfsim.  Peak ceilings come from the full chip's
    architectural parameters; cycles come from the elasticy Bluesim trace.
    """
    tile_size = get_dfsim_tile_size(graph_data)

    grid_n = 4
    num_mmu = grid_n ** 2
    num_cu = grid_n ** 2
    num_pmus_x = grid_n
    num_pmus_y = 2 * grid_n + 1
    num_pmu = num_pmus_x * num_pmus_y

    # MMU matmul: 2·tile^3 FLOPs/cycle (same convention as dfsim Map); + one CU at tile^2.
    per_mmu_group = 2 * (tile_size ** 3) + tile_size ** 2
    per_cu_group = 2 * (tile_size ** 2)               # 2 CUs
    per_pmu_group = tile_size ** 2                     # 1 CU

    peak_compute = (num_mmu * per_mmu_group +
                    num_cu * per_cu_group +
                    num_pmu * per_pmu_group)

    offchip_read_refill = 2
    offchip_write_refill = 1
    ramulator_bits = 4096
    bytes_per_req = ramulator_bits // 8
    peak_read_bw = offchip_read_refill * bytes_per_req
    peak_write_bw = offchip_write_refill * bytes_per_req
    peak_bw = peak_read_bw + peak_write_bw

    nodes = graph_data.get("nodes", [])
    ch_to_node: dict[int, dict] = {}
    for n in nodes:
        for ch in n.get("in_channels", []):
            ch_to_node[int(ch)] = n

    total_flops = 0
    for e in dfsim_events:
        ch = e.get("ch")
        if ch is None:
            continue
        msg = e.get("msg", {})
        if msg.get("kind") != "Tile":
            continue
        node = ch_to_node.get(int(ch))
        if node is None:
            continue
        flops = _dfsim_flops_per_tile(node, tile_size)
        if flops == 0:
            continue
        canon = _canonical_compute_input_ch(node)
        if canon is None or int(ch) != canon:
            continue
        total_flops += flops

    max_cc = max((e["cc"] for e in el_events), default=1)
    if max_cc == 0:
        max_cc = 1

    reader_out_chs: set[int] = set()
    writer_in_chs: set[int] = set()
    for n in nodes:
        if n["operator"] == "AddressReader":
            for ch in n.get("out_channels", []):
                reader_out_chs.add(int(ch))
        if n["operator"] == "AddressWriter":
            for ch in n.get("in_channels", []):
                writer_in_chs.add(int(ch))

    read_bytes = 0
    write_bytes = 0
    for e in dfsim_events:
        ch = e.get("ch")
        if ch is None:
            continue
        if e.get("msg", {}).get("kind") != "Tile":
            continue
        if int(ch) in reader_out_chs:
            read_bytes += (tile_size ** 2) * 2
        if int(ch) in writer_in_chs:
            write_bytes += (tile_size ** 2) * 2
    total_bytes = read_bytes + write_bytes

    achieved = total_flops / max_cc
    oi = total_flops / total_bytes if total_bytes > 0 else float("inf")

    return {
        "name": "elasticy",
        "tile_size": tile_size,
        "peak_compute": peak_compute,
        "peak_bw": peak_bw,
        "total_flops": total_flops,
        "total_bytes": total_bytes,
        "cycles": max_cc,
        "achieved": achieved,
        "oi": oi,
    }


def build_roofline(out_dir: Path, dest: Path) -> None:
    config = load_step_config(out_dir)
    golden = load_golden(out_dir)

    graph_path = hwsim_dir(out_dir) / "dfsim_graph.json"
    graph_data = load_dfsim_graph(graph_path) if graph_path.exists() else {"nodes": [], "edges": []}

    df_path = hwsim_dir(out_dir) / "dfsim_trace.jsonl"
    df_events = load_dfsim_trace(df_path) if df_path.exists() else []

    el_path = hwsim_dir(out_dir) / "elasticy_bluesim.log"
    el_events = load_elasticy_log(el_path) if el_path.exists() else []

    sp_path = step_dir(out_dir) / "step_perf_aw_trace.jsonl"
    sp_events = load_step_perf_trace(sp_path) if sp_path.exists() else []

    simulators = []

    if golden:
        simulators.append(_step_roofline(config, golden, sp_events))

    if df_events:
        simulators.append(_dfsim_roofline(graph_data, df_events))

    if el_events:
        simulators.append(_elasticy_roofline(graph_data, df_events, el_events))

    if not simulators:
        print("  [viz] skipping roofline: no simulator data")
        return

    colors = {"step_perf": "#1f77b4", "dfsim": "#ff7f0e", "elasticy": "#2ca02c"}

    all_oi = [s["oi"] for s in simulators if s["oi"] != float("inf")]
    if not all_oi:
        print("  [viz] skipping roofline: no valid OI data")
        return

    oi_min = min(all_oi) / 4
    oi_max = max(all_oi) * 4
    for s in simulators:
        ridge = s["peak_compute"] / s["peak_bw"] if s["peak_bw"] > 0 else 1
        oi_max = max(oi_max, ridge * 4)
        oi_min = min(oi_min, ridge / 4)

    oi_min = max(oi_min, 0.01)

    traces_js = []
    annotations_js = []

    for sim in simulators:
        col = colors.get(sim["name"], "#999")
        pc = sim["peak_compute"]
        bw = sim["peak_bw"]
        ridge = pc / bw if bw > 0 else oi_max

        xs = []
        ys = []

        x = oi_min
        while x < ridge:
            xs.append(x)
            ys.append(bw * x)
            x *= 1.2
        xs.append(ridge)
        ys.append(pc)
        x = ridge * 1.2
        while x <= oi_max:
            xs.append(x)
            ys.append(pc)
            x *= 1.2

        traces_js.append(json.dumps({
            "x": xs, "y": ys, "mode": "lines",
            "name": f"{sim['name']} ceiling",
            "line": {"color": col, "width": 2, "dash": "dash"},
            "type": "scatter",
        }))

        if sim["oi"] != float("inf"):
            traces_js.append(json.dumps({
                "x": [sim["oi"]], "y": [sim["achieved"]],
                "mode": "markers+text",
                "name": f"{sim['name']} achieved",
                "marker": {"color": col, "size": 12, "symbol": "star"},
                "text": [f"{sim['name']}<br>{sim['achieved']:.1f} F/c"],
                "textposition": "top center",
                "type": "scatter",
            }))

    layout = json.dumps({
        "title": "Cross-Simulator Roofline Model",
        "xaxis": {"title": "Operational Intensity (FLOPs/byte)", "type": "log"},
        "yaxis": {"title": "Performance (FLOPs/cycle)", "type": "log"},
        "hovermode": "closest",
        "legend": {"x": 0.01, "y": 0.99},
    })

    table_rows = ""
    for sim in simulators:
        table_rows += f"""<tr>
  <td><b>{sim['name']}</b></td>
  <td>{sim['tile_size']}</td>
  <td>{sim['peak_compute']}</td>
  <td>{sim['peak_bw']:.0f}</td>
  <td>{sim['total_flops']:,}</td>
  <td>{sim['total_bytes']:,}</td>
  <td>{sim['cycles']}</td>
  <td>{sim['achieved']:.1f}</td>
  <td>{sim['oi']:.2f}</td>
</tr>"""

    body = f"""<div id="roofline" style="width:100%;height:600px"></div>
<script src="{PLOTLY_CDN}"></script>
<script>
Plotly.newPlot('roofline', [{",".join(traces_js)}], {layout});
</script>
<h3>Roofline Summary</h3>
<table border="1" cellpadding="6" cellspacing="0" style="border-collapse:collapse;font-size:14px">
<tr><th>Simulator</th><th>Tile Size</th><th>Peak Compute<br>(F/cycle)</th><th>Peak BW<br>(B/cycle)</th>
<th>Total FLOPs</th><th>Total Bytes</th><th>Cycles</th><th>Achieved<br>(F/cycle)</th><th>OI<br>(F/byte)</th></tr>
{table_rows}
</table>"""
    dest.write_text(_html_wrap("Roofline Model", body))
    print(f"  [viz] wrote {dest}")


# ===================================================================
# Main
# ===================================================================

def main() -> None:
    parser = argparse.ArgumentParser(description="Cross-simulator visualizations")
    parser.add_argument("--out-dir", type=Path, required=True,
                        help="Program output directory (e.g. example/out/tiny_linear)")
    args = parser.parse_args()

    out_dir: Path = args.out_dir
    viz_dir = analysis_dir(out_dir)
    viz_dir.mkdir(parents=True, exist_ok=True)

    print("[visualize] Generating cross-simulator visualizations …")

    build_timeline(out_dir, viz_dir / "timeline.html")
    build_heatmap(out_dir, viz_dir / "heatmap.html")
    build_waterfall(out_dir, viz_dir / "waterfall.html")
    build_roofline(out_dir, viz_dir / "roofline.html")

    print(f"[visualize] All visualizations → {viz_dir}/")


if __name__ == "__main__":
    main()
