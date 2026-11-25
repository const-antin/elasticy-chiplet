# Chiplet annealer experiment — 2026-09-08

## 2026-11-24: hardware-aware hierarchy and parallel local placement

With `HWSIM_HIERARCHICAL=1`, the topology records two distinct locations:
`comm_offset=(0,local_width-1)` is the reserved-column **transport address**;
`gateway_offset=(0,0)` is the **physical local-mesh attachment**. These match
`hybridRoute`/`hybridNextHop` in `HybridVCTypes.bsv` and `gatewayAt` in
`ModernHeteroSystem.bsv`. Local endpoints route XY to the gateway, traverse one
attachment to COMM, follow upper XY links, then use the destination attachment
and local mesh. A local COMM endpoint also uses the attachment; it is not a
router on the right edge of the local mesh. Intermediate chiplets consume only
upper links. Same-chiplet ordinary endpoints retain direct local XY routing.

Use `HWSIM_CHIPLET_ANNEAL_MODE=two_stage`, `HWSIM_ANNEAL_ITERS=100000`,
`HWSIM_CHIPLET_COARSE_PERCENT=10`, and `HWSIM_CHIPLET_LOCAL_WORKERS=16`.
The coarse stage gets 10,000 proposals. Each chiplet containing movable phase
groups then gets **90,000 proposals of its own**, concurrently. Empty chiplets
need no search. Thus a phase active on all 16 chiplets makes 1,450,000 proposals,
not 100,000 total. Calibration proposals are additional and are not accepted
search steps. Both stages retain three cooling epochs (two reheats).

The coarse score uses upper links, including fixed-endpoint connections. The
local stage freezes every chiplet assignment and COMM location. Remote endpoints
become fixed COMM aliases; local meshes and gateway attachments are disjoint
between workers. Each worker has a seed allocated in sorted chiplet order, so
changing thread count does not change its random sequence. All fixed carried
buffers participate in routing costs throughout the search. Type, occupancy,
ownership and co-location constraints remain enforced.

Workers minimize `(peak excess over one, total excess over one, weighted hops)`.
Because the global peak is not additive, candidate local results are merged in
deterministic order only when the full global tuple does not worsen. This is a
heuristic and can reject locally useful tradeoffs; it is not a global optimum
claim. Upper link usage is checked unchanged after the local stage.

`HWSIM_PLACER_TRACE_PROGRESS=1` emits coarse `CHIPLET_PROGRESS`, per-chiplet
`CHIPLET_LOCAL_PROGRESS`, merge decisions and actual per-chiplet budgets.
Per-chiplet records include measured timestamps, seeds, temperatures and best
scores; parallel curves must not be presented as one sequential global history.
Placement JSON exports separate `local`, `gateway`, and `upper` link classes for
initial and final states. Counts are static logical connections, not tile/cycle
throughput or DRAM utilization. Audit the 20-connections-per-link limit before
hardware execution; optimization does not silently enlarge that limit.


## Follow-up: shard-only coarse graph and floating shared outputs

`Linear_Spatial(..., chiplet_float_output=True)` leaves shared reassembly and
post-reassembly shape restoration unowned while keeping cell computation,
readers, broadcasts, sums, and private output formatting shard-owned. The
spatial chiplet example enables this option and leaves its shared output store
unowned. Existing callers retain the original ownership behavior by default.

Packing now keeps tagged and untagged operators in separate groups so an
unowned shared operator cannot silently inherit a shard constraint through
packing. A fresh compile/PnR of the 1024-cubed, 4x4-shard example still fits
86 groups: 48 PMU, 16 MMU, 21 IO, 1 CU. Two packed output groups are unowned.
The new fixture is `example/out/annealer_experiment/floating_fixture/hwsim/graph_phase_color_0_placement.json`.

The two-stage coarse score now includes only edges whose endpoints are both
shard-owned: exactly the 24 grid-core channels for this example. During physical
refinement, owned groups stay in their assigned chiplets, but unowned groups
may move to compatible sites anywhere. All edges enter the physical score.

The initial strict-coarse-energy trials still got stuck: seeds 1/2/3 reached
coarse tuples `(1,3,41)`, `(1,1,37)`, `(0,0,32)` and physical overlap/wirelength
`28/286`, `22/304`, and `20/260` respectively. Raw trials are preserved in
`example/out/annealer_experiment/runs/floating_two_stage_*`.
The subsequent experiment uses coarse distance as the acceptance energy while
retaining the lexicographic congestion-first tuple for best-state selection.
The physical stage retains the full physical objective for both acceptance and
selection. This changes search guidance, not what counts as the best result.

### Verified aligned result

Three fresh 30-second searches (15 coarse + 15 physical) on the regenerated
floating-output graph all reached the global coarse lower bound `(0,0,24)`:
24 distinct core channels, each traveling one chiplet hop, with no coarse
overlap. No shard IDs were interpreted as coordinates and no grid embedding
or fixed physical assignment was supplied to the search.

| Seed | Adjacent core neighbors | Peak physical channels | Total physical overlap | Physical wirelength |
| --- | ---: | ---: | ---: | ---: |
| 1 | 24/24 | 2 | 16 | 235 |
| 2 | 24/24 | 2 | **5** | **233** |
| 3 | 24/24 | 2 | 23 | 255 |

Seed 2 meets the requested combined target: compared with the prior best joint
placement, adjacency improves 21/24 -> 24/24, overlap 8 -> 5 (37.5% less), and
wirelength 245 -> 233 (4.9% less), with peak channels unchanged at 2.
The shard layout is a regular grid:

```text
15 14 13 12
11 10  9  8
 7  6  5  4
 3  2  1  0
```

Unowned output reassembly and store groups are independently placed. All
physical edges, including their gather traffic, were included in the reported
score. An independent Python audit recomputed XY routes, all three physical
metrics, all 24 core adjacencies, tile compatibility, unique placement of all
86 groups, unchanged ownership, and 16 owners on distinct chiplets. The fresh
program compilation/PnR also completed successfully before the frozen-graph
placement trials. No simulation or runtime speedup claim is made.

Congestion quality remains seed-dependent; the three-run average is not better
than the previous joint search. Keep the new two-stage mode opt-in and preserve
the selected best artifact rather than treating any random run as equivalent.

Winning JSON: `example/out/annealer_experiment/runs/floating_smooth_2.json`.
All raw trials: `example/out/annealer_experiment/runs/floating_smooth_{1,2,3}.{json,log}`.
Viewer: `example/out/annealer_experiment/floating_best/placement.html` (with SVG).
The viewer marks SIDs as not emitted because these final trial locations have
not been passed through codegen; operator contents come from the fresh fixture.
Straight viewer lines represent connectivity, not the audited XY routes.

To run the updated full compile/placement path (no simulation):

```bash
CHIPLET_LINEAR_M=1024 CHIPLET_SPATIAL_ROWS=4 CHIPLET_SPATIAL_COLS=4 \
HWSIM_CHIPLET_ANNEAL_MODE=two_stage HWSIM_PLACER_SEED=2 HWSIM_ANNEAL_SECS=30 \
python3.11 scripts/run_flow.py tiny_linear_chiplet_spatial -cp \
  --chiplets --chiplet-grid-x 4 --chiplet-grid-y 4 --chiplet-grid-n 1 \
  --out-dir example/out/gemm_chiplet_shard_first
```

Wall-clock cooling means rerunning this command is not guaranteed to reproduce
the saved coordinates or five-overlap result bit-for-bit.

## Follow-up: two-stage chiplet-first placement

Opt-in mode `HWSIM_CHIPLET_ANNEAL_MODE=two_stage` divides the search budget
equally between two stages (30 seconds total means 15 seconds each):

1. Optimize whole-chiplet swaps using XY routes on the abstract chiplet grid.
   Internal offsets do not enter this score. Minimize peak excess channels,
   then summed excess channels, then channel-weighted chiplet distance.
2. Freeze all chiplet assignments, then optimize compatible local tile swaps
   using the physical directed-link objective. No joint moves follow.

Both stages use three cooling epochs with best-incumbent restart, calibrated
from their own move deltas. Calibration is included in the time budget.
Initialization is outside it, as in the prior experiments. Fixed iteration
budgets are also split between the stages. Existing full legality checks are
retained, and the second stage asserts that every group's chiplet is unchanged.
The returned cost and cost-history checkpoints use the physical objective;
`CHIPLET_STAGE` logs separately identify each stage's own objective tuple.
No comparisons are made between coarse and physical objective values.

The coarse score is an abstract channel-overlap proxy, not a runtime bandwidth
model. It preserves the existing per-context accounting and ignores stream
volumes. The final assignment can be worse under the physical objective than a
joint search; this experiment deliberately freezes the coarse solution.
The default remains `physical_reheat` while this alternative is evaluated.

### Two-stage results and decision

Three seeds, 30 seconds total per run (15 coarse + 15 internal), same initial
placements as the preceding comparisons. All runs completed and were checked
independently for physical XY metrics, type compatibility, unique locations,
and 16 distinct shard placements. Runtime assertions also verify the frozen
stage boundary. Unit tests check that coarse scores ignore internal offsets,
retain per-context accounting, macro swaps preserve offsets, and local swaps
preserve chiplet assignments.

| Seed | Peak physical channels | Total physical overlap | Physical wirelength | Adjacent logical pairs |
| --- | ---: | ---: | ---: | ---: |
| 1 | 2 | 25 | 290 | 15/24 |
| 2 | 2 | 22 | 283 | 13/24 |
| 3 | 2 | 23 | 279 | 12/24 |

The mean is 23.3 overlaps and 284 hops versus 13.3 and 260 for the joint reheated
search. The best two-stage result is seed 2 by our ordering, not seed 3's
shorter wirelength. This version remains opt-in, not the default.

The coarse graph contains the 24 grid-neighbor edges **plus** output-gather
edges 13->12, 14->12, 15->12. All eight regular-grid orientations have abstract
peak channels 3, total excess overlap 3, and distance 30. The coarse search
found peak channels 2, which strictly outranks any such regular arrangement
regardless of its shorter distance. This explains an objective conflict;
it does not prove either stage found a global optimum. Treating a whole
chiplet boundary as one abstract link loses information about its separate
physical links, and freezing the result can prevent later physical refinement
from recovering the best joint placement.

Artifacts: `example/out/annealer_experiment/runs/two_stage_{1,2,3}.{json,log}`.
Best two-stage viewer: `example/out/annealer_experiment/two_stage_best/placement.html`.
The previous best joint viewer in `compound_best` is preserved. No simulation
was run. Twenty chiplet unit tests passed, one explicit benchmark ignored.

## Follow-up: compound moves and reheating

Two opt-in search variants retain exactly the physical-overlap objective:

- `physical_compound`: 20% of proposals choose a communicating inter-chiplet
  edge, randomly choose an endpoint, and swap its entire chiplet toward the
  other endpoint (excluding the other endpoint's occupied chiplet). If no
  closer target exists, fall back to the existing random proposal. Before
  evaluating this compound proposal, run up to two greedy sweeps of compatible
  local tile swaps in the affected chiplets. Every swap checks full legality.
  The other 80% of proposals retain the previous random move mixture.
- `physical_reheat`: the same proposals, plus three cooling epochs. Each new
  epoch restarts from the best placement found; the initial temperature is
  reduced by a factor of two per epoch. The final epoch finishes cold.

Neither uses shard IDs as coordinates or imposes a GEMM-specific grid. These
are optimization heuristics, not equilibrium samplers; directed moves and
greedy internal refinement do not preserve detailed balance. The incumbent
still uses exact integer priority ordering, and temporary worse placements
remain admissible. Proposal counts exclude the internal refinement trials and
are therefore not directly comparable to the previous simple-move counts.
After the evaluation below, `physical_reheat` is the default chiplet search.
`HWSIM_CHIPLET_ANNEAL_MODE=physical` retains the preceding search for comparison.
This is a measured improvement on this workload, not a guarantee for all graphs.

Regularity is not guaranteed by congestion-first optimization. On the previous
best placement, remapping shards to each of the eight orientations of a regular
4x4 logical grid while preserving local offsets produced no improvement:
the best by the objective had peak channels 2, total overlap 26, wirelength 264,
versus 2 / 15 / 296 for the irregular placement. This checks those eight
arrangements, not all possible internal placements of a regular grid.

### Equal-time search results

Each new trial had 30 seconds of search, plus approximately 3.5 seconds of
initialization, on the same frozen graph and seed-paired initial placements.
Runs were sequential, with compilation excluded. No simulation was run.

| Search | Seed 1: overlap / wirelength | Seed 2 | Seed 3 | Mean overlap | Mean wirelength |
| --- | --- | --- | --- | ---: | ---: |
| Previous physical | 22 / 319 | 15 / 296 | 17 / 315 | 18 | 310 |
| Compound | 10 / 302 | 13 / 272 | 21 / 284 | 14.7 | 286 |
| Compound + reheat | 8 / 245 | 19 / 266 | 13 / 269 | 13.3 | 260 |

All nine placements have peak directed-link channel count 2. Compared with
the previous physical search, the reheated variant reduces mean overlap 25.9%
and mean wirelength 16.1%. Seed 2 has worse overlap, so the improvement is not
uniform and these three seeds on one workload do not establish generality.

The best new 30-second result (reheat seed 1) improves on the previous best
(physical seed 2): overlap 15 -> 8, wirelength 296 -> 245, peak channels stays 2.
For the GEMM's 24 logical neighbor pairs, physical adjacency increases from
11 to 21 pairs; summed chiplet Manhattan distance falls from 46 to 27 (ideal
24). These shard-grid statistics are post-hoc diagnostics, not search inputs.
The internal placement is also refined; regularity alone was not forced.

Raw results: `example/out/annealer_experiment/runs/physical_compound_{1,2,3}.{json,log}`
and `physical_reheat_{1,2,3}.{json,log}` in the same directory.
Viewer: `example/out/annealer_experiment/compound_best/placement.html`.

A fresh 90-second run of the unchanged physical search, seed 2, yielded peak
channels 2, total overlap 18, wirelength 326 (289045 proposals). Its 30-second
counterpart was 2 / 15 / 296. This was a new run with a slower cooling schedule,
not continuation from the saved incumbent: wall-clock cooling changes the
trajectory, so results need not improve monotonically with the time budget.
One longer run is only a control, not evidence that extra time never helps.
Artifact: `example/out/annealer_experiment/runs/physical_long_2.{json,log}`.

All seven new results were independently checked against recomputed XY routes,
tile compatibility, unique sites, shard ownership, and paired initial states.
The 18 chiplet unit tests passed (one explicit benchmark ignored in the unit
suite), including local refinement, connectivity-directed movement, reheating,
existing ownership/context constraints, and incremental routing rollback.

To select the improved search explicitly for a normal placement, prefix the
existing `run_flow.py ... -p` command with
`HWSIM_CHIPLET_ANNEAL_MODE=physical_reheat HWSIM_PLACER_SEED=1`.
For the frozen benchmark, use the reproduction command below with
`HWSIM_CHIPLET_ANNEAL_MODE=physical_reheat`, `HWSIM_BENCH_SECS=30`, and a new
`HWSIM_BENCH_OUTPUT` path. Fixed seeds plus wall-clock budgets are not bit-exact.

## Follow-up: physical-link overlap only

Following the user's priority clarification, `physical` introduced the new
chiplet objective (also used by the now-default `physical_reheat`). It orders placements by:

1. Worst directed physical-link excess channel count.
2. Total excess channel count over all directed links and contexts.
3. Channel-weighted wirelength.

Routing remains the existing horizontal-then-vertical XY estimate. Opposite
directions are separate resources. Concurrent contexts retain the existing
per-context accounting; unrelated contexts are not summed onto the same link.
No traffic-volume weighting or shared chiplet-side budget enters this objective.
These are static channel-overlap proxies, not tiles/cycle or simulated congestion.

Best-state comparison uses the integer `(peak, overlap, wirelength)` tuple.
Annealing acceptance uses mixed-radix energy `(peak*R + overlap)*R + wirelength`,
where `R = 1 + sum(channel weights)*fabric Manhattan diameter*context count`.
This bounds both lower-priority terms, so neither can outweigh the preceding
term. The integer best-state comparison avoids floating-point tie errors for
large graphs. Worse states remain temporarily admissible during annealing.
The mode retains the experimental local/whole-chiplet moves, incremental
routing evaluation, and calibrated cooling; all original legality checks apply.

Use `HWSIM_CHIPLET_ANNEAL_MODE=baseline` for the old objective.
`--chiplet-traffic-cost` remains available for the legacy/experimental modes,
but has no effect on the default physical objective. The change is specific to
the chiplet placer, not the non-chiplet annealer.

The earlier six-mode experiment below is retained as historical evidence.

### Physical-only results

Same frozen graph and paired initial placements, seeds 1/2/3, 30 seconds each.
All final placements were independently checked for site uniqueness, matching
tile types, all 16 shard owners on distinct chiplets, and recomputed XY metrics.

| Seed | Peak link channels | Total overlap | Wirelength | Baseline overlap | Baseline wirelength |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 2 | 22 | 319 | 33 | 264 |
| 2 | 2 | 15 | 296 | 34 | 272 |
| 3 | 2 | 17 | 315 | 28 | 264 |
| Mean | 2 | 18 | 310 | 31.7 | 266.7 |

Mean total overlap fell 43.2%, with unchanged peak channels and 16.3% longer
wirelength. This is a congestion/wirelength trade-off consistent with the
requested ordering, not evidence of runtime speedup. Seed 2 is the best of
these trials by the new ordering (not a claim of global optimality).

Raw outputs: `example/out/annealer_experiment/runs/physical_{1,2,3}.{json,log}`.
Best viewer: `example/out/annealer_experiment/physical_best/placement.html`
(alongside `placement.svg` and placement JSON). Operator contents/global IDs
are transferred from the frozen graph by group identity. No codegen was run
for these trial locations, so SIDs are deliberately marked "not emitted".
Viewer edges remain straight connectivity lines, not actual XY routes.

Verification: 15 chiplet placer tests passed, one benchmark ignored in the
normal suite; all three explicit benchmark invocations passed. The focused
Python CLI/viewer/spatial-shape suite passed 23 tests. Rust builds retain
pre-existing warnings. No simulation was run.

## Scope and controls

Placement only: X=[1024,1024], W=[1024,1024], 4x4 spatial shards,
4x4 chiplets, GRID_N=1. The frozen packed graph has 86 groups:
48 PMU, 16 MMU, 21 IO, 1 CU. No simulation was run.

Six variants, seeds 1/2/3, 30 seconds of annealing per run, sequential
execution on the same machine/build configuration. Initialization takes about
3.5 seconds in addition to the search budget; compilation is excluded.
Paired runs have identical initial group positions and identical connections.
All 18 final placements were checked for type-compatible, non-overlapping sites
and all 16 owners assigned to 16 distinct chiplets. Existing placements were
not overwritten. Fixed seeds with wall-clock cooling do not guarantee
bit-for-bit repeatability; HWSIM_ANNEAL_ITERS is available for deterministic
search-budget comparisons.

Fixture: `example/out/annealer_experiment/fixture/hwsim/graph_phase_color_0_placement.json`

SHA-256: `ee399b99d54cf0700c0759e2de56b903c19def11ad79e0c9e7e7726a358700c5`

Raw JSON placements and search-counter logs:
`example/out/annealer_experiment/runs/{mode}_{seed}.{json,log}`.
These generated artifacts are local/ignored, not portable fixtures committed
with this document.

## Variants

- `baseline`: original chiplet moves and cooling; original objective.
- `moves`: cached compatible tile destinations; same-type local swaps within
  a chiplet, whole-chiplet swaps and three-chiplet permutations. All moves still
  pass the original legality checks, including context reservations and bindings.
- `cooling`: moves plus temperature calibration from 128 sampled proposals;
  positive mean cost delta / -ln(0.8) sets the initial temperature.
- `incremental`: cooling plus affected-edge routing updates and rollback,
  preserving the original objective. Compared against full recomputation in tests.
- `shared`: incremental plus 5 times the maximum directed chiplet-side volume.
- `balanced`: incremental with normalized traffic-distance and a quadratic
  directed-side penalty (formula below).

The original objective is `1000*P + 10*O + 5*W + 5*T`, where P is peak
excess directed-link channel count, O is total excess directed-link channel
count, W is channel-weighted Manhattan distance, and T is estimated
tile-volume-weighted chiplet hops. This fabric uses traffic weight 5.

The balanced objective replaces `5*T` with `5*T/S + 100*(Vmax/S)^2`.
S is the median positive per-edge estimated volume, 1024 for this fixture;
Vmax is maximum summed volume crossing a directed chiplet side. This is an
experimental normalization, not a calibrated prediction of execution cycles.
Equal ingress/egress budgets on each neighboring pair make their transfer
volumes equal; asymmetric budgets and concurrent-context aggregation would
need further work before treating this as a general utilization model.

## Results

Means over three seeds. All numbers are static placement proxies, not runtime
measurements. Overlap counts channels in excess of one on each directed link.
Side volume counts estimated tiles per execution, not tiles/cycle.

| Variant | Wirelength | Total overlap | Peak link channels, seeds 1/2/3 | Peak side volume | Traffic-distance penalty | Useful proposals |
| --- | ---: | ---: | --- | ---: | ---: | ---: |
| baseline | 266.7 | 31.7 | 2 / 2 / 2 | 3072.0 | 155093.3 | 22109 |
| moves | 278.3 | 37.3 | 3 / 2 / 2 | 3072.0 | 156800.0 | 50848 |
| cooling | 282.7 | 33.3 | 2 / 2 / 2 | 2389.3 | 161813.3 | 52292 |
| incremental | 294.3 | 54.3 | 3 / 4 / 3 | 2432.0 | 160000.0 | 100253 |
| shared | 260.0 | 26.3 | 2 / 2 / 2 | 2410.7 | 154453.3 | 80504 |
| balanced | 270.3 | 20.7 | 2 / 2 / 2 | 2048.0 | 190293.3 | 69860 |

Useful proposals exclude illegal and unchanged proposals. The original search
spends about 57% on illegal proposals and 20% on unchanged proposals. All new
proposals were legal and changed the placement on this particular full fabric;
the legality check remains necessary for bindings, contexts, or other fabrics.

| Variant | Seed 1: W / O | Seed 2: W / O | Seed 3: W / O |
| --- | --- | --- | --- |
| baseline | 264 / 33 | 272 / 34 | 264 / 28 |
| moves | 314 / 70 | 261 / 21 | 260 / 21 |
| cooling | 280 / 39 | 291 / 32 | 277 / 29 |
| incremental | 329 / 74 | 308 / 59 | 246 / 30 |
| shared | 253 / 29 | 278 / 30 | 249 / 20 |
| balanced | 268 / 18 | 278 / 18 | 265 / 26 |

## Interpretation and decision

- Incremental evaluation permits approximately 1.9x as many useful proposals
  as full evaluation with the same new moves/cooling. It does not itself improve
  the objective's relevance to physical performance.
- New moves or calibrated cooling alone did not consistently improve quality.
- Shared-side penalty improved mean wirelength 2.5%, overlap 16.8%, and peak
  side volume 21.5%; peak physical-link count stayed two. Seed 2 still has
  longer wirelength than its paired baseline. This is encouraging, not proof
  of a robust speedup across workloads.
- Normalization reduced overlap 34.7% and peak side volume 33.3%, but increased
  wirelength 1.4% and total traffic-distance 22.7%. It is a trade-off, not an
  unqualified improvement.

At the end of this initial experiment the default remained `baseline`.
The subsequent user-approved physical-overlap objective below supersedes that
decision. Alternatives remain selectable via `HWSIM_CHIPLET_ANNEAL_MODE`.
Tests check move legality, incremental/full-cost agreement
including rollback and multiple clusters, volume-scaling invariance, and
aggregation of distinct lanes without combining opposite directions.
On the actual frozen GEMM, full and incremental evaluation also produce
identical final positions and scores at seed 1 with 2000 fixed proposals.
Final verification: 14 chiplet placer tests passed (one benchmark ignored),
and 51 Python script tests passed.

The raw traffic-distance term is meaningful as a traffic/energy proxy. The
problem is mixing units and using arbitrary fixed weights. A more principled
performance objective would estimate max(resource work / resource bandwidth)
over both directed links and shared chiplet-side budgets, per concurrent
phase, with total traffic-distance and wirelength as secondary objectives.
That remains a lower-bound/proxy: arrival timing, backpressure, finite buffers,
and use-it-or-lose-it credits are not captured here. It needs validation before
claiming simulator-cycle improvements.

## Reproduce one benchmark

From the integrated repository root, with the generated fixture present:

```bash
HWSIM_CHIPLET_ANNEAL_MODE=shared HWSIM_PLACER_SEED=1 \
HWSIM_BENCH_SECS=30 \
HWSIM_BENCH_FIXTURE="$PWD/example/out/annealer_experiment/fixture/hwsim/graph_phase_color_0_placement.json" \
HWSIM_BENCH_OUTPUT="$PWD/example/out/annealer_experiment/shared_recheck.json" \
cargo test --manifest-path hwsim/Cargo.toml --lib \
  benchmark_frozen_chiplet_placement -- --ignored --nocapture --test-threads=1
```

For normal placement, `HWSIM_CHIPLET_ANNEAL_MODE=shared` can prefix the existing
`run_flow.py ... -p --chiplets ...` command. No simulation stage is required.
