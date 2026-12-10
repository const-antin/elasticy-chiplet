#!/usr/bin/env python3
"""HBM utilization from a Bluesim run log.

The interconnect trace labels every emitter "CU" regardless of unit type, so IO
tiles must be identified by grid coordinate. Peak is 2 tiles/cycle.
Also reports the OC_CREDIT off-chip counters, which measure HBM directly.
"""
import json, re, sys, collections
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent


def _read_peak():
    """Off-chip read grants per cycle, from the RTL rather than a literal.

    The denominator of `read util` is the token bucket's refill rate. It was
    hardcoded to 2, which silently misreports whenever the RTL changes: the
    monorepo ships OFFCHIP_READ_REFILL_PER_CYCLE = 1 while docs/flashdecode/BASELINE_STATS.md
    records 2, so a hardcoded 2 would halve every utilization figure.
    """
    source = REPO / 'hardware/src/System/ModernHeteroSystemImports.bsv'
    try:
        m = re.search(r'typedef\s+(\d+)\s+OFFCHIP_READ_REFILL_PER_CYCLE',
                      source.read_text())
    except OSError:
        return 2
    return int(m.group(1)) if m else 2


args = [a for a in sys.argv[1:] if not a.startswith('--')]
opts = {a.split('=')[0]: a.split('=')[1] for a in sys.argv[1:]
        if a.startswith('--') and '=' in a}
if not args:
    sys.exit('usage: hbm_util.py LOG [--fabric=PATH] [--peak=N]')

fabric_path = Path(opts.get('--fabric', REPO / 'designs/monolithic-n4-4x4.json'))
fab = json.load(open(fabric_path))
grid = fab['grid']
io = {(x, y) for y, row in enumerate(grid) for x, t in enumerate(row) if t == 'IO'}
PEAK = int(opts.get('--peak', _read_peak()))

log = args[0]
cyc = 0
io_flits = 0
tot_flits = 0
by_coord = collections.Counter()
oc = None
# "(x, y) to (x, y): Flit: ChannelMessage { body: tagged Tag_Data"
# Count EGRESS ONLY. Every flit is logged twice -- "CU -> VC Interconnect" and
# "VC Interconnect -> CU" -- with identical (src,dst), so counting both double-counts
# (it yielded 121% of a 2 tiles/cycle peak, which is how the bug surfaced).
line_re = re.compile(rb'\[CC: *(\d+)\].*?-> VC Interconnect.*?\((\d+), *(\d+)\) to \((\d+), *(\d+)\).*?Tag_(\w+)')
cc_re   = re.compile(rb'\[CC: *(\d+)\]')
oc_re   = re.compile(rb'\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+) rd_stalls=(\d+) wr_grants=(\d+) wr_stalls=(\d+)')
done_re = re.compile(rb'Test complete at cycle (\d+)')
final = None

with open(log, 'rb') as fh:
    for ln in fh:
        m = done_re.search(ln)
        if m: final = int(m.group(1))
        m = oc_re.search(ln)
        if m: oc = tuple(int(g) for g in m.groups())
        m = cc_re.search(ln)
        if m: cyc = max(cyc, int(m.group(1)))
        m = line_re.search(ln)
        if not m: continue
        tag = m.group(6)
        if tag != b'Data': continue
        sx, sy, dx, dy = (int(m.group(i)) for i in (2, 3, 4, 5))
        tot_flits += 1
        if (sx, sy) in io or (dx, dy) in io:
            io_flits += 1
            by_coord[(sx, sy) if (sx, sy) in io else (dx, dy)] += 1

cycles = final or cyc
print(f"log            : {log.split('/')[-1]}  ({log.split('/')[-2]})")
print(f"cycles         : {cycles:,}   {'(Test complete)' if final else '(no completion line)'}")
print(f"IO tiles       : {sorted(io)}")
print(f"Tag_Data flits : total={tot_flits:,}  IO-touching={io_flits:,}")
if cycles:
    # NOT an HBM figure: mkAR_Linear has no $fopen (it synthesizes) and mkKvCacheRead
    # emits synthetic HELLO tiles, so IO-tile egress includes traffic that never
    # touches off-chip memory. Reported for interest only; use OC_CREDIT for HBM.
    print(f"IO-tile egress : {io_flits/cycles:.3f} tiles/cyc  (NOT HBM: includes synthesized reader data)")
if oc:
    c, rg, rs, wg, ws = oc
    # Use the OC monitor's OWN cycle (it counts every cycle, unguarded), not the
    # last [CC:] line -- that line stops once the interconnect quiesces, so on a
    # non-completing run it understates cycles and yielded >100% of peak.
    if not final:
        cycles = max(cycles, c)
    print(f"OC_CREDIT      : cc={c:,} rd_grants={rg:,} rd_stalls={rs:,} wr_grants={wg:,} wr_stalls={ws:,}")
    print(f"  read util    : {rg}/({PEAK}*{cycles}) = {100*rg/(PEAK*cycles):.2f}% of peak"
          f"  (peak {PEAK}/cyc)")
    print(f"  read stall % : {100*rs/(rg+rs):.1f}% of read attempts stalled")
    if wg < 100:
        print(f"  !! wr_grants={wg} -- KVWrite is stubbed to printers (issue #4); write traffic is ABSENT")
if by_coord:
    print("  top IO tiles :", ", ".join(f"{k}={v:,}" for k, v in by_coord.most_common(6)))
