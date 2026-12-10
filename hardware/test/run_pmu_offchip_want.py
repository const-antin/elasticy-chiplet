#!/usr/bin/env python3
"""Measure idle write-credit waste and registered-arbiter burst timing."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--allow-idle-waste', action='store_true',
                        help='Record the old implementation as a negative control')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    name = 'PMUOffchipWantTest'
    sources = [*sorted((ROOT / 'src').rglob('*.bsv')),
               ROOT / f'test/{name}.bsv', Path(__file__).resolve()]

    def source_hashes():
        return {str(p.relative_to(ROOT)): sha256(p) for p in sources}

    before = source_hashes()
    env = dict(os.environ, ELASTICY_DESIGN=str(ROOT.parent / 'designs/monolithic-n4-4x4.json'),
               LC_ALL='C', LANG='C')
    with (args.output / 'build.log').open('w') as log:
        subprocess.run(
            ['make', 'b_compile', 'b_link', f'TOPFILE=test/{name}.bsv',
             f'TOPMODULE=mk{name}', 'NPROC=4', 'BSC_LINK_FLAGS=$(BSC_LINK_FLAGS_FASTEST)',
             'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=4 -D CHIPLET_GRID_Y=4 '
             '-D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=4'],
            cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT,
            check=True, timeout=3600)
    binary = ROOT / f'build/bin/mk{name}_b_sim'
    rows = []
    for period, flags in [(1, []), (4, ['+every4']), (16, ['+every16'])]:
        run = subprocess.run([str(binary), *flags], cwd=ROOT, env=env,
                             capture_output=True, text=True, timeout=180)
        text = run.stdout + run.stderr
        (args.output / f'every{period}.log').write_text(text)
        timing = re.search(r'store time: phase 1 (\d+) cycles, phase 3 (\d+) cycles', text)
        idle = re.search(r'idle: (\d+) want-cycles, (\d+) write grants', text)
        data = re.search(r'tiles back: (\d+) / (\d+), mismatches (\d+), end (\d+)', text)
        assert timing and idle and data and run.returncode == 0, text[-2000:]
        assert data[1] == data[2] and data[3] == '0' and data[4] == '1', text[-2000:]
        row = dict(period=period, phase1_cycles=int(timing[1]), phase3_cycles=int(timing[2]),
                   idle_wants=int(idle[1]), idle_grants=int(idle[2]), data_correct=True,
                   test_pass='WANT_TEST_PASS' in text and 'WANT_TEST_FAIL' not in text,
                   log_sha256=hashlib.sha256(text.encode()).hexdigest())
        rows.append(row)
        (args.output / 'results.json').write_text(json.dumps(rows, indent=2) + '\n')
        print(row, flush=True)
    assert before == source_hashes(), 'Sources changed during qualification'
    provenance = dict(source_sha256=before, binary_sha256=sha256(Path(str(binary) + '.so')))
    (args.output / 'provenance.json').write_text(json.dumps(provenance, indent=2) + '\n')
    return int(not args.allow_idle_waste and any(not row['test_pass'] for row in rows))


if __name__ == '__main__':
    raise SystemExit(main())
