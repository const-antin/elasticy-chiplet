#!/usr/bin/env python3
"""Run real BSV handshake/group lifetime regressions with retained schedules."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--bsc-contrib', type=Path, required=True)
    parser.add_argument('--top', default='mkHybridOutputLifetimeProbe')
    parser.add_argument('--define', action='append', default=[])
    parser.add_argument('--compile-groups', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    out = args.build_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    paths = {str(p.parent) for p in (root / 'elasticy/src').rglob('*.bsv')}
    paths.update(str(p.parent) for p in args.bsc_contrib.rglob('*.bsv'))
    common = [shutil.which('bsc') or 'bsc', '+RTS', '-K256M', '-RTS',
              '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
              '-aggressive-conditions', '-show-schedule', '-show-elab-progress',
              '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
              '-p', '+:' + ':'.join(sorted(paths))]
    for define in args.define:
        common += ['-D', define]

    def run(label, command):
        (out / (label + '.command')).write_text('\n'.join(command) + '\n')
        log = out / (label + '.log')
        with log.open('w') as stream:
            result = subprocess.run(command, cwd=out, env=dict(os.environ, LC_ALL='C'),
                                    stdout=stream, stderr=subprocess.STDOUT, timeout=900)
        output = log.read_text()
        if result.returncode or any(x in output for x in ('FAIL', 'FATAL', 'TIMEOUT')):
            raise SystemExit(f'{label} failed: {log}\n' + output[-8000:])
        return output

    if args.compile_groups:
        for group in ('IO_3META', 'COMPUTE_DIRECT', 'MATMUL_0PRE_0POST', 'PMU_3META_COMPUTE'):
            source = root / f'elasticy/src/SCU/Groups/Reconfigurable_{group}.bsv'
            run('compile-' + group, common + ['-u', str(source)])
            print('PASS compiled ' + group, flush=True)
        return
    fixture = ('HybridOutputLifetimeProbe' if 'Output' in args.top else
               'HybridGroupLifetimeProbe')
    run(args.top + '-compile', common + ['-u', '-g', args.top,
        str(root / f'tests/fixtures/vc_transport/{fixture}.bsv')])
    run(args.top + '-link', common + ['-e', args.top, '-o', str(out / args.top),
                                    '-parallel-sim-link', '4', '-Xc++', '-O0'])
    output = run(args.top + '-simulate', [str(out / args.top)])
    if 'PASS ' + args.top not in output:
        raise SystemExit('Missing verdict: ' + output[-4000:])
    print(output.strip())


if __name__ == '__main__':
    main()
