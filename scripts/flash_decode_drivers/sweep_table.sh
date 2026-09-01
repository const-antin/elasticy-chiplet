#!/usr/bin/env bash
# Markdown results table for the staged mask sweep.
#
#   sweep_table.sh [C_list] [S_list]
#
# Reads the arms mask_sweep15.sh produces (sp_m_c<C>_s<S>_*). Every cell is
# reported with its own provenance -- instructions.hex md5 and the phase plan --
# because a cell that silently replayed a neighbour's program or fell out of the
# pinned phase is not a data point (see sweep_par2.sh's guards).
set -u
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=$R/example/out/fa_runs_logs
CS="${1:-1 2 4 8 16}"; SS="${2:-1 2 4}"

printf '| C | S | cycles | verdict | invocations | phase | prog md5 |\n'
printf '|---|---|---|---|---|---|---|\n'
for c in $CS; do for s in $SS; do
  lbl="m_c${c}_s${s}"; b=$SP/sp_${lbl}_bsim.log; f=$SP/sp_${lbl}_cdxp.log
  if [ ! -f "$f" ]; then printf '| %s | %s | - | (not compiled) | - | - | - |\n' "$c" "$s"; continue; fi
  # STALE-LOG GUARD: only trust a bsim log newer than this arm's compile log.
  if [ ! -f "$b" ] || [ ! "$b" -nt "$f" ]; then
    why=$(grep -aoE "cannot supply|Some stages failed" "$f" | head -1)
    printf '| %s | %s | - | SKIP/STALE %s | - | - | - |\n' "$c" "$s" "${why:-}"; continue
  fi
  cyc=$(grep -aoE 'Test complete at cycle [0-9]+' "$b" | tail -1 | grep -oE '[0-9]+')
  if [ -n "$cyc" ]; then verdict="complete"; else
    cyc=$(grep -aoE 'DEADLOCK DETECTED at cycle [0-9]+' "$b" | tail -1 | grep -oE '[0-9]+')
    verdict="${cyc:+DEADLOCK}"; verdict="${verdict:-NO TERMINATOR}"
  fi
  inv=$(grep -ac 'is_last=1' "$b")
  ph=$(grep -aoE "^Phase 'color_[a-z0-9_]*'" "$f" | grep -aE "color_8[_']" | head -1 | sed -nE "s/^Phase '([a-z0-9_]+)'/\1/p")
  md5=$(md5 -q /tmp/sweep_par/$lbl/instructions.hex 2>/dev/null | cut -c1-8)
  printf '| %s | %s | %s | %s | %s | %s | %s |\n' "$c" "$s" "${cyc:--}" "$verdict" "$inv" "${ph:--}" "${md5:--}"
done; done
