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

dfsim roofline off-chip bytes count ``AddressReader``, ``AddressReaderRef``, and
``RandomAddressReader`` output tiles (plus ``AddressWriter`` inputs).

step_perf roofline uses the full program (``.pb`` + ``step_perf_graph.json`` +
``step_perf_trace.jsonl``): FLOPs and bytes are summed from trace tile events with
per-operator accounting from the protobuf (same scope as dfsim). Off-chip bytes
use BF16 (2 bytes/element), matching dfsim roofline convention. Peak compute is
the sum of each operator's ``compute_bw`` from the ``.pb`` graph.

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

from example_out_layout import analysis_dir, compiler_dir, step_dir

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
    r"\[(?:AW_TRACE|AW_END) CC:(\d+) file_path_id:(-?\d+) "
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
    return graph_data.get("physical_tile_size", 16)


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
    graph_path = compiler_dir(out_dir) / "dfsim_graph.json"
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

    df_path = compiler_dir(out_dir) / "dfsim_trace.jsonl"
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

    el_path = compiler_dir(out_dir) / "elasticy_bluesim.log"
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
    df_path = compiler_dir(out_dir) / "dfsim_trace.jsonl"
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
    graph_path = compiler_dir(out_dir) / "dfsim_graph.json"
    df_trace_path = compiler_dir(out_dir) / "dfsim_trace.jsonl"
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

# DF graph operators that emit off-chip tiles (see prepack_df_sim attach).
_DFSIM_OFFCHIP_READER_OPS = frozenset({
    "AddressReader",
    "AddressReaderRef",
    "RandomAddressReader",
    "IndexedRangeReader",
})


def _dfsim_offchip_reader_out_channels(nodes: list[dict]) -> set[int]:
    """Output DAM channels for all off-chip tile readers (achieved read bytes)."""
    chs: set[int] = set()
    for n in nodes:
        if n.get("operator") in _DFSIM_OFFCHIP_READER_OPS:
            for ch in n.get("out_channels", []) or []:
                chs.add(int(ch))
    return chs


def _dfsim_offchip_readers_per_context(nodes: list[dict]) -> dict[int, int]:
    """Count off-chip readers per ``context`` (phased peak BW)."""
    per_ctx: dict[int, int] = {}
    for n in nodes:
        if n.get("operator") not in _DFSIM_OFFCHIP_READER_OPS:
            continue
        ctx = n.get("context")
        if ctx is not None:
            per_ctx[ctx] = per_ctx.get(ctx, 0) + 1
    return per_ctx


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
    if op in ("Accum", "AccumLogicalTile"):
        return tile_size ** 2
    if op == "SystolicArray":
        n = node.get("n", 1)
        return 2 * (tile_size ** 3) * (n * n)
    return 0


def _channel_maps(nodes: list[dict]) -> tuple[dict[int, list[int]], dict[int, int]]:
    ch_to_consumers: dict[int, list[int]] = defaultdict(list)
    ch_to_producer: dict[int, int] = {}
    for n in nodes:
        gid = int(n["graph_node_id"])
        for c in n.get("in_channels") or []:
            ch_to_consumers[int(c)].append(gid)
        for c in n.get("out_channels") or []:
            ch_to_producer[int(c)] = gid
    return ch_to_consumers, ch_to_producer


def _node_activity_spans(
    nodes: list[dict], events: list[dict]
) -> dict[int, list[int | None]]:
    ch_to_consumers, ch_to_producer = _channel_maps(nodes)
    meta = {int(n["graph_node_id"]): n for n in nodes}
    span: dict[int, list[int | None]] = {gid: [None, None] for gid in meta}

    def touch(gid: int, tick: int) -> None:
        lo, hi = span[gid]
        span[gid][0] = tick if lo is None else min(lo, tick)
        span[gid][1] = tick if hi is None else max(hi, tick)

    for rec in events:
        if rec.get("msg", {}).get("kind") != "Tile":
            continue
        ch = int(rec["ch"])
        tick = int(rec["tick"])
        for gid in ch_to_consumers.get(ch, []):
            touch(gid, tick)
        prod = ch_to_producer.get(ch)
        if prod is not None:
            touch(prod, tick)
    return span


def _backfill_context_from_events(graph_data: dict, events: list[dict]) -> bool:
    """Infer ``context`` on nodes when missing (for max-per-phase roofline ceilings)."""
    nodes = graph_data.get("nodes", [])
    if any(n.get("context") is not None for n in nodes):
        return False
    if not events:
        return False

    spans = _node_activity_spans(nodes, events)
    systolic = [
        (int(n["graph_node_id"]), spans[int(n["graph_node_id"])][0])
        for n in nodes
        if n.get("operator") == "SystolicArray"
        and spans[int(n["graph_node_id"])][0] is not None
    ]
    if len(systolic) < 2:
        return False

    systolic.sort(key=lambda x: x[1])
    gaps = [
        systolic[i + 1][1] - systolic[i][1] for i in range(len(systolic) - 1)
    ]
    best_gap = max(gaps) if gaps else 0
    split_idx = len(systolic) - 1
    for i, gap in enumerate(gaps):
        if gap >= best_gap * 0.5:
            split_idx = i + 1
            break

    phase_ids = (1, 2)
    phase1_ends = [
        spans[gid][1]
        for gid, _ in systolic[:split_idx]
        if spans[gid][1] is not None
    ]
    phase2_starts = [
        spans[gid][0]
        for gid, _ in systolic[split_idx:]
        if spans[gid][0] is not None
    ]
    if phase1_ends and phase2_starts:
        threshold = (max(phase1_ends) + min(phase2_starts)) / 2.0
    else:
        threshold = float(systolic[split_idx][1])

    gid_to_node = {int(n["graph_node_id"]): n for n in nodes}
    for i, (gid, _) in enumerate(systolic):
        gid_to_node[gid]["context"] = phase_ids[0] if i < split_idx else phase_ids[1]

    for gid, n in gid_to_node.items():
        if n.get("context") is not None:
            continue
        lo, hi = spans[gid]
        if lo is None or hi is None:
            continue
        mid = (lo + hi) / 2.0
        n["context"] = phase_ids[0] if mid < threshold else phase_ids[1]

    graph_data["context_inferred"] = True
    return True


def _canonical_compute_input_ch(node: dict) -> int | None:
    """Input channel to count for achieved FLOPs (one credit per operator firing).

    Binary ops (Map, AccumLogicalTile) receive one Tile per input channel per firing;
    attributing full FLOPs on every input channel double-counts work.
    """
    ins = [int(c) for c in node.get("in_channels", [])]
    if not ins:
        return None
    return min(ins)


def _dfsim_peak_compute(graph_data: dict) -> tuple[int, int, bool, bool, dict[int, int]]:
    """Return (max_phase_peak, sum_all_nodes_peak, has_phases, inferred, per_ctx)."""
    tile_size = get_dfsim_tile_size(graph_data)
    nodes = graph_data.get("nodes", [])

    peak_sum = 0
    per_ctx: dict[int, int] = {}
    for n in nodes:
        fpt = _dfsim_flops_per_tile(n, tile_size)
        peak_sum += fpt
        ctx = n.get("context")
        if ctx is not None and fpt:
            per_ctx[ctx] = per_ctx.get(ctx, 0) + fpt

    has_phases = bool(per_ctx)
    inferred = bool(graph_data.get("context_inferred"))
    peak = max(per_ctx.values(), default=peak_sum) if has_phases else peak_sum
    return peak, peak_sum, has_phases, inferred, per_ctx


def _dfsim_roofline(graph_data: dict, events: list[dict]) -> dict:
    """Compute dfsim roofline parameters from graph + trace."""
    context_inferred = _backfill_context_from_events(graph_data, events)
    tile_size = get_dfsim_tile_size(graph_data)
    nodes = graph_data.get("nodes", [])

    ch_to_node: dict[int, dict] = {}
    for n in nodes:
        for ch in n.get("in_channels", []):
            ch_to_node[int(ch)] = n

    peak_compute, peak_compute_sum, has_phases, _, per_ctx = _dfsim_peak_compute(
        graph_data
    )

    per_ctx_readers = _dfsim_offchip_readers_per_context(nodes)
    num_readers = sum(
        1 for n in nodes if n.get("operator") in _DFSIM_OFFCHIP_READER_OPS
    )
    bytes_per_tile = (tile_size ** 2) * 2  # BF16

    if has_phases and per_ctx_readers:
        peak_bw = max(per_ctx_readers.values()) * bytes_per_tile
    else:
        peak_bw = num_readers * bytes_per_tile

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

    reader_out_chs = _dfsim_offchip_reader_out_channels(nodes)
    writer_in_chs: set[int] = set()
    for n in nodes:
        if n["operator"] in ("AddressWriter", "IndexedRangeWriter"):
            for ch in n.get("in_channels", []) or []:
                writer_in_chs.add(int(ch))

    total_read_bytes = 0
    total_write_bytes = 0
    for e in events:
        ch = e.get("ch")
        if ch is None or e.get("msg", {}).get("kind") != "Tile":
            continue
        if int(ch) in reader_out_chs:
            total_read_bytes += bytes_per_tile
        if int(ch) in writer_in_chs:
            total_write_bytes += bytes_per_tile

    total_off_chip_bytes = total_read_bytes + total_write_bytes

    achieved_flops_per_cycle = total_flops / max_tick if max_tick > 0 else 0
    oi = total_flops / total_off_chip_bytes if total_off_chip_bytes > 0 else float("inf")
    utilization = (
        (achieved_flops_per_cycle / peak_compute * 100.0) if peak_compute > 0 else 0.0
    )

    if has_phases:
        name = "dfsim (phased, inferred)" if context_inferred else "dfsim (phased)"
    else:
        name = "dfsim"

    return {
        "name": name,
        "sim_key": "dfsim",
        "tile_size": tile_size,
        "peak_compute": peak_compute,
        "peak_compute_sum": peak_compute_sum,
        "peak_bw": peak_bw,
        "total_flops": total_flops,
        "total_bytes": total_off_chip_bytes,
        "cycles": max_tick,
        "achieved": achieved_flops_per_cycle,
        "oi": oi,
        "phased": has_phases,
        "utilization_pct": utilization,
        "per_ctx_compute": per_ctx,
    }


_STEP_PROTO_DIR = REPO_ROOT / "step_tl" / "src" / "proto"
_STEP_OFFCHIP_LOAD_OPS = frozenset({"LinearOffChipLoad", "LinearOffChipLoadRef"})
_STEP_COMPUTE_OPS = frozenset({
    "BinaryMapAccum",
    "UnaryMap",
    "BinaryMap",
    "Accum",
})

# Roofline byte accounting (aligned with dfsim BF16 tiles, not IR f32 elem size).
_STEP_ROOFLINE_BYTES_PER_ELEM = 2


def _ensure_step_proto() -> None:
    if not (_STEP_PROTO_DIR / "graph_pb2.py").is_file():
        raise FileNotFoundError(
            f"step_tl proto missing at {_STEP_PROTO_DIR}; run: make step-tl-proto"
        )
    s = str(_STEP_PROTO_DIR)
    if s not in sys.path:
        sys.path.insert(0, s)


def _f32_static_tile_shape(dtype_msg) -> tuple[int, int]:
    """Element tile (M, N) from ``DataType`` protobuf (``f32`` oneof)."""
    if dtype_msg.HasField("f32"):
        d = dtype_msg.f32
        return int(d.row_static), int(d.col_static)
    if dtype_msg.HasField("f16"):
        d = dtype_msg.f16
        return int(d.row_static), int(d.col_static)
    return 0, 0


def _step_bytes_per_tile(dtype_msg) -> int:
    """Bytes per off-chip tile (BF16 for roofline; shape from protobuf)."""
    m, n = _f32_static_tile_shape(dtype_msg)
    return m * n * _STEP_ROOFLINE_BYTES_PER_ELEM


def _step_peak_compute_bw(pg) -> int:
    """Peak compute (FLOPs/cycle): sum of ``compute_bw`` on all graph operators."""
    total = 0
    for op in pg.operators:
        t = op.WhichOneof("op_type")
        if not t:
            continue
        inner = getattr(op, t)
        if "compute_bw" not in inner.DESCRIPTOR.fields_by_name:
            continue
        total += int(inner.compute_bw)
    return total


def _step_flops_per_tile_firing(op) -> int:
    """FLOPs for one tile firing; matches step_perf map / map_accum / accum functions."""
    t = op.WhichOneof("op_type")
    if t == "binarymap_accum":
        inner = op.binarymap_accum
        m, k = _f32_static_tile_shape(inner.dtype_a)
        if inner.HasField("func") and inner.func.HasField("matmul"):
            wt = inner.func.matmul.weight_transposed
            if wt:
                n = _f32_static_tile_shape(inner.dtype_b)[0]
            else:
                n = _f32_static_tile_shape(inner.dtype_b)[1]
            return 2 * m * k * n
        out_m, out_n = _f32_static_tile_shape(inner.dtype_a)
        return out_m * out_n
    if t in ("unarymap", "binarymap", "accum"):
        inner = getattr(op, t)
        m, n = _f32_static_tile_shape(inner.dtype_a)
        return m * n
    return 0


def _step_bytes_per_tile_offchip(op) -> int:
    """Bytes moved per off-chip tile for load / store operators."""
    t = op.WhichOneof("op_type")
    if t == "linear_off_chip_load":
        return _step_bytes_per_tile(op.linear_off_chip_load.dtype)
    if t == "linear_off_chip_load_ref":
        return _step_bytes_per_tile(op.linear_off_chip_load_ref.dtype)
    if t == "off_chip_store":
        return _step_bytes_per_tile(op.off_chip_store.dtype)
    return 0


def load_step_perf_graph(path: Path) -> dict:
    return json.loads(path.read_text())


def _step_pb_path(step_root: Path, config: dict) -> Path | None:
    stem = config.get("stem") or config.get("program")
    if stem:
        candidate = step_root / f"{stem}.pb"
        if candidate.is_file():
            return candidate
    for pb in sorted(step_root.glob("*.pb")):
        return pb
    return None


def _step_roofline_from_trace(
    config: dict,
    golden: dict,
    graph_data: dict,
    events: list[dict],
    pb_path: Path,
) -> dict:
    """Full-graph roofline from step_perf trace + protobuf tile metadata."""
    _ensure_step_proto()
    from graph_pb2 import ProgramGraph  # noqa: PLC0415

    pg = ProgramGraph()
    pg.ParseFromString(pb_path.read_bytes())
    peak_compute = _step_peak_compute_bw(pg)
    if peak_compute == 0:
        peak_compute = get_compute_bw(config)

    flops_by_gid = {int(op.id): _step_flops_per_tile_firing(op) for op in pg.operators}
    bytes_by_gid = {int(op.id): _step_bytes_per_tile_offchip(op) for op in pg.operators}

    nodes = graph_data.get("nodes", [])
    ch_to_node: dict[int, dict] = {}
    for n in nodes:
        for ch in n.get("in_channels", []) or []:
            ch_to_node[int(ch)] = n

    load_out_chs: set[int] = set()
    store_in_chs: set[int] = set()
    ch_bytes: dict[int, int] = {}
    for n in nodes:
        gid = int(n["graph_node_id"])
        op_name = n.get("operator", "")
        bpt = bytes_by_gid.get(gid, 0)
        if op_name in _STEP_OFFCHIP_LOAD_OPS:
            for ch in n.get("out_channels", []) or []:
                c = int(ch)
                load_out_chs.add(c)
                ch_bytes[c] = bpt
        elif op_name == "OffChipStore" and bpt:
            for ch in n.get("in_channels", []) or []:
                c = int(ch)
                store_in_chs.add(c)
                ch_bytes[c] = bpt

    hbm_channels = 48
    addr_offset = 64
    init_interval = 2
    peak_hbm_bw = hbm_channels * (addr_offset / init_interval)
    # Memory roof uses chip HBM peak (same as legacy step_perf roofline).
    peak_bw = peak_hbm_bw

    total_flops = 0
    max_tile_dim = 0
    for e in events:
        if e.get("dir") != "send":
            continue
        msg = e.get("msg", {})
        if msg.get("kind") != "Tile":
            continue
        ch = e.get("ch")
        if ch is None:
            continue
        node = ch_to_node.get(int(ch))
        if node is None or node.get("operator") not in _STEP_COMPUTE_OPS:
            continue
        gid = int(node["graph_node_id"])
        flops = flops_by_gid.get(gid, 0)
        if flops == 0:
            continue
        canon = _canonical_compute_input_ch(node)
        if canon is None or int(ch) != canon:
            continue
        total_flops += flops
        for pb_op in pg.operators:
            if int(pb_op.id) != gid:
                continue
            inner = getattr(pb_op, pb_op.WhichOneof("op_type"))
            m, n = _f32_static_tile_shape(inner.dtype_a)
            max_tile_dim = max(max_tile_dim, m, n)
            break

    read_bytes = 0
    write_bytes = 0
    for e in events:
        if e.get("dir") != "send":
            continue
        if e.get("msg", {}).get("kind") != "Tile":
            continue
        ch = e.get("ch")
        if ch is None:
            continue
        c = int(ch)
        bpt = ch_bytes.get(c, 0)
        if not bpt:
            continue
        if c in load_out_chs:
            read_bytes += bpt
        if c in store_in_chs:
            write_bytes += bpt
    total_bytes = read_bytes + write_bytes

    max_tick = max((int(e.get("tick", 0)) for e in events), default=1)
    if max_tick == 0:
        max_tick = 1
    cycles = golden.get("cycles", max_tick)
    if cycles == 0:
        cycles = 1

    achieved = total_flops / cycles
    oi = total_flops / total_bytes if total_bytes > 0 else float("inf")
    utilization = (
        (achieved / peak_compute * 100.0) if peak_compute > 0 else 0.0
    )

    return {
        "name": "step_perf",
        "sim_key": "step_perf",
        "tile_size": max_tile_dim or get_dfsim_tile_size({}),
        "peak_compute": peak_compute,
        "peak_bw": peak_bw,
        "total_flops": total_flops,
        "total_bytes": total_bytes,
        "cycles": cycles,
        "achieved": achieved,
        "oi": oi,
        "utilization_pct": utilization,
    }


def _step_roofline_legacy(config: dict, golden: dict) -> dict:
    """Fallback: first BinaryMapAccum GEMM closed form (deprecated)."""
    compute_bw = get_compute_bw(config)
    ts = get_step_tile_sizes(config)
    m, k, n = ts["m"], ts["k"], ts["n"]

    hbm_channels = 48
    addr_offset = 64
    init_interval = 2
    peak_hbm_bw = hbm_channels * (addr_offset / init_interval)

    total_flops = 2 * m * k * n
    cycles = golden.get("cycles", 1) or 1
    total_bytes = (m * k + k * n + m * n) * 2
    achieved = total_flops / cycles
    oi = total_flops / total_bytes if total_bytes > 0 else float("inf")
    utilization = (achieved / compute_bw * 100.0) if compute_bw > 0 else 0.0

    return {
        "name": "step_perf (legacy)",
        "sim_key": "step_perf",
        "tile_size": max(m, k, n),
        "peak_compute": compute_bw,
        "peak_bw": peak_hbm_bw,
        "total_flops": total_flops,
        "total_bytes": total_bytes,
        "cycles": cycles,
        "achieved": achieved,
        "oi": oi,
        "utilization_pct": utilization,
    }


def _step_roofline(
    config: dict, golden: dict, sp_events: list[dict], out_dir: Path
) -> dict:
    """Compute step_perf roofline parameters."""
    step_root = step_dir(out_dir)
    graph_path = step_root / "step_perf_graph.json"
    trace_path = step_root / "step_perf_trace.jsonl"
    pb_path = _step_pb_path(step_root, config)

    if graph_path.is_file() and trace_path.is_file() and pb_path is not None:
        try:
            return _step_roofline_from_trace(
                config,
                golden,
                load_step_perf_graph(graph_path),
                load_step_perf_trace(trace_path),
                pb_path,
            )
        except FileNotFoundError as exc:
            print(f"  [viz] step_perf full-graph roofline skipped: {exc}")

    return _step_roofline_legacy(config, golden)


def _elasticy_roofline(graph_data: dict, dfsim_events: list[dict],
                        el_events: list[dict]) -> dict:
    """Compute elasticy roofline from chip parameters + dfsim tile counts.

    Uses physical_tile_size (from the compiler) for FLOPs accounting --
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

    reader_out_chs = _dfsim_offchip_reader_out_channels(nodes)
    writer_in_chs: set[int] = set()
    for n in nodes:
        if n["operator"] in ("AddressWriter", "IndexedRangeWriter"):
            for ch in n.get("in_channels", []) or []:
                writer_in_chs.add(int(ch))

    bytes_per_tile = (tile_size ** 2) * 2
    read_bytes = 0
    write_bytes = 0
    for e in dfsim_events:
        ch = e.get("ch")
        if ch is None:
            continue
        if e.get("msg", {}).get("kind") != "Tile":
            continue
        if int(ch) in reader_out_chs:
            read_bytes += bytes_per_tile
        if int(ch) in writer_in_chs:
            write_bytes += bytes_per_tile
    total_bytes = read_bytes + write_bytes

    achieved = total_flops / max_cc
    oi = total_flops / total_bytes if total_bytes > 0 else float("inf")
    utilization = (achieved / peak_compute * 100.0) if peak_compute > 0 else 0.0

    return {
        "name": "elasticy",
        "sim_key": "elasticy",
        "tile_size": tile_size,
        "peak_compute": peak_compute,
        "peak_bw": peak_bw,
        "total_flops": total_flops,
        "total_bytes": total_bytes,
        "cycles": max_cc,
        "achieved": achieved,
        "oi": oi,
        "utilization_pct": utilization,
    }


_ROOFLINE_COLORS = {"step_perf": "#1f77b4", "dfsim": "#ff7f0e", "elasticy": "#2ca02c"}


def _roofline_sim_color(name: str) -> str:
    if name.startswith("step_perf"):
        return _ROOFLINE_COLORS["step_perf"]
    if name.startswith("dfsim"):
        return _ROOFLINE_COLORS["dfsim"]
    if name.startswith("elasticy"):
        return _ROOFLINE_COLORS["elasticy"]
    return "#999"


def _roofline_ceiling_xy(
    peak_compute: float, peak_bw: float, oi_min: float, oi_max: float
) -> tuple[list[float], list[float]]:
    ridge = peak_compute / peak_bw if peak_bw > 0 else oi_max
    xs: list[float] = []
    ys: list[float] = []
    x = oi_min
    while x < ridge:
        xs.append(x)
        ys.append(peak_bw * x)
        x *= 1.2
    xs.append(ridge)
    ys.append(peak_compute)
    x = ridge * 1.2
    while x <= oi_max:
        xs.append(x)
        ys.append(peak_compute)
        x *= 1.2
    return xs, ys


def _roofline_trace_pair(
    sim: dict, oi_min: float, oi_max: float
) -> list[dict]:
    col = _roofline_sim_color(sim["name"])
    xs, ys = _roofline_ceiling_xy(sim["peak_compute"], sim["peak_bw"], oi_min, oi_max)
    traces = [{
        "x": xs, "y": ys, "mode": "lines",
        "name": f"{sim['name']} ceiling",
        "line": {"color": col, "width": 2, "dash": "dash"},
        "type": "scatter",
    }]
    if sim["oi"] != float("inf"):
        traces.append({
            "x": [sim["oi"]], "y": [sim["achieved"]],
            "mode": "markers+text",
            "name": f"{sim['name']} achieved",
            "marker": {"color": col, "size": 12, "symbol": "star"},
            "text": [f"{sim['name']}<br>{sim['achieved']:.1f} F/c"],
            "textposition": "top center",
            "type": "scatter",
        })
    return traces


def _roofline_table_row(sim: dict) -> str:
    peak_cell = f"{sim['peak_compute']}"
    if sim.get("phased") and sim.get("peak_compute_sum"):
        peak_cell += (
            f"<br><span style=\"font-size:11px;color:#666\">"
            f"(sum all nodes: {sim['peak_compute_sum']})</span>"
        )
    util_cell = (
        f"{sim['utilization_pct']:.1f}%"
        if sim.get("utilization_pct") is not None
        else ""
    )
    oi_cell = f"{sim['oi']:.2f}" if sim["oi"] != float("inf") else "∞"
    return f"""<tr data-sim-key="{sim.get('sim_key', '')}">
  <td><b>{sim['name']}</b></td>
  <td>{sim['tile_size']}</td>
  <td>{peak_cell}</td>
  <td>{sim['peak_bw']:.0f}</td>
  <td>{sim['total_flops']:,}</td>
  <td>{sim['total_bytes']:,}</td>
  <td>{sim['cycles']}</td>
  <td>{sim['achieved']:.1f}</td>
  <td>{util_cell}</td>
  <td>{oi_cell}</td>
</tr>"""


def _serialize_roofline_payload(
    simulators: list[dict], oi_min: float, oi_max: float
) -> dict:
    payload_sims = []
    for sim in simulators:
        payload_sims.append({
            "name": sim["name"],
            "sim_key": sim.get("sim_key", ""),
            "tile_size": sim["tile_size"],
            "peak_compute": sim["peak_compute"],
            "peak_compute_sum": sim.get("peak_compute_sum"),
            "peak_bw": sim["peak_bw"],
            "total_flops": sim["total_flops"],
            "total_bytes": sim["total_bytes"],
            "cycles": sim["cycles"],
            "achieved": sim["achieved"],
            "oi": None if sim["oi"] == float("inf") else sim["oi"],
            "utilization_pct": sim.get("utilization_pct"),
            "phased": sim.get("phased", False),
        })
    return {
        "simulators": payload_sims,
        "oi_min": oi_min,
        "oi_max": oi_max,
        "colors": _ROOFLINE_COLORS,
    }


def build_roofline(out_dir: Path, dest: Path) -> None:
    config = load_step_config(out_dir)
    golden = load_golden(out_dir)

    graph_path = compiler_dir(out_dir) / "dfsim_graph.json"
    graph_data = load_dfsim_graph(graph_path) if graph_path.exists() else {"nodes": [], "edges": []}

    df_path = compiler_dir(out_dir) / "dfsim_trace.jsonl"
    df_events = load_dfsim_trace(df_path) if df_path.exists() else []

    el_path = compiler_dir(out_dir) / "elasticy_bluesim.log"
    el_events = load_elasticy_log(el_path) if el_path.exists() else []

    sp_path = step_dir(out_dir) / "step_perf_aw_trace.jsonl"
    sp_events = load_step_perf_trace(sp_path) if sp_path.exists() else []

    simulators = []

    if golden:
        simulators.append(_step_roofline(config, golden, sp_events, out_dir))

    if df_events:
        simulators.append(_dfsim_roofline(graph_data, df_events))

    if el_events:
        simulators.append(_elasticy_roofline(graph_data, df_events, el_events))

    if not simulators:
        print("  [viz] skipping roofline: no simulator data")
        return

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

    traces: list[dict] = []
    for sim in simulators:
        traces.extend(_roofline_trace_pair(sim, oi_min, oi_max))

    layout = {
        "title": "Cross-Simulator Roofline Model",
        "xaxis": {"title": "Operational Intensity (FLOPs/byte)", "type": "log"},
        "yaxis": {"title": "Performance (FLOPs/cycle)", "type": "log"},
        "hovermode": "closest",
        "legend": {"x": 0.01, "y": 0.99},
    }

    table_rows = ""
    for sim in simulators:
        table_rows += _roofline_table_row(sim)

    payload = _serialize_roofline_payload(simulators, oi_min, oi_max)
    payload_json = json.dumps(payload)

    sim_checks = []
    sim_labels = {"step_perf": "step_perf", "dfsim": "dfsim", "elasticy": "elasticy"}
    for sim in simulators:
        key = sim.get("sim_key", "")
        label = sim_labels.get(key, sim["name"])
        color = _ROOFLINE_COLORS.get(key, "#999")
        sim_checks.append(
            f'<label class="sim-toggle">'
            f'<input type="checkbox" class="sim-cb" data-sim-key="{key}" checked> '
            f'<span class="sim-swatch" style="background:{color}"></span>'
            f'<span>{label}</span>'
            f"</label>"
        )
    sim_panel = f"""
<div class="sim-panel">
  <span class="sim-panel-label">Show simulators:</span>
  {"".join(sim_checks)}
</div>"""

    body = f"""{sim_panel}
<div id="roofline" style="width:100%;height:600px"></div>
<script src="{PLOTLY_CDN}"></script>
<script>
const ROOFLINE = {payload_json};

function simColor(name) {{
  if (name.startsWith('step_perf')) return ROOFLINE.colors.step_perf;
  if (name.startsWith('dfsim')) return ROOFLINE.colors.dfsim;
  if (name.startsWith('elasticy')) return ROOFLINE.colors.elasticy;
  return '#999';
}}

function selectedSimKeys() {{
  return new Set(
    Array.from(document.querySelectorAll('.sim-cb:checked')).map(el => el.dataset.simKey)
  );
}}

function ceilingXY(peakCompute, peakBw, oiMin, oiMax) {{
  const ridge = peakBw > 0 ? peakCompute / peakBw : oiMax;
  const xs = [], ys = [];
  let x = oiMin;
  while (x < ridge) {{
    xs.push(x);
    ys.push(peakBw * x);
    x *= 1.2;
  }}
  xs.push(ridge);
  ys.push(peakCompute);
  x = ridge * 1.2;
  while (x <= oiMax) {{
    xs.push(x);
    ys.push(peakCompute);
    x *= 1.2;
  }}
  return {{xs, ys}};
}}

function buildTraces() {{
  const selected = selectedSimKeys();
  const traces = [];
  ROOFLINE.simulators.forEach(sim => {{
    if (!selected.has(sim.sim_key)) return;
    const col = simColor(sim.name);
    const {{xs, ys}} = ceilingXY(sim.peak_compute, sim.peak_bw, ROOFLINE.oi_min, ROOFLINE.oi_max);
    traces.push({{
      x: xs, y: ys, mode: 'lines',
      name: sim.name + ' ceiling',
      line: {{color: col, width: 2, dash: 'dash'}},
      type: 'scatter',
    }});
    if (sim.oi != null && isFinite(sim.oi)) {{
      traces.push({{
        x: [sim.oi], y: [sim.achieved],
        mode: 'markers+text',
        name: sim.name + ' achieved',
        marker: {{color: col, size: 12, symbol: 'star'}},
        text: [sim.name + '<br>' + sim.achieved.toFixed(1) + ' F/c'],
        textposition: 'top center',
        type: 'scatter',
      }});
    }}
  }});
  return traces;
}}

function refreshRoofline() {{
  const selected = selectedSimKeys();
  Plotly.react('roofline', buildTraces(), {{
    title: 'Cross-Simulator Roofline Model',
    xaxis: {{title: 'Operational Intensity (FLOPs/byte)', type: 'log'}},
    yaxis: {{title: 'Performance (FLOPs/cycle)', type: 'log'}},
    hovermode: 'closest',
    legend: {{x: 0.01, y: 0.99}},
  }});
  document.querySelectorAll('#summary-table tr[data-sim-key]').forEach(row => {{
    row.style.display = selected.has(row.dataset.simKey) ? '' : 'none';
  }});
}}

Plotly.newPlot('roofline', {json.dumps(traces)}, {json.dumps(layout)});
document.querySelectorAll('.sim-cb').forEach(cb => {{
  cb.addEventListener('change', refreshRoofline);
}});
</script>
<style>
.sim-panel {{
  display:flex; flex-wrap:wrap; align-items:center; gap:12px 20px;
  margin-bottom:14px; padding:10px 12px;
  border:1px solid #ddd; border-radius:6px; background:#fff;
}}
.sim-panel-label {{ font-weight:600; font-size:14px; }}
.sim-toggle {{
  display:inline-flex; align-items:center; gap:6px;
  font-size:14px; cursor:pointer;
}}
.sim-swatch {{
  width:14px; height:14px; border-radius:3px; border:1px solid #999;
}}
</style>
<h3>Roofline Summary</h3>
<table id="summary-table" border="1" cellpadding="6" cellspacing="0" style="border-collapse:collapse;font-size:14px">
<tr><th>Simulator</th><th>Tile Size</th><th>Peak Compute<br>(F/cycle)</th><th>Peak BW<br>(B/cycle)</th>
<th>Total FLOPs</th><th>Total Bytes</th><th>Cycles</th><th>Achieved<br>(F/cycle)</th><th>Util vs peak</th><th>OI<br>(F/byte)</th></tr>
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
