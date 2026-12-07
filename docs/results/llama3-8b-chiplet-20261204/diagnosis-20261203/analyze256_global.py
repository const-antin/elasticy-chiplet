from pathlib import Path
import json,collections
B=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129');D=B/'diagnostic-20261203';R=D/'256-bounded'
c=json.loads((R/'runtime.json').read_text());s=json.loads((R/'incomplete.json').read_text());ev=json.loads((R/'profile-cycles.json').read_text())['events'];N=len(c['nodes']);ins=[[] for _ in range(N)];outs=[[] for _ in range(N)]
for j,l in enumerate(c['links']):ins[l['target']].append(j);outs[l['source']].append(j)
def compact(i):
 n=c['nodes'][i]
 def edge(j):
  l=c['links'][j];h=s['channel_heads'][j]
  return dict(edge=j,source=l['source'],target=l['target'],sp=l['source_port'],tp=l['target_port'],count=s['occupancy'][j],depth=l.get('depth',c['depth']),head_nonzero=[(k,v) for k,v in enumerate(h) if v] if h else None)
 return dict(index=i,id=n['id'],kind=n['kind'],phase=n.get('phase'),chiplet=n.get('chiplet'),descriptor=n.get('descriptor'),ports=[dict(count=len(v),first=v[0] if v else None,last=v[-1] if v else None) for v in ev[i]],incoming=[edge(j) for j in ins[i]],outgoing=[edge(j) for j in outs[i]])
summary=collections.defaultdict(collections.Counter);front=[];full_nodes=[];waiting=[set() for _ in range(N)];rev=[set() for _ in range(N)]
for i,n in enumerate(c['nodes']):
 key=(n.get('phase'),n['kind']);ss=summary[key];ss['nodes']+=1;ss['received']+=s['received'][i];ss['sent']+=s['sent'][i];ss['queued_in']+=sum(s['occupancy'][j] for j in ins[i]);ss['never_received']+=bool(ins[i]) and s['received'][i]==0
 nonempty=[j for j in ins[i] if s['occupancy'][j]];empty=[j for j in ins[i] if not s['occupancy'][j]];full=[j for j in outs[i] if s['occupancy'][j]>=c['links'][j].get('depth',c['depth'])]
 last=max([v[-1] for v in ev[i] if v],default=-1)
 if nonempty and not full and last<s['cycles']-200:front.append(i)
 if full:full_nodes.append(i)
 if nonempty or full:
  for j in empty:waiting[i].add(c['links'][j]['source'])
  for j in full:waiting[i].add(c['links'][j]['target'])
 for k in waiting[i]:rev[k].add(i)
# Candidate wait cycles only: empty input and full output dependencies do not establish
# which input an operator currently requires. Retain candidates for native replay.
seen=set();order=[]
for root in range(N):
 if root in seen:continue
 stack=[(root,False)]
 while stack:
  v,done=stack.pop()
  if done:order.append(v);continue
  if v in seen:continue
  seen.add(v);stack.append((v,True));stack.extend((k,False) for k in waiting[v] if k not in seen)
seen=set();components=[]
for root in reversed(order):
 if root in seen:continue
 q=[root];part=[];seen.add(root)
 while q:
  v=q.pop();part.append(v)
  for k in rev[v]:
   if k not in seen:seen.add(k);q.append(k)
 if len(part)>1:components.append(part)
components.sort(key=lambda x:(min(c['nodes'][i].get('phase') or 0 for i in x),-len(x)))
output=dict(cycles=s['cycles'],last_transfer=max(v[-1] for e in ev for v in e if v),queued=sum(s['occupancy']),frontier_count=len(front),frontier_counts=dict(collections.Counter(str((c['nodes'][i].get('phase'),c['nodes'][i]['kind'])) for i in front)),phase_kind=[dict(phase=k[0],kind=k[1],**v) for k,v in sorted(summary.items(),key=lambda x:str(x[0]))],candidate_wait_components=[dict(size=len(x),phases=dict(collections.Counter(str(c['nodes'][i].get('phase')) for i in x)),nodes=x) for x in components],frontier=[compact(i) for i in front])
(D/'256-global-analysis.json').write_text(json.dumps(output))
print('LAST',output['last_transfer'],'QUEUED',output['queued'],'frontier',len(front),'candidate SCCs',len(components));print('FRONTIER',output['frontier_counts'])
for part in components[:10]:print('SCC',len(part),collections.Counter(c['nodes'][i].get('phase') for i in part),part[:20])
for i in sorted(front,key=lambda i:(c['nodes'][i].get('phase') or 0,i))[:35]:
 x=compact(i);print('FRONT',i,x['id'],x['kind'],x['phase'],[(p,z['count'],z['last']) for p,z in enumerate(x['ports']) if z['count']], 'IN',[(z['source'],z['tp'],z['count']) for z in x['incoming']],'OUT',[(z['target'],z['sp'],z['count']) for z in x['outgoing']])
