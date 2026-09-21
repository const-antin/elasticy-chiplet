#!/usr/bin/env python3
"""Compile and simulate the banked pending-queue behavior fixture."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--bsc-contrib', type=Path)
    parser.add_argument('--compile-timeout', type=int, default=180)
    target = parser.add_mutually_exclusive_group()
    target.add_argument('--scale', type=int, choices=(128, 384))
    target.add_argument('--setup-384', action='store_true')
    target.add_argument('--system-setup', action='store_true')
    target.add_argument('--setup-small', action='store_true')
    target.add_argument('--fallback', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    build = args.build_dir.resolve()
    build.mkdir(parents=True, exist_ok=True)
    bsc = shutil.which('bsc')
    if not bsc:
        raise SystemExit('bsc is required')
    paths = {str(p.parent) for p in (root / 'elasticy/src').rglob('*.bsv')}
    paths.add(str(root / 'tests/fixtures/vc_transport'))
    if args.bsc_contrib:
        paths.update(str(p.parent) for p in args.bsc_contrib.rglob('*.bsv'))
    top = ('mkHybridSystemSetupCapacityWrapper' if args.system_setup else
           'mkHybridSetupCapacityWrapper' if args.setup_384 else
           'mkHybridVCSetupProbe' if args.setup_small else
           'mkHybridPendingFallbackProbe' if args.fallback else
           'mkHybridPendingBanksScaleWrapper' if args.scale else
           'mkHybridPendingBanksProbe')
    common = [bsc, '+RTS', '-K256M', '-RTS', '-sim', '-cpp', '-Xcpp',
              '-Wno-invalid-pp-token', '-aggressive-conditions', '-verbose', '-show-stats',
              '-show-schedule',
              '-show-elab-progress', '-bdir', str(build), '-simdir', str(build),
              '-info-dir', str(build), '-p', '+:' + ':'.join(sorted(paths))]
    if args.system_setup:
        common += ['-D', 'CHIPLET_SYSTEM', '-D', 'CHIPLET_GRID_X=2',
                   '-D', 'CHIPLET_GRID_Y=2', '-D', 'CHIPLET_GRID_N=2']
    if args.scale == 384 or args.setup_384:
        common += ['-D', 'PENDING_BANKS_384']
    fixture = ('HybridSystemSetupCapacityWrapper.bsv' if args.system_setup else
               'HybridSetupCapacityWrapper.bsv' if args.setup_384 else
               'HybridVCSetupProbe.bsv' if args.setup_small else
               'HybridPendingBanksProbe.bsv' if args.fallback else
               'HybridPendingBanksScaleWrapper.bsv' if args.scale else
               'HybridPendingBanksProbe.bsv')
    commands = (
        ('compile', common + ['-u', '-g', top,
                              str(root / 'tests/fixtures/vc_transport' / fixture)],
         args.compile_timeout),
    )
    phases = commands if (args.scale or args.setup_384 or args.system_setup) else commands + (
        ('link', common + ['-e', top, '-o', str(build / 'probe')], args.compile_timeout),
        ('simulate', [str(build / 'probe')], 30),
    )
    for phase, command, timeout in phases:
        (build / (phase + '.command')).write_text('\n'.join(command) + '\n')
        log = build / (phase + '.log')
        start = time.monotonic()
        with log.open('w') as stream:
            try:
                result = subprocess.run(command, cwd=build,
                                        env=dict(os.environ, LC_ALL='C'),
                                        stdout=stream, stderr=subprocess.STDOUT,
                                        timeout=timeout)
            except subprocess.TimeoutExpired:
                stream.write(f'\nTIMEOUT after {timeout}s\n')
                raise SystemExit(f'{phase}: TIMEOUT; log={log}')
        output = log.read_text()
        if result.returncode or any(word in output for word in ('FAIL', 'FATAL', 'TIMEOUT')):
            raise SystemExit(f'{phase}: FAIL after {time.monotonic()-start:.1f}s; '
                             f'log={log}\n{output[-7000:]}')
        print(f'{phase}: PASS {time.monotonic()-start:.1f}s log={log}', flush=True)
    verdict = ('PASS hybrid setup acknowledged commit, rollback, arm, retry migration, stale cleanup and drain cleanup'
               if args.setup_small else
               'PASS hybrid pending exact 17-entry flat fallback' if args.fallback else
               'PASS hybrid pending banked full-capacity ordering and cleanup')
    if not (args.scale or args.setup_384 or args.system_setup) and verdict not in output:
        raise SystemExit('simulation verdict missing')
    if not (args.scale or args.setup_384 or args.system_setup or args.setup_small):
        command = [str(build / 'probe'), '+overflow']
        (build / 'simulate-overflow.command').write_text('\n'.join(command) + '\n')
        log = build / 'simulate-overflow.log'
        with log.open('w') as stream:
            result = subprocess.run(command, cwd=build, stdout=stream,
                                    stderr=subprocess.STDOUT, timeout=30)
        if 'FATAL hybrid pending queue overflow: admission contract violated' not in log.read_text():
            raise SystemExit(f'simulate-overflow: missing exact-capacity rejection; log={log}')
        print(f'simulate-overflow: PASS expected rejection log={log}', flush=True)


if __name__ == '__main__':
    main()
