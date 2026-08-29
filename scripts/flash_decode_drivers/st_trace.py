#!/usr/bin/env python3
"""Ground-truth (st, t_st) on every ACCUMULATOR's input, from a dfsim run.

    DF_GRAPH=graph.json DF_TRACE=trace.jsonl st_trace.py [operator ...]

The PMU accumulator closes its chunk on the STOP TOKEN, not t_st:
`ReconfigurableMemoryUnit.bsv:280` -> `if (rg_accum_rank matches tagged Valid .ar
&&& st <= ar)` marks an accumulate-FILL, so a tile with `st > ar` is what closes
the accumulation and emits. `rg_accum_rank` is typed `StopToken`.

Therefore, for an accumulator to fire at all:
    accum_rank  <  max(st) arriving on its data input
and to fire exactly once per output, `accum_rank` must be the st level directly
below the boundary that separates consecutive outputs.

The plan's prose calls accum_rank a "t_st level". That is WRONG and cost a whole
session. Always check st here, and remember t_st is rewritten by downtiling, so
only POST-downtile numbers are meaningful.
"""
import json, os, sys, collections

g = json.load(open(os.environ['DF_GRAPH']))
want = set(sys.argv[1:]) or {'Bufferize', 'Accum'}

producer, consumer = {}, collections.defaultdict(list)
for n in g['nodes']:
    for ch in n.get('out_channels') or []:
        producer[ch] = f"{n['operator']}#{n['graph_node_id']}"
    for ch in n.get('in_channels') or []:
        consumer[ch].append(f"{n['operator']}#{n['graph_node_id']}")

targets = [(f"{n['operator']}#{n['graph_node_id']}", ch)
           for n in g['nodes'] if n['operator'] in want
           for ch in (n.get('in_channels') or [])]
watch = {ch for _, ch in targets}

hist = collections.defaultdict(collections.Counter)
for line in open(os.environ['DF_TRACE']):
    try: ev = json.loads(line)
    except Exception: continue
    if ev.get('dir') != 'send' or ev['ch'] not in watch: continue
    m = ev['msg']
    if m['kind'] == 'End':
        hist[ev['ch']]['End'] += 1
    else:
        hist[ev['ch']][(m.get('st'), m.get('t_st'))] += 1

for name, ch in targets:
    h = hist[ch]
    if not h: continue
    st = collections.Counter()
    for k, v in h.items():
        if isinstance(k, tuple) and k[0] is not None: st[k[0]] += v
    print(f"\n{name}  in ch={ch}  from {producer.get(ch,'?')}")
    for k in sorted((k for k in h if isinstance(k, tuple)), key=lambda z: (z[0] or 0, z[1] or 0)):
        print(f"    (st={k[0]}, t_st={k[1]}): {h[k]}")
    if h.get('End'): print(f"    End: {h['End']}")
    if st:
        print(f"    ST histogram: {dict(sorted(st.items()))}   max st = {max(st)}")
        print(f"    -> an accumulator here FIRES only if accum_rank < {max(st)}")
