#!/usr/bin/env python3
"""Histogram the (st, t_st) of every Tag_Data flit arriving at a config's tile.

    st_at.py <bsim.log> <MATCHED PackedConfigs.bsv> [CT:sid | slotquery]

With no third arg, finds every CU group shaped [cu1=Accum, mu1=RepeatStatic]
(the post-attention norm reduction) and reports each one.

Why it matters: the CU-slot Accum flushes on `st >= rank`
(AccumBigTile.bsv:69) -- the STOP TOKEN, not `t_st`. The PMU Bufferize
accumulator's `accum_rank` is a t_st level instead; the two are different
mechanisms and are easy to conflate. A CU Accum with rank=1 fed a stream whose
st is always 0 accumulates forever and never emits.

Caveat: a tile hosts several configs across phases, so arriving flits are not
attributable to one config. Use this to compare the SAME logical unit between
two runs (C=1-drains vs C=2-deadlocks), where that bias is common to both.
"""
import re, sys, collections

log, bsv = sys.argv[1], sys.argv[2]
want = sys.argv[3] if len(sys.argv) > 3 else None

txt = open(bsv).read()
blocks = re.findall(r'(Reconfigurable\w+_Config)\s+(config_\d+)\s*=\s*\1\s*\{(.*?)\n \};', txt, re.S)
targets = []
for typ, name, body in blocks:
    m = re.search(r'id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*ComputeType_(\w+)', body)
    if not m: continue
    me = (m.group(2), int(m.group(1)))
    pl = re.search(r'placement:\s*tagged Valid Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)', body)
    slots = [f"{a}={b}" for a, b in re.findall(r'^\s*(\w+):\s*tagged Valid \(tagged Tag_(\w+)', body, re.M)]
    rank = None
    a = re.search(r'Tag_Accum AccumulateConfig \{ opc: (\w+), rank: (\d+)', body)
    if a: rank = (a.group(1), int(a.group(2)))
    if not pl: continue
    pos = (int(pl.group(1)), int(pl.group(2)))
    if want:
        ct, sid = want.split(':')
        if me != (ct.upper(), int(sid)): continue
    else:
        if not (any(s.endswith('=Accum') for s in slots) and me[0] == 'CU'):
            continue
    targets.append((me, pos, slots, rank))

if not targets:
    print("no matching config found"); sys.exit(1)

tilepat = re.compile(r"tagged Tag_Tile 'h[0-9a-fA-F]+,\s*(\d+),\s*(\d+)>")
hop = re.compile(r'\((\d+), (\d+)\) to \((\d+), (\d+)\): Flit: ChannelMessage \{ body: tagged (\w+)')
watch = {p for _, p, _, _ in targets}
inn = collections.defaultdict(lambda: collections.defaultdict(collections.Counter))
for line in open(log, errors='ignore'):
    if 'VC Interconnect' not in line: continue
    m = hop.search(line)
    if not m: continue
    d = (int(m.group(3)), int(m.group(4)))
    if d not in watch: continue
    s = (int(m.group(1)), int(m.group(2)))
    if m.group(5) == 'Tag_Data':
        t = tilepat.search(line)
        inn[d][s][(int(t.group(1)), int(t.group(2))) if t else ('?', '?')] += 1
    else:
        inn[d][s][m.group(5)] += 1

for me, pos, slots, rank in targets:
    print(f"\n=== {me[0]}{me[1]} @{pos}  Accum{rank}  [{','.join(slots)}] ===")
    st_hist = collections.Counter()
    for s, c in sorted(inn[pos].items()):
        print(f"   from {s}: {dict(c)}")
        for k, v in c.items():
            if isinstance(k, tuple) and k[0] != '?': st_hist[k[0]] += v
    print(f"   ST histogram of arriving data: {dict(sorted(st_hist.items()))}")
    if rank:
        n = sum(v for k, v in st_hist.items() if k >= rank[1])
        print(f"   with rank={rank[1]}, flushes on st>=rank: {n} tile(s)"
              + ("   <-- NEVER FLUSHES" if n == 0 else ""))
