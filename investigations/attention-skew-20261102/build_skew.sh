#!/bin/bash
set -euo pipefail
root=/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029
work=$root/validation/skew-compiler
export PATH=/home/hossfeld/.cargo/bin:$PATH PYO3_PYTHON=/usr/bin/python3 RUSTUP_TOOLCHAIN=1.92.0
export CARGO_TARGET_DIR=$root/hwsim/target
cp "$CARGO_TARGET_DIR/release/pnr" "$work/baseline-pnr"
trap 'cp "$work/baseline-pnr" "$CARGO_TARGET_DIR/release/pnr"' EXIT
cd "$work/hwsim"
cargo test --release --lib scan_placement::tests -- --test-threads=1 > "$work/tests.log" 2>&1
cargo build --release --bin pnr > "$work/build.log" 2>&1
cp "$CARGO_TARGET_DIR/release/pnr" "$work/scan-pnr"
sha256sum "$work/baseline-pnr" "$work/scan-pnr" > "$work/compiler-sha256.txt"
printf 'passed\n' > "$work/build-state.txt"
