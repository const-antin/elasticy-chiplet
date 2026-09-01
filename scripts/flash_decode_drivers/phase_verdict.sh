#!/usr/bin/env bash
# Compile-time deadlock triage: is color_9 (o_proj) in the SAME phase as
# color_8 (attention)?
#
# If it is not, the attention->o_proj crossing gets a rank-15
# release-on-end-token barrier and the run cannot drain, whatever the graph
# details -- "the consumer phase never starts, so no buffer size helps"
# (packed_packing.rs:966). This is readable from the compile log alone, so
# triage every arm here BEFORE spending a Bluesim replay on it.
#
#   phase_verdict.sh <label>...        reads example/out/fa_runs_logs/sp_<label>_cdxp.log
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=$R/example/out/fa_runs_logs
for lbl in "$@"; do
  f="$SP/sp_${lbl}_cdxp.log"
  if [ ! -f "$f" ]; then printf '%-10s  NO LOG\n' "$lbl"; continue; fi
  # the phase line that owns color_8, as emitted by phase_concat
  p8=$(grep -aoE "^Phase 'color_[a-z0-9_]*' \(ctxs \{[^}]*\}\)" "$f" \
       | grep -aE "color_8[_']" | head -1)
  name=$(printf '%s' "$p8" | sed -nE "s/^Phase '([a-z0-9_]+)'.*/\1/p")
  case "_${name}_" in
    *_color_9_*) v="OK   color_9 shares attention's phase" ;;
    "__")        v="???  no color_8 phase found" ;;
    *)           v="WEDGE color_9 is NOT in attention's phase" ;;
  esac
  bund=$(grep -aoE "Topological bundle order: .*" "$f" | head -1 | cut -c26-)
  printf '%-10s  %-46s  phase=%s\n' "$lbl" "$v" "${name:-none}"
  [ -n "$bund" ] && printf '            bundles %s\n' "$bund"
  grep -aE "BARRIER CAPACITY|exceed capacity" "$f" | sed 's/^/            /' | head -3
done
