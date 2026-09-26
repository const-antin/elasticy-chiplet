# M512 overlap experiment

M512/K128/N256 on the existing spatial4×4, shared-weight-reader GEMM improves
end-to-end performance. The exact previously improved placement was transferred
by group ID, with unchanged group templates and port connectivity. Both M512
runs completed with4,096 writer payloads,one End,and16 verified three-buffer
MMU groups. All six hardware models were cache hits; hardware is unchanged.

| Tiling | Placement | Execution cycles | Compute utilization |
|---|---|---:|---:|
| M1024/K128/N256 | Original | 26,948 | 60.80% |
| M1024/K128/N256 | Improved | 25,103 | 65.27% |
| M512/K128/N256 | Original, identical to original M1024 | 22,665 | 72.29% |
| M512/K128/N256 | Exact improved M1024 mapping | **22,245** | **73.65%** |

The requested placed M512 run uses11.39% fewer cycles than placed M1024
(1.1285× throughput). The placement patch also helps M512 itself:1.85% fewer
cycles than its original placement. Full numeric STeP verification against
Torch passes, max absolute error6.9141387939453125e-6.

## Overlap evidence

With the improved mapping, the first output is written at cycle11,489, after
52.30% of MMU operand payloads have issued. Another125,049 operand payloads
issue afterwards. By the final A operand at20,344,2,670 output tiles have already
been written. Final output is at22,371; completion is22,374.

The exposed suffix after the last A operand shrinks from4,899 cycles for placed
M1024 (25,232−20,333) to**2,030 cycles** for placed M512 (22,374−20,344),
**58.6% shorter**. The multiply finish time changes by only11 cycles. Across all
16 MMUs, the halfway transition has only a three-empty-cycle pause. A common
14,489-cycle steady-state window measures99.9379% operand throughput, with a
99.9172–99.9586% issue proxy interval for shallow pipeline occupancy.

A-buffer output is an issue proxy, not a direct arithmetic completion counter;
there are a few pipeline stages between it and the MMU. The many thousands of
concurrent output/operand events establish sustained overlap despite that offset.
A first-write-to-last-write span is no longer an exposed drain duration because
it now contains concurrent computation and an idle interval between blocks.

## Capacity, traffic, and roofline

Each C block uses512 of the existing1,024 physical-tile PMU capacity; no PMU
capacity was added. Read traffic rises from4MiB to6MiB, while output remains2MiB.
Arithmetic intensity is256FLOP/B. Ideal compute remains16,384 cycles at131,072
FLOP/cycle. The intended global memory lower bound is6,144 cycles, still below
compute. DAM actually has partition-local credit pools; its implemented bound
is4,096 cycles for this placement. This experiment therefore does not validate
one globally shared off-chip bandwidth pool.

These are scalar1 hardware timing simulations with mocked tensor IO. Numerical
correctness is checked separately in STeP; no actual BF16 hardware arithmetic or
frequency-dependent GFLOP/s claim is made.

Evidence: `overlap-comparison.json`, `overlap-m512-placement.json`,
`overlap-m512-placed-timing.json`, `overlap-m512-placed-live.json`,
`overlap-m512-functional.log`, and per-run invocation manifests/results.

Best measured configuration:
`example/out/mmu-three-buffer/overlap-m512-placed/m512_k128_n256/hwsim/graph/PackedConfigs.bsv`.
