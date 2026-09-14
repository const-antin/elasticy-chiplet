#!/usr/bin/env python3
"""Analyze GemmNode C-output utilization from simulation logs.

Filters CU -> VC Interconnect events for only C (partial sum) outputs:
- For columns x=1,3,5: C goes RIGHT (dst_x > src_x)
- For column x=7: C goes to non-GemmNode destinations (accumulators)

Usage: python3 analyze_gemm_utilization.py <logfile> [start_cycle] [end_cycle]
"""

import re
import sys
from collections import defaultdict

def main():
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <logfile> [start_cycle] [end_cycle]")
        sys.exit(1)

    logfile = sys.argv[1]
    start_cc = int(sys.argv[2]) if len(sys.argv) > 2 else 12200
    end_cc = int(sys.argv[3]) if len(sys.argv) > 3 else 16400

    gemm_positions = {(x, y) for x in (1, 3, 5, 7) for y in (1, 3, 5, 7)}

    pattern = re.compile(
        r'\[CC:\s+(\d+)\] CU -> VC Interconnect.*\((\d+), (\d+)\) to \((\d+), (\d+)\).*Tag_Data'
    )

    by_source = defaultdict(list)

    with open(logfile) as f:
        for line in f:
            m = pattern.search(line)
            if m:
                cc = int(m.group(1))
                sx, sy = int(m.group(2)), int(m.group(3))
                dx, dy = int(m.group(4)), int(m.group(5))
                if (sx, sy) not in gemm_positions:
                    continue
                is_c = False
                if sx in (1, 3, 5):
                    is_c = (dx > sx)
                else:  # sx == 7
                    is_c = ((dx, dy) not in gemm_positions)
                if is_c:
                    by_source[(sx, sy)].append(cc)

    dest_map = {
        (1,1):'(3,1)', (1,3):'(3,3)', (1,5):'(3,5)', (1,7):'(3,7)',
        (3,1):'(5,1)', (3,3):'(5,3)', (3,5):'(5,5)', (3,7):'(5,7)',
        (5,1):'(7,1)', (5,3):'(7,3)', (5,5):'(7,5)', (5,7):'(7,7)',
        (7,1):'accum', (7,3):'accum', (7,5):'accum', (7,7):'accum',
    }

    print(f'=== GemmNode C-OUTPUT Utilization (CC {start_cc}-{end_cc}) ===')
    print(f'{"Node":>8} {"C_flits":>8} {"Active":>7} {"Span":>6} {"Util%":>7} {"MaxGap":>7} {"C_dest":>10}')
    print('-' * 60)

    for (x, y) in sorted(by_source.keys()):
        cycles = [c for c in by_source[(x, y)] if start_cc <= c <= end_cc]
        if len(cycles) < 2:
            print(f'({x:2d},{y:2d})  {len(cycles):8d}   (too few in window)')
            continue
        unique_cycles = sorted(set(cycles))
        span = unique_cycles[-1] - unique_cycles[0] + 1
        max_gap = max(unique_cycles[i] - unique_cycles[i-1] for i in range(1, len(unique_cycles)))
        util = len(unique_cycles) / span * 100
        cdest = dest_map.get((x, y), '?')
        print(f'({x:2d},{y:2d})  {len(cycles):8d} {len(unique_cycles):7d} {span:6d} {util:6.1f}% {max_gap:7d} {cdest:>10}')

    # Gap distribution for a representative node
    print('\n=== Gap Distribution (representative node (1,1)) ===')
    if (1, 1) in by_source:
        cycles = sorted(set(c for c in by_source[(1, 1)] if start_cc <= c <= end_cc))
        gaps = [cycles[i] - cycles[i-1] for i in range(1, len(cycles))]
        gap_dist = defaultdict(int)
        for g in gaps:
            gap_dist[g] += 1
        print(f'{"Gap":>5} {"Count":>7} {"Fraction":>9}')
        for g in sorted(gap_dist.keys()):
            print(f'{g:5d} {gap_dist[g]:7d} {gap_dist[g]/len(gaps)*100:8.1f}%')

if __name__ == '__main__':
    main()
