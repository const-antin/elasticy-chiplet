#!/usr/bin/env bash
# Reproduce the published-size DFlash layer (rolled schedule, ISL 64, block 16)
# end to end: STeP compile + numerical check, placed configs, and the DAM/Bluesim
# run on the monolithic-n4-4x4 fabric (4x4 DAM nodes, GRID_N=1 per node).
#
# Integrated graph and validated reference placement (2026-09-25):
#   layer.pb          sha256 0a5b7489d29554a76c1134e1b2e515aae26949b7e1279442e2282b9d57b57d20
#   PackedConfigs.bsv sha256 c15fe0fb8c3be46b88772076e8c98ae5b9a37f44cbcee8b469ff6fa31f78961d
#   CHIPLET_EXECUTION_CYCLES=472803, all 16 nodes completed.
#
# hwsim packing is not deterministic across processes even with fixed seeds,
# and this layer fills kv_projection exactly (34 of 34 free PMUs), so most
# packings do not fit. By default the committed placement in reference/ is
# used; --rerun-pnr places afresh, retrying pack seeds until the phases fit.
# A fresh seed-4 placement fit but stalled in hardware on this integrated branch.
#
# Usage: investigations/dflash-layer/reproduce_published_elasticy.sh [--rerun-pnr] [--no-sim]
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"
rerun_pnr=0 sim=1
for arg in "$@"; do
  case $arg in
    --rerun-pnr) rerun_pnr=1 ;;
    --no-sim) sim=0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done
variant=published-residual-pt
reference=investigations/dflash-layer/reference/$variant
step_out=artifacts/dflash-layer/$variant
hw_out=artifacts/new-models-elasticy/dflash-$variant
flow=artifacts/new-models-elasticy/dflash-$variant-flow

if [ ! -f step_tl/step-perf/Cargo.toml ] || [ ! -f hwsim/step_perf_ir/proto/graph.proto ]; then
  git submodule update --init --recursive step_tl hwsim/step_perf_ir
fi
if [ ! -f step_tl/src/proto/graph_pb2.py ]; then
  mkdir -p step_tl/src/proto
  protoc --proto_path=step_tl/step_perf_ir/proto --python_out=step_tl/src/proto \
    step_tl/step_perf_ir/proto/{datatype,func,ops,graph}.proto
fi

# 1. Local STeP numerical simulator (with log/softplus) for validate.py.
[ -f artifacts/step-perf-softplus/python/step_perf/__init__.py ] ||
  investigations/mamba-dit-semantics/build_simulator.sh

# 2. STeP graph + numerical check against the PyTorch reference (deterministic).
PYTHONPATH=artifacts/step-perf-softplus/python python3.11 \
  investigations/dflash-layer/validate.py --schedule rolled --dtype float32 \
  --isl 64 --block-length 16 --out "$step_out"

# 3. Placed configs.
if [ $rerun_pnr = 1 ]; then
  (cd hwsim && cargo build --offline --release --bin pnr \
     --config 'profile.release.package.symbolica.opt-level=0')
  for seed in 2 1 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
    rm -rf "$hw_out"
    if (cd hwsim &&
        HWSIM_DESIGN=../designs/monolithic-n4-4x4.json HWSIM_PACK_ITERS=200000 \
        HWSIM_ANNEAL_ITERS=10000 HWSIM_PLACER_SEED=42 HWSIM_PACK_SEED=$seed \
          target/release/pnr --pb "../$step_out/layer.pb" --out-dir "../$hw_out" \
          > "../$step_out/pnr-seed$seed.log" 2>&1); then
      echo "placed with HWSIM_PACK_SEED=$seed"; break
    fi
    echo "HWSIM_PACK_SEED=$seed did not fit; see $step_out/pnr-seed$seed.log"
  done
  [ -f "$hw_out/graph/PackedConfigs.bsv" ] || { echo "no pack seed fit" >&2; exit 1; }
else
  mkdir -p "$hw_out/graph"
  cp "$reference/PackedConfigs.bsv" "$reference/bluesim_channel_map.json" "$hw_out/graph/"
fi
shasum -a 256 "$step_out/layer.pb" "$hw_out/graph/PackedConfigs.bsv"

[ $sim = 1 ] || exit 0

# 4. DAM/Bluesim run: mock tensor data, 2 read / 1 write off-chip tiles per cycle.
mkdir -p "$flow"
ln -sfn "$repo/$step_out" "$flow/step"
ln -sfn "$repo/$hw_out" "$flow/hwsim"
# Prefer Homebrew LLVM when it is installed; otherwise the DAM backend uses
# clang++ from PATH. An explicit CXX always wins.
if [ -z "${CXX:-}" ] && [ -x /opt/homebrew/opt/llvm/bin/clang++ ]; then export CXX=/opt/homebrew/opt/llvm/bin/clang++; fi
python3.11 investigations/new-models/prewarm_dam_nodes.py
DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
DAM_OFFCHIP_READ_REFILL=2 DAM_OFFCHIP_WRITE_REFILL=1 DAM_OFFCHIP_REFILL_PERIOD=1 \
  python3.11 scripts/run_flow.py "dflash-$variant" -e --out-dir "$flow" \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --design monolithic-n4-4x4 --elasticy-backend dam \
  --dam-timeout-secs 7200 --dam-max-cycles 1500000
