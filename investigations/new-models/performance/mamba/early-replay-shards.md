# Early row shards before recurrence replay (opt-in experiment)

The selected 12,975-cycle model remains the default. This experiment partitions
both recurrence inputs into two contiguous 768-row shards before scalar-column
streamification. Each shard produces 768 physical tiles and then feeds two of
the existing 384-row state lanes, in `outer_shard * 2 + inner_lane` order.

The previous order produced one 1,536-tile stream for each input before dividing
it into four lanes. Payload work and tensor mathematics remain unchanged.

## Gates so far

- New all-state/prior-state/output numerical test first failed because the
  opt-in argument was absent, then passed, including nonuniform skip weights.
- Published dimensions: native float32 versus float64 reference passed.
- Tile-timed graph SHA256:
  `5c6a627639e69675bf3bf479a88387a9638bcd7a4720ca7e6ffb40b5656b9cf8`.
- Real-reader strict DFSIM passed in 4,235 cycles. Exact trace contains four
  768-tile retile outputs. This is not a hardware cycle measurement.
- Lowering adds 22 nodes: two Bufferize, two retile EW, ten Flatten, four Reshape,
  and four Parallelize. No extra global row-retile buffer appears. Four buffers
  with size_hint=48/repeat=16 replace two size_hint=96/repeat=16 buffers.
- Default regeneration with tile timing preserves the original graph SHA256
  `fe439179710cba34956ae74205e300d800c0e992e7ee910da9cb9a5ac2805e15`.

## Rejected mapping and revised capacity gate

The real port allocator accepted replay PMU + retile EW in an MMU with the
intervening Flatten outside. That is insufficient: the existing packer rejects
this nonconvex dependency detour. The postpacking pair hook has been removed.
Its 200,000-proposal run also failed final recurrence capacity: PMU42/36,
MMU10/16, IO11/12, CU12/16. It was never run on hardware.

The revised opt-in seeds **singleton closed replay PMUs** as MMU cores before
native packing. These are convex; normal layouts() enforces ownership, pipeline
order and real port allocation. Flatten and EW remain separately packed.
No operator, channel, or hardware semantics change. Existing GEMM cores are
excluded, as are externally consumed references and incompatible modes.

Generator: `--early-replay-shards 2` (default 1).
Packing: `HWSIM_REPLAY_MMU_CONTEXT=5 HWSIM_REPLAY_MMU_COUNT=6`.
Count is explicit and capacity remains a hard gate. Environment unset retains
the original packing path. Regression first failed because zero cores were
selected. All seven annealer tests now pass, including convex singleton
selection, the nonconvex detour rejection, external references, and existing
resource/ownership regressions. The first six-core 200,000-proposal run
(seed2) passed native packing but failed final unchanged conv-activation phase
capacity: PMU38/36, CU16/16, IO4/12, MMU5/16. Seed3 also passed native packing but failed final recurrence: PMU41/36,
MMU12/16, CU13/16, IO12/12. Its native PMU35 count omitted the six carried
PMUs. Neither candidate reached hardware. No hardware replay
has been launched and no performance improvement is claimed.

Initial exploratory generation omitted `MODEL_COMPUTE_TIMING=tile`; its
4,286-cycle result is superseded. Candidate numbers above use tile timing.

## Fair roofline denominators

The exact strict traces agree before and after sharding: production reads
15,477 tiles, GEMM work 16,624 tile operations, output writes 48 tiles.
Including diagnostics: reads 15,477, GEMM work 16,816, writes 432.
`early-replay-traffic.json` records both sides. Production counts traverse
producer/input ancestry from the unique 48-tile output writer; diagnostic
work is not subtracted using an assumed constant. Thus the expression change
adds no offchip source traffic and does not change either roof denominator.

Recount without running a simulator:

```sh
python3 investigations/new-models/performance/mamba/audit_early_replay_traffic.py \
  artifacts/parallelize-flattening/reconvergence-fifo/strict-volume-audit \
  /tmp/model-performance/mamba-early2/trace-tile
```

The second path is the archived local experiment location; substitute the
regenerated candidate's completed trace directory in a fresh checkout. The
report pins both input graph hashes and the tracing compiler hashes.

## Reservation-aware packing experiment

`HWSIM_PACK_CONTEXT_RESERVATIONS` is an opt-in JSON object from context IDs
(not zero-based phase indices) to carried physical-resource counts:

```json
{"2":{"PMU":3},"3":{"PMU":3},"4":{"PMU":3},"5":{"PMU":6,"MMU":1},"6":{"PMU":4}}
```

The native score starts from these occupied counts. Final phase placement still
independently adds and validates actual barriers/reservations; this option does
not relax any hardware limit. Unknown contexts/types, negative/noninteger or
over-capacity counts, and multiple budgets for one merged phase are rejected.
The current option rejects chiplet fabrics because it does not model owned
per-chiplet reservations. Environment unset is unchanged.

The regression failed with zero overflow for a native-fitting two-PMU layout,
then passed with one reserved PMU: the two-PMU layout now overflows and a
PMU+CU alternative fits. All eight annealer tests pass, including invalid and
merged-phase budgets. `early-replay-crossings.json` preserves the exact common
17-crossing and five-cut inventory supporting these particular carry budgets.

The first reservation-aware run uses seed2/200,000 proposals, six convex replay
cores, graph `5c6a6276…`, compiler
`04a5b26f7355c883dc5dbcd64ee90fc0c3f4b821c5a5c6c7933aae7503ee3c4a`,
the JSON above, direct boundaries and boundary-MMU context5. It reached
PMU30+6carry=36 but failed with recurrence IO13/12; CU16/16 and MMU15+1carry
also saturated. Other phase/resource budgets were satisfied.

The next bounded change opens unused slots alongside the replay anchors. Each
anchor remains on an MMU and cannot be extracted by split/move/swap proposals;
two replay anchors cannot be merged onto one MMU. Independent operators may
join through the normal convexity, ownership, stage-order and port checks.
Complete GEMM cores remain atomic. This replaces the artificial rule that
made an entire five-slot MMU unavailable around a singleton PMU. The original
PMU→external Flatten→EW grouping remains forbidden. Hardware has not run.

The flexible-core regression first failed because singleton anchor layouts
could still select a standalone PMU template. It now passes: the anchor stays
MMU, an independent PMU can join, extracting an anchor is forbidden, two anchors
cannot co-locate, and the external-Flatten detour remains rejected. All eight
annealer regression tests pass. The one bounded fit uses the same seed2/200k
and carry JSON, with compiler SHA256
`77c49a61c9f55bec49838ec654ba1268b2db8a722ae6a9247bcb444e83d5d6c4`.

The flexible-core fit also failed the hard packing gate: recurrence demanded
13 IO groups against 12, with CU16, native MMU15 plus one carry, and native
PMU30 plus six carries. This is not proof that the graph cannot fit. The
lowered recurrence has 125 metadata operators versus 142 theoretical metadata
slots after carry reservations, but connectivity and ports still constrain
which operators may share those slots.

### Exact-incumbent recovery and bounded repair

The opt-in diagnostic path records the failed arrangement before the normal
failure gate discards it:

- `HWSIM_PACK_SNAPSHOT_OUT=/path/incumbent.json` records the original incumbent.
- `HWSIM_PACK_REPLAY_SNAPSHOT=/path/incumbent.json` skips annealing and restores
  a validated arrangement. It checks format version, source PB hash, all lowered
  node fingerprints, phase/capacity/reservation/anchor identity, each node exactly
  once, ordinary group legality, and complete GEMM core membership.
- `HWSIM_PACK_REPAIR_INCUMBENT=1` attempts to evacuate one group of at most three
  operators from an over-capacity phase/resource class into existing groups.
  It preserves GEMM cores and pinned replay anchors, uses the normal allocator,
  and accepts only strictly lower overflow. Recursive states and all destination
  allocator attempts share a 100,000-operation budget. This is a bounded repair,
  not an exhaustive proof of feasibility or impossibility.

If adopted, the repaired arrangement is saved separately as
`<snapshot>.repaired.json`. Neither replay nor repair skips the final capacity,
port assignment, phase reservation, or placement gates. Default search is
unchanged when these options are unset. The snapshot records the compiler hash,
seed and proposal count; a different compiler can inspect/replay only if the
other identity and legality checks still hold.

### Recovered incumbent and full phase fit

The first repair removed IO-only group `[605,606,612]` in 55 bounded probes,
reducing native overflow to zero. The final planner still rejected PMU37/36.
The cause was an incomplete guidance budget: placement's reported *native*
count already includes newly inserted outgoing boundaries, but the guidance
had copied only incoming carry reservations. No crossing classification or
lifetime changed: all 17 crossings remain `NeedsPmu`.

The corrected prepacking overhead, including each inserted barrier throughout
its producer-to-consumer lifetime, is:

```json
{"1":{"PMU":3},"2":{"PMU":6},"3":{"PMU":6},"4":{"PMU":9,"MMU":1},"5":{"PMU":7,"MMU":1},"6":{"PMU":4}}
```

An explicitly derived snapshot updates only this budget identity, preserving
all groups and lowered nodes and recording its parent snapshot hash. Replaying
it with the unchanged loader and bounded repair evacuated PMU metadata group
`[626,634,659]` in 65 probes. **All six phases then passed full placement and
code generation.** Recurrence uses exactly PMU36/MMU16/CU16/IO12 including
boundaries. This replay performs zero annealing proposals; the displayed
`proposals=200000` in the current CLI reflects the inherited configuration,
not newly executed search.

Compressed exact before/after snapshots, hashes, corrected-budget provenance
and the 17 exact transfer counts are in `early2-packing/`. To inspect or replay,
decompress a snapshot with `gzip -dc snapshot.json.gz > snapshot.json`; pass its
path via `HWSIM_PACK_REPLAY_SNAPSHOT` and the matching budget JSON above.
The final snapshot can replay with repair disabled; use the derived-budget
snapshot with repair enabled to repeat the second repair. Retain the existing
six-core, boundary-MMU, graph, trace-volume, and placement-seed settings from
the fit command. The subsequent hardware result is recorded below.

### Hardware outcome and remaining limits

Hardware **PASS at 12,773 execution cycles** (start398, global done 13,171),
202 cycles fewer than the Meta winner 12,975 (1.56% fewer), and 9.16% fewer
than baseline 14,061 (1.10084× speedup). The same original Mamba six launchers
and six libraries match the committed original-runtime audit exactly, before
and after replay; driver SHA also matches. DFlash uses separate diagnostic
library copies, so its library identity is not the comparison here.

Production source traffic and GEMM work are unchanged: 15,477 read tiles and
16,624 tile GEMMs. Thus source-memory roof utilization is 60.58%, and useful
GEMM utilization is 8.13% of 16 MMUs at one tile GEMM/cycle. This compute metric
excludes scalar/non-GEMM FLOPs. Runtime grants are 15,541 reads/460 writes; these exceed the production
source counts and are not used as useful-work numerators. The excess reads
have not been attributed to specific causes. Numerical tests use real values; hardware
uses mock tensor payloads with real stream/control behavior.

The two early shards lower recurrence's largest measured channel/destination
port demand from 1,536 to 768 tiles. Recounting the candidate graph and physical
mapping gives a conditional serial-phase service floor of 8,546.5 cycles,
versus the old graph's 9,314.5. This lower bound omits pipeline, dependency,
non-GEMM service and control overhead. It corresponds to a conditional
90.55% source-roof upper bound, not a runtime prediction or proof that 80%
is achievable/impossible. `early_replay_bounds.py` reproduces it using the
candidate placement, strict trace, route audit and local-compute audit.

Halving that endpoint does not halve the layer: other phases retain the same
read workload, and the scan still has dependencies and scheduling costs.
Measured absolute timeline bins show no reads at 8,192–9,216 despite 5,279 RMU
output events; output reads rise to 249 then 1,128 in the next bins (Meta 108 then
829). The recurrence still has a memory-idle interval. These observations
support progress inside recurrence, but cannot attribute all 202 saved cycles
to a single operator: the legal packing and physical placement also changed.
The exact comparison is preserved in `early2-timeline-comparison.json`.
