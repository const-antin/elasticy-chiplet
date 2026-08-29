#!/usr/bin/env python3
"""Ordered (st, t_st) SEQUENCE on the finals chain -- not a histogram.

Histograms cannot distinguish a correct nesting from a mis-stamped one: at C=2
with 4 regions x 2 chunks the invariant predicts 8 chunk-ends of which 4 are also
region-ends, and the measured cumulative t_st counts (>=1:20, >=2:10, >=3:2)
contain neither 8 nor 4. Reading the sequence in order shows the actual level
structure, which is what a rank has to be derived from.

Env: DF_GRAPH DF_TRACE  [FD_NODE=<operator name substring>]
"""
import json, os, collections
G = json.load(open(os.environ["DF_GRAPH"]))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
want = os.environ.get("FD_NODE", "TakeLast")
watch = {}
for nid, n in sorted(nodes.items()):
    if want in n["operator"]:
        for ch in n.get("in_channels", [])[:1]:
            watch[ch] = f"{n['operator']}#{nid}.in"
        for ch in n.get("out_channels", [])[:1]:
            watch[ch] = f"{n['operator']}#{nid}.out"
        break
seqs = collections.defaultdict(list)
for line in open(os.environ["DF_TRACE"]):
    try: r = json.loads(line)
    except Exception: continue
    m = r.get("msg", {})
    if r.get("dir") != "send" or r["ch"] not in watch:
        continue
    if m.get("kind") == "Tile":
        seqs[r["ch"]].append(f"({m['st']},{m.get('t_st')})")
    else:
        seqs[r["ch"]].append(f"[{m.get('kind')}]")
for ch, label in watch.items():
    s = seqs[ch]
    print(f"  {label} ch{ch}  n={len([x for x in s if x.startswith('(')])}")
    for i in range(0, len(s), 10):
        print("      " + " ".join(s[i:i+10]))
