# Historical pull request: const-antin/elasticy #27

<pre>Fix MoE instruction capacity and stream termination on unified IO</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/27

Author: const-antin  
State: merged  
Created: 2026-09-11T17:37:36Z  
Updated: 2026-09-11T20:00:52Z  
Closed: 2026-09-11T20:00:52Z  
Merged: 2026-09-11T20:00:52Z

## Description

<pre>The original eager MoE workload exceeds the old instruction limit and exposes stream-termination and indexed-reference boundary errors. This fixes those paths on the current unified address-stream simulator without restoring the retired IO implementation.

- Supports 1,023 instruction payloads plus a count header, with matching runtime validation and a decoder boundary fix.
- Sends PMU data End once when input End arrives after the final read has retired, preserving every drain guard.
- Caps nested reassembly boundaries and applies the outer stop rank only to the final selected expert.
- Adds current-engine regressions for dynamic End, passthrough, 128/256 selectors with bits 56–59, backpressure, and truncated files. These use the current IO engine without a fixed selector table.

- Adds `IndexedPulse` start mode for indexed reference reads, combining address scaling with trigger qualification and physical/logical stop merging. Ordinary `Address` mode is unchanged. Fresh config encoding is required.

Validation: four direct indexed-pulse tests pass, with behavioral red evidence from the old address mode; all 16 existing address-stream and four unified-IO cases were rerun successfully after the correction. 11 runtime tests; exact 1,023-payload BSV decode and 1,024 overflow; four PMU timing modes; two production MetaGather modes; eight dynamic IO modes; four complete selector streams and expected truncation failure; nine positive/seven negative existing address cases and four unified IO cases. Paired hwsim validation passes 42 targeted tests. Commands are in the checked-in regression documents.

The rebuilt GRID_N=1 shared model passes fresh full hardware acceptance with the paired compiler fix and freshly encoded instructions: original MoE completes at 394,497 execution cycles on 182 workers with 820 configurations; attention-only completes at 68,928 cycles on 30 workers with 119 configurations. All workers finish idle with a final quiet suffix, all expected output/End counts pass, all 128 selectors match on four source fanouts, both regional loops match, and worker logs contain no errors. Both runs have no wall-clock timeout.

Real control hex is preserved and only tensor payloads are mocked (ordinary one-bit control simulation). Cycles include the simulation-only sequential hex adapter and do not project RDA-memory performance. No expert folding is included. GitHub hardware CI remains queued because no self-hosted runner is registered; the results above are local validation.

Companion dependency PRs: stanford-ppl/hwsim#9 and stanford-ppl/step_tl#29; parent branch in const-antin/elasticy-integrated `codex/moe-main-integration`.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T20:00:50Z — const-antin — ready_for_review

- 2026-09-11T20:00:52Z — const-antin — merged

- 2026-09-11T20:00:52Z — const-antin — closed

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

- 2026-09-11T16:58:01Z — Konstantin Hoßfeld — committed
- 2026-09-11T17:02:02Z — Konstantin Hoßfeld — committed
- 2026-09-11T17:12:30Z — Konstantin Hoßfeld — committed
- 2026-09-11T17:22:23Z — Konstantin Hoßfeld — committed
- 2026-09-11T17:40:09Z — const-antin — cross-referenced
- 2026-09-11T18:01:22Z — Konstantin Hoßfeld — committed
- 2026-09-11T20:00:50Z — const-antin — ready_for_review
- 2026-09-11T20:00:52Z — const-antin — merged
- 2026-09-11T20:00:52Z — const-antin — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
