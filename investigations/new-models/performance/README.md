# Model performance investigation

Work starts from published `0d3ce979` after both hardware programs completed.
The active target includes both compute and memory ceilings. The previous >80%
roofline estimate is being tested, not assumed.

## Both sides of the roofline

For the simulated substrate, the optimistic cycle floor is
`max(GEMM_tile_products / 16, read_tiles / 2, write_tiles / 1)`.
This accounts separately for compute and the independent shared read/write
credit pools. One GEMM tile product represents 8,192 scheduled FLOPs;
16 MMUs provide 131,072 scheduled FLOPs/cycle. The scalar1 mock-payload run
measures scheduling and transport, not physical floating-point execution.

| Published baseline | Mamba | DFlash |
| --- | ---: | ---: |
| Execution cycles | 14,061 | 390,310 |
| Production GEMM-only compute floor, cycles | 1,039 | 30,508 |
| Source-read floor, cycles | 7,738.5 | 197,825 |
| Production-write floor, cycles | 48 | 160 |
| Production GEMM peak utilization | 7.39% | 7.82% |
| Source-read bandwidth utilization | 55.04% | 50.68% |
| Attained fraction of this aggregate roof | 55.04% | 50.68% |

Read bandwidth sets the aggregate roof for these workloads. That does not
exclude local compute bottlenecks: idle MMUs elsewhere cannot execute work
assigned to a saturated MMU. The local compute audit below addresses this.
Non-GEMM arithmetic is not included in the GEMM utilization numerator and
must not be represented as a complete count of useful model FLOPs. Candidate
comparisons must report both utilization measures, unchanged substrate caps,
and any change in graph work or memory traffic.

## Controlled memory-cap sensitivity

The unchanged Mamba graph, placement, instructions, runtime binary and cached
hardware completed in **9,408 execution cycles** when the shared read-credit
refill was raised from 2 to 128 tiles/cycle (write refill remains 1). Baseline
was **14,061 cycles**. This is a diagnostic 33.1% cycle reduction, not a speedup
on the original substrate and not a no-interconnect-congestion experiment.
The remaining 9,408 cycles still include physical transport, local throughput,
dependencies, phase scheduling and residual I/O constraints.

`memory-sensitivity.json` retains runtime grant counts and both cycle windows.
`memory-sensitivity-provenance.json` identifies the driver and command. The
probe reused the baseline runtime JSON with only `offchip_read_refill` and
`run_dir` changed, with `DAM_MOCK_TENSOR_READS=1` and
`DAM_MOCK_TENSOR_WRITES=1`. It returned exit code 0 and global completion.

Source-tile roofline fractions use the execution window; the driver's pool
utilization uses all pool cycles, including configuration/quiet overhead.
They are different measurements. Baseline grant totals exceed graph tensor-read
counts by 63 for both models; the origin of the extra grants is not yet
classified (they must not automatically be treated as consumed tensor reads). Neither represents
measured physical DRAM traffic; these are credits in the hardware simulator.

The host's full-port counters were zero, which excludes host boundary queue
backpressure as observed there but does not exclude congestion within the BSV
routers and virtual channels.

See `PLAN.md` for the diagnostic sequence. Static packing/link and dynamic
phase analyses continue. The current hardware-passing Mamba selection uses
Meta separation plus trace-volume placement: 12,975 execution cycles, 7.72%
fewer than baseline, 59.64% of the source-read roof and 8.01% of scheduled
GEMM peak. See `REPRODUCE.md` for its pinned reproduction procedure. DFlash
candidates remain unselected until hardware completion.

## First completed DFlash improvement

The Q4 head-partition candidate completed on the identical cached hardware in
**327,089 execution cycles**, versus 390,310 baseline: **16.20% fewer cycles**
and **1.1933× speedup**. Production traffic and GEMM work are unchanged.
It reaches **60.48% of the source-read roof**, **9.33% of scheduled GEMM peak**,
and **0.0489% of the independent write peak**. Numerical native checks and
strict token checks passed separately; the hardware replay returned exit 0,
global completion and no reported errors. All six cached launchers and their
six companion libraries retained the baseline hashes.

The inferred MLP tail lasts about 146,071 cycles versus its 145,920-cycle
source-read floor. Approximately 61,439 of the 63,221 saved cycles precede
that tail; baseline phase attribution is limited by sampled credit counters.
This supports head parallelism improving the early phases while the late MLP
already saturates the shared read budget. It does not establish that all early
phase delay is interconnect congestion. See `dflash/q4-hardware-outcome.json`
and `timeline/dflash-q4.json` for exact completion and timeline evidence.

The two further candidates remain in hardware simulation; final selection
waits for their results.

## DFlash completion bounds

Progress observed before completion already excludes 80% of the original
work's memory roof on these runs. An optimistic completion floor is
`observed_cycle - upper_bound_on_start + remaining_source_tiles / 2`.
Every cumulative read grant is counted as useful when estimating remaining
tiles, and all future compute, writes, routing and configuration are free.
The observed first RMU output at cycle 663 is a conservative upper bound on
these programs' start. The pinned runtime limits the shared pool to two
read grants per cycle, including its maximum credit balance.

| Candidate | Optimistic completion floor | Maximum fraction of original-work memory roof |
| --- | ---: | ---: |
| Q4 | 326,455 cycles | 60.60% |
| Q4 + shared K4/V4, separate postprocess | 274,742 cycles | 72.00% |
| Above + two attention weight readers | 253,768.5 cycles | 77.95% |

These are bounds recorded while runs were incomplete, **not measured final
runtimes or speedups**. Q4 subsequently completed as reported above. The 80% target is 247,281.25 cycles, using the original 395,650
source tiles. The latter two candidates read 396,315 tiles; the calculation
includes that extra 665-tile cost instead of inflating the original-work
performance score. Their scheduled production GEMM work remains 488,128 tiles.

Aligned windows show 2048 grants over 1024 cycles, fully using the simulated
read budget. Their per-chip patterns match the mapped MLP weight readers;
this phase attribution is inference, not per-reader activity instrumentation.
The completion bound does not depend on that attribution. See
`dflash/audit_live_mlp.py` and `dflash/live-mlp-milestones.json` for pinned inputs,
per-node counters, source log lines and the reproducible calculation.

## Local compute versus aggregate compute

`local_compute_audit.py` joins exact strict-DFSIM MatmulT output-tile counts
through channel IDs and packed node membership to physical MMUs. The totals
match the complete mapped GEMM counts including diagnostics: 16,816 Mamba
and 489,728 DFlash. Each tile product consumes one MMU issue slot. This
counts scheduled work, not numerical floating-point execution in scalar1.

DFlash KV groups 54 and 55, at (1,7) and (5,7), each execute 40,960 tile
GEMMs. That phase therefore has at least 40,960 issue cycles with this mapping,
although its aggregate 16-MMU and source-memory floors are far smaller.
Combining local compute with the per-phase endpoint and shared-memory floors
gives a **269,120-cycle serial-phase lower bound**, versus 390,310 observed.
Its implied maximum source-roof fraction is 73.51%, before pipeline,
dependency and reconfiguration cost. This is conditional on serial phases;
it is not an impossibility proof for programs that overlap or repartition work.
`counterfactual_bounds.py` regenerates the combined bounds in
`counterfactual-bounds.json` from the endpoint and local-compute audit files.
These are lower bounds, not predictions of a measured ideal-network runtime.

The corresponding Mamba floor remains 9,314.5 cycles (83.08% of its source
roof), because its known endpoint and memory floors exceed local GEMM work.
Non-GEMM unit throughput and recurrence dependencies can tighten both bounds.

Thus ideal routes alone do not establish >80% for the existing DFlash mapping.
The opt-in Q/KV head partition experiment addresses exposed parallelism as
well as network load. The first Mamba placement-only swap separately passed
at 13,348 cycles versus 14,061 (5.07% fewer cycles), with equal read/write
grant totals and unchanged memory ceiling. See `packing/` for that A/B.
