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
