#!/usr/bin/env python3
"""Dump a PackedConfigs.bsv group by sid: its slot node kinds, Bufferize
config fields, placement and order_index.

    pc_groups.py <PackedConfigs.bsv> [PMU:39 CU:26 ...]
With no sids, lists every group as one summary line.
"""
import re, sys

txt = open(sys.argv[1]).read()
# Each group is `<Type>_Config config_N = <Type>_Config { ... };`
blocks = re.findall(r'(Reconfigurable\w+_Config)\s+(config_\d+)\s*=\s*\1\s*\{(.*?)\n \};',
                    txt, re.S)
want = set()
for a in sys.argv[2:]:
    t, n = a.split(':')
    want.add((t.upper(), int(n)))

def slots(body):
    out = []
    for m in re.finditer(r'^\s*(\w+):\s*tagged Valid \(tagged Tag_(\w+)', body, re.M):
        out.append(f"{m.group(1)}={m.group(2)}")
    return out

rows = []
for typ, name, body in blocks:
    m = re.search(r'id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*ComputeType_(\w+)', body)
    if not m:
        continue
    sid, ct = int(m.group(1)), m.group(2)
    oi = re.search(r'order_index:\s*(\d+)', body)
    pl = re.search(r'placement:\s*tagged Valid Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)', body)
    bufs = re.findall(r'Tag_Bufferize BufferizeConfig \{([^}]*?)(?:repeat_cfg[^}]*\})?[^}]*\}', body)
    bufs = re.findall(r'Tag_Bufferize BufferizeConfig \{(.*?)\}\),', body)
    rows.append(dict(typ=typ.replace('Reconfigurable','').replace('_Config',''),
                     name=name, sid=sid, ct=ct,
                     order=int(oi.group(1)) if oi else None,
                     pos=(int(pl.group(1)), int(pl.group(2))) if pl else None,
                     slots=slots(body), bufs=bufs))

for r in rows:
    if want and (r['ct'], r['sid']) not in want:
        continue
    print(f"\n=== {r['ct']} sid={r['sid']}  {r['typ']}  tile={r['pos']} order={r['order']} ({r['name']})")
    print(f"    slots: {', '.join(r['slots'])}")
    for b in r['bufs']:
        f = dict(re.findall(r'(\w+):\s*([^,]+?)(?:,|$)', b))
        keep = ['rank','storage_limit','evict_priority','accum_rank',
                'accum_reduces_t_st_level','passthrough','token_promotes_t_st_level']
        print("    Bufferize: " + "  ".join(f"{k}={f.get(k,'?').strip()}" for k in keep))
        rc = re.search(r'repeat_cfg: RepeatConfig \{([^}]*)\}', b)
        if rc: print(f"               repeat_cfg{{{rc.group(1).strip()}}}")
if not want:
    print(f"\ntotal groups: {len(rows)}")
