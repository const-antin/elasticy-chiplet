# Hierarchical MMU group integration

This branch combines the three-PMU MMU group and compiler packing support with
hybrid transport, eager connection setup, five data VCs, and the shared off-chip
credit pool using DAM protocol 6.

Each MMU group contains independent input and weight PMUs before the MMU, an
Accum stage, and an independent output PMU afterwards. The compiler packs these
stages together. The synthesized PMU boundary reduces elaboration/code-generation
cost while retaining separate state for each PMU instance.

## Integration provenance

- `60859cba`: three-buffer MMU hardware, synthesized PMU hierarchy, compiler
  integration, GEMM-first packing, terminal-boundary repair, and GEMM studies.
- `60978c14` on `feature/fast_flash_decode`: matching eager `HandshakeOutput`,
  five-VC `HybridVCTypes`, and `EagerHandshakeTest` sources.
- DAM/runtime and shared-pool integration from the `df4294ef..88ead75b` delta:
  the chip-wide credit pool and protocol-6 ABI, including its tests.
- The local model-cache identity now also records schema/protocol 6.

These are integrated source changes; the branch does not claim to incorporate
every unrelated change from the source branches.

## Runtime configuration

Explicitly select `"transport_mode": "hybrid"` in the DAM configuration.
The default hybrid capacities are five data VCs (four private, one end-to-end),
two slots per VC, and two control slots. Eager setup requires every configured
output to eventually send End, including outputs carrying no payload.

For the monolithic benchmark, select `designs/monolithic-n4-4x4.json`,
`grid_n=1`, `grid_x=4`, `grid_y=4`, and `chiplet=false`. A non-chiplet design
uses one shared off-chip pool across its DAM partitions, with defaults:

```json
{
  "transport_mode": "hybrid",
  "offchip_read_refill": 2,
  "offchip_write_refill": 1,
  "offchip_refill_period": 1
}
```

These pool values are runtime settings. Actual chiplet designs retain their
separate pools. Protocol 6 distinguishes the combined hybrid descriptor and
off-chip-grant layout from the incompatible older protocol-5 layouts.

## Completed measurements

GEMM1024 cubed, 4 K shards by 4 N shards, shared weight readers, the same improved
placement for all points, and logical K/N tiles 128/256:

| Logical M tile | Execution cycles | End-to-end utilization | Steady operand-issue proxy |
|---|---:|---:|---:|
| 256 | 20,355 | 80.49% | 99.85% |
| 512 | 21,561 | 75.99% | 99.94% |
| 1024 | 24,156 | 67.83% | 99.98% |

Utilization uses 16,384 ideal cycles. The execution interval excludes instruction
loading before cycle 129 and the final quiet verification suffix, but includes
remaining PMU cold initialization, operand startup, scheduling skew, and drain.
Steady state is an operand-emission proxy over the common interval after all
MMUs emit 128 operands and before the earliest MMU's final operand.

These are scalar1 hardware timing-model runs with mocked tensor I/O, not measured
full-precision arithmetic throughput. Each run completed with 4,096 writer
payloads, one End, and stable global completion. All 16 MMU groups passed the
three-buffer membership and wiring check. The six cached models have protocol 6,
hybrid transport, and five depth-two data VCs. Their source and artifact hashes
were reverified before publishing this branch. Raw model caches and full trace
logs remain local generated artifacts.

## Publication checks

- DAM backend and existing study regression tests: 66 passed.
- DAM fabric runtime tests, including the shared pool: 9 passed.
- Eager handshake regression: passed invalid-target, matching-readiness,
  backpressure, End, and transport-guarded reconfiguration checks.
- Three completed GEMM report hashes and all six compiled model/source hashes
  verified against this integration's hardware sources.

The earlier experiment snapshot and its focused PMU/compiler checks are documented
in `../mmu-three-buffer/COMMITTED-SNAPSHOT.md` and the accompanying reports.
