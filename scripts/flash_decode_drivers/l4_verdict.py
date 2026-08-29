#!/usr/bin/env python3
"""One-line verdict on an L4 dfsim run.

Finds the merge's Sub (the BinaryMap whose two inputs are the m_final broadcast
tap and the reduce-and-re-expand chain off the same tap) STRUCTURALLY, by graph
shape rather than by node id -- dfsim node ids move whenever the graph changes.

Prints the tile count on each of its inputs plus whether its output carries an
End token. Equal input counts + an End on the output is the passing state.
"""
import collections
import json
import os
import sys

D_G = os.environ["DF_GRAPH"]
D_T = os.environ["DF_TRACE"]
LABEL = os.environ.get("LABEL", "l4")

G = json.load(open(D_G))
nodes = {n["graph_node_id"]: n for n in G["nodes"]}
prod = {c: n["graph_node_id"] for n in G["nodes"] for c in n.get("out_channels", [])}

kinds = collections.defaultdict(collections.Counter)
for line in open(D_T):
    try:
        r = json.loads(line)
    except Exception:
        continue
    if r.get("dir") == "send":
        kinds[r["ch"]][r["msg"]["kind"]] += 1


def tiles(ch):
    return kinds[ch]["Tile"]


def has_end(ch):
    return kinds[ch]["End"] > 0


def ancestors(ch, limit=12):
    """Channel ids reachable upstream of `ch`, skipping Bufferize token self-loops."""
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


# Find the RECONVERGENCE POINT by definition rather than by node id: a Broadcast
# with one output feeding a 2-input Map directly (the fast path) and another
# output reaching that same Map through a Bufferize chain (the reduce-and-
# re-expand slow path). In the flash-decode merge that Broadcast is `m_final_bc`
# and the Map is `w_sub`.
#
# Do NOT match on "any 2-input Map with a Bufferize on one side" -- that also
# selects the final Div, which sits downstream of BOTH merge Accums and so
# reports a spurious MATCH while the actual defect is upstream.
def consumers(ch):
    return [n["graph_node_id"] for n in G["nodes"] if ch in n.get("in_channels", [])]


found = None
for bc in G["nodes"]:
    if bc["operator"] != "Broadcast":
        continue
    outs = bc.get("out_channels", [])
    if len(outs) < 2:
        continue
    # MERGE only. The scan's own online-softmax rescale is also a Broadcast-fed
    # reconvergent zip and matches every other test here, so require this one to
    # sit downstream of a TakeLast -- that is what separates the per-chunk finals
    # taps (the merge) from the running state inside the scan.
    if not any(
        nodes.get(prod.get(c), {}).get("operator") == "TakeLast"
        for c in ancestors(bc["in_channels"][0]) | set(bc.get("in_channels", []))
    ):
        continue
    for fast in outs:
        for target in consumers(fast):
            tn = nodes[target]
            if tn["operator"] != "Map" or len(tn.get("in_channels", [])) != 2:
                continue
            other = [c for c in tn["in_channels"] if c != fast]
            if not other:
                continue
            slow = other[0]
            # the slow input must descend from a DIFFERENT tap of this same
            # Broadcast, through at least one Bufferize
            anc = ancestors(slow)
            if not any(o in anc for o in outs if o != fast):
                continue
            if not any(
                nodes.get(prod.get(c), {}).get("operator") == "Bufferize"
                for c in anc | {slow}
            ):
                continue
            found = (target, fast, slow)
            break
        if found:
            break
    if found:
        break

if not found:
    print(f"  {LABEL:<16} NO RECONVERGENT MERGE ZIP FOUND (graph shape changed?)")
    sys.exit(0)

nid, fast, slow = found
out = nodes[nid]["out_channels"][0]

t_f, t_s = tiles(fast), tiles(slow)
n_missing = sum(1 for ch in kinds if tiles(ch) and not has_end(ch))
# A zip that moved NO tiles is not a pass. `0 == 0` satisfies the equality test,
# so an empty run printed "*** PASS ***" for a graph where nothing flowed at all
# (seen live: mode=strict tl=2 reported fast=0 slow=0 MATCH PASS). Require real
# traffic before calling anything a pass.
ok = (t_f == t_s) and has_end(out) and t_f > 0
print(
    f"  {LABEL:<16} Sub#{nid}: fast(ch{fast})={t_f:<4} slow(ch{slow})={t_s:<4} "
    f"{'MATCH' if t_f == t_s else 'MISMATCH'}{' (EMPTY!)' if t_f == 0 else ''}  "
    f"out_End={'y' if has_end(out) else 'NO'}  "
    f"missing_End_channels={n_missing}  {'*** PASS ***' if ok else ''}"
)
