#!/usr/bin/env bash
# Reproduce one published-width Mamba-130M mixer layer, length 16, on DAM/Bluesim.
# Integrated graph sha256 a02ffdf1d2b93870e391b90e53016e5991e22e7ceb47e960f6bda3121a709e63
# Integrated PackedConfigs.bsv sha256 acfbfb3f74ef5cfb3984bfccd8d1e71e7bb4aea86b1a8e1aa655c699ae5fa90c
# Integrated DAM execution: 41,429 cycles, all 16 nodes completed.
# By default use the committed placement; --rerun-pnr tries fresh pack seeds.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"
sim=1 rerun_pnr=0
for arg in "$@"; do
  case "$arg" in
    --no-sim) sim=0 ;;
    --rerun-pnr) rerun_pnr=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ ! -f step_tl/step-perf/Cargo.toml ] || [ ! -f hwsim/step_perf_ir/proto/graph.proto ]; then
  git submodule update --init --recursive step_tl hwsim/step_perf_ir
fi
if [ ! -f step_tl/src/proto/graph_pb2.py ]; then
  mkdir -p step_tl/src/proto
  protoc --proto_path=step_tl/step_perf_ir/proto --python_out=step_tl/src/proto \
    step_tl/step_perf_ir/proto/{datatype,func,ops,graph}.proto
fi

step_out=artifacts/mamba-dit-semantics/mamba-published-integrated
hw_out=artifacts/new-models-elasticy/mamba-published-integrated
flow=artifacts/new-models-elasticy/mamba-published-integrated-flow
reference=investigations/mamba-dit-semantics/reference/published-integrated

if [ ! -f artifacts/step-perf-softplus/python/step_perf/__init__.py ]; then
  investigations/mamba-dit-semantics/build_simulator.sh
fi

PYTHONPATH=artifacts/step-perf-softplus/python python3.11 \
  investigations/mamba-dit-semantics/mamba_layer.py \
  --schedule scan --length 16 --out "$step_out"
printf '{"stem": "mamba_layer"}\n' > "$step_out/config.json"

if [ "$rerun_pnr" = 1 ]; then
  (cd hwsim && cargo build --offline --release --bin pnr \
    --config 'profile.release.package.symbolica.opt-level=0')
  placed=0
  for seed in 2 1 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
    rm -rf "$hw_out"
    if (cd hwsim && \
        HWSIM_DESIGN=../designs/monolithic-n4-4x4.json HWSIM_PACK_ITERS=200000 \
        HWSIM_ANNEAL_ITERS=10000 HWSIM_PLACER_SEED=42 HWSIM_PACK_SEED="$seed" \
        target/release/pnr --pb "../$step_out/mamba_layer.pb" --out-dir "../$hw_out" \
        > "../$step_out/pnr-seed$seed.log" 2>&1); then
      echo "placed with HWSIM_PACK_SEED=$seed"
      placed=1
      break
    fi
    echo "HWSIM_PACK_SEED=$seed did not fit; see $step_out/pnr-seed$seed.log"
  done
  [ "$placed" = 1 ] || { echo "no pack seed fit" >&2; exit 1; }
else
  mkdir -p "$hw_out/graph"
  cp "$reference/PackedConfigs.bsv" "$reference/bluesim_channel_map.json" "$hw_out/graph/"
fi
shasum -a 256 "$step_out/mamba_layer.pb" "$hw_out/graph/PackedConfigs.bsv"

[ "$sim" = 1 ] || exit 0
mkdir -p "$flow"
ln -sfn "$repo/$step_out" "$flow/step"
ln -sfn "$repo/$hw_out" "$flow/hwsim"

# Reader hex sidecars are required for this graph's control inputs.
python3.11 scripts/run_flow.py mamba-published-integrated -x --out-dir "$flow"
# Prefer Homebrew LLVM when it is installed; otherwise the DAM backend uses
# clang++ from PATH. An explicit CXX always wins.
if [ -z "${CXX:-}" ] && [ -x /opt/homebrew/opt/llvm/bin/clang++ ]; then export CXX=/opt/homebrew/opt/llvm/bin/clang++; fi
python3.11 investigations/new-models/prewarm_dam_nodes.py
DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
DAM_OFFCHIP_READ_REFILL=2 DAM_OFFCHIP_WRITE_REFILL=1 DAM_OFFCHIP_REFILL_PERIOD=1 \
  python3.11 scripts/run_flow.py mamba-published-integrated -e --out-dir "$flow" \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --design monolithic-n4-4x4 --elasticy-backend dam \
  --dam-timeout-secs 7200 --dam-max-cycles 1500000
