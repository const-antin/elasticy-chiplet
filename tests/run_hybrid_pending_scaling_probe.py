#!/usr/bin/env python3
"""Measure isolated synthesized pending queues and check their real behavior."""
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
    parser.add_argument('--compile-timeout', type=int, default=120)
    parser.add_argument('--capacity', type=int, choices=(16, 128, 320), action='append')
    parser.add_argument('--scales-only', action='store_true')
    parser.add_argument('--behavior-only', action='store_true')
    args = parser.parse_args()
    if args.scales_only and args.behavior_only:
        parser.error('choose at most one of --scales-only and --behavior-only')

    root = Path(__file__).resolve().parents[1]
    build = args.build_dir.resolve()
    fixture_dir = root / 'tests/fixtures/vc_transport'
    bsc = shutil.which('bsc')
    if not bsc:
        raise SystemExit('bsc is required')
    paths = {str(p.parent) for p in (root / 'elasticy/src').rglob('*.bsv')}
    if args.bsc_contrib:
        paths.update(str(p.parent) for p in args.bsc_contrib.rglob('*.bsv'))

    def run(label, top, phase, timeout):
        out = build / top
        out.mkdir(parents=True, exist_ok=True)
        common = [bsc, '+RTS', '-K256M', '-RTS', '-sim', '-cpp', '-Xcpp',
                  '-Wno-invalid-pp-token', '-aggressive-conditions',
                  '-show-elab-progress', '-bdir', str(out), '-simdir', str(out),
                  '-info-dir', str(out), '-p', '+:' + ':'.join(sorted(paths))]
        if phase == 'compile':
            if top == 'mkHybridPendingBehaviorProbe':
                fixture = fixture_dir / 'HybridPendingScalingProbe.bsv'
                selected_top = top
            else:
                fixture = fixture_dir / 'HybridPendingScaleWrapper.bsv'
                capacity = top.removeprefix('mkHybridPendingScale')
                common += ['-D', f'PENDING_CAPACITY_{capacity}']
                selected_top = 'mkHybridPendingScaleWrapper'
            command = common + ['-u', '-g', selected_top, str(fixture)]
        elif phase == 'link':
            command = common + ['-e', top, '-o', str(out / 'probe')]
        else:
            command = [str(out / 'probe')]
        (out / (phase + '.command')).write_text('\n'.join(command) + '\n')
        log = out / (phase + '.log')
        start = time.monotonic()
        with log.open('w') as stream:
            try:
                result = subprocess.run(command, cwd=out,
                                        env=dict(os.environ, LC_ALL='C'),
                                        stdout=stream, stderr=subprocess.STDOUT,
                                        timeout=timeout)
            except subprocess.TimeoutExpired:
                elapsed = time.monotonic() - start
                stream.write(f'\nTIMEOUT after {elapsed:.1f}s (limit {timeout}s)\n')
                print(f'{label}: TIMEOUT {elapsed:.1f}s log={log}', flush=True)
                return False, True, elapsed, log
        elapsed = time.monotonic() - start
        output = log.read_text()
        ok = result.returncode == 0 and not any(
            mark in output for mark in ('FAIL', 'FATAL', 'TIMEOUT'))
        print(f'{label}: {"PASS" if ok else "FAIL"} {elapsed:.1f}s log={log}', flush=True)
        if not ok:
            print(output[-7000:])
        return ok, False, elapsed, log

    failures = []
    if not args.scales_only:
        top = 'mkHybridPendingBehaviorProbe'
        for phase, timeout in (('compile', args.compile_timeout),
                               ('link', args.compile_timeout), ('simulate', 30)):
            ok, timed_out, _, log = run(f'{top}/{phase}', top, phase, timeout)
            if not ok:
                raise SystemExit(f'{phase} failed: {log}')
        if 'PASS hybrid pending balanced-selection behavior' not in log.read_text():
            raise SystemExit('behavior verdict missing from simulation')

    if not args.behavior_only:
        for capacity in args.capacity or (16, 128, 320):
            top = f'mkHybridPendingScale{capacity}'
            ok, timed_out, _, log = run(f'{top}/compile', top, 'compile',
                                        args.compile_timeout)
            if not ok and not timed_out:
                failures.append(str(log))
    if failures:
        raise SystemExit('Unexpected compile failures: ' + ', '.join(failures))


if __name__ == '__main__':
    main()
