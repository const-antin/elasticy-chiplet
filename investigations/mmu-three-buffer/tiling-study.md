# Traffic-minimum tiling before placement changes

Selected logical tile **M=1024, K=128, N=256** for1024³ GEMM with the existing4x4 Linear_Spatial shared-weight-reader graph, spatial activation readers, current PMU capacities and unchanged hardware/PnR flow. No placement changes or hardware builds were made during this study.

## Why this minimizes off-chip traffic

For local N shard256 and total M1024, frontend tensor reads are:

- A: `2*M*K_total*(256/Ntile)` bytes; horizontal broadcast supplies the other three MMU columns.
- W: `2*K_total*N_total*(1024/Mtile)` bytes; each shared weight reader sends its K shards to the four MMU rows.
- C write: `2*M*N_total` bytes.

Ktile cancels from these totals. Mtile1024 and Ntile256 make both repetition factors one, attaining the compulsory minimum: **A2MiB + W2MiB read + C2MiB write**. Every input element must be read and every result written, so no smaller traffic is possible for this graph/dataflow without already-resident data. Ktile128 is as traffic-optimal as256 while avoiding the nonaccumulating full-capacity speculative-allocation corner below. Compared with32/32/32's80MiB reads, reads fall20-fold. This is a byte-count result, not a measured speedup.

Generated IO configs independently confirm8192 input physical tiles (4096A+4096W) and4096 output tiles at512BF16-equivalent bytes each. Useful work is2,147,483,648FLOPs; OI=341.333FLOPs/B. Intended separate shared pools give max(4MiB/1024,2MiB/512)=4096 memory cycles, below the16384-cycle compute ceiling. These are theoretical lower bounds. Actual DAM has partition-local pools as documented separately; none of these values predicts measured execution cycles or establishes utilization.

## Capacity proof for the actual generated configs

Each embedded PMU has128sets x8frames=1024 physical tiles. Metadata occupies separate storage; there is no permanent data-set reservation. All16 emitted groups have the same three buffer configs:

| Buffer | Actual config | Residency argument |
| --- | --- | --- |
| A | rank1, size_hint8, storage_limit5, repeat16, no accumulation | `useSmallPool` selects fixed local pool; `smallPoolSlots=max(5,6+ceil(8/8))=7` sets,56frames. Each physical A row-chunk is8tiles; replay stays within this pool and backpressures input rather than allocating another chunk. |
| W | rank2, size_hint128, storage_limit5, repeat64, no accumulation | Two logical K chunks per MMU,128tiles each; total ever stored256tiles/32sets. Replay rereads those values without duplicating storage. Even an unused prefetched page has ample headroom. |
| C | rank2, size_hint1024, storage_limit10, accum_rankValid4, repeat0 | First logical K partial fills1024tiles/128sets; second partial performs in-place RMW over the same footprint, then drains. `allocationCanProgress` in BSV_PMU permits this accumulating case only while local freelist is nonempty, so full capacity does not speculatively reserve off-chip storage. RMW/drain do not require a new page; rg_accum_sets has128entries and count/position represent128sets/1024tiles. End token uses no extra frame or full scratch copy. |

Relevant source: `ReconfigurableMemoryUnit.bsv:21-60` smallPoolSlots/useSmallPool; `BSV_PMU.bsv:3711` allocationCanProgress and existing accumulation set-address machinery; `Parameters.bsv:1-3` tile/sets/frames; `downtiler.rs:1506` rank-specific size_hint calculation. The hardware agent independently reviewed the exact C Valid4 config and confirmed the full-footprint RMW/drain bounds. storage_limit counts outstanding references, not a multiplier that blindly reserves that many complete matrices; interpreting10x1024 as simultaneously mandatory storage would be incorrect.

M1024/K256/N256 also achieves minimum bytes and compiles/numerically passes, but A row chunks are16tiles, outside the fixed small-pool path. Its lifetime input footprint can reach the full1024frames; the ordinary allocator can speculatively reserve an off-chip page before End and trigger the group's no-spill assertion. Therefore it was not selected for unchanged-flow hardware execution. M512/K256/N256 was also checked: it reads6MiB and writes2MiB, so it is a fallback with more traffic rather than the minimum.

## Completed frontend evidence

All three candidates independently compiled using the existing run_flow -c and existing release PnR. `verify_groups.py` passed all16 distinct MMU placements, each with two real operand buffers, MMU, Accum and real output buffer; all required internal lane connections matched. Full1024³ numerical STeP checks against Torch passed:

| Logical tile M/K/N | Reads | Writes | Maximum absolute numerical error |
| --- | --- | --- | --- |
| 1024/128/256 (selected) |4MiB|2MiB|6.9141387939453125e-6|
| 1024/256/256 |4MiB|2MiB|6.67572021484375e-6|
| 512/256/256 |6MiB|2MiB|6.67572021484375e-6|

Artifacts are under `example/out/mmu-three-buffer/tiling-study/mM_kK_nN/`, including step protobuf, hwsim PackedConfigs, functional outputs and tiling-analysis.json. Task-local `tiling_study.py --tiles 1024 128 256 --functional` reproduces config/count extraction and the numerical check after compilation. It does not build or run hardware. The functional simulator printed303208cycles for the selected candidate under its own compute/bandwidth model; this is **not** DAM hardware performance and must not be used as the hardware result.

Root has launched the selected candidate through the unchanged hardware flow in a separate result directory. Hardware completion, final output counts and absence of spill assertions remain runtime gates. Placement optimization follows that result, per user sequencing.
