"""Full-run throughput and a routed-demand roofline for the saved mock model."""
from pathlib import Path
import collections,hashlib,json,sys
ROOT=Path(__file__).resolve().parents[3];HERE=Path(__file__).resolve().parent
SAVED=HERE.parent/'saved/hybrid-five-vc-c16-seq128-09375'
sys.path.insert(0,str(SAVED));from analyze_traces import lines,artifacts
from analyze_reader_events import EVENT,fields
run=Path(sys.argv[1]).resolve() if len(sys.argv)>1 else ROOT/'example/out/issue52-study/reverted_s1_c8/hybrid-five-vc-c16-length128-full'
result=json.loads((run/'result.json').read_text());assert result['status']=='PASS';report=result['report'];N=65536
assert json.loads((run/'kv-validation.json').read_text())['status']=='PASS'
reads=collections.Counter();readbytes=collections.Counter();kvout={104:[],120:[]};kvissue={104:[],120:[]};issues={104:[],120:[]};sinks=collections.Counter();sinkends=collections.Counter();link=collections.Counter();flows=collections.defaultdict(collections.Counter)
streams={t:collections.defaultdict(lambda:[0,hashlib.sha256()]) for t in ['INJ','ARR']};windowlinks=collections.Counter();windowflow=collections.defaultdict(collections.Counter);modes=collections.Counter();bits=collections.defaultdict(set);link_cycles=set();transport_times=[]
def route(sx,sy,dx,dy):
 while sx!=dx:
  d=3 if dx>sx else 2;yield (sx,sy,d);sx+=1 if dx>sx else -1
 while sy!=dy:
  d=1 if dy>sy else 0;yield (sx,sy,d);sy+=1 if dy>sy else -1
for p in sorted((run/'sim').glob('chip_*.log*')):
 for l in lines(p):
  assert not any(x in l for x in ['FATAL','ERROR Select','FAIL ']),l[:200]
  if '[READER_' in l or '[AW_' in l:
   for m in EVENT.finditer(l):
    f=fields(m[2]);fid=f.get('file_path_id');t=f.get('CC');typ=m[1]
    if typ=='READER_ISSUE':
     reads[p.stem]+=1;readbytes[p.stem]+=f['bits']/8
     if fid in kvissue:
      kvissue[fid].append(t);bits[fid].add(f['bits']);issues[fid].append([f[k] for k in ['addr','bits','st','lt','last']])
    elif typ=='READER_OUTPUT' and fid in kvout and not f.get('end',0):kvout[fid].append(t)
    elif typ=='AW_TRACE':sinks[fid]+=1
    elif typ=='AW_END':sinkends[fid]+=1
  if not l.startswith('HP ') or l.startswith('HP 0 '):continue
  v=l.split();cc=int(v[1]);typ=v[2]
  if typ not in ['INJ','ARR','LINK']:continue
  k=tuple(map(int,v[3].split(',')));tag=int(v[4]);sx,sy,sp,dx,dy,sid,ct,pid,gen=k
  assert 0<=sx<10 and 0<=dx<10 and 0<=sy<12 and 0<=dy<12,k
  if typ in streams:
   transport_times.append(cc)
   seq=int(v[5]);private=int(v[6]);r=streams[typ][k];r[0]+=1;r[1].update(seq.to_bytes(8,'little')+bytes([tag,private]))
   if typ=='INJ':
    for e in route(sx,sy,dx,dy):link[e]+=1;flows[e][str(k)]+=1
    if 10000<=cc<15000:modes[private]+=1
  elif typ=='LINK':
   assert 10000<=cc<15000
   loc,d=map(int,v[7:9]);e=(loc>>6&63,loc&63,d)
   assert e in set(route(sx,sy,dx,dy)),(e,k)
   assert (cc,e) not in link_cycles,(cc,e)
   link_cycles.add((cc,e));windowlinks[e]+=1;windowflow[e][str(k)]+=1
assert min(transport_times)>=report['start_cycle'] and max(transport_times)<=report['global_done_cycle'],(min(transport_times),max(transport_times),report['global_done_cycle'])
assert streams['INJ'].keys()==streams['ARR'].keys()
for k in streams['INJ']:
 a,b=streams['INJ'][k],streams['ARR'][k];assert a[0]==b[0] and a[1].digest()==b[1].digest(),k
assert set(sinkends)=={118,134,190} and all(v==1 for v in sinkends.values()),sinkends
for fid in kvout:assert len(kvout[fid])==N and len(kvissue[fid])==N and bits[fid]=={1024},(fid,len(kvout[fid]),bits[fid])
# Compare the full run's initial request history to its previously saved capped run.
prefix_path=HERE/'bounded-request-prefix.json'
if prefix_path.exists():
 prefix=json.loads(prefix_path.read_text())
else:
 old=ROOT/'example/out/issue52-study/reverted_s1_c8/hybrid-five-vc-c16-length128';oldissues={104:[],120:[]}
 for p in sorted((old/'sim').glob('chip_*.log*')):
  for l in lines(p):
   if '[READER_ISSUE ' not in l:continue
   for m in EVENT.finditer(l):
    f=fields(m[2]);fid=f.get('file_path_id')
    if m[1]=='READER_ISSUE' and fid in oldissues:oldissues[fid].append([f[k] for k in ['addr','bits','st','lt','last']])
 assert all(oldissues.values())
 prefix={str(fid):dict(count=len(v),sha256=hashlib.sha256(json.dumps(v).encode()).hexdigest()) for fid,v in oldissues.items()}
 prefix_path.write_text(json.dumps(prefix,indent=2)+'\n')
for fid,row in prefix.items():assert hashlib.sha256(json.dumps(issues[int(fid)][:row['count']]).encode()).hexdigest()==row['sha256']
execution=report['execution_cycles'];first=min(min(v) for v in kvout.values());last=max(max(v) for v in kvout.values());span=last-first+1
byreader={str(fid):dict(tiles=N,first_issue=min(kvissue[fid]),last_issue=max(kvissue[fid]),first_output=min(t),last_output=max(t),active_span_cycles=max(t)-min(t)+1,active_span_tiles_per_cycle=N/(max(t)-min(t)+1),whole_execution_tiles_per_cycle=N/execution) for fid,t in kvout.items()}
bins=[]
for lo in range(0,report['global_done_cycle']+1,1000):
 hi=lo+1000;c={str(fid):sum(lo<=t<hi for t in ts) for fid,ts in kvout.items()};bins.append(dict(start=lo,end=hi,counts=c,mean_tiles_per_cycle=sum(c.values())/2000))
L=link.most_common(1)[0][1];busy=json.loads((run/'reader-busy-window.json').read_text());rbusy=sum(r['rates']['output'] for r in busy['readers'])/2
critical=max(windowlinks.values());assert critical==5000
rows=lambda counts,flow,n:[dict(location=list(k),transfers=v,utilization=v/n,top_flows=dict(flow[k].most_common(6))) for k,v in counts.most_common(12)]
output=dict(status='PASS',scope='Mocked 4-bit tensor model, full counts/End/drain and endpoint sequence/tag delivery checks. No physical FLOP/s claim.',report=report,readers=byreader,busy_window=busy,common_reader_output_span=dict(first=first,last=last,cycles=span,mean_tiles_per_cycle=N/span),kv_payload=dict(bits_per_tile=1024,bytes_per_tile=128,total_tiles=2*N,total_bytes=2*N*128,busy_bytes_per_cycle=2*rbusy*128,whole_execution_bytes_per_cycle=2*N*128/execution),roofline=dict(per_reader_interface_tiles_per_cycle=1,paired_kv_interface_bytes_per_cycle=256,whole_job_interface_min_cycles=N,whole_job_interface_efficiency=N/execution,full_route_max_link_work=L,full_route_link_min_cycles=L,full_route_link_roof_tiles_per_cycle=N/L,full_route_link_efficiency=L/execution,critical_window_fixed_mix_link_roof_tiles_per_cycle=rbusy*5000/critical,critical_window_link_efficiency=critical/5000,method='Count every delivered payload/End/reference flit on its deterministic XY route. Each directed link carries at most one flit/cycle, so execution >= max link work. This is a necessary capacity bound, not an achievable schedule; it excludes control-plane and PMU neighbor/offchip traffic.'),full_route_links=rows(link,flows,execution),busy_links=rows(windowlinks,windowflow,5000),reader_requests_by_chip=dict(reads),reader_payload_bytes_by_chip=dict(readbytes),sink_data_events=dict(sinks),sink_end_events=dict(sinkends),transport=dict(first_event=min(transport_times),last_event=max(transport_times),connections=len(streams['INJ']),injections=sum(v[0] for v in streams['INJ'].values()),arrival_sequences_tags_modes_equal=True),matched_bounded_request_prefix={fid:v['count'] for fid,v in prefix.items()},timeline_1000_cycles=bins,steady_10000_70000_mean_tiles_per_cycle=sum(sum(b['counts'].values()) for b in bins if 10000<=b['start']<70000)/120000)
(HERE/'results.json').write_text(json.dumps(output,indent=2)+'\n')
print(json.dumps({k:output[k] for k in ['readers','common_reader_output_span','kv_payload','roofline','sink_data_events','sink_end_events','transport']},indent=2))
