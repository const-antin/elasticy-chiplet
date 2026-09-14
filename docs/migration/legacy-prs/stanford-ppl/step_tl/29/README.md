# Historical pull request: stanford-ppl/step_tl #29

<pre>Integrate combined eager MoE and sequence/KV parallel runners</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/stanford-ppl/step_tl/pull/29

Author: const-antin  
State: merged  
Created: 2026-09-11T17:19:23Z  
Updated: 2026-09-11T20:00:35Z  
Closed: 2026-09-11T20:00:35Z  
Merged: 2026-09-11T20:00:35Z

## Description

<pre>Adds the original eager-merge MoE tail to the combined attention layer and its tensor/sequence-parallel variants, preserving each expert’s separate matrices. Reconciles the sequence and KV-cache runner prerequisites with the newer chiplet-ownership helpers, and retains attention-only generator behavior unless MoE is enabled.

Synthetic Qwen1.5-MoE-A2.7B-shaped examples retain 60 routed experts, top-4 selection, and the gated shared expert, with reduced dimensions for simulation. The native dependency remains the existing MoE commit 1217993.

Validation in the parent integration worktree: 22 MoE/connectivity/hex/metadata tests plus two subtests passed; all 76 sequence/KV test cases passed across the initial run and corrected parent-wrapper recheck. Five affected sequence tests passed again after removing duplicate definitions. Fresh base/TP/sequence-TP MoE DFSIM completed at 81,896 / 80,203 / 109,999 cycles. These are scaled synthetic workloads; numerical validation uses STeP against PyTorch.

Consolidates #27 and #28 against the current unified-reader dependency baseline. Paired with hwsim `codex/moe-unified-compiler` and elasticy-integrated `codex/moe-main-integration`. No expert folding is included.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T20:00:35Z — const-antin — merged

- 2026-09-11T20:00:35Z — const-antin — closed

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

- 2026-09-04T22:38:29Z — Konstantin Hoßfeld — committed
- 2026-09-04T22:41:51Z — Konstantin Hoßfeld — committed
- 2026-09-04T22:46:49Z — Konstantin Hoßfeld — committed
- 2026-09-04T22:49:27Z — Konstantin Hoßfeld — committed
- 2026-09-04T22:58:13Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:11:45Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:21:41Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:26:44Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:29:35Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:37:30Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:57:34Z — Konstantin Hoßfeld — committed
- 2026-09-07T22:56:25Z — Konstantin Hoßfeld — committed
- 2026-09-10T21:45:00Z — Konstantin Hoßfeld — committed
- 2026-09-11T16:53:03Z — Konstantin Hoßfeld — committed
- 2026-09-11T17:13:00Z — Konstantin Hoßfeld — committed
- 2026-09-11T17:37:37Z — const-antin — cross-referenced
- 2026-09-11T17:40:09Z — const-antin — cross-referenced
- 2026-09-11T17:42:59Z — Konstantin Hoßfeld — committed
- 2026-09-11T20:00:35Z — const-antin — merged
- 2026-09-11T20:00:35Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
