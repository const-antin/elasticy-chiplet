#!/usr/bin/env python3
"""Reproducible neighbor-decode sweep: prepare once per grid, isolate each run."""
import argparse,fcntl,hashlib,json,os,shutil,subprocess,sys,time
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
def points(context,extra_latencies=False):
 return [dict(id=f'g{g}_bw{c}-{p}_lat{lat}',grid=g,grid_n=4,context=context,credits=c,period=p,fifo_latency=lat) for g in (2,4,8) for c,p in ((1,1),(1,2),(1,4),(16,125)) for lat in (([1,2,4,8,16] if extra_latencies else [1,2]) if g==8 and c==p==1 else [1])]
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--context',type=int,default=131072);p.add_argument('--point');p.add_argument('--source',type=Path);p.add_argument('--results',type=Path,default=ROOT/'example/out/neighbor_sweep_128k');p.add_argument('--extra-latencies',action='store_true');p.add_argument('--live-topk',action='store_true');a=p.parse_args()
 dest=a.results.resolve();dest.mkdir(parents=True,exist_ok=True);plan=points(a.context,a.extra_latencies)
 manifest={'bandwidth_allocator':'shared-demand-pool-v1','bandwidth_allocator_sha256':hashlib.sha256((ROOT/'elasticy/sim/dam/runtime/src/fabric_bandwidth.rs').read_bytes()).hexdigest(),'points':plan,'memory_read_credits_per_chiplet_cycle':1,'local_chunks':8,'head_parallel':'per-workload manifest (8x8: HP8/SP8)','expert_tp':'grid side squared','expert_ep':1,'link_connections':20,'scope':'Synthetic payload regular-PMU BSV control/address/timing; not numerical validation','transport_pipeline_version':'hop-credit-pipeline-v1','fifo_semantics':'All five hybrid transport planes have latency-sized pipeline capacity; compiled boundary buffers and hop-credit windows cover the round trip; local connection-table bound remains 20'}
 manifest['router_selection']='live_topk_timed_override' if a.live_topk else 'host_index_files'
 mf=dest/'sweep.json'
 with (dest/'.sweep-manifest.lock').open('a') as lock:
  fcntl.flock(lock,fcntl.LOCK_EX)
  if mf.exists():
   if json.loads(mf.read_text())!=manifest:raise ValueError('existing sweep differs')
  else:
   temporary=dest/f'.sweep-{os.getpid()}.json'
   temporary.write_text(json.dumps(manifest,indent=2)+'\n');os.replace(temporary,mf)
 if not a.point:print(mf);return
 point=next(x for x in plan if x['id']==a.point);out=dest/a.point
 assignments=dest/'external-assignments.json'
 if assignments.exists():
  assigned=json.loads(assignments.read_text()).get(a.point)
  if assigned:
   if out.exists():raise ValueError('externally assigned point already has local output; resolve duplicate ownership')
   print(f'{a.point}: assigned to another host: {assigned}; no local measurement produced',flush=True)
   return
 if out.exists():raise ValueError('point already exists; inspect its process/result before retrying')
 if not a.source:p.error('--source must name the encoded per-grid workload')
 source=a.source.resolve()
 workload=json.loads((source/'step/gpt_oss_layer_manifest.json').read_text())
 if a.live_topk:
  topk=workload.get('live_topk') or {}
  assert topk.get('selection')=='timed_simulation_override' and topk.get('k')==4 and topk.get('width')==128
  assert not any(s['name'].startswith('routing.expert_indices') for s in workload['streams'])
  sidecar=source/'step'/f"{topk['mock_file']}.hex"
  mask=int(sidecar.read_text().strip(),16)
  assert mask.bit_count()==4 and mask>>128==0
  packed=(source/'hwsim/graph/PackedConfigs.bsv').read_text()
  assert packed.count('opc: TOPK_MULTIHOT')==1, 'live TopK must survive lowering exactly once'
 else:
  assert not workload.get('live_topk'), 'use --live-topk for the live-selection sweep'
 assert workload['context']==point['context']
 assert workload['flashdecode']['chiplet_count']==point['grid']**2
 assert workload['expert_kernel']['tensor_parallel']==point['grid']**2
 assert workload['expert_kernel']['expert_parallel']==1
 assert workload['flashdecode']['local_chunks']==8
 repro=json.loads((source/'hwsim/reproduction-config.json').read_text())
 assert int(repro['environment']['HWSIM_CHIPLET_GRID_N'])==point['grid_n']
 assert json.loads((source/'hwsim/native-link-audit.json').read_text())['all_cross_chiplet_neighbors']
 encoder=json.loads((source/'hwsim/encoder-comparison.json').read_text())
 assert hashlib.sha256((source/'hwsim/encoder/instructions.hex').read_bytes()).hexdigest()==encoder['sha256']
 out.mkdir()
 for part in ('step','hwsim'):
  (out/part).mkdir()
 for f in (source/'step').iterdir():
  if f.is_file() and (f.suffix in ('.hex','.json') or f.name=='instructions.hex.encoded'):shutil.copy2(f,out/'step'/f.name)
 for f in (source/'hwsim').glob('*.json'):
  # A source workload's measured audit belongs to its original run.
  if f.name!='output-completion-audit.json':shutil.copy2(f,out/'hwsim'/f.name)
 for name in ('graph/PackedConfigs.bsv','encoder/instructions.hex'):
  target=out/'hwsim'/name;target.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(source/'hwsim'/name,target)
 args=[sys.executable,str(ROOT/'scripts/reproduce_gpt_oss_c8.py'),'hardware','--out',str(out),'--context',str(a.context),'--grid',str(point['grid']),'--grid-n',str(point['grid_n']),'--link-credits',str(point['credits']),'--link-period',str(point['period']),'--fifo-latency',str(point['fifo_latency']),'--bounded-streaming','--neighbor-collectives','--reduction-topology','linear','--timeout','86400']
 if a.live_topk:args.extend(['--live-topk','--topk-simulation-override'])
 args.extend(['--head-parallel',str(workload['flashdecode']['head_parallel_degree'])])
 if repro['environment'].get('GPT_OSS_BATCH_LOCAL_PROJECTIONS')=='1':args.append('--batch-local-projections')
 env=dict(os.environ,DAM_LOCAL_MEMORY_READ_TILES='1')
 status=dict(transport_pipeline_version=manifest['transport_pipeline_version'],bandwidth_allocator=manifest['bandwidth_allocator'],bandwidth_allocator_sha256=manifest['bandwidth_allocator_sha256'],point=point,source=str(source),instruction_sha256=encoder['sha256'],head_parallel=workload['flashdecode']['head_parallel_degree'],sequence_parallel=workload['flashdecode']['sequence_parallel_degree'],command=args,pid=os.getpid(),state='running',started=time.time())
 def save():(out/'status.json').write_text(json.dumps(status,indent=2)+'\n')
 save()
 with (out/'hardware.log').open('w') as log:
  proc=subprocess.Popen(args,cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT);status['child_pid']=proc.pid;save();code=proc.wait()
 status.update(state='validating' if code==0 else 'failed',returncode=code,finished=time.time());save()
 if code==0:
  reports=list((out/'hwsim/dam').glob('run-*/report.json'));assert len(reports)==1
  report=json.loads(reports[0].read_text());assert report['credits']==point['credits'] and report['period']==point['period'];assert report['fifo_latency_cycles']==point['fifo_latency'];assert report['grid']==[point['grid']]*2
  status.update(state='passed',execution_cycles=report['execution_cycles'],wall_seconds=report['wall_seconds']);save()
 print(json.dumps(status),flush=True);sys.exit(code)
if __name__=='__main__':main()
