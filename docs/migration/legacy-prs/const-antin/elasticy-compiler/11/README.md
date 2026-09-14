# Historical pull request: const-antin/elasticy-compiler #11

<pre>Fuse unary chains into configurable temporal CU programs</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/11

Author: const-antin  
State: open  
Created: 2026-09-11T22:39:29Z  
Updated: 2026-09-11T22:55:30Z  
Closed: —  
Merged: —

## Description

<pre>Taylor expansion currently occupies a broadcast and four spatial arithmetic nodes. Rewrite it as `x+1 → square → ×0.5 → +0.5` and fuse eligible single-consumer unary chains into temporal CU programs before packing. `HWSIM_MAX_UNARY_STEPS` defaults to 5 and splits longer chains; fusion preserves context, chiplet ownership, placement groups, fan-out and shape boundaries.

Emit ordered opcode/immediate vectors through the hardware's checked `unarySequenceConfig` helper. Keep legacy singleton configs complete, preserve singleton immediates in Rust simulation, and share the Rust CU accumulator with sequence state. The algebraic rewrite intentionally changes BF16 rounding order. The existing BSV dataflow stub and Rust integer arithmetic model are unchanged in scope.

Validation: 13 sequence tests, 24 packing/codegen tests (1 existing ignored), and the Taylor rewrite test pass on the rebased branch. Cross-repository validation compiles the exact generated Taylor config, exercises hardware capacities 5 and 3, and rejects an oversized generated program. Rust runtime tests cover step timing, metadata, EOF, backpressure, reconfiguration and config serialization.

Broader suites encounter an interconnect jam-window assertion and the machine-wide Symbolica license limit; both reproduce from clean pre-change commit `697b85e`. No claim of a fully passing broad suite or BF16 numerical RTL.

Requires companion hardware PR https://github.com/const-antin/elasticy/pull/29. See `docs/unary-sequences.md` for build parameters and reproduction.


End-to-end followup: a real STeP 64×64 Reader → Exp → Writer workload passed normal hwsim PnR and instruction encoding, then ran on freshly built production `mkModernHeteroSystemTest`. Compiler limits 5 and 3 each produced all 16 expected stub-ALU tile payloads, one writer end token, and completion at cycle 40,164 with no errors. Runtime decoder logs confirm the four-step versus three-step-plus-singleton configs. This is dataflow/payload validation, not numerical Exp accuracy. The full build also caught and fixed the matmul ALU wrapper's missing callback implementation.

Integration PR and checked-in workload evidence: https://github.com/const-antin/elasticy-integrated/pull/17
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

- 2026-09-11T22:18:16Z — Konstantin Hoßfeld — committed
- 2026-09-11T22:50:57Z — const-antin — cross-referenced
- 2026-09-11T22:55:06Z — const-antin — cross-referenced

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
