#!/usr/bin/env python3
"""Generate the current three-buffer group's Bluesim hierarchy and record sizes.
This idle probe measures generated source, not functionality or cycle throughput.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[2]
HW = ROOT / 'elasticy'

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, default=Path(__file__).parent/'hardware-build/group-probe')
    parser.add_argument('--bsc', default=os.environ.get('BSC') or shutil.which('bsc'))
    args = parser.parse_args()
    if not args.bsc:
        parser.error('set BSC or pass --bsc')
    build = args.build_dir.resolve()
    build.mkdir(parents=True, exist_ok=True)
    paths = sorted({str(p.parent) for tree in ['src', 'res', 'bsc-contrib/Libraries'] for p in (HW/tree).rglob('*.bsv')})
    common = [args.bsc, '+RTS', '-K3G', '-RTS', '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
              '-aggressive-conditions', '-steps', '20000000', '-D', 'CHIPLET_SYSTEM',
              '-D', 'CHIPLET_GRID_N=1', '-D', 'SIM_SCALAR_BITS=1',
              '-bdir', str(build), '-simdir', str(build), '-info-dir', str(build), '-p', ':'.join(['+', *paths])]
    source_before = {str(p.relative_to(HW)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted((HW/'src').rglob('*.bsv'))}
    (build/'source-before.json').write_text(json.dumps(source_before, indent=2)+'\n')
    top = 'mkMatmulThreeBufferHierarchyProbe'
    commands = {
        'compile': [*common, '-u', '-show-schedule', '-g', top, str(HW/'test/SCU/Groups/MatmulThreeBufferHierarchyProbe.bsv')],
        'link': [*common, '-e', top, '-Xc++', '-O0', '-Xc++', '-fbracket-depth=4096', '-parallel-sim-link', '2', '-o', str(build/'probe')],
    }
    for name, command in commands.items():
        (build/f'{name}.command.txt').write_text(shlex.join(command)+'\n')
        with (build/f'{name}.log').open('w') as output:
            subprocess.run(command, cwd=ROOT, env=dict(os.environ, LC_ALL='C'), stdout=output, stderr=subprocess.STDOUT, check=True)
    sizes = {}
    for name in ['mkSynthBSV_PMU', 'mkReconfigurableMATMUL_2BUF_1BUF']:
        data = (build/f'{name}.cxx').read_bytes()
        sizes[name] = {'lines': data.count(b'\n'), 'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
    group_header = (build/'mkReconfigurableMATMUL_2BUF_1BUF.h').read_text()
    instances = [line.strip() for line in group_header.splitlines() if 'MOD_mkSynthBSV_PMU ' in line]
    if len(instances) != 3:
        raise RuntimeError(f'expected three independent PMU instances: {instances}')
    result = {'scalar_bits': 1, 'host_opt_level': 0, 'sizes': sizes, 'pmu_instances': instances,
              'note': 'One shared generated PMU implementation, three independent runtime instances. Idle code-generation probe only.',
              'source_sha256': {str(p.relative_to(HW)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted((HW/'src').rglob('*.bsv'))}}
    if result['source_sha256'] != source_before:
        raise RuntimeError('hardware sources changed during code-generation probe')
    (build/'sizes.json').write_text(json.dumps(result, indent=2)+'\n')
    print(json.dumps({'sizes': sizes, 'pmu_instances': instances}, indent=2))

if __name__ == '__main__':
    main()
