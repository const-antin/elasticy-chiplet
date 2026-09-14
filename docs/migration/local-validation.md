# Local consolidation validation

## Source and repository structure

- The three selected baseline histories are ancestors of the consolidation branch.
- Verified PMU implementation/types/memory-wrapper match 732ef6b3 byte-for-byte.
- The frontend matches e7ebd6aa byte-for-byte except relocating its submodule declarations to the root.
- DAM Parameters, Types, ChipletSystem and HandshakeInput remain exact baseline files.
- `docs/migration/source-verification.json` records these checks.
- Fresh clone of the local consolidation branch successfully ran `scripts/bootstrap.sh` with local URL overrides for the exact external dependency objects. This verifies root/nested submodule paths and pins; it does not test remote access permissions.

## Parent and frontend checks

- 6 unittest cases passed: reader-hex generation, DAM forced rebuild, and monorepo FPGA branch safety.
- 15 DAM backend/cache and C++ wrapper tests passed.
- 4 tiny decode tests passed, including numerical output and KV writeback.
- The initial broader frontend run passed 2 MoE cases and skipped 2 opt-in hardware cases; 2 ownership assertions failed before updating the parent integration expectations to the verified frontend's documented ownership.
- Q lives on owner 0, live K/V on final-lane owner 2, normalization on column owners 0/1, and final reassembly on owner 0. Output storage remains unassigned. No frontend implementation was changed to satisfy these tests.
- Legacy per-component updater exits with a clear diagnostic in the monorepo. FPGA helper regression demonstrates it cannot switch the enclosing monorepo branch.

Commands from repository root:

```sh
python3.11 -m unittest tests.test_emit_dfsim_reader_hex tests.test_dam_force_rebuild tests.test_monorepo_branch_safety
python3.11 -m pytest -q tests/test_tiny_decode_chiplet.py
python3.11 -m pytest -q elasticy/sim/dam/tests/test_backend.py elasticy/sim/dam/tests/test_cxx_wrapper.py
```

## Frontend-to-compiler smoke run

```sh
CARGO_TARGET_DIR=/private/tmp/elasticy-consolidation-cargo CARGO_NET_OFFLINE=true \
  python3.11 scripts/run_flow.py tiny_linear_tp_row -c -p \
  --out-dir /private/tmp/elasticy-consolidation-tiny-tp
```

Passed: frontend graph/data generation, compiler lowering, placement and packed configuration generation. Log: `/private/tmp/elasticy-consolidation-tiny-tp.log`.

The generated `PackedConfigs.bsv` also compiled and ran through `mkPackedConfigsSmoke` against this RTL, reporting `PackedConfigs: touched all configs (0..27)`. Encoder log: `/private/tmp/elasticy-consolidation-encoder.log`. This verifies newly generated packed configurations, rather than reusing stale instructions from another ABI.

The plain `tiny_linear` example is incompatible with this hardware configuration: it requests 8x8 tiles while the selected compiler requires multiples of 16. It was not modified as part of the consolidation; the existing `tiny_linear_tp_row` uses compatible 16x16 tiles.

See `compiler-validation.md` and `rtl-validation.md` for cross-language and hardware checks. Historical timing numbers in imported documentation are provenance, not measurements of this combined tree. Full FlashDecode cycle equivalence and full DAM hardware performance have not been established.

## Focused PMU validation

All four focused PMU tests passed: remote-chain termination (4 outputs), page reuse/backpressure (6 outputs), read issue interval (511 consecutive beats, II=1), and shared-data-port internal replay (128 inputs, 512 outputs, 4 repeats, zero mismatches under backpressure). See `pmu-validation.md` for commands and logs.

Cross-review of RTL/root changes and compiler changes found no important correctness issues. No broad full-system timing claim is made.
