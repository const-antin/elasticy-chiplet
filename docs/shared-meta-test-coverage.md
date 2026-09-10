# Shared meta-unit coverage audit

Audit of implementation commit `eb564c2`. **Not every node was runtime-tested.**
The 23-top focused suite passes, but it is not exhaustive validation of all
operators, configurations or whole-fabric programs. Of the 26 remaining legacy
MU operator types, 24 receive actual shared-core runtime stimulus. **Printer
and FilterLastTile receive only configuration/decode validation.**

Two of the 23 tops are pure control/validation tests, two exercise standalone
parallelizer reference modules, and four exercise the CU. Test-top count must
not be read as operator count. All four migrated CU configuration types receive
runtime stimulus, but extraction has only a one-token smoke test.

## Per-operator evidence

Test names in the MU table refer to files under `test/SCU/Operators/`, with
`UnifiedMeta` prefix and `.bsv` suffix. `Test` means `UnifiedMetaTest.bsv`.

| MU operator | Actual shared-core runtime evidence | Remaining gaps / limits |
| --- | --- | --- |
| Broadcast | Routing, Test, Isolation: multicast, asymmetric stalls, references, End, native promotion composition II=1 | Broad output masks and remappings |
| ExpandRef | Reference: rank 1, repeated reference payloads, ownership/free flags, metadata, stalls, End | Asymmetric/early End, tile payloads |
| Flatten | Routing: rank 1 threshold cases, references, End, II=1 | Other ranks |
| Partition | Partition: rank 0/1, shifted masks, zero/single/multiple recipients, held selector, independent stalls, End, II=1 | Higher ranks, broader selector boundaries |
| Promote | Routing: rank 1 threshold cases, references, End, II=1 | Other ranks |
| PromoteOuter | Routing: alternating inputs, terminal promotion, stalls, End | Unequal lengths, input starvation |
| Reassemble | Complex/Gather: two buckets, singleton selectors, source identity, II=1, stalled End | Multi-bit selectors only pure-control-tested; multi-token blocks and early data End |
| RepeatStatic | Source, Isolation: zero/three repeats, reference ownership, tile payloads, stalls, End, II=1 | Larger counts |
| RepeatRef | Reference: rank 1 skip/boundary progression, reference ownership, stalls, End | Asymmetric/early End, tile payloads |
| Reshape | Reshape: split_dim=0, chunk size 3, padding, retained closing input, stalls, End, II=1 | **split_dim > 0 not runtime-tested** |
| Rotate | Routing: two lanes, references, stalls, End | Longer sequences, input starvation |
| TiledReshape | GridReshape: 2x2 grid, chunk size 2, data-triggered padding, metadata, stalls, End, II=1 | End-triggered padding only pure-control-tested; no-padding configuration |
| Counter | Source: triggered max=1, repeated invocations, IDs, stalls, End, II=1. Test: untriggered native Count=16 plus multicast/promotion, consecutive outputs and End | Untriggered legacy descriptor not itself runtime-driven; fixed zero counts and larger limits |
| FlatMapCounter | Source: counts 0,1,1,4, IDs, stalls, End, II=1 | Larger counts, more trigger metadata |
| **Printer** | **No shared-core runtime test** | Decode/validity only; consume, print and End paths untested |
| ParallelHelper | Routing: alternating data, references, stalls, broadcast End | Broader sequences |
| ParallelSync | Routing: two payloads/IDs, metadata pairing, asymmetric output stalls, End | Input skew/starvation |
| Parallelize | Routing: factor 2, 2x2 grid, stalls, End | Factors 3/4 tested only in standalone reference module |
| Deparallelize | Routing: two lanes, stop suppression, stalls, End | Factors 3/4, uneven lengths |
| EagerMerge | Complex/Merge: generated index output, late competitor, frozen arbitration across split acknowledgements, End | **External selector inputs not runtime-tested**; multi-token blocks |
| FilterLastTile | **No shared-core runtime test** | Decode/validity only; all MetaMarkers execution paths untested |
| StepParallelize | Routing: factor 2, rank 1, switch counts 1, stalls, End | Broader factors/counts tested only standalone |
| StepDeparallelize | Routing: factor 2, rank 1, switch counts 1, ended-lane progression, stalls, End | Factors 3/4, longer switch counts |
| Select | Complex/Contexts: two contexts/count 2, one context/count 1, split data/index acknowledgement, stale feedback discard, late End, II=1 | Disabled index output, larger context/count ranges, zero count |
| Filter | Routing: exclusive mode, indices 0-3, drops, stalls, End | **Inclusive runtime mode**, boundary values |
| TakeLast | Routing: rank 1 keep/drop using t_st, references, stalls, End | Other ranks |

| Migrated CU configuration | Actual CU runtime evidence | Remaining gaps / limits |
| --- | --- | --- |
| AccumRetile | ScalarUnitRetileTest: full and rank-triggered partial packing, output stalls, End, arithmetic-mode switching; separate 32-output II=1 test | Capacity closure without rank closure; End with unfinished packing |
| RowWiseAppend | ScalarUnitAppendThroughputTest: singleton and 2x2 grids, index sweep/seek/patch/restart, payload/metadata, stalls, End, II=1 | Larger/irregular grids, invalid/out-of-range indices |
| ColWiseAppend | ScalarUnitAppendThroughputTest: same coverage categories as row append | Larger/irregular grids, invalid/out-of-range indices |
| RetileStreamify / TiledRetileStreamify | ScalarUnitRetileTest: one sample with payload 7, st=2, filter_mask=False, split_row=False | **No runtime test for column advance/wrap, other columns, stalls, End, II=1, or enabled flags** |

The extraction implementation already stores `filter_mask`/`split_row` without
consulting them in its data path; moving it to CU does not establish either
flag's semantics. Rust row/column append execution remains explicitly unsupported
as before. That is separate from their BSV CU tests and Rust placement/codegen.

## Other checks and unverified claims

- Native instruction validation covers every legacy MU tag and rejects unsupported logical port masks, invalid lane counts and duplicate output bindings. This is configuration evidence, not runtime operator evidence.
- `res/check_shared_meta_storage.py` checks the source-level storage boundary; it is not a synthesis area report.
- 28 focused Rust placement/configuration/emitter/scalar tests pass. Broad Rust passes abort with SIGABRT; broad fabric testing has an interconnect assertion failure. The whole test suite is not green.
- No generated whole-program end-to-end regression was completed for the migration. Existing generated programs with moved operators in MU slots require regeneration.
- No process library or physical timing flow was used. II=1 is established only for the explicitly exercised cases; a universal II=1 proof and 1 GHz timing closure are not claimed.
- The standalone before/after Broadcast benchmark exercises one workload, including a million inputs and End; it is not evidence for the other operator modes or full-fabric performance.

Run `res/test_shared_meta.sh` to reproduce the focused suite. See
[the architecture](shared-meta-datapath.md), [wiring diagrams](shared-meta-wiring.md)
and [standalone benchmark](shared-meta-benchmark.md).
