"""Summarize passive I64 events; preserve event histories for causal inspection."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re

p = argparse.ArgumentParser()
p.add_argument('run_dir', type=Path)
p.add_argument('--out', type=Path, required=True)
a = p.parse_args()
events = []
for log in sorted(a.run_dir.glob('chip_*.log')):
    for line_no, line in enumerate(log.open(errors='replace'), 1):
        m = re.search(r'I64 (\w+) (.*)', line)
        if not m:
            continue
        e = {k:int(v) for k,v in re.findall(r'(\w+)=(-?\d+)',m[2])}
        e.update(kind=m[1], log=log.name, line=line_no)
        events.append(e)
events.sort(key=lambda e:(e['t'],e['log'],e['line']))
a.out.mkdir(parents=True,exist_ok=True)
with (a.out/'events.jsonl').open('w') as f:
    for e in events:
        f.write(json.dumps(e)+'\n')
bycycle = defaultdict(list)
for e in events: bycycle[e['t']].append(e)
outstanding = Counter()
max_outstanding = Counter()
queue = Counter()
max_queue = Counter()
queue_sources = defaultdict(Counter)
resets = []
input_counts = Counter()
source_modes = defaultdict(Counter)
credit_counts = Counter()
handshakes = []
credit_values = Counter()
def src(e): return (e['x'], e['y'], e['p'])
def dst(e): return (e['dx'], e['dy'], e['dp'])
def flow_out(e): return ((e['sx'],e['sy'],e['sp']),src(e))
for t, batch in sorted(bycycle.items()):
    # Take reset snapshots at cycle entry, not an arbitrary cross-node log order.
    for e in batch:
        if e['kind']=='IN' and e['reset']:
            s,d=src(e),dst(e)
            resets.append({**e,'outstanding_to_new_port_at_cycle_entry':outstanding[s,d],
                'outstanding_to_new_tile_at_cycle_entry':sum(n for (ss,dd),n in outstanding.items() if ss==s and dd[:2]==d[:2]),
                'all_outstanding_from_source_at_cycle_entry':sum(n for (ss,dd),n in outstanding.items() if ss==s)})
        if e['kind'].startswith('H'):
            handshakes.append(e)
    for e in batch:
        k=e['kind']
        if k=='IN':
            input_counts[src(e)]+=1
            source_modes[src(e)][
                'credit_free_control' if e['free'] else
                'credit_controlled' if e['relevant'] else 'credit_exempt_data'] += 1
            if not e['free']:
                outstanding[src(e),dst(e)]+=1
            if e['relevant']:
                credit_values[e['credit']]+=1
        elif k=='OUT':
            queue[src(e)]-=1
            queue_sources[src(e)][(e['sx'],e['sy'],e['sp'])]-=1
            if not e['free']: outstanding[flow_out(e)]-=1
        elif k=='QUEUE':
            queue[src(e)]+=1
            queue_sources[src(e)][(e['sx'],e['sy'],e['sp'])]+=1
        elif k=='CREDIT':
            credit_counts['accepted' if e['accepted'] else 'ignored']+=1
    for k,v in outstanding.items(): max_outstanding[k]=max(max_outstanding[k],v)
    for k,v in queue.items(): max_queue[k]=max(max_queue[k],v)
summary={
    'events':len(events), 'last_cycle':max(bycycle,default=None),
    'counts':dict(Counter(e['kind'] for e in events)),
    'source_modes':[{'source':k, **v} for k,v in sorted(source_modes.items())],
    'resets':resets, 'credits':dict(credit_counts), 'input_credit_values':dict(credit_values),
    'queues':[{'destination':k,'peak_end_of_cycle':max_queue[k],'final':queue[k],
               'final_sources':[{ 'source':s,'count':n} for s,n in queue_sources[k].items() if n]}
              for k in sorted(max_queue,key=max_queue.get,reverse=True)],
    'outstanding':[{'source':k[0],'destination':k[1],'peak_end_of_cycle':max_outstanding[k],'final':outstanding[k]}
                   for k in sorted(max_outstanding,key=max_outstanding.get,reverse=True)],
    'handshakes':handshakes,
}
(a.out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
print(json.dumps({k:summary[k] for k in ('events','last_cycle','counts','credits','input_credit_values')},indent=2))
print('resets',len(resets))
print('nonempty queues',json.dumps([q for q in summary['queues'] if q['final']],indent=2))
