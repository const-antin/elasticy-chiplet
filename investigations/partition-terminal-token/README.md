# Parallelize lane terminal boundary

Baseline: main commit `88ead75b` (includes the DFSIM singleton replay fix
`15bd0455`). That replay fix does not change the partition-boundary failure.

A frontend `Parallelize` returns independent complete streams, but the raw
`StepParallelize` routing operator deliberately preserves incoming tags. In a
four-lane round-robin split only lane 3 receives the input's final outer stop.
After reshaping, lanes 0–2 end at `st=3` while lane 3 ends at `st=4`. The full
shared-weight GEMM amplifies this into the final operand mismatch `st=7` vs `8`.
Payload counts and the separate End tokens remain correct.

The compiler fix removes the input's old outer closure with Flatten, routes the
body with unchanged StepParallelize, then uses existing PromoteOuter on each
output to restore its own terminal boundary. This mirrors the existing
StaticReassemble lowering. Downtiling implements each PromoteOuter with
Rotate + PromoteOuter. No hardware operator, fabric, bandwidth, or PMU replay
behavior changes. Reference/Buffer-typed Parallelize keeps its existing lowering:
PromoteOuter has separate legacy reference semantics in DFSIM, outside this
data-stream fix. The fix adds one common Flatten plus two metadata operators
per lane; full-workload packing and runtime still require validation.

## Portable hardware reproduction

Prerequisites: Bash, GNU make, a working Bluespec compiler/Bluesim installation,
a C++ compiler, and Python 3 as required by the repository's normal build.
Put `bsc` on PATH or set `BSC` to its executable. No submodule, generated GEMM
protobuf, cached hardware model, or machine-specific path is needed for this
small hardware probe.

From the repository root:

```sh
investigations/partition-terminal-token/run.sh
```

The runner builds production operators in a fresh temporary directory and
removes it on exit. It first requires the original topology to print
`FAIL per-lane outer boundary` (three lanes at 3, one at 4). It then checks six
normalized cases: 1, 2, and 5 logical tiles per lane, with 1 or 3 physical row
tiles each, all under unequal downstream backpressure. Every normalized case
must print `PASS per-lane outer boundary`, with every lane ending at 4. The
probe also checks payload order, tile count, and reshaped `t_st=0`.

The baseline failure is intentional; the script exits successfully only when
that failure reproduces and every normalized case passes. It checks output
markers because the make simulation target does not propagate `$finish` status.

## Compiler and DFSIM regressions

Prerequisites: the repository's Rust toolchain, Cargo dependencies and protobuf
compiler. Initialize the pinned protobuf submodule, then run from repository
root:

```sh
git submodule update --init hwsim/step_perf_ir
cargo test --manifest-path hwsim/Cargo.toml --lib parallelize_restores_each_lane_boundary
cargo test --manifest-path hwsim/Cargo.toml --test parallelize_terminal_boundary
cargo test --manifest-path hwsim/Cargo.toml --lib step_parallelize
```

The parser regression requires the actual closure-removal/restoration wiring;
it fails before the fix. The DFSIM regression executes production Flatten,
StepParallelize, Rotate, PromoteOuter and TiledReshape across 12 combinations
of 2/4 lanes, 1/2/5 logical tiles per lane and 1/3 physical row tiles. It checks
all payloads and stop tags, the reshaped `t_st`, exact count, and final End.
Existing raw StepParallelize tests continue to enforce unchanged tag-forwarding
and lane-hold semantics.

The whole parser module also contains tests requiring absent generated `.pb`
fixtures and independent fabric-capacity tests. Report those separately rather
than interpreting them as terminal-boundary regressions.

This probe proves the boundary correction. It does not claim completion or a
performance measurement for the full GEMM, which must be recompiled, checked
for metadata-slot/port capacity, placed, and simulated separately.

Validated tool versions: Bluespec 2025.07 (282e82e), rustc 1.92.0.
