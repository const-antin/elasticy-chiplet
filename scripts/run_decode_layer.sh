#!/usr/bin/env bash
# Run a decode-layer program end to end, out of the box.
#
#   scripts/run_decode_layer.sh dynamic_combined_elasticy
#   scripts/run_decode_layer.sh dynamic_combined_elasticy_fa
#
# Needs no environment variables. Does NOT write into elasticy/ (see WHY below).
#
# WHY a private run directory: the fabric reads instructions.hex and every
# <id>.hex sidecar from the CURRENT WORKING DIRECTORY. The old documented step
# `cp example/out/<prog>/step/*.hex elasticy/` clobbers TRACKED files --
# 90/91/92.hex are checked in as 256-bit SelectGen fixtures that
# test/SCU/elements/KvCacheReadWriteTest.bsv depends on, and the flow now
# generates 32-bit MetaDataGen files with those same ids. Copying over them
# leaves the checkout dirty and breaks that test. Running from a private
# directory avoids the collision entirely, and lets several runs go at once.
set -uo pipefail
PROG=${1:-}
[ -n "$PROG" ] || { echo "usage: $0 <program>   e.g. dynamic_combined_elasticy[_fa]"; exit 2; }

R=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT=${OUT:-$R/example/out/$PROG}
RUN=${RUN:-$OUT/run}
BIN=$R/elasticy/build/bin/mkModernHeteroSystemTest_b_sim
export LC_ALL=C LANG=C
export HWSIM_PLACER_SEED=${HWSIM_PLACER_SEED:-20260825}   # placement alone moved a config 13% once

[ -x "$BIN" ] || { echo "FATAL: no fabric binary at $BIN"; echo "  build it: cd elasticy && make lightning TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest"; exit 1; }

echo "=== $PROG ==="
echo "  elasticy=$(git -C "$R/elasticy" rev-parse --short HEAD) hwsim=$(git -C "$R/hwsim" rev-parse --short HEAD) step_tl=$(git -C "$R/step_tl" rev-parse --short HEAD)"

# -c compile  -d dfsim (writes the reader-hex PLAN)  -x emit <id>.hex  -p pnr
# -d is required before -x: without the plan, stage_hex prints one line and
# returns True, and the flow reports success having generated nothing.
echo "[1/4] compile + dfsim + hex + pnr"
rm -rf "$OUT"
python "$R/scripts/run_flow.py" "$PROG" -c -d -x -p --out-dir "$OUT" > "$OUT.flow.log" 2>&1 || true
PC=$OUT/hwsim/graph/PackedConfigs.bsv
[ -f "$PC" ] || { echo "  FAILED: no PackedConfigs.bsv -- see $OUT.flow.log"; grep -aE 'panic|Error|Traceback' "$OUT.flow.log" | head -5; exit 1; }
echo "  config $(stat -f %z "$PC") bytes; sidecars emitted: $(ls "$OUT"/step/*.hex 2>/dev/null | wc -l | tr -d ' ')"

echo "[2/4] stage a private run directory"
rm -rf "$RUN"; mkdir -p "$RUN"
cp "$OUT"/step/*.hex "$RUN"/ 2>/dev/null || true      # generated sidecars first
for f in "$R"/elasticy/*.hex; do                       # then tracked ones, never overwriting
  b=$(basename "$f"); [ -e "$RUN/$b" ] || cp "$f" "$RUN/$b"
done
# Verify every file id the config reads actually resolves. pathForId truncates to
# 7 bits, so an id >= 128 silently opens id-128 (harmless on AR_Linear, which
# never opens a file, but not on a reader).
python3 - "$PC" "$RUN" <<'PY'
import re, sys, os
cfg, run = sys.argv[1], sys.argv[2]
s = open(cfg).read(); bad = 0
for m in re.finditer(r'Tag_(\w+)\s+\w+Cfg\s*\{', s):
    tag = m.group(1); i = m.end(); d = 1
    while i < len(s) and d > 0:
        if s[i] == '{': d += 1
        elif s[i] == '}': d -= 1
        i += 1
    f = re.search(r'file_path_id:\s*(-?\d+)', s[m.end():i])
    if not f: continue
    fid = int(f.group(1))
    if fid < 0: continue
    opened = fid if fid < 128 else fid - 128
    if not os.path.exists(os.path.join(run, f"{opened}.hex")):
        # Only these two actually $fopen their file_path_id and $fatal if it is
        # missing: mkSelectGen (ReconfigurableIOUnit.bsv:2104) and mkMetaDataGen
        # (via MetaDataGenHelper). Verified against module boundaries vs $fopen
        # line numbers -- mkKvCacheRead (:892) and mkAR_Random (:1209) contain no
        # $fopen and synthesize their payloads, and AW_Linear/AW_Random/
        # KvCacheWrite are writers whose handles are guarded on InvalidFile.
        reads = tag in ("MetaDataGen", "SelectGen")
        print(f"  {'MISSING' if reads else 'note   '}: {tag} id={fid} -> {opened}.hex"
              f"{' (truncated from '+str(fid)+')' if opened != fid else ''}"
              f"{'' if reads else ' -- this unit never opens a file, harmless'}")
        if reads: bad += 1
sys.exit(1 if bad else 0)
PY
[ $? -eq 0 ] || { echo "  FAILED: a reading unit has no sidecar"; exit 1; }

echo "[3/4] encode instructions.hex"
BEFORE=$( [ -f "$R/elasticy/instructions.hex" ] && md5 -q "$R/elasticy/instructions.hex" || echo none )
( cd "$R/elasticy" && make lightning TOPFILE="$PC" TOPMODULE=mkPackedConfigsSmoke ) > "$OUT.encode.log" 2>&1
AFTER=$( md5 -q "$R/elasticy/instructions.hex" 2>/dev/null || echo none )
[ "$AFTER" = none ] && { echo "  FAILED: no instructions.hex -- see $OUT.encode.log"; exit 1; }
[ "$BEFORE" = "$AFTER" ] && echo "  WARNING: instructions.hex unchanged (${AFTER:0:8}) -- may be a stale program"
cp "$R/elasticy/instructions.hex" "$RUN"/
echo "  instructions.hex ${AFTER:0:8}  (encode errors: $(grep -cE '^Error' "$OUT.encode.log"))"

echo "[4/4] run"
( cd "$RUN" && "$BIN" ) > "$OUT.run.log" 2>&1
T=$(grep -aoE 'Test complete at cycle [0-9]+|DEADLOCK DETECTED at cycle [0-9]+|ERROR: [A-Za-z ]{0,40}' "$OUT.run.log" | tail -1)
echo
echo "  RESULT: ${T:-<no terminal line -- see $OUT.run.log>}"
python3 "$R/scripts/hbm_util.py" "$OUT.run.log" 2>/dev/null | grep -E 'cycles|read util|read stall|wr_grants' | sed 's/^/  /'
case "$T" in Test\ complete*) exit 0;; *) exit 1;; esac
