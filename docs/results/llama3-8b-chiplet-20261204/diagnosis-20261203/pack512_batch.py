from pathlib import Path
import json,os,subprocess,hashlib,fcntl,traceback
D=Path(__file__).parent;B=Path('/tmp/llama-r7-scaling-20261129');C=B/'whole-tile-placed-20261202';O=B/'whole-tile-ooc-20261202';r=C/'512';oc=O/'512';state={'pid':os.getpid(),'stage':'preparing'}
def save():
 p=D/'pack512-batch.json';q=p.with_suffix('.tmp');q.write_text(json.dumps(state,indent=2));q.replace(p)
with (D/'pack512-batch.lock').open('a') as f:
 fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (D/'pack512-batch.json').exists();save()
 try:
  assert json.loads((D/'lane-bound-regression.json').read_text())['status']=='passed'
  assert json.loads((oc/'nested-inversion-audit.json').read_text())['status']=='passed'
  a=r/'before-batched-repair-20261204';a.mkdir()
  keep={'step','schema','hop10',a.name,'case.json','packing.lock'}
  for p in list(r.iterdir()):
   if p.name in keep or p.suffix=='.py' or p.name.startswith(('attempt-','before-','failed-')):continue
   p.rename(a/p.name)
  # Reference only the immutable exported graph/configuration; this does not
  # assert a successful runtime or authorize simulation.
  ref={name:hashlib.sha256((oc/name).read_bytes()).hexdigest() for name in ['step/llama_parallel.pb','operators/OperatorConfigs.bsv','export/graph_parsed.dot']}
  (oc/'packing-reference.json').write_text(json.dumps(ref,indent=2))
  p=D/'placement-baseline-512/options.json';opts=json.loads(p.read_text());opts['HWSIM_PACK_REPLAY_SNAPSHOT']=str(D/'512-before-batched-repair.snapshot.json');p.write_text(json.dumps(opts,indent=2))
  state['stage']='packing';save()
  env=dict(os.environ,PYTHONPATH=str(C/'implementation'),LC_ALL='C',LANG='C')
  cmd=[str(D/'venv/bin/python'),str(C/'implementation/pack_llama_bundled_qkv.py'),str(r),'--baseline-placement',str(D/'placement-baseline-512'),'--schema',str(r/'schema/src'),'--compiler',str(D/'batch-compiler/pnr'),'--ooc-config',str(oc/'operators/OperatorConfigs.bsv'),'--ooc-parsed',str(oc/'export/graph_parsed.dot'),'--prepare-ahead',str(oc/'packing-reference.json')]
  with (r/'packing-controller.log').open('x') as log:subprocess.run(cmd,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
  state['stage']='packed';save()
 except BaseException:state.update(stage='failed',error=traceback.format_exc());save();raise
