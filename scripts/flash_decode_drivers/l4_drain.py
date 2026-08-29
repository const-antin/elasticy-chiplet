#!/usr/bin/env python3
"""Topology-independent drain verdict: did the graph finish and produce output?

`l4_verdict.py` keys off the reconvergent merge zip, so it reports "NO
RECONVERGENT MERGE ZIP FOUND" for merge forms that deliberately have no
reconvergence (ELASTICY_FLASH_DECODE_EXPW_MERGE / SIMPLE_MERGE). This check works
for any topology:
  - channels that carried tiles but never an End  (0 = fully drained)
  - tiles reaching each AddressWriter             (>0 = real output produced)
"""
import collections, json, os
G = json.load(open(os.environ["DF_GRAPH"]))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
tiles = collections.Counter(); ends = collections.Counter()
for line in open(os.environ["DF_TRACE"]):
    try: r = json.loads(line)
    except Exception: continue
    m = r.get("msg", {})
    if r.get("dir") != "send": continue
    if m.get("kind") == "Tile": tiles[r["ch"]] += 1
    elif m.get("kind") == "End": ends[r["ch"]] += 1
stuck = [c for c in tiles if tiles[c] and not ends[c]]
aw = []
for nid, n in sorted(nodes.items()):
    if "AddressWriter" not in n["operator"]:
        continue
    for ch in n.get("in_channels", []):
        aw.append((nid, ch, tiles[ch], "y" if ends[ch] else "NO"))
label = os.environ.get("LABEL", "run")
out_tiles = sum(t for _, _, t, _ in aw)
drained = len(stuck) == 0
print(f"  {label:<14} stuck_channels={len(stuck):<4} writer_tiles={out_tiles:<5} "
      f"{'*** DRAINED ***' if drained and out_tiles > 0 else ('NO OUTPUT' if drained else 'WEDGED')}")
for nid, ch, t, e in aw:
    print(f"      AddressWriter#{nid} ch{ch} tiles={t} End={e}")
