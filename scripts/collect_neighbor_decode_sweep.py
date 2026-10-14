#!/usr/bin/env python3
"""Collect audited completed sweep points; missing points never become measurements."""
import argparse,csv,json
from pathlib import Path
from run_neighbor_decode_sweep import points

def collect(roots,context,extra_latencies=False):
 rows=[]
 for point in points(context,extra_latencies):
  row=dict(point,status='not_started',execution_cycles=None,wall_seconds=None)
  candidates=[root/point['id'] for root in roots if (root/point['id']).exists()]
  passed=[]
  for out in candidates:
   status_path=out/'status.json'
   if not status_path.exists():row['status']='preparing';continue
   status=json.loads(status_path.read_text());row['status']=status['state']
   if status['state']!='passed':continue
   reports=list((out/'hwsim/dam').glob('run-*/report.json'))
   if len(reports)!=1:raise ValueError(f'{out}: expected one completed run')
   report=json.loads(reports[0].read_text())
   if point['fifo_latency']>1 and (report.get('channel_depth',0)<point['fifo_latency'] or status.get('transport_pipeline_version')!='hop-credit-pipeline-v1'):
    row['status']='superseded_unpipelined_latency'
    continue
   audit=json.loads((out/'hwsim/output-completion-audit.json').read_text())
   assert audit['passed'] and audit['layer']['passed'] and audit['kv']['passed']
   assert report['grid']==[point['grid']]*2 and report['grid_n']==point['grid_n']
   assert (report['credits'],report['period'],report['fifo_latency_cycles'])==(point['credits'],point['period'],point['fifo_latency'])
   assert not report['bypass']
   assert report['execution_cycles']==audit['layer']['execution_cycles']==status['execution_cycles']
   assert Path(audit['layer']['run']).name==reports[0].parent.name
   kv=audit['kv']
   assert kv['execution_cycles']==report['execution_cycles']
   assert kv['duplicate_logical_reads']==kv['missing_logical_reads']==kv['duplicate_physical_reads']==0
   assert kv['storage_spill_write_tiles']==kv['storage_reload_read_tiles']==0
   assert kv['kv_read_window_cycles']>0
   passed.append(dict(row,status='passed',execution_cycles=report['execution_cycles'],wall_seconds=report['wall_seconds'],
       kv_read_tiles=kv['kv_reads'],spill_tiles=kv['storage_spill_write_tiles'],reload_tiles=kv['storage_reload_read_tiles'],
       useful_kv_bf16_bytes=kv['useful_bf16_equivalent_bytes'],padding_kv_bf16_bytes=kv['padding_bf16_equivalent_bytes'],
       kv_read_window_cycles=kv['kv_read_window_cycles'],
       kv_only_read_window_utilization=kv['kv_reads']/(kv['kv_read_window_cycles']*point['grid']**2),
       boundary_transfers=audit['layer']['boundary_transfers'],
       source=str(out),run=str(reports[0].parent)))
  if len(passed)>1:raise ValueError(f"Duplicate completed point {point['id']}; choose one source explicitly")
  rows.append(passed[0] if passed else row)
 return rows

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--root',type=Path,action='append',required=True);p.add_argument('--output',type=Path,required=True);p.add_argument('--context',type=int,default=131072);p.add_argument('--require-complete',action='store_true');p.add_argument('--extra-latencies',action='store_true');a=p.parse_args()
 rows=collect(a.root,a.context,a.extra_latencies);a.output.mkdir(parents=True,exist_ok=True)
 summary=dict(context=a.context,complete=all(r['status']=='passed' for r in rows),passed=sum(r['status']=='passed' for r in rows),required=len(rows),points=rows)
 (a.output/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
 fields=list(dict.fromkeys(k for r in rows for k in r))
 with (a.output/'summary.csv').open('w') as f:
  w=csv.DictWriter(f,fieldnames=fields);w.writeheader();w.writerows(rows)
 if summary['passed']:
  import matplotlib
  matplotlib.use('Agg')
  import matplotlib.pyplot as plt
  fig,axes=plt.subplots(1,2,figsize=(12,4.6))
  for grid in (2,4,8):
   subset=sorted([r for r in rows if r['grid']==grid and r['fifo_latency']==1],key=lambda r:r['credits']/r['period'])
   x=[r['credits']/r['period'] for r in subset];y=[r['execution_cycles'] or float('nan') for r in subset]
   axes[0].plot(x,y,'o-',label=f'{grid}×{grid}')
  axes[0].set(xlabel='Configured tiles/cycle per NSEW direction',ylabel='Full-layer execution cycles',xscale='log');axes[0].set_xticks([.128,.25,.5,1],['0.128','0.25','0.5','1']);axes[0].minorticks_off();axes[0].legend();axes[0].grid(alpha=.2)
  lat=[r for r in rows if r['grid']==8 and r['credits']==r['period']==1 and r['status']=='passed']
  axes[1].bar([str(r['fifo_latency']) for r in lat],[r['execution_cycles'] for r in lat],color='#328991')
  axes[1].set(xlabel='DAM FIFO latency (cycles)',ylabel='Full-layer execution cycles',title='8×8 at 1 tile/cycle/direction')
  fig.suptitle(f'Neighbor GPT-OSS decode · context {a.context:,} · {summary["passed"]}/{len(rows)} points complete')
  fig.text(.02,.01,'Regular-PMU BSV timing with synthetic payloads; Transport semantics vary by run manifest; superseded unpipelined latency measurements must not be used.',fontsize=9)
  fig.tight_layout(rect=(0,.04,1,.93));fig.savefig(a.output/'sweep.png',dpi=170)
 print(f'{summary["passed"]}/{summary["required"]} completed and audited')
 if a.require_complete and not summary['complete']:raise SystemExit(1)
if __name__=='__main__':main()
