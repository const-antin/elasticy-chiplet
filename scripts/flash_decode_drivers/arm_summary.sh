#!/usr/bin/env bash
# One row per arm: the two compile-time screens plus the actual Bluesim verdict.
#
# The screens (see phase_verdict.sh and MEMORY own-color-next-to-attention-
# deadlocks) are NECESSARY, not sufficient. Measured over 129 historical arms:
# all 22 completions had color_9 sharing attention's phase AND no color_13;
# 0 of 62 with color_9 out completed; 0 of 70 with color_13 present completed.
#
#   arm_summary.sh <label>...
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=$R/example/out/fa_runs_logs
printf '%-8s %-6s %-6s %-34s %-5s %s\n' ARM c9 c13 VERDICT ERR PHASE
for lbl in "$@"; do
  f=$SP/sp_${lbl}_cdxp.log; b=$SP/sp_${lbl}_bsim.log
  p8=$(grep -aoE "^Phase 'color_[a-z0-9_]*'" "$f" 2>/dev/null | grep -aE "color_8[_']" | head -1 | sed -nE "s/^Phase '([a-z0-9_]+)'/\1/p")
  case "_${p8}_" in *_color_9_*) c9=IN;;  "__") c9="-";; *) c9=OUT;; esac
  case "_${p8}_" in *_color_13_*) c13=yes;; "__") c13="-";; *) c13=no;; esac
  # STALE-LOG GUARD. A SKIPped arm (PnR failed) leaves its PREVIOUS bsim log in
  # place, and reporting that reads as a real result for this run. Measured:
  # arm M2 skipped at compile, and its 11:19 log from an earlier session was
  # reported as a 17:50 verdict. Only trust a log NEWER than this arm's own
  # compile log.
  if [ -f "$b" ] && [ -f "$f" ] && [ "$b" -nt "$f" ]; then
    v=$(grep -aoE 'Test complete at cycle [0-9]+|DEADLOCK DETECTED at cycle [0-9]+' "$b" | tail -1)
    e=$(grep -ac '\bERROR\b' "$b")
    # A hard $fatal halts Bluesim with NO terminator and exit 0 -- it reads as a
    # low-cycle deadlock unless the first ERROR is surfaced.
    [ -z "$v" ] && v="NO TERMINATOR: $(grep -aE '\bERROR\b' "$b" | head -1 | cut -c1-40)"
  elif [ -f "$b" ]; then
    v="(STALE log: older than this arm's compile -- arm did not replay)"; e="-"
  else
    v="(no bsim log)"; e="-"
  fi
  printf '%-8s %-6s %-6s %-34s %-5s %s\n' "$lbl" "$c9" "$c13" "$v" "$e" "${p8:-none}"
done
