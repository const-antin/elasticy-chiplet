#!/usr/bin/env python3
"""Rebuild the BASELINE_STATS section-1 tables for the joint fabric.

Emits, per scale, the same columns the old tables had -- cycles, tiles walked,
cyc/tile, reads/tile, read util, stall % -- for BOTH the ballast and the
ballast-free frontends.

Metric definitions are docs/flashdecode/UTILIZATION_METHOD.md, traced to
ModernHeteroSystem.bsv:243-263:
    read util    = rd_grants / (2 * cycles)      # peak is 2 tiles/cycle
    read stall % = rd_stalls / (rd_grants + rd_stalls)
    cyc/tile     = cycles / tiles_walked
    reads/tile   = rd_grants / tiles_walked
`tiles walked` normalises by KV tiles ACTUALLY walked, which is what makes rows
with different padding comparable. It depends only on (scale, C) and on the
token distribution, both deterministic, so the old values are reused.

    full_tables.py            -> writes SWEEP_TABLES.md
"""
import os, re, sys, json

R = "/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated"
SP = f"{R}/example/out/fa_runs_logs"
TAIL = 512 * 1024

# results.json is the source of truth for FINISHED cells: metrics are extracted
# once by extract_results.py, after which the 300-900MB bsim log is trimmed to a
# 2MB tail. Re-parsing whole logs on every refresh was the slow part.
def _best(lbl):
    """Prefer a completing retry (<lbl>_r<seed>) over a deadlocked first draw.
    A deadlock is a property of one PLACEMENT, not of the configuration
    (BASELINE_STATS: one config, three compiles -> 1 deadlock, 2 completions),
    so a later completing draw supersedes it. Every draw stays in results.json."""
    cands = [lbl] + sorted(k for k in _DB if k.startswith(lbl + "_r"))
    for k in cands:
        if _DB.get(k, {}).get("verdict") == "complete":
            return k
    return lbl

_DB = {}
try:
    _DB = json.load(open(f"{SP}/results.json"))
except Exception:
    pass


# From docs/flashdecode/BASELINE_STATS.md section 1. Scale 1 C=8/C=16 were never measured there;
# they are the two gaps and print as "?" until regenerated.
TILES = {(1,1):847,(2,1):864,(4,1):892,(8,1):None,(16,1):None,
         (1,2):1679,(2,2):1694,(4,2):1728,(8,2):1784,(16,2):1888,
         (1,4):3342,(2,4):3358,(4,4):3388,(8,4):3456,(16,4):3568}
TILES_NAIVE = {1:847, 2:1679, 4:3342}
OLD = {  # cycles, cyc/tile, reads/tile, util, stall
 ('naive',1):(34010,40.2,42.9,53.4,24.5), (1,1):(183432,216.6,139.6,32.2,9.5),
 (2,1):(73457,85.0,84.3,49.6,11.2), (4,1):(66933,75.0,69.6,46.4,16.4),
 ('naive',2):(72827,43.4,58.4,67.3,21.2), (1,2):(302725,180.3,110.4,30.6,12.5),
 (2,2):(136370,80.5,72.5,45.0,15.3), (4,2):(111977,64.8,52.6,40.6,18.0),
 (8,2):(114122,64.0,58.5,45.7,18.0), (16,2):(134512,71.2,54.0,37.9,21.4),
 ('naive',4):(113624,34.0,None,None,None), (1,4):(515434,154.2,None,None,None),
 (2,4):(316748,94.3,None,None,None), (4,4):(176635,52.1,None,None,None),
 (8,4):(185878,53.8,None,None,None), (16,4):(202997,56.9,None,None,None)}

def tail(p, n=TAIL):
    try:
        with open(p,'rb') as f:
            f.seek(0, os.SEEK_END); s=f.tell(); f.seek(max(0,s-n))
            return f.read().decode('utf8','ignore')
    except OSError: return ""

def metrics(lbl):
    """-> (cycles, rd_grants, rd_stalls) or None if the cell did not complete."""
    lbl = _best(lbl)
    d = _DB.get(lbl)
    if d and d.get("verdict") == "complete":
        return (d["cycles"], d.get("rd_grants"), d.get("rd_stalls"))
    t = tail(f"{SP}/sp_{lbl}_bsim.log")
    m = re.findall(r'Test complete at cycle (\d+)', t)
    if not m: return None
    cyc = int(m[-1])
    oc = re.findall(r'\[OC_CREDIT\][^\n]*?rd_grants=(\d+)\s+rd_stalls=(\d+)', t)
    if not oc: return (cyc, None, None)
    return (cyc, int(oc[-1][0]), int(oc[-1][1]))

def row(label, lbl, tiles, old):
    d = metrics(lbl)
    if not d: return f"| {label} | – | – | – | – | – | – |"
    cyc, g, st = d
    cpt = f"{cyc/tiles:.1f}" if tiles else "?"
    rpt = f"{g/tiles:.1f}" if (g and tiles) else "?"
    util = f"{100.0*g/(2*cyc):.1f}%" if g else "?"
    sp = f"{100.0*st/(g+st):.1f}%" if (g and st is not None and g+st) else "?"
    delta = f" ({(cyc-old[0])*100.0/old[0]:+.0f}%)" if old else ""
    return f"| {label} | {cyc:,}{delta} | {tiles or '?'} | {cpt} | {rpt} | {util} | {sp} |"

out = ["# Joint-fabric tables (fabric 823e55a6)", "",
       "Same columns as docs/flashdecode/BASELINE_STATS.md §1. Definitions: docs/flashdecode/UTILIZATION_METHOD.md.",
       "`%` on cycles is vs the OLD baseline (pre-fix fabric).", ""]
for s in (1,2,4):
    for name, pfx in (("ballast (stock frontend)","pr"), ("ballast-free (pinned, no inert chain)","nb")):
        out += [f"## Scale {s} — {name}", "",
                "| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |",
                "|---|---|---|---|---|---|---|"]
        if pfx == "pr":
            out.append(row("naive", f"pr_naive{s}", TILES_NAIVE[s], OLD.get(('naive',s))))
        for c in (1,2,4,8,16):
            out.append(row(f"FA C={c}", f"{pfx}_s{s}c{c}", TILES[(c,s)], OLD.get((c,s))))
        out.append("")

# ---- Derived analysis, mirroring docs/flashdecode/BASELINE_STATS.md section 1.1 ----
# These are the tables that carry the argument: chunking benefit, the naive
# gap, and the memory-traffic crossover. All computed from the same metrics.
def stat(pfx, s, c):
    """-> (cyc_per_tile, reads_per_tile) or (None, None)."""
    d = metrics(f"{pfx}_s{s}c{c}") if c else metrics(f"{pfx}_naive{s}")
    t = TILES[(c, s)] if c else TILES_NAIVE[s]
    if not d or not t or d[0] is None: return (None, None)
    cyc, g, _ = d
    return (cyc / t, (g / t) if g else None)

def best_chunked(pfx, s):
    """Lowest cyc/tile among C>1."""
    cand = [(stat(pfx, s, c)[0], c) for c in (2, 4, 8, 16)]
    cand = [(v, c) for v, c in cand if v]
    return min(cand) if cand else (None, None)

for name, pfx in (("ballast", "pr"), ("ballast-free", "nb")):
    out += [f"# Analysis — {name}", "",
            "## Chunking benefit (cyc/tile)", "",
            "| scale | FA C=1 | best chunked | speedup |", "|---|---|---|---|"]
    for s in (1, 2, 4):
        c1 = stat(pfx, s, 1)[0]
        bv, bc = best_chunked(pfx, s)
        if c1 and bv:
            out.append(f"| {s} | {c1:.1f} | {bv:.1f} (C={bc}) | **{c1/bv:.2f}x** |")
        else:
            out.append(f"| {s} | {c1 and f'{c1:.1f}' or '–'} | {bv and f'{bv:.1f} (C={bc})' or '–'} | – |")
    out += ["", "## Gap to naive (cyc/tile; naive is always the pr_ run)", "",
            "| scale | naive | best FA | FA / naive |", "|---|---|---|---|"]
    for s in (1, 2, 4):
        nv = stat("pr", s, None)[0]
        bv, bc = best_chunked(pfx, s)
        if nv and bv:
            out.append(f"| {s} | {nv:.1f} | {bv:.1f} (C={bc}) | **{bv/nv:.2f}x** |")
        else:
            out.append(f"| {s} | {nv and f'{nv:.1f}' or '–'} | {bv and f'{bv:.1f}' or '–'} | – |")
    out += ["", "## Memory traffic — reads per KV tile", "",
            "| scale | naive | FA C=4 | verdict |", "|---|---|---|---|"]
    for s in (1, 2, 4):
        nr = stat("pr", s, None)[1]
        fr = stat(pfx, s, 4)[1]
        if nr and fr:
            v = f"FA {abs(fr-nr)/nr*100:.0f}% {'BETTER' if fr < nr else 'worse'}"
            out.append(f"| {s} | {nr:.1f} | {fr:.1f} | {v} |")
        else:
            out.append(f"| {s} | {nr and f'{nr:.1f}' or '–'} | {fr and f'{fr:.1f}' or '–'} | – |")
    out.append("")

print("\n".join(out))
