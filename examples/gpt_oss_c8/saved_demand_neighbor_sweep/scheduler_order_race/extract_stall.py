import re,json,collections,sys
from pathlib import Path
root=Path('example/out/neighbor_sweep_128k_demand_shared')
for point in ['g4_bw1-1_lat1','g4_bw1-2_lat1']:
 b=root/point/'hwsim'; run=next((b/'dam').glob('run-*')); n=json.loads((b/'spatial-attention-routes.json').read_text())['native_configs']; lookup={(*v['router'],v['sid'],v['compute_type']):k for k,v in n.items()}; phases={}
 for fn in json.loads((b/'placement_phases.json').read_text()):
  for g in json.loads((b/fn).read_text())['final']['groups']:phases[str(g['global_id'])]=fn
 ports={};done={};errors=[]; ar=collections.Counter();lastar=0;lastcc=0
 pat=re.compile(r'\[CC:\s*(\d+)\].*?\[Port (\d+)\].*?to \((\d+), (\d+)\).*?tagged Tag_Data <tagged (\w+).*?StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+)')
 for f in run.glob('chip_*.log'):
  for line in f.open(errors='replace'):
   m=pat.search(line)
   if m:
    cc,p,x,y,tag,sid,ct=m.groups();cc,p,x,y,sid=map(int,[cc,p,x,y,sid]);g=lookup.get((x,y,sid,ct),'?');key=f'{g}:{p}';v=ports.setdefault(key,dict(group=g,port=p,tiles=0,tokens=0,last=0,phase=phases.get(g),loc=[x,y],sid=sid,ct=ct));v['tiles' if tag=='Tag_Tile' else 'tokens']+=1;v['last']=cc;v['tail']=line.strip();lastcc=max(lastcc,cc)
   if line.startswith('DONE_DBG'):
    m=re.match(r'DONE_DBG (\w+) loc=\((\d+),(\d+)\)\s+(.*)',line.strip())
    if m:done[str(m.groups()[:3])]=m[4]
   if 'FATAL' in line or 'ERROR' in line:errors.append(line.strip()[:500])
   if '[AR_TRACE' in line:
    m=re.search(r'CC:(\d+) file_path_id:(\d+)',line)
    if m:lastar=max(lastar,int(m[1]));ar[m[2]]+=1
 print(json.dumps(dict(point=point,run=str(run),ports=ports,done=done,errors=errors,lastcc=lastcc,lastar=lastar,ar=ar)),flush=True)
