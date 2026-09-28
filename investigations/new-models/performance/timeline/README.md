# Completed hardware timeline: Mamba and DFlash

This analysis reads the **successful** cached-hardware runs at
`/tmp/mamba-reconvergence-replay/run` and `/tmp/dflash-boundary-replay/run`.
It uses official driver reports and each worker's cumulative `[OC_CREDIT]`
samples at 1,024-cycle intervals. The last partial window comes from the
driver's final grant totals. Bluesim timestamps on RMU events are divided by
10 to obtain hardware cycles. Reproduce the summaries with
`python3 investigations/new-models/performance/timeline/analyze.py RUN --output OUT`.
The JSON files in this directory retain each sampled window and per-node read
distribution. They do not change or depend on any hardware caches.

Both runs use scalar width 1, 16×16 tiles, 16 MMU groups, and a shared source
read ceiling of **2 tiles/cycle** and write ceiling of **1 tile/cycle**. Native
numerical validation is separate; these hardware runs mock tensor payloads but
use real metadata/control streams. The source-read graph count is 15,477 Mamba
and 395,650 DFlash; hardware reported 63 more read grants than that graph
count for each baseline run. The extra grants are not classified and must not
be assumed to be useful tensor reads. A reported credit *stall* counts denied requests from all requesters;
several may occur in one cycle, so stalls cannot be added to execution time.

## Mamba: 14,061 execution cycles

| Hardware cycle window | Read grants | Rate, tiles/cycle | Denied read requests | RMU data-output events | Interpretation |
|---|---:|---:|---:|---:|---|
| 0–5,120 | 8,826 | 1.72 | 26,129 | 8,935 | Initial projection/weight loading often saturates source pool. |
| 5,120–8,192 | 2,130 | 0.69 | 1,831 | 4,216 | Convolution and delta work advance with reduced loading. |
| 8,192–11,264 | 59 | 0.02 | 8 | 7,374 | External reads nearly stop while PMU output continues. Recurrence/transport/local compute are active. |
| 11,264–14,336 | 4,525 | 1.47 | 11,947 | 5,223 | Output projection again contends for the read pool. |

The source-read floor is 7,738.5 cycles; observed throughput is 55.04% of
that roof. Mamba's mapped 16,624 physical GEMM tiles would require only
1,039 cycles at the aggregate 16-GEMM-tile/cycle ceiling, but that ceiling
corresponds to **7.39% of aggregate GEMM peak** over the measured 14,061
cycles. It is a separate resource utilization measure from the 55.04% read
bandwidth figure and omits non-GEMM arithmetic. The aggregate GEMM ceiling
cannot collapse the sequential state update, PMU replay, elementwise units,
or transport dependencies. The 8,192–11,264 interval is **not idle hardware**:
7,374 RMU output events occur, although an RMU event is not a GEMM execution
counter and does not prove which unit is critical. Neighbor-link pressure
and recurrence loop scheduling remain competing explanations; the placement
swap experiment is the discriminating test.

A placement-only hardware test swapped two recurrence PMU groups while
keeping the program and source limit fixed. It completed in **13,348
cycles**, down 713 cycles (5.07%) from 14,061. Routing therefore contributes
measurably, but this single swap does not explain the full low-read interval.

An independently completed high-read-credit sensitivity run used the *same*
instructions, data and cached node binaries, changing only refill 2→128.
It completed in **9,408 cycles** (33.1% fewer than 14,061), with 15,567
read grants. Its log still has no reads during cycles 5,120–7,168 and about
5,037 RMU output events in that interval. The faster result demonstrates a
large source-credit contribution to the baseline, while the residual local
work confirms the read cap is not the only limit. The high-credit run has a
different memory ceiling; its 9,408 cycles must not be presented as 82% of the
original two-tile/cycle system's *measured* roof utilization. For the original
ceiling, 80% of the optimistic source roof requires ≤9,673 cycles, a 4,388
cycle reduction. Removing only the 3,072-cycle low-read window would still
leave roughly 10,989 cycles (70% of that roof), if all other windows remained
unchanged. That subtraction is an upper-bound thought experiment, not a
predicted placement result.

## DFlash: 390,310 execution cycles

These coarse windows align with the cumulative graph source-read totals for
the seven ordered phases. The phase labels are inferred from cumulative read
counts and are accurate only to roughly one 1,024-cycle sample; independent
streams may overlap at boundaries.

| Window | Approximate phase | Read grants | Rate | Denied reads | Dominant reader nodes |
|---|---|---:|---:|---:|---|
| 0–87,040 | input norm + KV projection | 21,796 | 0.25 | 4,032 | 4 and 13: ~10,245 each |
| 87,040–199,680 | Q projection | 40,990 | 0.36 | 2,166 | node 12: 40,968 |
| 199,680–242,688 | attention + MLP norm | 41,267 | 0.96 | 94 | node 15: 40,938 |
| 242,688–342,016 | MLP gate/up | 194,841 | 1.96 | 581,768 | multiple nodes |
| 342,016–390,656 | MLP down | 96,819 | 1.99 | at least 95,897 | four nodes |

The source-read floor is 197,825 cycles; observed throughput is 50.68% of
that roof. The final two MLP phases issue roughly 291,660 reads in 148,000
cycles, essentially at the shared ceiling. Their numerous denied requests
show active demand already exceeds that ceiling. By contrast, KV/Q/attention
have very few denied requests while the source pool is mostly unused. The
hardware read grant rate is **not** evidence of a slow global memory system
in those early phases: each phase has only one or two dominant source nodes,
and their downstream GEMM/replay or transport path limits requests. A single
reader is itself limited to at most one tile/cycle; Q's observed 0.36 shows
additional pacing beyond that source count. The logs do not isolate whether
that pacing is PMU A replay, MMU ingress, local routing, or another dependency.

DFlash's mapped 489,728 physical GEMM tiles have an aggregate compute lower
bound of 30,608 cycles at 16 tiles/cycle, far below the execution time.
Observed throughput is **7.84% of aggregate GEMM peak** over 390,310 cycles;
the separate shared-source-read utilization is 50.68%. Those fractions use
physical 16×16 GEMM tiles and the two-read-port graph count, respectively,
and should not be conflated with elementwise throughput or DRAM byte traffic.
The current KV projection puts **40,960 output tiles on each of two physical
MMUs**, giving that phase a 40,960-cycle local compute floor even with ideal
reads and routes. A phase-summed conditional floor for the fixed placement is
269,120 cycles, or at most 73.5% of the source roof if the phases remain
serial. Moving work across MMUs or overlapping phases changes that premise.
Elementwise and softmax work has a separate
throughput ceiling, and attention's dependent reductions cannot be priced as
8192-GEMM-FLOP/cycle. The native heuristic (185,658 cycles) and strict DFSIM
(historical 161,152; real-reader 159,870) are below even the 197,825-cycle
two-read-port floor, so they cannot predict physical completion time under
the actual shared read pool.

With the current MLP tail still taking ~148,000 cycles, 80% of the optimistic
source roof requires total time ≤247,281 cycles, leaving about **99,000**
cycles for all earlier work. The observed pre-MLP segment is ~243,000 cycles:
it must shrink by roughly 144,000 cycles. Removing credit-denial latency
alone cannot do that: early-phase read stalls are sparse and final MLP reads
already occupy the full two-tile/cycle pool. The theoretical phase-summed
memory/aggregate-compute floor is 197,825 cycles, but that is an optimistic
bound with perfect lane scheduling and no dependency/transport cost.

## Current model mapping candidates

The four-way Q head grouping now passes full 32-head numerical checks,
strict real-reader dataflow simulation, and complete 4×4 placement. Its
hardware replay is running; no measured speedup is claimed yet. The matching
four-way K and V grouping uses one shared weight reader per projection and
four compute lanes. Separate K and V phases each use all 16 MMUs; a small
postprocessing phase follows. All K, V, and Q heads and the final output pass
independent numerical checks. Strict dataflow simulation and complete 4×4
placement also pass. Its hardware replay is running separately.

For that combined candidate, each K and V MMU has 10,240 GEMM-tile outputs
instead of the baseline 40,960. The attention output-weight path remains a
single **40,960-tile source endpoint**; it now exceeds attention's 20,480-tile
local MMU floor. Counting the per-phase shared source ceiling, single-reader
ceilings, and per-MMU tile output ceilings gives a conditional serial-phase
floor of **230,764 cycles**. The candidate's 396,315 source-read tiles give
an optimistic memory floor of 198,157.5 cycles, 665 reads more than the
original graph. Relative to the new floor, the conditional ceiling is 85.9%
of the roof; the original graph's 80% target is 247,281 cycles, leaving only
16,517 cycles beyond the conditional floor for routing and scheduling. These
are analytical bounds, not hardware measurements, and they omit elementwise
throughput and dependency latency.

An additional opt-in split gives the two attention lanes independent
20,480-tile output-weight readers. Its first native-correct version failed
strict dataflow because it retained one global stop closure on each new
reader. Explicitly clipping only those reader closures made strict dataflow
pass. It also passes full 4×4 placement. The exact strict trace has two
independent 20,480-tile attention weight channels. The revised serial-phase
source/endpoint/MMU floor is **210,284 cycles**, leaving 36,997 cycles below
the original graph's 80% cycle target. The small MLP norm phase has one
160-tile reader, so its floor is 160 rather than the shared-pool value 80.
See [the bound evidence](dflash-qkv-ow2-bound.json) for all nine phases and
the source/config hashes. [The boundary audit](dflash-qkv-ow2-boundaries.json)
maps all 24 emitted phase barriers to strict trace volumes: at most 320 tiles
and one End marker each, within the 1,024-tile PMU limit. Hardware timing is
pending; the original one-reader
program remains the default.
