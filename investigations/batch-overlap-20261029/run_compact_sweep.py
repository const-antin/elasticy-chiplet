"""Continue qualified compact batch pilots; stop before any invalid measurement."""
import os,json,subprocess,time,threading
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
root=Path(__file__).resolve().parents[1];os.chdir(root)
old=Path('/home/hossfeld/codex-runs/chiplet-live-topk-20261014')
bsc=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin')
base=root/'example/out/compact_batch_sweep';base.mkdir(parents=True,exist_ok=False)
env=dict(os.environ,PYTHONPATH=':'.join(str(root/p) for p in ['validation/python','step_tl/src/proto','step_tl/src','step_tl','tests']),PATH=str(bsc)+':/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],BSC=str(bsc/'bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',PYO3_PYTHON='/usr/bin/python3',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C',OMP_NUM_THREADS='4',DAM_PREBUILT_MODELS=str(old/'example/out/live_topk_sweep/g8-model-selection.json'))
lock=threading.Lock();s=dict(state='waiting_for_placement_pilots',points={f'b{b}_overlap{o}':dict(state='planned') for b in (2,4,8,16) for o in (0,1)},steps={})
def save():
 t=base/'queue.tmp';t.write_text(json.dumps(s,indent=2));t.replace(base/'queue.json')
def update(section,key,**kw):
 with lock:s[section].setdefault(key,{}).update(kw);save()
def run(name,cmd,extra=None):
 update('steps',name,state='running',command=list(map(str,cmd)))
 with (base/f'{name}.log').open('w') as log:
  p=subprocess.Popen(list(map(str,cmd)),env=dict(env,**(extra or {})),stdout=log,stderr=subprocess.STDOUT)
  update('steps',name,pid=p.pid);rc=p.wait()
 update('steps',name,state='passed' if rc==0 else 'failed',returncode=rc)
 if rc:raise RuntimeError(name+' failed')
def flags(b,o):
 return ['--out',root/f'example/out/compact_b{b}_overlap{o}','--context','131072','--grid','8','--grid-n','4','--bounded-streaming','--neighbor-collectives','--reduction-topology','linear','--live-topk','--topk-simulation-override','--head-parallel','8','--pack-iters','160000','--owner-reservations','{"1":{"PMU":3,"IO":2,"MMU":2}}','--phase-owner-reservations','{}','--pnr',old/'hwsim/target/release/pnr']
def measure(b,o):
 name=f'b{b}_overlap{o}';update('points',name,state='running')
 result=base/name
 run(name+'-hardware',['python3','scripts/run_neighbor_decode_sweep.py','--point','g8_bw1-1_lat1','--source',root/f'example/out/compact_b{b}_overlap{o}','--results',result,'--live-topk'])
 point=result/'g8_bw1-1_lat1'
 run(name+'-mbu',['python3','scripts/extract_full_run_mbu.py','--point',point])
 status=json.loads((point/'status.json').read_text());mbu=json.loads((point/'full-run-mbu.json').read_text())
 update('points',name,state='passed',execution_cycles=status['execution_cycles'],cycles_per_token=status['execution_cycles']/b,mbu=mbu)
try:
 save()
 while True:
  q=json.loads((root/'validation/compact-campaign.json').read_text())
  if q.get('state')=='placement_pilots_passed':break
  if q.get('state')=='needs_attention':raise RuntimeError('placement pilot failed: '+str(q.get('error')))
  # Do not silently wait for a launcher that no longer exists.
  try:os.kill(2962163,0)
  except ProcessLookupError:raise RuntimeError('placement pilot launcher exited before qualification')
  time.sleep(15)
 # Verify the final early-partial drain revision at every requested batch size.
 # Keep Symbolica numerical/placement processes serial.
 for b in (2,4,8,16):
  run(f'b{b}-streaming-partials-numeric',['python3','scripts/check_compact.py','--batch',b,'--overlap','--numeric','--out',base/f'b{b}-numeric'])
 with ThreadPoolExecutor(max_workers=2) as pool:
  pending=[]
  for b in (2,4,8,16):
   for o in (0,1):
    name=f'b{b}_overlap{o}';update('points',name,state='preparing')
    for stage in (('encode',) if b==2 else ('compile','place','encode')):
     run(name+'-'+stage,['python3','scripts/reproduce_gpt_oss_c8.py',stage,*flags(b,o)],dict(GPT_OSS_BATCH_SIZE=str(b),GPT_OSS_OVERLAP_MERGE=str(o)))
    pending.append(pool.submit(measure,b,o))
  for f in pending:f.result()
 s['state']='passed';save()
except BaseException as e:
 s['state']='needs_attention';s['error']=repr(e);save();raise
