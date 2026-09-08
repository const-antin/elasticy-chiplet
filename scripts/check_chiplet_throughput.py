#!/usr/bin/env python3
"""Validate numbered Counter -> Printer traffic and steady-state throughput."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re


def analyze(log, expected_count=512, trim=32):
    if expected_count <= 2 * trim + 1 or trim < 0:
        raise ValueError('need at least two measured transfers after trimming')
    completion_positions = [match.start() for match in
                            re.finditer('Chiplet test complete', log)]
    if len(completion_positions) != 1:
        raise ValueError('expected exactly one system completion')
    if re.search(r'(?im)^\s*(?:ERROR:|FAIL:|SCHEDULER_STREAM_ID_OUT_OF_RANGE|FATAL:)', log):
        raise ValueError('simulator reported an error')
    record_matches = list(re.finditer(r'\[CC:\s*(\d+)\]\s*Printer received message:.*?'
                                      r'tagged Tag_Tile\s+(?:0x|\x27h)?([0-9a-fA-F]+)', log))
    records = [match.groups() for match in record_matches]
    if len(records) != expected_count:
        raise ValueError(f'expected {expected_count} messages, got {len(records)}')
    if [int(value, 16) for _, value in records] != list(range(expected_count)):
        raise ValueError('counter payloads missing, duplicated, reordered or corrupted')
    end_positions = [match.start() for match in
                     re.finditer('Printer received end token', log)]
    if len(end_positions) != 1:
        raise ValueError('expected exactly one terminal token')
    if not record_matches[-1].end() < end_positions[0] < completion_positions[0]:
        raise ValueError('expected all messages, terminal token, then system completion')
    cycles = [int(cycle) for cycle, _ in records]
    if any(b <= a for a, b in zip(cycles, cycles[1:])):
        raise ValueError('printer cycles are not strictly increasing')
    measured = cycles[trim:len(cycles) - trim]
    gaps = [b - a for a, b in zip(measured, measured[1:])]
    return dict(messages=len(records), first_cycle=cycles[0], last_cycle=cycles[-1],
                trimmed_each_end=trim, measured_messages=len(measured),
                transfers_per_cycle=(len(measured) - 1) / (measured[-1] - measured[0]),
                gap_histogram=dict(sorted(Counter(gaps).items())),
                one_per_cycle=all(gap == 1 for gap in gaps))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('log', type=Path)
    parser.add_argument('--expected-count', type=int, default=512)
    parser.add_argument('--trim', type=int, default=32)
    parser.add_argument('--json', type=Path)
    args = parser.parse_args()
    try:
        result = analyze(args.log.read_text(), args.expected_count, args.trim)
    except ValueError as error:
        parser.exit(1, f'FAIL: {error}\n')
    text = json.dumps(result, indent=2)
    print(text)
    if args.json:
        args.json.write_text(text + '\n')
    if not result['one_per_cycle']:
        parser.exit(1, 'FAIL: steady-state throughput is below one transfer per cycle\n')


if __name__ == '__main__':
    main()
