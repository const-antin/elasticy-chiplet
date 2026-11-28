"""Audit physical fabric read admissions and final-output End timing.
No SRAM-full/idle inference and no DRAM bus-occupancy claim.
"""
import argparse,collections,hashlib,json,re
from pathlib import Path
READ=re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
WRITE=re.compile(r'\[AW_(TRACE|END) CC:(\d+) file_path_id:(\d+) tensor_shape:[^\]]*\]')

def audit(contract,report,paths,offset,bin_cycles=128):
 readers={x['file_id']:x for x in contract['readers']};writers={x['file_id']:x for x in contract['writers']}
 counts=collections.Counter();writes=collections.Counter();ends=collections.defaultdict(list)
 occupancy=collections.Counter();phase_bins=collections.Counter();read_cycles=[];hashes={}
 start=report['start_cycle'];chiplets=16
 for node,path in paths.items():
  digest=hashlib.sha256()
  with path.open('rb') as f:
   for raw in f:
    digest.update(raw);line=raw.decode('utf8',errors='strict')
    m=READ.search(line)
    if m:
     cc,fid,address,bits=map(int,m.groups());cc-=offset
     assert fid in readers,('unmapped read',fid,node,cc)
     row=readers[fid];assert row['node']==node,('read on wrong physical node',fid,node,row['node'])
     assert cc>=start,('read before start',fid,cc,start)
     counts[fid]+=1;chip=row['chiplet'];occupancy[chip,cc]+=1
     assert occupancy[chip,cc]<=1,('more than one read credit consumed per chiplet cycle',chip,cc)
     phase_bins[chip,(cc-start)//bin_cycles,row['phase_id']]+=1;read_cycles.append(cc)
    m=WRITE.search(line)
    if m:
     kind,cc,fid=m.groups();cc=int(cc)-offset;fid=int(fid)
     assert fid in writers,('unmapped writer',fid,node)
     assert writers[fid]['node']==node,('writer on wrong node',fid,node)
     assert cc>=start,('write before start',fid,cc,start)
     if kind=='END':ends[fid].append(cc)
     else:writes[fid]+=1
  hashes[str(path)]=digest.hexdigest()
 for fid,row in readers.items():assert counts[fid]==row['read_tiles'],('read count',fid,counts[fid],row['read_tiles'])
 for fid,row in writers.items():
  assert writes[fid]==row['expected_data_events'],('writer tile count',fid,writes[fid],row['expected_data_events'])
  assert len(ends[fid])==row['expected_end_events']==1,('writer End coverage',fid,ends[fid])
 final=contract['final_output_files'];assert final and len(final)==len(set(final)) and set(final)=={k for k,v in writers.items() if v['final_output']}
 finish=max(ends[fid][0] for fid in final);duration=finish-start;assert duration>0
 assert not read_cycles or max(read_cycles)<=finish,('reads after final output End',max(read_cycles),finish)
 assert report['global_done_cycle']>=finish,('hardware idle reported before final End',report['global_done_cycle'],finish)
 # A tick at the start boundary has no elapsed interval yet. Preserve explicit
 # endpoint semantics and reject a final-End-cycle read rather than silently
 # changing the denominator or hiding an off-by-one calibration issue.
 assert not read_cycles or max(read_cycles)<finish,('read at final End boundary requires timing audit',finish)
 bins=(duration+bin_cycles-1)//bin_cycles
 rows=[]
 for chip in range(chiplets):
  for b in range(bins):
   width=min(bin_cycles,duration-b*bin_cycles);phases={str(p['id']):phase_bins[chip,b,p['id']] for p in contract['phases']}
   total=sum(phases.values());assert total<=width
   rows.append(dict(chiplet=chip,first_execution_cycle=b*bin_cycles,cycles=width,reads_by_phase=phases,read_mbu_percent=100*total/width))
 return dict(scope='Physical IO read-admission utilization, denominator one tile/read credit per chiplet per cycle; not physical DRAM occupancy',start_cycle=start,final_output_end_cycle=finish,start_to_final_output_end_cycles=duration,global_idle_cycle=report['global_done_cycle'],post_output_idle_cycles=report['global_done_cycle']-finish,quiet_suffix_cycles=report.get('observed_quiet_cycles'),trace_cycle_offset=offset,read_tiles=sum(counts.values()),readers_verified=len(readers),writers_verified=len(writers),final_output_writers_verified=len(final),aggregate_read_mbu_percent=100*sum(counts.values())/(chiplets*duration),maximum_reads_per_chiplet_cycle=max(occupancy.values(),default=0),bin_cycles=bin_cycles,phase_bins=rows,log_sha256=hashes,full_address_read_once_audit='separate_required',gap_causes='separate_required')

def main():
 ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('--contract',type=Path,required=True);ap.add_argument('--run-dir',type=Path,required=True);ap.add_argument('--trace-cycle-offset',type=int,required=True,help='Measured $time/10 minus DAM worker cycle; never infer from MBU');ap.add_argument('--output',type=Path,required=True);a=ap.parse_args()
 c=json.loads(a.contract.read_text());report=json.loads((a.run_dir/'report.json').read_text());paths={i:a.run_dir/f'chip_{i}.log' for i in {x['node'] for x in c['readers']+c['writers']}}
 result=audit(c,report,paths,a.trace_cycle_offset);result['contract_sha256']=hashlib.sha256(a.contract.read_bytes()).hexdigest();a.output.write_text(json.dumps(result,indent=2)+'\n');print(json.dumps({k:v for k,v in result.items() if k not in ['phase_bins','log_sha256']},indent=2))
if __name__=='__main__':main()
