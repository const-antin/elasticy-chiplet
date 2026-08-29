#!/usr/bin/env python3
"""st AND t_st histograms on the finals chain -- the st/t_st MISMATCH check.

`TakeLast` decides "last" from **t_st** against a static rank (its own module doc
says so explicitly, and that `st` cannot express it). The merge `Accum` decides
when to flush from **st** (`accum.rs`: `tin.st >= self.rank`). If the chunk
boundary is marked in t_st and the reducer only reads st, then no `accum_rank`
can ever reduce over chunks -- which matches the measurement that the st
histogram is identical at C=2 and C=4.

This prints both, so the C-dependence can be attributed to one or the other.
"""
import collections, json, os
G = json.load(open(os.environ["DF_GRAPH"]))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
prod = {c: n["graph_node_id"] for n in G["nodes"] for c in n.get("out_channels", [])}
st = collections.defaultdict(collections.Counter)
tst = collections.defaultdict(collections.Counter)
for line in open(os.environ["DF_TRACE"]):
    try: r = json.loads(line)
    except Exception: continue
    m = r.get("msg", {})
    if r.get("dir") == "send" and m.get("kind") == "Tile":
        st[r["ch"]][m["st"]] += 1
        tst[r["ch"]][m.get("t_st")] += 1
C = os.environ.get("FD_C", "?")
print(f"  C={C}")
for nid, n in sorted(nodes.items()):
    if n["operator"] not in ("TakeLast", "Select", "Bufferize"):
        continue
    for ch in n.get("out_channels", []):
        if not sum(st[ch].values()):
            continue
        h_s = " ".join(f"{k}:{v}" for k, v in sorted(st[ch].items()))
        h_t = " ".join(f"{k}:{v}" for k, v in sorted(tst[ch].items()))
        tot = sum(st[ch].values())
        print(f"    {n['operator']:<11}#{nid:<4} ch{ch:<5} n={tot:<4} st[{h_s}]   t_st[{h_t}]")
