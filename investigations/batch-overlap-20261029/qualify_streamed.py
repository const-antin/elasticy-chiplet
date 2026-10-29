import os,json,subprocess,sys,time
from pathlib import Path
root=Path(__file__).resolve().parents[1];os.chdir(root)
old=Path('/home/hossfeld/codex-runs/chiplet-live-topk-20261014')
bsc=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin')
state=root/'validation/streamed-campaign.json'
env=dict(os.environ,PYTHONPATH=':'.join(str(root/p) for p in ['validation/python','step_tl/src/proto','step_tl/src','step_tl','tests']),PATH=str(bsc)+':/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],BSC=str(bsc/'bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',PYO3_PYTHON='/usr/bin/python3',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C',OMP_NUM_THREADS='4')
s=dict(scope=dict(grid='8x8',grid_n=4,context=131072,batches=[2,4,8,16],overlap=[False,True],local_tiles_per_cycle=1,link_tiles_per_cycle=1),steps={},started=time.time())
def save():
 t=state.with_suffix('.tmp');t.write_text(json.dumps(s,indent=2));t.replace(state)
def run(name,cmd,extra=None):
 s['active']=name;s['steps'][name]=dict(state='running',command=list(map(str,cmd)));save()
 with (root/f'validation/{name}.log').open('w') as log:
  p=subprocess.Popen(list(map(str,cmd)),env=dict(env,**(extra or {})),stdout=log,stderr=subprocess.STDOUT)
  s['steps'][name]['pid']=p.pid;save();rc=p.wait()
 s['steps'][name].update(state='passed' if rc==0 else 'failed',returncode=rc);save()
 if rc:raise RuntimeError(name+' failed')
try:
 for b in (2,4,8,16):
  for overlap in (False,True):
   name=f'streamed-b{b}-overlap{int(overlap)}-numeric'
   cmd=['python3','scripts/check_streamed.py','--batch',b,'--numeric','--out',root/'validation'/name]
   if overlap:cmd+=['--overlap']
   run(name,cmd)
 # Placement pilot first; do not launch timings without batch-aware audits.
 for overlap in (False,True):
  out=root/f'example/out/streamed_b2_overlap{int(overlap)}'
  flags=['--out',out,'--context','131072','--grid','8','--grid-n','4','--bounded-streaming','--neighbor-collectives','--reduction-topology','linear','--live-topk','--topk-simulation-override','--head-parallel','8','--pack-iters','160000','--owner-reservations','{"1":{"PMU":3,"IO":2,"MMU":2}}','--phase-owner-reservations','{}','--pnr',old/'hwsim/target/release/pnr']
  for stage in ('compile','place'):
   run(f'streamed-b2-overlap{int(overlap)}-{stage}',['python3','scripts/reproduce_gpt_oss_c8.py',stage,*flags],dict(GPT_OSS_BATCH_SIZE='2',GPT_OSS_OVERLAP_MERGE=str(int(overlap))))
 s.update(active=None,state='placement_pilots_passed',hardware_runs_started=False);save()
except BaseException as e:
 s.update(state='needs_attention',error=repr(e),hardware_runs_started=False);save();raise
