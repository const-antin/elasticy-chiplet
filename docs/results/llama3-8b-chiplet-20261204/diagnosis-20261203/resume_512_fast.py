from pathlib import Path
import importlib.util,os,json,shutil,fcntl,traceback
S=Path('/tmp/llama-r7-scaling-20261129/whole-tile-series-20261202');D=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('pipeline',S/'pipeline.py');p=importlib.util.module_from_spec(spec);spec.loader.exec_module(p)
r=p.C/'512';oc=p.O/'512';original_run=p.run;original_deliver=p.deliver
state={'pid':os.getpid(),'stage':'preparing','change':'Resume saved packing incumbent with overflow-bounded legal repair; unchanged graph and hardware capacity'}
def save():p.save(D/'512-fast-state.json',state)
def run(cmd,log,env=None):
 if log.name in ['export.log','prepare.log']:
  assert p.read(oc/'prepared.json')['graph_sha256']==p.sha(oc/'step/llama_parallel.pb');return
 if log.name=='packing-controller.log':
  cmd=list(cmd);cmd[cmd.index('--baseline-placement')+1]=D/'512-options'
 return original_run(cmd,log,env)
def deliver(entries,dest,archive,ready):
 if ready=='input-ready.json':
  m=p.read(oc/'input-manifest.json');assert all(p.sha(f)==m[name] for name,f in entries.items());return
 # Clear only the archived packing failure after successful local gates.
 p.remote("from pathlib import Path;r=Path("+repr(dest)+");f=r/'preparation-failure.json';f.rename(r/'preparation-failure-before-scan-index.json') if f.exists() else None")
 return original_deliver(entries,dest,archive,ready)
with (D/'512-fast.lock').open('a') as lock:
 fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (D/'512-fast-state.json').exists();save()
 try:
  assert p.read(r/'pipeline-state.json')['stage']=='failed'
  p.PP='/tmp/llama-bundled-venv/bin/python'
  p.S=D/'512-fast-compiler'
  archive=r/'attempt-before-scan-index';archive.mkdir()
  for name in ['placement','lowered-input_norm','lowered-residual_norm','lowered-final_residual','packing-input.json','packing-controller.log']:
   f=r/name
   if f.exists():f.rename(archive/name)
  log=r/'packing-controller.log'
  if log.exists():log.rename(r/'packing-controller.before-python-repair.log')
  base=D/'512-options'
  code=(base/'run.py').read_text().replace('/tmp/gptoss-phase-kernels-venv/bin/python',p.PP)
  (base/'run.py').write_text(code)
  p.run=run;p.deliver=deliver;state['stage']='packing_and_delivery';save();p.one(512);state['stage']='delivered';save()
 except BaseException:
  state.update(stage='failed',error=traceback.format_exc());save();raise
