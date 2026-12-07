from pathlib import Path
import json,collections,re
B=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129');D=B/'diagnostic-20261203';R=D/'256-bounded'
c=json.loads((R/'runtime.json').read_text());s=json.loads((R/'incomplete.json').read_text());events=json.loads((R/'profile-cycles.json').read_text())['events'];inc=collections.defaultdict(list);out=collections.defaultdict(list)
for j,l in enumerate(c['links']):
 d=dict(l,edge=j,occupancy=s['occupancy'][j],head=s['channel_heads'][j]);out[l['source']].append(d);inc[l['target']].append(d)
def node(i):
 n=c['nodes'][i];ev=events[i]
 return dict(index=i,id=n['id'],kind=n['kind'],phase=n.get('phase'),chiplet=n.get('chiplet'),descriptor=n.get('descriptor'),sent=s['sent'][i],received=s['received'][i],ports=[dict(count=len(v),first=v[0] if v else None,last=v[-1] if v else None,ii=(v[-1]-v[0])/(len(v)-1) if len(v)>1 else None) for v in ev],incoming=inc[i],outgoing=out[i])
# Trace blocked weight stream downstream and its activation predecessors.
seed=[6346,158528,133476,133477,133475,133436,133338];q=[(i,0) for i in seed];seen=set()
while q:
 i,dep=q.pop(0)
 if i in seen or dep>4:continue
 seen.add(i)
 for l in inc[i]+out[i]:
  j=l['source'] if l['target']==i else l['target'];q.append((j,dep+1))
rows=[node(i) for i in sorted(seen)];(D/'256-dump-analysis.json').write_text(json.dumps(dict(cycles=s['cycles'],queued=sum(s['occupancy']),rows=rows)))
for i in seed:
 d=node(i);print(i,d['id'],d['kind'],'in',[(l['source'],l['target_port'],l['occupancy']) for l in inc[i]],'out',[(l['target'],l['source_port'],l['occupancy']) for l in out[i]],'ports',[(p,v['count'],v['last']) for p,v in enumerate(d['ports']) if v['count']])
print('QUEUED',sum(s['occupancy']),'last transfer',max(max(v) for ev in events for v in ev if v))
for i in [158528,133475]:
 p=R/('node-%d-%s.log'%(i,c['nodes'][i]['kind']));print(p.name,p.read_text()[-3000:])
