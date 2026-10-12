# Regular PMU prefetch: Bluesim proof

Run from the `elasticy-chiplet` worktree:

```sh
python3 scripts/run_pmu_double_buffer.py --bsc /path/to/bsc
```

This builds **Bluesim** (`bsc -sim`), with `CHIPLET_SYSTEM` and two production `mkSynthBSV_PMU` instances backed by
**regular `BSV_PMU` linked storage**. Neither `USE_CACHE_MEMORY` nor a cache/L2
stub is enabled. It does not use dfsim, the Rust
behavioral model, or Icarus. BSC/bluetcl must be available; matplotlib is needed
for the timeline, or pass `--no-plots`. `--skip-build` reruns the existing
executable. Logs, `report.json`, and `timeline.png` go under
`examples/chiplet_overlap/out/double_buffer_regular/`.

## Removing the K3-to-K4 memory gap

The default runner includes a `deep` case (`+deep` on the Bluesim binary):
**four staging vectors in A, two compute vectors in B**. This is a capacity
increase in A's allowed allocation within its existing 128-page SRAM, not an
independently reconfigurable context or an enlarged channel-message FIFO. Both the PMU's storage limit and the fixture's reservation
limit become four; each descriptor remains 96 bits.

This run accepts all 640 tiles at exactly **one tile every 48 cycles** after
the first accepted tile. A hardware assertion checks every beat's cadence;
the Python checker independently checks the durations of all ten fills and
the gaps between them. There are **zero extra memory-idle cycles**, compared
with **9,890** in the two-slot-A control. The K3/K4, K5/K6 and K7/K8 gaps disappear.
All ten results, eight retained references, five B configurations and ordered
Ends still pass. A uses at most 34 physical on-chip pages, B 13; neither spills.

Completion stays at **53,342 cycles** with zero deadline misses and a mean
5,000-cycle output interval. The late activation schedule still determines
when compute can finish. This change removes memory backpressure during the
finite ten-kernel burst; it does not promise continuous full-rate memory reads
forever. Fetching a vector takes 3,072 cycles at the configured cadence while
consumption averages one per 5,000 cycles, so an unbounded sequence eventually
fills any finite staging capacity.

The generated timeline compares four-slot A against the original two-slot A.
The original two-plus-two proof and its controls remain in the report below.

## What the two-plus-two test proves

PMU A stages weight vectors and configures **once**. PMU B holds compute's
working sets, closes its streams, drains, and configures **five times**, once
per pair of kernels. Both PMUs use `storage_limit=2`. The fixture also holds
A's slot until the last copy beat reaches B, and B's slot until both compute
consumers finish. No live slot is overwritten or counted as free merely because
its reference was accepted. The 64-entry compact token queue does not enlarge
these data capacities.

Ten kernels each have 64 distinct weight values. Two MAC consumers take the
even/odd partitions, 32 products each. Activations become available at
`4096 + kernel*5000 + 2000 + (kernel%3)*64 + 254` cycles, independently of
compute progress. Memory supplies one tile every 48 cycles; copying A to B
accepts one every 32 cycles; each fast MAC issues every 64 cycles. The slow
control doubles the MAC interval to 128 cycles. Each consumer has only a
two-entry input FIFO, so there is no hidden whole-vector buffer outside B.

The overlap run checks:

- All 640 stored, copied and replayed tile payloads and stop markers, all 20
  partial sums, and all 10 final results. A Python reference independently
  checks each partial and complete dot product.
- One A configuration and five B configurations. B changes its eviction
  priority on each configuration and reuses its allocation address space.
- Every B reconfiguration follows both consumers' retirement, token/data End
  reception, returned End acceptance, and empty consumer/reference queues.
  The actual `configure` method must accept and `configuration_applied` must
  complete before the next transfer is issued.
- Eight A references were captured **before** B reconfiguration and used
  **after** it. All eight subsequently copy and replay the correct distinct
  weights, detecting lost references or stale B data after address reuse.
- Concurrent memory fill, A-to-B copy, and compute: **4,598 cycles**. This is
  a count of overlapping active phases, independently reconstructed from the
  trace. It is not a claim that all three transfer on every such cycle.
  Within those intervals the test records **94 memory stores, 146 copy
  beats and 145 MAC operations**, proving useful progress in every stage.
- Physical-storage traces show zero off-chip pages in all five cases. The
  overlap run peaks at 18 on-chip pages in A and 13 in B (eight tiles per page);
  these counts include speculative allocation, not just complete vectors.
- Capacity/order invariants on every cycle and complete End retirement at
  termination. Compilation rejects never-firing rules, and the runner rejects
  failure text or missing completion even when Bluesim returns exit status 0.

## Measured controls

| Mode | Completion cycles | Three-way overlap cycles | A references surviving B config | Missed deadlines |
| --- | ---: | ---: | ---: | ---: |
| Four-slot A, fast compute | 53,342 | 3,251 | 8 | 0 |
| Double-double, fast compute | 53,342 | 4,598 | 8 | 0 |
| Serialized | 76,761 | 0 | 0 | 10 |
| Double-double, slow compute | 56,290 | 8,098 | 8 | 10 |
| Forced initial stall | 53,342 | 5,955 | 5 | 7 |

The serialized control uses identical PMUs, data, transfer rates and fast MACs,
but fetches one kernel only after its activation arrives and its predecessor
finishes. The fast overlapped run is **1.44× faster** and maintains a mean
5,000-cycle output interval. More overlap cycles in the slow run do not imply
better performance: slower compute keeps the phases active longer.

The forced-stall case withholds B replay until cycle 20,000. At cycle 16,000,
**A holds two vectors and B holds two**: 256 input tiles accepted, 128 copied,
zero kernels completed. The capacity checks prevent further input progress
until a slot is freed. It later catches up to the fast run's final completion,
but the seven deadlines already missed remain missed.

## Independent configuration boundary

The fixture supplies an explicit controller for this sequence:

1. Copy two vectors from A to B; A continues filling its free staging slots.
2. Close B's input stream and return its ordered token End after its references.
3. Retire B's output End and both compute consumers; leave a 128-cycle gap.
4. Configure B, await configuration application, then consume A's retained
   references into the new B configuration.

This establishes the memory/lifetime mechanism. It does **not** implement the
production group scheduler or compiler's cross-kernel connection/End protocol.
The two PMUs are independently controlled synthesis boundaries; they are not
inserted into one common group configuration transaction. Within each pair of
kernels, B uses one compatible configuration. Its two slots are not independent
configuration contexts.

The PMUs, linked storage, page allocation and replay engines are production BSV.
The memory input, copy link, activation arrival, epoch-close controller, and
integer MACs are testbench models. This is not a full NoC, shared-HBM contention
study, physical timing result, or mapped PCU benchmark. Retaining A allocations
across B reconfiguration is demonstrated; hard SRAM residency under arbitrary
eviction pressure is not guaranteed by this test.

## Compact descriptors in both simulators

The runner also executes `PMUTokenDescriptorTest` in Bluesim: all 128 shuffle
buckets, references, End, metadata and malformed-mask rejection. The descriptor
remains 96 bits. Its encoder uses bit encoding plus a full-width equality check,
avoiding the wide constant switch that BSC 2026.07.1 emitted as invalid C++.

The separate `run_pmu_token_lookahead.py` runner also selects regular `BSV_PMU`;
all 11 RTL cases pass, including saturation, storage limits, End ordering,
reconfiguration and repeated/backpressured retirement.
Earlier cache-backed logs under `out/double_buffer/` and
`out/compact_tokens_bluesim_fix/` are historical results, not these measurements.

## Regular PMU source and integration

The regular PMU and its physical/virtual free lists are ported from
[`isca/reproduce-all-models` at `84d3f93da6f6619360609f227027a322f149743e`](https://github.com/const-antin/elasticy-integrated/commit/84d3f93da6f6619360609f227027a322f149743e).
The chiplet branch retains its compact accumulator acknowledgement network,
one-entry pipelined remote accumulator ingress and violation-only ownership
assertion, matching its current fabric interface. The compact token-output
queue remains outside the memory backend in `SynthBSV_PMU`.

Speculative `prefetch_next_set` now observes `!w_reconfiguring`, as demand
allocation already does. This resolves the allocation/configuration scheduling
cycle while preventing old-configuration speculative allocation during a
configuration change. The test waits for real configuration application each
time; no configuration completion is mocked.

The copy-pipeline End check counts beats retired from A separately from beats
accepted by B: A may emit End while its last two data beats are still in the
bounded copy FIFO. Final completion still requires all 640 beats at both PMUs,
all consumer results, empty copy storage, and both streams' End retirement.

Regular PMU free lists recycle physical pages and virtual pointers. The
cache-specific monotonic-address-allocation limitation previously discussed
does not describe this backend. Keeping A configured preserves its live
allocations across B's configuration changes; permanent SRAM residency under
competing eviction requests still requires an explicit residency policy.


## Persistent PMUs and independent request streams

Run the new comparison with:

```sh
python3 scripts/run_pmu_rolling.py --bsc /path/to/bsc
```

Outputs are under `out/rolling_regular/`: `report.json`, `timeline.png`, compiler
logs and a separate log for each control. This uses the same regular `BSV_PMU`
implementation, not a cache backend. `--skip-build` is valid only when source
and compiler flags match; `--no-plots` avoids the matplotlib dependency.

In rolling mode **A and B each configure exactly once**. B closes only after the
last job. A copied vector's slot in B stays reserved until both MAC consumers
finish, then the next vector can immediately use that slot while the other slot
remains live. A allows four vectors and B two; the copy FIFO and each consumer
FIFO still hold only two beats. A's tokens remain compact descriptors.

Jobs use distinct weights and activations, so every copy, replay, partial sum and
final sum can be checked for stale data. With two request streams, round-robin
job `j` means request `j % 2`, kernel `j // 2`. There are 20 jobs (ten per stream),
1,280 checked tiles through each PMU, 40 partial sums and 20 final results.
The four-stream controls distribute the same 20 jobs as five per stream.
Each PMU processes more tiles than its 1,024-tile physical capacity, with zero
off-chip spill and bounded live allocations: pages are actually recycled.

### Fixed-bandwidth controls

Each request stream normally offers one job per 5,000 cycles; streams are
staggered evenly. Full activation availability is modeled as
`4096 + round*period + stream*(period/streams) + 2000 + (round%3)*64 + 254`.
Arrival timing is independent of completion. The fixture uses the known
round-robin order, not a general out-of-order ready-job scheduler. All jobs use
a compatible PMU layout; independent compute reconfiguration is not implemented.

| Case | Jobs | Memory cycles/tile | Cycles/output (steady window) | MAC issue-slot utilization | Deadline misses | Total cycles |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Persistent, one stream | 10 | 48 | 5,000 | 41.0% | 0 | 53,342 |
| Pair-wise B reconfiguration, two streams | 20 | 48 | 3,096.5 | 66.1% | 18 | 67,006 |
| Persistent, two streams | 20 | 48 | 3,072 | 66.7% | 18 | 66,565 |
| Persistent, four streams | 20 | 48 | 3,072 | 66.7% | 19 | 66,565 |
| Persistent, two streams, faster memory | 20 | 32 | 2,500 | 81.9% | 0 | 55,842 |
| Persistent, four streams, faster memory | 20 | 32 | 2,048 | 100% | 19 | 47,254 |
| Persistent, four rate-matched streams, faster memory | 20 | 32 | 2,048 | 100% | 0 | 47,382 |

Removing the pair barrier gives nine verified cross-pair slot reuses (copying an
even-numbered future job before the preceding odd job finishes), versus none
in the pair-wise control. It reduces the worst steady extra MAC boundary gap
from 2,097 to 1,024 cycles. The total-runtime improvement is only 441 cycles:
at this memory rate, fetching 64 tiles takes 3,072 cycles while each consumer
needs 32 issue slots of 64 cycles, or 2,048 cycles. Memory limits utilization to
2/3. Adding more ready requests alone cannot exceed that rate.

The faster-memory control changes the source spacing from 48 to 32 cycles per
tile, explicitly adding 50% bandwidth. Copy spacing stays 32 and MAC spacing
stays 64. Two streams at the original arrival rate then meet deadlines at 81.9%
utilization. Four such streams overload even this faster pipeline; their 100%
utilization comes with 19 missed deadlines and a nine-job activated backlog.
Those misses are expected overload outcomes, not suppressed test failures.

### Rate-matched continuous issue

The final control (`sustainable_four`) offers each of four streams one job per
**8,192 cycles**, giving one aggregate job per **2,048 cycles**. It also waits a
**one-time 128-cycle startup margin** before the first replay to cover the modeled
0/64/128-cycle activation jitter. This margin is not added between kernels or
at completion. It uses the faster 32-cycle/tile memory source.

Both consumers then have **zero extra MAC issue gaps** in the steady window,
all deadlines pass, and at most two activated jobs await completion. A and B
peak at 15 physical pages each; no off-chip pages are used. This is a paced
input workload with enough startup slack, not an implementation of production
admission control or a claim that arbitrary offered loads meet deadlines.

Utilization here is the fraction of the **configured** MAC issue capacity used
(one operation per 64 cycles per consumer), not a physical one-MAC-per-cycle
unit's utilization. The checker verifies every job's 32 operations span exactly
`31*64+1` cycles and checks gaps between jobs against the same 64-cycle cadence.
The steady comparison covers output-start intervals from job 4 to job 16 for
20-job runs, excluding startup/drain and covering complete request periods.
For the ten-job single-stream control it uses jobs 1 through 7. The plot's bars
show first-to-last operation phases and therefore include ordinary issue pacing.

### Validation and scope

All seven new controls and the five original double-buffer controls pass in
Bluesim, along with compact-descriptor round trips. Every cycle checks A/B live
capacity and transfer ordering. Final completion requires all payload counts,
references, consumer results, empty copy/consumer queues, and ordered input,
token and data Ends. The runner independently checks arithmetic, activation
readiness, configuration counts, stream retirement, slot reuse, overlap counts,
deadlines and physical-storage traces. Never-firing rules and failure text are
rejected.

The PMUs and allocation/replay mechanisms are production BSV. The rolling
controller, memory/copy timing, modeled activation availability and integer MACs
are testbench components. These are finite 20-job measurements with a matched
steady-state rate, not indefinite stress qualification, a mapped PCU benchmark,
a physical HBM throughput result, or a compiler-generated multi-request schedule.
