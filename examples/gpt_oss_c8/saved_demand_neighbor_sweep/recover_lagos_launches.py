import os,json,time,subprocess
from pathlib import Path
r=Path.cwd();o=r/'example/out/neighbor_sweep_128k_demand_shared'
env=dict(os.environ,PATH='/home/hossfeld/.cargo/bin:/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:'+os.environ['PATH'],BSC='/home/hossfeld/bsc-2025.01.1-debian-12.9/bin/bsc',RUSTUP_TOOLCHAIN='1.92.0',DAM_BUILD_JOBS='12',PYTHONDONTWRITEBYTECODE='1')
for g,p in [(2,'g2_bw1-4_lat1'),(8,'g8_bw1-1_lat1')]:
 if g==8:
  while json.loads((o/'queue-g8.json').read_text())['state']=='running':time.sleep(20)
 assert not (o/p).exists()
 env['DAM_PREBUILT_MODELS']=str(r/('compiler-tools/prebuilt-portable-g8.json' if g==8 else 'compiler-tools/prebuilt-g2.json'))
 with (o/(p+'-retry-launcher.log')).open('x') as log:
  code=subprocess.run([str(r/'.venv/bin/python'),'-u','scripts/run_neighbor_decode_sweep.py','--point',p,'--source',f'example/out/neighbor_sweep_128k_g{g}_streaming_masks','--results',str(o)],env=env,stdout=log,stderr=subprocess.STDOUT).returncode
 print(p,code,flush=True)
