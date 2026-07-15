#!/usr/bin/env python3
"""Analyze on-chip utilization at the time of off-chip spills.

For every PMU_OC_STORE event, finds the most recent PMU_SNAP from each PMU
and reports per-PMU and aggregate on-chip utilization.

Usage: python3 analyze_offchip_util.py <output_file> [--summary] [--csv]
"""

import sys
import re
import argparse
from collections import defaultdict

SNAP_RE = re.compile(
    r'PMU_SNAP\[(\d+),(\d+)\] cc=(\d+) onchip=(\d+)/(\d+) oc_tiles_w=(\d+) oc_tiles_r=(\d+)'
)
OC_STORE_RE = re.compile(
    r'PMU_OC_STORE\[(\d+),(\d+)\] t=(\d+) set=(\d+)'
)


def analyze(filepath, summary_only=False, csv_output=False):
    latest_snap = {}  # (x,y) -> {cc, used, total, oc_w, oc_r}
    all_pmus = set()

    spill_events = []  # list of {pmu, time, snaps: {(x,y): snap}}

    with open(filepath) as f:
        for line in f:
            line = line.strip()

            m = SNAP_RE.search(line)
            if m:
                x, y = int(m.group(1)), int(m.group(2))
                latest_snap[(x, y)] = {
                    'cc': int(m.group(3)),
                    'used': int(m.group(4)),
                    'total': int(m.group(5)),
                    'oc_w': int(m.group(6)),
                    'oc_r': int(m.group(7)),
                }
                all_pmus.add((x, y))
                continue

            m = OC_STORE_RE.search(line)
            if m:
                x, y = int(m.group(1)), int(m.group(2))
                t = int(m.group(3))
                spill_events.append({
                    'pmu': (x, y),
                    'time': t,
                    'set': int(m.group(4)),
                    'snaps': dict(latest_snap),
                })

    if not spill_events:
        print("No PMU_OC_STORE events found.")
        return

    sorted_pmus = sorted(all_pmus)
    total_capacity = sum(latest_snap[p]['total'] for p in sorted_pmus) if latest_snap else 0

    if csv_output:
        header = ["spill_pmu", "time"]
        for p in sorted_pmus:
            header.append(f"[{p[0]},{p[1]}]_used")
            header.append(f"[{p[0]},{p[1]}]_total")
        header += ["agg_used", "agg_total", "agg_pct"]
        print(",".join(header))

        for ev in spill_events:
            row = [f"[{ev['pmu'][0]},{ev['pmu'][1]}]", str(ev['time'])]
            agg_used = 0
            agg_total = 0
            for p in sorted_pmus:
                snap = ev['snaps'].get(p)
                if snap:
                    row += [str(snap['used']), str(snap['total'])]
                    agg_used += snap['used']
                    agg_total += snap['total']
                else:
                    row += ["?", "?"]
            pct = (agg_used / agg_total * 100) if agg_total > 0 else 0
            row += [str(agg_used), str(agg_total), f"{pct:.1f}"]
            print(",".join(row))
        return

    # Aggregate statistics
    util_at_spill = []  # aggregate utilization % at each spill
    per_pmu_util = defaultdict(list)  # per-PMU utilization at spill time
    spilling_pmu_counts = defaultdict(int)

    for ev in spill_events:
        agg_used = 0
        agg_total = 0
        for p in sorted_pmus:
            snap = ev['snaps'].get(p)
            if snap:
                agg_used += snap['used']
                agg_total += snap['total']
                per_pmu_util[p].append(snap['used'] / snap['total'] * 100)
        if agg_total > 0:
            util_at_spill.append(agg_used / agg_total * 100)
        spilling_pmu_counts[ev['pmu']] += 1

    if not summary_only:
        print(f"{'='*70}")
        print(f"  OFF-CHIP SPILL ANALYSIS: {filepath}")
        print(f"{'='*70}")
        print(f"  Total spill events (off-chip set starts): {len(spill_events)}")
        print(f"  PMUs in system: {len(sorted_pmus)}  ({', '.join(f'[{p[0]},{p[1]}]' for p in sorted_pmus)})")
        print(f"  Total on-chip capacity: {total_capacity} sets")
        print()

        print("  Spills per PMU:")
        for p in sorted_pmus:
            cnt = spilling_pmu_counts.get(p, 0)
            if cnt > 0:
                print(f"    [{p[0]},{p[1]}]: {cnt} spills")
        print()

        print(f"  {'─'*66}")
        print(f"  AGGREGATE ON-CHIP UTILIZATION AT SPILL TIME")
        print(f"  {'─'*66}")
        if util_at_spill:
            print(f"    Min:  {min(util_at_spill):6.1f}%")
            print(f"    Max:  {max(util_at_spill):6.1f}%")
            print(f"    Mean: {sum(util_at_spill)/len(util_at_spill):6.1f}%")
            q = sorted(util_at_spill)
            print(f"    P50:  {q[len(q)//2]:6.1f}%")
            print(f"    P90:  {q[int(len(q)*0.9)]:6.1f}%")
            print(f"    P99:  {q[int(len(q)*0.99)]:6.1f}%")
        print()

        print(f"  {'─'*66}")
        print(f"  PER-PMU ON-CHIP UTILIZATION AT SPILL TIME")
        print(f"  {'─'*66}")
        for p in sorted_pmus:
            vals = per_pmu_util.get(p, [])
            if vals:
                print(f"    [{p[0]},{p[1]}]: min={min(vals):5.1f}%  max={max(vals):5.1f}%  "
                      f"mean={sum(vals)/len(vals):5.1f}%  "
                      f"(spiller={'YES' if spilling_pmu_counts.get(p,0) > 0 else 'no'})")
        print()

        # Time-based breakdown: first and last spill
        print(f"  {'─'*66}")
        print(f"  TIME RANGE")
        print(f"  {'─'*66}")
        print(f"    First spill: t={spill_events[0]['time']}  "
              f"by [{spill_events[0]['pmu'][0]},{spill_events[0]['pmu'][1]}]")
        print(f"    Last spill:  t={spill_events[-1]['time']}  "
              f"by [{spill_events[-1]['pmu'][0]},{spill_events[-1]['pmu'][1]}]")

        # # Show a few sample events
        # print()
        # print(f"  {'─'*66}")
        # print(f"  SAMPLE EVENTS (first 5)")
        # print(f"  {'─'*66}")
        # for ev in spill_events[:5]:
        #     px, py = ev['pmu']
        #     print(f"    t={ev['time']} PMU[{px},{py}] set={ev['set']}")
        #     agg_u, agg_t = 0, 0
        #     for p in sorted_pmus:
        #         snap = ev['snaps'].get(p)
        #         if snap:
        #             marker = " <-- spiller" if p == ev['pmu'] else ""
        #             print(f"      [{p[0]},{p[1]}] onchip={snap['used']}/{snap['total']}  "
        #                   f"oc_w={snap['oc_w']} oc_r={snap['oc_r']}{marker}")
        #             agg_u += snap['used']
        #             agg_t += snap['total']
        #     print(f"      TOTAL: {agg_u}/{agg_t} = {agg_u/agg_t*100:.1f}%")
        #     print()

        print(f"{'='*70}")

    else:
        # Summary mode: just key stats
        mean_util = sum(util_at_spill) / len(util_at_spill) if util_at_spill else 0
        print(f"Spills: {len(spill_events)}  "
              f"Agg util at spill: min={min(util_at_spill):.1f}% "
              f"mean={mean_util:.1f}% max={max(util_at_spill):.1f}%  "
              f"Capacity: {total_capacity} sets")


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Analyze on-chip utilization at off-chip spill events')
    parser.add_argument('file', help='Simulation output file')
    parser.add_argument('--summary', action='store_true', help='Print one-line summary only')
    parser.add_argument('--csv', action='store_true', help='Output CSV (one row per spill event)')
    args = parser.parse_args()
    analyze(args.file, summary_only=args.summary, csv_output=args.csv)
