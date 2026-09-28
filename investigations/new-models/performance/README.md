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

See `PLAN.md` for the diagnostic sequence and `REPRODUCE.md` for the
pinned reproduction procedure.

## Completed Mamba improvements

The fastest passing program uses two early replay shards and executes in
**12,773 cycles**, versus 14,061 baseline: **9.16% fewer cycles / 1.1008×
speedup**. It is 202 cycles (1.56%) faster than the previous 12,975-cycle
Meta-separated placement. Production work is unchanged: 15,477 source reads,
48 writes and 16,624 GEMM tile products. It reaches **60.58% of source-read
bandwidth**, **8.13% of scheduled GEMM peak**, and **0.3758% of useful-write
bandwidth**.

Native numerical checks, strict real-reader token checks, all six phase
capacity/placement checks, and the hardware completion gate passed. The
hardware report records start 398, global completion 13,171, and 12,773 execution
cycles. All twelve launcher/library hashes match the original Mamba cache
identities in `../reports/phase-boundary-volume-audit.json`; the driver is also
unchanged. DFlash uses its own pinned baseline cache identities.

The new graph exposes replay parallelism before the global retile. Packing
keeps legal PMU-only work in spare MMU slots, accounts for incoming and outgoing
boundary buffers, and repairs the saved incumbent using ordinary template,
port and convexity checks. Final recurrence capacity is exactly 36 PMUs and
16 MMUs including carried state. These opt-in changes preserve the default
compiler path. See `mamba/early-replay-shards.md` and `mamba/early2-packing/`.

The earlier same-graph placement experiments remain useful controlled evidence:
trace-volume placement and separating heavy Meta lanes improved timing, while
adding carried traffic to the objective made it worse. Static maximum link
load alone did not predict the fastest program. The original graph's ideal-transport floor is 9,314.5 cycles. The new
candidate's separately audited floor is **8,546.5 cycles**, with the recurrence
endpoint floor halved from 1,536 to 768 cycles. Actual whole-program timing
improved only 202 cycles over the previous best: reducing this service floor
did not remove all recurrence, operator, synchronization or routing costs.
Neither floor predicts an actual ideal-network runtime or establishes that
80% is attainable. See `mamba/early2-bounds.json`; its service assumptions omit
latency and non-GEMM issue details.

## Completed DFlash improvements

All three candidates passed on the identical cached hardware. Each returned
exit 0, global completion and no reported errors; all six launchers and six
companion libraries retained their baseline hashes. Native numerical checks
and strict token checks passed separately.

| Program | Execution cycles | Fewer cycles vs baseline | Speedup | Read bandwidth | Scheduled GEMM peak |
| --- | ---: | ---: | ---: | ---: | ---: |
| Baseline | 390,310 | — | 1.000× | 50.68% | 7.82% |
| Q4 | 327,089 | 16.20% | 1.193× | 60.48% | 9.33% |
| Q4 + shared K4/V4 + separate postprocess | 275,567 | 29.40% | 1.416× | 71.91% | 11.07% |
| Above + two attention weight readers | **254,620** | **34.76%** | **1.533×** | **77.82%** | **11.98%** |

The final two programs read 396,315 production source tiles, 665 more than
baseline; their GEMM work remains 488,128 tile products and production writes
remain 160. Using the original traffic denominator, the fastest version attains
**77.69% of the original-work memory roof**. Its independent useful-write
utilization is **0.06284%**. Extra reads are included in resource utilization
but do not inflate the original-work performance score.

For Q4, the inferred MLP tail lasts about 146,071 cycles versus its
145,920-cycle source-read floor. Approximately 61,439 of its 63,221 saved cycles
precede that tail; baseline phase attribution is limited by sampled credit
counters. Head parallelism improves early phases while late MLP already
saturates the shared read budget. This does not establish that all early phase
delay is interconnect congestion. Exact outcomes and sampled timelines are in
`dflash/*-hardware-outcome.json` and `timeline/dflash-*.json`.

The winner is still 7,338.75 cycles above the original-work 80% target of
247,281.25 cycles. Its ideal-transport serial-phase floor is 210,284 cycles,
versus a fixed-route service floor of 211,084. Both omit dynamic dependencies,
operator latency, arbitration and control overhead. The 44,336-cycle gap from
observed runtime to the ideal floor cannot be attributed entirely to routing,
and the 800-cycle difference between the two floors is not an upper bound on
network delay. See `packing/dflash-ow2-routes.md`. We have a measured substantial
improvement, not a proof that this mapping can attain 80%.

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
runtimes or speedups**. All candidates subsequently completed as reported above. The 80% target is 247,281.25 cycles, using the original 395,650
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
