#!/usr/bin/env python3
"""Compare exact cycle/rate and correctness evidence from paired DAM sweeps."""
import argparse
import json
from pathlib import Path


def points(root):
    result = {}
    for path in root.rglob('results.json'):
        group = json.loads(path.read_text())
        if 'points' not in group:
            continue
        for point in group['points']:
            key = (group['mode'], group['storage_limit'], point['tiles'])
            if key in result:
                raise ValueError(f'duplicate benchmark point: {key}')
            result[key] = point
    return result


def compare(baseline, candidate):
    left, right = points(baseline), points(candidate)
    common = sorted(left.keys() & right.keys())
    rows = []
    for key in common:
        before, after = left[key], right[key]
        correctness = all(point[check]['status'] == 'passed'
                          for point in (before, after)
                          for check in ('payload_correctness', 'boundary_correctness'))
        rates = {port: dict(baseline=before[port]['throughput'],
                            candidate=after[port]['throughput'])
                 for port in ('save', 'read')}
        delta = after['execution_cycles'] - before['execution_cycles']
        passed = correctness and delta <= 0 and all(
            values['candidate'] >= values['baseline'] for values in rates.values())
        rows.append(dict(mode=key[0], storage_limit=key[1], tiles=key[2],
                         passed=passed, correctness=correctness,
                         execution_cycles=dict(baseline=before['execution_cycles'],
                                               candidate=after['execution_cycles'], delta=delta),
                         throughput=rates))
    states = [json.loads((root/'status.json').read_text()) for root in (baseline, candidate)]
    complete = (all(state['state'] == 'complete' and not state['failures']
                    and state['completed'] == state['total'] for state in states)
                and left.keys() == right.keys() and len(common) == states[0]['total']
                and states[0]['total'] == states[1]['total'])
    return dict(complete=complete, passed=complete and all(row['passed'] for row in rows),
                matched_points=len(rows), measured_regressions=sum(not row['passed'] for row in rows),
                baseline_only=[list(k) for k in sorted(left.keys()-right.keys())],
                candidate_only=[list(k) for k in sorted(right.keys()-left.keys())],
                comparisons=rows)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    report = compare(args.baseline, args.candidate)
    args.output.write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({k: report[k] for k in ('complete', 'passed', 'matched_points', 'measured_regressions')}))
    raise SystemExit(0 if report['passed'] else 1)
