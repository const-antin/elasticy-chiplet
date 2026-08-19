#!/usr/bin/env bash
# Structural Bluesim sweep over the flash attention cascade fixtures.
#
# Two stages per fixture: the fixture's mkPackedConfigsSmoke encodes
# instructions.hex into the cwd, then the ModernHeteroSystem simulator replays
# it. Stage 2's binary does not depend on the fixture (instructions.hex is read
# at runtime via mkRegFileLoad), so it is built once and only re-run per
# fixture.
#
# This checks drain/deadlock/end-token behaviour, not numeric results: elasticy
# synthesizes reader payloads and its ALU is a stub, so values are meaningless
# by construction. Numeric coverage lives in dfsim/rustsim.

set -u
cd "$(dirname "$0")/.." || exit 1

FIXTURES=(
  flash_attention_full_cascade_tc1_manual
  flash_attention_full_cascade_tc2_manual
  flash_attention_full_cascade_tc4_manual
  flash_attention_full_cascade_tc6_manual
  flash_attention_full_cascade_tc8_manual
  flash_attention_full_cascade_tc12_manual
  flash_attention_full_cascade_tc1024_manual
  flash_attention_full_cascade_multiinv_manual
  flash_attention_full_cascade_multictx_s4
)

SIM=build/bin/mkModernHeteroSystemTest_b_sim
OUT=fa_runs
mkdir -p "$OUT"

if [ ! -x "$SIM" ]; then
  echo "FATAL: fabric simulator not built at $SIM" >&2
  exit 1
fi

printf '%-46s %-10s %-10s %s\n' FIXTURE RESULT CYCLES DETAIL
for f in "${FIXTURES[@]}"; do
  cfg="test/$f/PackedConfigs.bsv"
  if [ ! -f "$cfg" ]; then
    printf '%-46s %-10s %-10s %s\n' "${f#flash_attention_full_cascade_}" MISSING - "no PackedConfigs.bsv"
    continue
  fi

  enc="$OUT/${f}.encode.log"
  run="$OUT/${f}.run.log"

  # Stage 1: encode this fixture's instruction stream.
  if ! make TOPFILE="$cfg" TOPMODULE=mkPackedConfigsSmoke b_all > "$enc" 2>&1; then
    printf '%-46s %-10s %-10s %s\n' "${f#flash_attention_full_cascade_}" ENCODE_FAIL - "see $enc"
    continue
  fi

  # Stage 2: replay it on the prebuilt fabric.
  "$SIM" > "$run" 2>&1
  rc=$?

  cycles=$(rg -o 'at cycle [0-9]+' "$run" 2>/dev/null | tail -1 | rg -o '[0-9]+')
  : "${cycles:=-}"

  if rg -q 'DEADLOCK DETECTED' "$run" 2>/dev/null; then
    stuck=$(rg -c '^DONE_DBG' "$run" 2>/dev/null || echo 0)
    printf '%-46s %-10s %-10s %s\n' "${f#flash_attention_full_cascade_}" DEADLOCK "$cycles" "$stuck DONE_DBG lines"
  elif rg -q 'Test complete at cycle' "$run" 2>/dev/null; then
    acks=$(rg -c 'ET_ACK' "$run" 2>/dev/null || echo 0)
    printf '%-46s %-10s %-10s %s\n' "${f#flash_attention_full_cascade_}" DRAINED "$cycles" "$acks end-token acks"
  else
    printf '%-46s %-10s %-10s %s\n' "${f#flash_attention_full_cascade_}" UNKNOWN "$cycles" "rc=$rc, see $run"
  fi
done
