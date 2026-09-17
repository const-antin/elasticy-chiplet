#!/usr/bin/env python3
"""Validate small scalar reductions, repeats, external loops, and fallback.

Each case checks nonzero sums, stop tokens, and three configurations. Report
inclusive input/output throughput; reduction output rate depends on its ratio.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def cases():
    result = []
    for n in (2, 3, 4, 5, 6, 7, 8, 16):
        for options in ([], ['disabled'], ['external'], ['external', 'disabled'],
                        ['external', 'repeat', 'backpressure'],
                        ['repeat'], ['repeat2', 'promotes'],
                        ['backpressure', 'reduces'], ['repeat', 'backpressure'],
                        ['alternate'], ['gaps']):
            result.append(([f'n{n}'] if n != 2 else []) + options)
    return result + [['empty'], ['external', 'empty'], ['disabled', 'empty'], ['external', 'disabled', 'empty'], ['slots128'], ['repeat', 'slots128']]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT / 'build/small-accum-tests')
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--binary', type=Path, default=ROOT / 'build/bin/mkPMUSmallAccumSweepTest_b_sim')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    if not args.no_build:
        with (args.output / 'build.log').open('w') as log:
            subprocess.run(['make', 'TOPFILE=test/PMUSmallAccumSweepTest.bsv',
                            'TOPMODULE=mkPMUSmallAccumSweepTest', 'NPROC=4',
                            'BSC_DEFS=-D SIM_SCALAR_BITS=4', 'lightning'],
                           cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=1800)
    results = []
    for options in cases():
        name = '-'.join(options) or 'n2-default'
        run = subprocess.run([str(args.binary.resolve()), *('+' + x for x in options)],
                             capture_output=True, text=True, timeout=120)
        log = run.stdout + run.stderr
        (args.output / (name + '.log')).write_text(log)
        rows = {'INPUT:': [], 'RESULT:': []}
        for line in log.splitlines():
            prefix = line.partition(' ')[0]
            if prefix in rows:
                row = {k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', line)}
                row['throughput'] = row['count'] / (row['last'] - row['first'] + 1) if row['count'] else None
                rows[prefix].append(row)
        correct = (run.returncode == 0 and 'PASS:' in log
                   and not re.search(r'FAIL:|FATAL:|ERROR:', log)
                   and all(len(x) == 3 for x in rows.values()))
        # A repeated reduction emits R results per N inputs. Only unrepeated,
        # continuously supplied pool cases are expected to accept one per cycle.
        peak_expected = not set(options).intersection({
            'disabled', 'external', 'n16', 'slots128', 'repeat', 'repeat2',
            'backpressure', 'alternate', 'gaps'})
        fast = all(not row['count'] or not peak_expected or row['throughput'] >= .95
                   for row in rows['INPUT:'])
        result = dict(case=name, passed=bool(correct and fast),
                      inputs=rows['INPUT:'], epochs=rows['RESULT:'])
        results.append(result)
        (args.output / 'results.json').write_text(json.dumps(results, indent=2) + '\n')
        print(('PASS' if result['passed'] else 'FAIL'), name, flush=True)
    return int(any(not row['passed'] for row in results))


if __name__ == '__main__':
    raise SystemExit(main())
