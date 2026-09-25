# Issue 75: `storage_limit` bound with whole-stream admission

Candidate: this branch. Baseline: unchanged upstream main `72a99090`, in a
separate worktree with only the new test fixtures copied in. Every comparison
below runs identical fixtures, programs and flags on both trees. This is not
PR 76; see "Relation to PR 76".

The contract is in `elasticy/docs/storage-limit.md`. In short: a stream
reserves on its first stored tile, is never capacity-stalled after that, and
frees its slot at its final storage read, visible to admission in the same
cycle. Equal-length streams of N tiles retain at most `storage_limit * N`
tiles plus one set (8 tiles) of read-out tail. Short pooled streams keep their
existing floor. Passthrough and external-loop accumulation ignore the limit.

Superseded: the per-tile "handoff" experiment committed in `aeb34fd6` and its
results. Those files were replaced by the ones below; they remain in history.

## Capacity (focused, `STORAGE_CAPACITY_TRACE`)

`capacity.json`, `targeted.json`: 85 + 4 cases, all pass. The fixture checks
input minus final-pass output against `slots * N + 8 + 2` on every cycle,
plus nonuniform payload, stop tokens, EndToken and three configurations.

- Limit 2, blocked consumer: N16 accepts 33 tiles, N128 257, N512 1025
  (two whole streams plus one ingress beat).
- Whole-stream admission: in all 62 fixed-length bounded cases, input stops
  at a stream boundary (within the two transport beats), never partway into a
  stream.
- Passthrough cases confirm it ignores the limit; limit-1 cases pass.

`negative-control.json`: the same fixture on unchanged main fails the bound
(N16/limit 2: 43 tiles accepted against a ceiling of 42; N128: 267 against
266). The candidate accepts 33 and 257.

## Focused throughput vs main

`throughput.json` (`run_storage_throughput.py`, limit 2): 18/18 pass, every
case equal or faster. Long ordinary streams now read at exactly 1.000000.

`throughput-matrix.json`: 153 paired cases (ordinary with and without size
hint, N 2-256; repeat; backpressure; scalar and external accumulation; limits
2/3/4/8/20). All pass in both trees: 54 faster, 97 equal, 2 slower.

The two slower cases are unknown-size (no size hint) short streams at limit 2:
N4 0.803 vs 0.842 and N5 0.772 vs 0.868. Main hid their write-to-read latency
with its unbounded count. Limit 3, or a size hint (pool path), recovers main's
rate.

## Full fabric (DAM, chiplet 4x4 GRID_N=1), candidate vs main

`dam-sweep-comparison.json` (`run_throughput_sweep.py`, 120 points each):
120/120 correct on both trees. Execution cycles: 16 points more than 0.5%
faster, 104 within 0.5%, none slower. The largest gains are at limit 2, where
main's unbounded count spilled: ordinary N1024 79,595 -> 39,617, repeat N512
143,986 -> 67,315, repeat N1024 479,609 -> 264,055. Retile at limit 20 is
1-19% faster.

`dam-shuffle-comparison.json` (`run_dam_shuffle.py`): 57/57 pass on both trees,
with identical execution cycles in all 57 cases.

`flash-decode.json`: one placement per run, executed on both hardware trees.
All runs pass program validation and drain completely (tensor data mocked).

| Run | Main | Candidate | Change |
|---|---:|---:|---:|
| Qwen inner layer, C=1 | 146,494 | 146,502 | +0.005% |
| Chunked, C=1 | 112,328 | 112,328 | 0 |
| Chunked, C=2 | 95,703 | 95,687 | -0.017% |
| Chunked, C=4 | 53,663 | 53,417 | -0.458% |
| Chunked, C=8 | 32,149 | 32,183 | +0.106% |

The compiler prints the new retile warning for these programs: their parallel
buffers use `storage_limit=8`, one below the full-overlap point of 9.

## Relation to PR 76

PR 76 (draft, base `2da52bcf`) releases capacity at output retirement, which
costs 3 cycles per stream boundary (N16 at limit 2: 0.844 of full rate). It
also shrinks the short-stream pool to the limit, bounds passthrough (limit 1
deadlocks), and counts external-loop accumulation. This change does none of
those. It keeps PR 76's regression fixture idea and its config validation.

## Reproduction

From `elasticy/`, in both this tree and an unchanged `72a99090` tree with the
new fixtures copied in:

```
make TOPFILE=test/PMUStorageThroughputTest.bsv TOPMODULE=mkPMUStorageThroughputTest NPROC=2 'BSC_DEFS=-D SIM_SCALAR_BITS=4' lightning
make TOPFILE=test/PMUSmallAccumSweepTest.bsv TOPMODULE=mkPMUSmallAccumSweepTest NPROC=2 'BSC_DEFS=-D SIM_SCALAR_BITS=4' lightning
python3 test/run_storage_throughput.py --baseline /path/to/main/elasticy --output OUT
python3 test/run_storage_limit_regression.py --output OUT
python3 test/run_throughput_sweep.py --output OUT --work WORK --jobs 3
python3 test/run_dam_shuffle.py --output OUT --work WORK --jobs 3
```

Provenance files record source, fixture, model and driver hashes.
