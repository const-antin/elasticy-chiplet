# Historical pull request: stanford-ppl/step_tl #26

<pre>Migrate FlashDecode to general Scan with independent KV readers</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/stanford-ppl/step_tl/pull/26

Author: const-antin  
State: open  
Created: 2026-09-07T22:08:35Z  
Updated: 2026-09-14T18:41:53Z  
Closed: —  
Merged: —

## Description

<pre>## Change

FlashDecode uses the general STeP/Gina `Scan` and `Accum(Last)` for every C. The obsolete NathanScan implementation and the temporary ContextInterleave/ContextDeinterleave nodes are removed from step_tl, both serializers, both pinned IR schemas, and step-perf's operator, parser, and trace code.

For C=1, the existing three-Scan reader/tail path remains. For C&gt;1, each lane owns independent K/V readers over the canonical shared cache layout: lane c reads tiles c, c+C, c+2C, and so on. Existing FlatmapCounter and address arithmetic supply the lane boundaries and addresses. Each lane has three general Scans followed by Accum(Last). Ordinary binary Max/Add trees and per-lane Exp/Mul operations perform the stable weighted merge; no routing node or lane-stream dimension remains.

Each C&gt;1 K reader, V reader, mask path, and Scan counter now instantiates its own `MetadataGen` on the consuming group. Metadata stays as host tensors until construction, with head indices generated directly. There is no metadata-source fan-out across reader address paths or Scan counters. Q and updated K/V tiles remain shared data streams. C=1 retains its existing path.

Two additional single-tile readers supply the current-token append, with one writer per K/V cache. Updated tiles are forwarded into their owning lane, so correctness does not depend on ordering cache writes against independent reads. Padding masks use global token positions and cover fully padded lanes.

Legacy fixture builders use general Scan and Accum(Last). Retired protobuf tags 49, 56, and 57 and their field names remain reserved; the corresponding messages and executable implementations are gone. Regenerate old protobuf graphs from the current builders.

## Validation

Fresh local checks on 2026-09-14, macOS arm64, Python 3.13, PyTorch 2.7.1, with step-perf rebuilt from the pinned source using `maturin develop --locked`:

- **25 focused Python tests passed**, including production C=1/2/4/8 with uniform/ragged sequences, multiple requests and heads, shuffled request slots, fully padded lanes, and negative logits. Outputs match independent double-precision dense attention. Every lane's actual read addresses and the complete updated K/V caches are checked exactly; production graphs have 2*C+2 cache readers and two cache writers for C&gt;1.
- Metadata checks require disjoint generator ancestors across every cache-reader address path and Scan counter, with each generator assigned to the consumer group. C&gt;1 checks include one, two, and four KV heads.
- Additional simulations cover matrix prefix/prior outputs and resets, two-input Scan folds, C=2/4/8 weighted merging, and the extracted prefill online-softmax tail. Both Python serializers are checked.
- **10 Rust tests passed** across wrapping masks, cache addressing, general Scan semantics, and protobuf wire tags, including retired routing tags decoding as unknown fields.
- Changed Python files compile, all diffs pass whitespace checks, and a separate code review found no actionable issues.

These are focused local checks, not GitHub CI or full-decoder hardware validation. Existing compiler/protobuf-version warnings remain. [Removal notes and reproduction commands](docs/scan-removal.md) document the scope.

## STeP graphs: C=1, 2, 4

Generated from the production builder after broadcast inference, with ragged lengths `[17,145,1]`, two KV heads, and no test-only probes. Each updated exact graph was also run successfully in step-perf against dense attention. C&gt;1 previews show the local metadata generators. PNGs group operations for readability; full SVGs show every node/edge and output shape.

| C | Nodes / edges | Scans / Last | Cache readers / writers | Complete graph |
|---|---:|---:|---:|---|
| 1 | 120 / 149 | 3 / 2 | 2 / 2 | [SVG](https://github.com/stanford-ppl/step_tl/blob/fc349e0/docs/graphs/c1-full.svg) |
| 2 | 278 / 329 | 6 / 6 | 6 / 2 | [SVG](https://github.com/stanford-ppl/step_tl/blob/fc349e0/docs/graphs/c2-full.svg) |
| 4 | 510 / 615 | 12 / 12 | 10 / 2 | [SVG](https://github.com/stanford-ppl/step_tl/blob/fc349e0/docs/graphs/c4-full.svg) |

&lt;details&gt;
&lt;summary&gt;C=1 graph overview&lt;/summary&gt;

![C=1 STeP graph](https://raw.githubusercontent.com/stanford-ppl/step_tl/fc349e0/docs/graphs/c1-overview.png)

[Open complete C=1 graph](https://github.com/stanford-ppl/step_tl/blob/fc349e0/docs/graphs/c1-full.svg)

&lt;/details&gt;

&lt;details&gt;
&lt;summary&gt;C=2 graph overview&lt;/summary&gt;

![C=2 STeP graph](https://raw.githubusercontent.com/stanford-ppl/step_tl/fc349e0/docs/graphs/c2-overview.png)

[Open complete C=2 graph](https://github.com/stanford-ppl/step_tl/blob/fc349e0/docs/graphs/c2-full.svg)

&lt;/details&gt;

&lt;details&gt;
&lt;summary&gt;C=4 graph overview&lt;/summary&gt;

![C=4 STeP graph](https://raw.githubusercontent.com/stanford-ppl/step_tl/fc349e0/docs/graphs/c4-overview.png)

[Open complete C=4 graph](https://github.com/stanford-ppl/step_tl/blob/fc349e0/docs/graphs/c4-full.svg)

&lt;/details&gt;

### Existing elasticy lowering versus remaining gaps

[Full node-by-node audit, source links, inventory, and reproduction script](https://github.com/stanford-ppl/step_tl/blob/fc349e0/docs/graphs/README.md).

- **Existing structural paths:** memory readers/writers, MetadataGen, Broadcast/Flatten/Promote, RepeatRef/RepeatStatic/FlatmapCounter, C=1 partition/reassembly and cache-address/filter nodes, Bufferize/Streamify, fused cache append, and ordinary arithmetic/matmul/comparison/reduction maps.
- **Missing or incomplete:** general Scan, Accum(Last), NegInf initialization, ToConstInt in C=1, SelectToScalar in C&gt;1, and correct MaskCol values/orientation. C&gt;1 now avoids ToConstInt and ConsumerContext metadata drains.
- **Schema blocker:** frontend general Scan uses tag 55, while the checked hwsim schema uses tag 55 for chiplet placement. The backend's existing legacy Scan49 lowering does not implement the new Scan contract.
- **Numerical BSV caveat:** the checked ALU is stubbed (unary returns input; binary adds regardless of opcode). Existing structural lowering/opcodes do not establish numerical hardware support. No Bluespec/dfsim execution is claimed.

Audit baseline: hwsim `697b85e`, its IR `31d7236`, elasticy `8741d0e`; uncommitted local changes are excluded.

## Hardware scope

General Scan/Last hardware lowering remains separate work. This change introduces no replacement operator or new IR field. It does not implement hwsim/RTL lowering or claim hardware performance parity.

## Dependency pins

- step_tl schema: `7371d64` on `stanford-ppl/step_perf_ir`, branch `codex/gina-general-operators`.
- step-perf: `7beaabd` on `gina7484/step-perf`, branch `codex/remove-nathan-scan`.
- step-perf schema: `9f50803` on `stanford-ppl/step_perf_ir`, branch `codex/gina-general-operators-step-perf`.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-10T23:45:20Z — const-antin — review_requested

- 2026-09-14T17:37:29Z — const-antin — renamed

- 2026-09-14T18:12:45Z — const-antin — renamed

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

- 2026-09-04T22:36:21Z — Konstantin Hoßfeld — committed
- 2026-09-04T22:44:04Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:08:39Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:08:46Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:17:28Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:32:09Z — Konstantin Hoßfeld — committed
- 2026-09-04T23:44:45Z — Konstantin Hoßfeld — committed
- 2026-09-10T23:45:20Z — const-antin — review_requested
- 2026-09-14T17:17:08Z — Konstantin Hoßfeld — committed
- 2026-09-14T17:37:29Z — const-antin — renamed
- 2026-09-14T18:11:26Z — Konstantin Hoßfeld — committed
- 2026-09-14T18:12:45Z — const-antin — renamed
- 2026-09-14T18:25:09Z — Konstantin Hoßfeld — committed
- 2026-09-14T18:41:07Z — Konstantin Hoßfeld — committed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
