"""Continue qualified compact batch pilots; stop before any invalid measurement."""
import os,json,subprocess,time,threading
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
root=Path(__file__).resolve().parents[1];os.chdir(root)
old=Path('/home/hossfeld/codex-runs/chiplet-live-topk-20261014')
bsc=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin')
base=root/'example/out/baseline_b2_retry_v4';base.mkdir(parents=True,exist_ok=False)
env=dict(os.environ,PYTHONPATH=':'.join(str(root/p) for p in ['validation/python','step_tl/src/proto','step_tl/src','step_tl','tests']),PATH=str(bsc)+':/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],BSC=str(bsc/'bsc'),CXX='/usr/bin/clang++',RUSTUP_TOOLCHAIN='1.92.0',PYO3_PYTHON='/usr/bin/python3',DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C',LANG='C',OMP_NUM_THREADS='4',HWSIM_BOUNDARY_DEMAND_AWARE='1',DAM_PREBUILT_MODELS=str(old/'example/out/live_topk_validation/g8-model-selection.json'))
cmd=['python3','scripts/run_neighbor_decode_sweep.py','--point','g8_bw1-1_lat1','--source',root/'example/out/demand_b2_overlap0','--results',base,'--live-topk']
subprocess.run(list(map(str,cmd)),cwd=root,env=env,check=True)
subprocess.run(['python3','scripts/extract_full_run_mbu.py','--point',str(base/'g8_bw1-1_lat1')],cwd=root,env=env,check=True)
