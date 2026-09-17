# STeP Shuffle submodule integration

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
bindings with `make step-tl-proto`. Commits created during this task are local
until the new dependency branches and parent branch are published; a remote-only
fresh clone cannot resolve unpublished gitlinks. Publish dependencies before the
frontend, and the frontend before the parent integration branch.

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
the linked benchmark's recorded B=64 routing with eight experts, width 512,
intermediate width 1792 and fixed N=32/F=64 tiles. Each graph contains three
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

## Integration validation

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
