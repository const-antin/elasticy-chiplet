"""Measure writer/operand overlap from completed or partial DAM logs."""
import argparse,collections,json,re,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'designs'))
from design import Design
p=argparse.ArgumentParser();p.add_argument('point',type=Path);p.add_argument('--output',type=Path);a=p.parse_args()
runs=list((a.point/'hwsim/dam').glob('run-*'));assert len(runs)==1
block_m=json.loads((a.point/'invocation-manifest.json').read_text())['logical_tile_mkn'][0]
block_payloads=16384*block_m//1024
r=runs[0];design=Design.load(ROOT/'designs/monolithic-n4-4x4.json');writes=[];issues=[];nodes=[]
for i,node in enumerate(design.nodes()):
 u=node.units('MMU');assert len(u)==1
 x,y=u[0].local_x,u[0].local_y
 pat=re.compile(rf'^\[(\d+)\] RMU\[{x},{y}\] DATA_OUT: enqueued tile to output_fifos\[0\]')
 times=[]
 for line in (r/f'chip_{i}.log').open(errors='replace'):
  m=pat.match(line)
  if m and len(times)<16384:times.append(int(m[1])//10)
  m=re.match(r'^\[AW_TRACE CC:(\d+)',line)
  if m:writes.append(int(m[1]))
 issues.extend(times)
 gaps=[dict(after_payload=j+1,empty_cycles=times[j+1]-times[j]-1) for j in range(max(0,8192-16),min(len(times)-1,8192+64)) if times[j+1]-times[j]>1]
 transitions=[dict(boundary_payload=boundary,gaps=[dict(after_payload=j+1,empty_cycles=times[j+1]-times[j]-1) for j in range(max(0,boundary-16),min(len(times)-1,boundary+64)) if times[j+1]-times[j]>1]) for boundary in range(block_payloads,16384,block_payloads)]
 nodes.append(dict(node=i,block_transitions=transitions,a_payloads=len(times),halfway_cycle=times[8191] if len(times)>=8192 else None,final_payload_cycle=times[-1] if len(times)==16384 else None,halfway_gaps=gaps))
writes.sort();latest_compute=max((n['final_payload_cycle'] or 0) for n in nodes)
x=dict(run_dir=str(r),writer_tiles=len(writes),first_write=writes[0] if writes else None,last_write=writes[-1] if writes else None,all_mmu_payloads_issued=all(n['final_payload_cycle'] is not None for n in nodes),nodes=nodes,caveat='A-buffer output is an MMU issue proxy with a few cycles of pipeline lead; live logs are not simultaneous snapshots.')
if writes:
 x.update(a_payloads_after_first_write=sum(t>writes[0] for t in issues),a_progress_at_first_write=sum(t<=writes[0] for t in issues)/262144)
 if x['all_mmu_payloads_issued']:x.update(last_a_payload_cycle=latest_compute,writer_tiles_before_last_a=sum(t<latest_compute for t in writes))
if a.output:a.output.write_text(json.dumps(x,indent=2)+'\n')
print(json.dumps({k:v for k,v in x.items() if k not in ['nodes','caveat']},indent=2))
