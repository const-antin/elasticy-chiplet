# Historical pull request: const-antin/elasticy-compiler #10

<pre>Emit file-backed ragged metadata and fuse KV length readers</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/10

Author: const-antin  
State: open  
Created: 2026-09-11T21:21:02Z  
Updated: 2026-09-11T21:32:48Z  
Closed: —  
Merged: —

## Description

<pre>Emit file-backed ragged metadata and fold proven KV length readers into the common BSV address engine. KV slot/index streams remain external; length values remain in memory.

The BSV-only pass runs after the original graph's optional DFSIM stage and before packing. It traces scalar SelectGen sources through broadcasts, fixed repeats and one scalar Flatten, validates shape/cardinality and source immutability, then removes only the KV length input and dead branches. Flatten changes the internal reader shape; it adds no hardware Flatten operation. Shared consumers retain their original edges. Unsupported arithmetic, dynamic shapes and writable sources keep the explicit stream. Writer payload repetition and metadata repetition remain separate.

The new `kv_memory_graph` example exports actual before/after graphs without placement or simulation and rejects cross-context inputs. The integration PR includes SVG excerpts and a machine-readable manifest for TP/CP=(1,1),(1,2),(2,1),(2,2), generated with the production Qwen attention builder. All 2/4/4/8 readers fuse; the CP builder's writer `SubImmediate(1)` inputs correctly remain explicit.

Validation on the merged compiler: 12 fusion integration tests and 14 address-codegen tests pass; the graph exporter builds/checks and all four exports satisfy reader-count, descriptor and unchanged-payload/index assertions. Earlier emitted-BSV runtime verification passed. The fresh combined integration layer also passes: 67,938 execution cycles and exact writer shape/stop/End match; DFSIM checks 10 pass, 0 fail, 11 missing-reference skips. The four TP/CP exports are graph-only checks, not runtime simulations.

Hardware companion: https://github.com/const-antin/elasticy/tree/codex/ragged-memory
Graph documentation: https://github.com/const-antin/elasticy-integrated/blob/codex/ragged-memory/docs/kv-read-tp-cp-graphs.md

Integration PR with all before/after SVGs and validation: https://github.com/const-antin/elasticy-integrated/pull/16
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-11T21:32:48Z — const-antin — ready_for_review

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

- 2026-09-11T18:04:42Z — Konstantin Hoßfeld — committed
- 2026-09-11T19:04:40Z — Konstantin Hoßfeld — committed
- 2026-09-11T21:09:02Z — Konstantin Hoßfeld — committed
- 2026-09-11T21:19:15Z — Konstantin Hoßfeld — committed
- 2026-09-11T21:19:15Z — Konstantin Hoßfeld — committed
- 2026-09-11T21:22:55Z — const-antin — cross-referenced
- 2026-09-11T21:32:48Z — const-antin — ready_for_review

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
