#!/usr/bin/env bash
# Stamp a result with the build that produced it.
#
# Today's whole confusion was "which build produced this number". BASELINE_STATS
# records cycle counts with no submodule SHAs and no instructions.hex md5, which
# is why verify_c1.sh had to hedge that 183,432 came from "a DIFFERENT fabric
# binary and different submodule pins" -- nobody could reconstruct it.
#
# usage: provenance.sh <label> [stage_dir]
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
lbl="${1:-unlabelled}"; stage="${2:-/tmp/sweep_par/$lbl}"
printf 'PROVENANCE %s  %s\n' "$lbl" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
for r in . elasticy hwsim step_tl step_tl/step-perf; do
  [ -d "$R/$r/.git" ] || [ -f "$R/$r/.git" ] || continue
  sha=$(cd "$R/$r" && git rev-parse --short HEAD 2>/dev/null)
  dirty=$(cd "$R/$r" && [ -n "$(git status --porcelain -- '*.rs' '*.bsv' '*.py' 2>/dev/null)" ] && echo "+DIRTY" || echo "")
  printf '  %-20s %s%s\n' "$r" "$sha" "$dirty"
done
if [ -f "$stage/instructions.hex" ]; then
  printf '  %-20s %s\n' "instructions.hex" "$(md5 -q "$stage/instructions.hex" | cut -c1-12)"
fi
if [ -f "$R/elasticy/build/bin/mkModernHeteroSystemTest_b_sim.so" ]; then
  printf '  %-20s %s (%s)\n' "fabric .so" \
    "$(md5 -q "$R/elasticy/build/bin/mkModernHeteroSystemTest_b_sim.so" | cut -c1-12)" \
    "$(stat -f '%Sm' -t '%m-%d %H:%M' "$R/elasticy/build/bin/mkModernHeteroSystemTest_b_sim.so")"
fi
