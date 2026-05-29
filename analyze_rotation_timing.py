#!/usr/bin/env python3
"""Analyze weight rotation timing at a specific GemmNode.

For node (1,1): B-input (weights) comes from PMU at (1,2) via IC.
The GemmNode has size=4 tokens per rotation and num_weight_loads=4.

This script identifies rotation boundaries from the C-output gap pattern
and checks whether the weight_buf had time to propagate (ConfigReg race).

Usage:
  python3 analyze_rotation_timing.py <logfile> <node_x> <node_y> [start_cc] [end_cc]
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

    gemm_ys = {1, 3, 5, 7}

    pat_cu_to_ic = re.compile(
        r'\[CC:\s+(\d+)\] CU -> VC Interconnect \[Port\s+\d+\]'
        r' \((\d+), (\d+)\) to \((\d+), (\d+)\).*Tag_Data'
    )
    pat_ic_to_cu = re.compile(
        r'\[CC:\s+(\d+)\] VC Interconnect -> CU \[Port\s+\d+\]'
        r' \((\d+), (\d+)\) to \((\d+), (\d+)\).*Tag_Data'
    )

    c_out_cycles = set()
    weight_in_cycles = []  # (cycle, src_x, src_y)
    token_in_cycles = []   # (cycle, src_x, src_y)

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
                continue

            m = pat_ic_to_cu.search(line)
            if m:
                cc = int(m.group(1))
                sx, sy = int(m.group(2)), int(m.group(3))
                dx, dy = int(m.group(4)), int(m.group(5))
                if (dx, dy) == (nx, ny) and start_cc <= cc <= end_cc:
                    if sx == nx and sy not in gemm_ys:
                        weight_in_cycles.append(cc)
                    elif sx == nx and sy in gemm_ys and sy > ny:
                        token_in_cycles.append(cc)
                continue

    if not c_out_cycles:
        print(f"No C-output found for node ({nx},{ny}) in CC {start_cc}-{end_cc}")
        sys.exit(1)

    c_sorted = sorted(c_out_cycles)
    w_sorted = sorted(weight_in_cycles)
    t_sorted = sorted(token_in_cycles)

    print(f"=== Rotation Timing for ({nx},{ny}) ===")
    print(f"C-outputs: {len(c_sorted)}, Weights (from PMU): {len(w_sorted)}, "
          f"Tokens (from cascade): {len(t_sorted)}")

    # Find rotation boundaries: a gap > 1 in C-output means a rotation boundary
    boundaries = []
    for i in range(1, len(c_sorted)):
        gap = c_sorted[i] - c_sorted[i-1]
        if gap > 1:
            last_c = c_sorted[i-1]
            next_c = c_sorted[i]
            stall = gap - 1
            boundaries.append((last_c, next_c, stall))

    print(f"\nRotation boundaries: {len(boundaries)}")
    stall_dist = defaultdict(int)
    for _, _, s in boundaries:
        stall_dist[s] += 1
    for s in sorted(stall_dist):
        print(f"  Stall={s} cycles: {stall_dist[s]} ({stall_dist[s]/len(boundaries)*100:.1f}%)")

    # For each boundary, find the last weight arrival BEFORE the boundary
    # and measure how many cycles before the last C-output it arrived
    print(f"\n=== Weight Arrival Timing at Rotation Boundaries (first 50) ===")
    print(f"{'Last_C':>8} {'Next_C':>8} {'Stall':>6} {'Last4_W_arrivals':>40} {'W_margin':>10}")

    w_set = set(w_sorted)
    shown = 0
    margin_by_stall = defaultdict(list)

    for last_c, next_c, stall in boundaries:
        if shown >= 50:
            break
        # Find the 4 weight arrivals closest to (and <= last_c)
        nearby_w = [w for w in w_sorted if last_c - 10 <= w <= last_c + stall + 1]
        w_before = [w for w in w_sorted if w <= last_c]
        if w_before:
            last_w = w_before[-1]
            margin = last_c - last_w  # 0 = same cycle, 1 = 1 cycle before, etc.
        else:
            last_w = None
            margin = -1

        nearby_str = ",".join(str(w) for w in nearby_w[-6:])
        print(f"{last_c:>8} {next_c:>8} {stall:>6} {nearby_str:>40} {margin:>10}")
        margin_by_stall[stall].append(margin)
        shown += 1

    print(f"\n=== Weight-to-Boundary Margin by Stall Duration ===")
    for s in sorted(margin_by_stall):
        margins = margin_by_stall[s]
        avg = sum(margins) / len(margins)
        print(f"  Stall={s}: avg margin={avg:.2f}, "
              f"margin=0: {margins.count(0)} ({margins.count(0)/len(margins)*100:.0f}%), "
              f"margin=1: {margins.count(1)} ({margins.count(1)/len(margins)*100:.0f}%), "
              f"margin>=2: {sum(1 for m in margins if m >= 2)} ({sum(1 for m in margins if m >= 2)/len(margins)*100:.0f}%)")

    # Count weight arrivals during stall periods
    print(f"\n=== Weight Arrivals During Stall Periods (first 30) ===")
    shown = 0
    for last_c, next_c, stall in boundaries:
        if shown >= 30:
            break
        if stall == 0:
            continue
        stall_w = [w for w in w_sorted if last_c < w < next_c]
        if stall_w:
            w_str = ",".join(str(w) for w in stall_w)
        else:
            w_str = "(none)"
        print(f"  Stall CC {last_c+1}-{next_c-1} ({stall}cc): weights arrived: {w_str}")
        shown += 1


if __name__ == '__main__':
    main()
