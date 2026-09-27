"""Run unchanged spill fixtures with the same NODE_LAYOUT/flags as the core benchmark."""
from pathlib import Path
import argparse,json,subprocess,os,re,hashlib
p=argparse.ArgumentParser();p.add_argument('variant',choices=['baseline','packed-noinline','combined-pure']);a=p.parse_args()
root=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/pmu-compile-experiments');base=Path('/tmp/pmu-worktree-profile');d=base/a.variant
core=json.loads((d/'command.json').read_text());common=core[2:-3];common=[x for x in common if x not in ['-u','-show-schedule','-show-stats']]
# The prepared core command begins with time -l then bsc. Keep its exact defines.
common[common.index('-p')+1]+=':'+str(root/'elasticy/test')
env=dict(os.environ,LC_ALL='C',CXX='/opt/homebrew/opt/llvm/bin/clang++')
results=[]
for stem,marker in [('MMUSpillEndpointTest','PASS embedded MMU three endpoint loan/return forwarding'),('MMUEmbeddedLargeSpillTest','PASS embedded 2304 tile spill payload/stop/End'),('PMUInputCompletionTest','PASS: accumulator consumed all input Ends before Shuffle reconfiguration'),('PMUAccumWindowTimingTest','PASS issuer timing')]:
 top='mk'+stem;fixture=root/'elasticy/test'/f'{stem}.bsv';testdir=d/stem;testdir.mkdir(exist_ok=True)
 cmds=[('compile',common+['-u','-g',top,str(fixture)]),('link',common+['-e',top,'-Xc++','-O0','-Xc++','-fbracket-depth=4096','-parallel-sim-link','1','-o',str(testdir/'test')]),('run',[str(testdir/'test')])]
 for name,cmd in cmds:
  (testdir/f'{name}-command.json').write_text(json.dumps(cmd,indent=2))
  with (testdir/f'{name}.log').open('w') as f:
   subprocess.run(cmd,cwd=d,env=env,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=3600)
 log=(testdir/'run.log').read_text()
 assert marker in log and 'FAIL' not in log and '(R0002)' not in log
 if stem.startswith('MMU'):
  assert 'ENDPOINT_CONFIG_APPLIED' in log
  assert 'Dequeuing from empty fifo' not in log.split('ENDPOINT_CONFIG_APPLIED',1)[1]
 if stem=='MMUEmbeddedLargeSpillTest':
  counters=re.findall(r'Off-chip tiles:\s+(\d+) written, (\d+) read',log)
  assert any(int(s)>0 and int(r)>0 for s,r in counters)
 header=(d/'cxx'/f'{top}.h').read_text();mmu=(d/'cxx/mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors.h').read_text()
 if stem.startswith('MMU'):assert 'MOD_mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors ' in header
 assert mmu.count('MOD_mkSynthBSV_PMU ')==3
 result={'test':stem,'passed':True,'fixture_sha256':hashlib.sha256(fixture.read_bytes()).hexdigest(),'runtime_log_sha256':hashlib.sha256(log.encode()).hexdigest()};results.append(result)
 (testdir/'result.json').write_text(json.dumps(result,indent=2));print(json.dumps(result),flush=True)
(d/'functional-result.json').write_text(json.dumps(results,indent=2))
