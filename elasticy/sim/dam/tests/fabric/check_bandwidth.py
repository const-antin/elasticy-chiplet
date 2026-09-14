#!/usr/bin/env python3
"""Compare every Rust permission/transfer bit with the production BSV arbiter."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def main():
    bsc = os.environ.get('BSC') or shutil.which('bsc')
    if not bsc:
        raise SystemExit('Set BSC or put bsc on PATH')
    with tempfile.TemporaryDirectory(prefix='fabric-bandwidth-') as directory:
        build = Path(directory)
        env = dict(os.environ, LC_ALL='C')
        common = ['-sim', '-bdir', str(build), '-simdir', str(build), '-info-dir', str(build),
                  '-p', '+:' + str(ROOT.parents[1] / 'src/Interconnect')]
        subprocess.run([bsc, *common, '-u', '-g', 'mkBandwidthTrace', str(HERE / 'BandwidthTrace.bsv')],
                       cwd=build, env=env, check=True, timeout=120)
        subprocess.run([bsc, *common, '-e', 'mkBandwidthTrace', '-o', str(build / 'bsv')],
                       cwd=build, env=env, check=True, timeout=120)
        subprocess.run(['rustc', '--edition=2021', str(HERE / 'bandwidth_trace.rs'), '-o', str(build / 'rust')],
                       check=True, timeout=60)
        def trace(name):
            result = subprocess.run([build / name], cwd=build, capture_output=True, text=True,
                                    env=env, check=True, timeout=15)
            return sorted(tuple(map(int, line.split()[1:])) for line in result.stdout.splitlines()
                          if line.startswith('BUDGET '))
        bsv, rust = trace('bsv'), trace('rust')
        if len(bsv) != 480 or bsv != rust:
            raise SystemExit(f'Bandwidth differential failed: BSV {len(bsv)} rows, Rust {len(rust)} rows')
        print('PASS: 480 cycle/budget records match production BSV (held grants, blocking, zero, bypass, phase, RR)')


if __name__ == '__main__':
    main()
