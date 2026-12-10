#!/usr/bin/env python3
"""Exercise the production chiplet scheduler at and beyond its slot bound."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bsc', default=os.environ.get('BSC'))
    parser.add_argument('--output-dir', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    bsc = args.bsc or str(root / 'sim/dam/artifacts/toolchains/bsc-streaming/bin/bsc')
    out = args.output_dir or Path(tempfile.mkdtemp(prefix='scheduler-capacity-'))
    out.mkdir(parents=True, exist_ok=True)
    search = '+:' + str(Path(__file__).parent) + ':' + ':'.join(
        sorted({str(p.parent) for p in (root / 'src').rglob('*.bsv')}))
    env = dict(os.environ, LC_ALL='C', LANG='C')
    common = [bsc, '-sim', '-cpp', '-D', 'CHIPLET_SYSTEM', '-p', search,
              '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out)]
    cases = [('mkSchedulerSixteenOrderLevelsTest', 'PASS: all 16 scheduler slots distinct and completed'),
             ('mkSchedulerAllOrderedSlotsTest', 'PASS: all 16 scheduler slots distinct and completed'),
             ('mkSchedulerAllReadySlotsTest', 'PASS: all 16 scheduler slots distinct and completed'),
             ('mkSchedulerAllSlotsTest', 'PASS: all 16 scheduler slots distinct and completed'),
             ('mkSchedulerLastSlotTest', 'PASS: scheduler slot15 configured, requested and completed'),
             ('mkSchedulerCapacityTest', 'SCHEDULER_STREAM_ID_OUT_OF_RANGE'),
             ('mkSchedulerRequestCapacityTest', 'SCHEDULER_STREAM_ID_OUT_OF_RANGE request')]
    for top, expected in cases:
        with (out / (top + '.build.log')).open('w') as log:
            subprocess.run(common + ['-u', '-g', top, str(Path(__file__).with_name('SchedulerCapacityTest.bsv'))],
                           env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=180)
            subprocess.run(common + ['-e', top, '-o', str(out / top)],
                           env=env, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=180)
        result = subprocess.run([str(out / top)], env=env, capture_output=True, text=True, timeout=30)
        text = result.stdout + result.stderr
        (out / (top + '.run.log')).write_text(text)
        if expected not in text or 'FAIL:' in text:
            raise RuntimeError(f'{top} failed; see {out / (top + ".run.log")}: {text[-1500:]}')
        if expected.startswith('PASS:') and result.returncode:
            raise RuntimeError(f'{top} exited {result.returncode}')
        if not expected.startswith('PASS:') and 'sid=16 capacity=16' not in text:
            raise RuntimeError(f'{top} did not reject the exact upper bound')
        print(f'PASS {top}: {expected}', flush=True)
    print('Artifacts:', out)


if __name__ == '__main__':
    main()
