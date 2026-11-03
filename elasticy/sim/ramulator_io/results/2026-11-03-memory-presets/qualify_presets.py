#!/usr/bin/env python3
"""Qualify each preset for the normal IO layer runner; reuse verified BSV binaries."""
import argparse, concurrent.futures, json, os, shutil, subprocess, sys
from pathlib import Path
from contract import require_pass
p=argparse.ArgumentParser();p.add_argument('--ramulator',type=Path,required=True);p.add_argument('--seed',type=Path,required=True,help='passing run_tests.py output with all BSV build caches');p.add_argument('--out',type=Path,required=True);p.add_argument('--jobs',type=int,default=3);p.add_argument('--resume',action='store_true');a=p.parse_args()
here=Path(__file__).resolve().parent;out=a.out.resolve();out.mkdir(parents=True,exist_ok=True);seed=a.seed.resolve()
require_pass(seed/'gate.json',here.parents[1],seed/'hbm3.json',1000000)
# Snapshots of verified build caches are independent; no concurrent directory mutation.
names=('hbm1','hbm2','hbm3','hbm4','ddr3','ddr4','ddr5','gddr6','gddr7','lpddr5','lpddr6')
for name in names:
 d=out/name
 if d.exists():
  if not a.resume:raise ValueError(f'output already exists: {d}')
 else:
  shutil.copytree(seed,d)
  (d/'gate.json').unlink()
def qualify(name):
 d=out/name
 if a.resume and (d/'gate.json').exists():
  report=require_pass(d/'gate.json',here.parents[1],d/'hbm3.json',1000000,a.ramulator)
  print('REUSED',name,flush=True)
  return name,dict(gate=str(d/'gate.json'),ratios={r['readers']:r['ratio'] for r in report['throughput']})
 with (d/'qualification.log').open('w') as f:
  cp=subprocess.run([sys.executable,'-B',str(here/'run_tests.py'),'--ramulator',str(a.ramulator.resolve()),'--out',str(d),'--preset',name,'--reuse-bsv'],stdout=f,stderr=subprocess.STDOUT)
 if cp.returncode:raise RuntimeError(f'{name}: qualification failed; see {d}/qualification.log')
 report=require_pass(d/'gate.json',here.parents[1],d/'hbm3.json',1000000)
 print('QUALIFIED',name,flush=True)
 return name,dict(gate=str(d/'gate.json'),ratios={r['readers']:r['ratio'] for r in report['throughput']})
with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:results=dict(pool.map(qualify,names))
(out/'results.json').write_text(json.dumps(results,indent=2)+'\n')
