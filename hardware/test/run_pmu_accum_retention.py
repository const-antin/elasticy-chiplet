#!/usr/bin/env python3
"""Preserve deferred accumulation reads and capacity under blocked output."""
import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def cases():
    for n in range(2, 9):
        for extra in ([], ['slots20'], ['repeat']):
            yield ['batch', f'n{n}', *extra]
    for n in (2, 3, 4, 8):
        for slots in (2, 4, 8, 20):
            for extra in ([], ['repeat'], ['early7']):
                yield ['capacity', f'n{n}', f'slots{slots}', *extra]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT / 'build/accum-retention-tests')
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--binary', type=Path, default=ROOT / 'build/bin/mkPMUAccumRetentionTest_b_sim')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    if not args.no_build:
        with (args.output / 'build.log').open('w') as log:
            subprocess.run(['make', 'TOPFILE=test/PMUAccumRetentionTest.bsv',
                            'TOPMODULE=mkPMUAccumRetentionTest', 'NPROC=4',
                            'BSC_DEFS=-D SIM_SCALAR_BITS=4', 'lightning'],
                           cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=1800)
    rows = []
    for flags in cases():
        pair = {}
        for variant in ('general', 'hinted'):
            options = flags + (['disabled'] if variant == 'general' else [])
            run = subprocess.run([str(args.binary.resolve()), *('+' + x for x in options)],
                                 capture_output=True, text=True, timeout=120)
            log = run.stdout + run.stderr
            (args.output / ('-'.join(options) + '.log')).write_text(log)
            samples = [dict((k, int(v)) for k, v in re.findall(r'(\w+)=(\d+)', line))
                       for line in log.splitlines() if line.startswith('CAPACITY:')]
            pair[variant] = dict(passed=run.returncode == 0 and 'PASS:' in log
                                and not re.search(r'FAIL:|FATAL:|ERROR:', log)
                                and log.count('RESULT:') == 3, capacity=samples)
        passed = all(r['passed'] for r in pair.values())
        if flags[0] == 'capacity':
            passed &= all(len(r['capacity']) == 1 for r in pair.values())
            if passed:
                passed &= pair['hinted']['capacity'][0]['accepted'] >= pair['general']['capacity'][0]['accepted']
        row = dict(case='-'.join(flags), passed=bool(passed), **pair)
        rows.append(row)
        (args.output / 'results.json').write_text(json.dumps(rows, indent=2) + '\n')
        print(('PASS' if passed else 'FAIL'), row['case'], flush=True)
    return int(any(not r['passed'] for r in rows))


if __name__ == '__main__':
    raise SystemExit(main())
