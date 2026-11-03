import json,os,subprocess,sys,time,hashlib
from pathlib import Path
base=Path('/home/hossfeld/codex-runs/chiplet-ramulator-20261102')
source=base/'source';library=source/'elasticy/sim/ramulator_io'
old=Path('/home/hossfeld/codex-runs/chiplet-live-topk-20261014')
point=old/'example/out/live_topk_sweep/bandwidth/g8_bw1-1_lat1'
previous=point/'hwsim/dam/run-7lx0hlbr'
compiler=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin')
env=dict(os.environ,PATH=str(compiler)+':/home/hossfeld/.cargo/bin:'+os.environ['PATH'],
         BSC=str(compiler/'bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',
         DAM_BUILD_JOBS='12',DAM_PARALLEL_BSV='1',DAM_LOCAL_MEMORY_READ_TILES='1',
         PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C',GHCRTS='-K3G',CARGO_BUILD_JOBS='12')
state=dict(pid=os.getpid(),host='lagos',scope='BS=1 ISL=131072 8x8 regular PMU; IO-only HBM3; existing encoded live-topk timing/control layer',steps={})
def save():
 state['updated_at']=time.strftime('%Y-%m-%dT%H:%M:%S%z')
 temp=base/'queue.tmp';temp.write_text(json.dumps(state,indent=2)+'\n');temp.replace(base/'queue.json')
def run(name,cmd,extra=None):
 state['stage']=name;state['steps'][name]=dict(state='running',command=list(map(str,cmd)));save()
 with (base/(name+'.log')).open('w') as log:
  proc=subprocess.Popen(list(map(str,cmd)),cwd=source,env=dict(env,**(extra or {})),stdout=log,stderr=subprocess.STDOUT)
  state['steps'][name]['pid']=proc.pid;save();rc=proc.wait()
 state['steps'][name].update(state='passed' if rc==0 else 'failed',returncode=rc);save()
 if rc:raise RuntimeError(name+' failed; dependent stages were not launched')
try:
 run('ramulator-build',[sys.executable,library/'build_ramulator.py','--root',base/'ramulator','--jobs','8'])
 run('qualification',[sys.executable,'-B',library/'run_tests.py','--ramulator',base/'ramulator','--out',base/'qualification'])
 # Require the on-host qualification gate before compiling/running the layer.
 sys.path.insert(0,str(library));from contract import require_pass
 require_pass(base/'qualification/gate.json',source/'elasticy',base/'qualification/hbm3.json',1000000)
 run('layout',[sys.executable,library/'emit_layout.py',
      '--packed',point/'hwsim/graph/PackedConfigs.bsv',
      '--routes',point/'hwsim/spatial-attention-routes.json',
      '--manifest',point/'step/gpt_oss_layer_manifest.json',
      '--data-dir',previous/'node-data-0','--chiplet-width','9','--chiplet-height','10',
      '--grid','8','--out',base/'layout.json'])
 run('full-layer',[sys.executable,'-B',library/'run_layer.py',
      '--config',previous/'config.json','--ramulator',base/'ramulator',
      '--gate',base/'qualification/gate.json','--layout',base/'layout.json',
      '--out',base/'full-layer','--timeout-secs','172800'])
 state['stage']='complete';save()
except BaseException as e:
 state['stage']='failed';state['error']=repr(e);save();raise
