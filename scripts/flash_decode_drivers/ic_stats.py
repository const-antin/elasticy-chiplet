#!/usr/bin/env python3
"""Rank interconnect ports by credit/consumer stall at the END of a run, and name
the config sitting on each hot tile.

    ic_stats.py <bsim.log> [MATCHED PackedConfigs.bsv]

Needs the fabric built with `DEBUG_IC_STATS 1` in
`elasticy/src/Interconnect/VCInterconnect.bsv` (default 0 = compiled out; a
rebuild is ~40 min via
`make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest`).

Why this exists: the C=2 flash-decode plateau (20 of 256 invocations) survived
every compiler-side knob, and four inference-based root-cause attempts were wrong.
These counters say DIRECTLY which port stopped making progress:

  CRED_STALL  an output unit had a flit but no downstream credit
              -> the CONSUMER is not draining. This is the backpressure source.
  CONS_STALL  the local consumer would not accept.
  BLOCKED     an input unit could not forward (head-of-line).

The port with the largest CRED_STALL at the last dump is where the stall
originates; map its tile to a config to get the operator.
"""
import re, sys, collections

log = sys.argv[1]
bsv = sys.argv[2] if len(sys.argv) > 2 else None

out, inp = {}, {}
for line in open(log, errors='ignore'):
    if 'IC_STATS' not in line:
        continue
    m = re.search(r'OUTPUT (\d+) (\d+) (\d+) STARVED:(\d+) DELIVERED:(\d+) '
                  r'CONS_STALL:(\d+) CRED_STALL:(\d+)', line)
    if m:
        x, y, p = int(m.group(1)), int(m.group(2)), int(m.group(3))
        out[(x, y, p)] = dict(starved=int(m.group(4)), delivered=int(m.group(5)),
                              cons=int(m.group(6)), cred=int(m.group(7)))
        continue
    m = re.search(r'INPUT (\d+) (\d+) (\d+) BLOCKED:(\d+)', line)
    if m:
        inp[(int(m.group(1)), int(m.group(2)), int(m.group(3)))] = int(m.group(4))

occupants = collections.defaultdict(list)
if bsv:
    txt = open(bsv).read()
    for typ, name, body in re.findall(
            r'(Reconfigurable\w+_Config)\s+(config_\d+)\s*=\s*\1\s*\{(.*?)\n \};', txt, re.S):
        mid = re.search(r'id:\s*StreamID\{\s*id:(\d+),\s*compute_type:\s*ComputeType_(\w+)', body)
        pl = re.search(r'placement:\s*tagged Valid Location\{\s*x:\s*fromInteger\((\d+)\),'
                       r'\s*y:\s*fromInteger\((\d+)\)', body)
        if not (mid and pl):
            continue
        slots = [f"{a}={b}" for a, b in
                 re.findall(r'^\s*(\w+):\s*tagged Valid \(tagged Tag_(\w+)', body, re.M)]
        oi = re.search(r'order_index:\s*(\d+)', body)
        occupants[(int(pl.group(1)), int(pl.group(2)))].append(
            f"{mid.group(2)}{mid.group(1)}(ord{oi.group(1) if oi else '?'})[{','.join(slots)}]")

def show(title, rows, field):
    print(f"\n=== {title} ===")
    for (x, y, p), v in rows[:12]:
        occ = occupants.get((x, y))
        who = ("\n        " + "\n        ".join(occ)) if occ else "  (no config placed / not a compute tile)"
        print(f"  tile({x},{y}) port{p}  {field}={v[field]}   delivered={v['delivered']}{who}")

by_cred = sorted(out.items(), key=lambda t: -t[1]['cred'])
show("TOP CRED_STALL (output held a flit with NO downstream credit => consumer not draining)",
     by_cred, "cred")

by_cons = sorted(out.items(), key=lambda t: -t[1]['cons'])
show("TOP CONS_STALL (local consumer refused the flit)", by_cons, "cons")

blk = sorted(inp.items(), key=lambda t: -t[1])
print("\n=== TOP INPUT BLOCKED (head-of-line) ===")
for (x, y, p), v in blk[:12]:
    occ = occupants.get((x, y))
    who = ("\n        " + "\n        ".join(occ)) if occ else "  (no config placed)"
    print(f"  tile({x},{y}) port{p}  BLOCKED={v}{who}")
