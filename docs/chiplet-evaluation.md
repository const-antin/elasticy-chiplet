# Chiplet evaluation

Work is isolated in `.worktrees/elasticy-chiplets`, branch
`feature/elasticy-chiplets` in the parent and implementation submodules.

## Configuration

The pilot uses four chiplets (2 by 2), local `GRID_N=1`, and ten scheduler
streams per physical location. All shard hardware parallel factors are one.
Python `ChipletPlacement(domain, shard)` is independent of execution group:
same pair colocates on one chiplet; siblings within a domain occupy different
chiplets. Simulated annealing chooses their physical locations.

Each chiplet has independent ingress and egress budgets for each of N/E/S/W.
A side's budget is shared by its physical data ports. C grants every P cycles
support fractional and multiple-port rates. A port can hold at most one grant;
there is no accumulating shared pool. Credit-return channels are not throttled.
All traditional offchip refill rates, capacities and transfer costs are one.

## Workloads and validation scope

`tiny_linear_chiplet_row` and `tiny_linear_chiplet_spatial` use identical seeded
X=[16,1024], W=[1024,1024], computing X @ W.T. These are reduced pilot dimensions,
not a full model projection. Row parallelism splits K four ways. Spatial
parallelism splits K and N two ways each, with private cell weight readers and
one activation reader per logical row.

For scale context, Qwen3-32B's published configuration has intermediate_size
25600 and hidden_size 5120, corresponding to an MLP down-projection
X=[16,25600] and W=[5120,25600]. Those full dimensions are not measured here.
Source: [Qwen3-32B configuration](https://huggingface.co/Qwen/Qwen3-32B/raw/main/config.json),
checked September 7, 2026.

Logical output-column tiles span N for the row example and N/2 for the spatial
example. Lowering still produces physical 16-by-16 tiles. This tiling avoids
excess global buffering and shared-broadcast backpressure at bounded channel
depth. Both final examples have passed actual functional step-perf comparisons
with torch at channel depth two, including the default 1024 dimensions.

Bluesim currently models reduced-width/stub arithmetic, so its output hashes
validate transport consistency, not floating-point GEMM correctness. Do not
describe matching Bluesim hex files as a torch numerical comparison.

## Build and encode

Use `make lightning` for the system build. With cwd `elasticy`:

```sh
make lightning TOPFILE=src/System/ChipletSystem.bsv TOPMODULE=mkChipletSystemTest \
  'BSC_DEFS=-D CHIPLET_SYSTEM' \
  B_SIM_BUILD_DIR=build/bluesim/test_System_ChipletSystemTest_mkChipletSystemEmptyTest \
  -o b_sim
```

The resulting `build/bin/mkChipletSystemTest_b_sim` and its `.so` are reused
without recompilation for every workload's runtime bandwidth sweep.

Instruction encoding is separate from hardware compilation. Generated examples
all use the BSV package name `PackedConfigs`. When switching examples in a shared
build cache, timestamp-only dependency checking can silently reuse the previous
example's package. Force fresh encoding of the selected generated source:

```sh
touch ../example/out/tiny_linear_chiplet_row_1024/hwsim/graph/PackedConfigs.bsv
make lightning \
  TOPFILE=../example/out/tiny_linear_chiplet_row_1024/hwsim/graph/PackedConfigs.bsv \
  TOPMODULE=mkPackedConfigsSmoke 'BSC_DEFS=-D CHIPLET_SYSTEM' \
  B_SIM_BUILD_DIR=build/bluesim/test_System_ChipletSystemTest_mkChipletSystemEmptyTest
cp instructions.hex ../example/out/tiny_linear_chiplet_row_1024/step/instructions.hex
```

Check the actual simulation's decoded reader/store IDs against PackedConfigs,
not just the encoder's configuration count. The final row example reads IDs
0,5,9,13,17 and writes ID23. The final spatial example reads 0,1,3,5,8,11 and
writes ID20. Both write 64 physical output tiles. IDs describe these generated
artifacts, not a stable kernel API.

## Sweep contract

`scripts/sweep_chiplet_bandwidth.py` runs an existing executable, never compilation
or placement. Supply the selected run directory, expected output file/tile count,
and every config/reader artifact using repeated `--artifact` arguments.
The executable, shared library, instructions and supplied artifacts are hashed
and checked before and after each run. Only `chiplet_bandwidth.hex` varies.

Baseline bypass precedes C/P rates 8/1,4/1,2/1,1/1,1/2,1/4,1/8,1/16. Each mapping
uses its own baseline; 1.2 times baseline cycles marks 20% degradation. Runs are
sequential. Timeouts and missing/malformed/inconsistent outputs are failures,
not cycle measurements. Keep failed result directories and use a fresh directory
for a corrected attempt. Saved manifests record artifact hashes, the run directory
and rate points. The corrected row invocation, from the parent worktree, is:

```sh
MPLCONFIGDIR=/private/tmp/elasticy-chiplets-mpl python3.11 scripts/sweep_chiplet_bandwidth.py \
  --executable elasticy/build/bin/mkChipletSystemTest_b_sim \
  --run-dir example/out/tiny_linear_chiplet_row_1024/step \
  --results example/out/tiny_linear_chiplet_row_1024/chiplet_sweep_v2 \
  --artifact example/out/tiny_linear_chiplet_row_1024/hwsim/graph/PackedConfigs.bsv \
  --artifact example/out/tiny_linear_chiplet_row_1024/step/0.hex \
  --artifact example/out/tiny_linear_chiplet_row_1024/step/5.hex \
  --artifact example/out/tiny_linear_chiplet_row_1024/step/9.hex \
  --artifact example/out/tiny_linear_chiplet_row_1024/step/13.hex \
  --artifact example/out/tiny_linear_chiplet_row_1024/step/17.hex \
  --output 23.hex:64 --timeout-secs 240
```

## Completed row pilot

The final row sweep completed all nine points with 64 fresh output tiles per
run, byte-identical to its baseline. Executable, shared library, instructions,
configuration and reader-file hashes remained unchanged. This is transport
validation; the separate step-perf tests establish floating-point correctness.

| Grants C / period P | Execution cycles | Relative to bypass |
| --- | ---: | ---: |
| Bypass | 3429 | 1.0000 |
| 8 / 1 | 3432 | 1.0009 |
| 4 / 1 | 3432 | 1.0009 |
| 2 / 1 | 3432 | 1.0009 |
| 1 / 1 | 3432 | 1.0009 |
| 1 / 2 | 3436 | 1.0020 |
| 1 / 4 | 3552 | 1.0359 |
| 1 / 8 | 3824 | 1.1152 |
| 1 / 16 | 4344 | 1.2668 |

For this fixed mapping, the sampled 20% slowdown crossing is bracketed by
1/16 and 1/8 physical-transfer grants per cycle per side/direction. Do not
interpret straight lines between sampled points as an exact threshold.
Each completed run took roughly 57–67 seconds wall time, excluding compilation.

Artifacts: `example/out/tiny_linear_chiplet_row_1024/chiplet_sweep_v2/` contains
`sweep.csv`, `normalized_cycles.png`, `manifest.json`, and per-point hex/log/
output files. The earlier `chiplet_sweep/` attempt is a rejected stale-encoder
run and must not be merged into these results.

## Spatial pilot: one PMU-buggy point excluded

Eight of nine spatial points completed with 64 fresh output tiles each,
byte-identical to the spatial baseline. The C=1/P=4 run timed out and is
explicitly excluded as a **PMU-buggy run**, not a bandwidth measurement.
The user approved deferring this individual failure instead of extending
the hardware debugging effort. Its original timeout record and log remain
unchanged; no cycle count is inferred or interpolated for it.

| Grants C / period P | Execution cycles | Relative to bypass |
| --- | ---: | ---: |
| Bypass | 3384 | 1.0000 |
| 8 / 1 | 3386 | 1.0006 |
| 4 / 1 | 3386 | 1.0006 |
| 2 / 1 | 3386 | 1.0006 |
| 1 / 1 | 3386 | 1.0006 |
| 1 / 2 | 3394 | 1.0030 |
| 1 / 4 | Excluded: PMU-buggy timeout | — |
| 1 / 8 | 3643 | 1.0765 |
| 1 / 16 | 4019 | 1.1876 |

The slowest successfully measured rate is 18.76% above baseline; the sampled
successful points do not establish a 20% crossing. The missing point prevents
a claim that the entire tested range is stall-free. The plot breaks the
successful-measurement line at C=1/P=4 and annotates its saved timeout status.

The failure localizes to weight PMU(4,2): output stops after 48 tiles while
its metadata-patch, eviction-removal and pending-ack-deallocation queues are
full. A pending token and output acknowledgment stop retiring. Generated
scheduling shows the store rule can preempt cleanup rules; a no-progress
store/cleanup dependency cycle is the current hypothesis, not a verified fix.
The C=1/P=8 and C=1/P=16 runs complete, so this is not evidence that the
1/4 rate is intrinsically too slow. No production PMU change is included.

Artifacts are in
`example/out/tiny_linear_chiplet_spatial_fulln_final/chiplet_sweep/`, including
`sweep.csv`, `normalized_cycles.png`, `manifest.json` and point06's failed log.
The frozen executable and shared-library hashes match the completed row sweep.

To reproduce into a **new** results directory with the saved placement and inputs:

```sh
MPLCONFIGDIR=/private/tmp/elasticy-chiplets-mpl python3.11 scripts/sweep_chiplet_bandwidth.py \
  --executable elasticy/build/bin/mkChipletSystemTest_b_sim \
  --run-dir example/out/tiny_linear_chiplet_spatial_fulln_final/step \
  --results example/out/tiny_linear_chiplet_spatial_fulln_final/chiplet_sweep_repeat \
  --artifact example/out/tiny_linear_chiplet_spatial_fulln_final/hwsim/graph/PackedConfigs.bsv \
  --artifact example/out/tiny_linear_chiplet_spatial_fulln_final/step/0.hex \
  --artifact example/out/tiny_linear_chiplet_spatial_fulln_final/step/1.hex \
  --artifact example/out/tiny_linear_chiplet_spatial_fulln_final/step/3.hex \
  --artifact example/out/tiny_linear_chiplet_spatial_fulln_final/step/5.hex \
  --artifact example/out/tiny_linear_chiplet_spatial_fulln_final/step/8.hex \
  --artifact example/out/tiny_linear_chiplet_spatial_fulln_final/step/11.hex \
  --output 20.hex:64 --timeout-secs 240
```

The original invocation used `chiplet_sweep` as its results directory and
returned failure because point06 timed out. This is deliberately not changed
to a successful all-points exit after the exclusion. Large raw Bluesim logs
remain locally beside each point; compact input/output/measurement artifacts
are versioned.

## Cross-chiplet throughput sanity check

`elasticy/test/System/ChipletCounterConfigs.bsv` supplies the diagnostic encoder.
Counter PMU(2,1) and Printer IO(3,1) are adjacent across a chiplet boundary.
Both may use local stream ID0 because the physical locations differ. Explicit
coordinates are only for this isolated link test; workload placement remains SA.

With runtime bandwidth bypass, 512 ordered payloads arrived at CC673 through
CC1184, followed by exactly one EndToken. Trimming 32 messages from each end
leaves 447 intervals, all one cycle: exactly one physical tile per cycle.

```sh
python3.11 scripts/check_chiplet_throughput.py \
  example/out/chiplet_link_sanity/cross/bluesim.log --expected-count 512 --trim 32
```

Raw log and JSON measurement are in `example/out/chiplet_link_sanity/cross/`.
The sanity result does not establish multi-port aggregate or throttled fairness;
those have separate arbiter tests and workload measurements.

## Combined sequence/KV decode pilot

`example/programs/tiny_decode_chiplet.py` adapts the combined sequence/KV
attention helpers from step_tl `feature/combined-sequence-kv-tp` at `546e5d0`.
The small pilot uses batch=1, one head, head_dim=32, tile_N=16, two cache
blocks, and sequence/K/V parallel degrees all two. Four logical owners each
contain two GEMV units. Score partials are summed before exponentiation;
sequence lanes share a global denominator, V columns are reassembled late,
and the last sequence lane performs all four cache writes.

The initial 2x2, GRID_N=1 fabric cannot fit the graph: the initial packed
graph needs 8 MMUs, 47 PMUs, 23 IO groups and 8 CUs. GRID_N=2 also has too
few PMUs in aggregate. The pilot therefore uses the user-authorized
**2x2 chiplets with GRID_N=3**, giving each chiplet 9 MMUs, 21 PMUs, 9 IO
groups and 9 CUs. Shared live K/V inputs belong to the last sequence lane's
first column, balancing IO demand without changing the computation.
Placement remains constrained simulated annealing, not Python coordinates.

Verified before hardware execution:

- Actual step-perf output agrees with the torch reference; all four updated
  cache sidecars are checked by `tests/test_tiny_decode_chiplet.py`.
- PnR contracts eight KV reads and four KV writes and emits 97 configurations.
- The N3-aware instruction validator accepts all 97 configurations.
- Real-hex DFSIM terminates all 241 active nodes with zero errors and zero
  shape/flit mismatches. Its 31 pending view nodes are not active operators.
- DFSIM's four cache-write data streams each contain one tile and an End;
  expected Bluesim outputs are `72.hex`, `90.hex`, `108.hex`, and `126.hex`
  with one tile each, plus two attention-result tiles in `147.hex`.

Two prerequisite compiler fixes are included: preserve side-effecting random
stores even when their dummy output is unused, and allocate collision-free
IDs for broadcast-tree relays. Both have focused regression tests and review.

The larger Bluesim build uses separate cache and binary directories, preserving
the completed GEMM sweeps' executable:

```sh
cd elasticy
/usr/bin/time -p make lightning \
  TOPFILE=src/System/ChipletSystem.bsv TOPMODULE=mkChipletSystemTest \
  'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=3' \
  B_SIM_BUILD_DIR=build/bluesim/chiplet_decode_n3 \
  BIN_DIR=build/bin/chiplet_decode_n3 -o b_sim
```

The first N3 build failed after 2305.31 seconds: the top-level compiler was
killed with signal 9 after sustained system paging. The independently
synthesized N3 chiplet completed, but no top-level executable was produced.
A separate instruction-encoder build completed in 12.62 seconds. A concrete
synthesis boundary for the repeated side-budget arbiters is included in the
elasticy submodule. The saved generated N3 model was recovered without
rerunning Bluespec elaboration: its 180,923-call reset block was split into 45
ordered helpers, the model stub and all native objects compiled, and the
225-MiB Bluesim shared library linked successfully. The helper transformer and
four focused tests are in `elasticy/res/split_reset_helpers.py` and
`elasticy/res/tests/test_split_reset_helpers.py`.

The linked executable has not yet completed the decode smoke run or bandwidth
sweep. Therefore no decode Bluesim cycle count, full-size attention result, or
decode bandwidth measurement is claimed. The native link is verified; runtime
execution remains an explicit follow-up gate.
As with the GEMMs, Bluesim's synthetic reads/reduced-width arithmetic can
establish transport and completion, not floating-point numerical equivalence.
