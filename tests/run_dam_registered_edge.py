#!/usr/bin/env python3
"""Run two actual Bluesim edge adapters through the production DAM runtime."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--bsc-contrib', type=Path, required=True)
    parser.add_argument('--target-dir', type=Path, default=Path('/tmp/hybrid-dam-runtime-target'))
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    dam = root/'elasticy/sim/dam'
    out = args.build_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    paths = {str(p.parent) for tree in (root/'elasticy/src', args.bsc_contrib) for p in tree.rglob('*.bsv')}
    paths.update([str(dam/'node'), str(root/'tests/fixtures/vc_transport')])
    bsc = shutil.which('bsc') or 'bsc'
    common = ['+RTS', '-K256M', '-RTS', '-sim', '-cpp', '-aggressive-conditions',
              '-Xcpp', '-Wno-invalid-pp-token', '-show-schedule',
              '-D', 'HYBRID_VC', '-D', 'SIM_SCALAR_BITS=4', '-D', 'CHIPLET_SYSTEM',
              '-D', 'CHIPLET_GRID_N=2', '-D', 'CHIPLET_GRID_X=2', '-D', 'CHIPLET_GRID_Y=1',
              '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
              '-p', '+:'+':'.join(sorted(paths))]
    env = dict(os.environ, LC_ALL='C', CARGO_TARGET_DIR=str(args.target_dir),
               CXX=str(root/'elasticy/res/bsc_cxx_wrapper.sh'))

    def run(label, command, timeout=300):
        begin = time.monotonic()
        with (out/f'{label}.log').open('w') as log:
            result = subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=timeout)
        text = (out/f'{label}.log').read_text()
        print(f'{label}: {time.monotonic()-begin:.1f}s', flush=True)
        if result.returncode or re.search(r'\b(?:FAIL|FATAL|TIMEOUT)\b', text):
            raise SystemExit(text[-12000:])

    run('compile', [bsc, *common, '-u', '-g', 'mkDamRegisteredEdgeHarness', str(dam/'tests/node/DamRegisteredEdgeHarness.bsv')])
    run('native', ['c++', '-std=c++17', '-O2', '-fPIC', '-c', str(dam/'node/native/node_bridge.cpp'), '-o', str(out/'bridge.o')])
    run('link', [bsc, *common, '-e', 'mkDamRegisteredEdgeHarness', '-o', str(out/'node'),
                 '-parallel-sim-link', '4', '-Xc++', '-O0', str(out/'bridge.o')])
    run('runtime-build', ['cargo', 'build', '--offline', '--locked', '--manifest-path', str(dam/'runtime/Cargo.toml')])
    model = dict(grid_n=2, width=5, height=6, lanes=110, data_words=43, config_words=256,
                 protocol_version=4, transport_mode=1, data_bits=1364, control_bits=472,
                 data_vcs=4, data_depth=2, control_depth=2, skid_slots=4, grid_x=2, grid_y=1)
    (out/'model.json').write_text(json.dumps(model))
    (out/'instructions.hex').write_text('00000000\n')
    config = dict(grid_n=2, grid_x=2, grid_y=1, model=str(out/'node'),
                  instructions=str(out/'instructions.hex'), data_dir=str(out), run_dir=str(out/'run'),
                  max_cycles=400, epoch_cycles=16, quiet_cycles=8, credits=1, period=1)
    (out/'config.json').write_text(json.dumps(config))
    run('simulate', [str(args.target_dir/'debug/elasticy-dam'), 'fabric', str(out/'config.json')], timeout=60)
    data = (out/'run/chip_1.log').read_text()
    records = [(int(n), int(c)) for n,c in re.findall(r'EDGE_DATA sequence=(\d+) cycle=(\d+)', data)]
    assert [n for n,_ in records] == list(range(128)), 'lost/reordered data'
    assert records[-1][1]-records[0][1] == 127, 'data rate below one per hardware cycle'
    for c in range(3):
        values = [(int(n),int(t)) for n,t in re.findall(rf'EDGE_CONTROL class={c} sequence=(\d+) cycle=(\d+)',data)]
        assert [n for n,_ in values] == list(range(32)), 'lost/reordered control'
        if c == 0:
            assert values[0][1] >= 60, 'ignored control backpressure'
        else:
            assert sum(t<60 for _,t in values) >= 20, 'independent control class blocked'
    report = json.loads((out/'run/report.json').read_text())
    assert report['channel_depth'] == 1 and report['host_ticks_per_cycle'] == 2
    print('PASS two real Bluesim workers: ordered128/span127, independent3x32 control, depth1 DAM channels, drained completion')


if __name__ == '__main__':
    main()
