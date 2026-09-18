# Secure baseline verdict after the monorepo migration

Scope: re-establish the verified `flash_decode` baseline on the merged monorepo
(`origin/main` at `b0994da`) and get FlashDecode and the membench throughput
sweeps running again. Branch `verify/monorepo-secure-baseline`.

## Verdict

**Usable.** 29/29 focused checks pass, FlashDecode C=1 and C=2 both complete on
the DAM fabric, chunking gives the expected speedup, and 5 of 6 membench modes
sweep completely. One open fidelity defect (off-chip credit pools) and one
deliberately unfixed compiler defect (KV write stride units) are listed below.

## Checks

| check | result |
| --- | --- |
| hwsim compiler regressions (15 filters + `phase_boundary_buffering`) | 16/16 |
| focused PMU RTL: read-issue interval, shared and reused internal-loop ports, remote chain reuse and termination | 5/5 |
| `io_credit` suite from elasticy#30 | 5/5 |
| DAM runtime (cargo) and fake-fabric (unittest) | 2/2 |
| FlashDecode numeric | 1/1 |
| FlashDecode C=1 and C=2 end to end on DAM | complete, clean exit, 0 fatals across 16 chiplets |

PMU read throughput still reaches II=1: cycles 776..1287, 511 back-to-back
beats, zero gaps -- identical to the pre-merge record. Port reclamation holds
under backpressure (128 in, 512 out, 0 mismatches, `internal_port=0`).

## Chunking

Chunking works and is time-multiplexed rather than duplicated. The compiler
emits three `Tag_Select` configs with `num_contexts` 1 for C=1 and 2 for C=2,
and the fabric's own `write_config` traces show the same. Resources do not scale
with chunk count (`Tag_Accum` 12 in both, `Tag_Bufferize` 44 vs 46).

Measured on equal terms -- both ragged, both freshly compiled at the same anneal
budget, C>=2 carrying the spill knobs it needs to place:

| case | cycles | tiles emitted |
| --- | --- | --- |
| C=1 | 102,392 | 389,086 |
| C=2 | 65,005 | 437,422 |

C=2 is 1.58x faster while doing 12% more work. Note the magnitude is bounded by
the scan-loop fraction of the program, so C does not buy Cx; recorded gains
range from 1.19x (batch 16, S=1) to 2.50x (batch 32, S=1), and
`docs/flashdecode/SWEEP_RESULTS.md` shows C=8/C=16 regressing past a C=4 optimum.

### Measurement hazard

Identical C=1 configurations across three fresh compiles produced 73,038,
80,634 and 102,392 cycles -- a 40% spread. `HWSIM_ANNEAL_SECS` is wall-clock
bounded, so concurrent machine load changes how many annealing iterations the
placer gets. `docs/flashdecode/SWEEP_RESULTS.md` says the same ("annealing is wall-clock bounded,
so each compile is a fresh draw ... not bit-reproducible") and notes
`HWSIM_ANNEAL_ITERS=N` makes a placement reproducible. Any future comparison
should use iteration counts, not seconds, and must not reuse one case's
placement while varying another's.

An earlier conclusion in this work that C=2 was slower than C=1 was an artifact
of exactly that mistake: re-running only the execute stage against two
pre-existing placements compares placements, not configurations.

## membench throughput sweeps

Run on `--system small` (`PMUSmallFabric`: one IO, one PMU, its own credit hub).
That is the fabric these sweeps measure and it builds in about a minute.

| mode | storage limit 2 | storage limit 20 |
| --- | --- | --- |
| baseline | 11/11 | 11/11 |
| repeat | 11/11 | 11/11 |
| accum_chunk | 11/11 | 11/11 |
| accum_group | 11/11 | 11/11 |
| retile_l2b | excluded by the mode | 7/10 |
| retile_b2l | excluded by the mode | 7/10 |

Every completed point produced the expected flit counts, which is membench's
correctness gate.

Throughput saturates near 0.50 save / 0.51 read on this fabric. The mode specs
want `tx > 0.9` on target ports; with a single IO and PMU behind a 2x1
interconnect that ceiling looks structural, so this fabric is the right yardstick
for mode coverage and regressions but probably not for the `tx > 0.9` goal.

### Why retile stops at n >= 256

A test-size limit, not a defect. Retile is a permutation, so a rank-N buffer
releases nothing until a level-N stop token closes -- the PMU reported
`tiles served to reader: 0`. It spills as designed and exhausts everything:
`on-chip sets 128/128`, `off-chip pages 512/512`, giving 1024 + 4096 = 5,120
tiles of capacity. Retile needs `32 * n`:

    n=128 -> 4,096 fits;  n=256 -> 8,192;  n=512 -> 16,384;  n=1024 -> 32,768

and `PMUSmallFabric` has no neighbouring PMUs to spill sideways to (its header
says so), unlike the 36-PMU fabric. It completes exactly the sizes that fit.

## Fixed here

1. **`file_path_id` truncated to 7 bits.** `AddressStreamFile` resolved ids
   through a 128-entry `UInt#(7)` table with `truncate()`, and ids are frontend
   op ids that grow with graph size. FlashDecode's 168 became 40 and opened a
   nonexistent `40.hex`; write ids 132 and 182 aliased onto `4.hex` and
   `54.hex`, both tracked fixtures. Nothing was corrupted only because the run
   died first. Table widened to 512 and out-of-range ids are now rejected.
   `decode-final-smoke.json` already carried this as a known caveat.
2. **elasticy#30 applied** (`31b639a8`, address-stream pipelining) with its
   prerequisites; its `io_credit` tests confirm one transfer per cycle
   (`DATA cycle=N gap=1`). Merging `origin/migration/pr-elasticy-30` directly is
   destructive -- its `cae021a1` "translated base" grafts the old standalone
   elasticy history and deletes 20 files including `membench.py` and the
   verified PMU tests. See `tools/apply_pr_elasticy_30.sh`. `1f350df0` is
   excluded: it edits `src/SMU/BSV_PMU.bsv`, one of the three core PMU files
   verified byte-identical to the baseline.
3. **The unified printer lost membench's measurement contract.**
   `UnifiedMeta.bsv` replaced `Printer.bsv` in the datapath and printed
   `[MU n] Printer received:` with no cycle stamp. membench keys on `[CC: n]`
   plus the legacy phrases for both completion detection and its
   `flits / (last - first)` metric, so it could not measure anything.
   `test_membench.py` encodes that format. Restored via `get_time()`.
4. **`b_sim` could not pass plusargs.** Added `$(SIM_ARGS)` to the recipe.
5. **`hbm_util.py` was unusable outside one checkout** -- absolute path to
   `fabrics/default.json` and a hardcoded `peak=2` while the tree ships
   `OFFCHIP_READ_REFILL_PER_CYCLE = 1`, silently halving every utilization
   figure. Now repo-relative, reads the peak from the RTL, prints which peak it
   used, with `--fabric`/`--peak` overrides.
6. **The full-fabric build was broken** on this toolchain: bsc emits a ~376k
   line `mkVCInterconnect` whose nesting exceeds clang's default limit of 256
   (`bracket nesting level exceeded`). `res/bsc_cxx_wrapper.sh` now passes
   `-fbracket-depth=1024` when the compiler is clang. Not needed for current
   work -- the sweeps use `--system small` -- but it was silently unbuildable.

## Open

1. **Off-chip credit pools are per tile.** We simulate one chip, but
   `mkOffChipCreditMultiArbiter` is instantiated inside each
   `ModernHeteroSystem`, so 16 DAM instances hold 16 independent pools with no
   global arbitration -- 16x the aggregate off-chip bandwidth of a single tile.
   Off-chip figures from the chiplet fabric are therefore invalid.

   No fix landed, deliberately. Scaling each tile's budget to 1/NUM_CHIPS was
   considered and rejected: consumption is not uniform, and on a GRID_N=1
   chiplet grid many tiles' IO units are not instantiated for a given program,
   so an even split would throttle the tiles doing the work while crediting
   idle ones -- producing plausible-looking figures that are wrong in a
   direction nobody would notice. A correct fix needs chip-wide arbitration
   across DAM processes (the driver mediating one shared pool), which is a
   design change. Worth an issue. membench is unaffected: it is single-hub.

2. **KV write stride units.** `contract_kv_cache.rs` computes
   `per_head_stride_byte` with a hardcoded `BF16_BYTES = 2` rather than the
   configured scalar width, and the quantity is element-granular while
   AddressStream beats are tile-granular. `AddressStreamFile` asserts
   `address % (bits_per_beat/8) == 0`, which catches it. Needs a decision on how
   KV writes should be expressed in the unified stream.

3. **Off-chip read credits.** `docs/flashdecode/BASELINE_STATS.md` records
   `OFFCHIP_READ_REFILL_PER_CYCLE = 2` and `OFFCHIP_READ_BUCKET_MAX = 2`; the
   merged tree shipped 1 and 1, now restored to 2. Measured effect on
   FlashDecode was zero, but that tested a throughput lever against a
   latency-bound workload, so treat the restoration as fidelity rather than as
   evidence it does not matter. `INTERCONNECT_CREDIT_SLOTS` (14) and
   `MAX_PARALLEL_HEADS` (32) were unchanged, so this was not broad drift.

## Reproducing

Tooling in `baseline-validation-evidence/tools/`:

- `verify_baseline.py` -- the 29 checks, by group. Requires both a zero exit and
  an explicit `PASS` marker; several harnesses print `ERROR:`/`PASS` and still
  exit 0. Do not scan for `$fatal`: bsc echoes source lines in its cpp
  apostrophe warnings, so the token appears in passing tests' output.
- `run_membench_sweeps.py` -- the mode sweeps; `--system small` by default.
- `chunk_scaling_experiment.py` -- (chunks x scale) compile-and-run matrix.
- `gen_membench_input.py` -- regenerates `0.hex` at the current beat width.
- `apply_pr_elasticy_30.sh` -- applies elasticy#30 with path translation.
- `offchip_credit_experiment.py` -- sweeps the off-chip read constants.

FlashDecode on DAM needs `DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1`;
C>=2 additionally needs `HWSIM_META_EVICT_IO_MAX=3 HWSIM_META_EVICT_TO_IO=1
HWSIM_SPILL_PREFER_MMU=1 HWSIM_META_REFOLD=1 HWSIM_SPILL_EW_TARGET=13
HWSIM_SPILL_EW_TO_MMU=1` to place. Every one of those needs the `HWSIM_` prefix;
unprefixed names are silently ignored, which presents as a phase wanting 17 CUs
against the fabric's 16. Do not set `ELASTICY_UNIFORM_TOKENS` for a
chunk comparison: it replaces the ragged distribution with one uniform length,
shrinking the workload, and the frontend says uniform lengths "cannot be used to
argue about bandwidth or utilization".
