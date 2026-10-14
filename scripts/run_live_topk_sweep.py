#!/usr/bin/env python3
"""Place fresh live-TopK workloads and run the full neighbor sweep on one host.

Prerequisites: compiled per-grid workloads, passing TopK hardware gate, and
fresh three-worker pipeline normal/stall gates. Commands and exit status are
saved per stage. Failed stages stop publication; existing results are preserved.
"""
import argparse
import fcntl
import time
from concurrent.futures import ThreadPoolExecutor
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import threading

ROOT=Path(__file__).resolve().parents[1]


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--validation-root',type=Path,required=True)
    p.add_argument('--topk-log',type=Path,required=True)
    p.add_argument('--source-prefix',default='example/out/live_topk_128k_g')
    p.add_argument('--jobs',type=int,default=12)
    p.add_argument('--chiplet-budget',type=int,default=144)
    p.add_argument('--external-preparation-pid',type=int,help='Existing 8x8 preparation owner; wait for its placement and encoding instead of duplicating it')
    a=p.parse_args()
    out=a.output.resolve();out.parent.mkdir(parents=True,exist_ok=True)
    owner_lock=(out.parent/f'.{out.name}.lock').open('a')
    try:fcntl.flock(owner_lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    except BlockingIOError:
        print(f'Sweep already managed by a live launcher: {out}',flush=True);return
    out.mkdir(parents=True,exist_ok=False)
    state={};lock=threading.Lock();capacity=threading.Condition();available=a.chiplet_budget
    assert available>=64
    env=dict(os.environ,DAM_LOCAL_MEMORY_READ_TILES='1',DAM_BUILD_JOBS=str(a.jobs),PYTHONDONTWRITEBYTECODE='1')
    env.pop('DAM_PREBUILT_MODELS',None)
    os.environ.update(env)
    def save(name,**values):
        with lock:
            state.setdefault(name,{}).update(values)
            temporary=out/'queue.tmp';temporary.write_text(json.dumps(state,indent=2)+'\n');temporary.replace(out/'queue.json')
    def run(name,cmd,extra=None):
        save(name,state='running',command=list(map(str,cmd)))
        with (out/f'{name}.log').open('w') as log:
            proc=subprocess.Popen(list(map(str,cmd)),cwd=ROOT,env=dict(env,**(extra or {})),stdout=log,stderr=subprocess.STDOUT)
            save(name,pid=proc.pid);rc=proc.wait()
        save(name,state='passed' if rc==0 else 'failed',returncode=rc)
        if rc:raise RuntimeError(f'{name} failed: see {out/name}.log')
    # Never launch timings using an unqualified selector or credit pipeline.
    assert 'TOPK_HARDWARE_VALIDATION_PASS' in a.topk_log.read_text()
    for mode in ('normal','stall'):
        rows=json.loads((a.validation_root/mode/'pipeline-results.json').read_text())
        assert len(rows)==5 and {r['latency'] for r in rows}=={1,2,4,8,16}
        assert all(r['passed'] and r['chiplets']==3 and r['stall']==(mode=='stall') for r in rows)
    files=set((ROOT/'elasticy/src').rglob('*.bsv'))
    files.update((ROOT/'elasticy/sim/dam').rglob('*.rs'))
    files.update((ROOT/'elasticy/sim/dam/build').glob('*.py'))
    # Ignore generated Rust sources under build artifacts.
    files={f for f in files if 'target' not in f.parts and 'artifacts' not in f.parts}
    files.update(ROOT/f for f in ['elasticy/sim/dam/backend.py','tests/run_dam_registered_edge.py'])
    hashes={str(f.relative_to(ROOT)):hashlib.sha256(f.read_bytes()).hexdigest() for f in sorted(files)}
    (a.validation_root/'validation.json').write_text(json.dumps({'source_sha256':hashes,'topk_gate':str(a.topk_log)},indent=2)+'\n')
    def source(g):return ROOT/f'{a.source_prefix}{g}'
    def prepare(g):
        src=source(g)
        if g==8 and a.external_preparation_pid:
            markers=[src/'hwsim'/n for n in ('native-link-audit.json','encoder-comparison.json')]
            while not all(m.exists() for m in markers):
                save('g8-external-preparation',state='waiting',pid=a.external_preparation_pid)
                try:os.kill(a.external_preparation_pid,0)
                except ProcessLookupError:raise RuntimeError('External 8x8 preparation exited without its required audits')
                time.sleep(15)
        repro=json.loads((src/'hwsim/reproduction-config.json').read_text())
        assert repro['environment']['GPT_OSS_LIVE_TOPK']=='1'
        flags=['--out',src,'--context','131072','--grid',g,'--grid-n',4,'--bounded-streaming',
               '--neighbor-collectives','--reduction-topology','linear',
               '--live-topk','--topk-simulation-override',
               '--head-parallel',repro['environment']['GPT_OSS_HEAD_PARALLEL'],
               '--pack-iters',repro['pack_iters'],
               '--owner-reservations',repro['environment']['HWSIM_PACK_OWNER_RESERVATIONS'],
               '--phase-owner-reservations',repro['environment']['HWSIM_PACK_PHASE_OWNER_RESERVATIONS']]
        if repro['environment'].get('GPT_OSS_BATCH_LOCAL_PROJECTIONS')=='1':
            flags.append('--batch-local-projections')
        for stage,marker in [('place','native-link-audit.json'),('encode','encoder-comparison.json')]:
            if not (src/'hwsim'/marker).exists():
                run(f'g{g}-{stage}',[sys.executable,'scripts/reproduce_gpt_oss_c8.py',stage,*flags])
            else:save(f'g{g}-{stage}',state='reused',marker=str(src/'hwsim'/marker))
        run(f'g{g}-model',[sys.executable,__file__,'--build-model',g,out/f'g{g}-model-selection.json'])
    # Build the shared driver once before concurrent simulations (including on NFS).
    run('runtime-driver',[sys.executable,__file__,'--build-driver'])
    def budgeted(cost,fn):
        nonlocal available
        with capacity:
            capacity.wait_for(lambda:available>=cost);available-=cost
        try:return fn()
        finally:
            with capacity:available+=cost;capacity.notify_all()
    def point(g,c,period):
        name=f'g{g}_bw{c}-{period}_lat1'
        selection=out/f'g{g}-model-selection.json'
        run(name,[sys.executable,'scripts/run_neighbor_decode_sweep.py','--point',name,'--source',source(g),
                  '--results',out/'bandwidth','--live-topk'],{'DAM_PREBUILT_MODELS':str(selection)})
        run(name+'-mbu',[sys.executable,'scripts/extract_full_run_mbu.py','--point',out/'bandwidth'/name])
    def latency():
        run('latency',[sys.executable,'scripts/run_pipelined_latency_sweep.py','--results',out/'latency',
            '--validation-root',a.validation_root,'--source',source(8),'--live-topk','--jobs',a.jobs,
            '--seed-selection',out/'g8-model-selection.json'])
        for lat in (1,2,4,8,16):
            run(f'lat{lat}-mbu',[sys.executable,'scripts/extract_full_run_mbu.py','--point',out/'latency'/f'g8_bw1-1_lat{lat}'])
    with ThreadPoolExecutor(max_workers=13) as pool:
        futures=[]
        # Serialize placement, but submit each grid's simulations as soon as it
        # is ready. Other grids' preparation must not hold ready work idle.
        for g in (2,4,8):
            prepare(g)
            for c,period in [(1,1),(1,2),(1,4),(16,125)]:
                futures.append(pool.submit(budgeted,g*g,lambda g=g,c=c,period=period:point(g,c,period)))
        futures.append(pool.submit(budgeted,64,latency))
        for f in futures:f.result()
    run('collect',[sys.executable,'scripts/collect_pipelined_neighbor_sweep.py','--bandwidth-root',out/'bandwidth',
        '--latency-root',out/'latency','--output',out/'summary','--single-host','--live-topk','--require-complete'])
    run('plot',[sys.executable,'scripts/plot_neighbor_rooflines.py','--summary',out/'summary/summary.json','--output',out/'summary'])
    save('overall',state='passed',points=17)


def build_model(grid,dest):
    spec=importlib.util.spec_from_file_location('live_backend',ROOT/'elasticy/sim/dam/backend.py')
    backend=importlib.util.module_from_spec(spec);spec.loader.exec_module(backend)
    design,path=backend.resolve_design({'chiplet':True,'grid_x':grid,'grid_y':grid,'grid_n':4})
    models={}
    for key in design.node_classes():
        models[key]=str(backend.ensure_model(ROOT/'elasticy',4,2,1,'ordinary',transport_mode='hybrid',
            grid_x=grid,grid_y=grid,design_path=path,node_class=key,cache_memory=False))
    Path(dest).write_text(json.dumps({'design_fingerprint':design.fingerprint(),'models':models},indent=2)+'\n')


if __name__=='__main__':
    if len(sys.argv)>1 and sys.argv[1]=='--build-driver':
        spec=importlib.util.spec_from_file_location('live_backend',ROOT/'elasticy/sim/dam/backend.py')
        backend=importlib.util.module_from_spec(spec);spec.loader.exec_module(backend)
        print(backend.ensure_driver(ROOT/'elasticy'))
    elif len(sys.argv)>1 and sys.argv[1]=='--build-model':build_model(int(sys.argv[2]),sys.argv[3])
    else:main()
