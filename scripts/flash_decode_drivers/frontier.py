#!/usr/bin/env python3
"""Production frontier for one MATCHED (bsim log, PackedConfigs.bsv) pair.

    frontier.py <bsim.log> <PackedConfigs.bsv>

Reports, per PMU group: activation order, tile, order_index, and how many RMU
(memory-unit) events it produced AFTER activating. A group that activates and
then produces NOTHING never received data -- it is a downstream victim, and its
own producer is the real suspect. Groups with no `pmu1` Bufferize are silent by
construction and are excluded.

CRITICAL: sids are reassigned every PnR run, so the log and the BSV MUST come
from the same run. Cross-matching them silently mislabels every node.

RMU[x,y] are PMU-array coords, not fabric coords. PMC tiles form a checkerboard
(x+y odd) over x=1..8, y=1..9, four per row, so RMU_y = fy-1 and
RMU_x = (fx-1)/2 for even fy, (fx-2)/2 for odd fy. Verified against three units
by total-event count.
"""
import re, sys, collections

log, bsv = sys.argv[1], sys.argv[2]

txt = open(bsv).read()
blocks = re.findall(r'(Reconfigurable\w+_Config)\s+(config_\d+)\s*=\s*\1\s*\{(.*?)\n \};', txt, re.S)
meta, fwd, rev = {}, collections.defaultdict(set), collections.defaultdict(set)
for typ, name, body in blocks:
    m = re.search(r'id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*ComputeType_(\w+)', body)
    if not m: continue
    me = (m.group(2), int(m.group(1)))
    bufs = []
    for b in re.findall(r'Tag_Bufferize BufferizeConfig \{(.*?)\}\),', body):
        f = dict(re.findall(r'(\w+):\s*([^,]+?)(?:,|$)', b))
        rc = re.search(r'repeat_cfg: RepeatConfig \{ count: (\d+)', b)
        bufs.append(f"rank={f['rank']} stor={f['storage_limit']} "
                    f"accum={f.get('accum_rank','').strip().replace('tagged ','')} "
                    f"rep={rc.group(1) if rc else '-'}")
    meta[me] = dict(slots=[f"{a}={b}" for a, b in
                           re.findall(r'^\s*(\w+):\s*tagged Valid \(tagged Tag_(\w+)', body, re.M)],
                    bufs=bufs)
    tg = re.search(r'targets: vecFromListPad\((.*?)\), tagged Invalid\)', body, re.S)
    if tg:
        for t in re.findall(r'sid: StreamID\{ id:(\d+), compute_type:ComputeType_(\w+) \}, pid: (\d+)', tg.group(1)):
            d = (t[1], int(t[0]))
            if d != me:
                fwd[me].add((d, int(t[2]))); rev[d].add((me, int(t[2])))

pat = re.compile(r'id: StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+) \}.*?'
                 r'placement: tagged Valid Location \{ x:\s*(\d+), y:\s*(\d+) \}, order_index: (\d+)')
act, rmu = {}, []
for i, line in enumerate(open(log, errors='ignore')):
    if line.startswith('Next config'):
        m = None
        for m in pat.finditer(line): pass
        if m:
            act.setdefault((m.group(2), int(m.group(1))),
                           (i, (int(m.group(3)), int(m.group(4))), int(m.group(5))))
    else:
        r = re.search(r'RMU\[(\d+),(\d+)\]', line)
        if r: rmu.append((i, int(r.group(1)), int(r.group(2))))

by = collections.defaultdict(list)
for i, x, y in rmu: by[(x, y)].append(i)
def rxy(fx, fy): return (((fx-1)//2) if fy % 2 == 0 else ((fx-2)//2), fy-1)

never = [u for u in meta if u not in act]
print(f"configs: {len(meta)}  activated: {len(act)}  never: {len(never)}")
print(f"NEVER activated: {sorted(never, key=lambda u:(u[0],u[1]))}\n")

print("=== activated PMU groups WITH a Bufferize that produced NOTHING after activating ===")
print("(these received no data; blame their producers)")
rows = []
for u, (ln, pos, order) in act.items():
    if u[0] != 'PMU' or not meta.get(u, {}).get('bufs'): continue
    n = sum(1 for e in by.get(rxy(*pos), []) if e > ln)
    rows.append((n, u, ln, pos, order))
for n, u, ln, pos, order in sorted(rows):
    if n: continue
    print(f"\n  {u[0]}{u[1]} act@{ln} tile{pos} ord{order}  RMU_after=0")
    print(f"     slots: {','.join(meta[u]['slots'])}")
    for b in meta[u]['bufs']: print(f"     buf: {b}")
    for p, pid in sorted(rev.get(u, ()), key=lambda z: (z[0][0], z[0][1])):
        pa = act.get(p)
        if not pa:
            st = "*NEVER ACTIVATED*"
        elif p[0] != 'PMU':
            # RMU coords index the PMU array only; a CU/IO/MMU tile has no
            # memory unit, so an RMU count for it would be a meaningless
            # lookup into some unrelated PMU's bucket. Do not print one.
            st = f"act@{pa[0]} (non-PMU: no RMU signal)"
        else:
            pn = sum(1 for e in by.get(rxy(*pa[1]), []) if e > pa[0])
            st = f"act@{pa[0]} RMU_after={pn}"
        print(f"     <- {p[0]}{p[1]} pid={pid}  {st}  [{','.join(meta.get(p,{}).get('slots',[]))}]")
