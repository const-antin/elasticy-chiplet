#!/usr/bin/env python3
"""Dump the stop-token timeline of one unit from a Bluesim flit log.

Usage: st_timeline.py LOG CTYPE SID [--sends]

Prints every delivery (IC -> CU) into (CTYPE, SID), one line per flit:
    cc pid st t_st tail-hex
`tail-hex` is the low 16 hex chars of the payload -- enough to tell scalars
apart. With --sends, prints what the unit EMITS instead.
"""
import re
import sys

log, ctype, sid = sys.argv[1], sys.argv[2], int(sys.argv[3])
want_sends = "--sends" in sys.argv
direction = "CU -> VC Interconnect" if want_sends else "VC Interconnect -> CU"

rx = re.compile(
    r"\[CC:\s*(\d+)\] " + re.escape(direction) + r" \[Port\s*(\d+)\].*?"
    r"Tag_Tile 'h([0-9a-f]+), (\d+), (\d+)>.*?"
    r"id:\s*(\d+), compute_type: ComputeType_(\w+) }, pid: (\d+)"
)

for line in open(log, errors="replace"):
    m = rx.search(line)
    if not m:
        continue
    cc, port, data, st, t_st, fsid, fct, pid = m.groups()
    if fct != ctype or int(fsid) != sid:
        continue
    print(f"{int(cc):7d} pid={pid} st={st} t_st={t_st} v=..{data[-16:]}")
