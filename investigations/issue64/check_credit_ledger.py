"""Check the actual per-IU counter recurrence, including same-cycle returns.

This verifies the trace, not a universal protocol bound. Each IU starts at14;
put_credit writes CReg[0], admission reads/writes CReg[1]. CreditCount is4bits.
"""
import argparse
from collections import defaultdict,Counter
import json
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('events',type=Path);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
groups=defaultdict(list)
for line in a.events.read_text().splitlines():
    e=json.loads(line)
    if e['kind'] in ('IN','CREDIT'):groups[e['t'],(e['x'],e['y'],e['p'])].append(e)
credit=defaultdict(lambda:14);issues=[];above=[];counts=defaultdict(Counter)
for (t,source),events in sorted(groups.items()):
    for e in sorted(events,key=lambda e:0 if e['kind']=='CREDIT' else 1):
        if e['credit']!=credit[source]:issues.append({'source':source,'expected':credit[source],'event':e})
        if e['kind']=='CREDIT':
            counts[source]['returned']+=1
            if e['accepted']:
                counts[source]['accepted_returns']+=1
                credit[source]=(credit[source]+1)%16
                if credit[source]>14:above.append({'source':source,'event':e,'after':credit[source]})
            else:counts[source]['ignored_returns']+=1
        else:
            if e['relevant']:
                counts[source]['spent']+=1
                if e['reset']:
                    credit[source]=13;counts[source]['resets']+=1
                else:credit[source]=(credit[source]-1)%16
            elif not e['free']:counts[source]['exempt_data']+=1
result={'recurrence_errors':issues,'counter_above_initial':above,'sources':[{'source':s,'final_counter':credit[s],**counts[s]} for s in sorted(credit)]}
a.out.write_text(json.dumps(result,indent=2)+'\n')
print('Counter recurrence errors:',len(issues))
print('Counter increments above14:',len(above))
for s in result['sources']:
    if s.get('resets') or s.get('exempt_data'):print(s)
