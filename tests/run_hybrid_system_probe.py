#!/usr/bin/env python3
"""Compile actual system wrappers with distinct per-define caches and schedules."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import time

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--build-dir', type=Path, required=True)
    p.add_argument('--bsc-contrib', type=Path, required=True)
    p.add_argument('--top', default='mkHybridSystemIntegrationProbe')
    p.add_argument('--source', default='tests/fixtures/vc_transport/HybridSystemIntegrationProbe.bsv')
    p.add_argument('--define', action='append', default=[])
    p.add_argument('--compile-only', action='store_true')
    p.add_argument('--timeout', type=int, default=3600)
    p.add_argument('--expect-output')
    p.add_argument('--dpi', action='store_true')
    p.add_argument('--budget-chips', type=int)
    p.add_argument('--check-counter', action='store_true')
    a = p.parse_args()
    root = Path(__file__).resolve().parents[1]
    out = a.build_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    signature = '\n'.join(sorted(a.define)) + '\n'
    stamp = out / 'defines.txt'
    if stamp.exists() and stamp.read_text() != signature:
        raise SystemExit('Use a separate build directory for each define configuration')
    stamp.write_text(signature)
    paths = {str(f.parent) for f in (root / 'elasticy/src').rglob('*.bsv')}
    paths.update(str(f.parent) for f in a.bsc_contrib.rglob('*.bsv'))
    paths.add(str(root / 'hardware/test/System'))
    common = [shutil.which('bsc') or 'bsc', '+RTS', '-K256M', '-RTS',
              '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
              '-aggressive-conditions', '-show-schedule', '-show-elab-progress',
              '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
              '-p', '+:' + ':'.join(sorted(paths))]
    for define in a.define:
        common += ['-D', define]
    def run(label, command):
        log = out / (label + '.log')
        (out / (label + '.command')).write_text('\n'.join(command) + '\n')
        start = time.monotonic()
        with log.open('w') as f:
            result = subprocess.run(command, cwd=out, env=dict(os.environ, LC_ALL='C',
                                    CXX=str(root / 'hardware/res/bsc_cxx_wrapper.sh')),
                                    stdout=f, stderr=subprocess.STDOUT, timeout=a.timeout)
        output = log.read_text()
        print(f'{label}: {time.monotonic() - start:.1f}s, log={log}', flush=True)
        if result.returncode or any(t in output for t in ('FAIL', 'FATAL', 'TIMEOUT')):
            raise SystemExit(output[-10000:])
        return output
    run(a.top + '-compile', common + ['-u', '-g', a.top, str(root / a.source)])
    if a.compile_only:
        print('PASS compile ' + a.top)
        return
    objects = []
    if a.dpi:
        for source in sorted((root / 'elasticy/dpi').glob('*.c')):
            obj = out / (source.stem + '.o')
            run(source.stem + '-compile', ['cc', '-c', '-fPIC', '-O1', str(source), '-o', str(obj)])
            objects += ['-Xl', str(obj)]
    run(a.top + '-link', common + ['-e', a.top, '-o', str(out / a.top),
                                 '-parallel-sim-link', '4', '-Xc++', '-O0', *objects])
    if a.budget_chips is not None:
        if a.budget_chips < 1:
            raise SystemExit('--budget-chips must be positive')
        (out / 'chiplet_bandwidth.hex').write_text('00000001\n' * (a.budget_chips * 8 * 3))
    output = run(a.top + '-simulate', [str(out / a.top)])
    if (a.expect_output or 'PASS ' + a.top) not in output:
        raise SystemExit('Missing verdict: ' + output[-4000:])
    if a.check_counter:
        import sys
        sys.path.insert(0, str(root / 'scripts'))
        from check_chiplet_throughput import analyze
        print(analyze(output))
    else:
        print(output.strip())

if __name__ == '__main__':
    main()
