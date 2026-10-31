"""Continue qualified compact batch pilots; stop before any invalid measurement."""
import os,json,subprocess,time,threading,hashlib,queue
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
root=Path(__file__).resolve().parents[1];os.chdir(root)
old=Path('/home/hossfeld/codex-runs/chiplet-live-topk-20261014')
bsc=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin')
base=root/'example/out/direct_overlap_sweep_v7';base.mkdir(parents=True,exist_ok=False)
env=dict(os.environ,PYTHONPATH=':'.join(str(root/p) for p in ['validation/python','step_tl/src/proto','step_tl/src','step_tl','tests']),PATH=str(bsc)+':/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],BSC=str(bsc/'bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',PYO3_PYTHON='/usr/bin/python3',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C',OMP_NUM_THREADS='4',HWSIM_BOUNDARY_DEMAND_AWARE='1',DAM_PREBUILT_MODELS=str(old/'example/out/live_topk_validation/g8-model-selection.json'))
lock=threading.Lock();s=dict(state='waiting_for_demand_aware_build',points={f'b{b}_overlap{o}':dict(state='planned') for b in (2,4,8,16) for o in (1,)},steps={})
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
 return ['--out',root/f'example/out/direct_v5_b{b}_overlap{o}','--context','131072','--grid','8','--grid-n','4','--bounded-streaming','--neighbor-collectives','--reduction-topology','linear','--live-topk','--topk-simulation-override','--head-parallel','8','--pack-iters','320000','--owner-reservations','{"1":{"PMU":1,"MMU":1}}','--phase-owner-reservations','{}','--pnr',root/'validation/bin/pnr-live-capacity-v5']
def measure(b,o):
 name=f'b{b}_overlap{o}';update('points',name,state='running')
 result=base/name
 run(name+'-hardware',['python3','scripts/run_neighbor_decode_sweep.py','--point','g8_bw1-1_lat1','--source',root/f'example/out/direct_v5_b{b}_overlap{o}','--results',result,'--live-topk'])
 point=result/'g8_bw1-1_lat1'
 run(name+'-mbu',['python3','scripts/extract_full_run_mbu.py','--point',point])
 status=json.loads((point/'status.json').read_text());mbu=json.loads((point/'full-run-mbu.json').read_text())
 update('points',name,state='passed',execution_cycles=status['execution_cycles'],cycles_per_token=status['execution_cycles']/b,mbu=mbu)

def process_identity(pid):
 try:
  fields=Path(f'/proc/{pid}/stat').read_text().split(') ',1)[1].split()
  return None if fields[0]=='Z' else fields[19]
 except FileNotFoundError:return None

def verify_encoding(out):
 report=json.loads((out/'hwsim/encoder-comparison.json').read_text())
 image=(out/'hwsim/encoder/instructions.hex').read_bytes()
 assert hashlib.sha256(image).hexdigest()==report['sha256']
 assert int(image.splitlines()[0],16)==report['instructions']
 assert hashlib.sha256((out/'hwsim/graph/PackedConfigs.bsv').read_bytes()).hexdigest()==report['packed_source_sha256']
 assert (out/'step/instructions.hex.encoded').read_bytes()==image
 assert report['backend']=='BSC constant pack'
 return report

def await_adopted_encoder():
 adoption=json.loads((root/'validation/overlap-encoder-adoption-v7.json').read_text())
 pid=adoption['pid'];start=adoption['start_ticks'];name='b2_overlap1-encode'
 update('steps',name,state='running',pid=pid,adopted_from='direct_overlap_sweep_v6',log=adoption['log'])
 # The original wrapper stays alive until all encoder children finish.
 while process_identity(pid)==start:time.sleep(15)
 report=verify_encoding(root/'example/out/direct_v5_b2_overlap1')
 update('steps',name,state='passed',adopted=True,report=report)

ready=queue.Queue();errors=[]
def prepare_pending():
 try:
  for b in (4,8,16):
   name=f'b{b}_overlap1'
   try:
    update('points',name,state='preparing')
    extra=dict(GPT_OSS_BATCH_SIZE=str(b),GPT_OSS_OVERLAP_MERGE='1',HWSIM_PACK_VALIDATED_HINT=str(root/'validation/direct-b2-overlap-v1-repaired-packing.json'))
    # Serialize this frontend too; placement takes the same lock internally.
    run(name+'-compile',['flock',root/'validation/symbolica-work.lock','python3','scripts/reproduce_gpt_oss_c8.py','compile',*flags(b,1)],extra)
    run(name+'-place',['python3','scripts/reproduce_gpt_oss_c8.py','place',*flags(b,1)],extra)
    update('points',name,state='waiting_encoder');ready.put(b)
   except BaseException as e:
    errors.append((name,repr(e)));update('points',name,state='prepare_failed',error=repr(e))
 finally:ready.put(None)

try:
 save()
 assert 'DIRECT_MERGE_NUMERICS_PASS' in (root/'validation/direct-merge-numeric.log').read_text()
 out=root/'example/out/direct_v5_b2_overlap1'
 assert json.loads((out/'hwsim/native-link-audit.json').read_text())['all_cross_chiplet_neighbors']
 assert all(json.loads((out/'hwsim/spatial-attention-routes.json').read_text())['validation'].values())
 for b in (4,8,16):assert not (root/f'example/out/direct_v5_b{b}_overlap1').exists()
 s['state']='pipelined_preparation_encoding_and_hardware';save()
 prep=threading.Thread(target=prepare_pending,name='serialized-preparation');prep.start()
 with ThreadPoolExecutor(max_workers=2) as pool:
  pending=[]
  try:
   await_adopted_encoder();pending.append((2,pool.submit(measure,2,1)))
  except BaseException as e:
   errors.append(('b2_overlap1-encode',repr(e)));update('points','b2_overlap1',state='encode_failed',error=repr(e))
  while (b:=ready.get()) is not None:
   name=f'b{b}_overlap1'
   try:
    run(name+'-encode',['python3','scripts/reproduce_gpt_oss_c8.py','encode',*flags(b,1)],dict(GPT_OSS_BATCH_SIZE=str(b),GPT_OSS_OVERLAP_MERGE='1'))
    verify_encoding(root/f'example/out/direct_v5_b{b}_overlap1')
    pending.append((b,pool.submit(measure,b,1)))
   except BaseException as e:
    errors.append((name+'-encode',repr(e)));update('points',name,state='encode_failed',error=repr(e))
  prep.join()
  for b,future in pending:
   try:future.result()
   except BaseException as e:errors.append((f'b{b}_overlap1-hardware',repr(e)))
 s['state']='needs_attention' if errors else 'passed';s['errors']=errors;save()
except BaseException as e:
 s['state']='needs_attention';s['error']=repr(e);save();raise
