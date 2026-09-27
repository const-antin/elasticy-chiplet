# DFlash column partition framing repair

## Failure

The channel4 DFlash layer's strict lowered simulation failed at Q-projection GEMM nodes 113/114 (`st=1` versus `st=0`). The independent hardware capacity probe reached the same class of failure at cycle 50290, MMU (5,5), sid1: replay rank1, size40, repeat8. Its activation operand correctly terminates each 40-tile K row. Its weight operand partitions a 128×2560 logical matrix into 128×640 K chunks: eight physical rows, 160 physical columns, 40 columns per chunk.

The existing multi-row column partition fell through to scalar retiling and did not preserve the physical row boundaries. This is distinct from the earlier Mamba row partition/concatenation defects. It is not an RMU spill error.

## Repair

`Downtiler::visit_retile_streamify` now uses the existing forward PMU block permutation for aligned multi-row column partitions. A rank1 buffer collects physical row heads, emits chunk-major rows, and two Flatten operations remove the extra grouping axes. Its size hint is the original physical row width; storage limit holds all row heads required by the permutation. Physical row counts 2–32 and physical column counts ≤255 are supported by this path. Single-row vector partitioning remains unchanged. Larger row groups still take the existing path; this does not establish correctness for them.

This preserves each physical tile's data and emits the required per-row and per-chunk stops. It uses existing hardware behavior and introduces no BSV changes. Capacity and spill support must still be checked: the DFlash weight partition holds eight 160-tile row heads (1280 tiles), exceeding one 1024-tile PMU's local capacity.

## Verification

Before the fix, an independent target-shaped reader comparison for 64×128 → 64×64 column partition failed with stop mismatch. After the fix, eight release tests pass: strict BinaryMap checks, all prior Mamba row regressions, column framing, and a tagged nonzero payload test across two matrices. The payload test extracts the compiler's PMU configuration and verifies the complete chunk-major permutation and stop sequence.

Exact graph strict lowered simulations all finish successfully:

- DFlash channel4: 159966 cycles.
- Mamba output8: 5238 cycles.
- Mamba output8-norm2: 5234 cycles.

These are lowered simulator cycles, not hardware performance or numerical model validation. Before/after logs and hashes are under `artifacts/hierarchical-models/hardware-debug/dflash-column-fixed/`.

Reproduce with:

```sh
cargo test --manifest-path hwsim/Cargo.toml --release --test retile_vector_stop_tokens --test binary_map_stop_tokens
HWSIM_DF_SIM_TIMEOUT_SECS=180 hwsim/target/release/pnr --pb artifacts/hierarchical-models/dflash-mlp-timing/channel4/layer.pb --dfsim-only --out-dir artifacts/hierarchical-models/hardware-debug/dflash-column-fixed/dfsim
```
