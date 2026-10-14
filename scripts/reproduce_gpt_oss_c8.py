#!/usr/bin/env python3
"""Replay the audited C8 program, or regenerate it from the committed source."""
import argparse, hashlib, json, os, shutil, subprocess, sys, tarfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
FIXTURE=ROOT/'examples/gpt_oss_c8'
ENV=dict(GPT_OSS_FULL='1',GPT_OSS_CONTEXT='2048',GPT_OSS_LAYER_INDEX='1',GPT_OSS_TP='64',GPT_OSS_EP='1',GPT_OSS_PHASED='1',GPT_OSS_ATTENTION='flashdecode',GPT_OSS_LOCAL_CHUNKS='8',GPT_OSS_HEAD_PARALLEL='8',GPT_OSS_SEQUENCE_PARALLEL='8',GPT_OSS_FEEDBACK_BUFFER='1',GPT_OSS_BALANCED_OUTPUT='1',HWSIM_CHIPLET_MODE='1',HWSIM_CHIPLET_GRID_X='8',HWSIM_CHIPLET_GRID_Y='8',HWSIM_CHIPLET_GRID_N='4',HWSIM_INTERCHIP_TRAFFIC_COST='5',HWSIM_CHIPLET_ANNEAL_MODE='two_stage',HWSIM_ANNEAL_ITERS='5000',HWSIM_PACK_ITERS='40000',HWSIM_PACK_REPAIR_INCUMBENT='1',HWSIM_NO_UPSTREAM_BARRIER_SPLICE='1',HWSIM_PASSTHROUGH_PHASE_TILES='{"1":64}',HWSIM_IO_PREFETCH_TILES='512',HWSIM_IO_PREFETCH_CONTEXT_TILES='{"2":8}',HWSIM_PLACER_SEED='42',HWSIM_PACK_SEED='42',HWSIM_DUMP_PACKING_DETAILS='1',HWSIM_PACK_OWNER_RESERVATIONS='{"1":{"PMU":2,"MMU":1}}',HWSIM_REUSE_BOUNDARY_PMU_SLOTS='1',DAM_TRANSPORT_MODE='hybrid',DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1',DAM_PROGRESS='1',PYTHONDONTWRITEBYTECODE='1')
def command(*args): subprocess.run([str(a)for a in args],cwd=ROOT,check=True)
def main():
 p=argparse.ArgumentParser(description=__doc__)
 p.add_argument('stage',choices=['prepare','compile','regenerate','place','encode','hardware','dfsim','analyze'])
 p.add_argument('--out',type=Path,default=ROOT/'example/out/gpt_oss_c8_replay')
 p.add_argument('--pnr',type=Path,default=ROOT/'hwsim/target/release/pnr')
 p.add_argument('--context',type=int,default=2048)
 p.add_argument('--grid',type=int,choices=[2,4,8],default=8)
 p.add_argument('--grid-n',type=int,default=4)
 p.add_argument('--link-credits',type=int,default=1)
 p.add_argument('--link-period',type=int,default=1)
 p.add_argument('--fifo-latency',type=int,choices=[1,2,4,8,16],default=1)
 p.add_argument('--batch-local-projections',action='store_true')
 p.add_argument('--live-topk',action='store_true')
 p.add_argument('--topk-simulation-override',action='store_true',help='Time real TopK dependency/selection cycles, then use a reference mask for synthetic payloads')
 p.add_argument('--head-parallel',type=int,choices=[1,2,4,8])
 p.add_argument('--reduction-topology',choices=['tree','linear'],default='tree')
 p.add_argument('--neighbor-collectives',action='store_true',help='Own all layer operations and enforce row/column neighbor streams in the final native link audit')
 p.add_argument('--pack-iters',type=int,default=40000)
 p.add_argument('--encoder-jobs',type=int,default=int(os.environ.get('DAM_BUILD_JOBS','3')),help='Parallel encoder chunks; defaults to DAM_BUILD_JOBS or 3')
 p.add_argument('--owner-reservations',default=ENV['HWSIM_PACK_OWNER_RESERVATIONS'])
 p.add_argument('--phase-owner-reservations',default='{}',help='Additional per-context, per-domain headroom, e.g. {"2":{"1":{"IO":1}}}')
 p.add_argument('--bounded-streaming',action='store_true',help='Audit the block-first KV stream with accepted address traces')
 p.add_argument('--run',type=Path);p.add_argument('--timeout',type=int,default=14400)
 a=p.parse_args();out=a.out.resolve();hw=out/'hwsim';step=out/'step'
 os.environ.update(ENV);os.environ['PYTHON']=sys.executable
 os.environ['DAM_FIFO_LATENCY_CYCLES']=str(a.fifo_latency)
 hp=a.head_parallel or a.grid
 if a.grid*a.grid%hp:p.error('head partitions must divide chiplet count')
 os.environ.update(HWSIM_CHIPLET_GRID_X=str(a.grid),HWSIM_CHIPLET_GRID_Y=str(a.grid),HWSIM_CHIPLET_GRID_N=str(a.grid_n),GPT_OSS_TP=str(a.grid*a.grid),GPT_OSS_HEAD_PARALLEL=str(hp),GPT_OSS_SEQUENCE_PARALLEL=str(a.grid*a.grid//hp))
 os.environ['GPT_OSS_BATCH_LOCAL_PROJECTIONS']=str(int(a.batch_local_projections))
 if a.topk_simulation_override and not a.live_topk:p.error('top-k simulation override requires --live-topk')
 os.environ['GPT_OSS_LIVE_TOPK']=str(int(a.live_topk))
 os.environ['GPT_OSS_TOPK_SIM_OVERRIDE']=str(int(a.topk_simulation_override))
 os.environ['GPT_OSS_CONTEXT']=str(a.context)
 os.environ['GPT_OSS_REDUCTION_TOPOLOGY']=a.reduction_topology
 os.environ.update(GPT_OSS_NEIGHBOR_COLLECTIVES=str(int(a.neighbor_collectives)),HWSIM_NEIGHBOR_STREAMS=str(int(a.neighbor_collectives)))
 if a.neighbor_collectives:
  if a.reduction_topology!='linear':p.error('neighbor collectives require --reduction-topology linear')
 os.environ['HWSIM_PACK_ITERS']=str(a.pack_iters)
 os.environ['HWSIM_PACK_OWNER_RESERVATIONS']=a.owner_reservations
 os.environ['HWSIM_PACK_PHASE_OWNER_RESERVATIONS']=a.phase_owner_reservations
 if a.bounded_streaming:os.environ['DAM_TRACE_MEMORY_ADDRESSES']='1'
 paths=[ROOT/'step_tl/src/proto',ROOT/'step_tl/src',ROOT/'step_tl']
 sys.path[:0]=list(map(str,paths));os.environ['PYTHONPATH']=os.pathsep.join(map(str,paths))+os.pathsep+os.environ.get('PYTHONPATH','')
 if a.stage=='prepare':
  if out.exists() and any(out.iterdir()):p.error('prepare requires an empty output directory')
  out.mkdir(parents=True,exist_ok=True)
  with tarfile.open(FIXTURE/'placed-program.tar.gz')as t:
   for m in t.getmembers():
    if not m.isfile() or not (out/m.name).resolve().is_relative_to(out):raise ValueError('unsafe fixture member')
   t.extractall(out)
  for name,digest in json.loads((FIXTURE/'files.sha256.json').read_text()).items():
   if hashlib.sha256((out/name).read_bytes()).hexdigest()!=digest:raise ValueError('fixture hash mismatch: '+name)
  print('Verified exact placed program and metadata:',out)
 elif a.stage in ('compile','regenerate','place'):
  if a.stage in ('compile','regenerate'):
   if out.exists() and any(out.iterdir()):p.error('regenerate requires a fresh output directory')
   import utils.draw_graph
   utils.draw_graph.save_graph_format=lambda *args,**kwargs:None
   import build_and_simulate
   build_and_simulate.compile_program('gpt_oss_layer',out,42)
  hw.mkdir(parents=True,exist_ok=True)
  (hw/'reproduction-config.json').write_text(json.dumps(dict(context=a.context,reduction_topology=a.reduction_topology,neighbor_collectives=a.neighbor_collectives,bounded_streaming=a.bounded_streaming,environment={k:os.environ[k] for k in [*ENV,'GPT_OSS_LIVE_TOPK','GPT_OSS_TOPK_SIM_OVERRIDE','HWSIM_PACK_PHASE_OWNER_RESERVATIONS','GPT_OSS_REDUCTION_TOPOLOGY','GPT_OSS_NEIGHBOR_COLLECTIVES','HWSIM_NEIGHBOR_STREAMS','GPT_OSS_BATCH_LOCAL_PROJECTIONS']},pack_iters=a.pack_iters),indent=2)+'\n')
  if a.stage=='compile':return
  os.environ['HWSIM_PACK_SOURCE_PB']=str(step/'gpt_oss_layer.pb');os.environ['HWSIM_PACK_SNAPSHOT_OUT']=str(hw/'packing-snapshot.json')
  command(a.pnr.resolve(),'--pb',step/'gpt_oss_layer.pb','--out-dir',hw)
  command(sys.executable,ROOT/'scripts/spatial_attention_routes.py','--manifest',step/'gpt_oss_layer_manifest.json','--placement-dir',hw,'--output',hw/'spatial-attention-routes.json','--require-local-buffers')
  if a.neighbor_collectives:
   command(sys.executable,ROOT/'scripts/audit_chiplet_links.py','--out',out,'--output',hw/'native-link-audit.json','--require-neighbors')
 elif a.stage=='encode':
  import emit_dfsim_reader_hex
  if a.bounded_streaming:
   from audit_bounded_attention import audit_generated
   (hw/'generated-address-audit.json').write_text(json.dumps(audit_generated(out),indent=2)+'\n')
  for spec in json.loads((step/'dfsim_reader_hex_plan.json').read_text()):
   if spec['reader_kind']in ('metadata_gen','select_gen'):emit_dfsim_reader_hex._emit_spec(step,spec,random_readers=False,random_seed=42)
  command(sys.executable,ROOT/'scripts/encode_packed_chunks.py','--packed',hw/'graph/PackedConfigs.bsv','--out-dir',hw/'encoder','--bsc-defs',f'-D CHIPLET_SYSTEM -D CHIPLET_GRID_X={a.grid} -D CHIPLET_GRID_Y={a.grid} -D CHIPLET_GRID_N={a.grid_n} -D SIM_SCALAR_BITS=1','--jobs',str(a.encoder_jobs))
  shutil.copy2(hw/'encoder/instructions.hex',step/'instructions.hex.encoded')
  image=(hw/'encoder/instructions.hex').read_bytes()
  (hw/'encoder-comparison.json').write_text(json.dumps(dict(instructions=int(image.splitlines()[0],16),sha256=hashlib.sha256(image).hexdigest(),packed_source_sha256=hashlib.sha256((hw/'graph/PackedConfigs.bsv').read_bytes()).hexdigest(),backend='BSC constant pack',bit_exact_match=None),indent=2)+'\n')
 elif a.stage=='hardware':
  import dam_backend,run_flow
  from check_spatial_attention_bluesim import check
  before=set((hw/'dam').glob('run-*'))
  ok,log=dam_backend.run(out,run_flow.ChipletConfig(grid_x=a.grid,grid_y=a.grid,grid_n=a.grid_n,separate=True,credits=a.link_credits,period=a.link_period),repo_root=ROOT,max_cycles=1000000,timeout_secs=a.timeout,scalar_bits=1,opt_level=2,cache_memory=False)
  runs=set((hw/'dam').glob('run-*'))-before
  if not ok or len(runs)!=1:raise RuntimeError(f'hardware did not complete; inspect {log}')
  run=runs.pop()
  if a.bounded_streaming:
   from check_gpt_oss_bluesim import check as check_layer
   from audit_bounded_attention import audit as check_kv
   layer=check_layer(out,run,expected_context=a.context,expected_grid=a.grid,expected_grid_n=a.grid_n)
   kv=check_kv(out,run)
   (run/'bounded-attention-audit.json').write_text(json.dumps(kv,indent=2)+'\n')
   audit=dict(passed=True,layer=layer,kv=kv)
  else:audit=check(out,run)
  (hw/'output-completion-audit.json').write_text(json.dumps(audit,indent=2)+'\n')
  print('PASS',run,'execution cycles',audit['layer']['execution_cycles'])
 elif a.stage=='dfsim':
  trace=hw/'dfsim_trace.jsonl'
  if trace.exists():p.error('dfsim requires a fresh trace; use a separate prepared output directory')
  os.environ.update(HWSIM_DF_TRACE='jsonl',HWSIM_DF_TRACE_FILE=str(trace),HWSIM_DF_GRAPH_JSON=str(hw/'dfsim_graph.json'),HWSIM_DF_SIM_TIMEOUT_SECS='600')
  with (hw/'dfsim.log').open('w')as log:subprocess.run([str(a.pnr.resolve()),'--pb',str(step/'gpt_oss_layer.pb'),'--out-dir',str(hw),'--dfsim-only'],cwd=ROOT,stdout=log,stderr=subprocess.STDOUT,check=True)
  print('Simulator finished; inspect dfsim.log. Strict checker currently has an inactive passthrough token-loop trace mismatch; see README. This is not a numerical pass.')
 elif a.stage=='analyze':
  if not a.run:p.error('analyze requires --run pointing to the completed DAM run')
  dest=out/'analysis';dest.mkdir(exist_ok=True)
  command(sys.executable,ROOT/'scripts/analyze_gpt_oss_delays.py','--out',out,'--run',a.run.resolve(),'--output-dir',dest)
  command(sys.executable,ROOT/'scripts/analyze_end_token_gaps.py','--out',out,'--run',a.run.resolve(),'--output',dest/'end-token-gaps.json')
  command(sys.executable,ROOT/'scripts/analyze_flashdecode_tail.py','--out',out,'--run',a.run.resolve(),'--output-dir',dest)
  command(sys.executable,ROOT/'scripts/plot_gpt_oss_delays.py','--output-dir',dest)
if __name__=='__main__':main()
