#!/usr/bin/env python3
"""Usage: python3 get_stuck.py <logfile>

Finds CU -> VC Interconnect messages that never got a matching
VC Interconnect -> CU response (by exact Flit: payload).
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

def flit_key(line):
    i = line.find("Flit:")
    return line[i:] if i >= 0 else line

c_sent = Counter(flit_key(l) for l in cu_to_vc)
c_recv = Counter(flit_key(l) for l in vc_to_cu)

stuck = c_sent - c_recv
extra = c_recv - c_sent

print(f"\nStuck (sent but never received) : {sum(stuck.values())}")
print(f"Extra (received without send)   : {sum(extra.values())}")

if stuck:
    print("\n--- Stuck messages ---")
    for key, count in stuck.most_common():
        example = next(l for l in cu_to_vc if flit_key(l) == key)
        marker = " [LAST_FLIT]" if ",  2," in key or ",  1," in key else ""
        print(f"\n  Count={count}{marker}")
        print(f"  {example}")

if extra:
    print("\n--- Extra received messages (no matching send) ---")
    for key, count in extra.most_common():
        example = next(l for l in vc_to_cu if flit_key(l) == key)
        print(f"\n  Count={count}")
        print(f"  {example}")
