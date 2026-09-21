# Optimized DAM integration validation — 2026-09-10

The integration uses shared-meta hardware prerequisite `09ed6111f1890eeb75f281d18f9109c7bf7cb6e0`
and compiler prerequisite `a044895f25740e3c570e03c53188728c93965293`.
The DAM library stays at `73e2b10793e45921829f959a700e73cc8118b03e`.

Fresh validation was performed locally on macOS/Apple Silicon with BSC 2025.07,
Clang `-O2`, one-bit scalars, one physical mesh lane, and eight compile jobs.
Lagos authentication had expired. These are correctness/reuse checks, not a new
Linux performance comparison; concurrent compilation also makes their wall times
unsuitable as benchmarks.

## Coverage

- Full `GRID_N=1` hardware build, followed by the normal atomic cached build.
- Real tiny-linear workload on 2×2, 4×4, 8×8, 16×16, and rectangular 3×2 meshes.
  The 3×2 run used credits=1, period=4. Every instance acknowledged its location
  before receiving all 23 configurations. Every run completed with drained DAM
  channels and the expected one-bit output hash. Binary hashes stayed unchanged
  across mesh sizes and locations.
- Real parent `run_flow -e --elasticy-backend dam` at 2×2 and 8×8: the small
  instruction encoder ran with `SIM_SCALAR_BITS=1`, and both runs reused cache
  `abdfff9b09a8d155b8db0b96ecd3533f9b224eb82510b9f97ff378c00e4aebbb`.
- Backend, transport and wrapper Python regressions; nine Rust unit tests.
- 480 bandwidth permission/transfer records matched the BSV arbiter cycle for cycle.
- Runtime scheduler/handshake location test passed, including guarded late setters.
- Real BSV/BDPI `GRID_N=4` harness exercised ports 0/31/32/63/64/75, including masks
  beyond 64 bits and 2048-bit programming frames. This is a transport harness,
  not a full GRID_N=4 compute-model build.
- Updated SwitchBoxFullTest passed all eight phases at cycle 63, with four-direction
  routing, VC arbitration, single-lane serialization, loopback and ejection.
- Independent BSV width probe: scalar1 => data flit324/config2003 bits;
  scalar4 => data flit1086/config2179 bits. Separate programming envelopes of
  2048/4096 bits accommodate these without widening the data interconnect.

One-bit tiny-linear output SHA-256:
`4c8db3d0d3cae3bde7d4d8111e62e01fab522e91ffc7ceb14c7cde34a8db08f0`.

Fresh full-model coverage in this integration is GRID_N=1. Earlier GRID_N=2
Linux build/performance experiments lived in the parent repository's
`dam-bluesim-prototype/docs`, removed after `9f8cbcc4` and recoverable from git
history; those measured earlier shared-meta commit `b57d857`, not this final
integration. Other supported local sizes use the generic builder.
One-bit numerical results are not claimed equivalent to four-bit arithmetic.

## Reproduce

From the parent checkout, after preparing a compatible workload:

```sh
DAM_BUILD_JOBS=8 python3 scripts/run_flow.py tiny_linear_chiplet_row -e \
  --chiplets --chiplet-grid-x 8 --chiplet-grid-y 8 --chiplet-grid-n 1 \
  --elasticy-backend dam --out-dir example/out/my_chiplet_program
```

For a standalone prepared workload, use `sim/dam/cli.py run` or
`sim/dam/benchmarks/scaling.py` from the hardware repository, as documented in
`sim/dam/README.md`. The parent archives `integration-validation.json` and
`integration-run-flow.json` with the individual reports and artifact hashes.
