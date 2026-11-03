import json,csv,collections
from pathlib import Path
import numpy as np
ROOT=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029');D=ROOT/'validation/attention-skew';P=ROOT/'validation/phase-skew'
for sample in sorted(D.glob('b*-*.json')):
 d=json.loads(sample.read_text());hw=Path(d['point'])/'hwsim';native=json.loads((hw/'spatial-attention-routes.json').read_text())['native_configs'];pack={g['group']:g for g in json.loads((hw/'packing-final-details.json').read_text())};mapping={};owners={};active=set();counts=collections.defaultdict(collections.Counter)
 for fn in json.loads((hw/'placement_phases.json').read_text()):
  for g in json.loads((hw/fn).read_text())['final']['groups']:
   gid=g['global_id'];cfg=native[str(gid)];mapping[g['col'],g['row'],cfg['sid'],cfg['compute_type']]=gid
   if 'local_attention' in fn:
    active.add(gid);rank=g['row']//10*8+g['col']//9;owners[gid]=rank;counts[rank][pack[gid]['template']]+=1
 volumes={}
 for row in csv.DictReader((P/(sample.stem+'-ports.csv')).open()):
  gid=mapping[int(row['x']),int(row['y']),int(row['sid']),row['type']];volumes[gid,int(row['port'])]=int(row['tiles'])+(int(row['end'])>=0)
 load=collections.defaultdict(collections.Counter);known=0
 for gid in active:
  cfg=native[str(gid)];x,y=cfg['router'];rank=owners[gid]
  for t in cfg['targets']:
   dest=t['group']
   if dest not in active or owners[dest]!=rank:continue
   n=volumes.get((dest,t['port']))
   if n is None:continue
   known+=1;xx,yy=native[str(dest)]['router'];cx,cy=x,y
   while cx!=xx:
    nx=cx+(1 if xx>cx else -1);load[rank][(cx,cy,nx,cy)]+=n;cx=nx
   while cy!=yy:
    ny=cy+(1 if yy>cy else -1);load[rank][(cx,cy,cx,ny)]+=n;cy=ny
 es=[]
 for e in d['engines']:
  rank=e['rank'];links=load[rank];peak=max(links.values());busiest=max(links,key=links.get)
  es.append(dict(rank=rank,duration=e['duration'],kv_rate=e['rate'],local_directed_peak_flits=peak,busiest_link=busiest,templates=dict(counts[rank])))
 result=dict(batch=d['batch'],overlap=d['overlap'],scope='Trace-derived tile+End demand on same-chiplet native-to-native XY routes during attention; excludes cross-chiplet routes, carried endpoints, scalar/multi-flit distinctions and temporal overlap. Diagnostic, not a proven service bound.',mapped_edges=known,packing_signatures=len({tuple(sorted(c.items())) for c in counts.values()}),duration_vs_peak_correlation=float(np.corrcoef([e['duration'] for e in es],[e['local_directed_peak_flits'] for e in es])[0,1]),engines=es)
 (D/(sample.stem+'-pressure.txt')).write_text(json.dumps(result,indent=2));print(sample.stem,'signatures',result['packing_signatures'],'corr',round(result['duration_vs_peak_correlation'],3),flush=True)
