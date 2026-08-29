#!/usr/bin/env python3
"""Measured vs EXPECTED tile count per node, for the L4 dfsim trace.

`graph.json` carries `walk_shape_tiled` on every node -- the stream shape the
lowering itself believes that node walks. Its product is the number of tiles the
node must emit. Comparing that against the trace turns "slow=16, should it be 12
or 8?" into a per-node ratio, so the FIRST node that diverges is named instead of
guessed at.

Usage: DF_GRAPH=... DF_TRACE=... python3 l4_expected.py [--all]
"""
import collections
import json
import os
import sys

G = json.load(open(os.environ["DF_GRAPH"]))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
prod = {c: n["graph_node_id"] for n in G["nodes"] for c in n.get("out_channels", [])}

sent = collections.Counter()
ends = collections.Counter()
for line in open(os.environ["DF_TRACE"]):
    try:
        r = json.loads(line)
    except Exception:
        continue
    if r.get("dir") != "send":
        continue
    k = r["msg"]["kind"]
    if k == "Tile":
        sent[r["ch"]] += 1
    elif k == "End":
        ends[r["ch"]] += 1


def expected(n):
    ws = n.get("walk_shape_tiled")
    if not ws:
        return None
    try:
        p = 1
        for d in ws:
            p *= int(d)
        return p
    except (TypeError, ValueError):
        return None  # dynamic extent


show_all = "--all" in sys.argv
rows = []
for nid, n in sorted(nodes.items()):
    exp = expected(n)
    for ch in n.get("out_channels", []):
        got = sent[ch]
        if exp is None:
            verdict = "dyn"
        elif got == exp:
            verdict = "ok"
        elif exp and got % exp == 0:
            verdict = f"x{got // exp}"
        elif got and exp % got == 0:
            verdict = f"/{exp // got}"
        else:
            verdict = "OFF"
        if show_all or verdict not in ("ok", "dyn"):
            rows.append((nid, n["operator"], ch, got, exp, verdict,
                         "y" if ends[ch] else "NO"))

print(f"{'node':<6}{'operator':<16}{'ch':<6}{'got':>5}{'exp':>6}  {'ratio':<6}End")
for nid, op, ch, got, exp, v, e in rows:
    print(f"#{nid:<5}{op:<16}{ch:<6}{got:>5}{str(exp):>6}  {v:<6}{e}")
# COVERAGE MATTERS. On the L4 region 183 of 186 channels have a DYNAMIC
# `walk_shape_tiled` (`VarView`), so only 3 channels can be checked at all and
# "0 divergent channels" is a VACUOUS green -- it fooled me once. Always print
# the denominator, and treat `missing_End` (measured from the trace, not from the
# declared shape) as the real terminal-state signal.
n_dyn = sum(
    1
    for n in nodes.values()
    if expected(n) is None
    for _ in n.get("out_channels", [])
)
n_ch = sum(len(n.get("out_channels", [])) for n in nodes.values())
n_missing = sum(1 for ch in sent if sent[ch] and not ends[ch])
print(
    f"\n{len(rows)} divergent of {n_ch - n_dyn} CHECKABLE channel(s) "
    f"({n_dyn}/{n_ch} have a dynamic walk_shape_tiled and cannot be checked)"
)
print(f"{n_missing} channel(s) carried tiles but NO End token"
      + ("  <- the real signal" if n_missing else "  <- clean"))
