import os,json,subprocess,shutil,time
from pathlib import Path
r=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013');out=r/'example/out/neighbor_sweep_128k_pipelined_latency';out.mkdir(exist_ok=True)
state={'pid':os.getpid(),'state':'validating','started':time.time(),'latencies':[2,8]};p=out/'remote-launcher.json'
with p.open('x') as f:json.dump(state,f)
def save(**kw):
 state.update(kw);tmp=p.with_suffix('.tmp');tmp.write_text(json.dumps(state,indent=2)+'\n');tmp.replace(p)
env=dict(os.environ,PATH=str(r/'compiler-tools/bsc-patched/bin')+':/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],BSC=str(r/'compiler-tools/bsc-patched/bin/bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C')
py=str(r/'.venv/bin/python');v=r/'examples/gpt_oss_c8/saved_demand_neighbor_sweep/pipelined-latency-validation'
def run(cmd,log):
 with log.open('w') as f:
  child=subprocess.Popen(cmd,cwd=r,env=env,stdout=f,stderr=subprocess.STDOUT);save(child_pid=child.pid,command=cmd);code=child.wait()
 if code:raise RuntimeError(f'{log}: exit {code}')
try:
 for mode in ['normal','stall']:
  b=out/f'gate-{mode}';cmd=[py,'tests/run_dam_registered_edge.py','--build-dir',str(b),'--bsc-contrib','elasticy/bsc-contrib','--target-dir',str(r/'compiler-tools/pipelined-runtime-target'),'--chiplets','3']
  if mode=='stall':cmd.append('--stall-data')
  run(cmd,out/f'gate-{mode}.log')
  shutil.copy2(b/'pipeline-results.json',v/mode/'pipeline-results.json')
 seed=out/'seed-selection.json';seed.write_text(json.dumps({'design_fingerprint':'a58ede4ac7b4f12af20afcad0f04962995eb96dd7d889fcb7af0da0217208e00','models':{'e16024e38ac2':str(r/'compiler-tools/relink-g8')}},indent=2)+'\n')
 save(state='build_and_run')
 run([py,'-u','scripts/run_pipelined_latency_sweep.py','--results',str(out),'--validation-root',str(v),'--seed-selection',str(seed),'--latencies','2','8','--jobs','12'],out/'launcher.log')
 save(state='finished',finished=time.time())
except BaseException as e:save(state='failed',error=repr(e),finished=time.time());raise
