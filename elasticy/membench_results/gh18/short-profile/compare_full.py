from pathlib import Path
import json
R=Path(__file__).resolve().parents[3];GH=R/'membench_results/gh18';O=Path(__file__).resolve().parent/'cleanup/attempt2'
def load(p):
 d={}
 for f in p.rglob('results.json'):
  x=json.loads(f.read_text())
  for v in x['points']:
   assert v['payload_correctness']['status']=='passed'
   d[x['mode'],v['tiles'],x['storage_limit']]=x,v
 return d
old=load(GH/'bounded-validation/shared-input-fix/full-sweep');old.update(load(GH/'incremental-drain-cooldown/full'));old.update(load(GH/'store-cooldown-first-tile/full'))
new=load(O/'full');new.update(load(O/'short-sweep/full'));small=load(O/'small');rows=[];matches=[]
for k,(meta,p) in sorted(new.items()):
 if k in small:matches.append(dict(case=k,match=all(p[x]==small[k][1][x] for x in ['save','read'])))
 if k not in old:continue
 for phase in meta['target_ports']:
  a=old[k][1][phase]['throughput'];b=p[phase]['throughput'];rows.append(dict(mode=k[0],N=k[1],limit=k[2],phase=phase,before=a,after=b,delta=b-a))
report=dict(full_cases=len(new),compared_rates=len(rows),regressions=[r for r in rows if r['delta'] < -1e-10],small_timing_matches=matches,rows=rows)
(O/'full-comparison.json').write_text(json.dumps(report,indent=2)+'\n')
print({k:v for k,v in report.items() if k not in ['rows','small_timing_matches']})
print('Full vs small timing matches',sum(x['match'] for x in matches),'/',len(matches))
for r in rows:
 if r['mode']=='baseline' and r['N']<=4:print(r)
