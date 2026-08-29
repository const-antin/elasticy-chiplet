#!/usr/bin/env python3
"""Solve for the merge Accum's correct rank from the measured `st` histogram.

`hwsim-df/operators/accum.rs` flushes on `tin.st >= self.rank` (st-based, NOT
t_st-based). So the number of tiles the Accum emits at rank r is exactly
`count(st >= r)` over its input channel. The merge needs it to emit `fast / C`
tiles, where `fast` is the count on the zip's unreduced fast path.

That makes the correct rank MEASURABLE instead of fitted: print the histogram,
print `count(st >= r)` for every r, and mark the r that hits the target.

Usage: DF_GRAPH=... DF_TRACE=... FD_C=2 python3 l4_st.py
"""
import collections
import json
import os
import sys

G = json.load(open(os.environ["DF_GRAPH"]))
C = int(os.environ.get("FD_C", "2"))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
prod = {c: n["graph_node_id"] for n in G["nodes"] for c in n.get("out_channels", [])}

st_hist = collections.defaultdict(collections.Counter)
tiles = collections.Counter()
for line in open(os.environ["DF_TRACE"]):
    try:
        r = json.loads(line)
    except Exception:
        continue
    if r.get("dir") != "send" or r["msg"]["kind"] != "Tile":
        continue
    st_hist[r["ch"]][r["msg"]["st"]] += 1
    tiles[r["ch"]] += 1


def ancestors(ch, limit=12):
    seen, stack = set(), [(ch, 0)]
    while stack:
        c, d = stack.pop()
        if c in seen or d > limit:
            continue
        seen.add(c)
        n = nodes.get(prod.get(c))
        if not n:
            continue
        outs = set(n.get("out_channels", []))
        for ic in n.get("in_channels", []):
            if ic not in outs:
                stack.append((ic, d + 1))
    return seen


# Locate the merge reconvergence exactly as l4_verdict.py does.
def consumers(ch):
    return [n["graph_node_id"] for n in G["nodes"] if ch in n.get("in_channels", [])]


found = None
for bc in G["nodes"]:
    if bc["operator"] != "Broadcast" or len(bc.get("out_channels", [])) < 2:
        continue
    ins = bc.get("in_channels", [])
    if not any(
        nodes.get(prod.get(c), {}).get("operator") == "TakeLast"
        for c in ancestors(ins[0]) | set(ins)
    ):
        continue
    outs = bc["out_channels"]
    for fast in outs:
        for t in consumers(fast):
            tn = nodes[t]
            if tn["operator"] != "Map" or len(tn.get("in_channels", [])) != 2:
                continue
            other = [c for c in tn["in_channels"] if c != fast]
            if not other:
                continue
            slow = other[0]
            anc = ancestors(slow)
            if not any(o in anc for o in outs if o != fast):
                continue
            # the reduce chain's FIRST channel: the Broadcast tap that is not `fast`
            reduce_tap = next(o for o in outs if o != fast and o in anc)
            found = (t, fast, slow, reduce_tap)
            break
        if found:
            break
    if found:
        break

if not found:
    print("NO RECONVERGENT MERGE ZIP FOUND")
    sys.exit(0)

nid, fast, slow, tap = found
n_fast = tiles[fast]
target = n_fast / C

print(f"merge zip = Map#{nid}   C={C}")
print(f"  fast path      ch{fast}: {n_fast} tiles")
print(f"  reduce tap     ch{tap}: {tiles[tap]} tiles")
print(f"  slow (reduced) ch{slow}: {tiles[slow]} tiles")
print(f"  the Accum must emit {n_fast}/{C} = {target:g} tiles\n")
print(f"  st histogram on the reduce tap (ch{tap}):")
for st in sorted(st_hist[tap]):
    print(f"    st={st}: {st_hist[tap][st]}")
print(f"\n  count(st >= r), i.e. what the Accum emits at rank r:")
mx = max(st_hist[tap], default=0)
for r in range(0, mx + 3):
    n = sum(v for st, v in st_hist[tap].items() if st >= r)
    mark = "   <== TARGET" if n == target else ""
    print(f"    rank {r}: {n}{mark}")
