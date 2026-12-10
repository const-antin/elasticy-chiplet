#!/usr/bin/env python3
"""Ensure fixed pools preserve general-path buffering under output backpressure."""
import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT / 'build/small-capacity-tests')
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--binary', type=Path, default=ROOT / 'build/bin/mkPMUSmallPoolCapacityTest_b_sim')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    if not args.no_build:
        with (args.output / 'build.log').open('w') as log:
            subprocess.run(['make', 'TOPFILE=test/PMUSmallPoolCapacityTest.bsv',
                            'TOPMODULE=mkPMUSmallPoolCapacityTest', 'NPROC=4',
                            'BSC_DEFS=-D SIM_SCALAR_BITS=4', 'lightning'],
                           cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=1800)
    cases = [(n, limit, 0) for n in range(2, 9) for limit in (2, 4, 5, 8, 20)]
    cases += [(n, 5, early) for n in range(2, 9) for early in (1, 7)]
    results = []
    for n, limit, early in cases:
        observations = []
        correct = True
        for disabled in (True, False):
            options = [f'+n{n}', f'+slots{limit}']
            if early:
                options.append(f'+early{early}')
            if disabled:
                options.append('+disabled')
            run = subprocess.run([str(args.binary.resolve()), *options],
                                 capture_output=True, text=True, timeout=120)
            log = run.stdout + run.stderr
            name = f'n{n}-slots{limit}-early{early}-disabled{int(disabled)}'
            (args.output / (name + '.log')).write_text(log)
            samples = re.findall(r'CAPACITY: n=(\d+) slots=(\d+) disabled=(\d+) accepted=(\d+)', log)
            valid = (run.returncode == 0 and 'PASS:' in log
                     and not re.search(r'FAIL:|FATAL:|ERROR:', log)
                     and len(re.findall(r'^RESULT:', log, re.MULTILINE)) == 3
                     and len(samples) == 1)
            if valid:
                sample = tuple(map(int, samples[0]))
                valid = sample[:3] == (n, limit, int(disabled))
            correct &= valid
            observations.append(int(samples[0][3]) if samples else None)
        passed = correct and observations[1] >= observations[0]
        row = dict(n=n, limit=limit, early_reads=early,
                   general_accepted=observations[0], pool_accepted=observations[1], passed=bool(passed))
        results.append(row)
        (args.output / 'results.json').write_text(json.dumps(results, indent=2) + '\n')
        print(('PASS' if passed else 'FAIL'), row, flush=True)
    return int(any(not row['passed'] for row in results))


if __name__ == '__main__':
    raise SystemExit(main())
