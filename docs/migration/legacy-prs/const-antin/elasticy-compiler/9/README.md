# Historical pull request: const-antin/elasticy-compiler #9

<pre>Integrate eager MoE routing fixes with unified address codegen</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/9

Author: const-antin  
State: merged  
Created: 2026-09-11T17:19:19Z  
Updated: 2026-09-11T20:00:38Z  
Closed: 2026-09-11T20:00:38Z  
Merged: 2026-09-11T20:00:38Z

## Description

<pre>The original eager MoE graph needs preserved scalar routing ranks and expert-group boundaries to drain its buffers and finish. This ports the MoE compiler/DFSIM fixes onto the current unified address codegen, retaining distinct experts and the Rust simulator IO ABI.

Indexed reference reads now emit a dedicated `IndexedPulse` start so selecting an expert address also preserves trigger-rank and stop merging. Ordinary random-reader `Address` semantics remain unchanged. This requires the paired Elasticy config types and freshly encoded instructions.

Handles odd eager-merge fan-ins, singleton repeat dimensions, row-split boundaries, buffer feedback at termination, and nested multihot reassembly. Removes duplicate scalar regression definitions introduced during reconciliation.

Validation: ten unified-address-stream tests passed, including a regression that failed on the original lowering. 42 focused Rust tests passed (19 buffer, 5 reassembly, 7 scalar, 10 downtiler, 1 eager-merge). Fresh real-hex DFSIM completed for base/TP/sequence-TP MoE at 81,896 / 80,203 / 109,999 cycles. Numerical STeP/PyTorch comparisons passed separately in the integration worktree. Shared Bluespec validation is recorded in the parent integration PR.

Consolidates the overlapping MoE changes from #8 and #7 onto the current development baseline; excludes the rejected expert-folding experiment. Paired with the `codex/moe-unified-step` STeP branch and `codex/moe-main-integration` in elasticy-integrated.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T20:00:38Z — const-antin — merged

- 2026-09-11T20:00:38Z — const-antin — closed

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
- 2026-09-11T17:12:30Z — Konstantin Hoßfeld — committed
- 2026-09-11T17:37:37Z — const-antin — cross-referenced
- 2026-09-11T17:40:09Z — const-antin — cross-referenced
- 2026-09-11T17:57:50Z — Konstantin Hoßfeld — committed
- 2026-09-11T20:00:38Z — const-antin — merged
- 2026-09-11T20:00:38Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
