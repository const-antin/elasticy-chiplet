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
counts=collections.Counter();tiles=collections.Counter();streams=collections.defaultdict(collections.Counter);total=0
for p in run.glob('chip_*.log'):
 with p.open('rb') as f:
  for line in f:
   if b'VC Interconnect -> CU' not in line or b'Tag_Data' not in line:continue
   m=pat.search(line)
   if not m:continue
   t,port,x,y,sid=map(int,m.groups()[:5]);typ=m[6].decode();e=lookup.get((x,y,sid,typ,port))
   if e is None or not start<=t<end:continue
   pair=tuple(e['source_chip'])+tuple(e['destination_chip']);bucket=(t-start)//1000
   counts[pair,bucket]+=1;tiles[pair,bucket]+=b'Tag_Tile' in line;streams[pair,bucket][str(e['source'])+'->'+str(e['destination'])]+=1;total+=1
best=counts.most_common(10)
print(json.dumps(dict(point=out.name,start=start,end=end,total_neighbor_data_messages=total,unique_neighbor_edges=len(lookup),ambiguous_target_keys=sum(len(v)>1 for v in keys.values()),scope='1000-cycle destination-delivery windows; data-plane messages include stream tokens; not exact boundary timestamps',best=[dict(source=list(k[0][:2]),destination=list(k[0][2:]),execution_window=[k[1]*1000,(k[1]+1)*1000],messages=n,tiles=tiles[k],messages_per_cycle=n/1000,streams=dict(streams[k])) for k,n in best]),indent=2))
