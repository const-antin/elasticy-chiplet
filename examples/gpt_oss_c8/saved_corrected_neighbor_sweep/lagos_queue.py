import argparse,concurrent.futures,json,os,subprocess,time
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--grid',type=int,choices=(2,4,8),required=True);a=p.parse_args()
r=Path('/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013');g=a.grid
results=r/'example/out/neighbor_sweep_128k_streaming_masks';results.mkdir(exist_ok=True)
state=results/f'queue-g{g}.json'
with state.open('x') as f:json.dump(dict(pid=os.getpid(),state='running',started=time.time()),f)
env=dict(os.environ,PATH='/home/hossfeld/.cargo/bin:/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:'+os.environ['PATH'],BSC='/home/hossfeld/bsc-2025.01.1-debian-12.9/bin/bsc',RUSTUP_TOOLCHAIN='1.92.0',DAM_BUILD_JOBS='12',PYTHONDONTWRITEBYTECODE='1',DAM_PREBUILT_MODELS=str(r/('compiler-tools/prebuilt-portable-g8.json' if g==8 else f'compiler-tools/prebuilt-g{g}.json')))
points=[f'g{g}_bw{bw}_lat1' for bw in ('1-1','1-2','1-4','16-125')]
if g==8:points.append('g8_bw1-1_lat2')
def run(point):
 with (results/f'{point}-launcher.log').open('x') as log:
  return subprocess.run([str(r/'.venv/bin/python'),'-u','scripts/run_neighbor_decode_sweep.py','--point',point,'--source',f'example/out/neighbor_sweep_128k_g{g}_streaming_masks','--results',str(results)],cwd=r,env=env,stdout=log,stderr=subprocess.STDOUT).returncode
with concurrent.futures.ThreadPoolExecutor(max_workers={2:4,4:2,8:1}[g]) as pool:codes=list(pool.map(run,points))
state.write_text(json.dumps(dict(pid=os.getpid(),state='finished',points=points,returncodes=codes,finished=time.time()),indent=2)+'\n')
