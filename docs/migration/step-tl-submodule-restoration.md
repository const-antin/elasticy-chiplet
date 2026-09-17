# STeP Shuffle submodule integration

Current example configuration: 16 input tokens with static N=16/F=64 tiles.
This configuration passes the full pipeline, including hardware control-flow
simulation. Earlier configurations and their failures are retained below.

PR integration also merges main's `5f29ef98` index-offset extension. Hardware
input masks are shifted into the local 128-bucket window before applying the
configured bucket count; output masks remain local one-hot selectors. Zero
local masks drop their items, preserving this branch's step-perf contract.
Generated frontend graphs currently use offset zero. Re-encode instructions
after this merge. The full-fabric cycle measurements below predate that merge;
post-merge checks cover the combined PMU behavior and configuration encoding.

The parent branch `codex/shuffle-isca` restores `step_tl` as a gitlink to
`https://github.com/stanford-ppl/step_tl.git`. The nested branch with the same
name starts at `isca_bench` (`c48238f`) and merges the imported main frontend
baseline (`e7ebd6a`). The main integration's post-import frontend changes from
`2e1ac406` are applied in that merge, including stage annotations and phase order.
The upstream `isca_bench` branch is unchanged.

The two frontend merge conflicts retain both Shuffle and Scan in broadcast
inference and use the newer hardware serializer, which delegates protobuf
serialization to the shared serializer. Main's chiplet, attention, Scan,
Counter and heterogeneous-parallelism capabilities remain available.

All three `step_perf_ir` checkouts use the merged schema. Shuffle is field 56:
its ISCA field 48 collided with main's `parallel_factor`, and field 55 already
holds chiplet ownership. Existing main field numbers are preserved. Regenerate
ISCA `.pb` files and all hardware instructions before use.

The nested `step-perf` branch merges its ISCA implementation with main's simulator
and tracing support. A 2 MiB minimum coroutine stack prevents recursive NPY
header parsing from overflowing the default 32 KiB debug-build stack on macOS.

Selector hex exports now encode selection i in bit i, matching step-perf and
the hardware PMU. Previously the exporters reversed the bucket order. Both the
standalone frontend hardware exporter and integrated dfsim exporter agree.

Initialize recorded pins with `./scripts/bootstrap.sh`, then generate Python
bindings with `make step-tl-proto`. The pinned dependencies are published on
`codex/shuffle-isca` branches in `stanford-ppl/step_perf_ir`,
`gina7484/step-perf`, and `stanford-ppl/step_tl`. Keep those commits reachable
when merging the parent integration; upstream `isca_bench` remains unchanged.

## Shuffle implementation

The existing PMU path is `elasticy/src/SMU/BSV_PMU.bsv`, already present on main
at `4191d99f`. This branch extends that path to match step-perf's two outputs:
nonempty buckets in increasing order, one-hot bucket selection before bucket
data, stable order within each bucket, and zero-mask item dropping. Entirely
empty groups remain unsupported, as in step-perf. See
[`elasticy/docs/pmu-shuffle.md`](../../elasticy/docs/pmu-shuffle.md) for the exact
stop-token contract, storage differences and hardware tests.

The compiler retains logical rank `r` and lowers tensor Shuffle to physical
rank `r + 2`. Scalar metadata streams have no hardware tile dimensions, so they
retain rank `r`. The scalar bucket-mask output must not be tiled. An unused mask
output receives a real sink, preventing PMU backpressure from blocking data.

The existing numerical ALU stubs and omitted numerical opcode fields remain
intentional. Only routing metadata receives executable opcodes: mask/index
conversion, U64 constant assignment, U64 multiplication and U64 addition.
Hardware integration therefore checks stream/control behavior, not end-to-end
MoE floating-point accuracy; step-perf supplies numerical validation.

## Reproducing the examples

`tiny_shuffle_moe` uses nine tokens, four experts (one unused), top-2 routing,
32-wide inputs/intermediates and fixed 16x16 tiles. `mixtral_shuffle_static` uses
the first 16 tokens of the linked benchmark's recorded B=64 routing with eight
experts, width 512, intermediate width 1792 and fixed N=16/F=64 tiles. Each graph contains three
Shuffle operators, including output reassembly.

```sh
python scripts/run_flow.py tiny_shuffle_moe -cs --detailed-step-perf
python scripts/run_flow.py mixtral_shuffle_static -cs
python scripts/run_flow.py tiny_shuffle_moe -dp --chiplets \
  --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --dfsim-real-hex --dfsim-timeout-secs 300
DAM_BUILD_JOBS=4 DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1 \
python scripts/run_flow.py tiny_shuffle_moe -xe --chiplets \
  --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --elasticy-backend dam --dam-scalar-bits 4 \
  --dam-max-cycles 2000000 --dam-timeout-secs 300
```

Use the same latter commands with `mixtral_shuffle_static` for the static case.
Four-by-four chiplets provide enough PMU capacity for a single execution phase;
the two-by-two configuration is too small. Run these commands with the Python
environment containing the merged frontend, generated protobuf and simulator.

## Initial integration validation (B=64, N=32)

Both examples compile with three Shuffle nodes, pass step-perf, pass real-input
dfsim and place into one execution phase on the 4x4 chiplet fabric. The small
example's detailed numerical step-perf run took 1,080 cycles; static Mixtral's
integrated timing run took 467,668 cycles. DF simulation completed at 713 and
132,437 cycles respectively. These cycle counts belong to different simulation
models and should not be interpreted as numerical or timing equivalence.

The static DF run needed more than the initial 60-second wall-clock cap; the
300-second run completed. Both packed hardware configurations encode.

Focused regression coverage includes main frontend serialization/chiplet/Scan
capabilities, Shuffle stream semantics, scalar RepeatRef and weight-reader
lowering, PMU port assignment, dedicated routing opcodes, selector bit order,
and failure propagation. DF timeouts now return a failing status, and failed
step-perf results raise after preserving `golden.json`.

The hardware examples use the existing tensor-mocking flags because the ALUs
are stubs and DF `.hex` tensor sidecars contain scalar FP32 placeholders, not
address-indexed hardware tile images. Running those sidecars as real packed
tensor input fails with `AddressStreamFile: short or malformed hex word`.
Metadata and selector sidecars have the required widths and remain real under
these flags; they drive all expert and token routing.

The tiny hardware control run completed in 8,493 execution cycles (global done
at cycle 8,622), with all 16 chiplets finished/idle, balanced message counts and
no error markers. This verifies the complete routed pipeline with real control
metadata and mocked tensor payloads.

Validation used focused integration/regression suites rather than claiming a
green legacy full suite. A broad `routing` test filter also exercised the
unchanged `partition_multi_hot_below_min` panic expectation, which fails because
that operator currently skips below-minimum bits. The relevant new routing
tests passed when selected directly.

Static Mixtral's full hardware control run was attempted with the same model
and real metadata. It reached logged cycle 159,657 while continuing to transfer
data, but did not reach global completion within the 300-second wall-clock
limit. The driver terminated all workers and returned failure. No operator
error was logged before the timeout. Hardware completion for this larger case
is **not verified**; rerun the documented command with a longer
`--dam-timeout-secs` to continue this validation.

## Longer static Mixtral run and shape comparison

A rerun with `--dam-timeout-secs 3600` progressed beyond the earlier timeout
and failed at cycle 303,625: output-reassembly Shuffle on chiplet14, location
(7,14), reported `FATAL: OUT OF STORAGE`. It held all128 on-chip sets,
512 off-chip pages and all virtual pages, with1,024 tiles on-chip,4,096
off-chip and2,040 spilled to neighbors; no output had been read. The error
fired after20,000 cycles without available spill capacity. Increasing the
wall-clock timeout alone therefore does not resolve this case.

Shape checks agree between generated BSV and DF: input reader
`[1,64,1,1,32]`, transposed gate/up weight walks `[4,32]`, down-weight walk
`[32,4]`, and final output `[86,1,1,32]`. The86 token IDs comprise64 real
tokens and22 padding IDs. Expert counts `[13,10,17,14,17,10,24,23]` each
pad to32, yielding256 expert rows. The output Shuffle must collect
256×32=8,192 physical tiles before releasing its group. Dfsim's unbounded
host storage admits this; the placed PMU's finite storage does not.

The hardware trace contains7,163 incoming output-Shuffle tiles before
backpressure. Their complete ordered `(st,t_st)` sequence exactly matches
the first7,163 entries of dfsim channel244 (graph Shuffle40 data input).
Dfsim eventually receives the group's closing `(4,2)` boundary and emits
86×32=2,752 tiles after contribution accumulation. This is evidence of
matching stream shape/boundary semantics up to the capacity failure, not
proof of a completed hardware output or numerical equivalence.

Artifacts: `example/out/mixtral_shuffle_static/hwsim/dam/run-yx5naziu/`,
particularly `driver.log` and `chip_14.log`. Tensor payloads remained mocked;
routing metadata was real.

## Reduced 32-token run

The example now takes the first 32 tokens from the recorded 64-token trace,
keeping N=32/F=64 static tiling. Expert counts are
`[8,5,10,6,9,3,12,11]`; each still pads to 32 rows. Thus the output Shuffle
still buffers 256 contribution rows / 8,192 physical tiles, despite the
smaller real batch. There are 61 output token IDs including padding.

Step-perf passed at 466,055 cycles and dfsim passed at 127,614 cycles.
Placement and hardware encoding passed. The hardware control run ended with
`OUT OF STORAGE` on chiplet 14 at driver cycle 246,317, reporting the same
1,024 on-chip, 4,096 off-chip and 2,040 neighbor-spilled tiles, with no reads
back. Halving the real token count alone does not remove the capacity limit.
Tensor payloads were mocked and routing metadata remained real.

Run artifacts: `example/out/mixtral_shuffle_static/hwsim/dam/run-j93v439r/`;
the terminal error is in `driver.log` and `chip_14.log`.

## Reduced 16-token run

The example now takes the first 16 tokens, retaining N=32/F=64. Expert counts
are `[5,3,4,2,4,1,5,8]`. All eight experts still pad to 32 rows, so the
output Shuffle requires the same 256 contribution rows / 8,192 physical
tiles. There are 47 output token IDs including padding.

Step-perf passed at 465,205 cycles; dfsim passed at 129,699 cycles; placement
and encoding passed. The DAM/Bluesim hardware run used a 4x4 chiplet grid,
GRID_N=1, four-bit scalars, mocked tensor reads/writes and real routing
metadata, with limits of 2,000,000 cycles and 3,600 seconds. It ended with
`OUT OF STORAGE` at driver cycle 231,917 on chiplet 14, again reporting
1,024 on-chip + 4,096 off-chip + 2,040 neighbor-spilled tiles and no reads
back. This was a storage failure, not a timeout.

Run artifacts: `example/out/mixtral_shuffle_static/hwsim/dam/run-n2vbbg1m/`.

## N=16 padding: full pipeline passes

With the same 16 real tokens, reducing tile N from 32 to 16 pads each of the
eight experts to 16 rows. This produces 128 contribution rows / 4,096 physical
tiles for the final Shuffle, and 31 output token IDs including padding.

All stages passed: step-perf at 233,517 cycles, dfsim at 77,328 cycles,
placement, encoding, and DAM/Bluesim hardware at 125,936 execution cycles.
The hardware reported global done at cycle 126,065 and 143 quiet cycles;
wall time was approximately 264 seconds. The fabric remained 4x4 chiplets
with GRID_N=1 and four-bit scalars. Tensor reads/writes remained mocked;
routing metadata was real. This validates hardware control-flow completion,
not full hardware floating-point numerics.

Artifacts: `example/out/mixtral_shuffle_static/hwsim/dam/run-880ym3zx/`,
including `report.json` and `driver.log`. The complete driver command was
the documented flow with `-csdpxe`, `--dfsim-timeout-secs 300` and
`--dam-timeout-secs 3600`.
