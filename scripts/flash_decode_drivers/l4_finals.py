#!/usr/bin/env python3
"""Check the per-chunk finals invariant: TakeLast must emit exactly regions x C.

Rationale. The chunked scan's own output count matches theory at every C
(measured: Select emits regions x C x steps_per_chunk = 32 at C=2,4,8), so the
scan is right. Each `TakeLast` taps ONE final per (region, chunk), so it must emit
regions x C tiles, where regions = FD_BATCH x FD_KV_HEADS. In the one COMPLETE
(drained) run available it emitted 20 where the invariant demands 8 -- so
TakeLast over-emits, upstream of the merge Accum.

This invariant is the right target because it is C-SCALABLE: unlike a fitted
`accum_rank`, "emits regions x C" is a single statement that must hold at every C.

Env: DF_GRAPH DF_TRACE FD_C FD_BATCH FD_KV_HEADS
"""
import collections, json, os
G = json.load(open(os.environ["DF_GRAPH"]))
C = int(os.environ.get("FD_C", "2"))
B = int(os.environ.get("FD_BATCH", "2"))
KV = int(os.environ.get("FD_KV_HEADS", "2"))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
tiles = collections.Counter()
for line in open(os.environ["DF_TRACE"]):
    try: r = json.loads(line)
    except Exception: continue
    if r.get("dir") == "send" and r["msg"]["kind"] == "Tile":
        tiles[r["ch"]] += 1
# WARNING: this expected count is KNOWN WRONG and the script's verdict must not
# be trusted until it is re-derived. The C=1 STOCK-MERGE control -- the unchunked
# path, which is known-good in production -- reports 5 emitted against this
# formula's 4, so `regions * C` is not what a TakeLast on this graph emits. Every
# "TakeLast over-emits" conclusion drawn from this script was withdrawn.
#
# Use `l4_drain.py` instead for a verdict: zero stuck channels plus writer tiles
# equal to `regions` and INDEPENDENT of C is the real end-to-end check, and it is
# what confirmed C=1/2/4/8 working.
want = B * KV * C
print(f"  finals invariant: regions(B={B} x KV={KV})={B*KV}  x C={C}  => each TakeLast must emit {want}")
ok = True
for nid, n in sorted(nodes.items()):
    if n["operator"] != "TakeLast":
        continue
    for ch in n.get("out_channels", []):
        got = tiles[ch]
        if not got:
            continue
        verdict = "ok" if got == want else f"OFF by x{got/want:.3g}"
        if got != want: ok = False
        print(f"    TakeLast#{nid:<4} ch{ch:<5} emitted {got:<5} want {want:<5} {verdict}")
print(f"  => finals invariant {'HOLDS' if ok else 'VIOLATED'}"
      "   [EXPECTED COUNT IS KNOWN WRONG -- see header; use l4_drain.py]")
