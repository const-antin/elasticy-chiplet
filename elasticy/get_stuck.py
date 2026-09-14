#!/usr/bin/env python3
"""Usage: python3 get_stuck.py <logfile>

Finds CU -> VC Interconnect messages that never got a matching
VC Interconnect -> CU response, matched by interconnect route
(port and tile-to-tile link; direction in the log is ignored).
"""

import re
import sys
from collections import Counter

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(1)

path = sys.argv[1]

pat_cu_vc = re.compile(r"CU -> VC Interconnect")
pat_vc_cu = re.compile(r"VC Interconnect -> CU")
# [Port  N] (sx, sy) to (dx, dy) ... pid: P — same pattern for both directions
pat_route = re.compile(
    r"\[Port\s+\d+\]\s+\((-?\d+),\s*(-?\d+)\)\s+to\s+\((-?\d+),\s*(-?\d+)\).*?pid:\s*(-?\d+)"
)

cu_to_vc = []
vc_to_cu = []

with open(path) as f:
    for line in f:
        line = line.rstrip("\n")
        if pat_cu_vc.search(line):
            cu_to_vc.append(line)
        elif pat_vc_cu.search(line):
            vc_to_cu.append(line)

print(f"CU -> VC Interconnect : {len(cu_to_vc)}")
print(f"VC Interconnect -> CU : {len(vc_to_cu)}")

def route_key(line):
    """PID + undirected link between the two tiles (order-independent)."""
    m = pat_route.search(line)
    if not m:
        return ("__unparsed__", line)
    ax, ay, bx, by, pid = m.groups()
    a = (int(ax), int(ay))
    b = (int(bx), int(by))
    ends = tuple(sorted((a, b)))
    return (int(pid), ends)


c_sent = Counter(route_key(l) for l in cu_to_vc)
c_recv = Counter(route_key(l) for l in vc_to_cu)

stuck = c_sent - c_recv
extra = c_recv - c_sent

print(f"\nStuck (sent but never received) : {sum(stuck.values())}")
print(f"Extra (received without send)   : {sum(extra.values())}")

if stuck:
    print("\n--- Stuck messages ---")
    for key, count in stuck.most_common():
        # Sends and receives for the same key travel in order, so the first
        # c_recv[key] sends are the ones that got a response; whatever's
        # left over (the tail) is what's actually stuck.
        all_sent = [l for l in cu_to_vc if route_key(l) == key]
        stuck_count = 2
        examples = all_sent[c_recv[key]:][:stuck_count]
        marker = (
            " [LAST_FLIT]"
            if ",  2," in examples[0] or ",  1," in examples[0]
            else ""
        )
        print(f"\n  Count={count}{marker}")
        for example in examples:
            print(f"  {example}")

if extra:
    print("\n--- Extra received messages (no matching send) ---")
    for key, count in extra.most_common():
        example = next(l for l in vc_to_cu if route_key(l) == key)
        print(f"\n  Count={count}")
        print(f"  {example}")
