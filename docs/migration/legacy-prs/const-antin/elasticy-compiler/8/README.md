# Historical pull request: const-antin/elasticy-compiler #8

<pre>Fix eager MoE routing and buffer boundaries in DFSIM</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/8

Author: const-antin  
State: closed  
Created: 2026-09-10T21:49:48Z  
Updated: 2026-09-11T20:01:43Z  
Closed: 2026-09-11T20:01:43Z  
Merged: —

## Description

<pre>The combined eager-merge MoE graph failed on odd expert-tree fan-ins, scalar address routing, singleton repeat dimensions, empty buffers, and multihot expert accumulation. Preserve routing and row boundaries, publish ready buffer work before polling feedback, wait for external feedback on termination, and close each token only after its final selected expert.

Validation: 19 buffer tests and five reassembly tests pass in the isolated PR checkout. Base and TP DFSIM examples completed at 81,501 and 80,214 cycles. The Python MoE suite passes 17 tests.

The current base also placed four scalar-unit tests inside an impl block, preventing any Rust test build. Move those tests into the existing test module; all seven scalar-unit tests pass afterward. This changes test placement only. The previously reported unchanged one_hot_routing::partition_multi_hot_below_min test still expects a panic from a helper that skips nonlocal bits.

The base branch pins the existing parent dependency at 3808575 so this PR contains only the MoE fixes and the test compilation repair. Hardware placement and Elasticy timing are separate from DFSIM completion.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T20:01:43Z — const-antin — closed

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

- 2026-09-10T21:47:21Z — Konstantin Hoßfeld — committed
- 2026-09-10T21:58:45Z — const-antin — cross-referenced
- 2026-09-11T17:19:20Z — const-antin — cross-referenced
- 2026-09-11T20:01:43Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
