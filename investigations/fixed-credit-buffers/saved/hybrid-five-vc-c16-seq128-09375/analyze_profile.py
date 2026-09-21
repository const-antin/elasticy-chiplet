"""Committed-event analysis of passive hybrid trace. Ordinal checks are explicit."""
from pathlib import Path
import sys,json,collections,statistics,gzip
root=Path(__file__).resolve().parents[4]; study=root/'example/out/issue52-study'
sys.path.insert(0,str(Path(__file__).resolve().parent));from analyze_traces import artifacts,lines
run=Path(sys.argv[1]) if len(sys.argv)>1 else study/'reverted_s1_c8/upstream-hybrid-native-profile-fifo-score-feedback-near'
contexts=int(sys.argv[2]) if len(sys.argv)>2 else 8
output_prefix=sys.argv[3] if len(sys.argv)>3 else 'hybrid-profile'
program=Path(json.loads((run/'runtime.json').read_text())['instructions']).parent
_,cfg,lookup=artifacts(program);by={c['gid']:c for c in cfg};ct=['ComputeType_'+s for s in ['IO','PMU','MMU','CU','MU','Stats']]
ev=collections.defaultdict(lambda:collections.defaultdict(list));links=collections.defaultdict(list);unknown=collections.Counter();keys={}; modes=collections.Counter()
for p in sorted((run/'sim').glob('chip_*.log*')):
 for l in lines(p):
  if not l.startswith('HP '):continue
  # Bluesim may invoke generated methods during time-zero initialization,
  # before reset and socket startup. These are not committed fabric events.
  if l.startswith('HP 0 '):continue
  v=l.split();t=int(v[1]);typ=v[2];k=tuple(map(int,v[3].split(',')));tag=int(v[4]);sx,sy,sp,dx,dy,sid,ctype,pid,gen=k
  candidates=[e for e in lookup.get((ct[ctype],sid,pid,dx,dy),[]) if by[e['src_gid']]['location']==[sx,sy]]
  if len(candidates)!=1:
   unknown[str(k)]+=1
   if typ=='LINK':
    loc,direction=map(int,v[7:9]);links[(loc>>6&63,loc&63,direction)].append((t,'unmapped:'+str(k),int(v[6])))
   continue
  e=candidates[0];edge=f"{e['src_gid']}->{e['dst_gid']}:{pid}"; keys[k]=edge
  if typ=='LINK':
   loc,direction=map(int,v[7:9]);links[(loc>>6&63,loc&63,direction)].append((t,edge,int(v[6])));continue
  if tag!=0:continue
  ev[edge][typ].append((t,k,int(v[5]) if len(v)>5 else None,int(v[6]) if len(v)>6 else None))
for es in ev.values():
 for esv in es.values():esv.sort()
def stat(v):
 if not v:return None
 s=sorted(v);return dict(n=len(v),mean=statistics.mean(v),min=min(v),max=max(v),p50=s[len(s)//2],p95=s[int(.95*(len(s)-1))],positive_fraction=sum(x>0 for x in v)/len(v))
rows=[];errors=[];prefix_errors=[]
for edge,es in ev.items():
 inj=es['INJ'];arr=es['ARR'];con=es['CON'];put=es['PUT'];counts={a:len(b) for a,b in es.items()};valid=len(set(counts.values()))==1
 if valid:
  valid=all(a[1:3]==b[1:3] and a[1]==c[1]==d[1] for a,b,c,d in zip(inj,arr,con,put))
 prefix_n=min(len(inj),len(arr),len(con),len(put))
 prefix_ok=all(a[1:3]==b[1:3] and a[1]==c[1]==d[1] and d[0]<=a[0]<=b[0]<=c[0] for a,b,c,d in zip(inj[:prefix_n],arr[:prefix_n],con[:prefix_n],put[:prefix_n]))
 if not prefix_ok:prefix_errors.append(edge)
 if not valid:errors.append((edge,counts))
 idx=[i for i,x in enumerate(inj) if 10000<=x[0]<15000 and i<min(len(arr),len(con),len(put))]
 if not idx:continue
 rows.append(dict(edge=edge,counts=counts,aligned=valid,prefix_aligned=prefix_ok,prefix_length=prefix_n,total_window_injections=sum(10000<=x[0]<15000 for x in inj),window_injections=len(idx),private_fraction=sum(inj[i][3] for i in idx)/len(idx),stage=stat([inj[i][0]-put[i][0] for i in idx]),transport=stat([arr[i][0]-inj[i][0] for i in idx]),destination_wait=stat([con[i][0]-arr[i][0] for i in idx]),total=stat([con[i][0]-put[i][0] for i in idx])))
def times(a,b,typ):
 x=[es[typ] for edge,es in ev.items() if edge.startswith(f'{a}->{b}:')];assert len(x)==1,(a,b);return [v[0] for v in x[0]]
join={}
try:
 a=times(128,129,'CON');out=times(129,128,'PUT');fb=times(128,129,'PUT');oper={s:times(s,129,'CON') for s in [116,125,128]};limit=min(len(out),*(len(v) for v in oper.values()));idx=[i for i,t in enumerate(a[:limit]) if 10000<=t<15000]
 for s in [116,125]:join[f'operand{s}_minus_feedback']=stat([oper[s][i]-a[i] for i in idx])
 join['last_operand_to_feedback_source_put']=stat([out[i]-max(v[i] for v in oper.values()) for i in idx])
 join['context_emission_spacing']=stat([fb[i+contexts]-fb[i] for i in idx if i+contexts<len(fb)])
 join['feedback_loop_put_to_next_feedback_operand']=stat([a[i+contexts]-out[i] for i in idx if i+contexts<len(a)])
 ret=times(129,128,'CON')
 join['feedback_select_accept_to_next_put']=stat([fb[i+contexts]-ret[i] for i in idx if i+contexts<len(fb) and i<len(ret)])
 join['feedback_return_put_to_accept']=stat([ret[i]-out[i] for i in idx if i<len(ret)])
 join['feedback_forward_put_to_accept']=stat([a[i]-fb[i] for i in idx])
 join['addend_positive_wait']=stat([max(0,oper[125][i]-a[i]) for i in idx])
 join['recurrence_identity_error']=stat([fb[i+contexts]-fb[i] - ((a[i]-fb[i])+max(0,oper[125][i]-a[i],oper[116][i]-a[i])+ (out[i]-max(v[i] for v in oper.values()))+(ret[i]-out[i])+(fb[i+contexts]-ret[i])) for i in idx if i+contexts<len(fb) and i<len(ret)])
 join['last_operand_counts']=dict(collections.Counter(','.join(str(s) for s,v in oper.items() if v[i]==max(vv[i] for vv in oper.values())) for i in idx))
except (IndexError,AssertionError) as ex:join['incomplete']=str(ex)
join127={}
try:
 a=times(126,127,'CON');out127=times(127,126,'PUT');fb127=times(126,127,'PUT');ret127=times(127,126,'CON');oper127={s:times(s,127,'CON') for s in [116,124,126]}
 limit=min(len(out127),len(ret127),len(fb127)-contexts,*(len(v) for v in oper127.values()));ii=[i for i,t in enumerate(a[:limit]) if 10000<=t<15000]
 join127['context_emission_spacing']=stat([fb127[i+contexts]-fb127[i] for i in ii])
 join127['last_operand_to_put']=stat([out127[i]-max(v[i] for v in oper127.values()) for i in ii])
 join127['selector_accept_to_put']=stat([fb127[i+contexts]-ret127[i] for i in ii])
 join127['additional_operand_wait']=stat([max(v[i] for v in oper127.values())-a[i] for i in ii])
 join127['forward_put_to_accept']=stat([a[i]-fb127[i] for i in ii])
 join127['return_put_to_accept']=stat([ret127[i]-out127[i] for i in ii])
except (IndexError,AssertionError) as ex:join127['incomplete']=str(ex)
linkrows=[]
for loc,events in links.items():
 buckets=collections.Counter((t-10000)//256 for t,_,_ in events if t<14864)
 linkrows.append(dict(location=loc,transfers=len(events),utilization=len(events)/5000,max_full_256_bucket=max(buckets.values(),default=0)/256,flows=collections.Counter(e for _,e,_ in events)))
out=dict(scope='FIFO ordinal timing; i+contexts gaps may cross invocation boundaries and are not necessarily carried-feedback latency for short trips.',contexts=contexts,run=str(run),edges=sorted(rows,key=lambda r:r['total']['mean'],reverse=True),join129=join,join127=join127,links=sorted(linkrows,key=lambda r:r['utilization'],reverse=True),alignment_errors=errors,prefix_errors=prefix_errors,unmapped_event_count=sum(unknown.values()),unmapped_keys=len(unknown))
(root/'investigations/fixed-credit-buffers'/f'{output_prefix}-critical-events.json').write_text(json.dumps({edge:{typ:[v[0] for v in vs] for typ,vs in es.items()} for edge,es in ev.items() if edge.split('->')[0] in ['116','125','126','127','128','129','122','118','117']},indent=2)+'\n')
(root/'investigations/fixed-credit-buffers'/f'{output_prefix}-analysis.json').write_text(json.dumps(out,indent=2)+'\n')
print(json.dumps({'join129':join,'toplinks':out['links'][:8],'edges':[r for r in rows if r['edge'].split('->')[0] in ['116','125','128','129','122','118','117','110','111']],'errors':errors},indent=2))
