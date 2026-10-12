#!/usr/bin/env python3
"""Check the SCC patch against an unmodified BSC source checkout.

Usage: check_scc.py /path/to/bsc-source --ghc /path/to/ghc
The check compares exact ordering, not only graph equivalence. No installed
compiler or source checkout is changed. The tiny ErrorUtil replacement is used
only in this isolated test of valid graphs, which never call internalError.
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('--ghc', default='ghc')
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    source = args.source.resolve() / 'src/comp'
    with tempfile.TemporaryDirectory(prefix='bsc-scc-check-') as directory:
        work = Path(directory)
        comp = work / 'src/comp'
        comp.mkdir(parents=True)
        original = (source / 'SCC.hs').read_text()
        (comp / 'OldSCC.hs').write_text(original.replace('module SCC(', 'module OldSCC(', 1))
        (comp / 'SCC.hs').write_text(original)
        shutil.copy2(source / 'Balanced.lhs', comp / 'Balanced.lhs')
        shutil.copy2(here / 'check-scc.hs', comp / 'Main.hs')
        (comp / 'ErrorUtil.hs').write_text('module ErrorUtil(internalError) where\ninternalError :: String -> a\ninternalError = error\n')
        subprocess.run(['patch', '-p1', '-i', str(here / 'bsc-scc-linear.patch')], cwd=work, check=True)
        subprocess.run([args.ghc, '-O2', '-o', 'check', 'Main.hs'], cwd=comp, check=True)
        subprocess.run([str(comp / 'check')], cwd=comp, check=True)


if __name__ == '__main__':
    main()
