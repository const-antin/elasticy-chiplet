import concurrent.futures,hashlib,importlib.util,json,os,shutil,subprocess,time
from pathlib import Path
r=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013');base=r/'compiler-tools';out=r/'example/out/neighbor_sweep_128k_scheduler_fixed';out.mkdir(exist_ok=True)
state={'pid':os.getpid(),'state':'preparing','started':time.time(),'points':[f'g4_bw{bw}_lat1' for bw in ('1-1','1-2','1-4','16-125')]}
status=out/'queue-g4.json'
def save(**kw):
 state.update(kw);tmp=status.with_suffix('.tmp');tmp.write_text(json.dumps(state,indent=2)+'\n');tmp.replace(status)
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def run(cmd,env,log):
 with log.open('w') as f:
  p=subprocess.Popen(cmd,cwd=r,env=env,stdout=f,stderr=subprocess.STDOUT);save(child_pid=p.pid,command=cmd);code=p.wait()
 if code:raise RuntimeError(f'{log.name} failed with {code}')
env=dict(os.environ,PATH='/home/hossfeld/.cargo/bin:/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:'+os.environ['PATH'],BSC=str(base/'bsc-patched/bin/bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C')
try:
 old=r/'elasticy/src/Scheduler/Scheduler.bsv';fixed=base/'Scheduler.bsv'
 assert sha(old)=='6c30a9b66a4616281730528ed42a0ff54b1091107c9aeec1b897cb8151a6c837'
 shutil.copy2(old,out/'Scheduler-before.bsv');shutil.copy2(fixed,old)
 for fn in ['SchedulerOrderRaceTest.bsv','run_order_race.py']:shutil.copy2(base/fn,r/'elasticy/test/Scheduler'/fn)
 save(state='scheduler_regression',scheduler_sha256=sha(old))
 run([str(r/'.venv/bin/python'),str(r/'elasticy/test/Scheduler/run_order_race.py'),'--bsc',env['BSC'],'--output-dir',str(out/'scheduler-regression')],env,out/'scheduler-regression.log')
 spec=importlib.util.spec_from_file_location('dam_backend',r/'elasticy/sim/dam/backend.py');backend=importlib.util.module_from_spec(spec);spec.loader.exec_module(backend)
 design,path=backend.resolve_design({'chiplet':True,'grid_x':4,'grid_y':4,'grid_n':4})
 build=base/'scheduler-fixed-g4';build.mkdir(exist_ok=False)
 # Seed only compiler intermediates; source dependency tracking rebuilds the changed scheduler.
 # No old success manifest or executable is copied into the new model directory.
 for part in ['bsv','layout']:
  shutil.copytree(base/'relink-g4'/part,build/part)
 save(state='compiling',build=str(build),design=str(path))
 run([str(r/'.venv/bin/python'),'elasticy/sim/dam/build/build_node.py','--design',str(path),'--node-class','e16024e38ac2','--grid-x','4','--grid-y','4','--transport-mode','hybrid','--build-dir',str(build),'--opt-level','2','--scalar-bits','1','--link-mode','ordinary','--jobs','12'],env,out/'native-build.log')
 selection=out/'model-selection.json';selection.write_text(json.dumps({'design_fingerprint':design.fingerprint(),'models':{'e16024e38ac2':str(build)}},indent=2)+'\n')
 os.environ['DAM_LOCAL_MEMORY_READ_TILES']='1';backend.load_prebuilt_design_models(selection,design,4,2,1,'ordinary','hybrid')
 model=json.loads((build/'model.json').read_text());save(state='running',model_selection=str(selection),model_sha256=sha(build/'model.json'),model=model)
 env['DAM_PREBUILT_MODELS']=str(selection)
 def point(name):
  cmd=[str(r/'.venv/bin/python'),'-u','scripts/run_neighbor_decode_sweep.py','--point',name,'--source','example/out/neighbor_sweep_128k_g4_streaming_masks','--results',str(out)]
  with (out/(name+'-launcher.log')).open('x') as f:return subprocess.run(cmd,cwd=r,env=env,stdout=f,stderr=subprocess.STDOUT).returncode
 with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:codes=list(pool.map(point,state['points']))
 save(state='finished' if all(c==0 for c in codes) else 'failed',returncodes=codes,finished=time.time())
except BaseException as e:
 save(state='failed',error=repr(e),finished=time.time());raise
