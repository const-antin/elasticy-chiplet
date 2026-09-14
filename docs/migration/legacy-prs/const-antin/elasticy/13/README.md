# Historical pull request: const-antin/elasticy #13

<pre>Fix deadlock watchdog false positive from sparse activity sampling</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/13

Author: nsobotka  
State: merged  
Created: 2026-08-17T04:43:20Z  
Updated: 2026-08-17T05:00:13Z  
Closed: 2026-08-17T05:00:13Z  
Merged: 2026-08-17T05:00:13Z

## Description

<pre>## Summary
- Fixes #12: the deadlock watchdog in `mkModernHeteroSystemTest` sampled only 4 fixed physical tiles (unit-index-0 of each compute type) plus the scheduler injection corner. Any placement that doesn't route a live stream through those exact tiles looks "dead" to the watchdog even while the rest of the fabric is making progress.
- The watchdog now probes every unit/port of every type (IO/CU/MMU/PMU). Activity is still defined as the port's value *changing* since the last cycle, so a flit parked at a blocked port correctly reads as inactive.

This was root-caused and fixed during the tc=1024 flash-attention-cascade work: raising the threshold from 5000 to 5,000,000 on the exact same `instructions.hex` let the run finish cleanly at cycle 27241 with no other changes, confirming the fabric was live and only the watchdog's sample points were dark. This PR cherry-picks just the watchdog fix from that integration branch (originally commit 426b750), minus test fixtures that depend on other in-flight work.

## Test plan
- [x] `make b_compile TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest` compiles cleanly on this branch (off current `main`)
- [x] Same watchdog code has been running on the integration branch through the tc=1024 flash-attention Bluesim runs with no false positives

Made with [Cursor](https://cursor.com)</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-08-17T05:00:13Z — nsobotka — merged

- 2026-08-17T05:00:13Z — nsobotka — closed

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

- 2026-08-17T04:20:43Z — nsobotka — committed
- 2026-08-17T04:57:46Z — nsobotka — cross-referenced
- 2026-08-17T05:00:13Z — nsobotka — merged
- 2026-08-17T05:00:13Z — nsobotka — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
