# Static shared-reader lane terminal repair

The original downtiled shared-weight reader sends the final global stop only to the final round-robin lane. Earlier lanes end at physical stop 2; three restoring reshapes produce stop 5 instead of the activation operand's stop 6. `StepParallelize` itself preserves tags as documented.

The compiler now recognizes a balanced, complete static flat stream whose outputs each immediately restore a static axis. Each lane receives `Flatten(rank=3)` followed by `TiledReshape(chunk_size=total logical tiles per lane)`. Flatten removes the global terminal boundary without changing row or ordinary tile boundaries; the reshape reconstructs the independent per-lane terminal. These nodes preserve the per-lane logical shape and introduce no frontend dimension.

Eligibility requires rank 0, at least two lanes, one-tile uniform switching, a positive static one-axis producer extent divisible by lane count, lane count extent at most 65535, no replicated operators, and sole immediate rank-0 non-padding/non-add-outer static reshape consumers with matching total extent. Unknown, ragged, higher-rank, nonuniform, replicated, missing-restorer and shared-consumer cases retain the original lowering. Existing PMU replay folding is unchanged.

## Regression evidence

The actual reader/flatten/parallelize/three-reshape topology is lowered and executed with native dataflow operators, bounded channels, and tagged payloads. An independent shape odometer checks every lane against the activation-side shape, including all interior stops, the terminal stop, payload ordering and exactly one End. Cases cover 1, 2 (selected tile shape), and 4 logical tiles per lane (multiple outer blocks), with logical tiles 256×128 and physical tiles 16×16.

Before repair: `red.log` records an assertion failure on lane 0, beat 127: actual stop 5, expected 6. After repair: `green.log` records 3 tests passed, 0 failed. Additional tests cover scope exclusions, 65535/65536 extent bounds, and corrected per-lane metadata `[2,16,8]` for every normalizer.

Reproduce from `hwsim`:

```sh
cargo test --offline --release --lib parallel_terminal_tests -- --nocapture --test-threads=1
cargo build --offline --release --bin pnr
```

No hardware source or model build is required for this repair. Full DAM validation is a separate parent-agent run; these regressions do not claim that full system has completed.

Release PNR rebuild completed successfully (exit 0; `pnr-build.log`). Binary: `hwsim/target/release/pnr`; SHA256 `0b51acc4e48e370c094eb77f52f67e34eff35e4d9eac89398fdbb9f902a3e521`.

## Superseded by PR #68

At the user's direction, the guarded downtiler workaround and its test-module
registration were removed in favor of PR #68's frontend Flatten + per-lane
PromoteOuter lowering. The old fixture is retained as `superseded_tests.rs` for
historical evidence only. Its green logs do not validate the PR implementation.
Fresh PR parser/DFSIM tests and the full minimum-traffic run are recorded separately.
