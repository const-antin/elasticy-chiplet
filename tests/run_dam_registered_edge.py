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
import importlib.util


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--bsc-contrib', type=Path, required=True)
    parser.add_argument('--target-dir', type=Path, default=Path('/tmp/hybrid-dam-runtime-target'))
    parser.add_argument('--pipeline-latency', type=int, default=16)
    parser.add_argument('--chiplets', type=int, choices=[2,3], default=2)
    parser.add_argument('--stall-data', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    dam = root/'elasticy/sim/dam'
    out = args.build_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    paths = {str(p.parent) for tree in (root/'elasticy/src', args.bsc_contrib.resolve()) for p in tree.rglob('*.bsv')}
    paths.update([str(dam/'node'), str(root/'tests/fixtures/vc_transport')])
    bsc = shutil.which('bsc') or 'bsc'
    common = ['+RTS', '-K256M', '-RTS', '-sim', '-cpp', '-aggressive-conditions',
              '-Xcpp', '-Wno-invalid-pp-token', '-show-schedule',
              '-D', 'HYBRID_VC', '-D', f'HYBRID_BOUNDARY_EXTRA_SLOTS={2*args.pipeline_latency}',
              *(['-D','EDGE_STALL_DATA'] if args.stall_data else []), '-D', 'SIM_SCALAR_BITS=4', '-D', 'CHIPLET_SYSTEM',
              '-D', 'CHIPLET_GRID_N=2', '-D', f'CHIPLET_GRID_X={args.chiplets}', '-D', 'CHIPLET_GRID_Y=1',
              '-D', f'EDGE_TARGET_X={5*(args.chiplets-1)}',
              '-bdir', str(out), '-simdir', str(out), '-info-dir', str(out),
              '-p', '+:'+':'.join(sorted(paths))]
    env = dict(os.environ, LC_ALL='C', CARGO_TARGET_DIR=str(args.target_dir),
               CXX=str(root/'elasticy/res/bsc_cxx_wrapper.sh'))

    def run(label, command, timeout=1200):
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
    spec = importlib.util.spec_from_file_location('build_node', dam/'build/build_node.py')
    builder = importlib.util.module_from_spec(spec); spec.loader.exec_module(builder)
    helper = out/'stackfix.so'
    run('stackfix', ['c++','-shared','-fPIC',str(dam/'node/native/stackfix.c'),'-o',str(helper)])
    model = dict(grid_n=2, protocol_version=builder.PROTOCOL,
                 boundary_pipeline_latency=args.pipeline_latency, **builder.descriptor(out,helper))
    (out/'model.json').write_text(json.dumps(model))
    (out/'instructions.hex').write_text('00000000\n')
    summaries=[]
    for latency in [1,2,4,8,16]:
        config = dict(grid_n=2, grid_x=args.chiplets, grid_y=1, model=str(out/'node'),
                      instructions=str(out/'instructions.hex'), data_dir=str(out), run_dir=str(out/f'run-lat{latency}'),
                      max_cycles=2048, epoch_cycles=16, quiet_cycles=64, credits=1, period=1,
                      fifo_latency_cycles=latency)
        path=out/f'config-lat{latency}.json';path.write_text(json.dumps(config))
        run(f'simulate-lat{latency}', [str(args.target_dir/'debug/elasticy-dam'), 'fabric', str(path)], timeout=120)
        data=(out/f'run-lat{latency}/chip_{args.chiplets-1}.log').read_text()
        records=[(int(n),int(c)) for n,c in re.findall(r'EDGE_DATA sequence=(\d+) cycle=(\d+)',data)]
        assert [n for n,_ in records]==list(range(256)), 'lost/reordered data'
        if args.stall_data:
            assert records[0][1]<80 and records[-1][1]>=120
            assert all(not 80<=t<120 for _,t in records),'ignored receiver stall'
            assert records[-1][1]-records[-65][1]==64,'restart rate below one/cycle'
        else:
            assert records[-1][1]-records[0][1]==255,'data rate below one/cycle'
        for c in range(3):
            values=[(int(n),int(t)) for n,t in re.findall(rf'EDGE_CONTROL class={c} sequence=(\d+) cycle=(\d+)',data)]
            assert [n for n,_ in values]==list(range(128)), 'lost/reordered control'
            if c==0: assert values[0][1]>=160,'ignored control backpressure'
            else: assert values[-1][1]-values[0][1]==127,'control rate below one/cycle'
        report=json.loads((out/f'run-lat{latency}/report.json').read_text())
        assert report['channel_depth']==latency and report['host_ticks_per_cycle']==2
        summaries.append(dict(latency=latency,first=records[0][1],last=records[-1][1],
                              stall=args.stall_data,chiplets=args.chiplets,ordered_tiles=len(records),passed=True))
    (out/'pipeline-results.json').write_text(json.dumps(summaries,indent=2)+'\n')
    print('PASS fully pipelined real Bluesim hop credits: latency 1/2/4/8/16, ordered data/control, drained completion')


if __name__ == '__main__':
    main()
