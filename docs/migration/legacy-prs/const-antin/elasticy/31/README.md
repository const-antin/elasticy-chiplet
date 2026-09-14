# Historical pull request: const-antin/elasticy #31

<pre>Fix nonparallel PMU accumulation across virtual pages</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/31

Author: const-antin  
State: open  
Created: 2026-09-13T04:39:09Z  
Updated: 2026-09-13T04:45:07Z  
Closed: —  
Merged: —

## Description

<pre>Large nonparallel accumulation pieces could silently corrupt results or produce mismatched stop tokens: an 8-bit cursor and 16-entry physical-set table aliased frames, while spilled and peer-owned pages bypassed their actual storage mapping. A 576-tile regression returned all outputs and one End but had 512 incorrect values before this change.

This change walks the virtual page chain and performs atomic updates at the page owner, including offchip storage under memory credits. The requester advances only after writeback, and End-forced draining updates the captured tail. Remote completion metadata has bounded independent buffering so requests queued ahead of acknowledgements cannot deadlock the owner. Instruction decoding and the separate parallel accumulator path are unchanged.

Validation:
- Seven value/metadata regressions: 8/576/1152 tiles, offchip spill, forced End, throttled credits.
- Remote updates: 1024 peer-owned tiles plus 128 local offchip tiles, normal/forced/throttled modes.
- Backpressure regression: old owner stalls after seven requests; fixed owner accepts 32 requests and returns unique acknowledgements, with all contributions verified by ordinary memory readback.
- Exact prepared failing GEMV replays now pass: 4 chiplets in 442,556 cycles; 36 chiplets in 56,000 cycles. Each writes all 1,152 output tiles with full address coverage, reads weights exactly once, and reaches hardware finished/idle.

The standalone tests compile against this clean branch and use one-bit simulator arithmetic; they check actual accumulated tile values. Full workload replays use the same accumulator changes in an isolated copy of the DSE integration baseline. The running sweep was not modified. This PR targets `codex/dam-bluesim-backend` to keep existing DSE and End-barrier changes out of its diff.

Reproduction commands and scope are in `test/PMUAccumulation.md`.
</pre>

## Conversation comments

### const-antin — 2026-09-13T04:44:54Z

Source: https://github.com/const-antin/elasticy/pull/31#issuecomment-5651206269  
Updated: 2026-09-13T04:44:54Z

<pre>This probably is not a performant solution but this solves a bug i ran into during a few gemm sweeps. </pre>

## Reviews

## Inline review comments

## Events

- 2026-09-13T04:45:01Z — const-antin — assigned

- 2026-09-13T04:45:07Z — nsobotka — assigned

- 2026-09-13T04:45:07Z — const-antin — unassigned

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

- 2026-09-13T04:38:23Z — Konstantin Hoßfeld — committed
- 2026-09-13T04:44:54Z — const-antin — commented

<pre>This probably is not a performant solution but this solves a bug i ran into during a few gemm sweeps. </pre>

- 2026-09-13T04:45:01Z — const-antin — assigned
- 2026-09-13T04:45:07Z — const-antin — assigned
- 2026-09-13T04:45:07Z — const-antin — unassigned

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
