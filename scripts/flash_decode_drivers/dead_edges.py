#!/usr/bin/env python3
"""Find the DEAD EDGES of a run: declared config-to-config edges whose tile hop
never carried a single flit.

    dead_edges.py <bsim.log> <MATCHED PackedConfigs.bsv>

Why hops: `RMU[x,y]` only covers PMU memory units, and per-TILE flit totals are
useless because a tile hosts several configs across phases. But a src->dst TILE
PAIR with ZERO flits is a sound NEGATIVE: no config on that tile ever sent to
that destination. So "declared edge with a zero-flit hop" is real evidence the
producer never emitted on it.

Found the C=2 BATCH=1 head this way: `CU28{Accum(ADD_BF16,rank:1),RepeatStatic}`
activated but its only declared hop `(4,6)->(6,6)` to CU29 carried NOTHING, so
CU29 was never requested and the whole output tail (CU29 -> CU30 -> IO13 writer)
stayed dead with `wr_grants=0`.

A config whose INPUT hops carry data but whose OUTPUT hops are dead is the
frontier -- fix there, not downstream.
"""
import re, sys, collections

log, bsv = sys.argv[1], sys.argv[2]
txt = open(bsv).read()
blocks = re.findall(r'(Reconfigurable\w+_Config)\s+(config_\d+)\s*=\s*\1\s*\{(.*?)\n \};', txt, re.S)
meta, fwd = {}, collections.defaultdict(set)
for typ, name, body in blocks:
    m = re.search(r'id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*ComputeType_(\w+)', body)
    if not m: continue
    me = (m.group(2), int(m.group(1)))
    pl = re.search(r'placement:\s*tagged Valid Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)', body)
    oi = re.search(r'order_index:\s*(\d+)', body)
    meta[me] = dict(pos=(int(pl.group(1)), int(pl.group(2))) if pl else None,
                    order=int(oi.group(1)) if oi else -1,
                    slots=[f"{a}={b}" for a, b in
                           re.findall(r'^\s*(\w+):\s*tagged Valid \(tagged Tag_(\w+)', body, re.M)])
    tg = re.search(r'targets: vecFromListPad\((.*?)\), tagged Invalid\)', body, re.S)
    if tg:
        for t in re.findall(r'sid: StreamID\{ id:(\d+), compute_type:ComputeType_(\w+) \}, pid: (\d+)', tg.group(1)):
            d = (t[1], int(t[0]))
            if d != me: fwd[me].add(d)

hop = collections.defaultdict(collections.Counter)
pat = re.compile(r'\((\d+), (\d+)\) to \((\d+), (\d+)\): Flit: ChannelMessage \{ body: tagged (\w+)')
apat = re.compile(r'id: StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+) \}.*?placement: tagged Valid Location \{ x:\s*(\d+), y:\s*(\d+) \}, order_index: (\d+)')
act = set()
for line in open(log, errors='ignore'):
    if line.startswith('Next config'):
        m = None
        for m in apat.finditer(line): pass
        if m: act.add((m.group(2), int(m.group(1))))
    elif 'VC Interconnect' in line:
        m = pat.search(line)
        if m:
            hop[((int(m.group(1)), int(m.group(2))), (int(m.group(3)), int(m.group(4))))][m.group(5)] += 1

def datalive(a, b):
    c = hop.get((meta[a]['pos'], meta[b]['pos']))
    return bool(c) and c.get('Tag_Data', 0) > 0

rows = []
for u in meta:
    outs = list(fwd.get(u, ()))
    if not outs: continue
    dead = [d for d in outs if not datalive(u, d)]
    if not dead: continue
    live_in = any(datalive(p, u) for p in meta if u in fwd.get(p, ()))
    rows.append((not live_in, u, dead, live_in))
rows.sort()
print(f"configs {len(meta)}, activated {len(act)}\n")
print("=== FRONTIER: fed with data, but one or more declared out-hops carry NONE ===")
for _, u, dead, live_in in rows:
    if not live_in: continue
    print(f"\n  {u[0]}{u[1]} ord{meta[u]['order']}@{meta[u]['pos']} "
          f"{'ACTIVE' if u in act else '*NEVER*'} [{','.join(meta[u]['slots'])}]")
    for d in dead:
        print(f"     DEAD out-hop -> {d[0]}{d[1]}@{meta[d]['pos']} "
              f"{'ACTIVE' if d in act else '*NEVER*'} [{','.join(meta[d]['slots'])}]")
