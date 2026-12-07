from pathlib import Path
import json,re
B=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129');targets=[(64,156,2,5),(128,114,2,5),(64,164,2,7),(128,534,2,5)]
for n,node,x,y in targets:
 r=B/'whole-tile-placed-20261202'/str(n);ep=json.loads((r/'audit/endpoint.json').read_text());start=ep['start_cycle']+ep['trace_cycle_offset'];out=[]
 for line in (r/'hop10/run'/('chip_%d.log'%node)).open():
  if not line.startswith(('ASYNC_SRAM ','ASYNC_ALLOC ')):continue
  d=dict(re.findall(r'(\w+)=([^\s]+)',line))
  if int(d['x'])!=x or int(d['y'])!=y:continue
  d['cycle']=int(d['cc'])-start;d['type']=line.split(' ',1)[0];out.append(d)
 dest=B/'diagnostic-20261203'/('sram-%d-%d.json'%(n,node));dest.write_text(json.dumps(out));print(dest.name,len(out))
 for t in ([12000,13200,14000,18000] if n==64 and node==156 else [18000,19030,20000] if node==114 else [8490,8505,8990,9000] if n==64 else [5450,5461,5750,5760]):
  a=[d for d in out if d['cycle']<=t and d['type']=='ASYNC_SRAM']
  if a:print(t,a[-1])
