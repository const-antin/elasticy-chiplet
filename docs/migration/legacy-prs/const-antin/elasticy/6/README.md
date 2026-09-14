# Historical pull request: const-antin/elasticy #6

<pre>Fix PMU rank-3 accumulation deadlock + ragged output (GH #5)</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/6

Author: nsobotka  
State: merged  
Created: 2026-07-19T19:01:27Z  
Updated: 2026-07-19T19:02:04Z  
Closed: 2026-07-19T19:01:59Z  
Merged: 2026-07-19T19:01:59Z

## Description

<pre>Cherry-picks the PMU accumulation fix onto `main` (no multichip changes). Fixes #5.

PMU s2 accumulating at rank 3 over an `[4,4,4,1,1]` input produced ragged output and then stalled. Three bugs in the accumulation path:

1. **Storage-limit over-count during accumulation (the stall).** `mkMemoryUnit`'s `rank_count &lt;= storage_limit` gate counted every input boundary tile (`st &gt;= accum_rank`) but only decremented per read-back output group. Accumulation folds many input groups into few outputs, so increments outran deallocs, `rank_count` ratcheted past `storage_limit`, and the input gate shut — the drain-triggering terminator could never enter, backpressuring the upstream MMU. Fix: advance the counter only on the boundary that survives into the reduced output stream (`st &gt;= accum_rank+1`), so increments match dealloc granularity and the limit stays enforced.
2. **RMW read-during-write hazard (dropped addends).** The accumulator could read a frame the same cycle the prior writeback committed. Gated both accum read paths on a new `w_accum_wb` pulse.
3. **`npDrain`/`npSub` drain-boundary semantics (ragged output).** Aligned non-parallel drain / sub-piece rewind with the accumulation model: `npDrain(ar)=ar+1`, `npSub(ar)=ar`.

Also moves a `preempts` attribute onto its later-defined rule in the MMU group (BSV G0054).

Adds `test/Programs/PMU_Debug.bsv` (the issue-#5 repro). Full `mkModernHeteroSystemTest` run now terminates with the correct 16-tile output.

Made with [Cursor](https://cursor.com)</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-07-19T19:01:59Z — nsobotka — merged

- 2026-07-19T19:01:59Z — nsobotka — closed

- 2026-07-19T19:02:04Z — nsobotka — head_ref_deleted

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

- 2026-07-19T18:44:12Z — nsobotka — committed
- 2026-07-19T18:58:38Z — nsobotka — committed
- 2026-07-19T19:01:59Z — nsobotka — merged
- 2026-07-19T19:01:59Z — nsobotka — closed
- 2026-07-19T19:02:04Z — nsobotka — head_ref_deleted

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
