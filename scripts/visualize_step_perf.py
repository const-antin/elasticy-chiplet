#!/usr/bin/env python3
"""Visualize step_perf golden simulation: STeP IR DAG + AW trace overlay.

Builds a graph from the compiled ``.pb`` (same dagre layout as ``rustsim/tools/visualize_df_sim.py``)
and overlays ``step_perf_aw_trace.jsonl`` on OffChipStore (and related) sink nodes.

Usage:
  python3 scripts/visualize_step_perf.py --out-dir example/out/elasticy_attention_layernorm
  python3 scripts/visualize_step_perf.py --pb step/foo.pb --trace step/step_perf_aw_trace.jsonl -o step/step_perf_viz.html

Requires ``make step-tl-proto`` (``step_tl/src/proto/graph_pb2.py``).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any

_scripts = Path(__file__).resolve().parent
_repo = _scripts.parent
if str(_scripts) not in sys.path:
    sys.path.insert(0, str(_scripts))

from example_out_layout import step_dir  # noqa: E402

_rustsim_tools = _repo / "rustsim" / "tools"
if str(_rustsim_tools) not in sys.path:
    sys.path.insert(0, str(_rustsim_tools))

from visualize_df_sim import (  # noqa: E402
    build_dag,
    generate_html,
    load_trace_jsonl,
    merge_trace,
)

_PROTO_DIR = _repo / "step_tl" / "src" / "proto"

# (producer field, optional stream index field) on inner op messages
_INPUT_EDGE_FIELDS = (
    ("input_id", "stream_idx"),
    ("input_id1", "stream_idx1"),
    ("input_id2", "stream_idx2"),
    ("ref_id", "ref_stream_idx"),
    ("control_id", "control_stream_idx"),
    ("idx_id", "idx_stream_idx"),
    ("seq_len_id", "seq_len_stream_idx"),
    ("raddr_id", "raddr_stream_idx"),
    ("pulse_in_id", None),
    ("addr_in_id", None),
    ("input_data_id", None),
    ("input_addr_id", None),
)

_MULTI_OUT_OPS = frozenset({"broadcast", "flat_partition", "parallelize"})

_TRACE_JSON_RE = re.compile(r"^\s*\{.*\}\s*$")


def _ensure_proto() -> None:
    if not (_PROTO_DIR / "graph_pb2.py").is_file():
        print(
            "error: step_tl/src/proto/graph_pb2.py missing; run: make step-tl-proto",
            file=sys.stderr,
        )
        sys.exit(1)
    s = str(_PROTO_DIR)
    if s not in sys.path:
        sys.path.insert(0, s)


def _op_display_name(op_type: str | None) -> str:
    if not op_type:
        return "Unknown"
    parts = op_type.split("_")
    return "".join(p[:1].upper() + p[1:] for p in parts)


def _optional_uint(inner: Any, field: str | None) -> int:
    if field is None:
        return 0
    desc = inner.DESCRIPTOR.fields_by_name.get(field)
    if desc is None:
        return 0
    if getattr(desc, "has_presence", False) and not inner.HasField(field):
        return 0
    return int(getattr(inner, field))


def _extract_inputs(inner: Any, op_type: str, self_id: int) -> list[tuple[int, int]]:
    inputs: list[tuple[int, int]] = []
    if op_type == "flat_reassemble":
        for i, src_id in enumerate(inner.input_id_list):
            sid = 0
            if i < len(inner.input_stream_idx_list):
                sid = int(inner.input_stream_idx_list[i])
                if sid < 0:
                    sid = 0
            inputs.append((int(src_id), sid))
        if inner.control_id:
            inputs.append((int(inner.control_id), _optional_uint(inner, "control_stream_idx")))
        return inputs

    for id_field, stream_field in _INPUT_EDGE_FIELDS:
        if id_field not in inner.DESCRIPTOR.fields_by_name:
            continue
        src_id = int(getattr(inner, id_field))
        stream_idx = _optional_uint(inner, stream_field) if stream_field else 0
        inputs.append((src_id, stream_idx))
    return inputs


def _count_outputs(op: Any, inner: Any, op_type: str) -> int:
    if op_type in _MULTI_OUT_OPS:
        return max(1, int(inner.num_consumers))
    n = len(op.out_stream_shape)
    return max(1, n)


def load_graph_json(path: Path) -> list[dict] | None:
    """Load nodes from Rust ``step_perf_graph.json`` (channel ids match the trace)."""
    if not path.is_file():
        return None
    doc = json.loads(path.read_text())
    nodes = doc.get("nodes")
    if not isinstance(nodes, list):
        return None
    return nodes


def program_graph_to_nodes(pb_path: Path) -> list[dict]:
    """Convert ``ProgramGraph`` protobuf to visualize_df_sim node list."""
    _ensure_proto()
    from graph_pb2 import ProgramGraph  # noqa: PLC0415

    graph = ProgramGraph()
    graph.ParseFromString(pb_path.read_bytes())

    ops = list(graph.operators)
    ops_by_id = {int(op.id): op for op in ops}

    # (producer_id, stream_idx) -> synthetic channel id
    stream_ch: dict[tuple[int, int], int] = {}
    next_ch = 1

    def ch_for(producer_id: int, stream_idx: int) -> int:
        nonlocal next_ch
        key = (producer_id, stream_idx)
        if key not in stream_ch:
            stream_ch[key] = next_ch
            next_ch += 1
        return stream_ch[key]

    nodes: list[dict] = []
    for i, op in enumerate(ops):
        op_type = op.WhichOneof("op_type")
        inner = getattr(op, op_type) if op_type else None
        op_id = int(op.id)
        display = _op_display_name(op_type)

        in_channels: list[int] = []
        if inner is not None:
            for src_id, stream_idx in _extract_inputs(inner, op_type or "", op_id):
                if src_id not in ops_by_id:
                    continue
                in_channels.append(ch_for(src_id, stream_idx))

        out_channels: list[int] = []
        if inner is not None and op_type:
            n_out = _count_outputs(op, inner, op_type)
            for s in range(n_out):
                out_channels.append(ch_for(op_id, s))

        node: dict[str, Any] = {
            "graph_node_id": op_id,
            "operator": display,
            "name": op.name or "",
            "in_channels": in_channels,
            "out_channels": out_channels,
        }

        if op_type in ("off_chip_store", "random_off_chip_store", "dyn_off_chip_store"):
            node["file_path_id"] = op_id
            shape = list(getattr(inner, "tensor_shape_tiled", []))
            if shape:
                node["tensor_shape_tiled"] = [str(x) for x in shape]
            store_path = getattr(inner, "store_path", None) or ""
            if store_path:
                node["store_path"] = store_path

        if op_type in ("linear_off_chip_load", "random_off_chip_load", "dyn_linear_off_chip_load"):
            shape = list(getattr(inner, "tensor_shape_tiled", []))
            if shape:
                node["tensor_shape_tiled"] = [str(x) for x in shape]

        nodes.append(node)

    return nodes


def load_step_perf_trace_jsonl(path: Path) -> list[dict]:
    """Return dfsim-style send records keyed by synthetic inbound channel."""
    recs: list[dict] = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or not _TRACE_JSON_RE.match(line):
                continue
            try:
                o = json.loads(line)
            except json.JSONDecodeError:
                continue
            if o.get("kind") != "aw_write":
                continue
            fpid = int(o.get("file_path_id", o.get("id", -1)))
            cycle = int(o.get("cycle", 0))
            st = int(o.get("st", 0))
            end = bool(o.get("end", False))
            recs.append(
                {
                    "file_path_id": fpid,
                    "tick": cycle,
                    "st": st,
                    "end_flag": 0 if not end else 1,
                    "msg": {"kind": "Tile", "st": st, "end": end},
                }
            )
    return recs


def attach_trace_to_graph(
    nodes: list[dict], raw_trace: list[dict]
) -> list[dict]:
    """Map AW trace events onto OffChipStore nodes via ``file_path_id`` == ``graph_node_id``."""
    fpid_to_in_ch: dict[int, int] = {}
    for n in nodes:
        fpid = n.get("file_path_id")
        if fpid is None:
            continue
        ins = n.get("in_channels") or []
        if ins:
            fpid_to_in_ch[int(fpid)] = int(ins[0])

    trace_recs: list[dict] = []
    for r in raw_trace:
        ch = fpid_to_in_ch.get(r["file_path_id"])
        if ch is None:
            continue
        trace_recs.append(
            {
                "tick": r["tick"],
                "ch": ch,
                "msg": r["msg"],
                "st": r["st"],
                "end_flag": r["end_flag"],
            }
        )
    return trace_recs


def load_golden_meta(step_root: Path) -> dict:
    p = step_root / "golden.json"
    if not p.is_file():
        return {}
    return json.loads(p.read_text())


def resolve_paths(out_dir: Path | None, pb: Path | None, trace: Path | None, output: Path | None):
    if out_dir is not None:
        sd = step_dir(out_dir)
        config_path = sd / "config.json"
        if pb is None and config_path.is_file():
            cfg = json.loads(config_path.read_text())
            pb = sd / f"{cfg['stem']}.pb"
        if trace is None:
            full = sd / "step_perf_trace.jsonl"
            trace = full if full.is_file() else sd / "step_perf_aw_trace.jsonl"
        if output is None:
            output = sd / "step_perf_viz.html"
    if pb is None or output is None:
        print("error: need --pb and -o (or --out-dir)", file=sys.stderr)
        sys.exit(1)
    return pb, trace, output, step_dir(out_dir) if out_dir else pb.parent


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out-dir", type=Path, help="Program output dir (example/out/<name>)")
    ap.add_argument("--pb", type=Path, help="Compiled ProgramGraph .pb")
    ap.add_argument(
        "--trace",
        type=Path,
        help="step_perf_trace.jsonl (full) or step_perf_aw_trace.jsonl (AW only)",
    )
    ap.add_argument("-o", "--output", type=Path, help="Output HTML path")
    args = ap.parse_args()

    pb_path, trace_path, out_html, step_root = resolve_paths(
        args.out_dir, args.pb, args.trace, args.output
    )

    if not pb_path.is_file():
        print(f"error: missing {pb_path}", file=sys.stderr)
        return 1

    graph_json = step_root / "step_perf_graph.json"
    nodes = load_graph_json(graph_json)
    graph_source = graph_json.name if nodes is not None else pb_path.name
    if nodes is None:
        nodes = program_graph_to_nodes(pb_path)
        print(
            f"Graph: {len(nodes)} nodes from {pb_path.name} "
            f"(no {graph_json.name}; channel ids may not match trace)",
            file=sys.stderr,
        )
    else:
        print(
            f"Graph: {len(nodes)} nodes from {graph_json.name} (trace-aligned channels)",
            file=sys.stderr,
        )
    node_map, dag_edges = build_dag(nodes, [])
    print(f"DAG: {len(node_map)} nodes, {len(dag_edges)} edges", file=sys.stderr)

    trace_recs: list[dict] = []
    trace_errors: list[dict] = []
    is_full_channel_trace = False
    if trace_path and trace_path.is_file():
        sample = trace_path.read_text().splitlines()[:1]
        is_full_channel_trace = bool(sample and '"dir":"send"' in sample[0])
        if is_full_channel_trace:
            trace_recs, trace_errors = load_trace_jsonl(str(trace_path))
            print(
                f"Trace: {len(trace_recs)} send records, {len(trace_errors)} error(s)",
                file=sys.stderr,
            )
        else:
            raw = load_step_perf_trace_jsonl(trace_path)
            trace_recs = attach_trace_to_graph(nodes, raw)
            print(
                f"Trace: {len(raw)} AW events → {len(trace_recs)} on-graph flits",
                file=sys.stderr,
            )
    elif trace_path:
        print(f"  (no trace at {trace_path}; graph-only viz)", file=sys.stderr)

    summary = merge_trace(node_map, trace_recs, trace_errors)
    golden = load_golden_meta(step_root)
    cycles_s = f" · {golden['cycles']} cycles" if golden.get("cycles") is not None else ""
    duration_s = ""
    if golden.get("duration_ms") is not None:
        duration_s = f" · {golden['duration_ms']:.2f} ms sim"

    subtitle = (
        f"Graph from <code>{graph_source}</code> · Trace from "
        f"<code>{trace_path.name if trace_path else '—'}</code> · "
        f"Layout dagre.js · "
        f"{'channel' if is_full_channel_trace else 'AW'} "
        f"<code>st</code> sequence per inbound channel"
        f"{cycles_s}{duration_s}"
    )

    html = generate_html(
        node_map,
        dag_edges,
        summary,
        title="step_perf simulation — DAG + trace",
        subtitle=subtitle,
        legend_operator="STeP operator",
        badge_label="STeP",
        page_title="step_perf DAG + trace",
    )
    out_html.parent.mkdir(parents=True, exist_ok=True)
    out_html.write_text(html)
    print(f"Written {out_html}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
