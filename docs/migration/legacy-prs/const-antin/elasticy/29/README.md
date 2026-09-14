# Historical pull request: const-antin/elasticy #29

<pre>Execute configurable unary sequences using the CU accumulator</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/29

Author: const-antin  
State: open  
Created: 2026-09-11T22:39:36Z  
Updated: 2026-09-11T22:55:32Z  
Closed: —  
Merged: —

## Description

<pre>Consecutive unary operations currently require spatial CU stages. Add `Tag_UnarySequence` with an ordered opcode/immediate program, executing one operation per cycle in `mkAccumWithUnary` using the existing `acc` Tile register. Accumulation, retile packing and unary sequences remain mutually exclusive modes; the input FIFO retains metadata until the final result is acknowledged.

The capacity defaults to 5 and is configurable with `-D HWSIM_MAX_UNARY_STEPS=N`. A checked config helper rejects oversized emitted programs, and runtime configuration rejects zero/oversized lengths. Preserve the legacy accumulator interface and existing binary-map discriminant; add CU port decoding and program-validator support.

Validation: `bash test/SCU/Operators/run_unary_sequence_tests.sh` tests capacities 5 and 3, every legal length, functional opcode/immediate order, stalled outputs/EOF, reconfiguration, accumulation/retile transitions, CU routing and invalid lengths. The exact hwsim-generated four-step Taylor fixture compiles at capacity 5 and is rejected at capacity 3. Two Python validator tests pass. The production ALU remains the existing dataflow stub; functional test ALUs verify instruction sequencing.

Companion hwsim PR https://github.com/stanford-ppl/hwsim/pull/11 emits the Taylor rewrite `x+1 → square → ×0.5 → +0.5` into these units. Rebuild hardware and regenerate serialized configuration after changing capacity.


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

- 2026-09-11T22:19:46Z — Konstantin Hoßfeld — committed
- 2026-09-11T22:45:38Z — Konstantin Hoßfeld — committed
- 2026-09-11T22:50:55Z — const-antin — cross-referenced
- 2026-09-11T22:55:06Z — const-antin — cross-referenced

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
