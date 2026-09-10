#!/usr/bin/env python3
"""CPU-sample unchanged O2 workers with per-thread timers; validate overhead."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import sys
import tempfile
import subprocess


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--copy-experiment',action='store_true',help='Compare the isolated wide-copy override with the unchanged O2 model')
    parser.add_argument('--sample-copy', action='store_true', help='Profile one run with the wide-copy override')
    parser.add_argument('--single-lane', action='store_true', help='Profile the 1-bit single-lane model with copy caller attribution')
    parser.add_argument('--shared-meta', type=Path, help='Profile this shared-meta experiment with regenerated instructions')
    args=parser.parse_args()
    if args.copy_experiment and args.sample_copy: parser.error('choose only one experiment')
    root = Path.cwd()
    sys.path.insert(0, str(root / 'scripts'))
    import dam_backend
    model = root / 'results/clang-o2-n2-1teyjp4v/model'
    driver = root / 'dam-bluesim-prototype/target/release/dam-bluesim-demo'
    if args.single_lane:
        assert not args.copy_experiment and not args.sample_copy
        experiment = root / 'results/single-lane-n2-1l3xfyrm'
        model = experiment / 'model'
        driver = experiment / 'dam-bluesim-prototype/target/release/dam-bluesim-demo'
    if args.shared_meta:
        assert not args.copy_experiment and not args.sample_copy
        model=args.shared_meta.resolve()/'model'
        driver=args.shared_meta.resolve()/'dam-bluesim-prototype/target/release/dam-bluesim-demo'
        args.single_lane=True
    helper_offsets={}
    if args.single_lane:
        names={'_ZN8WideDataaSERKS_':('COPY',0x2a),'_ZN8WideDataC1ERKS_':('CTOR',0xf3),'_ZN8WideData15wop_extractWideEjjRS_':('EXTRACT',0x1da)}
        for line in subprocess.check_output(['nm','-S',str(model/'node.so')],text=True).splitlines():
            fields=line.split()
            if len(fields)==4 and fields[3] in names:
                name,size=names[fields[3]];assert int(fields[1],16)==size
                helper_offsets[name]=int(fields[0],16)
        assert len(helper_offsets)==3
    artifacts = [driver, *[model / p for p in dam_backend.artifact_names()]]
    if args.copy_experiment or args.sample_copy: artifacts.append(root/'worker_fast_wide.so')
    hashes = {str(p): digest(p) for p in artifacts}
    session = Path(tempfile.mkdtemp(prefix='worker-copy-' if args.copy_experiment else 'worker-cpu-', dir=root / 'results'))
    print(f'PROFILE {session}', flush=True)
    records = []
    for repetition in range(1 if args.sample_copy else (3 if args.copy_experiment else 2)):
        modes=([0,-1] if repetition%2==0 else [-1,0]) if args.copy_experiment else ([0,1000,7000] if repetition==0 else [7000,1000,0])
        if args.sample_copy: modes = [7000]
        for interval in modes:
            directory = session / f'{repetition+1}-{interval}us'
            data = directory / 'data'
            data.mkdir(parents=True)
            for p in (root / 'inputs-grid-n2').glob('*.hex'):
                if p.name != '23.hex':
                    shutil.copy2(p, data / p.name)
            if args.single_lane:
                shutil.copy2((args.shared_meta.resolve()/'encoder/instructions.hex') if args.shared_meta else (root/'results/scalar1-n2-pzrgahc9/encoder/instructions.hex'), data/'instructions.hex')
            cfg = dict(grid_x=8, grid_y=8, grid_n=2, model=str(model/'node'), instructions=str(data/'instructions.hex'),
                       data_dir=str(data), run_dir=str(directory), credits=1, period=1, bypass=False,
                       max_cycles=1000000, epoch_cycles=256, quiet_cycles=20)
            path = directory/'config.json'
            path.write_text(json.dumps(cfg))
            sampler_dir = directory/'cpu'
            sampler_dir.mkdir()
            command = ['taskset', '-c', '0-71']
            if interval == -1:
                command += ['env','LD_PRELOAD='+str(root/'worker_fast_wide.so')]
            elif interval > 0:
                command += ['env', 'LD_PRELOAD='+str(root/'worker_cpu_sampler.so')+(':'+str(root/'worker_fast_wide.so') if args.sample_copy else ''),
                            'WORKER_CPU_PROFILE_DIR='+str(sampler_dir), 'WORKER_CPU_PROFILE_US='+str(interval)]
            if args.single_lane and interval > 0:
                command += ['WORKER_CPU_'+k+'_OFFSET='+hex(v) for k,v in helper_offsets.items()]+['WORKER_CPU_HELPERS=1']
            command += [str(driver), 'fabric', str(path)]
            print(f'RUN rep={repetition+1} interval={interval}', flush=True)
            assert dam_backend.run_process(command, root, directory/'driver.log', 1800)==0, directory
            assert not dam_backend.merge_logs(directory, directory/'merged.log', 64), directory
            assert digest(data/'23.hex')==('4c8db3d0d3cae3bde7d4d8111e62e01fab522e91ffc7ceb14c7cde34a8db08f0' if args.single_lane else 'c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96')
            report = json.loads((directory/'report.json').read_text())
            assert report['grid']==[8,8] and report['grid_n']==2
            assert 0 < report['global_done_cycle'] < report['simulated_cycles']
            if not args.shared_meta: assert report['simulated_cycles']==1024 and report['global_done_cycle']==872 and report['boundary_transfers']==42
            assert report['observed_quiet_cycles']>=20
            assert len(report['nodes'])==64 and len({n['pid'] for n in report['nodes']})==64
            assert all(n['location_acknowledged'] and n['configs_written']==23 and n['simulated_cycles']==report['simulated_cycles'] for n in report['nodes'])
            nodes = []
            for i in range(64):
                log = (directory/f'chip_{i}.log').read_text()
                cpu, = re.findall(r'DAM_NODE_TIMING cpu_ns=(\d+)', log)
                pid = report['nodes'][next(j for j,n in enumerate(report['nodes']) if n['index']==i)]['pid']
                node = dict(index=i, pid=pid, cpu_seconds=int(cpu)/1e9)
                if interval > 0:
                    assert 'overflow=0' in log
                    raw = (sampler_dir/f'{pid}.samples').read_bytes()
                    magic, rate, count, timers = struct.unpack_from('<IIII',raw)
                    assert magic==0x43505531 and rate==interval and count>100 and timers>=2
                    assert len(raw)==16+count*16
                    node.update(samples=count, timers=timers)
                nodes.append(node)
            records.append(dict(repetition=repetition+1, interval_us=interval, mode='fast_copy_sampled' if args.sample_copy else ('fast_copy' if interval==-1 else ('cpu_sampled' if interval>0 else 'baseline')), wall_seconds=report['wall_seconds'],
                                run_dir=str(directory), nodes=nodes))
            (session/'samples.json').write_text(json.dumps(records,indent=2))
            print(f'PASS {report["wall_seconds"]:.3f}s',flush=True)
    assert hashes=={str(p):digest(p) for p in artifacts}
    (session/'summary.json').write_text(json.dumps(dict(validation='PASS', artifact_sha256=hashes, runs=records),indent=2))
    print(f'SUMMARY {session / "summary.json"}',flush=True)


if __name__=='__main__':
    main()
