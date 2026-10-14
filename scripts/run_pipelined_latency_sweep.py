#!/usr/bin/env python3
"""Build one provisioned boundary model, then run the validated latency sweep."""
import argparse, hashlib, importlib.util, json, os, shutil, subprocess, sys, time
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]

def main():
 p=argparse.ArgumentParser(description=__doc__)
 p.add_argument('--results',type=Path,required=True)
 p.add_argument('--validation-root',type=Path,required=True)
 p.add_argument('--seed-selection',type=Path)
 p.add_argument('--latencies',type=int,nargs='+',default=[1,2,4,8,16])
 p.add_argument('--jobs',type=int,default=12)
 p.add_argument('--source',type=Path,default=Path('example/out/neighbor_sweep_128k_g8_streaming_masks'))
 p.add_argument('--live-topk',action='store_true')
 a=p.parse_args(); out=a.results.resolve();out.mkdir(parents=True,exist_ok=True)
 assert len(set(a.latencies))==len(a.latencies) and set(a.latencies)<={1,2,4,8,16}
 gate=json.loads((a.validation_root/'validation.json').read_text())
 for name,sha in gate['source_sha256'].items():
  assert hashlib.sha256((ROOT/name).read_bytes()).hexdigest()==sha, f'gate source changed: {name}'
 for mode in ['normal','stall']:
  rows=json.loads((a.validation_root/mode/'pipeline-results.json').read_text())
  assert {r['latency'] for r in rows}=={1,2,4,8,16}
  assert all(r['passed'] and r['chiplets']==3 and r['ordered_tiles']==256 and r['stall']==(mode=='stall') for r in rows)
 state={'pid':os.getpid(),'state':'preparing','started':time.time(),'latencies':a.latencies,'boundary_pipeline_latency':16,'validation':str(a.validation_root.resolve())}
 status=out/'pipeline-queue.json'
 with status.open('x') as f:json.dump(state,f)
 def save(**kw):
  state.update(kw); tmp=status.with_suffix('.tmp');tmp.write_text(json.dumps(state,indent=2)+'\n');tmp.replace(status)
 def run(cmd,log):
  with log.open('w') as f:
   child=subprocess.Popen(cmd,cwd=ROOT,env=env,stdout=f,stderr=subprocess.STDOUT)
   save(child_pid=child.pid,command=cmd)
   code=child.wait()
  if code:raise RuntimeError(f'{log}: exit {code}')
 env=dict(os.environ,DAM_LOCAL_MEMORY_READ_TILES='1',PYTHONDONTWRITEBYTECODE='1',LC_ALL='C')
 try:
  spec=importlib.util.spec_from_file_location('pipeline_backend',ROOT/'elasticy/sim/dam/backend.py')
  backend=importlib.util.module_from_spec(spec);spec.loader.exec_module(backend)
  design,path=backend.resolve_design({'chiplet':True,'grid_x':8,'grid_y':8,'grid_n':4})
  classes=design.node_classes(); assert len(classes)==1
  key=next(iter(classes)); build=out/'node-model';build.mkdir(exist_ok=False)
  if a.seed_selection:
   selection=json.loads(a.seed_selection.read_text());seed=Path(selection['models'][key])
   assert selection['design_fingerprint']==design.fingerprint()
   # Only compiler intermediates, never old executables or success manifests.
   for name in ['bsv','layout']:
    if (seed/name).exists():shutil.copytree(seed/name,build/name)
   # Force the changed macro package to rebuild even on coarse mtimes.
   for f in (build/'bsv').glob('HybridVCTypes.*'):f.unlink()
  save(state='compiling',build=str(build))
  run([sys.executable,'elasticy/sim/dam/build/build_node.py','--design',str(path),'--node-class',key,'--grid-x','8','--grid-y','8','--transport-mode','hybrid','--boundary-pipeline-latency','16','--build-dir',str(build),'--opt-level','2','--scalar-bits','1','--link-mode','ordinary','--jobs',str(a.jobs)],out/'native-build.log')
  model=json.loads((build/'model.json').read_text())
  assert model['boundary_pipeline_latency']==16 and model['skid_slots']==170
  selection=out/'model-selection.json';selection.write_text(json.dumps({'design_fingerprint':design.fingerprint(),'models':{key:str(build)}},indent=2)+'\n')
  env['DAM_PREBUILT_MODELS']=str(selection)
  os.environ['DAM_LOCAL_MEMORY_READ_TILES']='1'
  backend.load_prebuilt_design_models(selection,design,4,2,1,'ordinary','hybrid')
  save(state='running',model_selection=str(selection),model_sha256=hashlib.sha256((build/'model.json').read_bytes()).hexdigest())
  for latency in a.latencies:
   point=f'g8_bw1-1_lat{latency}';save(current_point=point)
   run([sys.executable,'-u','scripts/run_neighbor_decode_sweep.py','--extra-latencies','--point',point,'--source',str(a.source),'--results',str(out),*(['--live-topk'] if a.live_topk else [])],out/f'{point}-launcher.log')
  save(state='finished',finished=time.time())
 except BaseException as e:
  save(state='failed',error=repr(e),finished=time.time());raise

if __name__=='__main__':main()
