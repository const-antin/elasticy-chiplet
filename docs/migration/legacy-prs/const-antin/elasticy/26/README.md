# Historical pull request: const-antin/elasticy #26

<pre>Integrate optimized single-lane DAM Bluesim models</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/26

Author: const-antin  
State: open  
Created: 2026-09-10T15:26:57Z  
Updated: 2026-09-10T15:26:57Z  
Closed: —  
Merged: —

## Description

<pre>The optimized DAM models now build through the supported backend, so changing mesh dimensions or bandwidth composes existing Bluesim workers instead of recompiling the fabric.

- Add a one-bit simulation scalar configuration (DAM default), retain selectable four-bit scalars, and derive `SCALAR_W` from the actual type.
- Remove the second physical lane from the router, chiplet wiring and DAM boundary mapping. Update the comprehensive router regression for single-lane serialization.
- Prefer Clang with `-O2`, split schedules for parallel compilation, honor `CXX`/`DAM_BUILD_JOBS`, and expose ordinary/symbolic link controls. Cache identities include compiler, scalar, optimization, link and schedule-build settings.
- Introduce protocol v3 with separate 2048-bit programming transport for scalar1 (4096 bits for scalar4). The scalar1 internal data flit remains 324 bits; the programming envelope does not widen it. DAM-RS itself is unchanged.
- Re-encode the standalone tiny-linear example against shared meta and include its encoder source and regeneration script.

This is stacked on #25 (`09ed611`); the parent integration also pins the compatible hwsim PR https://github.com/stanford-ppl/hwsim/pull/6 at `a044895`.

Validation: local BSC 2025.07/Apple Clang `-O2` full GRID_N=1 build; real 2x2/4x4/8x8/16x16 and throttled rectangular 3x2 workloads with stable binaries, initialized workers and expected output hashes. Parent `run_flow` passes at 2x2 and 8x8 with the same cached model. Transport/cache/wrapper regressions pass, nine Rust tests pass, 480 bandwidth records match BSV, runtime-location checks pass, and the router test passes all eight phases. See `sim/dam/docs/performance-integration-validation.md`.

One-bit arithmetic is a simulation-speed configuration and can change numerical results. Fresh full-model validation here covers GRID_N=1; historical GRID_N=2 Linux profiling is preserved by the parent PR. Lagos authentication expired, so this PR does not claim a fresh Linux performance measurement.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

## Raw data and patches

- [comments.json](comments.json)
- [commits.json](commits.json)
- [events.json](events.json)
- [files.json](files.json)
- [patch-provenance.json](patch-provenance.json)
- [pull.json](pull.json)
- [review-comments.json](review-comments.json)
- [reviews.json](reviews.json)
- [source.diff](source.diff)
- [source.patch](source.patch)


`source.diff` is a binary-capable, full-index merge-base-to-head diff. `source.patch` contains commit patches for the same range. `patch-provenance.json` records exact source SHAs. Original JSON preserves additional metadata.

## Detailed timeline

- 2026-09-10T15:25:58Z — Konstantin Hoßfeld — committed
- 2026-09-10T15:30:10Z — const-antin — cross-referenced

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
