#!/usr/bin/env python3
"""Regress passthrough remote closure and release-on-End capacity ownership."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
CASES = (
    ('PMUPassthroughNeighborBoundaryTest', (
        ('spill', ()),
        ('remote-partial', ('+partial',)),
        ('remote-full', ('+full',)),
        ('pending-partial-read', ('+partial', '+outstanding')),
        ('pending-full-read', ('+full', '+outstanding')),
        ('evicted-remote-tail', ('+evict_tail',)),
    )),
    ('PMUReleaseOnEndCapacityTest', (('capacity', ()),)),
    ('PMUReleaseOnEndTokenTest', (('release-triggers', ()),)),
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-root', type=Path, required=True)
    args = parser.parse_args()
    root = args.build_root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    failures = 0
    for test, variants in CASES:
        module = 'mk' + test
        build = root / test
        with (root / (test + '.build.log')).open('w') as log:
            result = subprocess.run([
                'make', 'TOPFILE=test/' + test + '.bsv', 'TOPMODULE=' + module,
                'BUILD_ROOT=' + str(build), 'BSC_DEFS=-D SIM_SCALAR_BITS=1',
                'NPROC=1', 'BSC_LINK_FLAGS=-parallel-sim-link 1 -Xc++ -O0',
                'b_compile', 'b_link',
            ], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        if result.returncode:
            print('FAIL build ' + test, flush=True)
            failures += 1
            continue
        binary = build / 'bin' / (module + '_b_sim')
        for name, flags in variants:
            path = root / (name + '.log')
            try:
                result = subprocess.run([str(binary), *flags], cwd=ROOT,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                        text=True, timeout=120)
                output = result.stdout
                # Bluesim can exit zero on $fatal, so exit status alone is insufficient.
                passed = (result.returncode == 0 and re.search(r'^PASS', output, re.M)
                          and not re.search(r'FAIL|TIMEOUT|fatal|BUG |duplicate neighbor|unmapped VP', output))
            except subprocess.TimeoutExpired as error:
                output = error.stdout or b''
                if isinstance(output, bytes):
                    output = output.decode(errors='replace')
                passed = False
            path.write_text(output)
            print(('PASS ' if passed else 'FAIL ') + name + '; log: ' + str(path), flush=True)
            failures += not passed
    return int(failures != 0)


if __name__ == '__main__':
    raise SystemExit(main())
