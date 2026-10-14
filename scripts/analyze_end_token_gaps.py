import json,re,collections
from pathlib import Path
import argparse
parser=argparse.ArgumentParser(description="Measure per-input stream and per-unit End tails")
parser.add_argument('--out',type=Path,required=True);parser.add_argument('--run',type=Path,required=True);parser.add_argument('--output',type=Path,required=True)
args=parser.parse_args();b=args.out.resolve()/'hwsim';r=args.run.resolve();routes=json.loads((b/'spatial-attention-routes.json').read_text());mapping={}
for fn in json.loads((b/'placement_phases.json').read_text()):
 for g in json.loads((b/fn).read_text())['final']['groups']:
  c=routes['native_configs'][str(g['global_id'])];mapping[g['col'],g['row'],c['sid'],c['compute_type']]=(g['global_id'],fn)
pat=re.compile(r'\[CC:\s*(\d+)\].*?\[Port (\d+)\].*?to \((\d+), (\d+)\):');sid=re.compile(r'StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+)');rows={}
for p in r.glob('chip_*.log'):
 for l in p.open():
  if 'VC Interconnect -> CU' not in l:continue
  m=pat.search(l);s=sid.search(l)
  if not m or not s:continue
  t,port,x,y=map(int,m.groups());stream=int(s[1]);typ=s[2];key=(x,y,stream,typ,port);gid,phase=mapping[x,y,stream,typ]
  row=rows.setdefault(key,dict(group=gid,phase=phase,location=[x,y],sid=stream,type=typ,port=port,tiles=0))
  if 'tagged Tag_Data <tagged Tag_Tile' in l:row['last_data']=t;row.setdefault('first_data',t);row['tiles']+=1
  elif 'tagged Tag_EndToken' in l:row['end']=t
pairs=[]
for v in rows.values():
 if 'last_data'in v and 'end'in v:v['gap']=v['end']-v['last_data'];pairs.append(v)
pairs.sort(key=lambda r:r['gap'],reverse=True)
pack_path=b/'packing-final-details.json'
if not pack_path.exists():pack_path=b/'packing-details.json'
pack={g['group']:g for g in json.loads(pack_path.read_text())}
for row in pairs:
 row['operators']=[n['operator'].split('{')[0].strip() for n in pack.get(row['group'],{}).get('nodes',[])]
result=dict(scope='End minus last data arrival per physical unit input port and configuration; arrival times, not source emission or release latency.',streams=len(pairs),threshold_counts={str(n):sum(v['gap']>=n for v in pairs)for n in [10,100,500,1000,2000,5000]},top=pairs[:80],all_streams=pairs,phase_summary={ph:dict(streams=sum(v['phase']==ph for v in pairs),over1000=sum(v['phase']==ph and v['gap']>=1000 for v in pairs),max_gap=max(v['gap'] for v in pairs if v['phase']==ph),worst=next(v for v in pairs if v['phase']==ph))for ph in sorted({v['phase']for v in pairs})},missing_ends=[v for v in rows.values()if 'last_data'in v and 'end'not in v])
out=args.output;out.write_text(json.dumps(result,indent=2)+'\n');print(json.dumps({k:v for k,v in result.items()if k not in ['top','all_streams']},indent=2))
