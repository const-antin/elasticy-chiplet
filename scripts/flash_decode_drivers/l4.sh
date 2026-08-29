#!/usr/bin/env bash
# L4: the real flash-decode attention region, standalone, through prepack dfsim.
# ~60 s per arm instead of ~30 min of Bluesim on the 142-config layer, and the
# measurement is ATTRIBUTABLE (one config per operator, stable node ids).
#
#   l4.sh <label>            env knobs come from the environment
#
# Reports the one number that matters: the tile counts on the merge Sub's two
# inputs. They MUST be equal. When they differ the deeper input strands tiles,
# its End token never reaches the Sub, the Sub emits no End, `put_done()` never
# fires, `resource_busy` never clears, and the fabric stalls -- which is the
# 20-of-256-invocations deadlock, seen from the graph level.
#
# Baseline (broken): in0=12  in1=24  -> m_glob's Accum reduces NOTHING (12 in,
# 12 out where C=2 demands 6), while the re-expand still multiplies by C.
set -u
ROOT=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
LABEL="${1:-l4}"
PY="${FD_PY:-$HOME/opt/anaconda3/envs/step_tl/bin/python3.11}"
C="${FD_CHUNKS:-2}"
OUT=/tmp/fd_l4; mkdir -p $OUT
# Sidecars must sit next to the pb: dfsim's reader hex is read from there.
( cd $ROOT/step_tl && FD_GID_MERGE="${FD_GID_MERGE:-12}" FD_CHUNKS=$C \
    PYTHONPATH=src:src/proto:..:. $PY tests/test_flash_decode_region.py ) \
    > $OUT/$LABEL.build.log 2>&1
if ! grep -q "^Wrote " $OUT/$LABEL.build.log; then
  echo "  $LABEL  BUILD FAILED"; tail -3 $OUT/$LABEL.build.log; exit 1
fi
# The reader hex itself is emitted by pnr --dfsim-only's helper; regenerate it
# whenever the graph changes or the readers get stale/zero data and every Select
# panics "ctr_max must be at least 1, got 0".
( cd $ROOT/hwsim && PYTHON=$PY $ROOT/scripts/flash_decode_drivers/_emit_hex.sh ) \
    > $OUT/$LABEL.hex.log 2>&1
( cd $ROOT/hwsim && FD_PB=examples/flash_decode_region_c${C}.pb FD_TILE=16 \
    FD_SLUG=flash_decode_region_c${C} FD_TIMEOUT_SECS="${FD_TIMEOUT_SECS:-60}" \
    FD_READER_HEX_DIR=examples \
    cargo test --lib flash_decode_fixture_df_sim_channel_counts \
      -- --nocapture --test-threads=1 ) > $OUT/$LABEL.log 2>&1
D=$ROOT/hwsim/target/df_sim_examples/flash_decode_region_c${C}
DF_GRAPH=$D/graph.json DF_TRACE=$D/trace.jsonl LABEL="$LABEL" \
  python3 $ROOT/scripts/flash_decode_drivers/l4_verdict.py
# The finals invariant (TakeLast emits regions x C) is C-SCALABLE, unlike a fitted
# accum_rank, so it is reported on every run alongside the zip verdict.
DF_GRAPH=$D/graph.json DF_TRACE=$D/trace.jsonl FD_C="$C" \
  FD_BATCH="${FD_BATCH:-2}" FD_KV_HEADS="${FD_KV_HEADS:-2}" \
  python3 $ROOT/scripts/flash_decode_drivers/l4_finals.py
