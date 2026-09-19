"""Check observed readiness/end transitions and associate injections with replies."""
import argparse,json
from collections import defaultdict
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('events',type=Path);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
events=[json.loads(l) for l in a.events.read_text().splitlines()]
active={};reply={};overlaps=[];missing=[];ready=[];ends=[];targets=defaultdict(set)
for e in events:
    key=(e['x'],e['y'],e['p']);k=e['kind']
    if k=='HREADY':
        if key in active:overlaps.append({'previous':active[key],'next':e})
        active[key]=e;ready.append(e)
    elif k=='HEND':
        active.pop(key,None);ends.append(e)
    elif k=='HRESPONSE':reply[key]=e
    elif k=='IN' and not e['free']:
        destination=(e['dx'],e['dy'],e['dp'],e['sid']);targets[key].add(destination)
        r=reply.get(key)
        if r is None or (r['dx'],r['dy'],r['dp'],r['sid'])!=destination:missing.append(e)
result={'readiness_grants':ready,'end_consumptions':ends,'overlapping_grants_without_end':overlaps,'data_without_matching_observed_reply':missing,'still_active':list(active.values()),'targets_per_source':[{'source':k,'destinations':[list(d) for d in sorted(v)]} for k,v in sorted(targets.items())]}
a.out.write_text(json.dumps(result,indent=2)+'\n')
print('Readiness grants:',len(ready),'end consumptions:',len(ends),'overlapping grants:',len(overlaps),'data without matching reply:',len(missing))
for t in result['targets_per_source']:print(t)
