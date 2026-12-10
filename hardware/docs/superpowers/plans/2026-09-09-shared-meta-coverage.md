# Close shared-meta coverage gaps

User request: close the runtime gaps listed in docs/shared-meta-test-coverage.md and update the open hardware/hwsim PRs.

Use subagent-driven-development and test-driven-development in the existing paired codex/shared-meta-datapath worktrees. No new payload state in MU; preserve II=1 and metadata/ownership/End semantics. Changes to behavior require a failing regression before the fix. Do not merge PRs.

## Work

- [x] CU regressions: extraction column progression/wrap, output stalls, End, II1, both flags; derive flag semantics from graph/reference implementations and fix or explicitly validate supported modes. Retile capacity-triggered closure and unfinished End. Larger/irregular append grids and index bounds.
- [x] Complex shared-MU regressions: Reshape split_dim>0, grid End padding/no padding, multibit/multitoken/early-End gather, external-selector/multitoken merge, Select no-index/zero-count/larger contexts.
- [x] Remaining shared-MU regressions: Printer, FilterLastTile, native/legacy counters and count boundaries, inclusive Filter, higher ranks, port maps/masks, factors3/4 and unequal streams, input starvation/skew, tile/reference asymmetric Ends, repeat counts.
- [x] hwsim/generated-code integration: exercise emitted CU and MU descriptors in generated BSV simulation, verify placement/configs, reconcile any semantics fixes needed by the paired simulator/codegen.
- [x] Review changes, run expanded focused suite and appropriate Rust checks, replace gap table with exact test evidence and remaining finite limits; commit/push and update linked PRs.

## Scope rulings

- A finite regression suite cannot establish every parameter combination or ASIC timing closure. Close the named behavioral gaps with representative boundaries and independently derived expected traces, without claiming formal proof or 1 GHz timing.
- Existing unrelated broad Rust failures are investigated enough to distinguish them from migration regressions; do not silently claim a clean full suite.

## Verification evidence

- Expanded hardware runner: 38 positive tops, 8 exact expected rejections and storage audit passed.
- Final review added a no-pad grid origin/high-stop regression: failed before the guard correction; all affected grid positives and missing-pad negatives passed afterward.
- Generated Rust package/serializer and routed Counter-to-AccumRetile simulation passed.
- Focused Rust tests: 6 placement + 8 config collection + 12 packed emission + 7 scalar = 33 passed, plus the explicitly invoked generated fixture.
- Original benchmark/build comparisons were not rerun. PRs remain open, unmerged.
