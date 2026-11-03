import os,json,subprocess,shutil,hashlib,csv,time,concurrent.futures
from pathlib import Path
ROOT=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029');BASE=ROOT/'example/out/skew_ablation_20261102_v6';BASE.mkdir(exist_ok=True);COMP=ROOT/'validation/skew-compiler';SRC=ROOT/'example/out/demand_b16_overlap0';POINT=ROOT/'example/out/baseline_batch_sweep_v3/b16_overlap0/g8_bw1-1_lat1'
state={'state':'preparing','scope':'BS16 baseline, ISL128K, unchanged graph/packing/hardware; exact replay control then local feedback and congestion ablations','cases':{}};status=BASE/'status.json'
def save():status.write_text(json.dumps(state,indent=2))
def run(key,stage,args,env):
 state['cases'].setdefault(key,{})['stage']=stage;save()
 with (BASE/f'{key}-{stage}.log').open('w') as f:
  p=subprocess.Popen(list(map(str,args)),cwd=ROOT,env=env,stdout=f,stderr=subprocess.STDOUT);state['cases'][key]['pid']=p.pid;save();rc=p.wait()
 if rc:raise RuntimeError(f'{key} {stage} failed {rc}')
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
try:
 assert (COMP/'build-state.txt').read_text().strip()=='passed', 'compiler build not complete'
 config=json.loads((SRC/'hwsim/reproduction-config.json').read_text());env=dict(os.environ,**config['environment']);env.update(PATH='/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin:/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:/home/hossfeld/.cargo/bin:'+os.environ['PATH'],RUSTUP_TOOLCHAIN='1.92.0',PYO3_PYTHON='/usr/bin/python3',PYTHONPATH=':'.join(str(ROOT/p) for p in ['validation/python','step_tl/src/proto','step_tl/src','step_tl','tests']),DAM_BUILD_JOBS='12',DAM_LOCAL_MEMORY_READ_TILES='1',DAM_PREBUILT_MODELS='/home/hossfeld/codex-runs/chiplet-live-topk-20261014/example/out/live_topk_validation/g8-model-selection.json',OMP_NUM_THREADS='4',HWSIM_RENDER_PLACEMENT_PDF='0',HWSIM_PLACER_CARRY_TRAFFIC='1',HWSIM_PACK_SOURCE_PB=str(SRC/'step/gpt_oss_layer.pb'),HWSIM_SKEW_REPLAY=str(BASE/'exact-positions.json'),HWSIM_PACK_REPLAY_SNAPSHOT=str(SRC/'hwsim/packing-snapshot.json'),HWSIM_SCAN_PLACEMENT_ITERS='4000',HWSIM_SCAN_EDGE_CYCLES='11',HWSIM_SCAN_LOOP_CYCLES='0',HWSIM_SCAN_TARGET_CYCLES='131072',GPT_OSS_BATCH_SIZE='16',GPT_OSS_OVERLAP_MERGE='0',BSC='/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013/compiler-tools/bsc-patched/bin/bsc',CXX='/usr/bin/clang++')
 hw=SRC/'hwsim';positions={};mapping={};native=json.loads((hw/'spatial-attention-routes.json').read_text())['native_configs']
 for fn in json.loads((hw/'placement_phases.json').read_text()):
  for g in json.loads((hw/fn).read_text())['final']['groups']:
   gid=g['global_id'];positions[gid]=[g['row'],g['col']];c=native[str(gid)];mapping[g['col'],g['row'],c['sid'],c['compute_type']]=gid
 pack=json.loads((hw/'packing-final-details.json').read_text());spec={'graph_sha256':sha(SRC/'step/gpt_oss_layer.pb'),'groups':[dict(group=g['group'],template=g['template'],nodes=[n['index'] for n in g['nodes']],position=positions[g['group']]) for g in pack]};(BASE/'exact-positions.json').write_text(json.dumps(spec))
 vols={}
 for row in csv.DictReader((ROOT/'validation/phase-skew/b16-baseline-ports.csv').open()):
  gid=mapping[int(row['x']),int(row['y']),int(row['sid']),row['type']];vols[gid,int(row['port'])]=int(row['tiles'])+(int(row['end'])>=0)
 demand={}
 for gs,c in native.items():
  gid=int(gs)
  for t in c['targets']:
   pair=(gid,t['group']);demand[pair]=demand.get(pair,0)+vols.get((t['group'],t['port']),0)
 (BASE/'group-traffic.json').write_text(json.dumps([(a,b,v) for (a,b),v in demand.items()]));(BASE/'scan-traffic-mode.json').write_text(json.dumps(dict(graph_sha256=spec['graph_sha256'],channels={})))
 state['graph_sha256']=spec['graph_sha256'];state['compiler_sha256']=sha(COMP/'scan-pnr');save()
 def place(key,extra):
  out=BASE/key
  resume_control=key=='replay-control' and (out/'hwsim/graph/PackedConfigs.bsv').exists()
  if resume_control:
   assert sha(out/'hwsim/graph/PackedConfigs.bsv')==sha(hw/'graph/PackedConfigs.bsv'), 'refuse to adopt a changed control'
  else:
   out.mkdir(exist_ok=False);(out/'step').mkdir();(out/'hwsim').mkdir()
   for f in (SRC/'step').iterdir():
    if f.is_file() and f.name!='instructions.hex.encoded':
     if f.suffix in ('.json','.pb'):shutil.copy2(f,out/'step'/f.name)
     else:(out/'step'/f.name).symlink_to(f.resolve())
  local=dict(env,**extra,HWSIM_PACK_SOURCE_PB=str(out/'step/gpt_oss_layer.pb'),HWSIM_PACK_SNAPSHOT_OUT=str(out/'hwsim/packing-snapshot.json'))
  (out/'environment.json').write_text(json.dumps({k:v for k,v in local.items() if k.startswith(('HWSIM_','GPT_OSS_','DAM_'))},indent=2))
  if not resume_control:run(key,'place',[COMP/'scan-pnr','--pb',out/'step/gpt_oss_layer.pb','--out-dir',out/'hwsim'],local)
  # The old renderer writes carried anchor ownership as null. Restore only
  # ownership labels after verifying its pinned coordinates against the exact control.
  old_owners={}
  for fn in json.loads((hw/'placement_phases.json').read_text()):
   for g in json.loads((hw/fn).read_text())['final']['groups']:old_owners[g['global_id']]=g['owner']
  for fn in json.loads((out/'hwsim/placement_phases.json').read_text()):
   path=out/'hwsim'/fn;layout=json.loads(path.read_text())
   for stage in ['initial','final']:
    for g in layout[stage]['groups']:
     if g.get('fixed'):
      assert [g['row'],g['col']]==positions[g['global_id']], 'carried anchor actually moved'
      g['owner']=old_owners[g['global_id']]
   path.write_text(json.dumps(layout,indent=2))
  shutil.copy2(hw/'reproduction-config.json',out/'hwsim/reproduction-config.json')
  run(key,'routes',['python3','scripts/spatial_attention_routes.py','--manifest',out/'step/gpt_oss_layer_manifest.json','--placement-dir',out/'hwsim','--output',out/'hwsim/spatial-attention-routes.json','--require-local-buffers'],local)
  run(key,'links',['python3','scripts/audit_chiplet_links.py','--out',out,'--output',out/'hwsim/native-link-audit.json','--require-neighbors'],local)
  return out,local
 control,ce=place('replay-control',{'HWSIM_SCAN_PLACEMENT':'0'})
 # Native codegen text must reproduce the measured control before any timing comparisons.
 equal=(control/'hwsim/graph/PackedConfigs.bsv').read_bytes()==(hw/'graph/PackedConfigs.bsv').read_bytes();state['control_packed_bit_exact']=equal;save()
 if not equal:raise RuntimeError('Exact replay control differs from baseline PackedConfigs; inspect before measuring ablations')
 def simulate(key,out,local):
  run(key,'encode',['python3','scripts/encode_packed_chunks.py','--packed',out/'hwsim/graph/PackedConfigs.bsv','--out-dir',out/'hwsim/encoder','--bsc-defs','-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=8 -D CHIPLET_GRID_Y=8 -D CHIPLET_GRID_N=4 -D SIM_SCALAR_BITS=1','--jobs','12'],local)
  image=out/'hwsim/encoder/instructions.hex';shutil.copy2(image,out/'step/instructions.hex.encoded');(out/'hwsim/encoder-comparison.json').write_text(json.dumps(dict(instructions=int(image.read_bytes().splitlines()[0],16),sha256=sha(image),packed_source_sha256=sha(out/'hwsim/graph/PackedConfigs.bsv'),backend='BSC constant pack',bit_exact_match=None)))
  run(key,'hardware',['python3','scripts/run_neighbor_decode_sweep.py','--point','g8_bw1-1_lat1','--source',out,'--results',BASE/(key+'-measurement'),'--live-topk'],local)
  run(key,'mbu',['python3','scripts/extract_full_run_mbu.py','--point',BASE/(key+'-measurement/g8_bw1-1_lat1')],local)
  state['cases'][key].update(stage='passed',result=json.loads((BASE/(key+'-measurement/g8_bw1-1_lat1/status.json')).read_text()));save()
 with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
  futures=[]
  for key,extra in [('feedback',dict(HWSIM_SCAN_PLACEMENT='1')),('congestion',dict(HWSIM_SCAN_PLACEMENT='1',HWSIM_SKEW_GROUP_TRAFFIC=str(BASE/'group-traffic.json'),HWSIM_SCAN_TRAFFIC=str(BASE/'scan-traffic-mode.json')))]:
   out,local=place(key,extra);futures.append(pool.submit(simulate,key,out,local))
  for f in futures:f.result()
 state['state']='passed';save()
except BaseException as e:
 state.update(state='needs_attention',error=repr(e));save();raise
