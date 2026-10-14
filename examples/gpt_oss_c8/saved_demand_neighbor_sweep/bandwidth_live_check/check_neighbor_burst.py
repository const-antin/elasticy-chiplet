import json,re,collections,sys
from pathlib import Path
out=Path(sys.argv[1]);h=out/'hwsim';run=next((h/'dam').glob('run-*'));routes=json.loads((h/'spatial-attention-routes.json').read_text());native=routes['native_configs'];loc={}
for phase in json.loads((h/'placement_phases.json').read_text()):
 for g in json.loads((h/phase).read_text())['final']['groups']:
  c=native[str(g['global_id'])];loc[g['global_id']]=(g['col'],g['row'],c['sid'],c['compute_type'])
edges=json.loads((h/'native-link-audit.json').read_text())['edges'];keys=collections.defaultdict(list)
for e in edges:
 keys[loc[e['destination']]+(e['target_port'],)].append(e)
lookup={k:v[0] for k,v in keys.items() if len(v)==1 and v[0]['distance']==1}
pat=re.compile(rb'\[CC:\s*(\d+)\] VC Interconnect -> CU \[Port\s+(\d+)\].*?to \((\d+), (\d+)\).*?StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+)')
s=re.findall(r'DAM_PROGRESS cycle=(\d+) start_cycle=(\d+)',(run/'driver.log').read_text());end,start=map(int,s[-1]);end=start+((end-start)//1000)*1000
chosen=next(e for e in edges if e['source']==1554 and e['destination']==1562)
k=loc[1562]+(chosen['target_port'],);timestamps=[]
cfg=json.loads((run/'runtime-config.json').read_text());idx=next(i for i,n in enumerate(cfg['nodes']) if [n['x']//n['width'],n['y']//n['height']]==chosen['destination_chip'])
with (run/f'chip_{idx}.log').open('rb') as f:
 for line in f:
  if b'VC Interconnect -> CU' not in line or b'Tag_Tile' not in line:continue
  m=pat.search(line)
  if not m:continue
  t,port,x,y,sid=map(int,m.groups()[:5]);typ=m[6].decode()
  if (x,y,sid,typ,port)==k:timestamps.append(t)
  if t>end:break
print(json.dumps(dict(point=out.name,source=chosen['source_chip'],destination=chosen['destination_chip'],stream='1554->1562',tiles=len(timestamps),first=timestamps[0]-start,last=timestamps[-1]-start,span=timestamps[-1]-timestamps[0]+1,rate=len(timestamps)/(timestamps[-1]-timestamps[0]+1),gaps=dict(collections.Counter(b-a for a,b in zip(timestamps,timestamps[1:])))),indent=2))
