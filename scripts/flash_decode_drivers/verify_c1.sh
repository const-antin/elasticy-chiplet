#!/usr/bin/env bash
# Verify C=1 ACTUALLY DRAINS on the CURRENT build. Never done: prior "C=1" runs
# were all modified graphs (mask removed, buffer added), and fa_c1_same_build
# was only PnR'd to read its phase plan, never replayed. The 136,224 figure in
# docs/flashdecode/BASELINE_STATS.md is a DIFFERENT fabric binary and different submodule pins.
#
# Arm A = pristine: no HWSIM_* / ELASTICY_* knobs at all (mask intact, no spill,
#         no refold, no rank overrides) -- the true apples-to-apples C=1.
# Arm B = the knob stack C=2 needs, at C=1, to prove the knobs are safe.
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=/private/tmp/claude-501/-Users-nathansobotka-Desktop-Stanford-Kunle-elasticy-integrated/1bddc37d-2a93-4580-b0cc-e23997d427b3/scratchpad
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11
while pgrep -f "run_flow.py|target/debug/pnr|bluetcl" >/dev/null; do sleep 15; done

echo "############ ARM A: pristine C=1 (no knobs), current build"
OUTA=$R/example/out/fa_c1_pristine; mkdir -p "$OUTA"
cd "$R" || exit 1
HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42 ELASTICY_FLASH_DECODE_CHUNKS=1 \
  $PY scripts/run_flow.py dynamic_combined_elasticy_fa -c -d -x -p --out-dir "$OUTA" \
  > "$SP/c1A_cdxp.log" 2>&1
echo "  pnr exit=$?"
grep -oE "Phase '[a-z0-9_]+' \(ctxs \{[^}]*\}\)" "$SP/c1A_cdxp.log" | tail -3 | sed 's/^/    /'
"$SP/replay_outdir.sh" "$OUTA" c1A 2>&1 | grep -E "DEADLOCK|Test complete|ERRORs|mx seen" | sed 's/^/  /'
echo "  step fires: $(grep -o 'step i=[0-9]* fired' "$SP/r_c1A_bsim.log" 2>/dev/null | wc -l) total"
echo "  BASELINE_STATS reference: 136,224 cycles (different binary/pins)"

echo "############ ARM B: C=1 with the C=2 knob stack (are the knobs safe?)"
OUTB=$R/example/out/fa_c1_knobs; mkdir -p "$OUTB"
cd "$R" || exit 1
HWSIM_META_EVICT_IO_MAX=4 HWSIM_META_EVICT_TO_IO=1 HWSIM_SPILL_PREFER_MMU=1 \
  HWSIM_META_REFOLD=1 HWSIM_SPILL_EW_TARGET=13 HWSIM_ACCUM_RANK=3 \
  HWSIM_SPILL_EW_TO_MMU=1 HWSIM_TAKELAST_RANK=1 \
  HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42 ELASTICY_FLASH_DECODE_CHUNKS=1 \
  $PY scripts/run_flow.py dynamic_combined_elasticy_fa -c -d -x -p --out-dir "$OUTB" \
  > "$SP/c1B_cdxp.log" 2>&1
echo "  pnr exit=$?"
"$SP/replay_outdir.sh" "$OUTB" c1B 2>&1 | grep -E "DEADLOCK|Test complete|ERRORs|mx seen" | sed 's/^/  /'
