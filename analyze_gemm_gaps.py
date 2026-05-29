#!/usr/bin/env python3
"""Diagnose GemmNode C-output gaps: for every cycle the GEMM doesn't emit C,
determine whether A-input, B-input (weight), or C-input was missing, or if
it's backpressure (all inputs present but no output).

Works on the IC-level log lines:
  [CC: <cycle>] CU -> VC Interconnect [Port N] (sx, sy) to (dx, dy): ... Tag_Data ...
  [CC: <cycle>] VC Interconnect -> CU [Port N] (sx, sy) to (dx, dy): ... Tag_Data ...

Input/output classification uses source/destination coordinates only (no ports):
  GEMM positions: x in {1,3,5,7}, y in {1,3,5,7}
  PMU  positions: even x or even y (between GEMM nodes)

  Outputs (CU -> IC from this node):
    C-output:  rightward — dx > nx, same row
    A-output:  downward  — same col, dy > ny
    B-output:  upward    — same col, dy < ny

  Inputs (IC -> CU arriving at this node):
    A-input:  from same-column PMU (sx == nx, sy even)  — token PMU
    B-input:  from same-column GEMM below (sx == nx, sy odd, sy > ny)
    C-input:  from left column (sx < nx)

Usage:
  python3 analyze_gemm_gaps.py <logfile> <node_x> <node_y> [start_cc] [end_cc]

Example:
  python3 analyze_gemm_gaps.py double_load_buf5.txt 1 1 14000 17000
"""

import re
import sys
from collections import defaultdict

def main():
    if len(sys.argv) < 4:
        print(f"Usage: {sys.argv[0]} <logfile> <node_x> <node_y> [start_cc] [end_cc]")
        sys.exit(1)

    logfile = sys.argv[1]
    nx, ny = int(sys.argv[2]), int(sys.argv[3])
    start_cc = int(sys.argv[4]) if len(sys.argv) > 4 else 14000
    end_cc   = int(sys.argv[5]) if len(sys.argv) > 5 else 17000

    is_left = (nx == 1)
    is_top  = (ny == 1)

    gemm_ys = {1, 3, 5, 7}

    pat_cu_to_ic = re.compile(
        r'\[CC:\s+(\d+)\] CU -> VC Interconnect \[Port\s+\d+\]'
        r' \((\d+), (\d+)\) to \((\d+), (\d+)\).*Tag_Data'
    )
    pat_ic_to_cu = re.compile(
        r'\[CC:\s+(\d+)\] VC Interconnect -> CU \[Port\s+\d+\]'
        r' \((\d+), (\d+)\) to \((\d+), (\d+)\).*Tag_Data'
    )

    c_out_cycles = set()   # cycles with C-output from this node
    a_out_cycles = set()   # cycles with A-output from this node
    b_out_cycles = set()   # cycles with B-output from this node
    a_in_cycles  = set()   # cycles with A-input delivered to this node
    b_in_cycles  = set()   # cycles with B-input delivered to this node
    c_in_cycles  = set()   # cycles with C-input delivered to this node

    with open(logfile) as f:
        for line in f:
            m = pat_cu_to_ic.search(line)
            if m:
                cc = int(m.group(1))
                sx, sy = int(m.group(2)), int(m.group(3))
                dx, dy = int(m.group(4)), int(m.group(5))
                if (sx, sy) == (nx, ny) and start_cc <= cc <= end_cc:
                    if dx > nx and dy == ny:
                        c_out_cycles.add(cc)
                    elif dx == nx and dy > ny:
                        a_out_cycles.add(cc)
                    elif dx == nx and dy < ny:
                        b_out_cycles.add(cc)
                continue

            m = pat_ic_to_cu.search(line)
            if m:
                cc = int(m.group(1))
                sx, sy = int(m.group(2)), int(m.group(3))
                dx, dy = int(m.group(4)), int(m.group(5))
                if (dx, dy) == (nx, ny) and start_cc <= cc <= end_cc:
                    if sx == nx and sy not in gemm_ys:
                        a_in_cycles.add(cc)
                    elif sx == nx and sy in gemm_ys and sy > ny:
                        b_in_cycles.add(cc)
                    elif sx < nx:
                        c_in_cycles.add(cc)
                continue

    if not c_out_cycles:
        print(f"No C-output found for node ({nx},{ny}) in CC {start_cc}-{end_cc}")
        sys.exit(1)

    first_c = min(c_out_cycles)
    last_c  = max(c_out_cycles)
    span = last_c - first_c + 1

    print(f"=== GEMM Gap Diagnosis for node ({nx},{ny}), CC {first_c}-{last_c} ===")
    print(f"C-output cycles: {len(c_out_cycles)} / {span} = {len(c_out_cycles)/span*100:.1f}% utilization")
    print(f"A-input  events: {len(a_in_cycles)} in window")
    print(f"B-input  events: {len(b_in_cycles)} in window")
    if not is_left:
        print(f"C-input  events: {len(c_in_cycles)} in window")
    print()

    # --- Classify each gap cycle ---
    no_a_count = 0
    no_b_count = 0  # B arrived but might not mean weight is ready
    no_c_in_count = 0
    all_present_count = 0
    no_a_no_b = 0
    no_a_no_c_in = 0

    gap_causes = defaultdict(int)

    for cc in range(first_c, last_c + 1):
        if cc in c_out_cycles:
            continue
        has_a = cc in a_in_cycles
        has_b = cc in b_in_cycles
        has_c_in = is_left or (cc in c_in_cycles)

        cause_parts = []
        if not has_a:
            cause_parts.append("no_A")
        if not has_c_in:
            cause_parts.append("no_C_in")
        if len(cause_parts) == 0:
            cause_parts.append("internal_stall")
        cause = "+".join(cause_parts)
        gap_causes[cause] += 1

    total_gaps = span - len(c_out_cycles)

    print(f"=== Gap Classification ({total_gaps} idle cycles) ===")
    print(f"{'Cause':<25} {'Count':>7} {'Fraction':>9}")
    print("-" * 45)
    for cause in sorted(gap_causes.keys(), key=lambda c: -gap_causes[c]):
        cnt = gap_causes[cause]
        print(f"{cause:<25} {cnt:>7} {cnt/total_gaps*100:>8.1f}%")

    # --- Detailed gap-run analysis ---
    print(f"\n=== Gap Runs (consecutive idle cycles) ===")
    gap_runs = []
    run_start = None
    for cc in range(first_c, last_c + 1):
        if cc not in c_out_cycles:
            if run_start is None:
                run_start = cc
        else:
            if run_start is not None:
                gap_runs.append((run_start, cc - 1))
                run_start = None
    if run_start is not None:
        gap_runs.append((run_start, last_c))

    run_len_dist = defaultdict(int)
    for (s, e) in gap_runs:
        run_len_dist[e - s + 1] += 1
    print(f"{'RunLen':>7} {'Count':>7} {'Fraction':>9}")
    for rlen in sorted(run_len_dist.keys()):
        cnt = run_len_dist[rlen]
        print(f"{rlen:>7} {cnt:>7} {cnt/len(gap_runs)*100:>8.1f}%")

    # --- Show first N gap runs with per-cycle detail ---
    print(f"\n=== First 30 gap runs (detailed) ===")
    shown = 0
    for (s, e) in gap_runs:
        if shown >= 30:
            break
        rlen = e - s + 1
        details = []
        for cc in range(s, e + 1):
            has_a = "A" if cc in a_in_cycles else "."
            has_b = "B" if cc in b_in_cycles else "."
            has_cin = "C" if (is_left or cc in c_in_cycles) else "."
            details.append(f"{has_a}{has_b}{has_cin}")
        detail_str = " ".join(details)
        # also show 1 cycle before and after for context
        before_c = "C_out" if (s-1) in c_out_cycles else "no_C"
        after_c  = "C_out" if (e+1) in c_out_cycles else "no_C"
        print(f"  CC {s:>6}-{e:>6} (len={rlen:>2}) [{before_c}] {detail_str} [{after_c}]")
        shown += 1

    # --- A-input gap analysis ---
    print(f"\n=== A-input delivery pattern ===")
    a_sorted = sorted(a_in_cycles)
    if len(a_sorted) > 1:
        a_gaps = defaultdict(int)
        for i in range(1, len(a_sorted)):
            g = a_sorted[i] - a_sorted[i-1]
            a_gaps[g] += 1
        print(f"{'Gap':>5} {'Count':>7} {'Fraction':>9}")
        for g in sorted(a_gaps.keys()):
            cnt = a_gaps[g]
            print(f"{g:>5} {cnt:>7} {cnt/len(a_sorted)*100:>8.1f}%")

    # --- B-input delivery pattern ---
    print(f"\n=== B-input delivery pattern ===")
    b_sorted = sorted(b_in_cycles)
    if len(b_sorted) > 1:
        b_gaps = defaultdict(int)
        for i in range(1, len(b_sorted)):
            g = b_sorted[i] - b_sorted[i-1]
            b_gaps[g] += 1
        print(f"{'Gap':>5} {'Count':>7} {'Fraction':>9}")
        for g in sorted(b_gaps.keys()):
            cnt = b_gaps[g]
            print(f"{g:>5} {cnt:>7} {cnt/len(b_sorted)*100:>8.1f}%")

    # --- Correlation: do gaps cluster at weight-set boundaries? ---
    print(f"\n=== B-input arrivals around gap runs ===")
    shown = 0
    for (s, e) in gap_runs:
        if shown >= 15:
            break
        nearby_b = [b for b in b_sorted if s - 5 <= b <= e + 5]
        if nearby_b:
            b_str = ", ".join(str(b) for b in nearby_b)
        else:
            b_str = "(none)"
        print(f"  Gap CC {s}-{e}: nearby B arrivals: {b_str}")
        shown += 1


if __name__ == '__main__':
    main()
