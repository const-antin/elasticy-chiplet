"""Conservative per-IO-unit gap audit from observed hardware state.

Unknown intervals are failures of the four-state proof, never counted as full.
Counters cover IO read admissions, not PMU spill/reload traffic or DRAM occupancy.
No remaining config means all planned requests were observed and the issue engine
confirms no pending descriptor. Response/store drain is counted separately; full
output/End and address checks remain mandatory in the completion audit.
"""
import argparse,collections,json,re
from pathlib import Path
from audit_endpoint import READ
KV=re.compile(r'(\w+)=([^ ]+)')
KINDS=('loading','no_read_credit','no_remaining_config','pmu_full','unexplained')

def classify(remaining, read_now, group, reader, credit, capacity=1024, requests_exhausted=True):
 if read_now:return 'loading'
 if not remaining:return 'no_remaining_config' if requests_exhausted else 'unexplained'
 # Only an exact live-payload count proves full. Allocated pages/free_sets=0
 # alone can include reservations or pages waiting for reclamation.
 if group and group.get('occupied')==capacity:return 'pmu_full'
 if (reader and credit and reader.get('active')==1 and reader.get('remaining',0)>0
     and reader.get('pre_request_ready')==1 and credit.get('reading')==1
     and credit.get('permitted')==0):return 'no_read_credit'
 return 'unexplained'

def unknown_evidence(pending,group,reader,credit,sram,allocator=None):
 # These are observed blocking states, not a complete downstream causal chain.
 # In particular, a full request window is NOT proof of full PMU payload SRAM.
 reason='no_active_reader' if pending else 'requests_issued_load_side_not_closed'
 if reader:
  if not reader.get('active'):reason='reader_not_active'
  elif reader.get('metadata')==0:reason='reader_metadata_not_ready'
  elif reader.get('window',0)>0 and reader.get('occupied',0)>=reader['window']:reason='reader_request_window_full'
  elif not reader.get('pre_request_ready'):reason='reader_not_request_ready'
  elif not credit:reason='missing_credit_state'
  elif not credit.get('reading'):reason='engine_not_reading'
  else:reason='ready_with_credit_but_no_admission'
 elif group and group.get('active')==0 and group.get('pending')==1:
  reason='pending_load_without_active_context'
 fields={'group':(group,('active','pending','started','closed','out_active','out_prefetched','want','grant')),
         'reader':(reader,('active','metadata','occupied','window','remaining','pre_request_ready','outstanding','queued','eof')),
         'credit':(credit,('reading','permitted','read_credits')),
         'sram':(sram,('write','issue','released','free_sets','sets','setup','closed'))}
 evidence={name:{k:row[k] for k in keys if k in row} for name,(row,keys) in fields.items() if row is not None}
 if allocator is not None:evidence['allocation']=allocator
 if sram is not None and 'mapped' in sram:evidence['sram']['ring_mapped_pages']=sram['mapped'].bit_count()
 return reason,evidence

def audit(contract,paths,start,finish,offset):
 assert finish>start
 units={(u['node'],u['x'],u['y']):u for u in contract['io_units']}
 sram_units={(u['node'],u['sram_x'],u['sram_y']):key for key,u in units.items() if 'sram_x' in u}
 assert len(sram_units)==sum('sram_x' in u for u in units.values()),'aliased IO PMU allocator'
 readers={r['file_id']:r for r in contract['readers']}
 unit_files=collections.defaultdict(list)
 for f,r in readers.items():unit_files[(r['node'],r['x'],r['y'])].append(f)
 events=collections.defaultdict(lambda:collections.defaultdict(list))
 for node,path in paths.items():
  with path.open() as stream:
   for line in stream:
    m=READ.search(line)
    if m:
     raw,f,_,_=map(int,m.groups());assert f in readers,('unknown read',f)
     r=readers[f];assert r['node']==node;u=(node,r['x'],r['y']);t=raw-offset
     events[u][t].append(('read',f));events[u][t+1].append(('complete',f));continue
    tag=line.split(' ',1)[0]
    if tag not in ('ASYNC_GROUP','ASYNC_READER','ASYNC_CREDIT','ASYNC_SRAM','ASYNC_ISSUE','ASYNC_ALLOC','ASYNC_ISSUE_START'):continue
    d={k:int(v,16 if k=='mapped' else 10) for k,v in KV.findall(line.strip())};t=d['cc']-offset
    if tag=='ASYNC_GROUP':u=(node,d['x'],d['y']);assert u in units
    elif tag in ('ASYNC_SRAM','ASYNC_ALLOC'):
     u=sram_units.get((node,d['x'],d['y']))
     if u is None:continue # regular/MMU PMUs have their own independent state
    else:
     f=d['file'];r=readers.get(f)
     if r is None or r['node']!=node:continue
     # Unconfigured execution engines also report default file=0. They
     # cannot overwrite the live reader's state by sharing that default.
     if tag=='ASYNC_READER' and (d['active']!=1 or d['sid']!=r['sid']):continue
     if tag in ('ASYNC_ISSUE','ASYNC_ISSUE_START') and d['sid']!=r['sid']:raise AssertionError(('issue SID/file mismatch',node,d))
     if tag=='ASYNC_CREDIT' and d['reading']!=1:continue
     u=(node,r['x'],r['y'])
    events[u][t].append((tag,d))
 summaries=[];all_unknown=[]
 for key,u in units.items():
  ev=events[key];ev[start];ev[min(start+1,finish)];ev[finish];counts=collections.Counter();group=None;sram=None;issue=None;allocator=None;start_observation=None;rs={};cs={};totals=collections.Counter();intervals=[];state_intervals=[];reasons=collections.Counter();post_issue_drain_cycles=0
  times=sorted(t for t in ev if t<=finish)
  for i,t in enumerate(times[:-1]):
   read_now=[]
   for kind,d in ev[t]:
    if kind=='read':read_now.append(d)
    elif kind=='complete':counts[d]+=1;assert counts[d]<=readers[d]['read_tiles'],('too many reads',d)
    elif kind=='ASYNC_GROUP':group=d
    elif kind=='ASYNC_SRAM':sram=d
    elif kind=='ASYNC_ISSUE':issue=d
    elif kind=='ASYNC_ALLOC':allocator=d
    elif kind=='ASYNC_ISSUE_START':start_observation=(t,d)
    elif kind=='ASYNC_READER':rs[d['file']]=d
    elif kind=='ASYNC_CREDIT':cs[d['file']]=d
   lo=max(t,start);hi=min(times[i+1],finish)
   if hi<=lo:continue
   pending=[f for f in unit_files[key] if counts[f]<readers[f]['read_tiles']]
   current=next((f for f in pending if group and readers[f]['sid']==group['load_sid']),None)
   # Request phase may be multiple descriptors ahead of PMU store ownership.
   # Never select request state from group.load_sid when ASYNC_ISSUE exists.
   rd=rs.get(current);cr=cs.get(current)
   if issue is not None:
    current=issue['file']
    assert current in unit_files[key],('issue belongs to another physical unit',key,issue)
    rd=dict(issue,remaining=readers[current]['read_tiles']-counts[current])
    cr={'reading':issue['active'],'permitted':issue['permitted']}
   retired=not unit_files[key] or bool(group and group.get('pending')==0 and group.get('active')==0)
   exhausted=bool(issue.get('active')==0 and issue.get('pending')==0) if issue is not None else retired
   kind=classify(pending,bool(read_now),group,rd,cr,requests_exhausted=exhausted)
   # The accepted start edge has a dedicated hardware observation: the
   # running register has not changed yet and request_ready must remain false.
   # Count only that single observed edge as no credit when it explicitly
   # reports no matching grant. Never infer this from the next cycle, missing
   # records, or a page reservation. It remains in the execution denominator.
   if kind=='unexplained' and lo==start and hi==start+1 and start_observation is not None:
    observed_t,initial=start_observation
    if (observed_t==start and initial['file'] in pending and initial.get('pending')==1
        and initial.get('running')==0 and initial.get('request_ready')==0
        and initial.get('permitted')==0):kind='no_read_credit'
   if kind=='no_remaining_config' and not retired:post_issue_drain_cycles+=hi-lo
   if read_now:assert hi-lo==1 and len(read_now)==1,('read interval must be one cycle',key,t)
   totals[kind]+=hi-lo
   if state_intervals and state_intervals[-1]['state']==kind and state_intervals[-1]['end']==lo:state_intervals[-1]['end']=hi
   else:state_intervals.append(dict(start=lo,end=hi,state=kind))
   if kind=='unexplained':
    reason,evidence=unknown_evidence(pending,group,rd,cr,sram,allocator)
    reasons[reason]+=hi-lo
    row=dict(start=lo,end=hi,reason=reason,load_sid=group.get('load_sid') if group else None,occupied=group.get('occupied') if group else None,pending_files=pending,evidence=evidence)
    if intervals and all(intervals[-1][k]==row[k] for k in row if k not in ('start','end')) and intervals[-1]['end']==lo:intervals[-1]['end']=hi
    else:intervals.append(row)
  assert sum(totals.values())==finish-start,(key,totals)
  summaries.append(dict(node=u['node'],chiplet=u['chiplet'],x=u['x'],y=u['y'],cycles={k:totals[k] for k in KINDS},post_issue_drain_cycles=post_issue_drain_cycles,unexplained_reasons=dict(reasons),unexplained_intervals=intervals,state_intervals=state_intervals))
  if intervals:all_unknown.append(key)
 return dict(start_cycle=start,final_end_cycle=finish,scope=__doc__,four_state_proof_pass=not all_unknown,units_with_unexplained_gaps=len(all_unknown),units=summaries,chiplet_windows=chiplet_windows(summaries,start,finish))

def chiplet_windows(units,start,finish,bin_cycles=128):
 # A chiplet is full only if EVERY unfinished IO unit is proven full.
 # Finished units do not hide a remaining unit with an unexplained gap.
 changes=collections.defaultdict(lambda:collections.defaultdict(list));members=collections.defaultdict(set)
 for i,u in enumerate(units):
  chip=u['chiplet'];members[chip].add(i)
  for row in u['state_intervals']:changes[chip][row['start']].append((i,row['state']))
 rows=[]
 for chip,ev in changes.items():
  ev[finish];times=sorted(ev);states={};bins=collections.defaultdict(collections.Counter)
  for j,t in enumerate(times[:-1]):
   states.update(ev[t]);assert set(states)==members[chip]
   pending=[v for v in states.values() if v!='no_remaining_config']
   if 'loading' in pending:kind='loading'
   elif not pending:kind='no_remaining_config'
   elif all(v=='pmu_full' for v in pending):kind='pmu_full'
   elif all(v in ('pmu_full','no_read_credit') for v in pending):kind='no_read_credit'
   else:kind='unexplained'
   end=times[j+1];lo=t
   while lo<end:
    b=(lo-start)//bin_cycles;hi=min(end,start+(b+1)*bin_cycles)
    bins[b][kind]+=hi-lo;lo=hi
  for b,count in sorted(bins.items()):
   width=min(bin_cycles,finish-start-b*bin_cycles);assert sum(count.values())==width
   rows.append(dict(chiplet=chip,first_execution_cycle=b*bin_cycles,cycles=width,states={k:count[k] for k in KINDS}))
 return rows

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--contract',type=Path,required=True);p.add_argument('--endpoint-audit',type=Path,required=True);p.add_argument('--run-dir',type=Path,required=True);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 c=json.loads(a.contract.read_text());e=json.loads(a.endpoint_audit.read_text());paths={u['node']:a.run_dir/f"chip_{u['node']}.log" for u in c['io_units']}
 result=audit(c,paths,e['start_cycle'],e['final_output_end_cycle'],e['trace_cycle_offset']);a.output.write_text(json.dumps(result,indent=2)+'\n');print(json.dumps({k:v for k,v in result.items() if k not in ('units','scope')}))
 if not result['four_state_proof_pass']:raise SystemExit(2)
if __name__=='__main__':main()
