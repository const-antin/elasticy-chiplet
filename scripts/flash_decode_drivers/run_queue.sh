#!/usr/bin/env bash
# Run layer arms STRICTLY ONE AT A TIME and append a compact verdict per arm to
# example/out/fa_runs_logs/QUEUE_RESULTS.txt.
#
#   run_queue.sh <C> "label:ENV=1 ENV2=2" ...
#
# Invoke this ONCE with every arm you want. Do NOT nest it behind a wait loop and
# do NOT run two copies: concurrent arms clobber elasticy/instructions.hex and
# silently corrupt results (this happened twice; arms appeared out of order).
# A lock file makes a second copy refuse to start.
set -u
ROOT=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
RES=$ROOT/example/out/fa_runs_logs/QUEUE_RESULTS.txt
LOCK=/tmp/fd_run_queue.lock
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "run_queue: another queue is active ($LOCK) -- refusing to start"; exit 1
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
C=$1; shift
# BASE must match sweep_layer.sh. Omitting the spill/meta stack silently makes
# every arm place a SPLIT phase (color_8 alone) and collapse to ~4 invocations,
# which is not a comparison against anything -- it cost a whole queue of arms.
BASE="HWSIM_META_EVICT_IO_MAX=3 HWSIM_META_EVICT_TO_IO=1 HWSIM_SPILL_PREFER_MMU=1 \
HWSIM_META_REFOLD=1 HWSIM_SPILL_EW_TARGET=13 HWSIM_SPILL_EW_TO_MMU=1 \
HWSIM_ANNEAL_SECS=30 HWSIM_PLACER_SEED=42"
# wait for anything already running
while pgrep -f "[m]kModernHeteroSystemTest" >/dev/null || pgrep -f "[l]ayer_v2.sh" >/dev/null; do sleep 10; done
for spec in "$@"; do
  label="${spec%%:*}"; extra="${spec#*:}"
  echo "[queue] === $label === $extra" | tee -a "$RES"
  env $BASE $extra "$ROOT/scripts/flash_decode_drivers/layer_v2.sh" "$C" "$label" >/dev/null 2>&1
  B=$ROOT/example/out/fa_runs_logs/l2_${label}_bsim.log
  Cl=$ROOT/example/out/fa_runs_logs/l2_${label}_cdxp.log
  if [ -f "$B" ]; then
    end=$(grep -oE 'DEADLOCK DETECTED at cycle [0-9]+|Test complete at cycle [0-9]+' "$B" | tail -1)
    e=$(grep -c ERROR "$B"); i1=$(grep -c 'step i=1 fired' "$B")
    if [ -z "$end" ]; then
      if [ "$e" -gt 0 ]; then end="FATAL ERROR: $(grep -m1 ERROR "$B" | cut -c1-60)"; else end="NO TERMINATOR"; fi
    fi
    # SPIN GUARD (plan section 10). `i1/6` is only an invocation count if the
    # step-fire distribution is BROAD. One close refiring thousands of times
    # gives a huge i1 and a nonsense "invocation" number -- f_t2 reported
    # inv=840 out of a possible 256 (i1=5040). Flag it instead of printing it.
    i3=$(grep -c 'step i=3 fired' "$B")
    spin=""
    # Spin = ONE index dominating, i.e. i1 hugely exceeds a deeper index. Do NOT
    # use an absolute i1 threshold: a healthy full run is i1 = invocations * 6
    # (3 Selects x 2 contexts) = 1536 at 256 invocations, and an absolute cap of
    # 400 flagged the FIRST fully-working run of the session as "spinning".
    if [ "$i3" -gt 0 ] && [ $((i1 / (i3 + 1))) -gt 3 ]; then
      spin="  *** SPINNING (i1=$i1 i3=$i3): invocation count MEANINGLESS ***"
    fi
    ph=$(grep -oE "^Phase 'color_8[a-z0-9_]*'" "$Cl" 2>/dev/null | head -1)$spin
    fired=$(grep -c "chunked-finals Bufferize" "$Cl" 2>/dev/null || echo 0)
    printf '  %-14s %-46s act=%-4s ERR=%-3s inv=%-4s %s deepfired=%s\n' \
      "$label" "$end" "$(grep -c 'Next config' "$B")" "$e" "$((i1/6))" "$ph" "$fired" | tee -a "$RES"
  else
    printf '  %-14s NO BSIM LOG (PnR or encode failed)\n' "$label" | tee -a "$RES"
  fi
done
echo "[queue] ALL DONE" | tee -a "$RES"
