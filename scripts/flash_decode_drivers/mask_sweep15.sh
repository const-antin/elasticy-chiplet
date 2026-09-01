#!/usr/bin/env bash
# The 15-cell ragged-mask flash-decode sweep: C in {1,2,4,8,16} x S in {1,2,4}.
#
# WHY THE KNOBS BELOW ARE NOT OPTIONAL
# ------------------------------------
# Every deadlock in this saga is one bug wearing three hats: something gets its
# OWN COLOR next to attention, `phase_concat`'s greedy window can then no longer
# pack color_9 (o_proj) into attention's phase, and the attention->o_proj
# crossing becomes a release-on-end-token barrier. packed_packing.rs:966 states
# the consequence exactly: "forcing a real phase boundary that cannot drain (the
# consumer phase never starts, so NO BUFFER SIZE HELPS)". That is why every
# buffer/slack experiment in MASK_HANDOFF*.md moved nothing, and why dfsim --
# which has no phases -- drains for graphs that wedge on the fabric.
#
#   * ELASTICY_MASK_META_COLOR=8        mask metadata -> attention color.
#     RAGGED_MASK_META=13 was meant to dodge color_8's PMU budget, but colors
#     8 and 13 form a CYCLE (attention feeds the per-request count in, the
#     num_kv_heads re-expansion feeds it back), so contract_color_cycles merges
#     them into bundle [8,13] anyway. The separate color buys no capacity and
#     costs color_9 its seat.
#   * ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0   (C>1 only) same bug, already
#     documented at dynamic_combined_elasticy.py:790.
#   * HWSIM_SPILL_* / HWSIM_META_* spill below the fabric limit so the merged
#     phase actually fits (CU 16 / MMU 16 / PMU 36 / IO 12).
#
# Knobs are chosen PER C: the spill set is C=2-tuned and is known to break C=1,
# which completes with none of them.
#
#   mask_sweep15.sh [C_list] [S_list]      default: "1 2 4 8 16" "1 2 4"
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
CS="${1:-1 2 4 8 16}"; SS="${2:-1 2 4}"
MAXPAR="${MASK_SWEEP_MAXPAR:-5}"   # concurrent Bluesim replays

# Capacity relief. Needed at EVERY C here (unlike the unmasked decode layer,
# where C=1 wanted no knobs): the mask chain costs ~5 PMU in the attention
# colour, and colour_8 must still leave room for colour_9. Measured colour_8
# PMU (native+reserved, capacity 36): 37 with none of these -> PnR error;
# 36 with T1 off + additive apply; 32 with the spill set; and only the FULL
# stack below merges colour_9 back in (colour_8_colour_9_colour_10 @ 29+7).
SPILL="HWSIM_META_EVICT_IO_MAX=3 HWSIM_META_EVICT_TO_IO=1 HWSIM_SPILL_PREFER_MMU=1 \
HWSIM_META_REFOLD=1 HWSIM_SPILL_EW_TARGET=${EW_TARGET:-13} HWSIM_SPILL_EW_TO_MMU=1"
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
  predicate) MASK="ELASTICY_RAGGED_MASK=1 ELASTICY_MASK_META_COLOR=8 ELASTICY_MASK_PRESCAN_T1=0 ELASTICY_MASK_APPLY_ADD=1 HWSIM_PIN_COLORS=8,9"
             # TABLE-READ index (PRESCAN_CTR deliberately UNSET): it carries the
             # GLOBAL padded-axis position and is chunk-invariant.
             # ELASTICY_MASK_PRESCAN_CTR=1 is C=1-ONLY -- at C>1 ctr_source is
             # the PER-CHUNK count, so base = pos*tileN is a within-chunk
             # offset and every chunk but the first masks the wrong columns.
             # HWSIM_PIN_COLORS=8,9 forces colour_9 into attention's phase so
             # the layer no longer depends on inert-chain ballast for it.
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
    env_str="$MASK $SPILL ELASTICY_FLASH_DECODE_CHUNKS=$c ELASTICY_SCALE_SEQ=$s"
    if [ "$c" != "1" ]; then
      # Same own-colour bug as the mask metadata, already documented at
      # dynamic_combined_elasticy.py:790. Note the DEFAULT (1) is the broken one.
      env_str="$env_str ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0"
    fi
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
