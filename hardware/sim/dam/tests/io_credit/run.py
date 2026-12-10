#!/usr/bin/env python3
"""Compile real BSV reader/credit regression tests (no simulator sockets)."""
from pathlib import Path
import argparse,os,shutil,subprocess
HERE=Path(__file__).resolve().parent
HW=HERE.parents[3]
p=argparse.ArgumentParser();p.add_argument('--build-dir',type=Path,required=True);p.add_argument('--bsv-seed',type=Path);p.add_argument('--plusarg',action='append',default=[]);p.add_argument('--test',default='IOReadCreditPrefetch');args=p.parse_args()
out=args.build_dir.resolve();out.mkdir(parents=True,exist_ok=True);bsv=out/'bsv';bsv.mkdir(exist_ok=True)
if args.bsv_seed:shutil.copytree(args.bsv_seed,bsv,dirs_exist_ok=True)
paths=sorted({str(p.parent) for tree in ['src','res','bsc-contrib/Libraries'] for p in (HW/tree).rglob('*.bsv')})
common=[os.environ.get('BSC','bsc'),'+RTS','-K3G','-RTS','-sim','-cpp','-aggressive-conditions','-D','SIM_SCALAR_BITS=4','-D','DAM_CONFIG_BITS=8192','-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=2','-D','CHIPLET_GRID_X=2','-D','CHIPLET_GRID_Y=2','-bdir',str(bsv),'-simdir',str(out),'-info-dir',str(out),'-p',':'.join(['+',str(HERE),*paths])]
if args.test == 'IOReadPhase':
 common += [flag for name in ('DAM_PHASED_READS','DAM_PHASED_CONFIG','DAM_SPLIT_LOWER','RAMULATOR_IO','ADDRESS_STREAM_EXTERNAL_MEMORY') for flag in ('-D',name)]
for extra in [['-u','-g','mk'+args.test,str(HERE/(args.test+'.bsv'))],['-e','mk'+args.test,'-Xc++','-O0','-o',str(out/'probe')]]:
 subprocess.run(common+extra,cwd=out,env=dict(os.environ,LC_ALL='C'),check=True)
r=subprocess.run([str(out/'probe'),*['+'+v for v in args.plusarg]],cwd=out,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT);print(r.stdout,end='')
if r.returncode or 'FAIL' in r.stdout or 'PASS' not in r.stdout:raise SystemExit(1)
