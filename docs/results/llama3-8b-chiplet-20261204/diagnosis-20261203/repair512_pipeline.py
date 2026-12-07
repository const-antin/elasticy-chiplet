from pathlib import Path
import json,os,subprocess,traceback,fcntl,hashlib,time
from concurrent.futures import ThreadPoolExecutor
D=Path(__file__).parent;B=Path('/tmp/llama-r7-scaling-20261129');C=B/'whole-tile-placed-20261202';O=B/'whole-tile-ooc-20261202';py=str(D/'venv/bin/python');state={'pid':os.getpid(),'stage':'preparing'}
def save():
 f=D/'repair512-pipeline.json';t=f.with_suffix('.tmp');t.write_text(json.dumps(state,indent=2));t.replace(f)
def run(args,log,env=None):
 with log.open('x') as f:return subprocess.run(list(map(str,args)),stdout=f,stderr=subprocess.STDOUT,env=env)
def identity():
 r=D/'512-new-identity';r.mkdir();opts=json.loads((D/'placement-baseline-512/options.json').read_text());opts.update(HWSIM_PACK_REPAIR_PASSES='0',HWSIM_PACK_ITERS='0',HWSIM_PACK_MERGE_NEIGHBORS='0',HWSIM_PACK_SNAPSHOT_OUT=str(r/'packing.json'),HWSIM_EXPORT_CHANNEL_PORTS=str(r/'ports.json'),HWSIM_IO_PREFETCH_REQUIRED_READERS=str(C/'512/placement/step/required-fifo-readers.json'))
 opts.pop('HWSIM_PACK_REPLAY_SNAPSHOT',None)
 env={k:v for k,v in os.environ.items() if not k.startswith('HWSIM_')};env.update(opts,PYTHON=py,LC_ALL='C',LANG='C')
 rc=run([D/'lane-compiler/pnr','--pb',C/'512/placement/step/llama_parallel.pb','--out-dir',r],r/'pnr.log',env).returncode
 assert (r/'packing.json').exists(),f'identity extraction failed rc={rc}'
 j=json.loads((r/'packing.json').read_text());assert j['score']['overflow']>0,'Expected capacity rejection; inspect other outcomes'
 subprocess.run([py,D/'migrate_nested_snapshot.py',D/'512-before-nested-repair.snapshot.json',r/'packing.json',D/'512-migrated.snapshot.json'],check=True)
def hardware_proof():
 deadline=time.monotonic()+1800
 while True:
  paths=[D/'lane-bound-buffered.log',D/'lane-bound-unbuffered.log']
  logs=[p.read_text() if p.exists() else '' for p in paths]
  assert not any('FAIL ' in log or 'Error:' in log for log in logs),'Hardware regression failed'
  if all('PASS ' in log for log in logs):
   proof={'status':'passed','physical_pmu_tiles':1024,'reserved_lane_tiles':256,'parent_tiles':1280,'logs':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}}
   (D/'lane-bound-regression.json').write_text(json.dumps(proof,indent=2));return
  assert time.monotonic()<deadline,'Hardware regression timeout; no delivery performed'
  time.sleep(10)
def export():
 subprocess.run([py,D/'export_lane.py'],check=True)
 hardware_proof()
 subprocess.run([py,D/'deliver_nested_ooc.py','512'],check=True)
with (D/'repair512-pipeline.lock').open('a') as f:
 fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (D/'repair512-pipeline.json').exists();save()
 try:
  state['stage']='export_and_identity';save()
  with ThreadPoolExecutor(max_workers=2) as pool:
   fs=[pool.submit(identity),pool.submit(export)]
   for job in fs:job.result()
  opts=D/'placement-baseline-512/options.json';j=json.loads(opts.read_text());j['HWSIM_PACK_REPLAY_SNAPSHOT']=str(D/'512-migrated.snapshot.json');opts.write_text(json.dumps(j,indent=2))
  state['stage']='packing_and_delivery';save();subprocess.run([py,D/'pack_lane.py','512'],check=True)
  state['stage']='delivered';save()
 except BaseException:state.update(stage='failed',error=traceback.format_exc());save();raise
