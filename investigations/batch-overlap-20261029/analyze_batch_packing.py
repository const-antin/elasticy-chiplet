import json,re,collections
from pathlib import Path
root=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029')
groups=json.loads((root/'example/out/compact_b2_overlap0/hwsim/packing-final-details.json').read_text())
log=(root/'validation/compact-b2-overlap0-place.log').read_text()
carried_ids=set(map(int,re.findall(r'\[boundary-reuse\] buffer node=(\d+) context=0',log)))
native=collections.defaultdict(collections.Counter);carry=collections.defaultdict(collections.Counter)
for g in groups:
 owners=set(re.findall(r'domain: 1, shard: (\d+),', ' '.join(n['operator'] for n in g['nodes'])))
 if len(owners)!=1:continue
 owner=int(next(iter(owners)))
 typ=g['template'];ty='MMU' if typ.startswith('MATMUL') else 'IO' if typ.startswith('IO') else 'PMU' if typ.startswith('PMU') else 'CU'
 if g['context']==2:native[owner][ty]+=1
 if g['context']==0 and any(n['id'] in carried_ids for n in g['nodes']):carry[owner][ty]+=1
print('Owner | native attention MMU / PMU | carried MMU / PMU in failed layout')
for o in sorted(carry):print(o,dict(native[o]),dict(carry[o]))
print('Native maxima', {t:max(c[t] for c in native.values()) for t in ['MMU','PMU','IO','CU']})
