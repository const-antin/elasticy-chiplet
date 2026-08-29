#!/usr/bin/env python3
"""(st, t_st) histogram on each TakeLast's INPUT channel, with the cumulative
count of tiles passing each candidate rank threshold (`t_st >= rank`).

The correct rank for a finals tap is the threshold whose count equals the
expected number of finals (invocations x chunks). Input-channel traffic does
not depend on the configured rank, so one trace covers every candidate."""
import json, collections, os
g = json.load(open(os.environ['DF_GRAPH']))
producer = {}
for n in g['nodes']:
    for ch in n.get('out_channels') or []:
        producer[ch] = f"{n['operator']}#{n['graph_node_id']}"
targets = [(f"TakeLast#{n['graph_node_id']}", ch)
           for n in g['nodes'] if n['operator'] == 'TakeLast'
           for ch in (n.get('in_channels') or [])]
watch = {ch for _, ch in targets}
hist = collections.defaultdict(collections.Counter)
for line in open(os.environ['DF_TRACE']):
    try: ev = json.loads(line)
    except Exception: continue
    if ev.get('dir') != 'send' or ev['ch'] not in watch: continue
    m = ev['msg']
    hist[ev['ch']]['End' if m['kind'] == 'End' else m.get('t_st')] += 1
for name, ch in targets:
    h = hist[ch]
    tst = {k: v for k, v in h.items() if k != 'End'}
    tot = sum(tst.values())
    print(f"{name}  in ch={ch}  from {producer.get(ch,'?')}  total_tiles={tot} End={h.get('End',0)}")
    for lvl in sorted(tst): print(f"      t_st={lvl}: {tst[lvl]}")
    for r in range(0, (max(tst) if tst else 0) + 2):
        passing = sum(v for k, v in tst.items() if k >= r)
        print(f"      rank={r} -> would emit {passing}")
    print()
