# Bufferize `storage_limit`

A stream is the storage unit closed by a stop token at or above the Bufferize
rank (for accumulation, the PMU's drain boundary). `storage_limit` counts whole
live streams. It is a bound on a unit's own logical payload, not on physical
allocator occupancy.

## Ordinary streams

- **Reserve** on the stream's first stored tile.
- **Whole-stream admission.** Once a stream holds a slot, the rest of it is
  never capacity-stalled. Capacity only stalls a *new* stream at its first
  tile. Physical PMU readiness and ordinary downstream backpressure still
  apply.
- **Release** at the stream's final deallocating *storage read*: the local
  BRAM read issue, or arrival in the load buffer for off-chip and neighbour
  pages. Admission sees a local final read in the same cycle, so a new stream
  can start in exactly the cycle the old one leaves storage. Accepting a
  reference and intermediate repeat reads release nothing.
- **Bound.** For equal-length streams of N tiles, at most
  `storage_limit * N` tiles are in storage, plus up to one set
  (`FRAMES_PER_SET`, 8 tiles) of already-read tail waiting in the PMU output
  buffer. That tail is the `c` in `storage_limit * N + c`. No stream length
  is predicted; `size_hint` is never treated as a promised length.

Releasing at output retirement instead (as PR 76 did) leaves a 3-cycle gap at
every stream boundary: limit 2 then runs N=16 streams at 0.844 of full rate.
Releasing at the final read, visible the same cycle, runs them at 1.000000.
The same-cycle path needed two schedule splits in `BSV_PMU.bsv`: the read
issue rule into general and small-pool copies (only the general copy publishes
the final read), and the off-chip credit snapshot into read and write rules.

## Short-stream pool

Pool eligibility is unchanged (`useSmallPool`: `2 <= size_hint <= FRAMES_PER_SET`,
no parallel, no passthrough, no unsupported accumulation, repeat count > 0).
A pool keeps its established floor, which preserves full short-stream
throughput:

- scalar accumulation: `max(storage_limit, 4)` slots;
- other eligible streams: `max(storage_limit, 6 + ceil(FRAMES_PER_SET / size_hint))`.

The pool's free-slot FIFO is the admission gate while the pool is active.

## Other modes

- **Parallel (retile).** Capacity is counted in tiles. A unit is
  `cols_per_chunk * (Linear_To_Blocked ? n : rows_per_mgroup)` tiles; a unit
  starts only if a whole unit fits, and each final-pass read returns one tile
  as it leaves storage. The effective limit is `min(storage_limit, atomic + 1)`
  units, where `atomic` is one m-group (or the whole matrix when repeated at
  matrix rank). One unit beyond the atomic group already overlaps store and
  read fully; more only races stores against reads. A limit below `atomic`
  is rejected at configuration, and the compiler warns below `atomic + 1`.
- **Parallel accumulation** releases at matrix retirement.
- **External-loop accumulation** (`accum_rank` set, repeat count 0) ignores
  `storage_limit`. Its consumer may retain every result until End before
  returning a reference; counting it deadlocks such consumers. Main never
  counted these either.
- **Passthrough** ignores `storage_limit`, as on main. It spills rather than
  backpressuring its producer (credit-less cross-chip links). Bounding
  transit storage is an open design question (see
  `CrossChipCompilerRequirements.md`), not part of this change.
- **Shuffle** is unchanged.
- `storage_limit = 0` is rejected for non-passthrough Bufferize.

## Known costs

- **Short streams without a size hint at limit 2.** Without a hint they take
  the general path, and two streams cannot cover the write-to-read latency
  for N = 4 and 5 (0.80 and 0.77 of full rate, versus 0.84 and 0.87 on main,
  where the unbounded count hid it). Limit 3 or a size hint recovers main's
  rate. The downtiler sets a size hint only for rank-1 and rank-2 Bufferizes
  with static tile dimensions; rank >= 3, dynamic shapes and chunked-finals
  buffers have none.
- **Retile below `atomic + 1`** does not fully overlap store and read; the
  compiler prints a warning.

## Validation

- `test/run_storage_limit_regression.py` builds focused blocked-consumer tests
  with `STORAGE_CAPACITY_TRACE`. `PMUStorageLimitTest` checks input minus
  final-pass output on every cycle against `slots * N + c` plus two transport
  beats, independently of the RMU's own counters, and checks nonuniform
  payload, stop tokens, EndToken and three configurations.
- `test/run_storage_throughput.py` compares identical fixtures against an
  **unchanged main** tree (not PR 76) and fails on any >1% throughput loss.
- Full-fabric checks: `test/run_throughput_sweep.py` and
  `test/run_dam_shuffle.py` on the chiplet 4x4 GRID_N=1 DAM, run on both the
  candidate and unchanged main.
