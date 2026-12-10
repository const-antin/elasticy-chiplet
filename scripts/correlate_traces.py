#!/usr/bin/env python3
"""
Cross-simulator trace correlation: dfsim ↔ bluesim.

Stage 2 of the correlation pipeline (see scripts/visualize_trace_correlation.py
for Stage 3). This is a *pure consumer* of four on-disk artifacts and emits a
single comparison-result JSON. It has no dependency on the Rust/BSV sources.

Both simulators descend from the same protobuf graph. The compiler now tags
every protobuf-level edge with a stable correlation key ``corr_key`` of the form
``"{producer_op_id}:{out_stream_idx}"`` (see hwsim channel_provenance):

  * dfsim emits ``corr_key`` per edge in ``dfsim_graph.json`` (joined to the
    trace via ``dam_ch`` == trace ``ch``).
  * bluesim PnR emits ``bluesim_channel_map.json`` mapping each group-external
    interconnect edge's destination ``(sid, compute_type, pid, x, y)`` -> ``corr_key``.

dfsim logs *every* edge; bluesim only logs *group-external* (cross-group) edges
that traverse the mesh interconnect. So the comparable set is the intersection of
corr_keys; edges present only in dfsim are EXPECTED (intra-group / synthetic),
not failures.

The comparison is over **token-stream structure**: the stop-token (st / t_st)
rank sequence per channel, reduced to a reconstructed logical shape plus a
per-level token-count distribution. No byte-level data comparison is performed.

Usage:
    python3 scripts/correlate_traces.py \
        --dfsim-graph  out/.../compiler/dfsim_graph.json \
        --dfsim-trace  out/.../compiler/dfsim_trace.jsonl \
        --bluesim-log  out/.../compiler/elasticy_bluesim.log \
        --channel-map  out/.../compiler/graph/bluesim_channel_map.json \
        --out          out/.../compiler/analysis/trace_correlation.json \
        [--program NAME]
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections import Counter, defaultdict
from typing import Any, Optional


# ════════════════════════════════════════════════════════════════════════════
# Shape reconstruction
#   Vendored verbatim from rustsim/tools/visualize_df_sim.py:reconstruct_shape and
#   elasticy/visualize_interconnect.py (identical algorithm in both). Kept inline
#   to keep this analyzer decoupled — no cross-directory sys.path imports.
# ════════════════════════════════════════════════════════════════════════════

def reconstruct_shape(end_levels: list[int]) -> tuple[list[int], int, int]:
    """Infer [dim_outer,…,dim_inner] from a sequence of stop-token ranks.

    Returns (shape, n_complete_outer, n_data_at_level0).
    """
    if not end_levels:
        return [], 0, 0
    mx = max(end_levels)
    if mx == 0:
        return [], 0, len(end_levels)
    dims = [0] * (mx + 1)
    shape: list[Optional[int]] = [None] * mx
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


def level_count_distribution(end_levels: list[int]) -> dict[str, int]:
    """``t_st`` value-count distribution, e.g. ``{"0":60,"1":3,"2":1}``.

    Independent of the iterative shape reconstruction; always accurate even when
    the operator emits irregular cycles. This is the primary structural fingerprint.
    """
    c = Counter(end_levels)
    return {str(k): c[k] for k in sorted(c)}


def _signature(end_levels: list[int]) -> dict[str, Any]:
    shape, n_complete, _ = reconstruct_shape(end_levels)
    return {
        "n": len(end_levels),
        "shape": shape,
        "n_complete": n_complete,
        "level_counts": level_count_distribution(end_levels),
    }


# ════════════════════════════════════════════════════════════════════════════
# dfsim side
# ════════════════════════════════════════════════════════════════════════════

def load_dfsim_graph(path: str) -> dict[int, str]:
    """Return ``dam_ch -> corr_key`` for edges that carry a (non-null) corr_key."""
    with open(path) as f:
        doc = json.load(f)
    out: dict[int, str] = {}
    for e in doc.get("edges", []):
        ck = e.get("corr_key")
        dam = e.get("dam_ch")
        if ck is None or dam is None:
            continue
        out[int(dam)] = str(ck)
    return out


_DF_JSON_RE = re.compile(r"^\s*\{.*\}\s*$")


def load_dfsim_trace(path: str) -> dict[int, dict[str, list[int]]]:
    """Bucket dfsim ``send`` data tokens by channel.

    Returns ``ch -> {"st": [...], "t_st": [...]}``. Standalone ``Message::End``
    tokens (kind == "End") are excluded — they have no bluesim counterpart and
    carry no shape rank.
    """
    by_ch: dict[int, dict[str, list[int]]] = defaultdict(lambda: {"st": [], "t_st": []})
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or not _DF_JSON_RE.match(line):
                continue
            try:
                o = json.loads(line)
            except json.JSONDecodeError:
                continue
            if o.get("dir") != "send" or "ch" not in o:
                continue
            msg = o.get("msg")
            if not isinstance(msg, dict):
                continue
            kind = msg.get("kind")
            if kind not in ("Tile", "Ref"):
                continue  # skip End and anything else
            st = int(msg.get("st", 0))
            t_st = int(msg.get("t_st", st))
            ch = int(o["ch"])
            by_ch[ch]["st"].append(st)
            by_ch[ch]["t_st"].append(t_st)
    return by_ch


# ════════════════════════════════════════════════════════════════════════════
# bluesim side
# ════════════════════════════════════════════════════════════════════════════

# Data-flit layout in the interconnect log:
#   ... body: tagged Tag_Data <tagged Tag_Tile 'hDATA, ST,'hENDHEX, TST>,
#       id: GlobalPortID { sid: StreamID { id: I, compute_type: T }, pid: P } ...
# We capture ST (physical stop rank) AND the optional trailing TST (logical stop
# rank). The existing elasticy/visualize_interconnect.py regex discards TST; we
# keep it so the logical-shape comparison can mirror dfsim's t_st.
_BLUE_RE = re.compile(
    r"\[CC:\s*(\d+)\]\s+VC Interconnect -> CU"
    r"\s+\[Port\s+(\d+)\]"
    r"\s+\((\d+),\s*(\d+)\)\s+to\s+\((\d+),\s*(\d+)\):"
    r"\s+Flit:\s+ChannelMessage\s*\{"
    r"\s*body:\s*tagged\s+Tag_Data\s+<tagged\s+(Tag_Tile|Tag_Ref)\s+"
    r"(.*?),"                       # 8: data hex
    r"\s*(\d+),"                    # 9: st (physical stop rank)
    r"\s*'h([0-9a-fA-F]+)"         # 10: end-flag hex
    r"(?:,\s*(\d+))?>"             # 11: optional t_st (logical stop rank)
    r".*?sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\}"  # 12,13
    r".*?pid:\s*(\d+)"             # 14
)

# Any interconnect data-flit line (used to detect whether DEBUG_INTERCONNECT was
# enabled at all, independent of our stricter capture above).
_BLUE_ANY_RE = re.compile(r"VC Interconnect -> CU")


def load_bluesim_trace(path: str) -> tuple[dict[tuple, dict[str, list[int]]], bool]:
    """Bucket bluesim data flits by destination ``(sid, ct, pid, x, y)``.

    Returns ``((sid,ct,pid,x,y) -> {"st":[...], "t_st":[...]}, debug_enabled)``.
    ``debug_enabled`` is True if any ``VC Interconnect -> CU`` line was present.
    """
    by_port: dict[tuple, dict[str, list[int]]] = defaultdict(lambda: {"st": [], "t_st": []})
    debug_enabled = False
    with open(path, errors="replace") as f:
        for line in f:
            if not debug_enabled and _BLUE_ANY_RE.search(line):
                debug_enabled = True
            m = _BLUE_RE.search(line)
            if not m:
                continue
            st = int(m.group(9))
            t_st = int(m.group(11)) if m.group(11) is not None else st
            sid = int(m.group(12))
            ct = m.group(13)
            pid = int(m.group(14))
            key = (sid, ct, pid, int(m.group(5)), int(m.group(6)))
            by_port[key]["st"].append(st)
            by_port[key]["t_st"].append(t_st)
    return by_port, debug_enabled


def load_channel_map(path: str) -> dict[tuple, list[str]]:
    """Return ``(sid, ct, pid, x, y) -> [corr_key, ...]``.

    Legacy maps use None coordinates and retain their globally unique IDs.

    Multiple corr_keys per destination port can arise from reconfiguration (a
    port reused across phases by different source groups). Kept as a list so the
    analyzer can flag ambiguity rather than silently mis-correlate.
    """
    with open(path) as f:
        doc = json.load(f)
    out: dict[tuple, list[str]] = defaultdict(list)
    for e in doc.get("edges", []):
        ck = e.get("corr_key")
        if ck is None:
            continue
        key = (int(e["dst_sid"]), str(e["dst_ct"]), int(e["dst_pid"]),
               int(e["dst_x"]) if "dst_x" in e else None,
               int(e["dst_y"]) if "dst_y" in e else None)
        if ck not in out[key]:
            out[key].append(str(ck))
    return out


# ════════════════════════════════════════════════════════════════════════════
# Comparison
# ════════════════════════════════════════════════════════════════════════════

def _shapes_equal(a: dict, b: dict) -> bool:
    return a["shape"] == b["shape"] and a["level_counts"] == b["level_counts"]


def correlate(dfsim_graph: str, dfsim_trace: str, bluesim_log: str,
              channel_map: str, program: str) -> dict[str, Any]:
    dam_to_ck = load_dfsim_graph(dfsim_graph)
    df_by_ch = load_dfsim_trace(dfsim_trace)
    blue_by_port, debug_enabled = load_bluesim_trace(bluesim_log)
    port_to_cks = load_channel_map(channel_map)

    # ── dfsim: aggregate per corr_key (a corr_key can map to >1 dam_ch on
    #    fan-out; concatenate their token streams). ──
    df_levels: dict[str, dict[str, list[int]]] = defaultdict(lambda: {"st": [], "t_st": []})
    df_dam: dict[str, list[int]] = defaultdict(list)
    for ch, ranks in df_by_ch.items():
        ck = dam_to_ck.get(ch)
        if ck is None:
            continue  # synthetic / untagged edge — not comparable
        df_levels[ck]["st"].extend(ranks["st"])
        df_levels[ck]["t_st"].extend(ranks["t_st"])
        df_dam[ck].append(ch)

    # ── bluesim: aggregate per corr_key via the channel map. ──
    blue_levels: dict[str, dict[str, list[int]]] = defaultdict(lambda: {"st": [], "t_st": []})
    blue_ports: dict[str, list[dict]] = defaultdict(list)
    ambiguous_cks: set[str] = set()
    bluesim_only_ports: list[dict] = []
    for port, ranks in blue_by_port.items():
        cks = port_to_cks.get(port) or port_to_cks.get((*port[:3], None, None))
        if not cks:
            bluesim_only_ports.append(
                {"dst_sid": port[0], "dst_ct": port[1], "dst_pid": port[2],
                 "dst_x": port[3], "dst_y": port[4],
                 "n": len(ranks["st"])}
            )
            continue
        if len(cks) > 1:
            ambiguous_cks.update(cks)
        # On reconfig ambiguity, attribute the port stream to every candidate
        # corr_key (flagged below); for the unambiguous common case this is 1:1.
        for ck in cks:
            blue_levels[ck]["st"].extend(ranks["st"])
            blue_levels[ck]["t_st"].extend(ranks["t_st"])
            blue_ports[ck].append(
                {"dst_sid": port[0], "dst_ct": port[1], "dst_pid": port[2],
                 "dst_x": port[3], "dst_y": port[4]}
            )

    all_cks = sorted(set(df_levels) | set(blue_levels))
    channels: list[dict] = []
    summary = Counter()

    for ck in all_cks:
        in_df = ck in df_levels
        in_blue = ck in blue_levels
        entry: dict[str, Any] = {"corr_key": ck}
        notes: list[str] = []

        df_sig_st = _signature(df_levels[ck]["st"]) if in_df else None
        df_sig_t = _signature(df_levels[ck]["t_st"]) if in_df else None
        blue_sig_st = _signature(blue_levels[ck]["st"]) if in_blue else None
        blue_sig_t = _signature(blue_levels[ck]["t_st"]) if in_blue else None

        if in_df:
            entry["dfsim"] = {"dam_ch": sorted(df_dam[ck]), "st": df_sig_st, "t_st": df_sig_t}
        if in_blue:
            entry["bluesim"] = {"ports": blue_ports[ck], "st": blue_sig_st, "t_st": blue_sig_t}
            if ck in ambiguous_cks:
                notes.append("ambiguous: destination port shared by multiple corr_keys (reconfig)")

        if in_df and in_blue:
            # Logical (t_st) is the primary structural comparison; physical (st)
            # is reported alongside and noted when they disagree.
            count_equal = df_sig_t["n"] == blue_sig_t["n"]
            shape_equal_t = _shapes_equal(df_sig_t, blue_sig_t)
            shape_equal_st = _shapes_equal(df_sig_st, blue_sig_st)
            if not count_equal:
                status = "count_mismatch"
            elif not shape_equal_t:
                status = "shape_mismatch"
            else:
                status = "match"
            if shape_equal_st != shape_equal_t:
                notes.append(f"st-rank shape_equal={shape_equal_st} differs from t_st-rank")
            entry["diff"] = {
                "count_delta": df_sig_t["n"] - blue_sig_t["n"],
                "shape_equal_t_st": shape_equal_t,
                "shape_equal_st": shape_equal_st,
            }
        elif in_df:
            status = "dfsim_only"
            notes.append("bluesim only logs cross-group interconnect flits; "
                         "intra-group / synthetic edges appear here as expected")
        else:
            status = "bluesim_only"
            notes.append("logged flits with a corr_key but no dfsim trace bucket")

        entry["status"] = status
        if notes:
            entry["notes"] = notes
        summary[status] += 1
        channels.append(entry)

    summary["total_corr_keys"] = len(all_cks)

    result: dict[str, Any] = {
        "program": program,
        "summary": dict(summary),
        "channels": channels,
        "meta": {
            "debug_interconnect_enabled": debug_enabled,
            "dfsim_graph": dfsim_graph,
            "dfsim_trace": dfsim_trace,
            "bluesim_log": bluesim_log,
            "channel_map": channel_map,
            "n_dfsim_tagged_channels": len(df_levels),
            "n_bluesim_corr_keys": len(blue_levels),
            "n_unmapped_bluesim_ports": len(bluesim_only_ports),
        },
    }
    if bluesim_only_ports:
        result["meta"]["unmapped_bluesim_ports"] = bluesim_only_ports[:50]
    if not debug_enabled:
        result["warning"] = (
            "No 'VC Interconnect -> CU' lines found in the bluesim log. Rebuild "
            "elasticy with BSC_DEFS=\"-D DEBUG_INTERCONNECT\" to emit per-flit "
            "interconnect logs; otherwise every channel will appear as dfsim_only."
        )
    return result


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dfsim-graph", required=True)
    ap.add_argument("--dfsim-trace", required=True)
    ap.add_argument("--bluesim-log", required=True)
    ap.add_argument("--channel-map", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--program", default="")
    args = ap.parse_args()

    for label, p in [("dfsim-graph", args.dfsim_graph), ("dfsim-trace", args.dfsim_trace),
                     ("bluesim-log", args.bluesim_log), ("channel-map", args.channel_map)]:
        if not os.path.exists(p):
            print(f"error: --{label} not found: {p}", file=sys.stderr)
            return 2

    program = args.program or os.path.basename(os.path.dirname(os.path.dirname(args.dfsim_graph)))
    result = correlate(args.dfsim_graph, args.dfsim_trace, args.bluesim_log,
                       args.channel_map, program)

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "w") as f:
        json.dump(result, f, indent=2)

    s = result["summary"]
    print(f"Wrote {args.out}")
    print(f"  program: {result['program']}  debug_interconnect={result['meta']['debug_interconnect_enabled']}")
    print(f"  match={s.get('match',0)} count_mismatch={s.get('count_mismatch',0)} "
          f"shape_mismatch={s.get('shape_mismatch',0)} "
          f"dfsim_only={s.get('dfsim_only',0)} bluesim_only={s.get('bluesim_only',0)} "
          f"total={s.get('total_corr_keys',0)}")
    if "warning" in result:
        print(f"  WARNING: {result['warning']}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
