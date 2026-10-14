import os,json,subprocess,time
from pathlib import Path
r=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013');main=r/'example/out/neighbor_sweep_128k_pipelined_latency';out=r/'example/out/neighbor_sweep_128k_pipelined_crosscheck';out.mkdir(exist_ok=True)
p=out/'queue.json';state={'pid':os.getpid(),'state':'waiting_for_model','purpose':'Validate cross-host timing equality against the local latency-1 baseline','started':time.time()}
with p.open('x') as f:json.dump(state,f)
def save(**kw):
 state.update(kw);tmp=p.with_suffix('.tmp');tmp.write_text(json.dumps(state,indent=2)+'\n');tmp.replace(p)
try:
 while not (main/'model-selection.json').exists():
  for fn in ['remote-launcher.json','pipeline-queue.json']:
   f=main/fn
   if f.exists() and json.loads(f.read_text())['state']=='failed':raise RuntimeError(f'Prerequisite failed: {f}')
  time.sleep(30)
 env=dict(os.environ,PATH=str(r/'compiler-tools/bsc-patched/bin')+':/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],BSC=str(r/'compiler-tools/bsc-patched/bin/bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',DAM_PREBUILT_MODELS=str(main/'model-selection.json'),PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C')
 cmd=[str(r/'.venv/bin/python'),'-u','scripts/run_neighbor_decode_sweep.py','--extra-latencies','--point','g8_bw1-1_lat1','--source','example/out/neighbor_sweep_128k_g8_streaming_masks','--results',str(out)]
 with (out/'hardware-launcher.log').open('x') as f:
  child=subprocess.Popen(cmd,cwd=r,env=env,stdout=f,stderr=subprocess.STDOUT);save(state='running',child_pid=child.pid);code=child.wait()
 save(state='finished' if code==0 else 'failed',returncode=code,finished=time.time())
except BaseException as e:save(state='failed',error=repr(e));raise
