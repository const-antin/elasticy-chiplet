# Historical pull request: stanford-ppl/step_tl #28

<pre>Attach eager-merge Qwen MoE to sequence and tensor parallel layers</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/stanford-ppl/step_tl/pull/28

Author: const-antin  
State: closed  
Created: 2026-09-10T21:49:47Z  
Updated: 2026-09-11T20:01:46Z  
Closed: 2026-09-11T20:01:46Z  
Merged: —

## Description

<pre>Add the eager-merge Qwen MoE tail to the existing sequence/KV tensor-parallel layer through its shared TP generator. Preserve the existing KV cache TP arguments and the attention-only defaults.

Use synthetic Qwen1.5-MoE-A2.7B weights with 60 routed experts, top-4, one gated shared expert, four compute regions and 16-row expert padding. The fixed-tile eager path supports DFSIM address generation, empty experts and output row order.

Validation: 18 numerical/connectivity/hex tests passed, including the sequence/TP wrapper; its scaled DFSIM graph completed at 109,643 simulated cycles. Routing IDs remain workload fixtures.

Native dependency: https://github.com/gina7484/step-perf/pull/20 (pinned by this PR).
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T20:01:46Z — const-antin — closed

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

- 2026-09-10T21:45:00Z — Konstantin Hoßfeld — committed
- 2026-09-10T21:58:48Z — const-antin — cross-referenced
- 2026-09-11T17:19:24Z — const-antin — cross-referenced
- 2026-09-11T20:01:46Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
