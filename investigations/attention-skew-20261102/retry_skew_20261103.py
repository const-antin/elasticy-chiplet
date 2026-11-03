import os,json,subprocess,shutil,time,concurrent.futures,hashlib,uuid
from pathlib import Path
R=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029'); B=R/'example/out/skew_ablation_20261102_v6'
def save(p,x):
 t=p.with_suffix('.'+uuid.uuid4().hex+'.tmp');t.write_text(json.dumps(x,indent=2));t.replace(p)
s=json.loads((B/'status.json').read_text());s['state']='running';s['recovery']='20261103 ownership repair; retained incomplete TopK file-open failures'
archive=B/'failed-attempts-20261103';archive.mkdir(exist_ok=False)
for k in ['feedback','congestion']:
 p=B/(k+'-measurement');run=next((p/'g8_bw1-1_lat1/hwsim/dam').glob('run-*'))
 assert not (run/'report.json').exists()
 with (run/'chip_1.log').open('rb') as f:
  f.seek(-4096,2);assert 'Cannot open TopK mock file' in f.read().decode()
 cfg=json.loads((run/'runtime-config.json').read_text())
 # Verify the actual prior worker data view can now open its TopK sidecar.
 for view in run.glob('node-data-*'):
  assert (view/'511.hex').read_bytes()==(p/'g8_bw1-1_lat1/step/511.hex').read_bytes()
 shutil.move(str(p),str(archive/p.name))
 for suffix in ['hardware.log','mbu.log']:
  f=B/(k+'-'+suffix)
  if f.exists():shutil.copy2(f,archive/f.name)
shutil.copy2(B/'status.json',archive/'stale-status.json')
save(B/'status.json',s)
def one(k):
 out=B/k;env=dict(os.environ,**json.loads((out/'environment.json').read_text()))
 env.update(PATH='/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin:/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],RUSTUP_TOOLCHAIN='1.92.0',PYO3_PYTHON='/usr/bin/python3',PYTHONPATH=':'.join(str(R/p) for p in ['validation/python','step_tl/src/proto','step_tl/src','step_tl','tests']),DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',DAM_PREBUILT_MODELS='/home/hossfeld/codex-runs/chiplet-live-topk-20261014/example/out/live_topk_validation/g8-model-selection.json',OMP_NUM_THREADS='4')
 image=out/'hwsim/encoder/instructions.hex';assert hashlib.sha256(image.read_bytes()).hexdigest()==json.loads((out/'hwsim/encoder-comparison.json').read_text())['sha256']
 masks=[int(x,16) for x in (out/'step/511.hex').read_text().splitlines()];assert len(masks)==16 and all(x.bit_count()==4 for x in masks)
 for stage,args in [('hardware',['scripts/run_neighbor_decode_sweep.py','--point','g8_bw1-1_lat1','--source',str(out),'--results',str(B/(k+'-measurement')),'--live-topk']),('mbu',['scripts/extract_full_run_mbu.py','--point',str(B/(k+'-measurement/g8_bw1-1_lat1'))])]:
  with (B/(k+'-'+stage+'.log')).open('w') as f:
   p=subprocess.Popen(['/usr/bin/python3',*args],cwd=R,env=env,stdout=f,stderr=subprocess.STDOUT)
   s['cases'][k]={'stage':stage,'pid':p.pid};save(B/'status.json',s)
   rc=p.wait()
  if rc:raise RuntimeError(f'{k} {stage} failed {rc}')
 s['cases'][k]={'stage':'passed','result':json.loads((B/(k+'-measurement/g8_bw1-1_lat1/status.json')).read_text())};save(B/'status.json',s)
try:
 with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
  fs=[pool.submit(one,k) for k in ['feedback','congestion']]
  for f in fs:f.result()
 s['state']='passed'
except BaseException as e:s.update(state='needs_attention',error=repr(e));raise
finally:save(B/'status.json',s)
