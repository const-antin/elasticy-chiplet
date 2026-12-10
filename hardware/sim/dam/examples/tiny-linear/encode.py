#!/usr/bin/env python3
"""Re-encode the checked-in placement for the selected scalar width."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scalar-bits', type=int, choices=(1, 4), default=1)
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    root = here.parents[3]
    paths = sorted({str(p.parent) for tree in ('src', 'res', 'bsc-contrib/Libraries')
                    for p in (root / tree).rglob('*.bsv')})
    with tempfile.TemporaryDirectory(prefix='dam-encoder-') as directory:
        common = [os.environ.get('BSC', 'bsc'), '+RTS', '-K1G', '-RTS', '-sim', '-cpp',
                  '-Xcpp', '-Wno-invalid-pp-token', '-D', 'CHIPLET_SYSTEM',
                  '-D', 'CHIPLET_GRID_N=1', '-D', f'SIM_SCALAR_BITS={args.scalar_bits}',
                  '-p', ':'.join(['+', *paths]), '-bdir', directory, '-simdir', directory,
                  '-info-dir', directory]
        env = dict(os.environ, LC_ALL='C')
        for flags in [ ['-u', '-g', 'mkPackedConfigsSmoke', str(here / 'source/PackedConfigs.bsv')],
                       ['-e', 'mkPackedConfigsSmoke', '-o', str(Path(directory) / 'encode')]]:
            subprocess.run([*common, *flags], cwd=directory, env=env, check=True)
        subprocess.run([str(Path(directory) / 'encode')], cwd=directory, env=env, check=True)
        shutil.copy2(Path(directory) / 'instructions.hex', here / 'data/instructions.hex')
    print(f'Encoded scalar_bits={args.scalar_bits}; set the same scalar_bits in your run config.')


if __name__ == '__main__':
    main()
