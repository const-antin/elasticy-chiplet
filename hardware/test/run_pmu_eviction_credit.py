#!/usr/bin/env python3
"""Check owner off-chip credits, eviction stalling, and copied data/metadata."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    name = 'PMUEvictionCreditTest'
    binary = ROOT / f'build/bin/mk{name}_b_sim'
    sources = [*sorted((ROOT / 'src').rglob('*.bsv')),
               ROOT / f'test/{name}.bsv', Path(__file__).resolve()]

    def hashes(paths):
        return {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}

    before = hashes(sources)
    with (args.output / 'build.log').open('w') as log:
        subprocess.run(['make', 'b_compile', 'b_link', f'TOPFILE=test/{name}.bsv',
                        f'TOPMODULE=mk{name}', 'NPROC=4', 'BSC_DEFS=-D SIM_SCALAR_BITS=4'],
                       cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=1800)
    rows = []
    for flags in [[], ['fast'], ['registered'], ['fast', 'registered']]:
        case = '-'.join(flags) or 'sparse'
        run = subprocess.run([str(binary), *('+' + f for f in flags)],
                             cwd=ROOT, capture_output=True, text=True, timeout=180)
        log = run.stdout + run.stderr
        (args.output / f'{case}.log').write_text(log)
        metrics = re.search(r'^OFFCHIP_TRANSACTIONS stores=(\d+) reads=(\d+) eviction_writes=(\d+)$', log, re.M)
        summary = re.search(r'^PASS eviction credits local=(\d+) remote=(\d+) grants=(\d+)/(\d+) period=(\d+) cycles=(\d+)$', log, re.M)
        passed = run.returncode == 0 and not re.search(r'FAIL|FATAL|MISMATCH|Error:', log) and metrics is not None and summary is not None
        row = {'case': case, 'passed': bool(passed), 'log_sha256': hashlib.sha256(log.encode()).hexdigest()}
        if passed:
            stores, reads, evictions = map(int, metrics.groups())
            local, remote, writes, read_grants, period, cycles = map(int, summary.groups())
            row.update(stores=stores, reads=reads, eviction_writes=evictions,
                       write_grants=writes, read_grants=read_grants, cycles=cycles)
            row['passed'] = reads == evictions == remote == 2 * (local - 1) and writes >= stores + evictions and read_grants >= 2
        rows.append(row)
        (args.output / 'results.json').write_text(json.dumps(rows, indent=2) + '\n')
        print(('PASS' if row['passed'] else 'FAIL'), case, flush=True)
    assert before == hashes(sources), 'Sources changed during qualification'
    provenance = hashes([*sources, binary, Path(str(binary) + '.so')])
    (args.output / 'provenance.json').write_text(json.dumps(provenance, indent=2) + '\n')
    return int(any(not row['passed'] for row in rows))


if __name__ == '__main__':
    raise SystemExit(main())
