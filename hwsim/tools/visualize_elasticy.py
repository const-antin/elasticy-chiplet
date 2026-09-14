#!/usr/bin/env python3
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


def build_dag(nodes: list, edge_rows: list = None) -> tuple[dict, list]:
    """Return ``(node_map, dag_edges)`` keyed by ``g{sid}``.

    The manifest *does* describe the graph explicitly: each node carries its
    ``targets`` table -- the same `[Option<GlobalPortID>; NUM_PORTS]` the
    group's `Egress` routes by -- serialised as ``[[out_pid, {sid, pid}], …]``.
    One edge per populated output lane, exactly as
    `visualize_interconnect.py` derives edges from a BSV config's targets.
    """
    node_map = {}
    sid_to_key = {}
    for i, n in enumerate(nodes):
        sid = n.get("sid", i)
        key = f"g{sid}"
        node_map[key] = n
        sid_to_key[sid] = key

    dag_edges = []
    for key, n in node_map.items():
        for entry in n.get("targets") or []:
            # Either [out_pid, {sid:{id,compute_type}, pid}] or {…} alone.
            if isinstance(entry, (list, tuple)) and len(entry) == 2:
                out_pid, tgt = entry
            else:
                out_pid, tgt = 0, entry
            if not isinstance(tgt, dict):
                continue
            tsid = tgt.get("sid")
            dst_sid = tsid.get("id") if isinstance(tsid, dict) else tsid
            dst_key = sid_to_key.get(dst_sid)
            if dst_key is None:
                continue
            dag_edges.append(
                {
                    "src": key,
                    "dst": dst_key,
                    "out_pid": int(out_pid or 0),
                    "dst_pid": int(tgt.get("pid") or 0),
                    "ch": int(out_pid or 0),
                }
            )
    return node_map, dag_edges


# ── Config extraction ──────────────────────────────────────────────────────

#: Keys on a group config that describe the group itself, not one of its
#: operator slots.
_NON_SLOT_KEYS = frozenset({"id", "targets", "placement", "order_index"})


def extract_configs(node: dict) -> list[dict]:
    """Flatten a manifest node's ``config`` into per-slot operator configs.

    Returns ``[{"slot": "io1", "tag": "ArLinear", "fields": {...}}, …]`` in the
    order the slots appear in the config struct -- which is the group's hardware
    stage order, since serde emits struct fields in declaration order.

    Slot values come in two shapes: a tagged operator union
    (``{"ArLinear": {...}}``) or a bare struct (``pmu1``'s `BufferizeConfig`
    has no union wrapper). Both are normalised to (tag, fields).
    """
    cfg = node.get("config")
    if not isinstance(cfg, dict) or not cfg:
        return []
    # The outer level is the group union: {"Io3Meta": {...}}.
    group_tag, body = next(iter(cfg.items()))
    if not isinstance(body, dict):
        return []

    out: list[dict] = []
    for slot, val in body.items():
        if slot in _NON_SLOT_KEYS or val is None:
            continue
        if isinstance(val, dict) and len(val) == 1:
            inner_tag, inner = next(iter(val.items()))
            if isinstance(inner, dict):
                out.append({"slot": slot, "tag": inner_tag, "fields": inner})
                continue
        if isinstance(val, dict):
            # Bare struct (e.g. BufferizeConfig): name it after the slot.
            out.append({"slot": slot, "tag": _BARE_SLOT_TAG.get(slot, slot), "fields": val})
        else:
            out.append({"slot": slot, "tag": "", "fields": {"value": val}})
    return out


#: Slots whose config is a bare struct rather than a tagged union.
_BARE_SLOT_TAG = {"pmu1": "Bufferize", "mm1": "Matmul"}


# ── Shape reconstruction (same algorithm as visualize_interconnect.py) ─────


def reconstruct_shape(end_levels: list[int]) -> tuple[list[int], int, int]:
    """Infer [dim_outer,…,dim_inner] from a sequence of stop-token ranks `el` per flit."""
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


# ── Message classes ────────────────────────────────────────────────────────
#
# Every flit on the interconnect belongs to exactly one traffic class. Keeping
# them apart matters for two reasons: the control and reconfiguration planes
# would otherwise be counted as payload (a design that only loads its configs
# looks "busy"), and their flits carry no stop tokens, so mixing them into the
# `st`/`t_st` sequences corrupts the reconstructed stream shape.
CLS_DATA = "data"          # payload tile, mid-stream
CLS_STOP = "stop"          # payload tile carrying a stop token (st > 0)
CLS_END = "end"            # payload tile with the end flag set
CLS_RECONFIG = "reconfig"  # ConfigFragment — a chunk of a config burst
CLS_CONTROL = "control"    # Request / Response — scheduler address resolution
CLS_DIVIDER = "divider"
CLS_OTHER = "other"

#: Classes that carry stream payload (as opposed to config/control plane).
DATA_PLANE = (CLS_DATA, CLS_STOP, CLS_END)

#: Display order + label for the legend and per-node breakdowns.
CLASS_ORDER = (CLS_DATA, CLS_STOP, CLS_END, CLS_RECONFIG, CLS_CONTROL)
CLASS_LABEL = {
    CLS_DATA: "data",
    CLS_STOP: "stop token",
    CLS_END: "end",
    CLS_RECONFIG: "reconfig",
    CLS_CONTROL: "control",
    CLS_DIVIDER: "divider",
    CLS_OTHER: "other",
}


def _triple_fields(triple: Any) -> tuple[int, int, int]:
    """``(payload, st, end, t_st)`` → ``(st, t_st, end_flag)``.

    This is the Rust `Triple` (`types.rs`: `(Data, StopToken, EndToken,
    TileSt)`) as serde emits it — a 4-element array, *not* a keyed object.
    """
    if isinstance(triple, (list, tuple)) and len(triple) >= 3:
        st = int(triple[1] or 0)
        end = int(triple[2] or 0)
        t_st = int(triple[3] or 0) if len(triple) >= 4 else st
        return st, t_st, end
    return 0, 0, 0


def classify_msg(msg: Any) -> tuple[str, int, int, int]:
    """Return ``(class, st, t_st, end_flag)`` for one traced `ChannelMessage`.

    Understands the shape the Rust tracer actually serialises --
    ``{"body": {"<Variant>": ...}, "id": {...}, "thread": n}`` -- and keeps
    honouring the older flat ``{"kind": "Tile", "st": ...}`` form so previously
    captured traces still render.
    """
    if not isinstance(msg, dict):
        return CLS_OTHER, 0, 0, 0

    body = msg.get("body")
    if isinstance(body, dict):
        # Exactly one variant key per serde-tagged enum value.
        if "ConfigFragment" in body:
            return CLS_RECONFIG, 0, 0, 0
        if "Request" in body or "Response" in body or "StreamTarget" in body:
            return CLS_CONTROL, 0, 0, 0
        for key in ("Data", "Inner"):
            if key in body:
                st, t_st, end = _triple_fields(body[key])
                if end:
                    return CLS_END, st, t_st, end
                return (CLS_STOP if st > 0 else CLS_DATA), st, t_st, 0
    elif body == "Divider" or msg.get("body") == "Divider":
        return CLS_DIVIDER, 0, 0, 0

    # ── Legacy flat form ──
    kind = msg.get("kind")
    if kind in ("Tile", "Ref"):
        st = int(msg.get("st", 0))
        t_st = int(msg.get("t_st", st))
        end = 1 if bool(msg.get("end", False)) else 0
        if end:
            return CLS_END, st, t_st, end
        return (CLS_STOP if st > 0 else CLS_DATA), st, t_st, 0
    if kind == "End":
        return CLS_END, 0, 0, 1
    return CLS_OTHER, 0, 0, 0


# ── Trace ───────────────────────────────────────────────────────────────────

TRACE_JSON_RE = re.compile(r"^\s*\{.*\}\s*$")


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
                cls, st, t_st, end_flag = classify_msg(msg)
                injects.append({
                    "tick": int(o["tick"]),
                    "src_group": int(o["src_group"]),
                    "src_port": int(o.get("src_port", 0)),
                    "msg": msg,
                    "cls": cls,
                    "st": st,
                    "t_st": t_st,
                    "end_flag": end_flag,
                })
            elif d == "deliver":
                if "dst_group" not in o or "tick" not in o:
                    continue
                msg = o.get("msg")
                cls, st, t_st, end_flag = classify_msg(msg)
                delivers.append({
                    "tick": int(o["tick"]),
                    "dst_group": int(o["dst_group"]),
                    "dst_port": int(o.get("dst_port", 0)),
                    "msg": msg,
                    "cls": cls,
                    "st": st,
                    "t_st": t_st,
                    "end_flag": end_flag,
                })
    return injects, delivers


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
    """Flits whose stop tokens describe the stream's shape.

    Only payload-bearing classes qualify. Reconfig fragments and scheduler
    control messages carry no stop token at all, so leaving them in would make
    every port look like it received a long run of ``st == 0`` flits and
    silently corrupt the reconstructed shape. A terminating ``end`` flit is
    excluded too -- it closes the stream rather than describing a dimension.
    """
    return [
        r
        for r in recs
        if r.get("cls", CLS_DATA) in (CLS_DATA, CLS_STOP)
    ]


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


def merge_trace(node_map: dict, deliver_recs: list, inject_recs: Optional[list] = None) -> dict:
    """Per group id (g0, g1, ...), aggregate flits on (group, port) pairs."""
    inject_recs = inject_recs or []

    # Aggregate deliver events by group, then by port
    by_group = defaultdict(lambda: defaultdict(list))
    for r in deliver_recs:
        gid = r["dst_group"]
        pid = r["dst_port"]
        by_group[gid][pid].append(r)

    # Same, for what each group *sent* — needed to judge sources, which have no
    # inbound stream at all (see `terminated` below).
    out_by_group = defaultdict(lambda: defaultdict(list))
    for r in inject_recs:
        out_by_group[r["src_group"]][r["src_port"]].append(r)

    summary = {}
    # Collect all group IDs from both deliver records and node_map
    all_gids = set()
    for r in deliver_recs:
        all_gids.add(r["dst_group"])
    for nid in node_map.keys():
        if nid.startswith("g"):
            try:
                gid = int(nid[1:])
                all_gids.add(gid)
            except (ValueError, IndexError):
                pass

    for gid in sorted(all_gids):
        nid = f"g{gid}"
        n = node_map.get(nid, {})
        ports = by_group.get(gid, {})
        pids = {}
        shape_anomaly_lines: list[str] = []

        for port_id in sorted(ports.keys()):
            recs = ports[port_id]
            st_sum = _channel_token_summary(recs, "st")
            t_sum = _channel_t_st_summary(recs)
            cls_counts = Counter(r.get("cls", CLS_DATA) for r in recs)
            payload = [r for r in recs if r.get("cls", CLS_DATA) in DATA_PLANE]
            nd = sum(1 for r in payload if r["end_flag"] == 0)
            ne = sum(1 for r in payload if r["end_flag"] != 0)
            pids[str(port_id)] = {
                "cls_counts": {k: cls_counts[k] for k in CLASS_ORDER if cls_counts[k]},
                "n_payload": len(payload),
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
                shape_anomaly_lines.append(f"SHAPE! port{port_id} st: {st_sum['shape_detail']}")
            if not t_sum["shape_ok"]:
                shape_anomaly_lines.append(f"SHAPE! port{port_id} t_st: {t_sum['shape_detail']}")

        total = sum(p["total"] for p in pids.values())
        payload_total = sum(p.get("n_payload", 0) for p in pids.values())
        group_cls = Counter()
        for p in pids.values():
            for k, v in p.get("cls_counts", {}).items():
                group_cls[k] += v
        has_pending = any(
            p["pending"] > 0 or p.get("t_pending", 0) > 0 for p in pids.values()
        )
        has_shape_anomaly = len(shape_anomaly_lines) > 0
        # A group is "terminated" when all its ports have received Message::End.
        # A group is done once every stream it is responsible for has carried its
        # end token. For a normal group that means its inbound channels; a
        # *source* (an IO reader with no inbound payload) has no inbound stream
        # to terminate, so judge it on its outbound channels instead -- matching
        # `visualize_interconnect.py` ("sources: every outbound channel").
        # Without this, every IO reader reports as un-terminated forever.
        payload_ports = [p for p in pids.values() if p.get("n_payload", 0) > 0]
        if payload_ports:
            terminated = all(p["n_end"] > 0 for p in payload_ports)
        else:
            out_ports = [
                recs
                for recs in out_by_group.get(gid, {}).values()
                if any(r.get("cls", CLS_DATA) in DATA_PLANE for r in recs)
            ]
            terminated = bool(out_ports) and all(
                any(r.get("cls") == CLS_END for r in recs) for recs in out_ports
            )
            is_source = bool(out_ports)

        summary[nid] = {
            "pids": pids,
            "total": total,
            "payload_total": payload_total,
            "is_source": (not payload_ports) and bool(out_by_group.get(gid)),
            "out_payload_total": sum(
                1
                for recs in out_by_group.get(gid, {}).values()
                for r in recs
                if r.get("cls", CLS_DATA) in DATA_PLANE
            ),
            "cls_counts": {k: group_cls[k] for k in CLASS_ORDER if group_cls[k]},
            "out_total": 0,
            "has_trace": payload_total > 0,
            "has_pending": has_pending,
            "has_shape_anomaly": has_shape_anomaly,
            "terminated": terminated,
            "errors": [],
            "has_error": False,
            "error_lines": [],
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
        # Extract group ID from nid (e.g., "g0" -> 0)
        gid = nid[1:] if nid.startswith("g") else nid
        _tl = []
        for _e in dag_edges:
            if _e["src"] == nid:
                _tl.append(f"p{_e['out_pid']}→g{_e['dst'][1:]}.p{_e['dst_pid']}")
        tgt_line = " · ".join(_tl) if _tl else "— (sink)"

        pid_lines = []
        channel_summaries = []
        pid_lines.extend(ns.get("error_lines", []))
        pid_lines.extend(ns.get("shape_anomaly_lines", []))
        for port_s, p in sorted(ns.get("pids", {}).items(), key=lambda x: int(x[0])):
            pend = p["pending"] > 0 or p.get("t_pending", 0) > 0
            icon = "⏳" if pend else ("✓" if p["n_end"] > 0 else "…")
            t0, t1 = p["first_tick"], p["last_tick"]
            tick_s = f"t{t0}–{t1}" if t0 is not None and t1 is not None else ""
            cc = p.get("cls_counts", {})
            cls_s = " ".join(
                f"{CLASS_LABEL[k]}:{cc[k]}" for k in CLASS_ORDER if cc.get(k)
            )
            pid_lines.append(
                f"port{port_s}: st={p['shape_s']} {icon}  {cls_s}  {tick_s}".rstrip()
            )
            t_line = f"       t_st={p.get('t_shape_s', '—')}"
            t_cs = p.get("t_st_count_summary", "")
            if t_cs:
                t_line += f"  dist{t_cs}"
            pid_lines.append(t_line)
            channel_summaries.append(
                {
                    "ch": int(port_s),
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
                "sid": gid,
                "operator": f"Group{gid}",
                "ct": n.get("ct", badge_label),
                "ct_s": n.get("ct", badge_label),
                "ops": n.get("name", f"Group {gid}"),
                "coord": (
                    f"({n['coord']['x']},{n['coord']['y']})"
                    if isinstance(n.get("coord"), dict)
                    else ""
                ),
                "order_index": n.get("order_index", 0),
                "configs": extract_configs(n),
                "total": ns.get("payload_total", 0) or ns.get("out_payload_total", 0),
                "is_source": ns.get("is_source", False),
                "all_flits": ns.get("total", 0),
                "cls_counts": ns.get("cls_counts", {}),
                "status": status,
                "has_shape_anomaly": ns.get("has_shape_anomaly", False),
                "pid_lines": pid_lines,
                "channel_summaries": channel_summaries,
                "targets": [tgt_line],
                "errors": ns.get("errors", []),
            }
        )

    edges_json = []
    for e in dag_edges:
        # An edge's traffic is what actually landed on the *destination* port —
        # producer and consumer lanes are assigned independently, so the source
        # lane is not a valid key on the receiving side.
        dst_sum = summary.get(e["dst"], {})
        pi = dst_sum.get("pids", {}).get(str(e["dst_pid"]))
        cls_counts = (pi or {}).get("cls_counts", {})
        edges_json.append(
            {
                "src": e["src"],
                "dst": e["dst"],
                "out_pid": e["out_pid"],
                "dst_pid": e["dst_pid"],
                "flits": (pi or {}).get("n_payload", 0),
                "n_data": cls_counts.get(CLS_DATA, 0),
                "n_stop": cls_counts.get(CLS_STOP, 0),
                "n_end": cls_counts.get(CLS_END, 0),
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
           border-radius:6px; pointer-events:none; display:none; z-index:100; white-space:pre-line;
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
.cfg-block { margin:6px 0 2px; border-top:1px solid #2a2a3a; padding-top:5px; }
.cfg-slot { margin-bottom:5px; }
.cfg-tag { color:#7fd1ff; font-weight:600; font-size:11px; }
.cfg-slotname { color:#888; font-size:10px; }
.cfg-tbl { width:100%; border-collapse:collapse; margin:2px 0 0; }
.cfg-tbl td { padding:1px 8px 1px 0; font-size:10.5px; vertical-align:top; }
.cfg-k { color:#9aa; white-space:nowrap; }
.cfg-v { color:#d7d7e0; font-family:monospace; word-break:break-word; }
.tgt-row { color:#777; font-size:11px; margin-bottom:8px; }
.coord-lbl { color:#7a7a8a; font-size:11px; font-family:monospace; }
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
<div class="legend" style="margin-top:6px">
  <span style="color:#8a8a9a">Edges:</span>
  <span><span class="sw" style="background:#4a7a6a;border-color:#4a7a6a"></span>stream terminated (end token arrived)</span>
  <span><span class="sw" style="background:#c9922b;border-color:#c9922b"></span>dashed — payload but no end token</span>
  <span><span class="sw" style="background:#2a2a3a;border-color:#555"></span>no payload</span>
  <span style="margin-left:16px;color:#8a8a9a">Flit classes:</span>
  <span><code style="color:#7ec8e3">data</code></span>
  <span><code style="color:#c9922b">stop</code> (st&gt;0)</span>
  <span><code style="color:#52b788">end</code></span>
  <span><code style="color:#b0a0ff">reconfig</code> (config fragment)</span>
  <span><code style="color:#8a8a9a">control</code> (Request/Response)</span>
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

// ── Operator config rendering ──────────────────────────────────────────────
// The manifest carries each group's full ReconfigurableAnyConfig; these render
// it per operator slot (io1 / pmu1 / mu1..3 / cu1..2 / mm1) in stage order.
function fmtCfgVal(v) {
  if (v === null || v === undefined) return '—';
  if (Array.isArray(v)) {
    // Trailing zero/null padding on the fixed-width arrays (out_shape[8],
    // targets[NUM_PORTS], …) is noise; show the populated prefix and say how
    // many slots were empty.
    let last = -1;
    v.forEach((x, i) => { if (!(x === null || x === 0 || x === false)) last = i; });
    if (last < 0) return `[×${v.length} empty]`;
    const head = v.slice(0, last + 1).map(fmtCfgVal);
    const pad = v.length - (last + 1);
    return '[' + head.join(', ') + (pad > 0 ? `, ×${pad} empty` : '') + ']';
  }
  if (typeof v === 'object') {
    return '{' + Object.entries(v).map(([k, x]) => k + ': ' + fmtCfgVal(x)).join(', ') + '}';
  }
  return String(v);
}
function cfgTextLines(n) {
  if (!n.configs || !n.configs.length) return '\n\n(no operator config)';
  let s = '\n\nConfig:';
  n.configs.forEach(c => {
    s += `\n  ${c.slot} = ${c.tag}`;
    Object.entries(c.fields || {}).forEach(([k, v]) => {
      s += `\n      ${k} = ${fmtCfgVal(v)}`;
    });
  });
  return s;
}
function cfgHtml(n) {
  if (!n.configs || !n.configs.length) return '';
  let s = '<div class="cfg-block">';
  n.configs.forEach(c => {
    s += `<div class="cfg-slot"><span class="cfg-tag">${esc2(c.tag)}</span> `
       + `<span class="cfg-slotname">${esc2(c.slot)}</span>`;
    const fs = Object.entries(c.fields || {});
    if (fs.length) s += '<table class="cfg-tbl">' + fs.map(([k, v]) =>
      `<tr><td class="cfg-k">${esc2(k)}</td><td class="cfg-v">${esc2(fmtCfgVal(v))}</td></tr>`
    ).join('') + '</table>';
    s += '</div>';
  });
  return s + '</div>';
}
function esc2(x) {
  return String(x).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

const CLS_COLOR = {data:'#7ec8e3', stop:'#c9922b', end:'#52b788',
                  reconfig:'#b0a0ff', control:'#8a8a9a'};
const CLS_ORDER = ['data','stop','end','reconfig','control'];
// Per-node flit rollup, split by traffic class. Payload first (that's the
// design doing work), then the config/control planes -- so a node that has
// only ever been configured reads as such instead of just "N flits".
function clsBadges(n) {
  const cc = n.cls_counts || {};
  const parts = CLS_ORDER.filter(k => cc[k]).map(k =>
    `<span style="color:${CLS_COLOR[k]}">${cc[k]} ${k}</span>`);
  if (!parts.length) return '<span style="color:#666">no flits</span>';
  return parts.join(' <span style="color:#444">&middot;</span> ');
}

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
  const pts = ed.points;
  if (!pts || !pts.length) return;
  const d = pts.map((p,j) => (j===0?'M':'L')+p.x.toFixed(1)+','+p.y.toFixed(1)).join(' ');
  const hasFlits = ed.flits > 0;
  const unterminated = hasFlits && !ed.n_end;
  const edgeColor = !hasFlits ? '#2a2a3a' : (unterminated ? '#c9922b' : '#4a7a6a');
  const path = document.createElementNS(NS, 'path');
  path.setAttribute('d', d);
  path.setAttribute('fill', 'none');
  path.setAttribute('stroke', edgeColor);
  path.setAttribute('stroke-width', hasFlits ? Math.min(3, 1 + Math.log1p(ed.flits)/3).toFixed(1) : '0.8');
  path.setAttribute('opacity', hasFlits ? '0.65' : '0.25');
  path.setAttribute('marker-end', hasFlits ? 'url(#arr-active)' : 'url(#arr)');
  if (unterminated) path.setAttribute('stroke-dasharray', '5,3');
  path.classList.add('dag-edge');
  path.dataset.src = edgeObj.v;
  path.dataset.dst = edgeObj.w;
  svg.appendChild(path);

  const mp = pts[Math.floor(pts.length/2)];
  const lbl = document.createElementNS(NS, 'text');
  lbl.setAttribute('x', mp.x + 6);
  lbl.setAttribute('y', mp.y - 4);
  lbl.setAttribute('font-size', '8');
  lbl.setAttribute('fill', !hasFlits ? '#3a3a5a' : (unterminated ? '#e0ab45' : '#5a8a7a'));
  lbl.setAttribute('font-family', "monospace");
  lbl.setAttribute('pointer-events', 'none');
  // Break the edge's traffic out by class: payload tiles, how many of those
  // carried a stop token, and whether the stream's end token arrived. An edge
  // with data but no end is a stream that never terminated.
  let cls = '';
  if (ed.flits) {
    const parts = [`${ed.n_data} data`];
    if (ed.n_stop) parts.push(`${ed.n_stop} stop`);
    parts.push(ed.n_end ? `${ed.n_end} end` : 'no end!');
    cls = `  ${parts.join(' · ')}`;
  }
  lbl.textContent = `ch${ed.out_pid}→ch${ed.dst_pid}` + cls;
  lbl.classList.add('dag-edge-lbl');
  lbl.dataset.src = edgeObj.v;
  lbl.dataset.dst = edgeObj.w;
  svg.appendChild(lbl);
});

g.nodes().forEach(id => {
  const n = g.node(id);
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

allNodes.forEach(el => {
  el.addEventListener('mouseenter', ev => {
    const n = nodeById[el.dataset.id];
    if (!n) return;
    if (n.has_shape_anomaly) playShapeAlarm();
    let html = `${n.ct_s}  g${n.sid}  ${n.coord}  ${n.ops}\n`;
    html += `Status: ${n.status}${n.is_source ? ' (source)' : ''}`
         + `  |  order: ${n.order_index}  |  ${n.total} payload flits`
         + `${n.is_source ? ' sent' : ' received'}`;
    const cc0 = n.cls_counts || {};
    const mix = CLS_ORDER.filter(k => cc0[k]).map(k => `${k}:${cc0[k]}`).join(' ');
    if (mix) html += `\n${mix}`;
    html += '\n';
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
    html += cfgTextLines(n);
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
      <span class="ct-badge">${n.ct_s}</span>
      <span class="sid-lbl">${n.id} · ${n.ops}</span>
      <span class="coord-lbl">${n.coord}</span>
      <span class="flit-cnt">${clsBadges(n)}</span>
    </div>
    <div class="tgt-row">→ ${(n.targets && n.targets[0]) || '— (sink)'}</div>
    <table><tbody>${pidHtml}</tbody></table>
    ${cfgHtml(n)}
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
    ap.add_argument("--graph", "-g", required=True, help="DAG JSON from HWSIM_ELASTICY_DAG_FILE")
    ap.add_argument(
        "--trace",
        "-t",
        default="",
        help="elasticy JSONL trace (optional; use empty for graph-only viz)",
    )
    ap.add_argument("-o", "--output", default="elasticy_viz.html")
    args = ap.parse_args()

    doc = load_graph(args.graph)
    nodes = doc.get("nodes") or []
    node_map, dag_edges = build_dag(nodes)
    print(f"Graph: {len(node_map)} groups", file=sys.stderr)

    if args.trace.strip():
        injects, delivers = load_trace_jsonl(args.trace)
        print(
            f"Trace: {len(injects)} inject records, {len(delivers)} deliver record(s)",
            file=sys.stderr,
        )
    else:
        injects, delivers = [], []

    summary = merge_trace(node_map, delivers, injects)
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
        f"Trace overlay: {terminated} terminated, {active} carried payload, "
        f"{idle} idle (no payload), {err_nodes} error, {shape_bad} shape≠flits "
        f"[{pending} with a partial trailing group]",
        file=sys.stderr,
    )
    cls_totals = Counter()
    for r in delivers:
        cls_totals[r.get("cls", CLS_DATA)] += 1
    print(
        "Flit classes delivered: "
        + ", ".join(
            f"{CLASS_LABEL[k]}={cls_totals[k]}" for k in CLASS_ORDER if cls_totals[k]
        ),
        file=sys.stderr,
    )
    if shape_bad:
        for nid, v in sorted(summary.items()):
            for line in v.get("shape_anomaly_lines", []):
                print(f"  {nid}: {line}", file=sys.stderr)
    html = generate_html(
        node_map, dag_edges, summary,
        title="elasticy simulator — groups + trace",
        subtitle="Groups as nodes, (group, port) pairs as channels. Status colors show activity and termination.",
        legend_operator="Group",
        badge_label="Group",
        page_title="elasticy viz",
    )
    with open(args.output, "w") as f:
        f.write(html)
    print(f"Written {args.output}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
