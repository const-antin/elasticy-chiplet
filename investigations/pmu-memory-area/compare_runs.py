#!/usr/bin/env python3
"""Compare matching PMU qualification cases and their measured cycle counts."""
import argparse
import json
import re
from pathlib import Path


def indexed(path):
    rows = json.loads(path.read_text())
    return {(row.get('fixture'), row.get('case', 'default')): row for row in rows}


def cycles(row):
    metrics = {}
    for line in row.get('summary', []):
        if not line.startswith('PASS '):
            continue
        for key, value in re.findall(r'\b([a-z_]*cycles)=(\d+)\b', line):
            metrics[key] = int(value)
    return metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('candidate', type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    baseline, candidate = indexed(args.baseline), indexed(args.candidate)
    if baseline.keys() != candidate.keys():
        raise SystemExit('Baseline and candidate cases differ; comparison is incomplete')
    comparisons = []
    for key, before in baseline.items():
        after = candidate[key]
        left, right = cycles(before), cycles(after)
        common = left.keys() & right.keys()
        passed = before['passed'] and after['passed']
        passed = passed and all(right[name] <= left[name] for name in common)
        comparisons.append(dict(fixture=key[0], case=key[1], passed=passed,
                                cycle_metrics_available=bool(common),
                                cycles={name: dict(baseline=left[name], candidate=right[name],
                                                  delta=right[name]-left[name])
                                        for name in sorted(common)}))
    result = dict(passed=all(row['passed'] for row in comparisons),
                  measured_cases=sum(row['cycle_metrics_available'] for row in comparisons),
                  comparisons=comparisons)
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({key: result[key] for key in ('passed', 'measured_cases')}))
    return 0 if result['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
