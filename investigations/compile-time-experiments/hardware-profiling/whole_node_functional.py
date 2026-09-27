"""Run unchanged spill fixtures with the same NODE_LAYOUT/flags as the core benchmark."""
from pathlib import Path
import argparse,json,subprocess,os,re,hashlib
p=argparse.ArgumentParser();p.add_argument('variant',choices=['baseline','combined']);p.add_argument('--verify-only',action='store_true');a=p.parse_args()
base=Path('/tmp/pmu-whole-node-profile');variant=base/a.variant;root=variant/'source';d=variant/'build'
assert (d/'model.json').exists(), 'Complete-node build must pass before regression gates'
paths=sorted({str(f.parent) for tree in [root/'elasticy/src',root/'elasticy/res',root/'elasticy/bsc-contrib/Libraries',d/'layout'] for f in tree.rglob('*.bsv')})
common=['/Users/konstantinhossfeld/bluespec_compiler/bin/bsc','+RTS','-K3G','-RTS','-sim','-bdir',str(d/'bsv'),'-simdir',str(d/'cxx'),'-info-dir',str(d/'bsv'),'-aggressive-conditions','-steps','20000000','-cpp','-Xcpp','-Wno-invalid-pp-token','-p',':'.join(['+',str(root/'elasticy/sim/dam/node'),str(root/'elasticy/test'),*paths])]
for define in ['SIM_SCALAR_BITS=1','DAM_CONFIG_BITS=8192','CHIPLET_SYSTEM','CHIPLET_GRID_N=1','CHIPLET_GRID_X=4','CHIPLET_GRID_Y=4','NODE_LAYOUT','OFFCHIP_EXTERNAL_POOL','HYBRID_VC','HYBRID_SYSTEM_SOURCE_SLOTS=320']:
 common+=['-D',define]
env=dict(os.environ,LC_ALL='C',CXX='/opt/homebrew/opt/llvm/bin/clang++')
results=[]
for stem,marker in [('MMUSpillEndpointTest','PASS embedded MMU three endpoint loan/return forwarding'),('MMUEmbeddedLargeSpillTest','PASS embedded 2304 tile spill payload/stop/End'),('PMUInputCompletionTest','PASS: accumulator consumed all input Ends before Shuffle reconfiguration'),('PMUAccumWindowTimingTest','PASS issuer timing')]:
 try:
  top='mk'+stem;fixture=root/'elasticy/test'/f'{stem}.bsv';testdir=d/stem;testdir.mkdir(exist_ok=True)
  cmds=[('compile',common+['-u','-g',top,str(fixture)]),('link',common+['-e',top,'-Xc++','-O0','-Xc++','-fbracket-depth=4096','-parallel-sim-link','1','-o',str(testdir/'test')]),('run',[str(testdir/'test')])]
  for name,cmd in ([] if a.verify_only else cmds):
   (testdir/f'{name}-command.json').write_text(json.dumps(cmd,indent=2))
   with (testdir/f'{name}.log').open('w') as f:
    subprocess.run(cmd,cwd=d,env=env,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=3600)
  log=(testdir/'run.log').read_text()
  assert marker in log and 'FAIL' not in log and '(R0002)' not in log
  if stem.startswith('MMU'):
   assert 'ENDPOINT_CONFIG_APPLIED' in log
   assert 'Dequeuing from empty fifo' not in log.split('ENDPOINT_CONFIG_APPLIED',1)[1]
  if stem=='MMUEmbeddedLargeSpillTest':
   counters=re.findall(r'OFFCHIP_TRANSACTIONS stores=(\d+) reads=(\d+)',log)
   if not counters: counters=re.findall(r'Off-chip tiles:\s+(\d+) written, (\d+) read',log)
   assert any(int(s)>0 and int(r)>0 for s,r in counters)
  header=(d/'cxx'/f'{top}.h').read_text();mmu=(d/'cxx/mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors.h').read_text()
  if stem.startswith('MMU'):assert 'MOD_mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors ' in header
  assert mmu.count('MOD_mkSynthBSV_PMU ')==3
  result={'test':stem,'passed':True,'fixture_sha256':hashlib.sha256(fixture.read_bytes()).hexdigest(),'runtime_log_sha256':hashlib.sha256(log.encode()).hexdigest()};results.append(result)
  (testdir/'result.json').write_text(json.dumps(result,indent=2));print(json.dumps(result),flush=True)
 except Exception as error:
  result={'test':stem,'passed':False,'error':repr(error)};results.append(result)
  (d/'functional-result.json').write_text(json.dumps(results,indent=2));print(json.dumps(result),flush=True)
(d/'functional-result.json').write_text(json.dumps(results,indent=2))

raise SystemExit(0 if all(r['passed'] for r in results) else 1)
