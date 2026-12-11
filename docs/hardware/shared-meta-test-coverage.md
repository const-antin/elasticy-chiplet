# Shared meta-unit coverage audit

The expanded regression set gives **all 26 remaining legacy MU operator types
actual runtime stimulus through `mkUnifiedMeta`**. All four migrated CU
configuration types also have runtime tests through the actual CU wrapper.
This closes the previously listed missing-node and named-mode gaps; it does
not establish every possible parameter combination or a formal II=1 proof.

`res/test_shared_meta.sh` contains **38 positive test tops and 8 expected-error
tops**, all passing in the expanded run. Two positive tops are pure-control/configuration validation and two
exercise standalone reference parallelizers; test-top count is not node count.
The separate `res/test_generated_meta_cu.sh` adds Rust-generated package and
routed MU-to-CU runtime integration, which also passes. The focused Rust run
passes 33 tests (6 placement, 8 config collection, 12 packed emission, 7 scalar),
plus the explicitly invoked generated-config fixture.

## Per-operator evidence

MU test names below refer to `test/SCU/Operators/UnifiedMeta*.bsv`. Existing
routing/reference tests remain in the suite; the named coverage tests extend
them. All runtime tests check ordered consumption/output and End behavior;
applicable tests additionally exercise metadata, reference ownership and stalls.

| MU operator | Runtime coverage, including the previously missing cases |
| --- | --- |
| Broadcast | Routing/Test/Isolation plus ExtendedRouting: 1/3/4-way multicast, reversed physical bindings, independent stalls, references, End, native composition and II=1 |
| ExpandRef | Reference plus ExtendedRouting: reference and tile payloads, boundary progression/free flags, either input ending first, stalls and End |
| Flatten | Routing plus Boundary: ranks 0/1/3, below/equal/above threshold, metadata/references, stalls and II=1 |
| Partition | Partition plus PartitionBoundary: ranks 0/1/2/4, offsets 0/31/124, zero/single/multiple recipients, held selectors, top selector bits, stalls and II=1 |
| Promote | Routing plus Boundary: ranks 0/1/3, threshold cases, metadata/references, stalls and II=1 |
| PromoteOuter | Routing plus Skew: unequal 13:12 lookahead streams, input starvation, final promotion, stalls and End |
| Reassemble | Complex plus ComplexCoverage/Gather: multi-hot selectors, multiple bits mapping to one bucket, multi-token rank-2 blocks, early data End, ended-lane skipping, stalls, singleton II=1 |
| RepeatStatic | Source/Isolation plus Boundary: counts 0/3/17, tile/reference payloads, final ownership flag, stalls and II=1 |
| RepeatRef | Reference plus ExtendedRouting: reference and tile payloads, skip/boundary cases, either input ending first, stalls and End |
| Reshape | Reshape plus ComplexCoverage/HigherReshape: split_dim=0 and 2, chunk=3, retained closing inputs/padding, stop edits, stalls and II=1; missing required padding rejected |
| Rotate | Routing plus Skew: longer alternating sequences, input starvation, references and stalls |
| TiledReshape | GridReshape plus ComplexCoverage/GridEnd/GridNoPad: real-data and End-triggered padding, held End, full no-pad grids and high-rank origin shortcut, stop structure, stalls and II=1; incomplete no-pad streams rejected |
| Counter | Source/Test plus Boundary: legacy triggered and untriggered descriptors with counts 0/3/19, native count16 multicast/promotion, metadata, stalls and consecutive generated tokens |
| FlatMapCounter | Source plus Boundary: dynamic 0/1/2/4/19, varied trigger metadata, zero-length invocation, stalls and II=1 |
| Printer | Boundary: consume-only tile/reference stream, one input per cycle, no offered outputs, diagnostic output and terminal completion |
| ParallelHelper | Routing plus Skew: longer alternating sequences, input starvation, reference payloads and End |
| ParallelSync | Routing plus Skew: independent payloads/IDs, paired stop structure, input skew/starvation and asymmetric output stalls |
| Parallelize | Routing plus ExtendedRouting: shared-core factors 2/3/4, 3x5 uneven grid, row wrapping, stops, stalls and explicit scatter II=1 |
| Deparallelize | Routing plus ExtendedRouting: factors 2/3/4, unequal lane lengths 3/8/5/11, End skipping and stalls |
| EagerMerge | Complex plus ComplexCoverage/Merge: generated and external selectors, delayed selectors, multi-token blocks, late competing input, frozen arbitration under split acknowledgements |
| FilterLastTile | Boundary: counts 0/1/9, emitted marker values and stop structure, reference passthrough, stalls and End |
| StepParallelize | Routing plus ExtendedRouting: factors 2/3/4, rank2, switch counts 2/3/4/5, stalls and scatter II=1 |
| StepDeparallelize | Routing plus ExtendedRouting: factors 2/3/4, unequal lane lengths, longer switch counts, ended-lane progression and stalls |
| Select | Complex plus ComplexCoverage/Contexts/ZeroContexts: 1/2/4 contexts, trip counts 1/2/5, index enabled/disabled, late feedback End, stale discard, split acknowledgements, singleton II=1; zero configured contexts normalizes to one; zero/unequal dynamic trips rejected |
| Filter | Routing plus Boundary: exclusive and inclusive modes, tc=4/1/0, index65535, keep/drop decisions, stalls and End |
| TakeLast | Routing plus Boundary: ranks 0/1/3, t_st-based keep/drop, references and stalls |

| Migrated CU configuration | Runtime coverage |
| --- | --- |
| AccumRetile | ScalarUnitRetileTest and ScalarUnitCoverageTest: full/rank-triggered partial packing, capacity-only closure, incomplete-End discard/reset, arithmetic reconfiguration, payloads/metadata, stalls and 32-output II=1 |
| RowWiseAppend | ScalarUnitAppendThroughputTest and ScalarUnitAppendGridCoverageTest: singleton, 2x2, 3x4, 4x3 and ragged 2/4/3/3-row grids, index sweep/seek/patch/restart, metadata, stalls, II=1 and out-of-range rejection |
| ColWiseAppend | Same throughput/grid tests: row/column patch selection on regular and ragged streams, stalls/End/II=1 and out-of-range rejection |
| RetileStreamify / TiledRetileStreamify | ScalarUnitCoverageTest: **all scalars of full row and column vectors**, advance/wrap/high-rank reset, metadata, stalled data/End, II=1 on both axes; enabled mask explicitly rejected |

## Bugs exposed and fixed

Each behavior change followed a failing regression:

- Capacity-only AccumRetile closure wrapped `st - rank`; it now emits zero when
  no logical boundary reaches the configured rank. Rust scalar simulation uses
  the same saturation.
- Extraction returned a single scalar and ignored `split_row`. It now selects
  the complete row or column into output row zero and zeroes the remaining
  lanes. Rust scalar extraction matches this layout; a generic width-four
  matrix regression exercises both axes despite that simulator's current
  global tile width of one.
- Rust scalar retile packing gathered columns while BSV packs successive
  row-zero vectors into successive physical rows. A width-four pack/extract
  round-trip regression now enforces the same physical layout.
- Unsupported masked extraction is rejected by BSV configuration and Rust
  graph lowering/scalar reconfiguration. The user confirmed this mode is not
  currently used; no mask/offset semantics are invented.
- Out-of-range append indices previously let seeking cross into unrelated
  rows/matrices. They now report an error at the detectable stream boundary.
- Select zero or unequal per-context trip counts and incomplete no-pad reshape
  streams previously could loop or stall. They now report explicit errors.

The negative runner requires the exact DUT diagnostic and evidence that the
simulation started; a timeout, compiler error or arbitrary failure is not a
passing rejection test.

## Generated-code integration

`res/test_generated_meta_cu.sh` invokes an explicitly selected Rust fixture
that builds a complete `PackedConfigs.bsv` from 11 actual graph nodes, canonical
group templates, port assignment and placement. BSV compiles the entire package
and serializer smoke module. The runtime test uses the generated Counter and
AccumRetile fields plus generated target routing through actual MU/CU wrappers,
checking 16 vectors packed into one tile, metadata/IDs, output stalls and End.
All four migrated CU config types and both extraction axes are checked as
compiled generated fields; append runtime is covered separately above.

This closes the emitted-config-to-hardware integration gap. It does **not** run
a complete chiplet/fabric scheduler or all 11 nodes concurrently.

## Contract boundaries and remaining limits

- A finite suite is not exhaustive or formal verification. II=1 claims apply
  to the explicit exercised cases with semantic inputs/outputs available.
- PromoteOuter implements paired lookahead; the tested unequal case is 13:12.
  Arbitrarily unrelated stream lengths are not a supported lookahead contract.
- Inclusive Filter retains the existing unsigned tc-1 behavior, including
  tc=0 wrap. Zero Counter invocations follow the shared Count contract (no
  data then End); this is not a claim of equivalence with the pre-existing
  differing/stub implementations in the older DAM reference backend.
- Append bounds are limited to the physical row/matrix boundaries available in
  the stream. Logical scalar extents inside padded physical tiles are not
  encoded by these interfaces (`num_cols` denotes tile-grid columns).
- The Rust scalar simulator and BSV regressions are validated here. The older
  DAM prepack backend has separate pre-existing retile/counter limitations;
  comprehensive cross-simulator equivalence is not claimed. Rust row/column
  append execution remains explicitly unsupported; placement, emitted configs
  and actual BSV CU execution are tested.
- Broader Rust tests previously abort with SIGABRT and include an interconnect
  assertion failure; those suites are not claimed green by these focused tests.
- No process library or physical timing flow was used. The 1 GHz target and
  full-fabric performance remain unmeasured. The standalone benchmark refers
  to the original measured commits and was not rerun after these fixes.

See [the architecture](shared-meta-datapath.md), [wiring diagrams](shared-meta-wiring.md)
and [standalone benchmark](shared-meta-benchmark.md).
