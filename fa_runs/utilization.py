#!/usr/bin/env python3
"""What the structural sweep logs can and cannot say about utilization.

The logs carry two cycle-stamped event streams: `[CC:<cyc>]` interconnect events
(both `CU -> VC Interconnect` injections and `VC Interconnect -> CU` ejections,
so each flit appears twice and the directions must be split) and
`[AW_TRACE CC:<cyc>]` writer accepts.

Neither is a compute counter. This therefore reports *phase accounting* and
transport occupancy only; see README.md for why compute utilization is not
measurable from these runs.
"""
import re
from pathlib import Path

CC = re.compile(r"^\[CC:\s*(\d+)\]\s*(CU -> VC|VC Interconnect -> CU)")
AW = re.compile(r"^\[AW_TRACE CC:(\d+)")
DONE = re.compile(r"Test complete at cycle (\d+)")


def analyze(path):
    total = None
    inj_cfg, inj_data, aw = [], [], []
    for line in path.read_text(errors="replace").splitlines():
        if m := DONE.search(line):
            total = int(m.group(1))
            continue
        if m := CC.match(line):
            if m.group(2) != "CU -> VC":       # count each flit once, at injection
                continue
            cyc = int(m.group(1))
            (inj_cfg if "Tag_Reconfig_Fragment" in line else inj_data).append(cyc)
            continue
        if m := AW.match(line):
            aw.append(int(m.group(1)))
    return total, inj_cfg, inj_data, aw


rows = []
for path in sorted(Path("fa_runs").glob("*.run.log")):
    name = path.stem.replace("flash_attention_full_cascade_", "").replace(".run", "")
    total, cfg, data, aw = analyze(path)
    if total is None or not data:
        continue
    d0, d1 = min(data), max(data)
    # Three disjoint phases: bring-up before any payload moves, the payload phase
    # itself, and a tail after the last flit in which only end-token/done
    # bookkeeping happens.
    rows.append(dict(
        name=name, total=total, cfg=len(cfg), data=len(data),
        head=d0, dspan=d1 - d0 + 1, tail=total - d1,
        occ=100.0 * len(set(data)) / (d1 - d0 + 1),
        aw=len(aw),
    ))

hdr = (f"{'fixture':<16}{'cycles':>7}{'bringup':>8}{'payload':>8}{'tail':>7}"
       f"{'cfg_fl':>7}{'data_fl':>8}{'inj_occ':>8}{'aw_acc':>7}{'useful%':>8}")
print(hdr)
print("-" * len(hdr))
for r in sorted(rows, key=lambda r: r["total"]):
    useful = 100.0 * r["dspan"] / r["total"]
    print(f"{r['name']:<16}{r['total']:>7}{r['head']:>8}{r['dspan']:>8}{r['tail']:>7}"
          f"{r['cfg']:>7}{r['data']:>8}{r['occ']:>7.1f}%{r['aw']:>7}{useful:>7.1f}%")

print("""
bringup   cycles before the first payload flit is injected
payload   first -> last payload flit injection
tail      cycles after the last flit (end-token + done bookkeeping only)
cfg_fl    reconfiguration flits injected (fabric-wide)
data_fl   payload flits injected (fabric-wide, counted once at injection)
inj_occ   %% of payload-phase cycles with >=1 injection anywhere in the fabric
aw_acc    AW_Linear accept events (traced writers only)""")
