#!/usr/bin/env python3
"""st histogram along the whole chunked-scan -> TakeLast -> merge chain.

The point: find WHERE the per-chunk stop-token boundary is lost. A correct
per-chunk finals stream [B, KV, C] must show a boundary level whose count scales
like total/C. If no level does, no `accum_rank` can reduce over chunks -- the
information is not in the stream, and the defect is upstream of the Accum.
"""
import collections, json, os
G = json.load(open(os.environ["DF_GRAPH"]))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
prod = {c: n["graph_node_id"] for n in G["nodes"] for c in n.get("out_channels", [])}
st = collections.defaultdict(collections.Counter)
for line in open(os.environ["DF_TRACE"]):
    try: r = json.loads(line)
    except Exception: continue
    if r.get("dir") == "send" and r["msg"]["kind"] == "Tile":
        st[r["ch"]][r["msg"]["st"]] += 1
C = int(os.environ.get("FD_C", "2"))
print(f"C={C}   (a chunk boundary should give some level with count ~ total/C)")
print(f"{'node':<8}{'operator':<15}{'ch':<6}{'total':>6}  st histogram -> cumulative count(st>=r)")
for nid, n in sorted(nodes.items()):
    if n["operator"] not in ("Scan","Select","TakeLast","Broadcast","Filter",
                             "FilterLastTile","Bufferize","RepeatStatic","Map","Flatten"):
        continue
    for ch in n.get("out_channels", []):
        h = st[ch]
        tot = sum(h.values())
        if not tot: continue
        mx = max(h)
        cum = {r: sum(v for s, v in h.items() if s >= r) for r in range(mx + 2)}
        hs = " ".join(f"{s}:{h[s]}" for s in sorted(h))
        cs = " ".join(f">={r}:{cum[r]}" for r in sorted(cum) if r > 0)
        print(f"#{nid:<7}{n['operator']:<15}{ch:<6}{tot:>6}  [{hs}]  {cs}")
