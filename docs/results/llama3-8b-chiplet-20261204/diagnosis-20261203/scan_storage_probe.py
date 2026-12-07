from pathlib import Path
import json,re,collections
b=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129');r=b/'whole-tile-placed-20261202/128/hop10/run';start=36780;out={}
for tag,needle in [('sram','ASYNC_SRAM'),('alloc','ASYNC_ALLOC'),('group','ASYNC_GROUP')]:out[tag]=[]
for line in (r/'chip_744.log').open():
 if line.startswith('ASYNC_SRAM') or line.startswith('ASYNC_ALLOC') or line.startswith('ASYNC_GROUP'):
  d=dict(re.findall(r'(\w+)=([^ ]+)',line));x=int(d['x']);y=int(d['y']);cc=int(d['cc'])-start
  if not (x==2 and y==1 or x==144 and y==85) or cc<0:continue
  tag='sram' if line.startswith('ASYNC_SRAM') else 'alloc' if line.startswith('ASYNC_ALLOC') else 'group'
  d['execution_cycle']=cc;out[tag].append(d)
 if line.startswith('MEMORY_TRAFFIC'):
  d=json.loads(line.split(' ',1)[1]);
  if d['x']==2 and d['y']==1:out['memory']=d
p=b/'diagnostic-20261203/scan-storage-128.json';p.write_text(json.dumps(out))
for tag in ['sram','alloc']:
 rows=out[tag];print(tag,'records',len(rows))
 for t in [0,1800,3000,5000,5900,6000,7000,8000,8500,9500,10000,13000,20000]:
  prior=[d for d in rows if d['execution_cycle']<=t]
  if prior:print(t,prior[-1])
print('memory',out.get('memory'));print('groups',len(out['group']))
