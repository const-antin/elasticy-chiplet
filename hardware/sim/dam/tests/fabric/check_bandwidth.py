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
        if len(bsv) != 9009 or bsv != rust:
            raise SystemExit(f'Bandwidth differential failed: BSV {len(bsv)} rows, Rust {len(rust)} rows')
        for budget, active in [(6,1),(7,2),(8,4)]:
            counts = [sum((row[3] >> port) & 1 for row in bsv if row[1] == budget) for port in range(4)]
            assert counts[:active] == [128//active]*active and sum(counts) == 128, counts
        print('PASS: 9009 records match production BSV; 16/125 shared fully and evenly across 1, 2, and 4 active ports')


if __name__ == '__main__':
    main()
