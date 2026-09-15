#!/usr/bin/env python3
"""Build an isolated, runtime-positioned GRID_N model using node protocol v3."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shlex
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1] / 'node'
ELASTICY = ROOT.parents[2]
PROTOCOL = 3


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--grid-n', type=int, required=True)
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--opt-level', type=int, choices=range(4), default=2)
    parser.add_argument('--scalar-bits', type=int, choices=(1, 4), default=1)
    parser.add_argument('--link-mode', choices=('ordinary', 'symbolic'), default='ordinary')
    parser.add_argument('--jobs', type=int, default=os.cpu_count() or 1)
    args = parser.parse_args()
    if not 1 <= args.grid_n <= 31:
        parser.error('--grid-n must be 1..31 (local geometry must fit 64x64)')
    if args.jobs < 1:
        parser.error('--jobs must be positive')
    bsc = os.environ.get('BSC') or shutil.which('bsc')
    if not bsc:
        parser.error('Put bsc on PATH or set BSC')
    os.environ['LC_ALL'] = 'C'
    build = args.build_dir.resolve()
    build.mkdir(parents=True, exist_ok=True)
    compiler = os.environ.get('CXX') or shutil.which('clang++') or 'c++'
    # Unified IO includes its ragged table: AnyGroupConfig exceeds 4096 bits.
    # The bridge and runtime negotiate this separate programming envelope.
    config_bits = 8192
    inputs = {'scalar_bits': args.scalar_bits, 'link_mode': args.link_mode, 'cxx': compiler, 'jobs': args.jobs, 'grid_n': args.grid_n, 'opt_level': args.opt_level,
              'protocol_version': PROTOCOL, 'config_bits': config_bits, 'bsc': str(Path(bsc).resolve()),
              'architecture': platform.machine()}
    stamp = build / 'build_inputs.json'
    if stamp.exists() and json.loads(stamp.read_text()) != inputs:
        parser.error('build directory belongs to a different hardware/compiler configuration')
    stamp.write_text(json.dumps(inputs, indent=2) + '\n')
    # A failed rebuild must never leave a success manifest for stale binaries.
    (build / 'model.json').unlink(missing_ok=True)
    bsv = build / 'bsv'
    cxx = build / 'cxx'
    bsv.mkdir(exist_ok=True)
    cxx.mkdir(exist_ok=True)
    darwin = platform.system() == 'Darwin'
    helper = build / ('stackfix.dylib' if darwin else 'stackfix.so')
    flags = ['-shared'] if darwin else ['-shared', '-fPIC']
    if darwin and platform.machine() in ('arm64', 'aarch64'):
        flags += ['-arch', 'arm64e', '-arch', 'arm64']
    subprocess.run([os.environ.get('CC', 'cc'), *flags, '-o', str(helper),
                    str(ROOT / 'native/stackfix.c'), '-lpthread',
                    *([] if darwin else ['-ldl'])], check=True)
    source_roots = [ELASTICY / tree for tree in ['src', 'res', 'bsc-contrib/Libraries']]
    # Never add old chiplet build directories to the import path: their .bo
    # artifacts may have been compiled for a different GRID_N.
    paths = sorted({str(p.parent) for tree in source_roots for p in tree.rglob('*.bsv')})
    # Larger GRID_N multiplies per-unit elaboration (12 IO units at GRID_N=4 vs 3
    # at GRID_N=1), and the id->filename table in PathForId elaborates at every
    # use site, so the default 1M unfolding budget is not enough past GRID_N=1.
    common = ['+RTS', '-K3G', '-RTS', '-sim', '-bdir', str(bsv), '-simdir', str(cxx),
              '-steps', '20000000', '-steps-warn-interval', '5000000',
              '-info-dir', str(bsv), '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
              '-D', f'SIM_SCALAR_BITS={args.scalar_bits}', '-D', f'DAM_CONFIG_BITS={config_bits}',
              '-D', 'CHIPLET_SYSTEM', '-D', f'CHIPLET_GRID_N={args.grid_n}',
              '-D', 'CHIPLET_GRID_X=2', '-D', 'CHIPLET_GRID_Y=2',
              '-p', ':'.join(['+', str(ROOT), *paths])]
    source = ROOT / 'NodeWorker.bsv'
    top = 'mkDamNode'
    deps = build / 'bsv_deps.mk'
    with deps.open('w') as output:
        subprocess.run([sys.executable, str(ELASTICY / 'res/gen_bsv_deps.py'),
                        str(bsv), str(source), *map(str, source_roots), '--top', top],
                       stdout=output, check=True)
    # gen_bsv_deps includes the explicitly named top even outside source_roots.
    command = shlex.join([bsc, *common, '-aggressive-conditions'])
    subprocess.run(['make', f'-j{args.jobs}', '-f', str(deps), f'BSC_CMD={command}', 'all'],
                   cwd=build, check=True)
    subprocess.run([bsc, *common, '-u', '-aggressive-conditions', '-g', top, str(source)],
                   cwd=build, check=True)
    obj = build / 'node_bridge.o'
    subprocess.run([compiler, '-std=c++17', '-O2', '-fPIC', '-c',
                    str(ROOT / 'native/node_bridge.cpp'), '-o', str(obj)], check=True)
    env = dict(os.environ, CXX=str(ELASTICY / 'sim/dam/build/cxx_wrapper.py'),
               DAM_CXX=compiler, DAM_BUILD_JOBS=str(args.jobs), DAM_LINK_MODE=args.link_mode)
    subprocess.run([bsc, *common, '-e', top, '-o', str(build / 'node'),
                    '-parallel-sim-link', str(args.jobs), '-Xc++', f'-O{args.opt_level}', str(obj)],
                   cwd=build, env=env, check=True)
    width, height = 2*args.grid_n+1, 2*args.grid_n+2
    artifacts = [build / 'node', build / 'node.so', helper]
    for artifact in artifacts:
        if not artifact.is_file():
            raise SystemExit(f'build did not produce {artifact}')
    model = {**inputs, 'width': width, 'height': height, 'lanes': 4*(width+height),
             'data_words': 34, 'config_words': config_bits//32, 'data_bits': 1086, 'config_bits': config_bits,
             'artifact_sha256': {p.name: sha256(p) for p in artifacts}}
    (build / 'model.json').write_text(json.dumps(model, indent=2) + '\n')
    print(json.dumps(model, indent=2))


if __name__ == '__main__':
    main()
