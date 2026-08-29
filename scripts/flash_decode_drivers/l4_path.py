#!/usr/bin/env python3
"""Per-hop (st, t_st) along the Scan -> ... -> TakeLast path.

Why: at C=2 the Scan's Select emits 32 tiles with t_st{0:16,1:8,2:6,3:2}
(16 with t_st>=1) while TakeLast's input carries the same 32 tiles with
t_st{0:12,1:10,2:8,3:2} (20 with t_st>=1). Some hop in between REWRITES t_st.
`st_from_input` on a BinaryMap is exactly such a mechanism, and flashattn.py sets
it in several places. This walks the path hop by hop and prints, per channel, the
tile count and the t_st cumulative counts, so the rewriting hop is named.

Env: DF_GRAPH DF_TRACE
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


def cum(h):
    if not h: return ""
    mx = max(h)
    return " ".join(f">={r}:{sum(v for k, v in h.items() if k >= r)}" for r in range(1, mx + 1))


def line(ch, depth, label):
    n = sum(st[ch].values())
    print(f"{'  ' * depth}ch{ch:<5} {label:<24} n={n:<4} "
          f"st{dict(sorted(st[ch].items()))} t_st{dict(sorted(tst[ch].items()))}  [{cum(tst[ch])}]")


# Walk upstream from every TakeLast to its Select, printing each hop.
for nid, n in sorted(nodes.items()):
    if n["operator"] != "TakeLast":
        continue
    print(f"=== TakeLast#{nid} ===")
    line(n["out_channels"][0], 0, "TakeLast.out")
    ch = n["in_channels"][0]
    for d in range(1, 12):
        p = prod.get(ch)
        if p is None:
            break
        pn = nodes[p]
        line(ch, d, f"<- {pn['operator']}#{p}")
        if pn["operator"] in ("Select", "AddressReader"):
            break
        ins = [c for c in pn.get("in_channels", []) if c not in set(pn.get("out_channels", []))]
        if not ins:
            break
        # follow the input carrying the most tiles (the data path, not a token)
        ch = max(ins, key=lambda c: sum(st[c].values()))
    print()
