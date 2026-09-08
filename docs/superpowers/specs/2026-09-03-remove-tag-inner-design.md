# Single Payload Tag Design

## Goal

Use `Tag_Data` as the sole `ChannelMessageBody` variant for payload-bearing
stream beats. Remove the legacy duplicate payload tag everywhere and restore data delivery through
PMU group pipelines, including the `s44` `Flatten`/`BinaryMap` path.

## Design

Delete the legacy duplicate payload variant from `ChannelMessageBody`. Replace every legacy
constructor, pattern match, field access, and explanatory reference with the
equivalent `Tag_Data` form. The PMU group will stop translating ingress data
to a second internal tag; data remains `Tag_Data` across the group, metadata
operators, compute operators, `ReconfigurableMemoryUnit`, and `BSV_PMU`.

Standalone `Tag_EndToken` messages remain unchanged. Their ordering and
acknowledgement rules continue to guarantee that all data beats are accepted
before the end marker is emitted.

## Scope

- `src/Types.bsv`: remove the union variant and update protocol comments.
- PMU implementation and wrappers: consume and produce `Tag_Data` directly.
- PMU group ingress/output logic: remove duplicate-tag conversion and matching.
- Tests, repository guidance, and checked-in documentation: remove remaining
  legacy-tag references.
- Do not modify unrelated existing worktree changes.

## Regression Coverage

Add or adapt a focused group-level regression that demonstrates a configured
PMU metadata/compute chain emits its data beats before its standalone end
token. First run it against the current code and confirm the expected failure.
After the migration, run the focused PMU tests and recompile the modern
heterogeneous system used to produce `tmp.txt`/`tmp.html`.

## Acceptance Criteria

- Searching for the removed tag name returns no tracked matches.
- `ChannelMessageBody` has exactly one payload-bearing stream variant:
  `Tag_Data`.
- The focused regression receives data followed by one end token.
- Relevant PMU tests pass.
- `mkModernHeteroSystemTest` recompiles successfully.
