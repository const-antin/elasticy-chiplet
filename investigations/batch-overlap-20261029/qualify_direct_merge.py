"""Continue qualified compact batch pilots; stop before any invalid measurement."""
import os,json,subprocess,time,threading
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
root=Path(__file__).resolve().parents[1];os.chdir(root)
old=Path('/home/hossfeld/codex-runs/chiplet-live-topk-20261014')
bsc=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin')
base=root/'example/out/direct_merge_qualification';base.mkdir(parents=True,exist_ok=False)
env=dict(os.environ,PYTHONPATH=':'.join(str(root/p) for p in ['validation/python','step_tl/src/proto','step_tl/src','step_tl','tests']),PATH=str(bsc)+':/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],BSC=str(bsc/'bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',PYO3_PYTHON='/usr/bin/python3',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C',OMP_NUM_THREADS='4',HWSIM_BOUNDARY_DEMAND_AWARE='1',DAM_PREBUILT_MODELS=str(old/'example/out/live_topk_validation/g8-model-selection.json'))
import fcntl
with (root/'validation/symbolica-work.lock').open('a') as lock:
 fcntl.flock(lock,fcntl.LOCK_EX)
 for b in (2,4,8,16):
  subprocess.run(['python3','scripts/check_compact.py','--batch',str(b),'--overlap','--numeric','--out',str(base/f'b{b}')],env=env,cwd=root,check=True)
print('DIRECT_MERGE_NUMERICS_PASS',flush=True)
