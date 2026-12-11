#!/usr/bin/env python3
"""Compile and cache independent Bluesim operators. No fabric top is imported."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
from wrappers import source, SPECS

ROOT = Path(__file__).resolve().parent
ELASTICY = ROOT.parents[1]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def tool(name):
    result = shutil.which(os.environ.get(name.upper(), name))
    if not result:
        raise RuntimeError(f'{name} is required to build hardware operators')
    return str(Path(result).resolve())


def common(build, scalar_bits=4, pmu_sets=128, source_root=None):
    source_root = source_root or ELASTICY
    roots = [source_root/'src', source_root/'bsc-contrib/Libraries']
    paths = sorted({str(p.parent) for root in roots for p in root.rglob('*.bsv')})
    for name in ('bsv', 'sim'): (build/name).mkdir(parents=True, exist_ok=True)
    return ['+RTS', '-K3G', '-RTS', '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
            '-bdir', str(build/'bsv'), '-simdir', str(build/'sim'), '-info-dir', str(build/'bsv'),
            '-steps', '40000000', '-steps-max-intervals', '40',
            '-D', f'SIM_SCALAR_BITS={scalar_bits}', '-D', f'PMU_SETS={pmu_sets}',
            '-D', 'CHIPLET_SYSTEM', '-D', 'CHIPLET_GRID_N=1', '-D', 'CHIPLET_GRID_X=1', '-D', 'CHIPLET_GRID_Y=1',
            '-D', 'DAM_RUNTIME_KNOBS', '-D', 'OPERATOR_DFSIM',
            *(('-D', 'PIPELINE_ALUS') if os.environ.get('DAM_PIPELINE_ALUS') == '1' else ()),
            '-p', ':'.join(['+', str(build), *paths])]


def run(cmd, log, env_extra=None, **kwargs):
    env = dict(os.environ, LC_ALL="C")
    if env_extra: env.update(env_extra)
    subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, check=True, env=env, **kwargs)


def build_operator(kind, scalar_bits=4, pmu_sets=128):
    wrapper = source(kind)
    source_root = Path(os.environ.get('ELASTICY_SHARED_PMU_SOURCE', str(ELASTICY))) if kind == 'IOPrefetch' else ELASTICY
    bsc = tool('bsc')
    cxx_pref = os.environ.get('CXX') or shutil.which('clang++') or 'c++'
    cxx = str(Path(shutil.which(cxx_pref) or tool('c++')).resolve())
    is_clang = 'clang' in Path(cxx).name
    files = [ROOT/'bridge.cpp', ROOT/'build.py',
             ELASTICY/'sim/dam/node/native/stackfix.c']
    files += sorted((source_root/'src').rglob('*.bsv'))
    files += sorted((source_root/'bsc-contrib/Libraries').rglob('*.bsv'))
    identity = dict(wrapper=wrapper, scalar_bits=scalar_bits, pmu_sets=pmu_sets, bsc=bsc, cxx=cxx,
                    platform=platform.platform(),
                    compiler=subprocess.check_output([bsc, '-v'], text=True),
                    cxx_version=subprocess.check_output([cxx, '--version'], text=True),
                    files={str(p.relative_to(source_root) if p.is_relative_to(source_root) else p.relative_to(ELASTICY)):digest(p) for p in files})
    if os.environ.get('DAM_PIPELINE_ALUS') == '1':
        identity['pipeline_alus'] = True
    key = hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()
    cache = ROOT/'artifacts/models'; cache.mkdir(parents=True, exist_ok=True)
    build = cache/key
    with (cache/(key+'.lock')).open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        manifest = build/'model.json'
        if manifest.is_file():
            data = json.loads(manifest.read_text())
            if all((build/p).is_file() and digest(build/p)==h for p,h in data['artifacts'].items()):
                return build/'operator'
        build.mkdir(exist_ok=True)
        manifest.unlink(missing_ok=True)
        (build/'Operator.bsv').write_text(wrapper)
        flags = common(build, scalar_bits, pmu_sets, source_root)
        print(f'Building independent {kind} operator → {build}', flush=True)
        try:
            with (build/'build.log').open('w') as log:
                run([bsc, *flags, '-u', '-aggressive-conditions', '-g', 'mkOperator', str(build/'Operator.bsv')], log, cwd=build)
                run([cxx, '-std=c++17', '-O2', '-fPIC', '-c', str(ROOT/'bridge.cpp'), '-o', 'bridge.o'], log, cwd=build)
                cxx_flags = ['-Xc++', '-O2'] + (['-Xc++', '-fbracket-depth=4096', '-Xc++', '-fno-strict-aliasing'] if is_clang else [])
                run([bsc, *flags, '-e', 'mkOperator', '-o', 'operator', '-parallel-sim-link', '4', *cxx_flags, 'bridge.o'], log, env_extra={'CXX': cxx}, cwd=build)
                helper = 'stackfix.dylib' if platform.system()=='Darwin' else 'stackfix.so'
                extra = ['-arch','arm64e','-arch','arm64'] if platform.system()=='Darwin' and platform.machine()=='arm64' else []
                run([tool('cc'), '-shared', '-fPIC', *extra, str(ELASTICY/'sim/dam/node/native/stackfix.c'), '-o', str(build/helper), '-lpthread', *([] if platform.system()=='Darwin' else ['-ldl'])], log)
        except subprocess.CalledProcessError as e:
            raise RuntimeError(f'{kind} hardware build failed; see {build / "build.log"}') from e
        forbidden = ['mkModernHeteroSystem.cxx','mkChipletSystem.cxx','mkVCInterconnect.cxx']
        if any((build/'sim'/f).exists() for f in forbidden):
            raise RuntimeError('Operator build unexpectedly imported fabric hardware')
        data = dict(identity=identity, artifacts={p:digest(build/p) for p in ['operator','operator.so',helper]})
        manifest.write_text(json.dumps(data, indent=2)+'\n')
        return build/'operator'


def encode(source_path, scalar_bits, pmu_sets):
    source_path = Path(source_path).resolve()
    build = source_path.parent/'encoder'; build.mkdir(exist_ok=True)
    flags = common(build, scalar_bits, pmu_sets)
    with (build/'build.log').open('w') as log:
        run([tool('bsc'), *flags, '-u', '-g', 'mkOperatorConfigs', str(source_path)], log, cwd=build)
        run([tool('bsc'), *flags, '-e', 'mkOperatorConfigs', '-o', 'encode'], log, cwd=build)
    return subprocess.check_output(['./encode'], text=True, cwd=build)


if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('kind', choices=SPECS)
    parser.add_argument('--scalar-bits',type=int,choices=[1,4],default=4)
    parser.add_argument('--pmu-sets',type=int,default=128)
    args=parser.parse_args()
    print(build_operator(args.kind,args.scalar_bits,args.pmu_sets))
