#!/usr/bin/env python3
"""Per-accumulator health: rank, accum_rank, the FILL WINDOW, and whether the
PMU actually filled/drained.

    accum_health.py <bsim.log> <MATCHED PackedConfigs.bsv>

A PMU accumulator's FILL completes only on a tile satisfying BOTH
(BSV_PMU.bsv `phase7_accum_*` + PMUTypes.bsv:152 `processStopToken`):

    emit_now      :  st >= rank         (the Bufferize's OWN rank)
    is_accum_fill :  st <= accum_rank
      ==>  fill window is   rank <= st <= accum_rank

Until the fill completes, `rg_accum_filled` stays False and the RMW rule
(`phase7_accum_rmw_req`, which REQUIRES rg_accum_filled) never runs -- so the
unit never accumulates and never drains. It just stores and forwards.

Consequence: lowering accum_rank toward rank COLLAPSES the window. That is why
every global accum_rank sweep failed in both directions -- it widened some
windows while collapsing others.
"""
import re, sys, collections

log, bsv = sys.argv[1], sys.argv[2]
txt = open(bsv).read()
accs = []
for typ, name, body in re.findall(r'(Reconfigurable\w+_Config)\s+(config_\d+)\s*=\s*\1\s*\{(.*?)\n \};', txt, re.S):
    m = re.search(r'id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*ComputeType_(\w+)', body)
    ar = re.search(r'accum_rank: tagged Valid (\d+)', body)
    rk = re.search(r'Tag_Bufferize BufferizeConfig \{ rank: (\d+)', body)
    pl = re.search(r'placement:\s*tagged Valid Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)', body)
    if not (m and ar and rk and pl and m.group(2) == 'PMU'):
        continue
    fx, fy = int(pl.group(1)), int(pl.group(2))
    rx = (fx - 1) // 2 if fy % 2 == 0 else (fx - 2) // 2
    slots = [b for a, b in re.findall(r'^\s*(\w+):\s*tagged Valid \(tagged Tag_(\w+)', body, re.M)]
    accs.append(dict(sid=int(m.group(1)), rank=int(rk.group(1)), ar=int(ar.group(1)),
                     pmu=(rx, fy - 1), slots=slots))

fill = collections.Counter(); drain = collections.Counter()
for line in open(log, errors='ignore'):
    m = re.search(r'PMU\[(\d+),(\d+)\] ACCUM FILL COMPLETE', line)
    if m: fill[(int(m.group(1)), int(m.group(2)))] += 1; continue
    m = re.search(r'PMU\[(\d+),(\d+)\] ACCUM DRAIN REQ', line)
    if m: drain[(int(m.group(1)), int(m.group(2)))] += 1

print(f"{'sid':>6} {'rank':>5} {'accum':>6} {'window':>10} {'PMU':>8} {'fills':>6} {'drains':>7}  slots")
bad = 0
for a in sorted(accs, key=lambda z: (fill[z['pmu']] > 0, z['sid'])):
    w = f"[{a['rank']},{a['ar']}]" + ("" if a['ar'] >= a['rank'] else " EMPTY!")
    f, d = fill[a['pmu']], drain[a['pmu']]
    flag = "   <-- NEVER FILLS" if f == 0 else ""
    if f == 0: bad += 1
    print(f"{a['sid']:>6} {a['rank']:>5} {a['ar']:>6} {w:>10} {str(a['pmu']):>8} {f:>6} {d:>7}  {','.join(a['slots'])}{flag}")
print(f"\naccumulators that NEVER fill: {bad} of {len(accs)}")
