# Historical pull request: const-antin/elasticy #28

<pre>Stream ragged extents and KV lengths from metadata memory</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/28

Author: const-antin  
State: open  
Created: 2026-09-11T21:20:59Z  
Updated: 2026-09-11T21:32:47Z  
Closed: —  
Merged: —

## Description

<pre>Ragged extents and KV request lengths now live in a separate metadata memory region instead of an inline configuration table or a required external KV length stream. The common address engine consumes unsigned 32-bit words incrementally with bounded state; tensor addresses remain independently controlled.

- Replace inline ragged extents with an axis/address-space/base descriptor. Exactly one ragged dimension is supported; fixed outer dimensions determine metadata cardinality, without a sentinel or 64-entry limit.
- Add `KVMemory` with a source shape and repeat count. Index controls stay external; source words advance in request order and may be reused across heads. Preserve legacy KV behavior, empty reads, last-only writes, read/write credit separation and reconfiguration.
- Keep metadata files real while tensor payloads are mocked. Preserve the current base's IndexedPulse behavior and its broader PMU late-End implementation unchanged; add seven plain-stream late-End regressions.

Validation after merging the current base: 13 KVMemory outcomes, 8 ragged cases, 16 address cases, 4 IndexedPulse cases, seven PMU scenarios and four upstream accumulation timing/backpressure variants pass. The fresh combined full layer passes: 67,938 execution cycles, exact writer shape/stop/End match (512+End, 512+End, 16+End); DFSIM checks 10 pass, 0 fail, 11 missing-reference skips. Metadata is real and tensor payloads are mocked.

Compiler companion: https://github.com/stanford-ppl/hwsim/tree/codex/ragged-memory
Integration branch: https://github.com/const-antin/elasticy-integrated/tree/codex/ragged-memory

Integration PR with all before/after SVGs and validation: https://github.com/const-antin/elasticy-integrated/pull/16
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T21:32:47Z — const-antin — ready_for_review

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

- 2026-09-11T18:04:42Z — Konstantin Hoßfeld — committed
- 2026-09-11T18:39:11Z — Konstantin Hoßfeld — committed
- 2026-09-11T20:07:32Z — Konstantin Hoßfeld — committed
- 2026-09-11T21:13:38Z — Konstantin Hoßfeld — committed
- 2026-09-11T21:19:15Z — Konstantin Hoßfeld — committed
- 2026-09-11T21:22:55Z — const-antin — cross-referenced
- 2026-09-11T21:32:47Z — const-antin — ready_for_review

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
