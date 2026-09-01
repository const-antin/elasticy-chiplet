#!/usr/bin/env python3
"""Port-level deadlock autopsy from a Bluesim flit log.

For every delivery edge (unit-type, sid, port) seen in `IC -> CU` lines,
report count and last cycle. A wedged join shows up as one input port whose
deliveries stop early while sibling ports keep receiving until the end.
Labels come from bluesim_channel_map.json (corr_key = frontend op_id:out_idx),
which is only valid if the map and the log come from the SAME compile.
"""
import collections
import json
import re
import sys

log_path, map_path = sys.argv[1], sys.argv[2]

# [CC: 5155] VC Interconnect -> CU [Port 1] (8, 3) to (8, 3): Flit: ... sid: StreamID { id: 75, compute_type: ComputeType_PMU }, pid: 1 } }
rx = re.compile(
    r"\[CC:\s*(\d+)\] (VC Interconnect -> CU|CU -> VC Interconnect) \[Port\s*(\d+)\].*?"
    r"id:\s*(\d+), compute_type: ComputeType_(\w+) }, pid: (\d+)"
)

deliv = collections.defaultdict(lambda: [0, 0])   # (ctype, sid, port) -> [count, last_cc]
sends = collections.defaultdict(lambda: [0, 0])
last_cc = 0
with open(log_path, "r", errors="replace") as f:
    for line in f:
        m = rx.search(line)
        if not m:
            continue
        cc, direction, port, sid, ctype, pid = m.groups()
        cc = int(cc)
        last_cc = max(last_cc, cc)
        key = (ctype, int(sid), int(port))
        tgt = deliv if direction.startswith("VC") else sends
        tgt[key][0] += 1
        tgt[key][1] = max(tgt[key][1], cc)

labels = {}
try:
    cm = json.load(open(map_path))
    for e in cm.get("edges", []):
        ct = str(e["dst_ct"]).replace("ComputeType_", "")
        labels[(ct, int(e["dst_sid"]), int(e["dst_pid"]))] = (
            f"corr={e.get('corr_key')} src_g{e.get('src_gid')}->dst_g{e.get('dst_gid')}"
        )
except Exception as ex:  # label-less output is still useful
    print(f"(channel map unusable: {ex})")

print(f"last activity CC={last_cc}; {len(deliv)} delivery edges")
print("\n== deliveries per (unit sid, port), sorted by last CC ==")
rows = sorted(deliv.items(), key=lambda kv: kv[1][1])
for (ctype, sid, port), (n, last) in rows:
    lab = labels.get((ctype, sid, port), "")
    flag = "  <-- EARLY STOP" if last < last_cc - 500 else ""
    print(f"  {ctype:4s} sid={sid:3d} port={port}  n={n:5d} last={last:6d}  {lab}{flag}")
