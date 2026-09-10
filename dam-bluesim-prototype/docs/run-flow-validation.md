# Cached DAM flow validation

Validated on macOS arm64, 2026-09-09, with BSC 2025.07 and the real
`tiny_linear_chiplet_row` program (`CHIPLET_LINEAR_K=64`,
`CHIPLET_LINEAR_N=16`). The flow broadcasts 23 instructions, initializes each
node's runtime location with acknowledgment, and checks the output against dfsim.

| Mesh | Credits/period | Bypass | Execution cycles | Analysis |
| --- | --- | --- | ---: | --- |
| 2×2 | 1/1 | false | 844 | 6 passed, 0 failed, 1 skipped |
| 4×4 | 1/1 | false | 748 | 6 passed, 0 failed, 1 skipped |
| 4×4 | 1/8 | false | 771 | 6 passed, 0 failed, 1 skipped |
| 4×4 | 1/1 | true | 747 | 6 passed, 0 failed, 1 skipped |

The skipped check needs the optional step-perf trace. The optional Gantt refresh
also reports missing step-perf input; the simulation and output analysis succeed.
Execution cycles exclude initialization/loading. All runs advance 1024 cycles
through the final completion epoch. These cycle counts are correctness and
bandwidth observations, not wall-time scaling measurements.

All four configurations reuse cache key
`d03b368ddf8ccfd1f82b43184c87d712b30d7d2bf2e6b9ec2980b9be0bb4d370`.
The shared `node.so` SHA-256 is
`2260e5a1a9c3c3a1a2e81ad423f637c2ff5b32b7ddc4dba977a3e0a18707c55d`.
The final 2×2 and 4×4 `23.hex` outputs are byte-identical, SHA-256
`c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`.
[Recorded configurations and reports](run-flow-validation.json) identify the
local run directories. Source/tool changes intentionally invalidate this key.

## Reproduce

Use a Python environment containing the project's compiler dependencies (including
torch), with BSC, Cargo and a C++ compiler available. From the repository root:

```sh
CHIPLET_LINEAR_K=64 CHIPLET_LINEAR_N=16 python scripts/run_flow.py \
  tiny_linear_chiplet_row -cspdx --dfsim-real-hex \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --elasticy-backend dam --out-dir example/out/dam_flow_n1_4x4

python scripts/run_flow.py tiny_linear_chiplet_row -ea --ignore-performance \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --elasticy-backend dam --out-dir example/out/dam_flow_n1_4x4
```

Repeat the second command with `--chiplet-period 8` or `--chiplet-bypass` to
change bandwidth without rebuilding the model. For another mesh, repeat both
commands with the desired dimensions and a separate output directory so placement
matches the mesh. The small instruction encoder still compiles per program.

## Verification and limits

The focused Python suite passed 26 tests covering cache reuse/invalidation,
corruption, atomic publication, backend dispatch, trace compatibility, log errors,
and process-group cleanup (including a worker ignoring SIGTERM). The prototype
Rust suite passed 12 tests. Runtime process tests cover failures, finite cycle
caps, ordered transfers and wide masks; 480 arbiter trace records match the
production Bluespec bandwidth implementation.

The initial validation covered full compute-model execution for `GRID_N=1`;
`GRID_N=2` initially had only an actual Bluespec 88-lane ABI harness check.
Subsequently, the retained Lagos snapshot passed full-computation `GRID_N=2`
validation in all 18 baseline/profile runs across 4x4, 6x6, and 8x8 chiplets:
see the [GRID_N=2 profiling results](lagos-blocking-profile-n2.md).
The generic builder supports local sizes 1–31; the full mesh must fit the
hardware's 64×64 coordinate space. Rectangular geometry is supported by the
runtime; the real workloads above exercise square meshes.

Completion requires all nodes finished/idle and a final quiet suffix with no
outstanding boundary flits. It cannot prove arbitrary hidden internal hardware
buffers are empty. Numeric output and end-token checks provide additional
evidence for this workload. The simulation-only AW_TRACE/AW_END records retain
the normal flow analysis path without counting an end token as another tile.

Larger fabrics subsequently passed using the same cached model: see the
[8×8, 12×12 and 16×16 validation](large-fabric-validation.md).
