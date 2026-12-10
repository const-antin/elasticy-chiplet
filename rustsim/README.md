# `rustsim/` — Pure-Rust / DAM Software Simulators

This directory contains the Rust-only dataflow and fabric simulators (built as part of the `compiler` Cargo crate via `compiler/Cargo.toml`):

- `df/` — DAM software operator implementations (`AddressReader`, `BinaryMap`, `UnaryMap`, `TopKMultihot`, `Shuffle`, `KvCacheRead/Write`, `Partition`, `Reassemble`, `Buffer`, etc.) used by `run_flow.py -d --dfsim-backend software`.
- `fabric/` — Rust-level Elasticy fabric simulator (`fabric_builder.rs`, tile/router models).
- `prepack_df_sim.rs` — lowers the downtiled compiler IR graph directly onto the DAM software operators in `df/` (no PnR, no Bluespec).
- `run_df_sim.sh`, `run_df_sim_examples.sh` — helper runners for `dfsim`.
