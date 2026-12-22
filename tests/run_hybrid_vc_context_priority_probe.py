#!/usr/bin/env python3
"""Verify per-link context priority & zero priority inversion in HybridVCSetup (2 E2E credits)."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bsc-contrib', type=Path, required=True)
    parser.add_argument('--build-dir', type=Path)
    parser.add_argument('--top', default='mkHybridVCContextPriorityProbe')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    bsc = shutil.which('bsc')
    if not bsc:
        raise SystemExit('bsc is required')
    hw_src = root / 'hardware/src'
    if not hw_src.is_dir():
        hw_src = root / 'elasticy/src'

    def run(out):
        out.mkdir(parents=True, exist_ok=True)
        paths = {str(p.parent) for base in (hw_src, args.bsc_contrib)
                 for p in base.rglob('*.bsv')}
        common = [bsc, '+RTS', '-K256M', '-RTS', '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
                  '-aggressive-conditions', '-show-schedule',
                  '-D', 'HYBRID_VC', '-D', 'SIM_SCALAR_BITS=1',
                  '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
                  '-p', '+:' + ':'.join(sorted(paths))]
        top = args.top
        commands = [
            common + ['-u', '-g', top, str(root / 'tests/fixtures/vc_transport/HybridVCContextPriorityProbe.bsv')],
            common + ['-e', top, '-o', str(out / 'probe')],
            [str(out / 'probe')],
        ]
        for label, cmd in zip(('compile', 'link', 'simulate'), commands):
            log = out / (label + '.log')
            with log.open('w') as stream:
                result = subprocess.run(cmd, cwd=out, env=dict(os.environ, LC_ALL='C'),
                                        stdout=stream, stderr=subprocess.STDOUT, timeout=300)
            output = log.read_text()
            if result.returncode or any(x in output for x in ('FAIL', 'FATAL', 'TIMEOUT')):
                raise SystemExit(f'{label} failed; log: {log}\n' + '\n'.join(output.splitlines()[-50:]))
            if label == 'simulate':
                if 'PASS hybrid context link priority' not in output:
                    raise SystemExit('missing context priority verdict:\n' + output)
                print(output.strip())

    if args.build_dir:
        run(args.build_dir.resolve())
    else:
        with tempfile.TemporaryDirectory(prefix='hybrid-ctx-prio-') as tmp:
            run(Path(tmp))


if __name__ == '__main__':
    main()
