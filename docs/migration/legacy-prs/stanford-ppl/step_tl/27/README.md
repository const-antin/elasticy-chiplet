# Historical pull request: stanford-ppl/step_tl #27

<pre>Attach eager-merge Qwen MoE to combined attention and TP layers</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/stanford-ppl/step_tl/pull/27

Author: const-antin  
State: closed  
Created: 2026-09-10T21:49:47Z  
Updated: 2026-09-11T20:01:45Z  
Closed: 2026-09-11T20:01:45Z  
Merged: —

## Description

<pre>Attach an optional eager-merge MoE tail to the combined attention and tensor-parallel layers. The new tail includes Qwen's shared SwiGLU expert and sigmoid gate, then preserves the residual and output batch order.

Use scaled Qwen1.5-MoE-A2.7B synthetic weights: 60 routed experts, top-4, one shared expert, four compute regions, and 16-row expert padding. Preserve the original dynamic MoE path; the fixed-tile path supplies backend-compatible address streams and padded routing for DFSIM.

Validation: 17 numerical/connectivity/hex tests passed; base and TP DFSIM runs completed at 81,501 and 80,214 simulated cycles. These are scaled-example timing results, not full-checkpoint latency measurements. Routed expert IDs remain workload fixtures rather than an in-graph learned router.

Native dependency: https://github.com/gina7484/step-perf/pull/20 (pinned by this PR).
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T20:01:45Z — const-antin — closed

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
- 2026-09-10T21:58:45Z — const-antin — cross-referenced
- 2026-09-11T17:19:24Z — const-antin — cross-referenced
- 2026-09-11T20:01:45Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
