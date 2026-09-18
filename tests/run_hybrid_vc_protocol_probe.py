#!/usr/bin/env python3
"""Compile and execute the synthesizable hybrid source/credit protocol probe."""
import os
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-port', action='store_true')
    parser.add_argument('--bsc-contrib', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    bsc = shutil.which('bsc')
    if not bsc:
        raise SystemExit('bsc is required')
    with tempfile.TemporaryDirectory(prefix='hybrid-vc-protocol-') as directory:
        out = Path(directory)
        paths = {str(p.parent) for p in (root / 'elasticy/src').rglob('*.bsv')}
        if args.bsc_contrib:
            paths.update(str(p.parent) for p in args.bsc_contrib.rglob('*.bsv'))
        common = [bsc, '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
                  '-aggressive-conditions', '-bdir', directory,
                  '-simdir', directory, '-info-dir', directory,
                  '-p', '+:' + ':'.join(sorted(paths))]
        name = 'SourcePortCreditProbe' if args.source_port else 'HybridVCProtocolProbe'
        verdict = ('PASS independent source port credit addressing' if args.source_port else
                   'PASS hybrid source lifecycle and local credits')
        fixture = root / f'tests/fixtures/vc_transport/{name}.bsv'
        for flags in (['-u', '-g', 'mk' + name, str(fixture)],
                      ['-e', 'mk' + name, '-o', str(out / 'probe')]):
            run = subprocess.run(common + flags, cwd=out, env=dict(os.environ, LC_ALL='C'),
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if run.returncode:
                raise SystemExit(run.stdout)
        run = subprocess.run([str(out / 'probe')], cwd=out, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, timeout=60)
        if run.returncode or any(word in run.stdout for word in ('FAIL', 'FATAL', 'TIMEOUT')):
            raise SystemExit(run.stdout)
        if verdict not in run.stdout:
            raise SystemExit('missing verdict:\n' + run.stdout)
        print(run.stdout.strip())


if __name__ == '__main__':
    main()
