#!/usr/bin/env bash
# Run one differential parity test against BOTH memory backends and diff the
# PARITY records. Exits non-zero on any divergence.
#
#   res/cache_parity.sh <TOPFILE> <TOPMODULE>
#
# The PMU backend is the reference: these tests carry no golden expectation,
# because writing the stop levels down by hand risks encoding the same
# misunderstanding the cache backend already has.
#
# The failure path here is not hypothetical: it was exercised against the
# singleton-reduce-axis divergence this suite was built to find, reporting a
# non-zero exit and the diff, before that bug was fixed. Worth knowing, because
# a parity gate that can only ever report agreement is indistinguishable from
# a broken one.
#
# Each backend MUST build into its own directory. B_SIM_BUILD_DIR defaults are
# keyed by backend and definitions. Explicit paths here also isolate this suite
# from other builds of the same top module.
set -u
TOPFILE=${1:?usage: cache_parity.sh <TOPFILE> <TOPMODULE> [plusarg ...]}
TOPMODULE=${2:?usage: cache_parity.sh <TOPFILE> <TOPMODULE> [plusarg ...]}
shift 2
# Optional run-time variants of one binary. Each is a boolean plusarg the test
# reads with $test$plusargs. Building is what costs minutes here -- the whole
# design compiles per TOPMODULE -- so a test that varies its case at run time
# is built ONCE per backend and then replayed per variant in seconds.
VARIANTS=("$@")
[ ${#VARIANTS[@]} -eq 0 ] && VARIANTS=("")
cd "$(dirname "$0")/.."
OUT=build/cache-parity/$TOPMODULE
mkdir -p "$OUT"

build() {  # build <tag> <defs...>
  local tag=$1; shift
  arch -arm64 make TOPFILE="$TOPFILE" TOPMODULE="$TOPMODULE" BSC_DEFS="$*" \
      B_SIM_BUILD_DIR="$OUT/$tag" BIN_DIR="$OUT/$tag/bin" \
      b_compile_mono b_link > "$OUT/$tag.build.log" 2>&1 || {
    echo "cache-parity: $TOPMODULE failed to BUILD for '$tag'" >&2
    grep -m3 -E "^Error" "$OUT/$tag.build.log" >&2
    return 2
  }
}

sim() {  # sim <tag> <plusarg> <defs...>
  local tag=$1 arg=$2; shift 2
  local sim_args=""
  [ -n "$arg" ] && sim_args="+$arg"
  arch -arm64 make TOPFILE="$TOPFILE" TOPMODULE="$TOPMODULE" BSC_DEFS="$*" \
      B_SIM_BUILD_DIR="$OUT/$tag" BIN_DIR="$OUT/$tag/bin" \
      SIM_ARGS="$sim_args" b_sim > "$OUT/$tag.log" 2>&1
  if ! grep -q "Bluesim simulation \.\.\." "$OUT/$tag.log"; then
    echo "cache-parity: $TOPMODULE did not RUN for '$tag'" >&2
    return 2
  fi
  grep '^PARITY' "$OUT/$tag.log" > "$OUT/$tag.parity"
  if ! [ -s "$OUT/$tag.parity" ]; then
    echo "cache-parity: $TOPMODULE produced no PARITY records for '$tag'" >&2
    return 2
  fi
}

CACHE_DEFS="-D USE_CACHE_MEMORY -D CACHE_TEST_LOCAL_L2"
build pmu   ""             || exit $?
build cache "$CACHE_DEFS"  || exit $?

# Compare each PORT's record stream separately.
#
# The token output and the data output are different fabric channels, so how
# their records INTERLEAVE depends on miss latency and is not a correctness
# property -- the cache's drain goes through the L1 and can reach the shared
# L2, so it legitimately lands at a different point relative to the data than
# the PMU's BRAM access does. What must match is the sequence each port emits.
#
# Diffing the merged stream reported exactly that false positive: the singleton
# case's data and refs were each already correct and only their relative
# position differed.
overall=0
for variant in "${VARIANTS[@]}"; do
  name=${variant:-default}
  sim pmu   "$variant" ""            || exit $?
  sim cache "$variant" "$CACHE_DEFS" || exit $?
  rc=0
  : > "$OUT/$name.diff"
  for stream in REF 'OUT|DONE'; do
    label=$(echo "$stream" | tr -d "|")
    grep -E "^PARITY ($stream)" "$OUT/pmu.parity"   > "$OUT/pmu.$label"
    grep -E "^PARITY ($stream)" "$OUT/cache.parity" > "$OUT/cache.$label"
    diff -u "$OUT/pmu.$label" "$OUT/cache.$label" >> "$OUT/$name.diff" || rc=1
  done
  if [ $rc -eq 0 ]; then
    echo "cache-parity: $TOPMODULE/$name IDENTICAL ($(wc -l < "$OUT/pmu.parity" | tr -d ' ') records, per-port)"
  else
    echo "cache-parity: $TOPMODULE/$name DIVERGES (-pmu +cache)" >&2
    cat "$OUT/$name.diff" >&2
    overall=1
  fi
done
exit $overall
