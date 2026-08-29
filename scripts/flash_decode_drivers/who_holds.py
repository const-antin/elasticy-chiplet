#!/usr/bin/env python3
"""For each config that never activated, report which tile it needs, which sid
currently HOLDS that tile, and whether that holder ever reported done.

This is the `put_done` -> `resource_busy` -> next-config-dispatch chain: a
resident that never receives its end token pins its tile, so every later config
placed on that tile is starved. The holder is the thing to debug, not the
starved unit."""
import re, sys, collections
bsv, log = sys.argv[1], sys.argv[2]

# placement + tags per (compute_type, sid) from the generated BSV
place, tags = {}, {}
for b in re.split(r'\n(?=Reconfigurable\w+_Config config_\d+ =)', open(bsv).read()):
    sid = re.search(r'id: StreamID\{ id:(\d+), compute_type: ComputeType_(\w+)', b) \
          or re.search(r'id: StreamID \{ id: *(\d+), compute_type: ComputeType_(\w+)', b)
    loc = re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)', b)
    if not sid or not loc: continue
    key = (sid.group(2), int(sid.group(1)))
    place[key] = (int(loc.group(1)), int(loc.group(2)))
    tags[key] = sorted(set(re.findall(r'tagged Tag_([A-Za-z_0-9]+)', b)))[:4]

written, activated, order = set(), [], {}
last_done = {}
for line in open(log, errors='replace'):
    if line.startswith('write_config'):
        m = re.search(r'id: StreamID \{ id: *(\d+), compute_type: ComputeType_(\w+)', line)
        if m: written.add((m.group(2), int(m.group(1))))
    elif line.startswith('Next config'):
        m = re.search(r'id: StreamID \{ id: *(\d+), compute_type: ComputeType_(\w+)', line)
        if m: activated.append((m.group(2), int(m.group(1))))
    elif line.startswith('DONE_DBG'):
        m = re.match(r'DONE_DBG (\w+) loc=\((\d+),(\d+)\)\s+(.*)', line.strip())
        if m: last_done[(int(m.group(2)), int(m.group(3)))] = m.group(4).strip()

act_set = set(activated)
# last activated sid per tile == current holder
holder = {}
for k in activated:
    if k in place: holder[place[k]] = k

never = sorted(written - act_set)
print(f"never-activated: {len(never)}\n")
for k in never:
    tile = place.get(k)
    h = holder.get(tile)
    d = last_done.get(tile, '(no DONE_DBG)')
    done_flag = 'DONE' if d != '(no DONE_DBG)' and '=0' not in d else 'NOT DONE'
    print(f"  {k[0]:<4} sid={k[1]:<3} {str(tags.get(k,[])):<46} wants tile {tile}")
    print(f"        holder: {h[0]+' sid='+str(h[1]) if h else '(none)':<22} {str(tags.get(h,[])) if h else ''}")
    print(f"        tile state: {done_flag}  [{d}]")
