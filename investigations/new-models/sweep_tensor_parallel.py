#!/usr/bin/env python3
"""Numerical validation, lowered dfsim heuristics and fixed-fabric capacity sweep."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
ROOT = Path(__file__).resolve().parents[2]

def command(cmd, log, env, timeout=240):
    with log.open('w') as f:
        try:
            p = subprocess.run(cmd, cwd=ROOT, env=env, stdout=f, stderr=subprocess.STDOUT, timeout=timeout)
            return p.returncode
        except subprocess.TimeoutExpired:
            return 'timeout'

def candidate(model, tp, base, staged=False, native_only=False):
    out = base/f'{model}-tp{tp}'; step = out/'step'; step.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, PYTHONPATH=str(ROOT/'artifacts/step-perf-softplus/python'),
               HWSIM_DESIGN=str(ROOT/'designs/monolithic-n4-4x4.json'),
               HWSIM_DF_SIM_TIMEOUT_SECS='120', HWSIM_PACK_ITERS='200000', HWSIM_ANNEAL_ITERS='10000')
    if model == 'mamba':
        cmd = [sys.executable, str(ROOT/'investigations/mamba-dit-semantics/mamba_layer.py'), '--schedule','scan','--length','16']
        stem = 'mamba_layer'
    else:
        cmd = [sys.executable, str(ROOT/'investigations/dflash-layer/validate.py'), '--schedule',('rolled-staged' if staged else 'rolled'),'--dtype','float32','--isl','64','--block-length','16']
        stem = 'layer'
    native = command([*cmd,'--tensor-parallel',str(tp),'--out',str(step)],out/'numerical.log',env)
    result = dict(model=model,tensor_parallel=tp,numerical_exit=native)
    (step/'config.json').write_text(json.dumps({'stem':stem})+'\n')
    if native == 0:
        numerical = json.loads((step/'results.json').read_text())
        result.update(numerical_passed=numerical['passed'],native_result=numerical['simulator_result'],
                      graph_sha256=numerical['graph_sha256'],gemm_lanes=numerical['tensor_parallel_gemms'])
        result['compute_timing'] = numerical['compute_timing']
    if native == 0 and not native_only:
        pnr = ROOT/'hwsim/target/release/pnr'
        common = [str(pnr),'--pb',str(step/(stem+'.pb'))]
        result['dfsim_exit'] = command([*common,'--dfsim-only','--out-dir',str(out/'dfsim')],out/'dfsim.log',env,130)
        result['dfsim_summary'] = [l.strip() for l in (out/'dfsim.log').read_text().splitlines() if re.search('Elapsed Cycles|elapsed cycles|total cycles|Finished|PASS|timeout',l,re.I)][-8:]
        result['placement_trials'] = []
        for seed in [2,1,3,4]:
            hw = out/f'pnr-seed{seed}'; env['HWSIM_PACK_SEED']=str(seed);env['HWSIM_PLACER_SEED']=str(seed*17+8)
            rc = command([*common,'--out-dir',str(hw)],out/f'pnr-seed{seed}.log',env,180)
            result['placement_trials'].append(dict(seed=seed,exit=rc,path=str(hw)))
            if rc == 0:
                result['selected_placement']=str(hw);break
    (out/'candidate.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({k:v for k,v in result.items() if k not in ['gemm_lanes','placement_trials']}),flush=True)
    return result

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--native-only',action='store_true');p.add_argument('--staged',action='store_true');p.add_argument('--models',nargs='+',default=['mamba','dflash'],choices=['mamba','dflash']);p.add_argument('--degrees',nargs='+',type=int,default=[1,2,4]);p.add_argument('--workers',type=int,default=2);p.add_argument('--out',type=Path,default=ROOT/'artifacts/hierarchical-models');a=p.parse_args();base=a.out.resolve();base.mkdir(parents=True,exist_ok=True)
    with ThreadPoolExecutor(max_workers=a.workers) as pool:
        futures=[pool.submit(candidate,m,t,base,a.staged,a.native_only) for m in a.models for t in a.degrees]
        results=[f.result() for f in futures]
    (base/'sweep.json').write_text(json.dumps(results,indent=2)+'\n')
if __name__ == '__main__': main()
