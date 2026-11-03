import json,csv
from pathlib import Path
R=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029');P=R/'example/out/baseline_batch_sweep_v3/b16_overlap0/g8_bw1-1_lat1/hwsim';native=json.loads((P/'spatial-attention-routes.json').read_text())['native_configs'];pack={g['group']:g for g in json.loads((P/'packing-final-details.json').read_text())};mapping={};active=set()
for fn in json.loads((P/'placement_phases.json').read_text()):
 for g in json.loads((P/fn).read_text())['final']['groups']:
  gid=g['global_id'];c=native[str(gid)];mapping[g['col'],g['row'],c['sid'],c['compute_type']]=gid
  if 'local_attention' in fn and g['owner']['shard']==52:active.add(gid)
vol={}
for v in csv.DictReader((R/'validation/phase-skew/b16-baseline-ports.csv').open()):vol[mapping[int(v['x']),int(v['y']),int(v['sid']),v['type']],int(v['port'])]=int(v['tiles'])+(int(v['end'])>=0)
hot=(42,65,43,65);rows=[]
for gid in active:
 c=native[str(gid)]
 for t in c['targets']:
  if t['group'] not in active:continue
  dst=t['group'];x,y=c['router'];xx,yy=native[str(dst)]['router'];edges=[]
  while x!=xx:nx=x+(1 if xx>x else -1);edges.append((x,y,nx,y));x=nx
  while y!=yy:ny=y+(1 if yy>y else -1);edges.append((x,y,x,ny));y=ny
  if hot in edges:rows.append(dict(src=gid,dst=dst,port=t['port'],flits=vol.get((dst,t['port']),0),src_template=pack[gid]['template'],dst_template=pack[dst]['template'],src_ops=[n['operator'].split('{')[0].strip() for n in pack[gid]['nodes']],dst_ops=[n['operator'].split('{')[0].strip() for n in pack[dst]['nodes']]))
rows.sort(key=lambda x:x['flits'],reverse=True);print(json.dumps(rows,indent=2));(R/'validation/attention-skew/b16-baseline-hot-link.json').write_text(json.dumps(rows,indent=2))
