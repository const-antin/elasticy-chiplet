import os,subprocess,json,time
from pathlib import Path
r=Path('/Users/hossfeld/git/kunle/elasticy-chiplet');result=r/'example/out/neighbor_sweep_128k_latency_extension'
result.mkdir(exist_ok=True)
py='/tmp/gpt-oss-python/cpython-3.11.17-macos-aarch64-none/bin/python3.11'
env=dict(os.environ,PYTHONDONTWRITEBYTECODE='1',PYTHONPATH='/tmp/flash-python:step_tl/src/proto:step_tl/src:step_tl:scripts:/Users/hossfeld/git/kunle/elasticy-integrated/.venv/lib/python3.11/site-packages',BSC=str(r/'elasticy/sim/dam/artifacts/toolchains/bsc-streaming/bin/bsc'),CXX=str(r/'elasticy/sim/dam/artifacts/toolchains/bsc-streaming/bin/clang-bounded'),PATH=str(r/'elasticy/sim/dam/artifacts/toolchains/bsc-streaming/bin')+':'+os.environ['PATH'],DAM_BUILD_JOBS='18',DAM_LOCAL_MEMORY_READ_TILES='1')
env['DAM_PREBUILT_MODELS']=str(r/'example/out/neighbor_sweep_128k_demand_shared/local-model-selection.json')
points=['g8_bw1-1_lat4','g8_bw1-1_lat8','g8_bw1-1_lat16'];state=result/'local-g8-queue.json'
with state.open('x') as f:json.dump(dict(pid=os.getpid(),state='running',points=points,started=time.time()),f)
codes=[]
for point in points:
 with (result/f'{point}-launcher.log').open('x') as log:
  code=subprocess.run([py,'-u','scripts/run_neighbor_decode_sweep.py','--extra-latencies','--point',point,'--source','example/out/neighbor_sweep_128k_g8_streaming_masks','--results',str(result)],cwd=r,env=env,stdout=log,stderr=subprocess.STDOUT).returncode
 codes.append(code)
state.write_text(json.dumps(dict(pid=os.getpid(),state='finished',points=points,returncodes=codes,finished=time.time()),indent=2)+'\n')
