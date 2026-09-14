#!/usr/bin/env python3
"""Build a small production scheduler/handshake relocation regression."""
import os
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ELASTICY = HERE.parents[3]
PASS = 'PASS relocated and static schedulers; input/output handshake locations; late setter guarded'


def main():
    bsc = os.environ.get('BSC') or shutil.which('bsc')
    if not bsc:
        raise SystemExit('Put bsc on PATH or set BSC')
    build = HERE.parents[1] / 'artifacts/location_test'
    build.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LC_ALL='C')
    paths = sorted({str(p.parent) for p in (ELASTICY / 'src').rglob('*.bsv')})
    common = ['+RTS', '-K256M', '-RTS', '-sim', '-aggressive-conditions', '-cpp',
              '-Xcpp', '-Wno-invalid-pp-token', '-D', 'CHIPLET_SYSTEM',
              '-p', ':'.join(['+', str(HERE), *paths]),
              '-bdir', str(build), '-simdir', str(build), '-info-dir', str(build)]
    # Match Elasticy's production -aggressive-conditions flag. Without it, the
    # existing output handshake's conditional FIFO guards inhibit request issue.
    with (build / 'build.log').open('w') as log:
        for args in [['-u', '-g', 'mkLocationTest', str(HERE / 'LocationTest.bsv')],
                     ['-e', 'mkLocationTest', '-o', str(build / 'test')]]:
            subprocess.run([bsc, *common, *args], cwd=build, env=env, check=True,
                           stdout=log, stderr=subprocess.STDOUT)
    run = subprocess.run([str(build / 'test')], cwd=build, env=env, check=True,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    (build / 'run.log').write_text(run.stdout)
    # Bluesim $finish(1) need not produce a nonzero process exit status.
    if PASS not in run.stdout or 'FAIL' in run.stdout:
        raise SystemExit(f'Regression failed; inspect {build / "run.log"}')
    print(PASS)


if __name__ == '__main__':
    main()
