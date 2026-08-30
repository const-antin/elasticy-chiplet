#!/usr/bin/env bash
# Longer REALISTIC examples: scale the ragged distribution, vary the chunk factor.
#
# ELASTICY_SCALE_SEQ multiplies every request's real token count and keeps the
# distribution's shape, so raggedness is preserved (at scale 2: 182..8170 tokens,
# a 45x spread). That is the realistic way to run longer examples.
#
# NOT uniform lengths. ELASTICY_UNIFORM_TOKENS is numerically tidier -- divisible
# by C means zero padding, so numerics match the unchunked graph exactly -- but no
# real serving workload is uniform, so it cannot support an argument about
# bandwidth or utilization. Ragged means padding is non-empty, so the inert mask
# (GH#3/T5) does distort numerics; these runs measure DATAFLOW and BANDWIDTH, not
# accuracy, which Bluesim cannot check anyway (mkALU returns x+y).
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
S="${LC_SCALE:-2}"
BATCH="${LC_BATCH:-32}"
for c in ${LC_CHUNKS:-1 2 4 8}; do
  rmdir /tmp/fd_run_queue.lock 2>/dev/null
  "$R/scripts/flash_decode_drivers/run_queue.sh" "$c" \
    "s${S}_c${c}:HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1 ELASTICY_SCALE_SEQ=$S ELASTICY_BATCH=$BATCH"
done
rmdir /tmp/fd_run_queue.lock 2>/dev/null
echo LONGCTX_DONE
