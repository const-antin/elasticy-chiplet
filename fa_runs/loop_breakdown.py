#!/usr/bin/env python3
"""Decompose a scan loop's recurrence latency into transit vs. in-unit time.

The interconnect trace stamps both ends of every hop -- `CU -> VC Interconnect`
at injection and `VC Interconnect -> CU` at ejection -- so for a loop
A -> B -> A each iteration splits into four measurable segments:

    inject@A --transit--> eject@B --in-unit@B--> inject@B --transit--> eject@A ...

Summing them accounts for the whole II, which says whether the loop is limited by
fabric distance or by node latency.

Usage: loop_breakdown.py <run.log> <ax,ay> <bx,by>
"""
import re
import statistics
import sys
from collections import defaultdict

EV = re.compile(
    r"^\[CC:\s*(\d+)\]\s*(CU -> VC Interconnect|VC Interconnect -> CU) "
    r"\[Port\s*\d+\]\s*\((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\).*?tagged (Tag_\w+)"
)


def load(path):
    inj, ejc = defaultdict(list), defaultdict(list)
    for line in open(path, errors="replace"):
        m = EV.match(line)
        if not m:
            continue
        cyc, kind, sx, sy, dx, dy, tag = m.groups()
        if tag not in ("Tag_Data", "Tag_Tile"):
            continue
        key = ((sx, sy), (dx, dy))
        (inj if kind.startswith("CU ->") else ejc)[key].append(int(cyc))
    return ({k: sorted(v) for k, v in inj.items()},
            {k: sorted(v) for k, v in ejc.items()})


def pair(xs, ys):
    """For each x, the first y >= x. Median delta."""
    d, j = [], 0
    for x in xs:
        while j < len(ys) and ys[j] < x:
            j += 1
        if j >= len(ys):
            break
        d.append(ys[j] - x)
    return statistics.median(d) if d else None


path, a, b = sys.argv[1], tuple(sys.argv[2].split(",")), tuple(sys.argv[3].split(","))
inj, ejc = load(path)

print(f"{path.split('/')[-1]}   loop ({a[0]},{a[1]}) -> ({b[0]},{b[1]}) -> ({a[0]},{a[1]})\n")
total = 0
for src, dst, label in ((a, b, "A->B"), (b, a, "B->A")):
    key = (src, dst)
    i, e = inj.get(key, []), ejc.get(key, [])
    if not i:
        print(f"  {label}: no tiles")
        continue
    ii = [y - x for x, y in zip(i, i[1:])]
    transit = pair(i, e)
    # in-unit: from a tile landing at dst to dst injecting its result onward
    onward = inj.get((dst, src), [])
    inunit = pair(e, onward) if e and onward else None
    print(f"  {label}  n={len(i):<5} II med {statistics.median(ii):>3.0f}"
          f"   transit (inject->eject) {transit}"
          f"   in-unit@({dst[0]},{dst[1]}) (eject->next inject) {inunit}")
    if transit is not None:
        total += transit
    if inunit is not None:
        total += inunit
print(f"\n  transit + in-unit around the loop = {total} cycles")
