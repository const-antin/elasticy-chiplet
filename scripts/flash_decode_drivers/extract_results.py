#!/usr/bin/env python3
"""Extract per-cell metrics ONCE into results.json, then shrink the bsim log.

Why: a finished bsim log is 300-900 MB and the tables were re-parsing every one
of them every refresh. Everything the tables need is a handful of integers.

Safety rules, in order:
  1. only touch a cell whose log has a TERMINATOR (run finished, writer exited);
  2. write + verify results.json BEFORE any log is modified;
  3. never delete outright -- keep the last KEEP_MB, which still contains the
     terminator, the final [OC_CREDIT] line and the end-of-run state, so spot
     checks and `hbm_util.py` still work;
  4. cdxp logs, PackedConfigs.bsv and channel maps are left alone (small, and
     needed for provenance and for flit autopsies).

    extract_results.py            extract only
    extract_results.py --trim     extract, then shrink already-extracted logs
"""
import os, re, json, sys

R  = "/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated"
SP = f"{R}/example/out/fa_runs_logs"
DB = f"{R}/example/out/fa_runs_logs/results.json"
KEEP_MB = 2
TAIL = 4 * 1024 * 1024          # read window for terminator/counters

def tail(p, n):
    with open(p, 'rb') as f:
        f.seek(0, os.SEEK_END); s = f.tell(); f.seek(max(0, s - n))
        return f.read().decode('utf8', 'ignore'), s

def labels():
    """Base cells PLUS any retry variants actually present on disk.

    Retries are named <cell>_r<seed>. They were being missed entirely: this
    list was hardcoded to base cells, so a completing retry never reached
    results.json and _best() had nothing to promote -- the table kept showing
    the original deadlock.
    """
    import glob
    out = []
    for s in (1, 2, 4):
        for c in (1, 2, 4, 8, 16):
            out += [f"pr_s{s}c{c}", f"nb_s{s}c{c}"]
        out.append(f"pr_naive{s}")
    for p in glob.glob(f"{SP}/sp_*_r*_bsim.log"):
        lbl = os.path.basename(p)[3:-len("_bsim.log")]
        if lbl not in out:
            out.append(lbl)
    return out

db = json.load(open(DB)) if os.path.exists(DB) else {}
new = 0
for lbl in labels():
    if lbl in db and db[lbl].get("verdict") in ("complete", "DEADLOCK"):
        continue
    p = f"{SP}/sp_{lbl}_bsim.log"
    if not os.path.exists(p):
        continue
    t, size = tail(p, TAIL)
    m = re.findall(r'Test complete at cycle (\d+)', t)
    verdict, cyc = ("complete", int(m[-1])) if m else (None, None)
    if not m:
        m = re.findall(r'DEADLOCK DETECTED at cycle (\d+)', t)
        if m: verdict, cyc = "DEADLOCK", int(m[-1])
    if not verdict:
        continue                                   # still running -- leave it
    oc = re.findall(r'\[OC_CREDIT\][^\n]*?rd_grants=(\d+)\s+rd_stalls=(\d+)', t)
    inv = len(re.findall(r'is_last=1', t))         # tail-only: lower bound
    db[lbl] = {"verdict": verdict, "cycles": cyc,
               "rd_grants": int(oc[-1][0]) if oc else None,
               "rd_stalls": int(oc[-1][1]) if oc else None,
               "log_bytes": size, "invocations_tail": inv, "trimmed": False}
    new += 1

json.dump(db, open(DB, "w"), indent=1, sort_keys=True)
os.sync()
print(f"results.json: {len(db)} cells ({new} new) -> {DB}")

if "--trim" in sys.argv:
    check = json.load(open(DB))            # re-read: prove it is on disk
    freed = 0
    for lbl, d in sorted(check.items()):
        if d.get("trimmed") or d.get("verdict") not in ("complete", "DEADLOCK"):
            continue
        p = f"{SP}/sp_{lbl}_bsim.log"
        if not os.path.exists(p): continue
        sz = os.path.getsize(p)
        if sz <= KEEP_MB * 1024 * 1024: 
            d["trimmed"] = True; continue
        with open(p, 'rb') as f:
            f.seek(sz - KEEP_MB * 1024 * 1024); keep = f.read()
        tmp = p + ".trim"
        with open(tmp, 'wb') as f:
            f.write(b"[TRIMMED: full log discarded after metrics extraction; "
                    b"tail retained. See results.json]\n")
            f.write(keep)
        os.replace(tmp, p)
        d["trimmed"] = True
        freed += sz - os.path.getsize(p)
        print(f"  trimmed {lbl}: {sz/1e6:.0f} MB -> {os.path.getsize(p)/1e6:.1f} MB")
    json.dump(check, open(DB, "w"), indent=1, sort_keys=True)
    print(f"freed {freed/1e9:.1f} GB")
