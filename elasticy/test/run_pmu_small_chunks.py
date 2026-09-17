#!/usr/bin/env python3
"""Check exact small chunks, repeated reads, stalls, fallback, and reconfiguration.

Uses four-bit scalar lanes and distinct payloads. Performance excludes startup;
only continuously supplied, unstalled pool reads must sustain one tile/cycle.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def cases():
    result = [[], ['repeat2'], ['repeat3'], ['repeat'], ['repeat8'],
              ['repeat2', 'backpressure'], ['repeat', 'backpressure'],
              ['repeat', 'gaps'], ['repeat', 'alternate'], ['repeat', 'empty'],
              ['repeat', 'slots128'], ['disabled', 'repeat'], ['slots4'], ['slots8'], ['slots20']]
    for n in (3, 4, 5, 6, 7, 8, 16):
        for options in ([], ['slots3'], ['slots4'], ['slots20'],
                        ['repeat'], ['repeat2'], ['repeat', 'backpressure']):
            result.append([f'n{n}', *options])
    result += [['repeat2', 'promotes'], ['repeat', 'promotes', 'rank2'],
               ['repeat', 'promotes', 'rank2', 'backpressure'],
               ['n4', 'repeat', 'promotes', 'alternate'],
               ['n8', 'repeat2', 'promotes', 'rank2'],
               ['n4', 'repeat', 'empty'], ['n8', 'repeat', 'gaps'],
               ['repeat255'], ['repeat255', 'backpressure'],
               ['n8', 'repeat255', 'promotes']]
    # Exercise bounded lookahead with irregular, unrepeated short streams.
    for n in (2, 3):
        for metadata in ([], ['promotes', 'rank2']):
            for options in (['gaps'], ['backpressure'], ['gaps', 'backpressure'],
                            ['empty'], ['alternate'], ['slots20', 'gaps']):
                result.append([f'n{n}', *metadata, *options])
    result += [['disabled', 'empty'], ['disabled', 'empty', 'promotes', 'rank2']]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT / 'build/small-chunk-tests')
    parser.add_argument('--no-build', action='store_true')
    parser.add_argument('--binary', type=Path, default=ROOT / 'build/bin/mkPMUSmallChunkTest_b_sim')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    if not args.no_build:
        with (args.output / 'build.log').open('w') as log:
            subprocess.run(['make', 'TOPFILE=test/PMUSmallChunkTest.bsv',
                            'TOPMODULE=mkPMUSmallChunkTest', 'NPROC=4',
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
        epochs = []
        for line in log.splitlines():
            if line.startswith('RESULT:'):
                row = {k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', line)}
                row['throughput'] = row['count'] / (row['last'] - row['first'] + 1) if row['count'] else None
                epochs.append(row)
        correct = run.returncode == 0 and 'PASS:' in log and not re.search(r'FAIL:|FATAL:|ERROR:', log)
        peak_expected = not set(options).intersection({'backpressure', 'gaps', 'slots128', 'disabled', 'n16'})
        fast = all(r['count'] == 0 or r['disabled'] or not peak_expected
                   or r['throughput'] >= .99 for r in epochs)
        result = dict(case=name, passed=bool(correct and len(epochs) == 3 and fast), epochs=epochs)
        results.append(result)
        (args.output / 'results.json').write_text(json.dumps(results, indent=2) + '\n')
        print(('PASS' if result['passed'] else 'FAIL'), name, flush=True)
    return int(any(not r['passed'] for r in results))


if __name__ == '__main__':
    raise SystemExit(main())
