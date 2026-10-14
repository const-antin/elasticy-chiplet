#!/usr/bin/env python3
"""Keep the 12-point bandwidth experiment separate from the 5-point latency experiment."""
import argparse,csv,json
from pathlib import Path
from collect_neighbor_decode_sweep import collect

def main():
 p=argparse.ArgumentParser(description=__doc__)
 p.add_argument('--bandwidth-root',type=Path,action='append',required=True)
 p.add_argument('--latency-root',type=Path,action='append',required=True)
 p.add_argument('--memory-results',type=Path)
 p.add_argument('--crosscheck-root',type=Path,help='Lagos latency-1 validation root; required for completion')
 p.add_argument('--output',type=Path,required=True)
 p.add_argument('--context',type=int,default=131072)
 p.add_argument('--require-complete',action='store_true')
 p.add_argument('--single-host',action='store_true',help='All points ran on one host; no cross-host validation is claimed')
 p.add_argument('--live-topk',action='store_true')
 a=p.parse_args()
 if a.single_host and a.crosscheck_root:p.error('--single-host and --crosscheck-root are mutually exclusive')
 bw=[dict(r,series='bandwidth',boundary_provisioning='original latency-1') for r in collect(a.bandwidth_root,a.context,True) if r['fifo_latency']==1]
 lat=[dict(r,series='pipelined_latency',boundary_provisioning='fixed for latency 16') for r in collect(a.latency_root,a.context,True) if r['grid']==8 and r['credits']==r['period']==1]
 assert len(bw)==12 and len(lat)==5
 # Original traffic measurements are keyed by point ID; only apply them to
 # the original bandwidth series, never to its distinct new latency baseline.
 measured={}
 if a.memory_results:measured={r['id']:r for r in json.loads(a.memory_results.read_text())['rows']}
 for r in bw:
  if r['status']=='passed' and r['id'] in measured:
   m=measured[r['id']];assert r['execution_cycles']==m['execution_cycles']
   r.update(total_external_read_beats=m['total_read_beats'],memory_roofline_utilization=m['full_execution_read_utilization'])
 for r in bw+lat:
  if r['status']=='passed':
   status=json.loads((Path(r['source'])/'status.json').read_text())
   if r['series']=='pipelined_latency':
    assert status.get('transport_pipeline_version')=='hop-credit-pipeline-v1'
   mpath=Path(r['source'])/'full-run-mbu.json'
   if mpath.exists():
    m=json.loads(mpath.read_text());assert r['execution_cycles']==m['execution_cycles']
    r.update(total_external_read_beats=m['total_read_beats'],memory_roofline_utilization=m['full_execution_read_utilization'])
 if a.live_topk:
  for r in bw+lat:
   if r['status']=='passed':
    audit=json.loads((Path(r['run'])/'live-topk-audit.json').read_text())
    assert audit['passed'] and audit['simulation_override'] and audit['k']==4
    r['topk_result_cycle']=audit['result_cycle']
    r['topk_selection_to_result_cycles']=audit['selection_to_result_cycles']
 rows=bw+lat;passed=sum(r['status']=='passed' for r in rows)
 baseline=next(r for r in lat if r['fifo_latency']==1)
 crosscheck={'status':'not_requested_single_host' if a.single_host else 'pending'}
 if a.crosscheck_root:
  point=a.crosscheck_root/'g8_bw1-1_lat1'
  sp=point/'status.json'; mp=point/'full-run-mbu.json'
  if sp.exists() and mp.exists() and baseline['status']=='passed' and 'total_external_read_beats' in baseline:
   st=json.loads(sp.read_text()); m=json.loads(mp.read_text())
   if st.get('state')=='passed' and st.get('transport_pipeline_version')=='hop-credit-pipeline-v1':
    match=(st.get('execution_cycles')==m['execution_cycles']==baseline['execution_cycles'] and m['total_read_beats']==baseline['total_external_read_beats'])
    crosscheck={'status':'passed' if match else 'mismatch','source':str(point),'execution_cycles':m['execution_cycles'],'total_read_beats':m['total_read_beats']}
 measured_points=sum('memory_roofline_utilization' in r for r in rows)
 summary=dict(context=a.context,passed=passed,required=17,measured_points=measured_points,cross_host_baseline=crosscheck,complete=passed==17 and measured_points==17 and (a.single_host or crosscheck['status']=='passed'),
              scope='Regular-PMU BSV control/address/timing with synthetic payloads; no numerical claim',
              router_selection='live dependency with timed simulation mask override' if a.live_topk else 'host index files',
              comparison='Two separately controlled series. Do not substitute the latency-series baseline into the bandwidth series.',points=rows)
 a.output.mkdir(parents=True,exist_ok=True)
 (a.output/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
 with (a.output/'summary.csv').open('w') as f:
  w=csv.DictWriter(f,fieldnames=list(dict.fromkeys(k for r in rows for k in r)));w.writeheader();w.writerows(rows)
 print(f'{passed}/17 valid measurements; original unpipelined latency points excluded')
 if a.require_complete and not summary['complete']:raise SystemExit(1)
if __name__=='__main__':main()
