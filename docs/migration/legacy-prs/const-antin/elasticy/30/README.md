# Historical pull request: const-antin/elasticy #30

<pre>Pipeline readers and writers for one transfer per cycle</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/30

Author: const-antin  
State: open  
Created: 2026-09-12T06:22:03Z  
Updated: 2026-09-12T06:30:29Z  
Closed: —  
Merged: —

## Description

<pre>The unified address stream serialized request issue, memory response, and output delivery, limiting readers to one tile every three cycles even with available credits. Pipeline those stages and overlap successive controlled walks so readers and writers can sustain one transfer per cycle when memory and downstream capacity permit it. Refill read and write credits before depletion.

Reads snapshot stop metadata at issue and reserve bounded response capacity until downstream acknowledgement. The mock file adapter also pipelines responses. Configuration waits for accepted responses, preserving ordering and the existing buffered-output cancellation behavior.

Validation:
- 17 address-stream read/write cases sustain 128 transfers in a 127-cycle span, including pulse, address, KV, indexed pulse, ragged, transpose, and repeated-address writes; all also pass with backpressure.
- Real reader/file-adapter and writer/credit-hub tests each sustain 1,024 transfers in a 1,023-cycle span. The old serialized reader took 3,069 cycles for that span.
- Delayed responses, output stalls, credit accounting across reconfiguration, and buffered-output cancellation before/after responses return pass.
- Existing address-stream positive/negative regressions, unified wrapper/credit/literal/file tests, and indexed-pulse boundary/address-isolation tests pass. Obsolete tests that required serialization or refill only at zero credits now check the pipelined contract.

The matched `dynamic_combined_elasticy` benchmark (GRID_N=2, 2×2 DAM+Elasticy, chiplet bandwidth limits disabled, identical placement/instructions/inputs) improves from **49,709 to 43,454 execution cycles: 6,255 fewer cycles, or 12.58%**. The experiment baseline already includes early read-credit refill and two local-memory read grants/cycle. This matched experiment applies the pipeline changes to that baseline; the PR targets the newer integration branch, whose indexed-pulse behavior is covered by the regressions above.

All four chiplets terminate; all 400 routes and 279,216 payload sends/receives match, and writer counts/shape/End plus input/model hash checks pass. Tensor payloads are mocked, so this benchmark validates protocol and completion rather than numerical accuracy.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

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

- 2026-09-12T06:21:33Z — Konstantin Hoßfeld — committed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
