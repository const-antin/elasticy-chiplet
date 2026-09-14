#!/usr/bin/env python3
"""Initiation interval of the scan loops, from the interconnect trace.

Every producer->consumer edge in these programs crosses the fabric, so the
cycle-stamped `[CC:<cyc>] CU -> VC Interconnect` injections are a complete record
of when each node produced each tile. Consecutive-tile deltas on an edge are that
node's initiation interval.

A scan loop appears in this trace as a reciprocal pair of tiles (A -> B and
B -> A): the fold's compute unit and whatever carries its state back. Its II is
the loop-carried recurrence latency, and 1/II is the utilization ceiling for every
node on that loop -- no amount of downstream buffering can beat it.

Caveat: an edge fed out of a PMU can burst at II=1 regardless of the loop rate,
because the PMU decouples. Reciprocal pairs are the loop itself, so they are not
subject to that; plain per-edge II is (use --edges).

Usage: scan_ii.py [--edges] <run.log> [<run.log> ...]
"""
import re
import statistics
import sys
from collections import defaultdict

LINE = re.compile(
    r"^\[CC:\s*(\d+)\]\s*CU -> VC Interconnect \[Port\s*(\d+)\]\s*"
    r"\((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\).*?"
    r"tagged (Tag_\w+).*?"
    r"sid: StreamID \{ id:\s*(\d+), compute_type: (\w+)"
)


def edges(path):
    out = defaultdict(list)
    for line in open(path, errors="replace"):
        m = LINE.match(line)
        if not m:
            continue
        cyc, port, sx, sy, dx, dy, tag, sid, ctype = m.groups()
        if tag not in ("Tag_Data", "Tag_Tile"):
            continue
        out[((sx, sy), (dx, dy))].append(
            (int(cyc), f"{ctype.replace('ComputeType_','')}{sid}"))
    return {k: sorted(v) for k, v in out.items()}


def stats(cycles):
    d = [b - a for a, b in zip(cycles, cycles[1:])]
    if not d:
        return None
    return statistics.median(d), min(d), max(d), cycles[0], cycles[-1]


show_edges = "--edges" in sys.argv
for path in [a for a in sys.argv[1:] if not a.startswith("--")]:
    e = edges(path)
    name = path.split("/")[-1].replace("flash_attention_full_cascade_", "")
    print(f"\n=== {name} ===")

    seen = set()
    loops = []
    for (a, b) in e:
        if (b, a) in e and (b, a) not in seen:
            seen.add((a, b))
            loops.append((a, b))
    if not loops:
        print("  no reciprocal (loop-carried) tile pairs found")
    for a, b in loops:
        fwd, rev = e[(a, b)], e[(b, a)]
        sf, sr = stats([c for c, _ in fwd]), stats([c for c, _ in rev])
        sname = f"{fwd[0][1]}/{rev[0][1]}"
        print(f"  loop ({a[0]},{a[1]}) <-> ({b[0]},{b[1]})  {sname:>12}  "
              f"{len(fwd)} tiles")
        for tag, s in (("fwd", sf), ("rev", sr)):
            if s:
                med, lo, hi, c0, c1 = s
                print(f"      {tag}: II med {med:>4.0f}  min {lo:>3}  max {hi:>4}"
                      f"   span {c0}-{c1}   sustained {(c1-c0)/(len(fwd)-1):.1f} cyc/tile"
                      f"   util {100.0/med:>5.1f}%")
    if show_edges:
        print("  --- all edges ---")
        for k in sorted(e, key=lambda k: -len(e[k])):
            c = [x for x, _ in e[k]]
            s = stats(c)
            if s:
                print(f"      ({k[0][0]},{k[0][1]})->({k[1][0]},{k[1][1]})"
                      f" {e[k][0][1]:>7} n={len(c):<5} II med {s[0]:>4.0f}")
