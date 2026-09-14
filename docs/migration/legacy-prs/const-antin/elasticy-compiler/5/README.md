# Historical pull request: const-antin/elasticy-compiler #5

<pre>Emit unified BSV address streams for every reader and writer kind</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/5

Author: const-antin  
State: open  
Created: 2026-09-10T05:20:00Z  
Updated: 2026-09-10T05:22:31Z  
Closed: —  
Merged: —

## Description

<pre>## Summary

Make the packed Bluespec generator emit the shared `Tag_AddressStream` configuration for linear, dynamic/pulse, indexed/random, KV, SelectGen and metadata readers, and all memory writers. Config literals remain `Tag_AR_Const`; Rust simulator execution and its legacy IO config ABI are unchanged.

- Lower directly from graph nodes so physical shapes, transpose flags, parallel offsets and byte bases survive codegen.
- Preserve RandomOffChipLoad address/base semantics through parsing and KV contraction.
- Convert physical-beat strides and logical KV offsets to byte units without narrowing byte bases through i32.
- SelectGen: emit 128-bit words and the configured logical/physical output shape; zero strides on physical subtile axes reuse the same selector word. Metadata uses the existing 32-bit file format and scalar graph shape.
- Emit explicit multi-beat KV writer shapes and head strides, rather than a separate writer token policy.
- Preserve singleton output axes, specialize existing dynamic invocation placeholders, embed ragged tables and reject unrepresentable extents.
- Fix non-square random transpose traversal for both reads and writes; retain per-tile payload transpose. Reject unsupported narrow transposed beats instead of losing data.
- Add a read-only protobuf path override (`HWSIM_STEP_PERF_IR`) for isolated-worktree builds, documentation and executable generated-BSV fixtures.

## Stack / dependency

Hardware companion: https://github.com/const-antin/elasticy/pull/24

Parent integration: https://github.com/const-antin/elasticy-integrated/pull/11

This is a one-commit PR (`bef42c5`) against `codex/unified-rda-reader-base`, an exact snapshot of the pre-existing base `38e8cd4`. The user explicitly approved publishing that prerequisite. The base is not asserted to be merged into main; integrate the prerequisite work before retargeting this PR to the eventual landing branch. The parent pins both implementation commits. Its base 3470c08 and its pre-existing step_tl dependency 4614fe4 have also been published with explicit approval; no dependency pins were replaced.

## Verification

Completed on this implementation:

- `cargo test --offline --locked --lib unified_address_stream`: 8/8.
- `cargo test --offline --locked --lib packed_codegen`: 10/10.
- `cargo test --offline --locked --lib codegen_config`: 6/6.
- With `HWSIM_BSV_VERIFY=1`, compile and execute generated BSV on actual `mkAddressStream` instances: 12 selector beats reusing addresses 0 and 16, 24 KV write requests, and six non-square random read/write transpose requests each. Checks addresses, payloads, physical/logical stops, independent controls and EOF.
- Real scan protobuf: generated four IO configs at hardware tile 4 and compiled them with the fixture. Real tiny-linear packed output also compiled/elaborated.
- Rechecked the 8 unified Rust tests and compiled actual-core BSV fixture immediately before publication: PASS. Diff check clean.

Reproduction details: `docs/unified-address-codegen.md`. This is targeted compiler/core verification, not a claim that the full repository test suite or complete model arithmetic passed.

## Remaining work / merge checklist

- [ ] Review and integrate the prerequisite base and the hardware companion; merge/update the parent gitlinks together. If commits are rebased or squash-merged, update the parent's pinned SHAs before landing.
- [ ] Attach the real RDA backend and run representative full-system numerical tests. The new reader has one outstanding read; add request tags/ordering if concurrency is needed.
- [ ] Add in-beat dimensions if narrow transposed payloads must be supported; they currently fail explicitly. Full physical-tile and non-square multi-tile transposes are covered.
- [ ] Migrate old hand-authored multi-beat KVWrite configs to the complete unified shape. Existing legacy records lack enough layout information for every cache geometry.
- [ ] If arbitrary runtime symbolic shape expressions are required, implement their evaluation; existing dynamic invocation placeholders still specialize to one, with runtime KV lengths/ragged extents carried separately.
- [ ] Complete larger decode validation when Symbolica's concurrent-instance licensing restriction permits it. Full-model equivalence is not established by the current fixtures.

No nested gitlinks in hwsim changed. Its pinned bluespec and step_perf_ir commits, and the deeper unchanged dependencies in the parent stack, were checked remotely. Parent recursive checkout still needs access to or a corrected URL for the unchanged elasticy_fpga repository.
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

- 2026-09-10T05:00:02Z — Konstantin Hoßfeld — committed
- 2026-09-10T05:21:28Z — const-antin — cross-referenced
- 2026-09-10T05:22:30Z — const-antin — cross-referenced

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
