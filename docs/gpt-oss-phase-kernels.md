# Phase-parameterized GPT-OSS decode layer

The new entry point is `step_tl/end_to_end/gpt_oss_parallel.py:build_parallel_layer`.
It builds ordinary STeP streaming operations for one BS1 decode layer. The legacy
`gpt_oss.py:build_layer` is unchanged. Runtime router IDs select expert weights;
the host does not preselect the experts.

`step_py.kernels.phase_parallel.LayerParallelism` independently configures Q, K,
V, output projection, router, expert gate/up/down, both norms and attention.
`ProjectionPlan` has `output_partitions`, `input_partitions`, `local_tp`, and
optional explicit `ranks`. Output partitioning avoids inter-chiplet partial
sums. Input partitioning first sums local contributions and finishes at the
configured system center. `local_tp` counts separate compute nodes, not scan
contexts. The first candidate requires at least two local lanes.

## Presets

| Phase | 4×4 chiplets | 8×8 chiplets |
|---|---|---|
| Reduction center | rank 5 | rank 27 |
| Input norm | center, local 2 | center, local 2 |
| Q/K/V projections | 8 family owners, local TP2 | 8 family owners, local TP2 |
| Attention | HP8 × QP2; local QP2 | HP8 × QP8; local SP2 |
| Attention scan contexts | C8 per pipeline | C8 per pipeline |
| Output projection | output TP16 × local2 | output TP64 × local2 |
| Second norm | all chiplets, local2; scalar reduction to center | same |
| Router | output4 × input4 × local2 | output4 × input16 × local2 |
| Experts | EP1, output TP16 × local2 | EP1, output TP64 × local2 |
| Expert execution | four runtime-selected waves through fixed pipelines | same |
| Weighted mixture / residual | output owners | output owners |

All inter-chiplet reductions target a central chiplet. For even dimensions one
of the four central chiplets may be selected. A top-left anchor on 4×4 or 8×8 is
rejected. Local attention SP merges stay local; inter-chiplet SP merges finish
at the center. KV readers are shared between query consumers with the same
head and token slice. `share_kv_reads=False` explicitly permits duplicate reads.

Plans live in `example/configs/gpt_oss_parallel_{4x4,8x8}.json`. EP is configurable
and must divide the number of selected experts; the default remains EP1.
Gate and up must produce matching intermediate partitions.

## Mandatory Weight/KV FIFO PMUs

Every manifest entry categorized `weights` or `kv_read` is listed in
`required-fifo-readers.json`, including small biases, norm scales, attention
sinks, and dynamic expert weight readers. PnR must insert a bounded FIFO into
the existing IO-group PMU for **every** listed reader. There is no minimum
tensor size and no fallback to an unbuffered reader. A missing IO slot, missing
reader, incompatible ports or unplaceable graph is a compile error.

The current hardware has `SETS × FRAMES_PER_SET = 128 × 8 = 1024` frames.
Required FIFOs use `storage_limit = 0x80000000 | 1024`; the high bit selects the
existing FIFO instruction encoding. Both contexts share these 1024 frames.
No large data FIFO is allocated before the PMU. The Python plan rejects a
different capacity until the hardware model and contract are updated together.
The optional legacy prefetch heuristic retains its existing 512-tile policy.
Activation replay and residual storage use their regular PMU operations.

The compiled contract binds reader IDs to the protobuf and reader manifest
using SHA256. `run_flow.py` loads it in the separate PnR process, checks the grid
and capacity, and verifies every required entry in the actual
`hwsim/io-prefetch.json` output. This also rejects older compiler binaries that
ignore the new required-capacity setting. Native STeP arithmetic simulation
alone does **not** prove that physical FIFO insertion took place.

## Usage

With the normal project Python environment:

```sh
GPT_OSS_PARALLEL_PLAN="$PWD/example/configs/gpt_oss_parallel_4x4.json" \
GPT_OSS_CONTEXT=128 \
python scripts/run_flow.py gpt_oss_parallel -c
```

`GPT_OSS_CONTEXT` includes the current token. `GPT_OSS_LAYER_INDEX=1` selects a
full-attention layer; even indices select the configured sliding window.
The program fixture uses synthetic weights with shared expert backing storage;
call `build_parallel_layer` with distinct real weights for model comparisons.
Full serialization still writes the addressed tensor images.

Custom callers must serialize a broadcast-expanded graph, call
`layer.export_contract(output_directory)`, and bind the contract hashes as in
the program's `finalize_compile` hook before invoking the normal flow.
`PHASE_NAMES` must accompany serialization to preserve temporal phase folding.

## Validation and limits

`step_tl/tests/test_phase_parallel.py` checks complete layer arithmetic against
the independent eager reference, local/inter-chiplet SP, EP2, sliding windows,
empty/ragged KV caches, C8, input-sharded projections, KV writes, ownership and
complete required-reader coverage. Full GPT-OSS dimensions are graph-tested on
both 16 and 64 chiplets. `scripts/tests/test_parallel_kernel_contract.py` checks
cross-process configuration, stale hashes and missing/incorrect FIFO reports.
Rust `io_prefetch` tests cover dynamic readers, missing shape information,
packed fanout, full-capacity storage and rejection of capacity overflow.

Hardware lowering of both full model shapes has passed. That is not a physical
placement or timing result. A small 2×2 smoke graph exceeded one chiplet's IO
capacity with GRID_N=4 (13 slots needed versus 12 available); the capacity check
correctly rejected it. The same smoke graph with GRID_N=5 passed packing and inserted all 122 required
FIFO PMUs at 1024 frames each. The busiest physical unit uses 13 stream IDs.
The chiplet scheduler default has now been raised from 10 to 16 in hardware
and compiler, including per-resource ready and order-waiting metadata queues.
The bounds checks remain active. Explicit FIFO codegen and RMU admission bounds
now use the physical PMU capacity rather than the old hard-coded 512 limit.

The repeated compiler run passes both former limits. It next rejects a
physical `RetileGather` because hardware layout-aware gather is not implemented;
this remains open. No complete hardware binary, full-size routed run, bandwidth
result, or prefetch speedup is claimed for these new kernels yet. Link connection
limits remain 20 and payload SRAM capacity is unchanged.

Scheduler boundary and preloading regressions can be reproduced with
`python elasticy/test/Scheduler/run_capacity.py`; the RMU capacity guard checks
use `python elasticy/test/SCU/elements/run_bounded_capacity.py`. Existing cached
DAM models are keyed by hardware source hashes, including `Parameters.bsv`, so
the changed scheduler requires a fresh matching model rather than a cached
10-slot binary.
