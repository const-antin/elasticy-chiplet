#!/usr/bin/env bash
# The 15-cell ragged-mask flash-decode sweep: C in {1,2,4,8,16} x S in {1,2,4}.
#
# The compiler packs the annotated attention stage without spill/refold flags.
# Mask algorithm selection below is independent of packing.
#
#   mask_sweep15.sh [C_list] [S_list]      default: "1 2 4 8 16" "1 2 4"
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
CS="${1:-1 2 4 8 16}"; SS="${2:-1 2 4}"
MAXPAR="${MASK_SWEEP_MAXPAR:-5}"   # concurrent Bluesim replays

# ELASTICY_MASK_PRESCAN_T1=0 -- the T1 buffer costs a PMU and MASK_HANDOFF_2's
#   own scoreboard shows it moves nothing (10,201 -> 10,321 is noise).
# ELASTICY_MASK_APPLY_ADD=1 -- qkt + (mask-1)*BIG instead of qkt*mask + ...:
#   3 nodes not 5, no Broadcast, and bit-exact on valid columns.
# MASK_MODE=lmask (default) | predicate
#
#   lmask     -- ELASTICY_LMASK: analytic denominator correction in the FINALS
#                colour. Pad rows are exactly zero in k_cache and v_cache, so a
#                pad position scores q.0 = 0, contributes 0 to O, and pollutes
#                only l, by exactly n_invalid*exp(-m_final). Subtracting that in
#                the epilogue is EXACT and adds no edge to the attention ring.
#                CAVEAT: relies on pad cache rows being zero -- true by
#                construction in this harness, NOT true under KV-cache slot reuse.
#   predicate -- ELASTICY_RAGGED_MASK: the per-step mask zipped into the
#                cascade. Kept for A/B. Every variant of this tried to date
#                deadlocks at ~10.3k, including one that satisfies both phase
#                screens (K8T0A, 2026-08-31).
case "${MASK_MODE:-predicate}" in
  lmask)     MASK="ELASTICY_LMASK=1" ;;
  predicate) MASK="ELASTICY_RAGGED_MASK=1 ELASTICY_MASK_PRESCAN_T1=0 ELASTICY_MASK_APPLY_ADD=1"
             # TABLE-READ index (PRESCAN_CTR deliberately UNSET): it carries the
             # GLOBAL padded-axis position and is chunk-invariant.
             # ELASTICY_MASK_PRESCAN_CTR=1 is C=1-ONLY -- at C>1 ctr_source is
             # the PER-CHUNK count, so base = pos*tileN is a within-chunk
             # offset and every chunk but the first masks the wrong columns.
             # PRESCAN_CTR uses Tag_FlatMapCounter for the per-step index
             # instead of an off-chip position table. dfsim has no operator
             # for it, so `-d` must be dropped or run_flow exits 1 with
             # "DF sim attach failed: unsupported operator" even though PnR
             # succeeded. Bluesim does not need dfsim.
             export FD_FLOW_FLAGS="${FD_FLOW_FLAGS:--c -x -p}" ;;
  *) echo "unknown MASK_MODE=$MASK_MODE"; exit 1 ;;
esac

specs=()
for c in $CS; do
  for s in $SS; do
    env_str="$MASK ELASTICY_FLASH_DECODE_CHUNKS=$c ELASTICY_SCALE_SEQ=$s"
    specs+=("m_c${c}_s${s}:$env_str")
  done
done

echo "=== ${#specs[@]} cells, $MAXPAR replays at a time ==="
i=0; group=()
for sp in "${specs[@]}"; do
  group+=("$sp"); i=$((i+1))
  if [ ${#group[@]} -ge "$MAXPAR" ] || [ $i -eq ${#specs[@]} ]; then
    bash "$R/scripts/flash_decode_drivers/sweep_par2.sh" "${group[@]}"
    group=()
  fi
done
echo MASK_SWEEP15_DONE
