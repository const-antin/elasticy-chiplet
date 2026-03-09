#!/usr/bin/env python3
"""Filter reconfiguration traffic from simulation output.

Keeps only CU <-> VC Interconnect messages that are either:
  (1) going from or to (0, 0) (the preemption table), or
  (2) Tag_Terminate messages.
"""

import re
import sys

INPUT_FILE = "tmp.txt"
OUTPUT_FILE = "filtered_reconfig.txt"

EXCLUDE_CYCLES = {"1229782938247303441"}

CU_TO_VC = re.compile(r"CU -> VC Interconnect \[Port\s+\d+\] \((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\)")
VC_TO_CU = re.compile(r"VC Interconnect -> CU \[Port\s+\d+\] \((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\)")
CC_RE = re.compile(r"\[CC:\s+(\d+)\]")

def involves_origin(m):
    """Check if either endpoint of the message is (0, 0)."""
    x1, y1, x2, y2 = int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4))
    return (x1 == 0 and y1 == 0) or (x2 == 0 and y2 == 0)

def main():
    kept = 0
    total = 0

    with open(INPUT_FILE, "r") as fin, open(OUTPUT_FILE, "w") as fout:
        for line in fin:
            m_cu_to_vc = CU_TO_VC.search(line)
            m_vc_to_cu = VC_TO_CU.search(line)

            m = m_cu_to_vc or m_vc_to_cu
            if not m:
                continue

            total += 1

            cc_match = CC_RE.search(line)
            if cc_match and cc_match.group(1) in EXCLUDE_CYCLES:
                continue

            is_origin = involves_origin(m)
            is_terminate = "Tag_Terminate" in line

            if is_origin or is_terminate:
                fout.write(line)
                kept += 1

    print(f"Total CU <-> VC Interconnect messages: {total}")
    print(f"Kept (origin (0,0) or Tag_Terminate):   {kept}")
    print(f"Written to {OUTPUT_FILE}")

if __name__ == "__main__":
    main()
