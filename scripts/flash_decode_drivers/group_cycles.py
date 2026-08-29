#!/usr/bin/env python3
"""Report ILLEGITIMATE group-level dependency cycles in a PackedConfigs.bsv.

    group_cycles.py <PackedConfigs.bsv> [<reference PackedConfigs.bsv>]

A tile group activates only when a producer requests it, so a cycle in the
GROUP graph is a deadlock: each member waits on the other. Two cycle shapes are
legitimate and must not be flagged:

  * a `Select` in one member -- that is a scan ring's fold feedback;
  * a `Bufferize` in one member -- data forward, token credit back.

Anything else is a packing defect: two nodes with no dataflow relationship got
co-packed such that the group graph gained a back-edge. `ensure_port_safe`
does not check this, and both `HWSIM_META_EVICT_TO_IO` (evicted Metas into idle
IO tiles' Meta slots) and `HWSIM_META_REFOLD` can create it.

Found live on the C=2 decode layer (2026-08-29):
    IO13 {AW_Linear, Flatten, RepeatStatic, RepeatStatic}
     <-> PMU39 {Promote, Promote, BinaryMap}   (the merge Div)
i.e. the OUTPUT WRITER co-packed with Metas feeding the merge Div. Both groups
were in the never-activated set. The working C=1 config has no such cycle --
its three Bufferize-free cycles are all the Select scan-ring pattern.

Pass a reference (known-draining) config as argv[2] to diff the cycle sets.
"""
import re, sys, collections

def load(path):
    txt = open(path).read()
    blocks = re.findall(r'(Reconfigurable\w+_Config)\s+(config_\d+)\s*=\s*\1\s*\{(.*?)\n \};', txt, re.S)
    slots, fwd = {}, collections.defaultdict(set)
    for typ, name, body in blocks:
        m = re.search(r'id:\s*StreamID\{\s*id:(\d+), compute_type:\s*ComputeType_(\w+)', body) \
            or re.search(r'id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*ComputeType_(\w+)', body)
        if not m: continue
        me = (m.group(2), int(m.group(1)))
        slots[me] = [f"{a}={b}" for a, b in
                     re.findall(r'^\s*(\w+):\s*tagged Valid \(tagged Tag_(\w+)', body, re.M)]
        tg = re.search(r'targets: vecFromListPad\((.*?)\), tagged Invalid\)', body, re.S)
        if tg:
            for t in re.findall(r'sid: StreamID\{ id:(\d+), compute_type:ComputeType_(\w+) \}, pid: (\d+)',
                                tg.group(1)):
                d = (t[1], int(t[0]))
                if d != me: fwd[me].add(d)
    return slots, fwd

def bad_cycles(slots, fwd):
    out = []
    for a in fwd:
        for b in fwd[a]:
            if b in fwd and a in fwd[b] and (a[0], a[1]) < (b[0], b[1]):
                kinds = set()
                for g in (a, b):
                    for s in slots.get(g, []): kinds.add(s.split('=')[1])
                if 'Select' in kinds or 'Bufferize' in kinds:
                    continue                      # scan ring / token loop: legitimate
                out.append((a, b))
    return out

slots, fwd = load(sys.argv[1])
bad = bad_cycles(slots, fwd)
print(f"{sys.argv[1]}")
print(f"  ILLEGITIMATE group cycles (no Select, no Bufferize): {len(bad)}")
for a, b in bad:
    print(f"    {a[0]}{a[1]} <-> {b[0]}{b[1]}")
    print(f"       {a[0]}{a[1]}: {','.join(slots.get(a, []))}")
    print(f"       {b[0]}{b[1]}: {','.join(slots.get(b, []))}")
if len(sys.argv) > 2:
    rs, rf = load(sys.argv[2])
    rb = bad_cycles(rs, rf)
    print(f"\n{sys.argv[2]} (reference)")
    print(f"  ILLEGITIMATE group cycles: {len(rb)}")
    for a, b in rb: print(f"    {a[0]}{a[1]} <-> {b[0]}{b[1]}")
sys.exit(1 if bad else 0)
