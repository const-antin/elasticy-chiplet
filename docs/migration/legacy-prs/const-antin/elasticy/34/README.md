# Historical pull request: const-antin/elasticy #34

<pre>Fix PMU remote chain metadata and accumulator residency under spill pressure</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy/pull/34

Author: const-antin  
State: open  
Created: 2026-09-14T01:57:57Z  
Updated: 2026-09-14T02:37:18Z  
Closed: —  
Merged: —

## Description

<pre>Decode replay can read beyond a remote PMU chain or return unreduced accumulator data when memory pressure changes allocation. In the bandwidth failures, PMU 587 supplies an unreduced terminal with `st=4` to ADD_BF16 while the local accumulator on the other input supplies `st=2`.

This writes remote terminal link metadata with its payload, keeps the active nonparallel accumulator workspace in local BRAM, makes completed pages spillable, and preserves absolute accumulator stops on remote/offchip reads. It also recovers a reserved local page after donation. Parallel accumulation and main's standalone-End forced drain are covered by regressions.

The focused suite reproduces three pre-fix failures (stale terminal continuation, first accumulator output 1 instead of 3, and a reserved-page deadlock). It checks interleaved remote chains, query replay, eviction and reread of hosted data, 1,040 spilled accumulator outputs, credit periods 4 and 32, and concurrent short/long groups.

Reproduce the checks on one machine with `python3 scripts/test_pmu_remote_storage.py`. See `docs/pmu-remote-storage-timing.md` for the failing configurations and individual commands. The full original query fixture, including PackedConfigs, instructions and data, is pinned at `48bf7ad6b59eca3a0a725f6f450d19242335c6e2` under `repro/query-replay-pmu`.

Related: #33.

Validation:
- All eleven main-branch tests pass through `scripts/test_pmu_remote_storage.py`, with no disabled-rule warnings, timeouts or compilation errors.
- The native model built with verified source and artifact hashes. The original query fixture passes its 30,000-cycle prefix check: 1,786 replay outputs match payload and stop tokens, with no foreign payload or BinaryMap error. This is a bounded regression replay, not full benchmark completion.
- All four original bandwidth failures were independently replayed and traced to the same group-620/input-index-7 remote accumulator mismatch.
- Exactly those four saved bandwidth experiments are re-enqueued with the fixed native model, unchanged instructions/inputs/placement and their original one-hour limits. Period 4 is running; full benchmark outcomes are pending.


The equivalent fixed benchmark snapshot is published on `fix/pmu-replay-timing` at `84e5b345`; it preserves the original simulator/graph compatibility for rerunning exactly the four saved period-4/8/16/32 experiments with unchanged instructions, inputs, placement and 3,600-second limits.

The fixed snapshot now also supports `python3 repro/query-replay-pmu/reproduce.py --expect-fixed --timeout 3600`, using the same captured inputs and a 30,000-cycle prefix check.
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2026-09-14T02:27:44Z — const-antin — ready_for_review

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

- 2026-09-14T00:53:24Z — Konstantin Hoßfeld — committed
- 2026-09-14T01:10:31Z — Konstantin Hoßfeld — committed
- 2026-09-14T01:17:30Z — Konstantin Hoßfeld — committed
- 2026-09-14T01:36:50Z — Konstantin Hoßfeld — committed
- 2026-09-14T01:50:24Z — Konstantin Hoßfeld — committed
- 2026-09-14T01:57:17Z — Konstantin Hoßfeld — committed
- 2026-09-14T02:08:36Z — Konstantin Hoßfeld — committed
- 2026-09-14T02:21:28Z — Konstantin Hoßfeld — committed
- 2026-09-14T02:27:44Z — const-antin — ready_for_review
- 2026-09-14T02:37:12Z — Konstantin Hoßfeld — committed
- 2026-09-14T16:27:14Z — const-antin — cross-referenced

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
