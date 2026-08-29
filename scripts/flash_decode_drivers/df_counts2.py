#!/usr/bin/env python3
"""Per-operator output tile counts + End-token presence, from any dfsim run.
DF_GRAPH / DF_TRACE point at the graph.json / trace.jsonl pair."""
import json, collections, os, sys
g = json.load(open(os.environ['DF_GRAPH']))
cnt, ends = collections.Counter(), set()
for line in open(os.environ['DF_TRACE']):
    try: ev = json.loads(line)
    except Exception: continue
    if ev.get('dir') != 'send': continue
    ch = ev['ch']
    if ev['msg']['kind'] == 'End': ends.add(ch)
    else: cnt[ch] += 1
consumer = {}
for n in g['nodes']:
    for ch in n.get('in_channels') or []:
        consumer.setdefault(ch, []).append(f"{n['operator']}#{n['graph_node_id']}")
want = set((sys.argv[1:] or ['TakeLast']))
print(f"{'node':>20} {'ch':>6} {'tiles':>7} {'End':>4}  -> consumer")
for n in g['nodes']:
    if n['operator'] not in want: continue
    for ch in n.get('out_channels') or []:
        print(f"{n['operator']+'#'+str(n['graph_node_id']):>20} {ch:>6} {cnt[ch]:>7} "
              f"{'y' if ch in ends else 'NO':>4}  -> {','.join(consumer.get(ch,['(sink)']))}")
tot=sum(1 for n in g['nodes'])
missing=[c for c in cnt if c not in ends]
print(f"\nnodes={tot}  channels_with_tiles={len(cnt)}  channels_MISSING_End={len(missing)}")
if missing: print("  missing-End channels:", sorted(missing)[:25])
