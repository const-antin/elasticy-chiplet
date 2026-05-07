#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Top-level meta submodules (do not use --recursive here: hwsim has a stale
# gitlink `bluespec` with no .gitmodules entry, which breaks `git submodule
# update --recursive` when Git tries to recurse into hwsim.)
git submodule update --init step_tl hwsim elasticy

# hwsim: step_perf_ir holds the .proto sources for step_perf IR; build.rs runs
# prost on step_perf_ir/proto/*.proto — required for cargo build.
git -C hwsim submodule update --init step_perf_ir

# elasticy: nested submodules (e.g. bsc-contrib) are safe to recurse.
git -C elasticy submodule update --init --recursive

echo "Submodules initialized under: $ROOT"
echo "Note: hwsim may also list external/ramulator2_wrapper; init only if you need it:" \
	"(cd hwsim && git submodule update --init external/ramulator2_wrapper)"
