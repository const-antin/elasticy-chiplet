#!/usr/bin/env python3
"""Final-state extraction from an elasticy Bluesim deadlock log.

Takes the LAST DONE_DBG per location (a union over history is meaningless --
units report repeatedly as their state changes), plus the sids that were
configured but never activated, plus the scheduler's last busy bitmaps."""
import re, sys, collections
path = sys.argv[1]
last_done, last_sched, aw_stuck = {}, {}, collections.Counter()
written, activated = set(), collections.Counter()
sel_last = None
for line in open(path, errors='replace'):
    if line.startswith('DONE_DBG'):
        m = re.match(r'DONE_DBG (\w+) loc=\((\d+),(\d+)\)\s+(.*)', line.strip())
        if m: last_done[(m.group(1), int(m.group(2)), int(m.group(3)))] = m.group(4)
    elif line.startswith('SCHED_NOTFIN'):
        m = re.search(r'ct=(\S+).*?busy=(\S+)\s+readyNE=(\S+)', line)
        if m: last_sched[m.group(1)] = (m.group(2), m.group(3))
    elif 'AW_STUCK' in line:
        aw_stuck[line.strip()[:110]] += 1
    elif line.startswith('write_config'):
        m = re.search(r'id: StreamID \{ id: *(\d+), compute_type: (\w+)', line)
        if m: written.add((m.group(2), int(m.group(1))))
    elif line.startswith('Next config'):
        m = re.search(r'id: StreamID \{ id: *(\d+), compute_type: (\w+)', line)
        if m: activated[(m.group(2), int(m.group(1)))] += 1
    elif 'SELECT_TRACE' in line:
        sel_last = line.strip()

print("=== units NOT done at deadlock (last report) ===")
for k in sorted(last_done):
    v = last_done[k]
    if '=0' in v:
        print(f"  {k[0]:<4} ({k[1]},{k[2]})  {v}")
print(f"\n=== configs: written={len(written)} activated={len(activated)} ===")
never = sorted(written - set(activated))
print(f"  NEVER activated ({len(never)}): {never}")
print("\n=== scheduler busy bitmaps (last) ===")
for ct,(b,r) in last_sched.items(): print(f"  {ct}: busy={b} readyNE={r}")
print("\n=== AW_STUCK variants ===")
for l,c in aw_stuck.most_common(5): print(f"  x{c}  {l}")
print(f"\n=== last SELECT_TRACE ===\n  {sel_last}")
