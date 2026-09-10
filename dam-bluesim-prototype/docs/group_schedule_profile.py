#!/usr/bin/env python3
import json,re,sys
from collections import Counter
from pathlib import Path
root=Path(sys.argv[1]); data=json.loads((root/'schedule-lines.json').read_text());total=data['total_samples']
groups=Counter(); details=Counter()
for e in data['lines']:
 s=e['text'];kind=e['kind']
 if 'INST_vc_interconnect' in s: g='VC interconnect'
 elif 'INST_neighbor_interconnect' in s: g='Neighbor interconnect'
 elif re.search(r'(?:INST|DEF)_mu[123]_',s): g='Meta units'
 elif re.search(r'(?:INST|DEF)_pmu1_',s):g='PMU memory engine'
 elif re.search(r'(?:INST|DEF)_(?:cu|mmu)1_',s):g='Compute engines'
 elif '_bridges_' in s:g='Endpoint bridges'
 elif 'internal_fifos_' in s or 'handshake_input_fifos_' in s:g='Unit group FIFOs'
 elif 'scheduler' in s:g='Schedulers'
 else:g='Other/unattributed'
 groups[(kind,g)]+=e['samples']
 if g=='Other/unattributed':details[re.sub(r'\d+','N',s)]+=e['samples']
result=[dict(kind=k[0],group=k[1],samples=v,percent_cpu=100*v/total) for k,v in groups.most_common()]
(root/'schedule-groups.json').write_text(json.dumps(result,indent=2))
print(json.dumps(result,indent=2))
print('OTHER',[(s,round(100*n/total,3)) for s,n in details.most_common(15)])
