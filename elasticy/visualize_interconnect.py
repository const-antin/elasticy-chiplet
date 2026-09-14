#!/usr/bin/env python3
"""Usage: python3 visualize_interconnect.py <logfile-or-DAM-run-dir> --config <PackedConfigs.bsv> [-o output.html]

Parses PackedConfigs.bsv using coordinate-aware node identities, overlays send
and receive traces (all chip_*.log files for DAM), and generates an interactive
HTML page using dagre.js for layout. End markers describe observed streams,
not scheduler completion. --json saves graph and per-port evidence for analysis.
"""

import re, sys, json, math
from collections import defaultdict
from pathlib import Path

# ═══════════════════════════════════════════════════════════════════════════
# BSV Config Parsing
# ═══════════════════════════════════════════════════════════════════════════

CONFIG_BLOCK_RE = re.compile(
    r"(Reconfigurable\w+Config)\s+config_\d+\s*=\s*\1\s*\{(.*?)\};", re.DOTALL)
ID_RE = re.compile(r"id:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\}")
PLACEMENT_RE = re.compile(
    r"placement:\s*tagged\s+Valid\s+Location\s*\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)\s*\}")
TARGET_RE = re.compile(
    r"GlobalPortID\s*\{\s*sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\},\s*pid:\s*(\d+)\s*\}")
TARGET_COORD_RE = re.compile(
    r"location:\s*Location\s*\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)")
OPERATOR_RE = re.compile(r"tagged\s+Valid\s+\(tagged\s+(Tag_\w+)\s")
READY_RE = re.compile(r"ready:\s*(True|False)")
ORDER_INDEX_RE = re.compile(r"order_index:\s*(\d+)")
# An operator slot: `<slot>: tagged Valid (tagged Tag_X XCfg{ ... })`. The
# `(tagged Tag_` guard skips non-operator slots like `placement`/`id`.
SLOT_RE = re.compile(r"(\w+):\s*tagged\s+Valid\s+\(tagged\s+(Tag_\w+)\s+\w+\s*\{")
_INT_RE = re.compile(r"-?\d+$")
_STRUCT_RE = re.compile(r"^\w+\s*\{(.*)\}$", re.DOTALL)
_FROM_INTEGER_RE = re.compile(r"^fromInteger\(\s*(-?\d+)\s*\)$")


def _matching_brace(text, open_pos, open_ch="{", close_ch="}"):
    """Index of the brace matching ``text[open_pos]`` (which must be ``open_ch``)."""
    depth = 0
    for i in range(open_pos, len(text)):
        c = text[i]
        if c == open_ch:
            depth += 1
        elif c == close_ch:
            depth -= 1
            if depth == 0:
                return i
    return -1


def _split_top_level(text, sep=","):
    """Split ``text`` on ``sep`` at brace/paren/angle depth zero."""
    parts, depth, start = [], 0, 0
    openers, closers = "({[<", ")}]>"
    for i, c in enumerate(text):
        if c in openers:
            depth += 1
        elif c in closers:
            depth -= 1
        elif c == sep and depth == 0:
            parts.append(text[start:i])
            start = i + 1
    parts.append(text[start:])
    return parts


def _decode_cons_list(text):
    """``Cons(a, Cons(b, Nil))`` → ``[a, b]`` (decoded); ``Nil`` → ``[]``."""
    text = text.strip()
    if text == "Nil":
        return []
    if text.startswith("Cons(") and text.endswith(")"):
        inner = text[len("Cons("):-1]
        head, tail = _split_top_level(inner, ",")[:2] if "," in inner else (inner, "Nil")
        return [decode_bsv_value(head)] + _decode_cons_list(tail)
    return [decode_bsv_value(text)]


def decode_bsv_value(text):
    """Decode a BSV value into a readable Python value.

    Handles the idioms found in ``PackedConfigs.bsv``; anything unrecognized is
    returned as its trimmed source string so the decoder never raises.
    """
    text = text.strip()
    if not text:
        return ""
    if text == "True":
        return True
    if text == "False":
        return False
    if text == "tagged Invalid":
        return None
    if text.startswith("tagged Valid "):
        return decode_bsv_value(text[len("tagged Valid "):])
    if text.startswith("vecFromListPad(") and text.endswith(")"):
        args = _split_top_level(text[len("vecFromListPad("):-1], ",")
        return _decode_cons_list(args[0])  # drop the trailing pad arg
    fi = _FROM_INTEGER_RE.match(text)
    if fi:
        return int(fi.group(1))
    if _INT_RE.match(text):
        return int(text)
    m = _STRUCT_RE.match(text)
    if m:
        return parse_struct_fields(m.group(1))
    return text


def parse_struct_fields(body):
    """Split a struct body into a ``{key: decoded_value}`` dict (nesting-aware)."""
    fields = {}
    for piece in _split_top_level(body, ","):
        piece = re.sub(r"/\*.*?\*/", "", piece, flags=re.DOTALL).strip()
        if ":" not in piece:
            continue
        key, _, value = piece.partition(":")
        key = key.strip()
        if key:
            fields[key] = decode_bsv_value(value)
    return fields


def parse_slot_configs(body):
    """Decode every operator slot in a config block body.

    Returns ``[{"slot", "tag", "fields"}, ...]`` in source order.
    """
    out = []
    for m in SLOT_RE.finditer(body):
        brace = body.index("{", m.start())
        end = _matching_brace(body, brace)
        if end < 0:
            continue
        out.append({
            "slot": m.group(1),
            "tag": m.group(2)[len("Tag_"):],
            "fields": parse_struct_fields(body[brace + 1:end]),
        })
    return out

OP_SHORT = {
    "Tag_Bufferize": "Buf", "Tag_BinaryMap": "BinMap", "Tag_UnaryMap": "UMap",
    "Tag_Accum": "Acc", "Tag_AccumBigTile": "AccBig",
    "Tag_Broadcast": "Bcast", "Tag_RepeatStatic": "RepS",
    "Tag_RepeatRef": "RepRef", "Tag_AR_Linear": "AR_Lin",
    "Tag_AR_Dynamic": "AR_Dyn", "Tag_AW_Linear": "AW_Lin", "Tag_Printer": "Print",
}
CT_SHORT = {
    "ComputeType_MMU": "MMU", "ComputeType_PMU": "PMU",
    "ComputeType_CU": "CU", "ComputeType_SU": "SU", "ComputeType_IO": "IO",
}


def parse_bsv_configs(path):
    with open(path) as f:
        text = f.read()
    configs = []
    for m in CONFIG_BLOCK_RE.finditer(text):
        body = m.group(2)
        id_m = ID_RE.search(body)
        if not id_m:
            continue
        sid, ct = int(id_m.group(1)), id_m.group(2)
        plc_m = PLACEMENT_RE.search(body)
        coord = [int(plc_m.group(1)), int(plc_m.group(2))] if plc_m else None
        targets_start = body.find("targets:")
        targets_text = body[targets_start:] if targets_start >= 0 else ""
        targets = []
        if targets_text:
            port_idx, pos = 0, 0
            while True:
                cp = targets_text.find("Cons(", pos)
                if cp < 0:
                    break
                nc = targets_text.find("Cons(", cp + 5)
                seg = targets_text[cp:nc] if nc > 0 else targets_text[cp:]
                gp = TARGET_RE.search(seg)
                if gp:
                    loc = TARGET_COORD_RE.search(seg)
                    targets.append({"out_pid": port_idx, "dst_sid": int(gp.group(1)),
                                    "dst_ct": gp.group(2), "dst_pid": int(gp.group(3)),
                                    "dst_coord": [int(loc.group(1)), int(loc.group(2))] if loc else None})
                port_idx += 1
                pos = cp + 5
        # Keep repeats. Collapsing them to one label per distinct tag hides
        # filled slots: a COMPUTE_DIRECT group holding UnaryMap in BOTH cu1 and
        # cu2 renders as a lone "UMap" and reads as a singleton with two slots
        # wasted, when it is in fact two thirds full. Show the multiplicity
        # instead so occupancy can be read off the node.
        ops_raw = OPERATOR_RE.findall(body)
        ops = []
        for o in ops_raw:
            short = OP_SHORT.get(o, o.replace("Tag_", ""))
            if ops and ops[-1].split("\u00d7")[0] == short:
                prev = ops[-1].split("\u00d7")
                ops[-1] = short + "\u00d7" + str(int(prev[1]) + 1 if len(prev) > 1 else 2)
            else:
                ops.append(short)
        ready_m = READY_RE.search(body)
        ready = ready_m.group(1) == "True" if ready_m else False
        oi_m = ORDER_INDEX_RE.search(body)
        order_index = int(oi_m.group(1)) if oi_m else 0
        configs.append({"sid": sid, "ct": ct, "coord": coord,
                        "targets": targets, "ops": ops, "ready": ready,
                        "order_index": order_index,
                        "configs": parse_slot_configs(body)})
    return configs


def node_key(sid, ct, coord=None):
    return f"{sid}_{ct}" + (f"@{coord[0]},{coord[1]}" if coord is not None else "")


def build_dag(configs):
    node_map = {}
    edges = []
    for cfg in configs:
        key = node_key(cfg["sid"], cfg["ct"], cfg["coord"])
        if key in node_map:
            raise ValueError(f"Duplicate configuration identity: {key}")
        node_map[key] = cfg
        for t in cfg["targets"]:
            edges.append({"src": key,
                          "dst": node_key(t["dst_sid"], t["dst_ct"], t.get("dst_coord")),
                          "out_pid": t["out_pid"], "dst_pid": t["dst_pid"]})
    return node_map, edges

# ═══════════════════════════════════════════════════════════════════════════
# Trace Parsing
# ═══════════════════════════════════════════════════════════════════════════

# Tag_Data now carries Tuple3#(Data, StopToken, TileSt) -- the old inline
# EndToken flag field has been dropped (stream termination is instead
# signalled by a standalone Tag_EndToken message, see TRACE_ENDTOKEN_RE). The
# legacy hex flag is matched-but-ignored below so older logs still parse.
TRACE_DATA_RE = re.compile(
    r"\[CC:\s*(\d+)\]\s+VC Interconnect -> CU"
    r"\s+\[Port\s*(\d+)\]"
    r"\s+\((\d+),\s*(\d+)\)\s+to\s+\((\d+),\s*(\d+)\):"
    r"\s+Flit:\s+ChannelMessage\s*\{"
    r"\s*body:\s*tagged\s+Tag_Data\s+<tagged\s+(Tag_Tile|Tag_Ref)\s+"
    r"(.*?),"
    r"\s*(\d+)"                          # StopToken (drives shape reconstruction)
    r"(?:,\s*'h[0-9a-fA-F]+)?"           # legacy end-token flag, dropped; ignored if present
    r"(?:,\s*\d+)?>"                     # TileSt, unused
    r".*?sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\}"
    r".*?pid:\s*(\d+)")

# Standalone end-of-stream marker: no Tag_Data wrapper, no payload.
TRACE_ENDTOKEN_RE = re.compile(
    r"\[CC:\s*(\d+)\]\s+VC Interconnect -> CU"
    r"\s+\[Port\s*(\d+)\]"
    r"\s+\((\d+),\s*(\d+)\)\s+to\s+\((\d+),\s*(\d+)\):"
    r"\s+Flit:\s+ChannelMessage\s*\{"
    r"\s*body:\s*tagged\s+Tag_EndToken\b"
    r".*?sid:\s*StreamID\s*\{\s*id:\s*(\d+),\s*compute_type:\s*(\w+)\s*\}"
    r".*?pid:\s*(\d+)")


def parse_trace(path):
    path = Path(path)
    paths = sorted(path.glob("chip_*.log")) if path.is_dir() else [path]
    if not paths:
        raise ValueError(f"No chip_*.log files in {path}")
    recs = []
    for logfile in paths:
        with open(logfile) as f:
            for line in f:
                direction = "send" if "CU -> VC Interconnect" in line else "receive"
                line = line.replace("CU -> VC Interconnect", "VC Interconnect -> CU")
                m = TRACE_DATA_RE.search(line)
                if m:
                    recs.append({"cycle": int(m.group(1)), "end_level": int(m.group(9)),
                                 "sid": int(m.group(10)), "ct": m.group(11), "pid": int(m.group(12)),
                                 "kind": "data", "direction": direction,
                                 "src_coord": [int(m.group(3)), int(m.group(4))],
                                 "dst_coord": [int(m.group(5)), int(m.group(6))]})
                    continue
                m = TRACE_ENDTOKEN_RE.search(line)
                if m:
                    recs.append({"cycle": int(m.group(1)),
                                 "sid": int(m.group(7)), "ct": m.group(8), "pid": int(m.group(9)),
                                 "kind": "end", "direction": direction,
                                 "src_coord": [int(m.group(3)), int(m.group(4))],
                                 "dst_coord": [int(m.group(5)), int(m.group(6))]})
    return sorted(recs, key=lambda r: r["cycle"])

# ═══════════════════════════════════════════════════════════════════════════
# Shape Reconstruction
# ═══════════════════════════════════════════════════════════════════════════

def reconstruct_shape(end_levels):
    if not end_levels:
        return [], 0, 0
    mx = max(end_levels)
    if mx == 0:
        return [], 0, len(end_levels)
    dims = [0] * (mx + 1)
    shape = [None] * mx
    for el in end_levels:
        dims[0] += 1
        if el > 0:
            for lv in range(el):
                if shape[lv] is None:
                    shape[lv] = dims[lv]
                dims[lv + 1] += 1
                dims[lv] = 0
    return list(reversed(shape)), dims[mx], dims[0]

# ═══════════════════════════════════════════════════════════════════════════
# Merge config + trace → JSON-serialisable dicts
# ═══════════════════════════════════════════════════════════════════════════

def merge(node_map, trace_recs, dag_edges=None):
    by_node = defaultdict(lambda: defaultdict(list))
    sent_flows = defaultdict(list)
    for r in trace_recs:
        if r.get("direction", "receive") == "receive":
            by_node[node_key(r["sid"], r["ct"], r.get("dst_coord"))][r["pid"]].append(r)
        else:
            sent_flows[(node_key(r["sid"], r["ct"], r.get("dst_coord")),
                        r["pid"], tuple(r.get("src_coord", [])))].append(r)
    required = defaultdict(set)
    outgoing = defaultdict(list)
    for e in dag_edges or []:
        required[e["dst"]].add(e["dst_pid"])
        outgoing[e["src"]].append(e)

    summary = {}
    for key, cfg in node_map.items():
        pids = {}
        pr = by_node.get(key, {})
        ports = required[key]
        trace_side = "inputs"
        if not ports and outgoing[key]:
            trace_side = "outputs"
            ports = {e["out_pid"] for e in outgoing[key]}
            pr = {e["out_pid"]: sent_flows[(e["dst"], e["dst_pid"], tuple(cfg["coord"] or []))]
                  for e in outgoing[key]}
        for pid in sorted(set(pr) | ports):
            recs = sorted(pr.get(pid, []), key=lambda r: r["cycle"])
            data_recs = [r for r in recs if r["kind"] == "data"]
            end_recs = [r for r in recs if r["kind"] == "end"]
            el = [r["end_level"] for r in data_recs]
            shape, nc, pend = reconstruct_shape(el)
            nd = len(data_recs)
            ne = len(end_recs)
            shape_s = f'[{nc},{"×".join(str(s) for s in shape)}]' if shape else f'{len(recs)}?'
            pids[str(pid)] = {"shape": shape, "shape_s": shape_s,
                              "n_complete": nc, "pending": pend,
                              "n_data": nd, "n_end": ne, "total": len(recs),
                              "first_cycle": recs[0]["cycle"] if recs else None,
                              "last_cycle": recs[-1]["cycle"] if recs else None,
                              "end_tail": el[-8:]}
        total = sum(p["total"] for p in pids.values())
        has_pending = any(p["pending"] > 0 and p["n_end"] == 0 for p in pids.values())
        terminated = total > 0 and all(p["n_end"] > 0 for p in pids.values()) and not has_pending
        summary[key] = {"pids": pids, "total": total, "has_pending": has_pending,
                        "has_trace": total > 0, "terminated": terminated, "trace_side": trace_side}
    return summary

# ═══════════════════════════════════════════════════════════════════════════
# Emit data + HTML shell with dagre.js layout
# ═══════════════════════════════════════════════════════════════════════════

def edge_activity(node_map, dag_edges, trace):
    flows = defaultdict(list)
    for r in trace:
        flows[(node_key(r["sid"], r["ct"], r.get("dst_coord")),
               r["pid"], tuple(r.get("src_coord", [])))].append(r)
    out = []
    for e in dag_edges:
        records = flows[(e["dst"], e["dst_pid"], tuple(node_map[e["src"]]["coord"] or []))]
        sent = [r for r in records if r.get("direction") == "send"]
        received = [r for r in records if r.get("direction", "receive") == "receive"]
        out.append(dict(e, flits=len(received), sent=len(sent),
                        end_received=sum(r["kind"] == "end" for r in received),
                        last_cycle=max((r["cycle"] for r in received), default=None)))
    return out


def generate_html(node_map, dag_edges, summary, trace=None):
    # Build JSON-safe node list
    nodes_json = []
    for key, cfg in node_map.items():
        ns = summary.get(key, {})
        ct_s = CT_SHORT.get(cfg["ct"], cfg["ct"])
        pid_lines = []
        for pid_s in sorted(ns.get("pids", {}).keys(), key=int):
            p = ns["pids"][pid_s]
            icon = "⏳" if p["pending"] > 0 else ("✓" if p["n_end"] > 0 else "…")
            side = "out" if ns.get("trace_side") == "outputs" else "in"
            pid_lines.append(f'{side} p{pid_s}: {p["shape_s"]} {icon}  data:{p["n_data"]} end:{p["n_end"]} last:{p["last_cycle"]}')
        if ns.get("has_pending"):
            status = "pending"
        elif ns.get("terminated"):
            status = "terminated"
        elif ns.get("has_trace"):
            status = "active"
        else:
            status = "idle"
        coord_s = f'({cfg["coord"][0]},{cfg["coord"][1]})' if cfg["coord"] else ""
        nodes_json.append({
            "id": key, "sid": cfg["sid"], "ct": cfg["ct"], "ct_s": ct_s,
            "ops": " · ".join(cfg["ops"]),
            "coord": coord_s,
            "order_index": cfg.get("order_index", 0),
            "total": ns.get("total", 0),
            "status": status,
            "pid_lines": pid_lines,
            "configs": cfg.get("configs", []),
            "targets": [f'p{t["out_pid"]}→{CT_SHORT.get(t["dst_ct"],t["dst_ct"])} s{t["dst_sid"]}.p{t["dst_pid"]}'
                        for t in cfg["targets"]],
        })

    edges_json = edge_activity(node_map, dag_edges, trace or [])

    return HTML_TEMPLATE.replace("/*__NODES__*/", json.dumps(nodes_json, indent=2)) \
                        .replace("/*__EDGES__*/", json.dumps(edges_json, indent=2))


HTML_TEMPLATE = r"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Interconnect DAG + Trace</title>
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
.cards { display:grid; grid-template-columns:repeat(auto-fill,minmax(780px,1fr)); gap:12px;
         padding:0 24px 32px; }
.card { background:#16213e; border-radius:8px; padding:12px 14px; border-left:4px solid #888; }
.card.st-pending { box-shadow:0 0 0 1px rgba(255,193,7,.4); }
.card.st-idle { opacity:.45; }
.card.st-terminated { box-shadow:0 0 0 1px rgba(82,183,136,.3); }
.card-hdr { display:flex; align-items:center; gap:10px; margin-bottom:4px; }
.ct-badge { color:#fff; font-weight:700; font-size:11px; padding:2px 8px; border-radius:4px; }
.sid-lbl { font-weight:700; font-size:15px; }
.coord-lbl { color:#888; font-size:12px; }
.ops-lbl { color:#aaa; font-size:11px; font-style:italic; }
.flit-cnt { margin-left:auto; color:#888; font-size:12px; }
.tgt-row { color:#777; font-size:11px; margin-bottom:8px; }
.cfg-block { margin:4px 0 8px; }
.cfg-slot { margin-bottom:4px; }
.cfg-tag { color:#7fd1ff; font-weight:600; }
.cfg-slotname { color:#888; font-size:10px; }
.cfg-tbl { width:100%; border-collapse:collapse; margin:2px 0 0; }
.cfg-tbl td { padding:1px 8px 1px 0; font-size:10.5px; vertical-align:top; }
.cfg-k { color:#9aa; white-space:nowrap; }
.cfg-v { color:#d7d7e0; font-family:monospace; word-break:break-word; }
table { width:100%; border-collapse:collapse; font-size:12px; }
th { text-align:left; color:#888; font-weight:500; padding:4px 8px; border-bottom:1px solid #2a2a4a; }
td { padding:4px 8px; border-bottom:1px solid #1e1e3a; vertical-align:middle; }
.pid-c { font-weight:600; }
.num { text-align:right; }
.data-c { color:#ffc107; }
.end-c { color:#52b788; }
.shape-c code { background:#0f3460; padding:2px 6px; border-radius:3px; color:#7ec8e3; }
.badge { display:inline-block; padding:1px 7px; border-radius:3px; font-size:11px; font-weight:600; }
.badge.ok { background:#1b4332; color:#52b788; }
.badge.pend { background:#5a3000; color:#ffc107; }
.cycles { color:#999; }
.tail code { color:#aaa; font-size:11px; }
.no-trace { color:#555; font-style:italic; text-align:center; }
</style></head><body>
<div class="header">
<h2>Interconnect DAG + Trace</h2>
<p class="subtitle">
  DAG from PackedConfigs.bsv · Trace overlaid · Layout by dagre.js ·
  Shape: <code>[n_complete, dim_outer, …, dim_inner]</code>
</p>
<div class="legend">
  <span><span class="sw" style="background:#9b59b6"></span>IO</span>
  <span><span class="sw" style="background:#d9534f"></span>PMU</span>
  <span><span class="sw" style="background:#4a90d9"></span>MMU</span>
  <span><span class="sw" style="background:#5cb85c"></span>CU</span>
  <span style="margin-left:16px"><span class="sw" style="background:#ffc107;border-color:#ffc107"></span>Pending</span>
  <span><span class="sw" style="background:#52b788;border-color:#52b788"></span>Streams ended (inputs, or outputs for sources; not scheduler completion)</span>
  <span><span class="sw" style="background:#7ec8e3;border-color:#7ec8e3"></span>Active</span>
  <span><span class="sw" style="background:#333;border-color:#555"></span>Idle</span>
</div>
</div>
<div id="tooltip" class="tooltip"></div>
<div style="margin:12px 24px;display:flex;gap:8px;align-items:center">
  <button id="fit-graph">Fit graph</button><button id="actual-size">100%</button>
  <label for="focus-node">Focus node:</label><select id="focus-node"><option value="">Choose a node</option></select>
  <button id="focus-output">Focus output</button>
</div>
<div class="graph-wrap" style="height:70vh"><svg id="dag-svg"></svg></div>
<h3>Node Detail</h3>
<div id="cards" class="cards"></div>

<script>
const NS = 'http://www.w3.org/2000/svg';
const ctColors = {
  ComputeType_IO:'#9b59b6', ComputeType_PMU:'#d9534f',
  ComputeType_MMU:'#4a90d9', ComputeType_CU:'#5cb85c',
};
const statusColors = {
  pending: {stroke:'#ffc107', bg:'#2a2200'},
  terminated: {stroke:'#52b788', bg:'#152218'},
  active: {stroke:'#7ec8e3', bg:'#162236'},
  idle: {stroke:'#333', bg:'#1a1a30'},
};

const nodes = /*__NODES__*/;
const edges = /*__EDGES__*/;

const nodeById = {};
nodes.forEach(n => nodeById[n.id] = n);

// ====== Dagre layout ======
const g = new dagre.graphlib.Graph({multigraph:true});
g.setGraph({ rankdir:'TB', nodesep:22, ranksep:55, marginx:30, marginy:30 });
g.setDefaultEdgeLabel(() => ({}));

nodes.forEach(n => {
  const nPids = n.pid_lines.length;
  const w = Math.max(170, 14 + Math.max(n.ops.length, (n.ct_s + ' s' + n.sid).length) * 7.5,
                    ...n.pid_lines.map(line => 14 + line.length * 5.5));
  const h = 52 + Math.max(0, nPids - 1) * 13;
  g.setNode(n.id, { width: w, height: h, ...n });
});
edges.forEach((e, i) => {
  if (e.src !== e.dst) {
    g.setEdge(e.src, e.dst, { ...e }, String(i));
  }
});
dagre.layout(g);

const svg = document.getElementById('dag-svg');
const graph = g.graph();
svg.setAttribute('width', graph.width + 60);
svg.setAttribute('height', graph.height + 60);
svg.setAttribute('viewBox', `0 0 ${graph.width+60} ${graph.height+60}`);
const graphWrap = document.querySelector('.graph-wrap');
function setZoom(scale) {
  svg.setAttribute('width', (graph.width + 60) * scale);
  svg.setAttribute('height', (graph.height + 60) * scale);
}
function fitGraph() {
  setZoom(Math.min(graphWrap.clientWidth / (graph.width + 60), graphWrap.clientHeight / (graph.height + 60)));
  graphWrap.scrollTo(0, 0);
}
function focusNode(id) {
  const n = g.node(id);
  if (!n) return;
  setZoom(1);
  graphWrap.scrollTo(Math.max(0, n.x - graphWrap.clientWidth / 2), Math.max(0, n.y - graphWrap.clientHeight / 2));
  document.getElementById('focus-node').value = id;
}
nodes.forEach(n => {
  const option = document.createElement('option'); option.value = n.id;
  option.textContent = `${n.ct_s} s${n.sid} ${n.coord} ${n.ops}`;
  document.getElementById('focus-node').appendChild(option);
});
document.getElementById('focus-node').onchange = e => focusNode(e.target.value);
document.getElementById('fit-graph').onclick = fitGraph;
document.getElementById('actual-size').onclick = () => setZoom(1);
document.getElementById('focus-output').onclick = () => {
  const n = nodes.find(n => n.configs.some(c => c.tag === 'AW_Linear'));
  if (n) focusNode(n.id);
};
fitGraph();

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
  const edgeTitle = document.createElementNS(NS, 'title');
  edgeTitle.textContent = `Sent ${ed.sent}; received ${ed.flits}; End received ${ed.end_received}; last receive cycle ${ed.last_cycle ?? 'none'}`;
  path.appendChild(edgeTitle);
  svg.appendChild(path);

  // Label at midpoint
  const mp = pts[Math.floor(pts.length/2)];
  const lbl = document.createElementNS(NS, 'text');
  lbl.setAttribute('x', mp.x + 6);
  lbl.setAttribute('y', mp.y - 4);
  lbl.setAttribute('font-size', '8');
  lbl.setAttribute('fill', hasFlits ? '#5a8a7a' : '#2a2a4a');
  lbl.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
  lbl.setAttribute('pointer-events', 'none');
  let lt = `p${ed.out_pid}→p${ed.dst_pid}`;
  if (ed.flits) lt += ` [${ed.flits}]`;
  lbl.textContent = lt;
  lbl.classList.add('dag-edge-lbl');
  lbl.dataset.src = e.v;
  lbl.dataset.dst = e.w;
  svg.appendChild(lbl);
});

// Self-loop indicators
edges.forEach(e => {
  if (e.src === e.dst) {
    const n = g.node(e.src);
    if (!n) return;
    const x = n.x + n.width/2 - 4, y = n.y - n.height/2 + 4;
    const c = document.createElementNS(NS, 'text');
    c.setAttribute('x', x); c.setAttribute('y', y);
    c.setAttribute('font-size', '10'); c.setAttribute('fill', '#666');
    c.setAttribute('pointer-events', 'none');
    c.textContent = '↺';
    svg.appendChild(c);
  }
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

  // Background rect
  const rect = document.createElementNS(NS, 'rect');
  rect.classList.add('node-bg');
  rect.setAttribute('x', x); rect.setAttribute('y', y);
  rect.setAttribute('width', n.width); rect.setAttribute('height', n.height);
  rect.setAttribute('rx', '8'); rect.setAttribute('fill', sc.bg);
  rect.setAttribute('stroke', sc.stroke); rect.setAttribute('stroke-width', '1.5');
  if (n.status === 'pending') rect.setAttribute('filter', 'url(#glow-pend)');
  grp.appendChild(rect);

  // Color bar
  const bar = document.createElementNS(NS, 'rect');
  bar.setAttribute('x', x); bar.setAttribute('y', y);
  bar.setAttribute('width', '5'); bar.setAttribute('height', n.height);
  bar.setAttribute('rx', '3'); bar.setAttribute('fill', color);
  grp.appendChild(bar);

  // Title
  const title = document.createElementNS(NS, 'text');
  title.setAttribute('x', x + 12); title.setAttribute('y', y + 16);
  title.setAttribute('font-size', '12'); title.setAttribute('font-weight', '700');
  title.setAttribute('fill', color); title.setAttribute('pointer-events', 'none');
  title.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
  title.textContent = `${n.ct_s} s${n.sid} ${n.coord}` + (n.order_index ? ` [o${n.order_index}]` : '');
  grp.appendChild(title);

  // Coord + ops
  const sub = document.createElementNS(NS, 'text');
  sub.setAttribute('x', x + 12); sub.setAttribute('y', y + 28);
  sub.setAttribute('font-size', '9'); sub.setAttribute('fill', '#888');
  sub.setAttribute('pointer-events', 'none');
  sub.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
  sub.textContent = n.ops || '—';
  grp.appendChild(sub);

  // Per-pid summary lines
  n.pid_lines.forEach((line, i) => {
    const t = document.createElementNS(NS, 'text');
    t.setAttribute('x', x + 12); t.setAttribute('y', y + 42 + i * 13);
    t.setAttribute('font-size', '9');
    t.setAttribute('fill', line.includes('⏳') ? '#ffc107' : (line.includes('✓') ? '#7ec8e3' : '#666'));
    t.setAttribute('pointer-events', 'none');
    t.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
    t.textContent = line;
    grp.appendChild(t);
  });

  if (!n.pid_lines.length) {
    const t = document.createElementNS(NS, 'text');
    t.setAttribute('x', x + 12); t.setAttribute('y', y + 42);
    t.setAttribute('font-size', '9'); t.setAttribute('fill', '#444');
    t.setAttribute('font-style', 'italic'); t.setAttribute('pointer-events', 'none');
    t.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
    t.textContent = 'no trace';
    grp.appendChild(t);
  }

  // Status dot
  const dot = document.createElementNS(NS, 'circle');
  dot.setAttribute('cx', x + n.width - 10); dot.setAttribute('cy', y + 12);
  dot.setAttribute('r', '4'); dot.setAttribute('fill', sc.stroke);
  grp.appendChild(dot);

  // Flit count
  if (n.total > 0) {
    const fc = document.createElementNS(NS, 'text');
    fc.setAttribute('x', x + n.width - 20); fc.setAttribute('y', y + 15);
    fc.setAttribute('font-size', '8'); fc.setAttribute('fill', '#666');
    fc.setAttribute('text-anchor', 'end'); fc.setAttribute('pointer-events', 'none');
    fc.setAttribute('font-family', "'SF Mono','Menlo','Consolas',monospace");
    fc.textContent = n.total + 'f';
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

// ====== Config formatting (decoded from PackedConfigs.bsv) ======
function fmtCfgVal(v) {
  if (v === null) return 'Invalid';
  if (Array.isArray(v)) return '[' + v.map(fmtCfgVal).join(', ') + ']';
  if (typeof v === 'object') return '{' + Object.entries(v).map(([k, x]) => k + ': ' + fmtCfgVal(x)).join(', ') + '}';
  return String(v);
}
function cfgTextLines(n) {
  if (!n.configs || !n.configs.length) return '';
  let s = '\n\nConfig:';
  n.configs.forEach(c => {
    s += `\n  ${c.slot}: ${c.tag}`;
    Object.entries(c.fields || {}).forEach(([k, v]) => { s += `\n    ${k} = ${fmtCfgVal(v)}`; });
  });
  return s;
}
function cfgHtml(n) {
  if (!n.configs || !n.configs.length) return '';
  const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;');
  let s = '<div class="cfg-block">';
  n.configs.forEach(c => {
    s += `<div class="cfg-slot"><span class="cfg-tag">${esc(c.tag)}</span> <span class="cfg-slotname">${esc(c.slot)}</span>`;
    const fs = Object.entries(c.fields || {});
    if (fs.length) s += '<table class="cfg-tbl">' + fs.map(([k, v]) =>
      `<tr><td class="cfg-k">${esc(k)}</td><td class="cfg-v">${esc(fmtCfgVal(v))}</td></tr>`).join('') + '</table>';
    s += '</div>';
  });
  return s + '</div>';
}

allNodes.forEach(el => {
  el.addEventListener('mouseenter', ev => {
    const n = nodeById[el.dataset.id];
    if (!n) return;
    let html = `<b>${n.ct_s} s${n.sid}</b>  ${n.coord}  ${n.ops}\n`;
    html += `Status: ${n.status}  |  ${n.total} flits  |  order: ${n.order_index}\n`;
    if (n.pid_lines.length) html += '\n' + n.pid_lines.join('\n');
    html += cfgTextLines(n);
    if (n.targets.length) html += '\n\nTargets: ' + n.targets.join(' · ');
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
const ctColorMap = ctColors;

nodes.forEach(n => {
  const ns = n;
  const color = ctColorMap[n.ct] || '#888';
  const sc = n.status;

  let pidHtml = '';
  const pids = (nodeById[n.id] || {}).pid_lines || [];
  // We need the raw summary for the table - re-derive from edges + summary
  // Actually we serialized pid info in pid_lines only as strings.
  // For the detail cards, let's just show the pid_lines in a simpler format.
  if (pids.length) {
    pidHtml = pids.map(l => `<tr><td colspan="8" style="font-size:12px;color:#bbb;padding:3px 8px"><code>${l.replace(/</g,'&lt;')}</code></td></tr>`).join('');
  } else {
    pidHtml = '<tr><td colspan="8" class="no-trace">No trace data</td></tr>';
  }

  const card = document.createElement('div');
  card.className = `card st-${sc}`;
  card.style.borderLeftColor = color;
  card.innerHTML = `
    <div class="card-hdr">
      <span class="ct-badge" style="background:${color}">${n.ct_s}</span>
      <span class="sid-lbl">sid ${n.sid}</span>
      <span class="coord-lbl">${n.coord}</span>
      <span class="coord-lbl" style="color:#b0a0ff">order: ${n.order_index}</span>
      <span class="ops-lbl">${n.ops}</span>
      <span class="flit-cnt">${n.total} flits</span>
    </div>
    <div class="tgt-row">→ ${n.targets.length ? n.targets.join(' · ') : '— (sink)'}</div>
    ${cfgHtml(n)}
    <table><tbody>${pidHtml}</tbody></table>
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
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("logfile", help="Simulation log file or DAM run directory containing chip_*.log")
    p.add_argument("--config", "-c", required=True, help="PackedConfigs.bsv file")
    p.add_argument("-o", "--output", default="interconnect_viz.html")
    p.add_argument("--json", dest="json_output", help="Also save the decoded graph and trace summary")
    args = p.parse_args()

    configs = parse_bsv_configs(args.config)
    print(f"Parsed {len(configs)} configs from {args.config}")
    node_map, dag_edges = build_dag(configs)
    print(f"  {len(node_map)} nodes, {len(dag_edges)} edges")

    trace = parse_trace(args.logfile)
    print(f"Parsed {len(trace)} trace flits from {args.logfile}")

    summary = merge(node_map, trace, dag_edges)
    active = sum(1 for v in summary.values() if v["has_trace"])
    terminated = sum(1 for v in summary.values() if v["terminated"])
    pending = sum(1 for v in summary.values() if v["has_pending"])
    idle = sum(1 for v in summary.values() if not v["has_trace"])
    print(f"  {active} active, {terminated} terminated, {pending} pending, {idle} idle")

    html = generate_html(node_map, dag_edges, summary, trace)
    with open(args.output, "w") as f:
        f.write(html)
    print(f"Written to {args.output}")
    if args.json_output:
        Path(args.json_output).write_text(json.dumps({
            "nodes": node_map, "edges": edge_activity(node_map, dag_edges, trace),
            "summary": summary}, indent=2))


if __name__ == "__main__":
    main()
