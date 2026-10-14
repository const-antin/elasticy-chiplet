#!/usr/bin/env python3
"""Verify archived evidence and optionally restore frozen workloads without rebuilding placement."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = ROOT / 'examples/gpt_oss_c8/saved_demand_neighbor_sweep'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, help='Restore three workload directories here; normally example/out')
    args = parser.parse_args()
    checks = json.loads((ARCHIVE / 'verification.json').read_text())
    for name, expected in checks.items():
        assert hashlib.sha256((ARCHIVE / name).read_bytes()).hexdigest() == expected, name
    manifest = json.loads((ARCHIVE / 'manifest.json').read_text())
    with tempfile.TemporaryDirectory(prefix='neighbor-sweep-') as temporary:
        extracted = Path(temporary)
        with tarfile.open(ARCHIVE / 'neighbor-sweep-repro.tar.gz') as archive:
            archive.extractall(extracted, filter='data')
        for name, info in manifest['files'].items():
            assert hashlib.sha256((extracted / name).read_bytes()).hexdigest() == info['sha256'], name
        if args.output:
            destinations = [(extracted / f'workloads/g{grid}',
                             args.output / f'neighbor_sweep_128k_g{grid}_streaming_masks') for grid in (2, 4, 8)]
            for _, target in destinations:
                if target.exists():
                    raise FileExistsError(f'Refusing to overwrite existing workload: {target}')
            for source, target in destinations:
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copytree(source, target)
                print(target)
    print(f'Verified {len(checks)} archived evidence files and {len(manifest["files"])} frozen files.')


if __name__ == '__main__':
    main()
