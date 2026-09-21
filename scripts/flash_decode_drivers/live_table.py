#!/usr/bin/env python3
"""Regenerate docs/flashdecode/SWEEP_RESULTS.md. Fast: reads only the tail of each bsim log.

The shell version grepped whole 12MB logs for every cell on every call, which
made it slow enough to be worth avoiding mid-sweep. Terminators and the last
cycle marker are always near the end, so a 256KB tail is sufficient.
"""
import os, re, time, json
R = "/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated"
SP = f"{R}/example/out/fa_runs_logs"
TAIL = 256 * 1024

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


# Old baseline, docs/flashdecode/BASELINE_STATS.md section 1 (pre-fix fabric). Scale 1 never had C=8/16.
REF = {(1,1):183432,(2,1):73457,(4,1):66933,
       (1,2):302725,(2,2):136370,(4,2):111977,(8,2):114122,(16,2):134512,
       (1,4):515434,(2,4):316748,(4,4):176635,(8,4):185878,(16,4):202997}
REF_NAIVE = {1:34010, 2:72827, 4:113624}

def tail(path, n=TAIL):
    try:
        with open(path,'rb') as f:
            f.seek(0, os.SEEK_END); sz = f.tell()
            f.seek(max(0, sz-n))
            return f.read().decode('utf8','ignore')
    except OSError:
        return None

def cell(lbl):
    lbl = _best(lbl)
    d = _DB.get(lbl)
    if d and d.get("verdict") in ("complete","DEADLOCK"):
        return d["cycles"], d["verdict"]
    b, f = f"{SP}/sp_{lbl}_bsim.log", f"{SP}/sp_{lbl}_cdxp.log"
    if not os.path.exists(f):
        return None, "not compiled"
    if not os.path.exists(b) or os.path.getmtime(b) <= os.path.getmtime(f):
        c = tail(f, 64*1024) or ""
        if "cannot supply" in c:      return None, "PnR: capacity"
        if "Some stages failed" in c: return None, "PnR failed"
        return None, "no replay"
    t = tail(b) or ""
    m = re.findall(r'Test complete at cycle (\d+)', t)
    if m: return int(m[-1]), "complete"
    m = re.findall(r'DEADLOCK DETECTED at cycle (\d+)', t)
    if m: return int(m[-1]), "DEADLOCK"
    m = re.findall(r'^\[(\d+)\]', t, re.M)
    return (int(m[-1])//10, "running") if m else (None, "running")

def fmt(v, st, ref=None):
    if v is None: return f"– ({st})"
    s = f"{v:,}" if st != "running" else f"~{v:,}"
    if st == "complete" and ref:
        s += f" ({(v-ref)*100.0/ref:+.0f}%)"
    elif st != "complete":
        s += f" ({st})"
    return s

out = [f"# Sweep results — joint fabric (823e55a6, 08-31 16:11)", "",
       f"_Updated {time.strftime('%H:%M')} · `python3 scripts/flash_decode_drivers/live_table.py`_", "",
       "Ragged distribution, batch 32, placement seed 42 / anneal 30s.",
       "**ballast** = stock frontend (inert mask chain: 8 no-op nodes).",
       "**ballast-free** = `ELASTICY_NO_MASK=1 HWSIM_PIN_COLORS=8,9` + spill knobs.",
       "Percentages are vs the old baseline.", "",
       "| C | S | old baseline | ballast | ballast-free |", "|---|---|---|---|---|"]
for s in (1,2,4):
    for c in (1,2,4,8,16):
        r = REF.get((c,s))
        bv, bs = cell(f"pr_s{s}c{c}")
        nv, ns = cell(f"nb_s{s}c{c}")
        if r is None and bs=="not compiled" and ns=="not compiled": continue
        out.append(f"| {c} | {s} | {r:,} |".replace("None","–") if r else f"| {c} | {s} | – |")
        out[-1] += f" {fmt(bv,bs,r)} | {fmt(nv,ns,r)} |"
out += ["", "## naive", "", "| S | old baseline | joint fabric |", "|---|---|---|"]
for s in (1,2,4):
    v, st = cell(f"pr_naive{s}"); r = REF_NAIVE[s]
    out.append(f"| {s} | {r:,} | {fmt(v,st,r)} |")
done = sum(1 for s in (1,2,4) for c in (1,2,4,8,16) for l in (f"pr_s{s}c{c}", f"nb_s{s}c{c}")
           if cell(l)[1]=="complete")
out += ["", f"_{done} of 30 FA cells complete._"]
print("\n".join(out))
