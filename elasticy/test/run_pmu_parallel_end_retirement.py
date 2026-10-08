#!/usr/bin/env python3
"""Build the DAM PMU regression and check parallel stream-close timing."""
import argparse
import itertools
import os
from pathlib import Path
import subprocess


def main():
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-root', type=Path, default=root/'build/parallel-end-retirement')
    args = parser.parse_args()
    build = args.build_root.resolve()
    build.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LC_ALL='C')
    stub = build/'runtime-knobs.o'
    subprocess.run([os.environ.get('CC', 'cc'), '-c', str(root/'test/pmu_test_runtime_knobs.c'), '-o', str(stub)], check=True)
    make = ['make', 'TOPFILE=test/PMUParallelEndRetirementTest.bsv',
            'TOPMODULE=mkPMUParallelEndRetirementTest', f'BUILD_ROOT={build}', f'BIN_DIR={build}/bin',
            'BSC_DEFS=-D SIM_SCALAR_BITS=4 -D DAM_RUNTIME_KNOBS', 'NPROC=2',
            f'BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0 -Xl {stub}']
    with (build/'build.log').open('w') as log:
        subprocess.run([*make, 'b_compile', 'b_link'], cwd=root, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    binary = build/'bin/mkPMUParallelEndRetirementTest_b_sim'
    count = 0
    for linear, two, repeat, stall in itertools.product((False, True), repeat=4):
        for delay in (0, 1, 6, 16, 32, 64, 128, 512):
            # Only enable the selected knobs, without requiring a separate build.
            flags = [f'+{name}' for name, enabled in [('linear', linear), ('two', two), ('repeat2', repeat), ('stall', stall)] if enabled]
            if delay != 512:
                flags += ['+sweep', *[f'+d{1 << i:03}' for i in range(8) if delay & (1 << i)]]
            name = f'linear{int(linear)}-two{int(two)}-repeat{int(repeat)}-stall{int(stall)}-delay{delay}'
            result = subprocess.run([str(binary), *flags], cwd=root, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=30)
            log = build/(name+'.log')
            log.write_text(result.stdout)
            if result.returncode or 'FAIL' in result.stdout or 'PASS: parallel PMU End retirement' not in result.stdout:
                raise SystemExit(f'Parallel End retirement failed; see {log}')
            count += 1
    print(f'PASS: {count} parallel End retirement cases')


if __name__ == '__main__':
    main()
