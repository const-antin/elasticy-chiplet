#!/usr/bin/env python3
"""Visualize hwsim-df pre-pack simulation: DAG + trace overlay.

Usage:
  python3 tools/visualize_df_sim.py --graph df_graph.json -o df_viz.html
  python3 tools/visualize_df_sim.py --graph df_graph.json --trace trace.jsonl -o df_viz.html

Graph JSON is emitted when attaching the pre-pack pass with env:
  HWSIM_DF_GRAPH_JSON=/path/to/df_graph.json

Trace JSONL lines are emitted with:
  HWSIM_DF_TRACE=jsonl
  optional: HWSIM_DF_TRACE_FILE=/path/to/trace.jsonl

Each trace line is a JSON object: {"tick": <u64>, "dir": "send", "ch": <u64>, "msg": {...}}

Optional error lines: {"tick": <u64>, "dir": "error", "code": <str>, "detail": <str>,
"graph_node_id": <int or null>} — matched to every JSON node with that IR id (DAG keys are
``n0``…``n{N-1}`` by array index; IR ``graph_node_id`` may repeat across nodes).

`msg` carries nesting rank ``st`` (BSV flit trace) and logical stop token ``t_st``.
The visualizer reconstructs tensor shape per inbound channel (shape =
[n_complete, dim_outer, …, dim_inner]), matching `visualize_interconnect.py`:

- ``st``: all data flits on the channel.
- ``t_st``: only flits with nesting rank ``st >= 2`` for shape inference (the
  iterative reconstruction needs uniform-cycle data; outer flits are reliable).
  We additionally report the full-stream ``t_st`` value-count distribution so
  that activity on inner flits (e.g. post-Accum streams marked as "all zero"
  by the filtered shape) is still visible.

When ``n_complete × ∏dims ≠`` observed flit count (terminated stream), the HTML page plays
an alarm and marks the channel (separately for ``st`` and ``t_st``).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter, defaultdict
from typing import Any, Optional

# ── Load graph ─────────────────────────────────────────────────────────────


def load_graph(path: str) -> dict:
    with open(path) as f:
        return json.load(f)


def build_dag(nodes: list, edge_rows: list) -> tuple[dict, list]:
    """Return node_map keyed by ``n0``…``n{n-1}`` (JSON array index).

    ``graph_node_id`` is the IR/protobuf id and may repeat across distinct nodes; using it
    as the DAG key would merge unrelated operators and drop or mis-route edges (e.g. missing
    a Partition selector arc).
    """
    node_map = {f"n{i}": n for i, n in enumerate(nodes)}

    ch_to_src: dict[int, str] = {}
    ch_to_dsts: dict[int, list[str]] = defaultdict(list)

    for i, n in enumerate(nodes):
        nid = f"n{i}"
        for c in n.get("out_channels") or []:
            if c is not None:
                ch_to_src[int(c)] = nid
        for c in n.get("in_channels") or []:
            if c is not None:
                ch_to_dsts[int(c)].append(nid)

    dag_edges = []
    seen = set()
    for ch, src in sorted(ch_to_src.items()):
        for dst in ch_to_dsts.get(ch, []):
            key = (src, dst, ch)
            if key in seen:
                continue
            seen.add(key)
            dag_edges.append({"src": src, "dst": dst, "ch": ch})

    # edge_rows only used for legend / orphan channels
    _ = edge_rows
    return node_map, dag_edges


# ── Shape reconstruction (same algorithm as visualize_interconnect.py) ─────


def reconstruct_shape(end_levels: list[int]) -> tuple[list[int], int, int]:
    """Infer [dim_outer,…,dim_inner] from a sequence of stop-token ranks `el` per flit.

    Bails out (returns ``([], 0, len(end_levels))``, i.e. "no shape claim") the
    first time a level's group size disagrees with that level's own
    first-observed size. This catches loop-carried streams whose leading
    element uses a different stop-token convention than its steady-state
    elements (e.g. a `Scan` `Select`'s `init` vs. `feedback` tokens) — a real,
    valid stream, just not a uniform nested tensor walk. Confidently
    reporting a shape from such a sequence produces a bogus "expected N
    flits" alarm; better to admit the heuristic doesn't apply than to guess
    wrong. Genuinely uniform-but-incomplete streams (the case this alarm is
    actually for) still reconstruct a shape here and get flagged normally by
    `_shape_consistency`.
    """
    if not end_levels:
        return [], 0, 0
    mx = max(end_levels)
    if mx == 0:
        return [], 0, len(end_levels)
    dims = [0] * (mx + 1)
    shape: list[int | None] = [None] * mx
    for el in end_levels:
        dims[0] += 1
        if el > 0:
            for lv in range(el):
                if shape[lv] is None:
                    shape[lv] = dims[lv]
                elif dims[lv] != shape[lv]:
                    return [], 0, len(end_levels)
                dims[lv + 1] += 1
                dims[lv] = 0
    rev = list(reversed(shape))
    out_shape = [s for s in rev if s is not None]
    return out_shape, dims[mx], dims[0]


def _level_count_summary(end_levels: list[int]) -> str:
    """Compact ``t_st`` value-count distribution: ``{0:60, 1:62, 2:2, 3:2, 4:2}``.

    Always accurate — independent of the iterative shape reconstruction, which
    needs uniform-cycle data to produce a clean ``[d_outer,…,d_inner]``. When
    the operator emits double-flits, degenerate first groups, or otherwise
    irregular cycles, the inferred shape can be misleading; the count summary
    still tells the user exactly how many flits close each logical level.
    """
    if not end_levels:
        return ""
    c = Counter(end_levels)
    return "{" + ", ".join(f"{k}:{c[k]}" for k in sorted(c)) + "}"


def _msg_st_t_st_and_end_flag(msg: Any) -> tuple[int, int, int]:
    """Return (st_rank, t_st logical stop token, end_flag).

    Under the post-refactor contract, stream termination is signalled by a
    standalone ``Message::End`` token rather than an in-band ``end: true`` field
    on Tile/Ref. Legacy traces that still carry ``msg.end`` are honoured for
    backwards compatibility.

    On token paths, ``stop`` / ``dealloc`` / ``qual`` are protocol pulses and
    must NOT be treated as ``end`` — e.g. Bufferize emits ``stop: true`` on
    every ``token_response`` Ref.

    Missing ``t_st`` falls back to ``st`` so older traces still visualize.
    """
    if not isinstance(msg, dict):
        return 0, 0, 1
    kind = msg.get("kind")
    if kind == "Tile":
        st = int(msg.get("st", 0))
        t_st = int(msg.get("t_st", st))
        legacy_end = bool(msg.get("end", False))
        return st, t_st, 1 if legacy_end else 0
    if kind == "Ref":
        st = int(msg.get("st", 0))
        t_st = int(msg.get("t_st", st))
        legacy_end = bool(msg.get("end", False))
        return st, t_st, 1 if legacy_end else 0
    if kind == "End":
        return 0, 0, 1
    return 0, 0, 1


# ── Trace ───────────────────────────────────────────────────────────────────

TRACE_JSON_RE = re.compile(r"^\s*\{.*\}\s*$")


def load_trace_jsonl(path: str) -> tuple[list[dict], list[dict]]:
    """Return (send_records, error_records)."""
    recs: list[dict] = []
    errors: list[dict] = []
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
            if d == "send":
                if "ch" not in o or "tick" not in o:
                    continue
                msg = o.get("msg")
                st, t_st, end_flag = _msg_st_t_st_and_end_flag(msg)
                recs.append(
                    {
                        "tick": int(o["tick"]),
                        "ch": int(o["ch"]),
                        "msg": msg,
                        "st": st,
                        "t_st": t_st,
                        "end_flag": end_flag,
                    }
                )
            elif d == "error":
                if "tick" not in o:
                    continue
                gid = o.get("graph_node_id")
                if gid is not None and not isinstance(gid, (int, float)):
                    gid = None
                if isinstance(gid, float):
                    gid = int(gid)
                errors.append(
                    {
                        "tick": int(o["tick"]),
                        "code": str(o.get("code", "")),
                        "detail": str(o.get("detail", "")),
                        "graph_node_id": int(gid) if isinstance(gid, int) else None,
                    }
                )
    return recs, errors


def _shape_volume(nc: int, shape: list[int]) -> int:
    if not shape:
        return 0
    vol = max(1, nc)
    for d in shape:
        vol *= d
    return vol


def _shape_consistency(
    nc: int, shape: list[int], total: int, pending: int
) -> tuple[bool, int, str]:
    """Return (ok, expected_flits, detail). Only flags terminated streams."""
    if not shape or total == 0 or pending > 0:
        return True, _shape_volume(nc, shape), ""
    expected = _shape_volume(nc, shape)
    if expected == total:
        return True, expected, ""
    return (
        False,
        expected,
        f"expected {expected} flits from [n_complete,dims], got {total}",
    )


def _format_shape_label(shape: list[int], nc: int, n_data_flits: int, mx_el: int) -> str:
    if shape:
        return f'[{nc},{"×".join(str(s) for s in shape)}]'
    if n_data_flits > 0 and mx_el == 0:
        return f"{n_data_flits}?"
    return "—"


def _data_token_recs(recs: list[dict]) -> list[dict]:
    """Flits used for ``st`` / ``t_st`` shape and tails (no standalone ``Message::End``)."""
    out: list[dict] = []
    for r in recs:
        msg = r.get("msg")
        if isinstance(msg, dict) and msg.get("kind") == "End":
            continue
        out.append(r)
    return out


def _channel_token_summary(recs: list[dict], token_key: str) -> dict:
    """Infer shape + consistency from a stop-token sequence (``st`` or ``t_st``)."""
    data_recs = _data_token_recs(recs)
    el = [int(r[token_key]) for r in data_recs]
    shape, nc, pend = reconstruct_shape(el)
    mx_el = max(el, default=0)
    ok, expected, detail = _shape_consistency(nc, shape, len(data_recs), pend)
    return {
        "shape": shape,
        "shape_s": _format_shape_label(shape, nc, len(data_recs), mx_el),
        "n_complete": nc,
        "pending": pend,
        "expected_flits": expected,
        "shape_ok": ok,
        "shape_detail": detail,
        "token_tail": el[-8:],
    }


def _channel_t_st_summary(recs: list[dict]) -> dict:
    """Infer logical shape from ``t_st`` on data flits with nesting rank ``st >= 2``.

    The shape reconstruction algorithm assumes a uniform nested-loop emission
    pattern, which is reliably true for the "outer" flits (``st >= 2``) where
    higher-rank boundaries align across nested loops. Lower-``st`` flits often
    encode the same logical level via ``t_st`` markers but with non-uniform
    cycle lengths (double-flit broadcasts, degenerate first groups, etc.) that
    confuse the iterative reconstructor.

    We therefore feed the filtered sequence through ``reconstruct_shape`` for
    the headline "t_st" shape — matching the long-standing behaviour and
    keeping the previously-correct shapes intact — and *also* surface the
    full-stream level-count distribution via ``token_count_summary``. That
    second view exposes ``t_st`` activity on the lower-``st`` flits so that
    "all zero" headlines on substantial streams stop being mysterious.
    """
    data_recs = _data_token_recs(recs)
    all_el = [int(r["t_st"]) for r in data_recs]
    count_summary = _level_count_summary(all_el)

    filtered = [r for r in data_recs if int(r["st"]) >= 2]
    if not filtered:
        return {
            "shape": [],
            "shape_s": "—",
            "n_complete": 0,
            "pending": 0,
            "expected_flits": 0,
            "shape_ok": True,
            "shape_detail": "",
            "token_tail": [],
            "filtered_count": 0,
            "token_count_summary": count_summary,
            "all_flit_count": len(data_recs),
        }
    el = [int(r["t_st"]) for r in filtered]
    shape, nc, pend = reconstruct_shape(el)
    mx_el = max(el, default=0)
    ok, expected, detail = _shape_consistency(nc, shape, len(filtered), pend)
    return {
        "shape": shape,
        "shape_s": _format_shape_label(shape, nc, len(filtered), mx_el),
        "n_complete": nc,
        "pending": pend,
        "expected_flits": expected,
        "shape_ok": ok,
        "shape_detail": detail,
        "token_tail": el[-8:],
        "filtered_count": len(filtered),
        "token_count_summary": count_summary,
        "all_flit_count": len(data_recs),
    }


def merge_trace(node_map: dict, trace_recs: list, error_recs: Optional[list] = None) -> dict:
    """Per logical node id (n42), aggregate flits on inbound DAM channels and trace errors."""
    error_recs = error_recs or []

    ir_id_to_nids: dict[int, list[str]] = defaultdict(list)
    for nid, n in node_map.items():
        gid = n.get("graph_node_id")
        if isinstance(gid, (int, float)):
            ir_id_to_nids[int(gid)].append(nid)

    err_by_nid: dict[str, list[dict]] = defaultdict(list)
    for ev in error_recs:
        gid = ev.get("graph_node_id")
        if gid is None:
            continue
        gi = int(gid)
        for nid in ir_id_to_nids.get(gi, []):
            err_by_nid[nid].append(ev)

    # ch -> consumer node ids (input side)
    ch_to_consumers: dict[int, list[str]] = defaultdict(list)
    # ch -> producer node id (output side); used to mark sources "terminated"
    # once every outbound channel has emitted a `Message::End`.
    ch_to_producer: dict[int, str] = {}
    for nid, n in node_map.items():
        for c in n.get("in_channels") or []:
            ch_to_consumers[int(c)].append(nid)
        for c in n.get("out_channels") or []:
            if c is not None:
                ch_to_producer[int(c)] = nid

    by_node = defaultdict(lambda: defaultdict(list))
    # outbound end / send counts per (producer node, channel) — used to detect
    # source activity & termination when there's no inbound traffic to track.
    out_end_by_node: dict[str, dict[int, int]] = defaultdict(lambda: defaultdict(int))
    out_total_by_node: dict[str, int] = defaultdict(int)
    for r in trace_recs:
        ch = r["ch"]
        for nid in ch_to_consumers.get(ch, []):
            by_node[nid][ch].append(r)
        src = ch_to_producer.get(ch)
        if src is not None:
            out_total_by_node[src] += 1
            if r["end_flag"]:
                out_end_by_node[src][ch] += 1

    summary = {}
    for nid, n in node_map.items():
        ports = by_node.get(nid, {})
        pids = {}
        shape_anomaly_lines: list[str] = []
        for ch, recs in sorted(ports.items()):
            st_sum = _channel_token_summary(recs, "st")
            t_sum = _channel_t_st_summary(recs)
            nd = sum(1 for r in recs if r["end_flag"] == 0)
            ne = sum(1 for r in recs if r["end_flag"] != 0)
            pids[str(ch)] = {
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
            if not st_sum["shape_ok"]:
                shape_anomaly_lines.append(f"SHAPE! ch{ch} st: {st_sum['shape_detail']}")
            if not t_sum["shape_ok"]:
                shape_anomaly_lines.append(f"SHAPE! ch{ch} t_st: {t_sum['shape_detail']}")
        total = sum(p["total"] for p in pids.values())
        has_pending = any(
            p["pending"] > 0 or p.get("t_pending", 0) > 0 for p in pids.values()
        )
        has_shape_anomaly = len(shape_anomaly_lines) > 0
        # A node is "terminated" the moment every inbound channel has delivered
        # its trailing `Message::End` (n_end > 0). Pending stop-token state and
        # shape mismatches are kept around in the per-channel detail but no
        # longer suppress the green status — End arrival wins.
        #
        # Source operators (no inbound channels) are terminated when they have
        # emitted `End` on every outbound channel they declare.
        if len(pids) > 0:
            terminated = all(p["n_end"] > 0 for p in pids.values())
        else:
            declared_outs = [int(c) for c in (n.get("out_channels") or []) if c is not None]
            ends_on_outs = out_end_by_node.get(nid, {})
            terminated = (
                len(declared_outs) > 0
                and all(ends_on_outs.get(c, 0) > 0 for c in declared_outs)
            )
        errs = err_by_nid.get(nid, [])
        error_lines = [
            f"ERROR: {e.get('code', '?')}: {str(e.get('detail', ''))[:140]}"
            for e in errs
        ]
        # `has_trace` is "this node participated in the trace at all" — true
        # for both consumers (inbound flits seen) and sources (outbound sends).
        out_total = out_total_by_node.get(nid, 0)
        summary[nid] = {
            "pids": pids,
            "total": total,
            "out_total": out_total,
            "has_trace": total > 0 or out_total > 0,
            "has_pending": has_pending,
            "has_shape_anomaly": has_shape_anomaly,
            "terminated": terminated,
            "errors": errs,
            "has_error": len(errs) > 0,
            "error_lines": error_lines,
            "shape_anomaly_lines": shape_anomaly_lines,
        }
    return summary


# ── HTML (dagre layout, adapted from PackedConfigs interconnect viz) ───────


def generate_html(
    node_map: dict,
    dag_edges: list,
    summary: dict,
    *,
    title: str = "hwsim-df simulation — DAG + trace",
    subtitle: str = (
        "Graph from <code>HWSIM_DF_GRAPH_JSON</code> · Trace from "
        "<code>HWSIM_DF_TRACE=jsonl</code> · Layout dagre.js · "
        "Shape from <code>msg.st</code> (all flits) and <code>msg.t_st</code> (flits with "
        "<code>st≥2</code>; full-stream <code>t_st</code> dist also shown) per inbound channel: "
        "<code>[n_complete, dim_outer, …, dim_inner]</code> · "
        "Nodes turn <span style=\"color:#52b788\">green</span> once every inbound "
        "channel has delivered its trailing <code>Message::End</code> (sources: "
        "every outbound channel)."
    ),
    legend_operator: str = "DF operator",
    badge_label: str = "DF",
    page_title: str = "hwsim-df DAG + trace",
) -> str:
    nodes_json = []
    for nid, n in node_map.items():
        ns = summary.get(nid, {})
        op = n.get("operator", "?")
        ins = n.get("in_channels") or []
        outs = n.get("out_channels") or []
        if op == "Bufferize" and len(ins) >= 2 and len(outs) >= 2:
            tgt_line = (
                f"in data ch{ins[0]}, token_req ch{ins[1]} "
                f"→ out data ch{outs[0]}, token ch{outs[1]}"
            )
        else:
            tgt_line = f"in {ins} → out {outs}"
        pid_lines = []
        channel_summaries = []
        pid_lines.extend(ns.get("error_lines", []))
        pid_lines.extend(ns.get("shape_anomaly_lines", []))
        for ch_s, p in sorted(ns.get("pids", {}).items(), key=lambda x: int(x[0])):
            pend = p["pending"] > 0 or p.get("t_pending", 0) > 0
            icon = "⏳" if pend else ("✓" if p["n_end"] > 0 else "…")
            t0, t1 = p["first_tick"], p["last_tick"]
            tick_s = f"t{t0}–{t1}" if t0 is not None and t1 is not None else ""
            pid_lines.append(
                f"ch{ch_s}: st={p['shape_s']} {icon}  "
                f"data:{p['n_data']} end:{p['n_end']}  {tick_s}".rstrip()
            )
            t_line = f"       t_st={p.get('t_shape_s', '—')}"
            t_cs = p.get("t_st_count_summary", "")
            if t_cs:
                t_line += f"  dist{t_cs}"
            pid_lines.append(t_line)
            channel_summaries.append(
                {
                    "ch": int(ch_s),
                    "shape": p["shape"],
                    "shape_s": p["shape_s"],
                    "n_complete": p["n_complete"],
                    "pending": p["pending"],
                    "n_data": p["n_data"],
                    "n_end": p["n_end"],
                    "total": p["total"],
                    "expected_flits": p.get("expected_flits", 0),
                    "shape_ok": p.get("shape_ok", True),
                    "shape_detail": p.get("shape_detail", ""),
                    "first_tick": p["first_tick"],
                    "last_tick": p["last_tick"],
                    "end_tail": p["end_tail"],
                    "t_shape": p.get("t_shape", []),
                    "t_shape_s": p.get("t_shape_s", "—"),
                    "t_n_complete": p.get("t_n_complete", 0),
                    "t_pending": p.get("t_pending", 0),
                    "t_expected_flits": p.get("t_expected_flits", 0),
                    "t_shape_ok": p.get("t_shape_ok", True),
                    "t_shape_detail": p.get("t_shape_detail", ""),
                    "t_st_tail": p.get("t_st_tail", []),
                    "t_st_filtered_count": p.get("t_st_filtered_count", 0),
                    "t_st_count_summary": p.get("t_st_count_summary", ""),
                    "t_st_all_flit_count": p.get("t_st_all_flit_count", 0),
                }
            )
        if ns.get("has_error"):
            status = "error"
        elif ns.get("terminated"):
            status = "terminated"
        elif ns.get("has_shape_anomaly"):
            status = "shape_bad"
        elif ns.get("has_pending"):
            status = "pending"
        elif ns.get("has_trace"):
            status = "active"
        else:
            status = "idle"
        nodes_json.append(
            {
                "id": nid,
                "sid": n.get("graph_node_id"),
                "operator": op,
                "ct": badge_label,
                "ct_s": badge_label,
                "ops": op,
                "coord": "",
                "order_index": 0,
                "total": ns.get("total", 0),
                "status": status,
                "has_shape_anomaly": ns.get("has_shape_anomaly", False),
                "pid_lines": pid_lines,
                "channel_summaries": channel_summaries,
                "targets": [tgt_line],
                "errors": ns.get("errors", []),
                "full_config": n,
            }
        )

    edges_json = []
    for e in dag_edges:
        dst_sum = summary.get(e["dst"], {})
        ch_k = str(e["ch"])
        pi = dst_sum.get("pids", {}).get(ch_k)
        flits = pi["total"] if pi else 0
        edges_json.append(
            {
                "src": e["src"],
                "dst": e["dst"],
                "out_pid": e["ch"],
                "dst_pid": e["ch"],
                "flits": flits,
            }
        )

    shape_alarm_ids = [n["id"] for n in nodes_json if n.get("has_shape_anomaly")]
    html = HTML_TEMPLATE.replace("/*__NODES__*/", json.dumps(nodes_json, indent=2)).replace(
        "/*__EDGES__*/", json.dumps(edges_json, indent=2)
    ).replace(
        "/*__SHAPE_ALARM_IDS__*/", json.dumps(shape_alarm_ids)
    )
    html = (
        html.replace("/*__PAGE_TITLE__*/", page_title)
        .replace("/*__HEADER_TITLE__*/", title)
        .replace("/*__HEADER_SUBTITLE__*/", subtitle)
        .replace("/*__LEGEND_OPERATOR__*/", legend_operator)
    )
    return html


HTML_TEMPLATE = r"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>/*__PAGE_TITLE__*/</title>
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
.graph-zoom-bar { display:flex; align-items:center; gap:10px; flex-wrap:wrap; padding:8px 12px;
                  background:#12122a; border-bottom:1px solid #333; }
.graph-zoom-bar button { font-family:inherit; font-size:12px; padding:6px 12px; border-radius:6px;
                         border:1px solid #444; background:#1e1e36; color:#ddd; cursor:pointer; }
.graph-zoom-bar button:hover { background:#2a2a48; }
.graph-zoom-bar button.active { border-color:#7ec8e3; color:#7ec8e3; background:#162236; }
.graph-zoom-hint { color:#888; font-size:11px; }
.graph-viewport { position:relative; display:block; }
.graph-viewport.box-zoom-on { cursor:crosshair; }
.graph-viewport.box-zoom-on .node-g { cursor:crosshair; }
.graph-viewport.pan-ready:not(.box-zoom-on) { cursor:grab; }
.graph-viewport.pan-ready:not(.box-zoom-on).panning { cursor:grabbing; user-select:none; }
.graph-viewport.panning * { user-select:none; }
.zoom-marquee { position:absolute; pointer-events:none; border:2px dashed #7ec8e3;
                background:rgba(126,200,227,0.12); box-sizing:border-box; z-index:10; }
.zoom-enhance-flash {
  --ze-skew-inv: 0deg;
  position:fixed; left:var(--ze-x, 50%); top:var(--ze-y, 36%); z-index:250;
  transform:translate(-50%, -50%) rotate(var(--ze-spin, 0deg)) skewX(var(--ze-skew, 0deg));
  pointer-events:none; opacity:0; white-space:nowrap; text-align:center;
  filter:saturate(1.4);
}
.zoom-enhance-flash.show {
  animation:ze-goofy-pop 1.65s cubic-bezier(.25, 1.15, .4, 1) forwards;
}
@keyframes ze-goofy-pop {
  0%   { opacity:0; transform:translate(-50%, -50%) rotate(var(--ze-spin)) skewX(var(--ze-skew)) scale(0.08); filter:blur(10px) hue-rotate(0deg); }
  6%   { opacity:1; transform:translate(-50%, -50%) rotate(calc(var(--ze-spin) - 5deg)) skewX(var(--ze-skew)) scale(1.18); filter:blur(0) hue-rotate(90deg); }
  14%  { opacity:1; transform:translate(-50%, -50%) rotate(calc(var(--ze-spin) + 8deg)) skewX(var(--ze-skew-inv)) scale(0.95); filter:hue-rotate(180deg); }
  22%  { opacity:1; transform:translate(-50%, -50%) rotate(var(--ze-spin)) skewX(var(--ze-skew)) scale(1.06); filter:hue-rotate(240deg) contrast(1.15); }
  72%  { opacity:1; transform:translate(-50%, -50%) rotate(var(--ze-spin)) skewX(var(--ze-skew)) scale(1.04); filter:hue-rotate(300deg); }
  100% { opacity:0; transform:translate(-50%, -50%) rotate(calc(var(--ze-spin) + 14deg)) skewX(var(--ze-skew)) scale(1.85) translateY(-22px); filter:blur(5px) hue-rotate(360deg); }
}
.zoom-enhance-flash .ze-stack {
  position:relative; display:inline-block;
  animation:ze-jitter 90ms steps(2, end) 12;
}
@keyframes ze-jitter {
  0%, 100% { transform:translate(0, 0) rotate(0deg); }
  50% { transform:translate(3px, -4px) rotate(-3deg); }
}
.zoom-enhance-flash .ze-back {
  position:absolute; left:0; top:0; right:0; bottom:0;
  display:flex; align-items:center; justify-content:center;
  font-family:"Comic Sans MS","Comic Neue",Chalkboard SE,"Trebuchet MS",fantasy,cursive;
  font-size:clamp(34px, 8vw, 78px); font-weight:900; letter-spacing:0.08em;
  color:#0b0b12;
  -webkit-text-stroke:2px #ff00cc;
  text-shadow:5px 5px 0 #00fff2, -4px -4px 0 #fff700, 0 0 24px #fff, 3px -2px 0 #ff6600;
  transform:translate(6px, 6px) rotate(-2deg);
  z-index:0;
}
.zoom-enhance-flash .ze-front {
  position:relative; z-index:1;
  font-family:"Comic Sans MS","Comic Neue",Chalkboard SE,"Trebuchet MS",fantasy,cursive;
  font-size:clamp(34px, 8vw, 78px); font-weight:900; letter-spacing:0.12em;
  background:linear-gradient(105deg, #ff00cc, #00fff2, #fff700, #ff6600, #ff00cc);
  background-size:300% 100%;
  -webkit-background-clip:text;
  background-clip:text;
  color:transparent;
  animation:ze-rainbow 1.2s linear infinite;
  filter:drop-shadow(0 0 8px rgba(255,255,255,.9));
}
@keyframes ze-rainbow { to { background-position:300% 0; } }
.zoom-enhance-flash .ze-debris {
  position:absolute; font-size:clamp(22px, 4vw, 40px);
  animation:ze-orbit 1.65s ease-out forwards;
  opacity:0;
}
.zoom-enhance-flash.show .ze-debris { opacity:1; }
@keyframes ze-orbit {
  0%   { transform:translate(0,0) rotate(0deg) scale(0); }
  30%  { transform:translate(var(--ox), var(--oy)) rotate(180deg) scale(1.2); }
  100% { transform:translate(calc(var(--ox) * 2.2), calc(var(--oy) * 2.2)) rotate(520deg) scale(0.3); }
}
#dag-svg { display:block; width:100%; height:auto; max-width:100%; vertical-align:top; }
.tooltip { position:fixed; padding:10px 14px; background:#1e1e2e; color:#e0e0e0; font-size:11px;
           border-radius:6px; pointer-events:none; display:none; z-index:100; white-space:pre-wrap;
           max-width:420px; line-height:1.5; box-shadow:0 4px 16px rgba(0,0,0,.5);
           border:1px solid #333; }
.node-g { cursor:pointer; }
.node-g:hover rect.node-bg { stroke-width:2.5; filter:brightness(1.2); }
.edge-highlight { stroke:#ffc107 !important; stroke-width:2.5 !important; opacity:1 !important; }
.node-dim rect.node-bg { opacity:0.15; }
.node-dim text { opacity:0.15; }
.node-dim circle { opacity:0.15; }
.edge-dim { opacity:0.04 !important; }

h3 { font-size:16px; color:#ccc; margin:0 24px 12px; }
.cards { display:grid; grid-template-columns:repeat(auto-fill,minmax(520px,1fr)); gap:12px;
         padding:0 24px 32px; }
.card { background:#16213e; border-radius:8px; padding:12px 14px; border-left:4px solid #888; }
.card.st-pending { box-shadow:0 0 0 1px rgba(255,193,7,.4); }
.card.st-terminated { box-shadow:0 0 0 1px rgba(82,183,136,.3); }
.card.st-idle { opacity:.55; }
.card.st-active { box-shadow:0 0 0 1px rgba(126,200,227,.35); }
.card.st-error { box-shadow:0 0 0 1px rgba(239,83,80,.55); opacity:1; }
.card.st-shape_bad { box-shadow:0 0 0 1px rgba(255,183,77,.55); }
.card-hdr { display:flex; align-items:center; gap:10px; margin-bottom:4px; }
.ct-badge { color:#fff; font-weight:700; font-size:11px; padding:2px 8px; border-radius:4px; background:#4a90d9; }
.sid-lbl { font-weight:700; font-size:15px; }
.ops-lbl { color:#aaa; font-size:11px; font-style:italic; }
.flit-cnt { margin-left:auto; color:#888; font-size:12px; }
.tgt-row { color:#777; font-size:11px; margin-bottom:8px; }
.no-trace { color:#555; font-style:italic; text-align:center; }
</style></head><body>
<div class="header">
<h2>/*__HEADER_TITLE__*/</h2>
<p class="subtitle">/*__HEADER_SUBTITLE__*/</p>
<div class="legend">
  <span><span class="sw" style="background:#4a90d9"></span>/*__LEGEND_OPERATOR__*/</span>
  <span style="margin-left:16px"><span class="sw" style="background:#ffc107;border-color:#ffc107"></span>Pending</span>
  <span><span class="sw" style="background:#52b788;border-color:#52b788"></span>Terminated</span>
  <span><span class="sw" style="background:#7ec8e3;border-color:#7ec8e3"></span>Active</span>
  <span><span class="sw" style="background:#333;border-color:#555"></span>Idle</span>
  <span><span class="sw" style="background:#c62828;border-color:#ef5350"></span>Error</span>
  <span><span class="sw" style="background:#ff6f00;border-color:#ffb74d"></span>Shape ≠ flits (alarm)</span>
</div>
</div>
<div id="tooltip" class="tooltip"></div>
<div id="zoom-enhance-flash" class="zoom-enhance-flash" aria-hidden="true"></div>
<div class="graph-wrap">
  <div class="graph-zoom-bar">
    <button type="button" id="btn-box-zoom" title="Then drag on the graph to zoom into a region">Box zoom</button>
    <button type="button" id="btn-reset-view" title="Restore full graph">Reset view</button>
    <span class="graph-zoom-hint" id="zoom-hint"></span>
  </div>
  <div class="graph-viewport" id="graph-viewport">
    <svg id="dag-svg"></svg>
    <div id="zoom-marquee" class="zoom-marquee" hidden></div>
  </div>
</div>
<h3>Node detail</h3>
<div id="cards" class="cards"></div>

<script>
const NS = 'http://www.w3.org/2000/svg';
const statusColors = {
  error: {stroke:'#ef5350', bg:'#2a1010'},
  shape_bad: {stroke:'#ffb74d', bg:'#2a1808'},
  pending: {stroke:'#ffc107', bg:'#2a2200'},
  terminated: {stroke:'#52b788', bg:'#152218'},
  active: {stroke:'#7ec8e3', bg:'#162236'},
  idle: {stroke:'#333', bg:'#1a1a30'},
};

const shapeAlarmIds = new Set(/*__SHAPE_ALARM_IDS__*/);

function playShapeAlarm() {
  try {
    const Ctx = window.AudioContext || window.webkitAudioContext;
    if (!Ctx) return;
    const ctx = new Ctx();
    const beep = (freq, t0, dur) => {
      const o = ctx.createOscillator();
      const g = ctx.createGain();
      o.type = 'square';
      o.frequency.value = freq;
      g.gain.setValueAtTime(0.18, ctx.currentTime + t0);
      g.gain.exponentialRampToValueAtTime(0.001, ctx.currentTime + t0 + dur);
      o.connect(g);
      g.connect(ctx.destination);
      o.start(ctx.currentTime + t0);
      o.stop(ctx.currentTime + t0 + dur);
    };
    beep(880, 0, 0.1);
    beep(554, 0.12, 0.1);
    beep(880, 0.24, 0.14);
  } catch (_) {}
}

const nodes = /*__NODES__*/;
const edges = /*__EDGES__*/;

const nodeById = {};
nodes.forEach(n => nodeById[n.id] = n);

// Multigraph: Bufferize (and others) can have two DAM edges between the same
// (producer, consumer) — data + token. graphlib's default graph overwrites
// duplicate endpoints; unique edge names keep every channel visible.
const g = new dagre.graphlib.Graph({ multigraph: true });
g.setGraph({ rankdir:'TB', nodesep:22, ranksep:55, marginx:30, marginy:30 });
g.setDefaultEdgeLabel(() => ({}));

nodes.forEach(n => {
  const nPids = n.pid_lines.length;
  const maxPid = n.pid_lines.reduce((m, s) => Math.max(m, s.length), 0);
  const w = Math.max(240, 14 + Math.max(n.ops.length, maxPid, ('n'+n.sid).length) * 7.2);
  const h = 52 + Math.max(0, nPids - 1) * 13;
  g.setNode(n.id, { width: w, height: h, ...n });
});

// Create a virtual sink node to anchor orphan (no outgoing edges) nodes
const orphans = nodes.filter(n => !(n.full_config && n.full_config.out_channels && n.full_config.out_channels.length > 0)).map(n => n.id);
if (orphans.length > 0) {
  g.setNode('__SINK__', { width: 1, height: 1, dummy: true });
  orphans.forEach(nid => {
    g.setEdge(nid, '__SINK__', {}, 'orphan_' + nid);
  });
}

edges.forEach(e => {
  const edgeName = 'ch' + e.out_pid;
  g.setEdge(e.src, e.dst, { ...e }, edgeName);
});
dagre.layout(g);

const svg = document.getElementById('dag-svg');
const graph = g.graph();
const GW = graph.width + 60, GH = graph.height + 60;
svg.setAttribute('viewBox', `0 0 ${GW} ${GH}`);
svg.setAttribute('width', '100%');
svg.removeAttribute('height');
svg.setAttribute('preserveAspectRatio', 'xMinYMin meet');
const initialVB = { x: 0, y: 0, w: GW, h: GH };
let syncPanCursor = () => {};
function setViewBox(vb) {
  svg.setAttribute('viewBox', `${vb.x} ${vb.y} ${vb.w} ${vb.h}`);
  syncPanCursor();
}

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
  <filter id="glow-err" x="-30%" y="-30%" width="160%" height="160%">
    <feGaussianBlur stdDeviation="5" result="b"/>
    <feFlood flood-color="#ef5350" flood-opacity="0.35"/>
    <feComposite in2="b" operator="in"/>
    <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
  </filter>
  <filter id="glow-shape" x="-30%" y="-30%" width="160%" height="160%">
    <feGaussianBlur stdDeviation="5" result="b"/>
    <feFlood flood-color="#ffb74d" flood-opacity="0.4"/>
    <feComposite in2="b" operator="in"/>
    <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
  </filter>
</defs>`;

g.edges().forEach(edgeObj => {
  const ed = g.edge(edgeObj);
  if (edgeObj.v === '__SINK__' || edgeObj.w === '__SINK__') return; // Skip dummy sink edges
  const pts = ed.points;
  if (!pts || !pts.length) return;
  const d = pts.map((p,j) => (j===0?'M':'L')+p.x.toFixed(1)+','+p.y.toFixed(1)).join(' ');
  const hasFlits = ed.flits > 0;
  const path = document.createElementNS(NS, 'path');
  path.setAttribute('d', d);
  path.setAttribute('fill', 'none');
  path.setAttribute('stroke', hasFlits ? '#4a7a6a' : '#2a2a3a');
  path.setAttribute('stroke-width', hasFlits ? Math.min(3, 1 + Math.log1p(ed.flits)/3).toFixed(1) : '0.8');
  path.setAttribute('opacity', hasFlits ? '0.65' : '0.25');
  path.setAttribute('marker-end', hasFlits ? 'url(#arr-active)' : 'url(#arr)');
  path.classList.add('dag-edge');
  path.dataset.src = edgeObj.v;
  path.dataset.dst = edgeObj.w;
  svg.appendChild(path);

  const mp = pts[Math.floor(pts.length/2)];
  const lbl = document.createElementNS(NS, 'text');
  lbl.setAttribute('x', mp.x + 6);
  lbl.setAttribute('y', mp.y - 4);
  lbl.setAttribute('font-size', '8');
  lbl.setAttribute('fill', hasFlits ? '#5a8a7a' : '#3a3a5a');
  lbl.setAttribute('font-family', "monospace");
  lbl.setAttribute('pointer-events', 'none');
  lbl.textContent = `ch${ed.out_pid}→ch${ed.dst_pid}` + (ed.flits ? ` [${ed.flits}]` : '');
  lbl.classList.add('dag-edge-lbl');
  lbl.dataset.src = edgeObj.v;
  lbl.dataset.dst = edgeObj.w;
  svg.appendChild(lbl);
});

g.nodes().forEach(id => {
  const n = g.node(id);
  if (n.dummy) return; // Skip virtual sink node
  const x = n.x - n.width/2, y = n.y - n.height/2;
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
  if (n.status === 'error') rect.setAttribute('filter', 'url(#glow-err)');
  if (n.status === 'shape_bad') rect.setAttribute('filter', 'url(#glow-shape)');
  grp.appendChild(rect);

  const title = document.createElementNS(NS, 'text');
  title.setAttribute('x', x + 12); title.setAttribute('y', y + 16);
  title.setAttribute('font-size', '12'); title.setAttribute('font-weight', '700');
  title.setAttribute('fill', n.status === 'error' ? '#ffcdd2' : (n.status === 'shape_bad' ? '#ffe0b2' : '#7ec8e3')); title.setAttribute('pointer-events', 'none');
  title.setAttribute('font-family', "monospace");
  title.textContent = `${n.operator}  (n${n.sid})`;
  grp.appendChild(title);

  const sub = document.createElementNS(NS, 'text');
  sub.setAttribute('x', x + 12); sub.setAttribute('y', y + 30);
  sub.setAttribute('font-size', '9'); sub.setAttribute('fill', '#888');
  sub.setAttribute('pointer-events', 'none');
  sub.setAttribute('font-family', "monospace");
  sub.textContent = (n.targets && n.targets[0]) || '';
  grp.appendChild(sub);

  n.pid_lines.forEach((line, i) => {
    const t = document.createElementNS(NS, 'text');
    t.setAttribute('x', x + 12); t.setAttribute('y', y + 44 + i * 13);
    t.setAttribute('font-size', '9');
    t.setAttribute('fill', line.startsWith('ERROR:') ? '#ef5350' : (line.startsWith('SHAPE!') ? '#ffb74d' : (line.includes('⏳') ? '#ffc107' : (line.includes('✓') ? '#7ec8e3' : '#666'))));
    t.setAttribute('pointer-events', 'none');
    t.setAttribute('font-family', "monospace");
    t.textContent = line;
    grp.appendChild(t);
  });

  if (!n.pid_lines.length) {
    const t = document.createElementNS(NS, 'text');
    t.setAttribute('x', x + 12); t.setAttribute('y', y + 44);
    t.setAttribute('font-size', '9'); t.setAttribute('fill', '#444');
    t.setAttribute('font-style', 'italic'); t.setAttribute('pointer-events', 'none');
    t.textContent = 'no inbound trace';
    grp.appendChild(t);
  }

  if (n.total > 0) {
    const fc = document.createElementNS(NS, 'text');
    fc.setAttribute('x', x + n.width - 20); fc.setAttribute('y', y + 15);
    fc.setAttribute('font-size', '8'); fc.setAttribute('fill', '#666');
    fc.setAttribute('text-anchor', 'end'); fc.setAttribute('pointer-events', 'none');
    fc.textContent = n.total + 'f';
    grp.appendChild(fc);
  }

  const dot = document.createElementNS(NS, 'circle');
  dot.setAttribute('cx', x + n.width - 10); dot.setAttribute('cy', y + 12);
  dot.setAttribute('r', '4'); dot.setAttribute('fill', sc.stroke);
  grp.appendChild(dot);

  svg.appendChild(grp);
});

// Box zoom after graph exists so SVG layout + getScreenCTM() are valid.
const graphViewport = document.getElementById('graph-viewport');
const zoomMarquee = document.getElementById('zoom-marquee');
const btnBoxZoom = document.getElementById('btn-box-zoom');
const btnResetView = document.getElementById('btn-reset-view');
const zoomHint = document.getElementById('zoom-hint');

const ENHANCE_SPLASH = [
  '🔍 ENHANCE!! 🕵️‍♀️',
  '✨ E N H A N C E ✨ (CSI MODE)',
  '🔬 ENHANCE… ENHANCE… 📡✨ MOAR PIXELS',
  '🖥️ ENHANCE! 🎬 *beep boop*',
  '⬆️ ENHANCE ⬆️ 🔎 (yes, really)',
  '🤖 🔥 ENHANCE-9000 ULTRA PLUS',
  '🧪 ZOOMY ZOOM ENHANCE GO BRRR',
  '👁️ I CAN SEE THE FLITS NOW 👁️',
  '📼 ENHANCE TRACK 7… ENHANCE TRACK 7…',
  '🐕‍🦺 good boy detected… ENHANCE',
  '🌈 MAXIMUM GOOFY ENHANCE 🌈',
];

const ENHANCE_DEBRIS = ['✨', '🧪', '📼', '👁️', '🐕', '💾', '🔊', '❗', '🎺', '⭐'];

function flashEnhance() {
  const el = document.getElementById('zoom-enhance-flash');
  if (!el) return;
  const msg = ENHANCE_SPLASH[(Math.random() * ENHANCE_SPLASH.length) | 0];
  const spin = (Math.random() * 28 - 14).toFixed(1);
  const skew = (Math.random() * 14 - 7).toFixed(1);
  const xPct = 30 + Math.random() * 40;
  const yPct = 22 + Math.random() * 28;
  el.style.setProperty('--ze-spin', spin + 'deg');
  el.style.setProperty('--ze-skew', skew + 'deg');
  el.style.setProperty('--ze-skew-inv', (-parseFloat(skew)).toFixed(1) + 'deg');
  el.style.setProperty('--ze-x', xPct + '%');
  el.style.setProperty('--ze-y', yPct + '%');
  el.replaceChildren();
  const stack = document.createElement('span');
  stack.className = 'ze-stack';
  const back = document.createElement('span');
  back.className = 'ze-back';
  back.textContent = msg;
  const front = document.createElement('span');
  front.className = 'ze-front';
  front.textContent = msg;
  stack.appendChild(back);
  stack.appendChild(front);
  el.appendChild(stack);
  const nDebris = 5 + ((Math.random() * 4) | 0);
  for (let i = 0; i < nDebris; i++) {
    const d = document.createElement('span');
    d.className = 'ze-debris';
    d.textContent = ENHANCE_DEBRIS[(Math.random() * ENHANCE_DEBRIS.length) | 0];
    const ang = (Math.PI * 2 * i) / nDebris + Math.random();
    const dist = 80 + Math.random() * 100;
    d.style.setProperty('--ox', Math.cos(ang) * dist + 'px');
    d.style.setProperty('--oy', Math.sin(ang) * dist + 'px');
    d.style.left = '50%';
    d.style.top = '50%';
    d.style.marginLeft = '-0.5em';
    d.style.marginTop = '-0.5em';
    el.appendChild(d);
  }
  el.classList.remove('show');
  void el.offsetWidth;
  el.classList.add('show');
  setTimeout(() => {
    el.classList.remove('show');
    el.replaceChildren();
  }, 1720);
}

function clientToSvgRectFallback(clientX, clientY) {
  const r = svg.getBoundingClientRect();
  const vb = svg.viewBox.baseVal;
  if (r.width < 1e-6 || r.height < 1e-6) return null;
  return {
    x: vb.x + (clientX - r.left) * (vb.width / r.width),
    y: vb.y + (clientY - r.top) * (vb.height / r.height),
  };
}

function clientToSvg(clientX, clientY) {
  try {
    const pt = svg.createSVGPoint();
    pt.x = clientX;
    pt.y = clientY;
    const ctm = svg.getScreenCTM();
    if (!ctm) return clientToSvgRectFallback(clientX, clientY);
    const p = pt.matrixTransform(ctm.inverse());
    return { x: p.x, y: p.y };
  } catch (_) {
    return clientToSvgRectFallback(clientX, clientY);
  }
}

let boxZoomOn = false;
let marqueeDrag = null;
let panDrag = null;

function readViewBox() {
  const vb = svg.viewBox.baseVal;
  return { x: vb.x, y: vb.y, w: vb.width, h: vb.height };
}

function isAtFullExtent() {
  const v = readViewBox();
  return (
    Math.abs(v.x - initialVB.x) < 0.5 &&
    Math.abs(v.y - initialVB.y) < 0.5 &&
    Math.abs(v.w - initialVB.w) < 0.5 &&
    Math.abs(v.h - initialVB.h) < 0.5
  );
}

function setBoxZoomMode(on) {
  boxZoomOn = on;
  if (btnBoxZoom) btnBoxZoom.classList.toggle('active', on);
  if (graphViewport) graphViewport.classList.toggle('box-zoom-on', on);
  syncPanCursor();
}

function syncMarqueeClient(cx0, cy0, cx1, cy1) {
  if (!graphViewport || !zoomMarquee) return;
  const r = graphViewport.getBoundingClientRect();
  zoomMarquee.style.left = `${Math.min(cx0, cx1) - r.left}px`;
  zoomMarquee.style.top = `${Math.min(cy0, cy1) - r.top}px`;
  zoomMarquee.style.width = `${Math.abs(cx1 - cx0)}px`;
  zoomMarquee.style.height = `${Math.abs(cy1 - cy0)}px`;
  zoomMarquee.removeAttribute('hidden');
}

function hideMarquee() {
  if (zoomMarquee) zoomMarquee.setAttribute('hidden', '');
}

function onBoxZoomMouseUp(ev) {
  if (!marqueeDrag) return;
  const { x0, y0 } = marqueeDrag;
  marqueeDrag = null;
  hideMarquee();
  const dx = Math.abs(ev.clientX - x0);
  const dy = Math.abs(ev.clientY - y0);
  if (dx < 12 || dy < 12) return;
  const p0 = clientToSvg(x0, y0);
  const p1 = clientToSvg(ev.clientX, ev.clientY);
  if (!p0 || !p1) return;
  let zx = Math.min(p0.x, p1.x), zy = Math.min(p0.y, p1.y);
  let zw = Math.abs(p1.x - p0.x), zh = Math.abs(p1.y - p0.y);
  if (zw < 4 || zh < 4) return;
  zx = Math.max(0, Math.min(zx, GW - zw));
  zy = Math.max(0, Math.min(zy, GH - zh));
  zw = Math.min(zw, GW - zx);
  zh = Math.min(zh, GH - zy);
  setViewBox({ x: zx, y: zy, w: zw, h: zh });
  flashEnhance();
  setBoxZoomMode(false);
}

if (graphViewport && zoomMarquee && btnBoxZoom && btnResetView && zoomHint) {
  syncPanCursor = function () {
    if (graphViewport) {
      graphViewport.classList.toggle('pan-ready', !isAtFullExtent() && !boxZoomOn);
    }
    if (zoomHint) {
      if (boxZoomOn) zoomHint.textContent = 'Drag a rectangle on the graph to zoom in.';
      else if (!isAtFullExtent()) zoomHint.textContent = 'Drag to pan the graph.';
      else zoomHint.textContent = '';
    }
  };

  btnBoxZoom.addEventListener('click', () => setBoxZoomMode(!boxZoomOn));
  btnResetView.addEventListener('click', () => {
    setBoxZoomMode(false);
    if (graphViewport) graphViewport.classList.remove('panning');
    panDrag = null;
    setViewBox({ ...initialVB });
  });
  graphViewport.addEventListener('mousedown', (ev) => {
    if (ev.button !== 0) return;
    if (boxZoomOn) {
      ev.preventDefault();
      marqueeDrag = { x0: ev.clientX, y0: ev.clientY };
      syncMarqueeClient(ev.clientX, ev.clientY, ev.clientX, ev.clientY);
      return;
    }
    if (!isAtFullExtent()) {
      ev.preventDefault();
      panDrag = { x0: ev.clientX, y0: ev.clientY, vb: readViewBox() };
      graphViewport.classList.add('panning');
    }
  });
  window.addEventListener('mousemove', (ev) => {
    if (marqueeDrag) {
      syncMarqueeClient(marqueeDrag.x0, marqueeDrag.y0, ev.clientX, ev.clientY);
      return;
    }
    if (!panDrag) return;
    ev.preventDefault();
    const rect = svg.getBoundingClientRect();
    if (rect.width < 1e-6 || rect.height < 1e-6) return;
    const sx = panDrag.vb.w / rect.width;
    const sy = panDrag.vb.h / rect.height;
    let nx = panDrag.vb.x - (ev.clientX - panDrag.x0) * sx;
    let ny = panDrag.vb.y - (ev.clientY - panDrag.y0) * sy;
    nx = Math.max(0, Math.min(nx, GW - panDrag.vb.w));
    ny = Math.max(0, Math.min(ny, GH - panDrag.vb.h));
    setViewBox({ x: nx, y: ny, w: panDrag.vb.w, h: panDrag.vb.h });
  });
  window.addEventListener('mouseup', (ev) => {
    if (marqueeDrag) {
      onBoxZoomMouseUp(ev);
      return;
    }
    if (panDrag) {
      graphViewport.classList.remove('panning');
      panDrag = null;
      syncPanCursor();
    }
  });
  window.addEventListener('keydown', (ev) => {
    if (ev.key !== 'Escape') return;
    if (marqueeDrag) {
      marqueeDrag = null;
      hideMarquee();
    }
    if (panDrag) {
      graphViewport.classList.remove('panning');
      panDrag = null;
    }
    setBoxZoomMode(false);
    syncPanCursor();
  });
  syncPanCursor();
}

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

function formatNodeConfig(configObj, indent = '') {
  let lines = [];
  for (const [key, value] of Object.entries(configObj)) {
    if (value === null || value === undefined) {
      lines.push(`${indent}${key}: (null)`);
    } else if (Array.isArray(value)) {
      lines.push(`${indent}${key}: [${value.join(', ')}]`);
    } else if (typeof value === 'object') {
      lines.push(`${indent}${key}: {`);
      lines.push(formatNodeConfig(value, indent + '  '));
      lines.push(`${indent}}`);
    } else {
      lines.push(`${indent}${key}: ${value}`);
    }
  }
  return lines.join('\n');
}

allNodes.forEach(el => {
  el.addEventListener('mouseenter', ev => {
    const n = nodeById[el.dataset.id];
    if (!n) return;
    if (n.has_shape_anomaly) playShapeAlarm();
    let html = `${n.operator}  n${n.sid}\n`;
    html += `Status: ${n.status}  |  ${n.total} flits\n`;
    if (n.pid_lines.length) html += '\n' + n.pid_lines.join('\n');
    const cs = n.channel_summaries || [];
    if (cs.length) {
      html += '\n';
      cs.forEach(c => {
        html += `\nst tail ch${c.ch}: [${(c.end_tail||[]).join(', ')}]  shape ${c.shape_s||'—'}`;
        if (c.shape_ok === false && c.shape_detail) {
          html += `\n  ⚠ st: ${c.shape_detail}`;
        }
        html += '\n';
        html += `\nt_st tail ch${c.ch} (st≥2, n=${c.t_st_filtered_count||0}): [${(c.t_st_tail||[]).join(', ')}]  shape ${c.t_shape_s||'—'}`;
        if (c.t_shape_ok === false && c.t_shape_detail) {
          html += `\n  ⚠ t_st: ${c.t_shape_detail}`;
        }
        if (c.t_st_count_summary) {
          html += `\n  t_st dist (all flits, n=${c.t_st_all_flit_count||0}): ${c.t_st_count_summary}`;
        }
      });
    }
    if (n.targets && n.targets.length) html += '\n\n' + n.targets.join(' · ');
    const errs = n.errors || [];
    if (errs.length) {
      html += '\n\nErrors (' + errs.length + '):';
      errs.forEach(e => { html += '\n  ' + (e.code||'?') + ' @t' + e.tick + ': ' + (e.detail||''); });
    }
    if (n.full_config) {
      html += '\n\n─── Full Node Config ───';
      html += '\n' + formatNodeConfig(n.full_config);
    }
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

const cardsDiv = document.getElementById('cards');
nodes.forEach(n => {
  const color = n.status === 'error' ? '#c62828' : (n.status === 'shape_bad' ? '#e65100' : '#4a90d9');
  const sc = n.status;
  let pidHtml = '';
  const pids = n.pid_lines || [];
  if (pids.length) {
    pidHtml = pids.map(l => {
      const err = l.startsWith('ERROR:');
      const shapeBad = l.startsWith('SHAPE!');
      const col = err ? '#ffcdd2' : (shapeBad ? '#ffe0b2' : '#bbb');
      return `<tr><td colspan="4" style="font-size:12px;color:${col};padding:3px 8px"><code>${l.replace(/</g,'&lt;')}</code></td></tr>`;
    }).join('');
  } else {
    pidHtml = '<tr><td colspan="4" class="no-trace">No inbound trace</td></tr>';
  }
  const card = document.createElement('div');
  card.className = `card st-${sc}`;
  card.style.borderLeftColor = color;
  card.innerHTML = `
    <div class="card-hdr">
      <span class="ct-badge">${n.operator}</span>
      <span class="sid-lbl">${n.id} · IR id ${n.sid ?? '—'}</span>
      <span class="flit-cnt">${n.total} flits</span>
    </div>
    <div class="tgt-row">${(n.targets && n.targets[0]) || ''}</div>
    <table><tbody>${pidHtml}</tbody></table>
  `;
  cardsDiv.appendChild(card);
});

if (shapeAlarmIds.size > 0) {
  playShapeAlarm();
  if (zoomHint) {
    zoomHint.textContent = `Shape alarm: ${shapeAlarmIds.size} node(s) where n_complete×dims ≠ flit count.`;
  }
}
</script>
</body></html>"""


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--graph", "-g", required=True, help="JSON from HWSIM_DF_GRAPH_JSON")
    ap.add_argument(
        "--trace",
        "-t",
        default="",
        help="JSONL trace (optional; use empty for graph-only viz)",
    )
    ap.add_argument("-o", "--output", default="df_sim_viz.html")
    args = ap.parse_args()

    doc = load_graph(args.graph)
    nodes = doc.get("nodes") or []
    edge_rows = doc.get("edges") or []
    node_map, dag_edges = build_dag(nodes, edge_rows)
    print(f"Graph: {len(node_map)} nodes, {len(dag_edges)} edges", file=sys.stderr)

    if args.trace.strip():
        trace, trace_errors = load_trace_jsonl(args.trace)
        print(
            f"Trace: {len(trace)} send records, {len(trace_errors)} error record(s)",
            file=sys.stderr,
        )
        graph_ir_ids = {
            int(n["graph_node_id"])
            for n in nodes
            if isinstance(n.get("graph_node_id"), (int, float))
        }
        orphan_err = sum(
            1
            for e in trace_errors
            if e.get("graph_node_id") is None
            or int(e["graph_node_id"]) not in graph_ir_ids
        )
        if orphan_err:
            print(
                f"  ({orphan_err} error line(s) not matched to a graph node id)",
                file=sys.stderr,
            )
    else:
        trace, trace_errors = [], []

    summary = merge_trace(node_map, trace, trace_errors)
    active = sum(1 for v in summary.values() if v["has_trace"])
    terminated = sum(1 for v in summary.values() if v["terminated"])
    pending = sum(1 for v in summary.values() if v["has_pending"])
    idle = sum(
        1
        for v in summary.values()
        if not v["has_trace"] and not v.get("has_error")
    )
    err_nodes = sum(1 for v in summary.values() if v.get("has_error"))
    shape_bad = sum(1 for v in summary.values() if v.get("has_shape_anomaly"))
    print(
        f"Trace overlay: {active} active, {terminated} terminated, {pending} pending, "
        f"{idle} idle, {err_nodes} error, {shape_bad} shape≠flits",
        file=sys.stderr,
    )
    if shape_bad:
        for nid, v in sorted(summary.items()):
            for line in v.get("shape_anomaly_lines", []):
                print(f"  {nid}: {line}", file=sys.stderr)
    html = generate_html(node_map, dag_edges, summary)
    with open(args.output, "w") as f:
        f.write(html)
    print(f"Written {args.output}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
