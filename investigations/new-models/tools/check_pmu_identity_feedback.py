#!/usr/bin/env python3
"""Run four identity-loop A/B fixtures against an isolated copy of a cached PMU core."""
import argparse, hashlib, json, os, shlex, subprocess
from pathlib import Path

root=Path(__file__).resolve().parents[3]
parser=argparse.ArgumentParser()
parser.add_argument('--cache',type=Path,required=True,help='profile directory containing source/, build/, build.log')
parser.add_argument('--output',type=Path,required=True)
parser.add_argument('--reconvergence',action='store_true',help='compare a bounded direct branch with a full-stream identity buffer')
parser.add_argument('--absorption',action='store_true',help='probe eight/nine chunks with output blocked until complete input admission')
parser.add_argument('--pooled',action='store_true',help='exercise size_hint4 pool eligibility')
a=parser.parse_args();a.cache=a.cache.resolve();a.output=a.output.resolve()
sha=lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
# These define the arithmetic/storage/adapter semantics under test. Keep the
# complete cache snapshot manifest alongside the output for all dependencies.
essential=['SMU/BSV_PMU.bsv','SMU/SynthBSV_PMU.bsv','SCU/elements/ReconfigurableMemoryUnit.bsv','Parameters.bsv','SMU/PMUTypes.bsv']
for name in essential:
 assert sha(root/'elasticy/src'/name)==sha(a.cache/'source/elasticy/src'/name),f'cache mismatch: {name}'
a.output.mkdir(parents=True,exist_ok=True)
for d in ['bsv','cxx']:
 assert not (a.output/d).exists(), 'use a fresh output directory'
 subprocess.run(['/bin/cp','-cR',str(a.cache/'build'/d),str(a.output/d)],check=True)
line=next(x for x in (a.cache/'build.log').read_text().splitlines() if x.startswith('bsc -v '))
cmd=shlex.split(line);cmd=cmd[:cmd.index('-u')]
cmd=[x for x in cmd if x not in ['-v','-show-stats','-show-schedule']]
cmd+=['-aggressive-conditions']
for flag,d in [('-bdir','bsv'),('-simdir','cxx'),('-info-dir','bsv')]:cmd[cmd.index(flag)+1]=str(a.output/d)
fixture=root/'elasticy/test'/('PMUReconvergentBranchTest.bsv' if a.reconvergence else 'PMUWholeStreamAbsorptionTest.bsv' if a.absorption else 'PMUIdentityFeedbackTest.bsv')
manifest={'cache':str(a.cache),'cache_snapshot_sha256':sha(a.cache/'snapshot.json'),'fixture_sha256':sha(fixture),
 'sources':{name:sha(root/'elasticy/src'/name) for name in essential},'results':[]}
env=dict(os.environ,LC_ALL='C')
tops=['mkPMUReconvergenceUnbufferedTest','mkPMUReconvergenceBufferedTest'] if a.reconvergence else ['mkPMUAbsorbEightOnceTest','mkPMUAbsorbEightFourTest','mkPMUAbsorbNineOnceTest','mkPMUAbsorbNineFourTest'] if a.absorption else ['mkPMUIdentityInternalTest','mkPMUIdentityExternalTest','mkPMUIdentityAccumInternalTest','mkPMUIdentityAccumExternalTest']
marker='reconvergence' if a.reconvergence else 'PASS: whole-stream absorption' if a.absorption else 'PASS: identity feedback'
for top in tops:
 if a.pooled:top=top.replace('Identity','IdentityPool')
 print('BUILD',top,flush=True)
 compile_cmd=cmd+['-u','-g',top,str(fixture)]
 link_cmd=cmd+['-e',top,'-Xc++','-O0','-Xc++','-fbracket-depth=4096','-parallel-sim-link','2','-o',str(a.output/top)]
 for suffix,command in [('compile',compile_cmd),('link',link_cmd)]:
  (a.output/f'{top}-{suffix}.command').write_text(shlex.join(command)+'\n')
  with (a.output/f'{top}-{suffix}.log').open('w') as out:subprocess.run(command,env=env,stdout=out,stderr=subprocess.STDOUT,check=True,timeout=600)
 r=subprocess.run([str(a.output/top)],env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=60)
 (a.output/f'{top}.log').write_text(r.stdout)
 assert r.returncode==0 and marker in r.stdout and not any(x in r.stdout for x in ['FAIL:','Error:','Conflict-free rules']),r.stdout
 print(r.stdout,flush=True);manifest['results'].append({'top':top,'result':'PASS'})
 (a.output/'validation.json').write_text(json.dumps(manifest,indent=2)+'\n')
