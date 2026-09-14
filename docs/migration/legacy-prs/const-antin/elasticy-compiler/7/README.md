# Historical pull request: const-antin/elasticy-compiler #7

<pre>Fix eager MoE routing and buffer boundaries for sequence/TP DFSIM</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/7

Author: const-antin  
State: closed  
Created: 2026-09-10T21:48:48Z  
Updated: 2026-09-11T20:01:42Z  
Closed: 2026-09-11T20:01:42Z  
Merged: —

## Description

<pre>The combined eager-merge MoE graph failed on 15-expert region trees, scalar address routing, singleton repeat boundaries, empty buffers and multihot expert accumulation. Preserve scalar stop ranks, handle odd merge fan-ins, retain explicit one-copy repeat dimensions, wait for external feedback at termination, and close a reassembled token only after its final selected expert.

Validation: 19 buffer tests and five reassembly tests passed, including a multilevel multihot regression; the sequence/TP DFSIM example completed at 109,643 simulated cycles. Companion Python and integration PRs provide the runnable workload.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T20:01:42Z — const-antin — closed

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

- 2026-09-10T21:45:01Z — Konstantin Hoßfeld — committed
- 2026-09-10T21:58:48Z — const-antin — cross-referenced
- 2026-09-11T17:19:20Z — const-antin — cross-referenced
- 2026-09-11T20:01:42Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
