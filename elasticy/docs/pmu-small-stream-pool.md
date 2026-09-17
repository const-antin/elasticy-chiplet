# PMU pool for short, statically sized streams

The PMU can reserve and reuse local sets for chunks whose exact physical length
is known at configuration time. This avoids allocating, linking, and freeing a
set for every short chunk. It addresses the short-stream allocation overhead
discussed in issues 33 and 51, using the size metadata proposed in PR 55.

`BufferizeConfig.size_hint` counts physical input tiles per chunk. Zero means
unknown. The compiler emits a hint only when it can determine the count without
overflow; dynamic extents and unsupported ranks keep the general path. A hint
is an exact contract: the hardware checks incoming chunk boundaries against it.
Existing handwritten configurations use zero unless their fixture supplies an
exact length.

The field changes the packed configuration layout, so instruction hex must be
re-encoded for this hardware version. The validation runners encode each
baseline and candidate against its corresponding configuration type.

## Selection and capacity

The configuration selects the pool for lengths 2 through `FRAMES_PER_SET`
(currently 8) with internal token loops, for ordinary buffering and scalar
accumulation (`rank=1`, `accum_rank=2`). Repeats are supported. External token
loops retain the general path. Retile/parallel mode,
passthrough, release-on-End ranks, other accumulation shapes, and unknown or
larger lengths retain the general implementation.

Ordinary streams reserve at least `6 + ceil(FRAMES_PER_SET / N)` sets:
10 for N=2, 9 for N=3, 8 for N=4–7, and 7 for N=8. Internally looped
scalar reductions reserve at least four. Larger requested `storage_limit`
values are preserved; limits exceeding the local set count use the general path.

The ordinary minimum includes room for queued data, outstanding reads, and
retirement. The wrapper refunds a storage credit when a reference is accepted,
before the physical read retires. Consequently, four reserved sets can sustain
a short isolated loop but hold less in-flight work than the general path when
output stalls. A matched flash-decode experiment exposed a 1.8% slowdown with
the smaller reservation; adding capacity removed it. The final model completed
that flash case in 365,793 cycles versus 365,829 for the matched control.
The capacity regression
compares both paths under fully blocked output and after partial drains.

For N=2 and eight frames per set, ten reserved sets provide space for ten
two-tile chunks: twenty payload tiles occupy eighty tiles of physical capacity.
Repeats reuse those tiles rather than storing more copies. Scalar reduction
uses one result tile per reserved set. This deliberately trades space for
latency tolerance; a configured limit of two does not mean that the optimized
path uses only two physical sets.

The pool checks both local physical-set and virtual-pointer availability before
reserving anything. Insufficient capacity falls back to the general path.
Reservation stalls stores briefly during configuration. This startup cost is
visible in finite-stream measurements, particularly when requesting many sets.

Extending the pool from length 2 through one set uses the same allocation and
retirement mechanism, with a different terminal frame index. It also improves
lengths 4 and 8 at small configured limits. Extending beyond one set would need
another linking mechanism and is not part of this change.

The gains above include a wrapper scheduling fix for the internal token loop.
A separate experiment on the new hardware with the pool disabled reaches
1.000 store/read throughput for unrepeated N=8 at both requested limits.
The corresponding focused N=8 repeat-four case reaches only .915 read
throughput without the pool, versus 1.000 with it. Thus full-set ordinary
streams do not inherently require specialization; full-set repeats still
benefit. Disabling only the unrepeated N=8 pools in the earlier pool-only candidate's
scale-two naive flash case produced exactly the same 89,433-cycle result. That narrower selection
rule was tested as a configuration experiment, not adopted in the hardware.

## Lifetime and retained behavior

Each reserved set keeps its physical mapping until the stream has drained.
Stores consume a free pool entry and emit the token after its last input tile.
Ordinary reads derive the next frame directly from the configured length.
Repeated reads retain the per-iteration stop metadata, and only the final read
retirement returns the entry to the free pool.

Scalar accumulation sums the input chunk in a register and writes its one-tile
result at the final input. For unrepeated lengths 2 and 3, a bounded two-cycle
lookahead wait permits consecutive reads to chain. Ordinary chunks wait only
at their terminal frame and bypass this wait when a fresh reference or the
input End is already arriving. This preserves one-tile-per-cycle output
through the final tile. The bound matters: a feedback producer must be able
to observe the current result before supplying another chunk.

End handling waits for queued reads and retirements before releasing all pool
mappings. Reconfiguration cannot overwrite an active reservation. Empty
streams, backpressure, gaps, repeated configurations, and switching between
general and optimized configurations are covered by the focused tests.
An empty general-path stream now emits End directly when no tile was stored;
previously this completion shortcut was restricted to the pool. Disabled-hint
empty tests cover ordinary and scalar accumulation with internal/external loops.

Unreserved local capacity remains available to neighboring PMUs. Pool stores do
not consume the generic spare set, and the allocator may replenish that spare
while the pool is active. Reservation itself excludes competing allocations.
The neighbor regression lends five sets, services their reads with local
output blocked, and checks that hosted pages survive pool release and
reconfiguration.

## Reproducing focused validation

From the repository root:

```sh
python3 elasticy/test/run_pmu_small_chunks.py --output /tmp/pmu-small-chunks
python3 elasticy/test/run_pmu_small_accum.py --output /tmp/pmu-small-accum
python3 elasticy/test/run_pmu_small_capacity.py --output /tmp/pmu-small-capacity
python3 elasticy/test/run_pmu_accum_retention.py --output /tmp/pmu-accum-retention
make -C elasticy TOPFILE=test/PMUSmallPoolSharingTest.bsv \
  TOPMODULE=mkPMUSmallPoolSharingTest NPROC=4 \
  'BSC_DEFS=-D SIM_SCALAR_BITS=4' lightning
```

The `lightning` target builds and runs the sharing fixture.

The first driver checks 100 cases, including repeats up to 255. The second checks
94 scalar-accumulation cases with distinct input payloads and exact sums. Each
case spans three configurations. The capacity driver compares 49 pairs of
general and optimized runs and checks all output after the stall is released.
The retention driver compares another 69 pairs: external references held until
all results are stored, repeated reads, and internal accumulation under full
or partial output stalls. It requires at least the general path's accepted-input
capacity and validates every result across three configurations.
The drivers check explicit PASS/FAIL output
because Bluesim's exit status alone does not reliably expose a hardware fatal.
They and the benchmark CLI use inclusive throughput,
`count / (last_cycle - first_cycle + 1)`. The CLI previously omitted the `+1`,
which could report more than one transfer per cycle. The qualification
comparisons have used inclusive windows throughout.

Repeat read throughput can reach one tile per cycle while input throughput is
limited by the repeat factor. Likewise, an unrepeated scalar reduction of N
inputs produces one output per N inputs; its raw output rate is not expected
to be one. The accumulation driver tests the input rate for eligible,
continuously supplied, unstalled cases.

The full sweep excludes N=1 performance points. Its payload and boundary
oracles check output order, physical/logical stops, and exactly one terminal
End. New large retile fixtures use more row groups so the group that must be
stored before the first read fits accessible storage; geometries through
N=256 remain unchanged. This does not remove spilling or small-stream retile
overhead, and this optimization does not promise .9 throughput for those modes.

## Measured short-stream behavior

The matched full-fabric ordinary-stream points use an internal count-one token
loop and 32 chunks. Rates below include every cycle from the first to the last
transfer on each measured port:

| Length | Requested limit | Store before | Store after | Read before | Read after |
| --- | --- | --- | --- | --- | --- |
| 2 | 2 | .667 | 1.000 | .621 | 1.000 |
| 4 | 2 | .826 | 1.000 | .780 | 1.000 |
| 8 | 2 | .921 | 1.000 | .880 | 1.000 |
| 2 | 20 | .667 | .901 | .621 | 1.000 |
| 4 | 20 | .826 | .948 | .780 | 1.000 |
| 8 | 20 | .921 | .973 | .880 | 1.000 |

With four reads per stored chunk, read throughput for lengths 2, 4, and 8
improves from .731, .843, and .915 respectively to 1.000 at both requested
limits. Input throughput is constrained by the repeat factor.

The limit-20 input measurements expose cold reservation latency; they are not
steady-state limits. Internally looped scalar accumulation also reaches 1.000
input tiles/cycle for lengths 2, 4, and 8 at requested limit 2. The external
scalar path retains general allocation. A prototype reached .901 input
tiles/cycle versus .516 for N=2, but its fixed pool deadlocked when a consumer
retained all references until sixteen results had been stored. Accumulation
storage credits do not bound those outstanding results. Restricting selection
to internal loops preserves deferred reads without promising that external
accumulation reaches .9.

The resident N=32 shuffle throughput cases are unchanged. For fanout 1, 2,
and 4, first-round inclusive copy rates over the input window are .934, .921,
and .941; output rates are 1.000, .985, and .977. Copy rates account for fanout,
so they should not be interpreted as independent input tiles per cycle.

Large ordinary and repeated streams also retain storage-capacity limits. For
example, the N=1024 ordinary point measures about .491 store/.403 read at both
requested limits, unchanged from the matched baseline. Repeated streams at
N=256 and above similarly lose throughput as more data must remain live and
storage spills. Passing the whole sweep means correctness and matched
performance qualification, not that every capacity-limited point reaches .9.

Grouped accumulation retains its general read-modify-write path. Retile also
retains the general implementation: section transitions wait for retirement
before issuing the next section, and large groups may spill. Removing those
limits would require separate work on accumulation and parallel-read issuance;
the small-stream pool does not eliminate them.

All 112 full-fabric PMU points and 46 shuffle cases passed. 46/46 shuffle
transfer windows match the baseline exactly. The largest PMU port-rate
reduction is 0.025903%; all per-point comparisons are retained.

All 18 flash-decode cases and their 18 matched controls passed, with identical
boundary-transfer counts. This is not a strict zero-regression result: the
largest cycle increase is 0.817843% in `s4_naive`
(171,182 before, 172,582 after). The
configuration uses identical placements and protobufs for the baseline and
candidate, with the new hint field omitted only for the older configuration ABI.
Increasing the reservation by four or eight additional sets did not remove
the naive-case slowdown. Isolating the pool configurations identified N=2;
the bounded terminal wait reduced the slowdown while the End bypass restored
the finite-stream peak read rate. These application results do not establish
that faster isolated PMU ports improve every feedback graph.

The compact [qualification archive](../test/results/issue51/README.md) contains
per-point before/after measurements, focused checks, diagnostic experiments,
and model/source hashes. Raw captures and immutable snapshots remain under
`build/gh51-n2-pool`.

The DAM sweep uses four-bit lanes and flash uses mock tensor memory: it checks
hardware progress, stop consistency, completion, and cycle counts, not
floating-point attention accuracy. Nonzero focused tests provide the payload
arithmetic and ordering checks. RTL timing and area have not been measured.
