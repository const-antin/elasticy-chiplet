#!/usr/bin/env python3
"""Build a Gantt chart HTML from step_perf or dfsim trace JSONL + graph JSON.

The step-perf MongoDB → CSV → gantt_chart_generator path is not used by
``run_flow.py``; this script derives operator activity spans from the same
trace files that ``-csda`` already writes.

Each graph node gets one row (``{operator}_{graph_node_id}``) with a bar from
the earliest to latest tick seen on any of its inbound or outbound channels.

Usage:
  python3 scripts/gantt_from_trace.py --out-dir example/out/elasticy_attention_layernorm
  python3 scripts/gantt_from_trace.py --out-dir example/out/tiny_linear --sim dfsim
  python3 scripts/gantt_from_trace.py --graph hwsim/dfsim_graph.json --trace hwsim/dfsim_trace.jsonl -o hwsim/dfsim_gantt.html
"""

from __future__ import annotations

import argparse
import csv
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

_scripts = Path(__file__).resolve().parent
_repo = _scripts.parent
if str(_scripts) not in sys.path:
    sys.path.insert(0, str(_scripts))

from example_out_layout import compiler_dir, step_dir  # noqa: E402

_rustsim_tools = _repo / "rustsim" / "tools"
if str(_rustsim_tools) not in sys.path:
    sys.path.insert(0, str(_rustsim_tools))

from visualize_df_sim import load_graph, load_trace_jsonl  # noqa: E402

_GANTT_GEN = _repo / "step_tl" / "step-perf" / "scripts" / "gantt_chart_generator.py"


def _channel_maps(nodes: list[dict]) -> tuple[dict[int, list[int]], dict[int, int]]:
    """Return ch -> consumer graph_node_ids, ch -> producer graph_node_id."""
    ch_to_consumers: dict[int, list[int]] = defaultdict(list)
    ch_to_producer: dict[int, int] = {}
    for n in nodes:
        gid = int(n["graph_node_id"])
        for c in n.get("in_channels") or []:
            if c is not None:
                ch_to_consumers[int(c)].append(gid)
        for c in n.get("out_channels") or []:
            if c is not None:
                ch_to_producer[int(c)] = gid
    return ch_to_consumers, ch_to_producer


def node_spans(graph: dict, trace_recs: list[dict]) -> list[dict]:
    """Return CSV rows: id, name, start_ns, end_ns, is_stop (ticks stored in *_ns fields)."""
    nodes = graph.get("nodes") or []
    if not nodes:
        return []

    ch_to_consumers, ch_to_producer = _channel_maps(nodes)
    meta = {
        int(n["graph_node_id"]): {
            "operator": n.get("operator") or "Unknown",
            "name": n.get("name") or n.get("operator") or "Unknown",
        }
        for n in nodes
    }
    span: dict[int, list[int | None]] = {
        gid: [None, None] for gid in meta
    }

    def _touch(gid: int, tick: int) -> None:
        lo, hi = span[gid]
        span[gid][0] = tick if lo is None else min(lo, tick)
        span[gid][1] = tick if hi is None else max(hi, tick)

    for rec in trace_recs:
        ch = int(rec["ch"])
        tick = int(rec["tick"])
        for gid in ch_to_consumers.get(ch, []):
            _touch(gid, tick)
        prod = ch_to_producer.get(ch)
        if prod is not None:
            _touch(prod, tick)

    rows: list[dict] = []
    for gid in sorted(meta):
        lo, hi = span[gid]
        if lo is None or hi is None:
            continue
        op = meta[gid]["operator"]
        rows.append(
            {
                "id": gid,
                "name": op,
                "start_ns": lo,
                "end_ns": hi,
                "is_stop": False,
            }
        )
    return rows


def write_csv(rows: list[dict], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as f:
        writer = csv.DictWriter(
            f, fieldnames=["id", "name", "start_ns", "end_ns", "is_stop"]
        )
        writer.writeheader()
        for row in rows:
            writer.writerow(
                {
                    "id": row["id"],
                    "name": row["name"],
                    "start_ns": row["start_ns"],
                    "end_ns": row["end_ns"],
                    "is_stop": str(row["is_stop"]).lower(),
                }
            )


def run_gantt_generator(csv_path: Path, html_path: Path, *, time_unit: str) -> int:
    if not _GANTT_GEN.is_file():
        print(f"error: gantt generator missing: {_GANTT_GEN}", file=sys.stderr)
        return 1
    cmd = [
        sys.executable,
        str(_GANTT_GEN),
        "--csv_file",
        str(csv_path),
        "--output_file",
        str(html_path),
        "--time-unit",
        time_unit,
    ]
    print(f"  $ {' '.join(cmd)}")
    return subprocess.call(cmd)


def _patch_html_title(html_path: Path, title: str) -> None:
    text = html_path.read_text()
    text = text.replace("CSV Gantt Chart Visualization", title, 1)
    html_path.write_text(text)


def build_one(
    *,
    graph_path: Path,
    trace_path: Path,
    csv_path: Path,
    html_path: Path,
    unit: str = "cycles",
) -> bool:
    if not graph_path.is_file():
        print(f"  skipped: missing {graph_path}", file=sys.stderr)
        return False
    if not trace_path.is_file():
        print(f"  skipped: missing {trace_path}", file=sys.stderr)
        return False

    t0 = time.perf_counter()
    graph = load_graph(str(graph_path))
    trace_recs, _errors = load_trace_jsonl(str(trace_path))
    t_load = time.perf_counter() - t0

    t1 = time.perf_counter()
    rows = node_spans(graph, trace_recs)
    write_csv(rows, csv_path)
    t_csv = time.perf_counter() - t1

    t2 = time.perf_counter()
    rc = run_gantt_generator(csv_path, html_path, time_unit=unit)
    t_html = time.perf_counter() - t2

    if rc == 0 and html_path.is_file():
        _patch_html_title(html_path, f"Gantt Chart ({unit})")
        print(
            f"  wrote {html_path}  ({len(rows)} nodes, {len(trace_recs)} trace records; "
            f"load {t_load:.2f}s, csv {t_csv:.2f}s, html {t_html:.2f}s)"
        )
        return True

    print(f"  gantt generation failed for {html_path}", file=sys.stderr)
    return False


def main() -> int:
    parser = argparse.ArgumentParser(description="Gantt chart from trace JSONL + graph JSON")
    parser.add_argument("--out-dir", type=Path, help="Program output dir (example/out/<program>)")
    parser.add_argument(
        "--sim",
        choices=("step", "dfsim", "both"),
        default="both",
        help="Which simulator traces to chart (default: both)",
    )
    parser.add_argument("--graph", type=Path, help="Explicit graph JSON path")
    parser.add_argument("--trace", type=Path, help="Explicit trace JSONL path")
    parser.add_argument("-o", "--output", type=Path, help="Output HTML (with --graph/--trace)")
    args = parser.parse_args()

    if args.graph and args.trace:
        html = args.output or args.graph.with_name(args.graph.stem + "_gantt.html")
        csv = html.with_suffix(".csv")
        ok = build_one(
            graph_path=args.graph,
            trace_path=args.trace,
            csv_path=csv,
            html_path=html,
        )
        return 0 if ok else 1

    if args.out_dir is None:
        parser.error("provide --out-dir or both --graph and --trace")

    out_dir = args.out_dir
    ok = True

    if args.sim in ("step", "both"):
        print("[gantt] step_perf …")
        ok = build_one(
            graph_path=step_dir(out_dir) / "step_perf_graph.json",
            trace_path=step_dir(out_dir) / "step_perf_trace.jsonl",
            csv_path=step_dir(out_dir) / "step_perf_gantt.csv",
            html_path=step_dir(out_dir) / "step_perf_gantt.html",
        ) and ok

    if args.sim in ("dfsim", "both"):
        print("[gantt] dfsim …")
        ok = build_one(
            graph_path=compiler_dir(out_dir) / "dfsim_graph.json",
            trace_path=compiler_dir(out_dir) / "dfsim_trace.jsonl",
            csv_path=compiler_dir(out_dir) / "dfsim_gantt.csv",
            html_path=compiler_dir(out_dir) / "dfsim_gantt.html",
        ) and ok

    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
