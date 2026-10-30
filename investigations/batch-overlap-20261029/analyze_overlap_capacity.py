import json,re,collections
from pathlib import Path
root=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029')
p=root/'example/out/demand_b2_overlap1/hwsim/packing-snapshot.json.repaired.json'
v=json.loads(p.read_text());counts=collections.defaultdict(collections.Counter)
for g in v['groups']:
 nodes=g['nodes']; phases={v['identity']['phase'][i] for i in nodes};owners=set(re.findall(r'domain: 1, shard: (\d+),',' '.join(v['identity']['nodes'][i] for i in nodes)))
 if len(phases)!=1 or len(owners)!=1:continue
 owner=int(next(iter(owners)));phase=next(iter(phases));t=g['template'];ty='MMU' if t.startswith('MATMUL') else 'PMU' if t.startswith('PMU') else 'IO' if t.startswith('IO') else 'CU'
 counts[phase,owner][ty]+=1
caps={'MMU':16,'PMU':36,'IO':12,'CU':16};totals=collections.defaultdict(collections.Counter);overflow=collections.defaultdict(collections.Counter)
for (ph,o),c in counts.items():
 totals[ph].update(c)
 for t,n in c.items():overflow[ph][t]+=max(0,n-caps[t])
for ph in sorted(totals):print('phase',ph,'totals',dict(totals[ph]),'actual-capacity overflow',dict(overflow[ph]),'physical aggregate', {t:n*64 for t,n in caps.items()})
