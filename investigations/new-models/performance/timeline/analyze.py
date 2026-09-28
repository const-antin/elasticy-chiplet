#!/usr/bin/env python3
"""Read-only timeline reconstruction from completed per-node hardware logs."""
from __future__ import annotations
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re

CREDIT = re.compile(r'^\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+) rd_stalls=(\d+) wr_grants=(\d+) wr_stalls=(\d+)')
DATA = re.compile(r'^\[(\d+)\] RMU\[(\d+),(\d+)\] DATA_OUT:')
SCHED = re.compile(r'^SCHED_NOTFIN loc=\((\d+),(\d+)\) busy=(\d+) readyNE=(\d+) ow=(\d+) promote=(\d+)')


def analyze(run: Path) -> dict:
    report = json.loads((run / 'report.json').read_text())
    sampled: dict[int, dict[int, tuple[int, int, int, int]]] = defaultdict(dict)
    output_bins: Counter[int] = Counter()
    output_by_node: dict[int, Counter[int]] = defaultdict(Counter)
    sched_by_node: dict[int, Counter[tuple[int, int, int, int, int, int]]] = defaultdict(Counter)
    for path in sorted(run.glob('chip_*.log')):
        node = int(path.stem.split('_')[1])
        with path.open(errors='replace') as stream:
            for line in stream:
                if match := CREDIT.match(line):
                    cc, rd, rs, wr, ws = map(int, match.groups())
                    sampled[cc][node] = rd, rs, wr, ws
                elif match := DATA.match(line):
                    cycle = int(match.group(1)) // 10  # Bluesim time units: 10 per cycle.
                    output_bins[cycle // 1024] += 1
                    output_by_node[node][cycle // 1024] += 1
                elif match := SCHED.match(line):
                    sched_by_node[node][tuple(map(int, match.groups()))] += 1
    n = len(list(run.glob('chip_*.log')))
    max_cc = max(sampled)
    latest = [(0, 0, 0, 0)] * n
    previous_per_node = [(0, 0, 0, 0)] * n
    rows = []
    prev = [0, 0, 0, 0]
    for cc in range(0, max_cc + 1, 1024):
        for node, counters in sampled.get(cc, {}).items():
            latest[node] = counters
        totals = [sum(v[i] for v in latest) for i in range(4)]
        delta = [totals[i] - prev[i] for i in range(4)]
        if cc:
            node_reads = {str(node): latest[node][0] - previous_per_node[node][0]
                          for node in range(n) if latest[node][0] != previous_per_node[node][0]}
            node_writes = {str(node): latest[node][2] - previous_per_node[node][2]
                           for node in range(n) if latest[node][2] != previous_per_node[node][2]}
            rows.append(dict(start_cycle=cc-1024, end_cycle=cc, read_grants=delta[0],
                             read_stalls=delta[1], write_grants=delta[2], write_stalls=delta[3],
                             read_fraction_of_ceiling=round(delta[0]/2048, 4),
                             rmu_data_out_events=output_bins[(cc-1)//1024],
                             read_grants_by_node=node_reads, write_grants_by_node=node_writes))
        prev = totals
        previous_per_node = latest.copy()
    final = [report['offchip_read_grants'], 0, report['offchip_write_grants'], 0]
    if report['offchip_pool_cycles'] > max_cc:
        rows.append(dict(start_cycle=max_cc, end_cycle=report['offchip_pool_cycles'],
                         read_grants=final[0]-prev[0], read_stalls=None,
                         write_grants=final[2]-prev[2], write_stalls=None,
                         read_fraction_of_ceiling=round((final[0]-prev[0]) /
                                                        (2*(report['offchip_pool_cycles']-max_cc)), 4),
                         rmu_data_out_events=sum(count for bucket,count in output_bins.items()
                                                 if bucket*1024 >= max_cc),
                         read_grants_by_node={}, write_grants_by_node={},
                         note='partial final window; per-node final counters unavailable'))
    return dict(source_run=str(run), execution_cycles=report['execution_cycles'],
                global_done_cycle=report['global_done_cycle'], start_cycle=report['start_cycle'],
                actual_read_grants=report['offchip_read_grants'],
                actual_write_grants=report['offchip_write_grants'],
                offchip_pool_cycles=report['offchip_pool_cycles'],
                reported_read_rate=report['offchip_read_grants']/report['execution_cycles'],
                reported_write_rate=report['offchip_write_grants']/report['execution_cycles'],
                samples=rows, output_event_bins=dict(sorted(output_bins.items())),
                output_event_count=sum(output_bins.values()),
                output_events_by_node={str(k): dict(sorted(v.items())) for k,v in output_by_node.items()},
                scheduler_not_finished={str(k): {str(key): count for key,count in v.items()}
                                        for k,v in sched_by_node.items()})


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run',type=Path)
    parser.add_argument('--output',type=Path)
    args=parser.parse_args()
    result=analyze(args.run)
    data=json.dumps(result,indent=2)+'\n'
    if args.output:
        args.output.parent.mkdir(parents=True,exist_ok=True)
        args.output.write_text(data)
    else: print(data)


if __name__=='__main__': main()
