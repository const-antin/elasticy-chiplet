from pathlib import Path
import importlib.util,os,json,shutil,fcntl,traceback,sys
D=Path(__file__).resolve().parent;S=Path('/tmp/llama-r7-scaling-20261129/whole-tile-series-20261202');spec=importlib.util.spec_from_file_location('pipeline',S/'pipeline.py');p=importlib.util.module_from_spec(spec);spec.loader.exec_module(p)
n=int(sys.argv[1]);r=p.C/str(n);oc=p.O/str(n);original_run=p.run;original_deliver=p.deliver;original_copy=shutil.copy2
state={'pid':os.getpid(),'n':n,'stage':'preparing'}
def save():p.save(D/f'migrated-packing-{n}.json',state)
def run(cmd,log,env=None):
 if log.name in ['export.log','prepare.log']:
  assert p.read(oc/'prepared.json')['status']=='delivered';assert p.read(oc/'nested-inversion-audit.json')['status']=='passed';return
 if log.name=='packing-controller.log':
  cmd=list(cmd);cmd[cmd.index('--baseline-placement')+1]=D/f'placement-baseline-{n}'
 if env is not None:env=dict(env,LC_ALL='C',LANG='C')
 return original_run(cmd,log,env)
def copy(src,dst,*args,**kwargs):
 src=Path(src)
 if src.parent==p.B/'spatial-v3'/str(n)/'placement':src=D/'placement-helpers'/src.name
 return original_copy(src,dst,*args,**kwargs)
def deliver(entries,dest,archive,ready):
 if ready=='input-ready.json':
  m=p.read(oc/'input-manifest.json');assert all(p.sha(f)==m[name] for name,f in entries.items());return
 assert p.read(D/'nested-partition-regression.json')['status']=='passed'
 p.remote(f'''from pathlib import Path
import shutil,json
r=Path({dest!r});a=r/'before-nested-inversion-20261203';a.mkdir(exist_ok=False)
if (r/'program-manifest.json').exists():
 for name in json.loads((r/'program-manifest.json').read_text()):
  f=r/name
  if f.exists():q=a/name;q.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(f,q)
for name in ['program-ready-bundled.json','program-manifest.json','preparation-failure.json']:
 f=r/name
 if f.exists():f.rename(a/name)
''')
 return original_deliver(entries,dest,archive,ready)
with (D/f'migrated-packing-{n}.lock').open('a') as lock:
 fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (D/f'migrated-packing-{n}.json').exists();save()
 try:
  p.PP=p.OP=str(D/'venv/bin/python');p.S=D/'parser-compiler'
  assert p.read(p.S/'partition-regression.json')['status']=='passed'
  archive=r/'failed-fresh-nested-seed-20261204';archive.mkdir()
  # Preserve prior compiler products, contracts and logs; keep case inputs/hardware layout.
  keep={'step','schema','hop10',archive.name,'case.json','packing.lock'}
  for f in list(r.iterdir()):
   if f.name in keep or f.suffix=='.py' or f.name.startswith(('attempt-','before-','failed-')):continue
   f.rename(archive/f.name)
  p.run=run;p.deliver=deliver;shutil.copy2=copy;state['stage']='packing_and_delivery';save();p.one(n);state['stage']='delivered';save()
 except BaseException:
  state.update(stage='failed',error=traceback.format_exc());save();raise
