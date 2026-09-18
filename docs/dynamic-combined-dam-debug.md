# Regular dynamic combined workload on DAM

The regular `dynamic_combined_elasticy` wrapper uses `qwen1_5b`, `scale_seq=1`,
and `is_small=True` (this checkout has no `is_tiny` argument). The run preserves
the default single-shot softmax and uses four-bit scalars.

## Verified result

The regular workload now **terminates automatically on a 2×2 mesh of GRID_N=2
chiplets**, with the shared-meta hardware, four-bit scalars, and two programming
phases (106 configurations). Run `run-71hsdxvo` under
`example/out/dynamic_combined_dam_boundary_fixed/hwsim/dam/` completed successfully:

| Measurement | Result |
| --- | ---: |
| Start cycle | 115 |
| Global done cycle | 59,994 |
| Execution cycles | 59,879 |
| Simulated cycles including quiet suffix | 60,160 |
| Observed quiet suffix | 166 cycles |
| Runtime (excluding compilation) | 165.48 s |
| Final output | 16 data tokens, then End |

All four worker processes acknowledged location initialization, loaded the global
instruction stream, and reported final status 3 (initialized, finished, idle).
`run_flow` exited zero with "All stages completed successfully". The final writer
is IO(5,3), file ID159, and its last input arrived at cycle59,987. The updated
`hwsim/interconnect-dam.html` visual was generated and opened for this completed
run. This verifies protocol completion; it is not a floating-point accuracy test
of the four-bit scalar model.

Cached model key:
`7481072e26c2f8fb49e232f3e465d800d98628f858943c507fb3bed2f22f2abe`.
All four locations use this same model. For the final run, use the reproduction
commands below with output directory `example/out/dynamic_combined_dam_boundary_fixed`.
Rebuild hwsim's `pnr` after applying the boundary-classification change before
running placement. The sections below retain the debugging evidence leading to
this result.

## Reproduction

Use Python with torch, numpy, and **step_perf built from the pinned step_tl
dependency**. An older installed step_perf extension panicked during compilation;
rebuilding that extension resolved the failure. Generate the protobuf bindings
with `make step-tl-proto` and build the pinned hwsim `pnr` binary first.

```bash
python scripts/run_flow.py dynamic_combined_elasticy -c \
  --out-dir example/out/dynamic_combined_dam
HWSIM_PLACER_SEED=42 python scripts/run_flow.py dynamic_combined_elasticy -dpx \
  --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 2 \
  --dfsim-timeout-secs 120 --out-dir example/out/dynamic_combined_dam
DAM_BUILD_JOBS=8 python scripts/run_flow.py dynamic_combined_elasticy -e \
  --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 2 \
  --elasticy-backend dam --dam-scalar-bits 4 \
  --dam-max-cycles 100000 --dam-timeout-secs 1800 \
  --out-dir example/out/dynamic_combined_dam
```

Before the boundary fix, lowering, capacity checks, placement and configuration
generation produced 103 configurations in two phases. The hwsim dataflow simulation terminated at
63,340 cycles, with all 303 active nodes terminated.

## Reproduced hardware discrepancies

1. Metadata inputs 90–92 contained eight hex digits per line, but the compiler
   maps them to SelectGen, whose Bluespec reader consumes 32 digits. The real
   reader read the first zero in file 90 as `0x1000000002000000`, consuming parts
   of subsequent records. The shared emitter now zero-pads each u32 value to a
   128-bit word. This preserves the existing low-32-bit numerical semantics.
2. SelectGen hard-coded stop tokens 2 and 3. For the emitted shape `[32]`, hwsim
   instead emits 31 tokens with stop 0, then one with stop 1, then End. Bluespec
   now derives stops from the configured shape and advances its position only
   on acknowledgment.

The actual reader regression passes values, stops, End, backpressure and
reconfiguration for `[32]`, `[4, 8]`, and `[32, 1, 1]`:

```bash
python -m unittest tests.test_emit_dfsim_reader_hex
python tests/run_select_gen_probe.py
```

With only the formatting fix, the full hardware run still stalled: its last
observed fabric transfer was at cycle 4,126, and it reached 91,136 cycles with
unfinished units and no further fabric traffic. That diagnostic run was stopped
manually before its limit. The formatting-only rerun reused the exact cached
Bluesim model. The stop-token fix requires a new hardware build.

## Completion and VC timing

DAM still automatically completes when every worker reports hardware finished
and idle, with no boundary transfers or outstanding flits for the final quiet
suffix (20 cycles by default, checked at epoch boundaries). A cycle-limit failure
is not successful completion. Neither completion logic nor VC routing was changed
by these reader fixes.

The previous single-lane comparison was recorded in
`dam-bluesim-prototype/docs/lagos-single-lane.json`, removed after `9f8cbcc4`
and recoverable from git history. All six runs, covering both
lane counts, started at cycle 513 and completed at cycle 872 with identical
outputs. Removing the second lane halves peak mesh bandwidth; it does not insert
an every-other-cycle clock. That lightly communicating workload does not establish
unchanged execution cycles for a communication-heavy workload.

## Single-phase control and multiphase failure

The same compiled workload completes automatically on a 3×3 mesh of GRID_N=2
chiplets. Placement uses 102 configurations in one phase. Run
`example/out/dynamic_combined_dam_3x3/hwsim/dam/run-tc77n8o0` reports start cycle
111, global completion at 51,869, and 51,758 execution cycles. All nine workers
report finished; the final output writer receives 16 data tokens and End.
Wall time was 393.52 seconds on the local machine. This run reused the GRID_N=2
Bluesim model built for the 2×2 run.

The 2×2 run with both reader corrections still reaches its 100,000-cycle cap
without completion (`run-t8p18jxk`). The DAM visualizer identifies a cross-phase
cycle: the old configuration at PMU(2,5) sends through a Flatten at PMU(6,8),
which targets the next configuration at PMU(2,5). The old configuration cannot
finish until the next one consumes its output.

The planner classified this crossing as buffered because the consumer's packed
group contains a PMU. However, the actual consumer is a Flatten whose path
bypasses that PMU's storage. The patch in hwsim checks the actual consumer node
instead of any node in its group. A regression reproduces the erroneous
reservation of a metadata bypass and checks that direct PMU consumers retain
reservation behavior:

```bash
cd hwsim
cargo test --test phase_boundary_buffering
```

Both integration tests pass. The general hwsim library test harness currently
has unrelated compile errors in scalar.rs; it has not passed. Regenerated 2×2
placement still uses two phases, with four inserted boundary buffers and seven
reserved PMU groups (previously one and four), totaling 106 configurations.

**Intermediate result before the token-retirement fix:** the regenerated mapping gets past the old
stall but a worker exits after cycle 7,729. Repeated runs reproduce that exit.
Added worker diagnostics establish process exit status 0, rather than a signal
or DAM cycle cap. The termination was subsequently localized as described below.
The later verified run is recorded above.

## DAM interconnect visualization

The visualizer accepts a DAM run directory, preserves physical coordinates when
stream IDs are reused, and distinguishes sends from receives. For example:

```bash
python elasticy/visualize_interconnect.py \
  example/out/dynamic_combined_dam/hwsim/dam/run-t8p18jxk \
  --config example/out/dynamic_combined_dam/hwsim/graph/PackedConfigs.bsv \
  -o example/out/dynamic_combined_dam/hwsim/interconnect-dam.html \
  --json example/out/dynamic_combined_dam/hwsim/interconnect-dam.json
python elasticy/test_visualize_interconnect.py
```

Use Fit, the node selector, or Focus output to inspect the graph. Edge tooltips
show send/receive counts and the last arrival cycle. Stream-End coloring describes
observed streams, not the scheduler's hardware completion signal. The stalled
2×2 output writer at IO(0,7) receives no data; the 3×3 counterpart receives its
full output and End. Eleven visualizer regressions pass.

### Captured termination and stream divergence

LLDB confirms the termination is `dollar_fatal` called by
`MOD_mkReconfigurablePMU_3META_COMPUTE::RL_cu1_binarymap_compute`, at instance
`top.sys.pmu_units_4` in chiplet 0: physical PMU(2,3), stream 1, order 1.
Its DIV_BF16 inputs carry stop ranks 3 and 2. BinaryMap currently hides the
explanatory messages behind DEBUG_BINARYMAP=0, and the Bluesim Tcl launcher
returns status 0 after this fatal call; DAM correctly treats the missing reply
as failure.

The caller was resolved without recompiling C++: a diagnostic shared library
was relinked from the cached `.o` files plus `libbsprim.a` and `libbskernel.a`,
retaining symbols that the normal link export map strips. The original cached
model remains unchanged. Diagnostic logs are under
`/tmp/dynamic-boundary-lldb/run-inputs/`; the first stop at 7,729 also reproduced
with the original model. Offsets for the two input messages were computed from
the matching generated C++ header before inspecting their memory in LLDB.

Comparing received stream prefixes against the successful 3×3 run:

- Division PMU(2,3)'s data input (450 messages) and reference input (32 messages)
  have identical stop-token sequences to their 3×3 equivalents.
- Its scalar input differs at zero-based items 31 and 32: `[1, 2]` instead of
  `[2, 1]` before the local Flatten/Repeat stages.
- Tracing that scalar input through CU(9,2) reaches accumulating PMU(9,7),
  equivalent to PMU(9,3) in the 3×3 mapping. Its external data input (929
  messages), reference input (37), and unrelated metadata input (67) all match
  the successful run's stop-token prefixes.
- Its accumulator output, looped back into input 2, already differs at items
  31 and 32. This localizes the next investigation to that PMU's read/accumulate
  path, rather than the downstream Flatten or the inter-chiplet transport.

There is an existing `PMUTokenTimingStTest.bsv` describing an earlier timing
sensitivity bug, but it exercises plain buffering with internal repeat=2.
This workload instead uses rank=2, accum_rank=4, internal repeat=0, followed by
an Accum(rank=1). A regression must cover this accumulating configuration and
vary token arrival and output backpressure; passing the older test alone would
not validate this failure.

### Isolated PMU regression

Added `tests/run_pmu_accum_timing_probe.py` with a 2,016-beat stop-token fixture
(the first 64 reduction groups of the successful workload). Three PMUs use
rank=2, accum_rank=4, repeat=0 and different producer/token/consumer timing.
Every raw output stop is checked against the reduction contract, before any
following Accum or metadata operator.

The first executable regression reproduced the problem on the production PMU:
`FAIL instance=1 item=79 st=2 expected=3 cycle=2875`.
This confirms that the fabric, phase switching and downstream accumulator are
not required to trigger the mismatch. Initial testbench scheduling conflicts
were corrected before this failure was observed; the failing build had no
"consume can never fire" warning. This was the failing baseline; the same regression passes after the fix.

The diagnostic probe identifies the cause of the shifted stream: at time 28030,
`phase8_accept_token` accepts a reference while `phase7_accum_drain_req` fires.
The generated schedule suppresses the wrapper's `dequeue_and_pass` rule in that
cycle because it conflicts with the drain's CReg accesses. The wrapper therefore
does not remove the reference from its input FIFO. At 28040 the PMU accepts the
same reference again through its lookahead path. The extra read shifts subsequent
outputs and eventually changes the observed stop-token sequence.

### Resolving the scheduling cycle without splitting retirement

The first successful workaround split accepted-token retirement into a separate
wrapper rule. Run `run-8if32sg7` used that workaround (59,897 execution cycles). The final implementation
restores the original combined `dequeue_and_pass` rule and resolves the underlying
ordering cycle inside `BSV_PMU.bsv` instead.

The generated schedule exposed two opposing orders:

- Reading the pending output-token slot must follow its producer in the drain
  request rule.
- Reading `rg_accum_bram_pending[1]` must precede that rule's write to the same
  CReg port. Similarly, the original `rg_token_et_pending[0]` read must precede
  End acceptance, while reading its produced token slot follows acceptance.

Putting both reads inside output handling made the combined wrapper rule
mutually exclusive with the producers. Urgency favored the drain/End rules,
which could suppress input retirement after the PMU had already accepted input.

An unconditional `sample_token_completion` rule now reads the completion
predicates into combinational wires before their CReg updates. Output handling
reads those wires later in the same cycle, retaining the original CReg port
views while allowing it to follow token production. No CReg ports change, no
register state or pipeline stage is added, and the wrapper is unchanged from
HEAD. The sample rule is checked with `fire_when_enabled` and
`no_implicit_conditions`.

The isolated model's generated firing condition is now:

```text
WILL_FIRE_dequeue_and_pass = CAN_FIRE_dequeue_and_pass && !WILL_FIRE_configure
```

All ten PMUs in the full chiplet model have the same condition, with only
`apply_scheduler_config` as the blocker. Neither accumulation drain nor End
acceptance blocks retirement. The accumulating probe
passes all three timing variants (128 output stops and End per PMU), and the
existing `PMUTokenTimingStTest.bsv` passes all three repeated-read variants.
Retained logs are `/tmp/pmu-accum-schedule-probe/run.log` and
`/tmp/pmu-repeat-schedule-probe/run.log`.

`PMUAccumForceDrainTest.bsv` also passes: four accumulated tiles arrive with the
expected values and final stop rank 2, followed by End after all four tiles.
For the integer scalar model, its BF16 literals were replaced in a temporary
copy by integer 1, 2 and 3; all control logic and checks stayed intact. Retained
source and result: `/tmp/PMUAccumForceDrainTest.bsv` and
`/tmp/pmu-force-drain-schedule-probe/run.log`.

The full rebuilt model completes automatically in `run-71hsdxvo`, as recorded
above. Compared with the split-rule workaround, execution takes 18 fewer cycles
(59,879 versus 59,897). Wall times were 165.48 s versus 152.37 s; these individual
local runs do not establish a simulator speed improvement.

The ordered comparison covers 734 sent/received streams and 559,232 trace
records. 730 streams are byte-for-byte identical after removing cycle timestamps.
The remaining four traces are the send/receive sides of two PMU loopbacks:
PMU(2,3) and PMU(9,7). Their only differences are packed reference addresses
(236 records counting send and receive); these contain virtual-pointer allocation
IDs. The PMU allocator can reuse IDs in a different order when scheduling timing
changes. All tile payloads, stop ranks, t_st fields, End markers, deallocation
flags and per-stream counts/order match. All downstream data, including the
final writer's 16 tiles and End, match byte-for-byte. This is workload-level
behavioral validation, not proof of equivalence for every possible PMU input.

Raw comparison evidence is retained in
`/tmp/pmu-scheduling-validation/full-stream-comparison.json` and
`/tmp/pmu-scheduling-validation/differing-stream-bodies.json`.
The updated interconnect visual was regenerated and opened for the final run.

## Cache invalidation and explicit rebuilding

The DAM chiplet cache hashes hardware source contents (including uncommitted
edits), native adapters, build scripts, compiler identities and build settings.
It checks artifact hashes on reuse and verifies that sources/toolchains did not
change during compilation. Mesh dimensions and bandwidth do not require a new
chiplet model when local GRID_N and hardware/build settings stay the same.
The instruction encoder normally uses Make dependency timestamps.

Add `--dam-force-rebuild` to a `run_flow --elasticy-backend dam -e ...` invocation
to rebuild both the instruction encoder in a fresh directory and the chiplet
model even if its cache is valid. A failed model build preserves the previous
cached model. This is useful after external tool/library changes or restoring
files with old timestamps. Ordinary Bluespec source edits already invalidate
the content-addressed chiplet cache automatically.

## One-bit rerun in the main checkout (2026-09-10)

Both runs use a 2x2 mesh, GRID_N=2, depth-20 channels, bandwidth 1/1,
scalar_bits=1 and optimization level 2. Both terminate automatically with all
four workers initialized, finished and idle. Build time is excluded below;
throughput is execution_cycles / DAM wall_seconds (global fabric cycles).

| Placement | Run | Execution cycles | DAM wall seconds | Global cycles/s |
| --- | --- | ---: | ---: | ---: |
| Fresh full run_flow placement | run-01bkufcp | 59,465 | 97.6587375 | 608.906 |
| Saved four-bit validation placement | run-u6bplckx | 59,879 | 99.477830208 | 601.933 |

Outputs are under `example/out/dynamic_combined_dam_scalar1` and
`example/out/dynamic_combined_dam_scalar1_same_placement`, respectively. Each
contains the DAM `hwsim/dam/run-*/report.json` with timing and completion evidence.
The second run explicitly reuses cached model `5820edd5000c`; its 59,879 execution
cycles, 427,344 boundary transfers, and 166-cycle final quiet suffix match the
previous four-bit run. The newly generated placement differs despite seed 42,
so the saved-placement result is the appropriate cycle-count comparison.

At 601.933 global cycles/s, 10 ms of target execution at a 1 GHz clock (10 million
cycles) extrapolates to 16,613 seconds, approximately 4 hours 37 minutes. This
assumes throughput stays similar for the longer workload; it is not a 10-million-
cycle measurement. At 2 GHz the estimated wall time doubles.
