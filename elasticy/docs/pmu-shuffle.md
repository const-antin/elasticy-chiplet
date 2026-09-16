# PMU shuffle implementation notes

Shuffle accepts data and a separate stream of nonzero 128-bit multihot masks.
Bit i selects bucket i. There is one data output and no index/reference output.
Padding is downstream. The maximum bucket count is 128.

This mode uses the linked-storage BSV_PMU backend. CachePMU rejects shuffle
configuration. Compiler operator lowering is a separate follow-up; the hardware
configuration is available as Tag_Shuffle. Re-encode instruction files when
rebuilding this version because adding the tag changes the configuration union
encoding.

The physical rank R includes the dimensions introduced by downtiling. The
logical rank r is retained separately. With the current two-dimensional
downtiler, R = r + 2. One mask covers data through st >= R - 1. A boundary
st >= R closes the region, which is buffered before draining nonempty buckets
in ascending order. Within each bucket, input segment order is stable.

Stored st and t_st are capped at R - 1 and r - 1 respectively. At output, the
last physical tile of a nonfinal bucket receives st = R; the final bucket
receives the saved input region st + 1. The corresponding logical closure is
applied to every physical piece of the final logical tile, with t_st = r for
nonfinal buckets and saved region t_st + 1 for the final bucket. The start of
that logical tile is recorded during ingestion using physical tile boundaries,
not changes in t_st. Adjacent logical tiles can have identical t_st values.

Bucket heads share the expanded 128-entry row-head table with parallel PMU
modes. Separate tail and final-logical-tile-start tables use virtual storage
locations, so eviction does not invalidate them. For the default topology these
locations are 21 bits each. The extra 64 heads plus two 128-entry pointer tables
cost 6,720 bits, excluding validity masks and control registers.

Each segment's last page is sealed, as for ordinary PMU chunks. Later segments
append a new page through the existing page-successor metadata. Consequently a
short segment can leave unused frames in its final page. Multihot fanout k
requires k payload stores for each physical input tile. Local storage, neighbor
storage, and off-chip storage use the existing allocation/read/retirement paths.

## Verification commands

Functional model, including randomized downtiling equivalence:

```sh
python3 -m unittest discover -s test/golden_model -p 'test_pmu_shuffle_model.py' -v
```

File-driven hardware checks (run from elasticy/):

```sh
make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleTest
python3 test/run_shuffle_tests.py
make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleNeighborTest
python3 test/run_shuffle_tests.py --neighbor --output build/shuffle-neighbor-tests
make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleWrapperTest
python3 test/run_shuffle_tests.py --wrapper --output build/shuffle-wrapper-tests
```

The hardware checks compare payload order, physical stops, logical stops, and
the trailing end token. Each simulation has private fixture files. They include
bucket indices 0/63/64/127, all 128 buckets, repeated regions, randomized masks,
independent input/output gaps, and long streams requiring spill. Timing records
separate input, duplicated stores, and output flits per cycle. These commands
describe the verification harness; passing results must be recorded separately.

The wrapper fixture uses the same pipeline FIFOs as the production PMU stage.
This matters for commit handshakes: replacing them with ordinary FIFOs can
schedule an upstream enqueue ahead of, and in conflict with, retirement of a
beat already accepted by the PMU. The logical_tile_masks case changes the mask
at each logical tile while splitting each tile into six physical beats, with
independent input and output stalls. The spec fixture covers masks held across
multiple logical tiles in a rank-2 segment.

There are 40 cases, including two complete configuration/run cycles per case,
the spec example, independent backpressure, and asserted spill. Resident
fanout-1/2/4 cases require at least 0.90 destination copies per store cycle and
0.90 output flits per read cycle, and assert that no spill occurred. Input
throughput alone is not the replication efficiency: fanout k requires k
destination copies per accepted input. Results and source/binary fingerprints
are written to the selected output directory.

## Existing-mode throughput gate

The current reference is the solid "Current verified" curves in
membench_results/gh18/throughput-assessment/throughput.pdf: 104 cases and
142 target rates. Retile N=512/1024 are outside that saved matrix. The
comparison reproduces plot.py's per-point selection of the newest passing
measurement and checks each source file against graph-inputs.json.

```sh
python3 test/compare_membench.py \
  membench_results/gh18/throughput-assessment NEW_RESULTS \
  --pdf-reference --system dam --report build/shuffle-comparison.json
```

Missing cases, changed counts, failed payload checks, and longer target timing
windows fail the comparison. The PDF uses a full fabric; the isolated `small`
fixture has no neighboring PMUs, so spill-heavy differences also require
fabric-level validation. Use DAM with 4x4 chiplets and GRID_N=1 for that check
and for flash decode. No fresh old-hardware run is required.

The first modified-hardware sweep passed payload checks but failed performance:
shuffle metadata updates inside do_ack serialized ordinary retirement with
phase7_store, reducing resident Bufferize to approximately 0.51 flits/cycle.
Shuffle bucket retirement now uses a separate pulse-triggered rule so those
metadata writes do not constrain ordinary retirement. Preserve the main-branch
reference-order fix as well: a fresh reference must not bypass occupied
lookahead, and consuming lookahead must not wait for an empty token input.
PMUReplayOrderTest checks this ordering under sparse reference arrivals.

## Validation on main 8d71a5c0 (2026-09-16)

- 40/40 wrapper and 40/40 neighbor-PMU cases passed, checking payloads, physical
  stops, logical stops and end tokens, including the supplied spec example.
- The replay-order regression passed all 768 outputs. The 14 shuffle-model,
  32 benchmark-harness and four archived-reference comparison tests passed.
- All 104 isolated throughput cases passed payload checks. All 142 target
  rates matched or improved on the saved pre-merge shuffle run.
- Resident shuffle fanout 1/2/4 achieved 0.992/0.941/0.945 destination copies
  per store cycle and 1.008/0.988/0.979 output flits per read cycle. The timing
  convention divides count by last-minus-first cycle, so short windows can
  exceed one slightly.

The requested historical PDF comparison remains distinct from the merge gate:
29 isolated target rates fall below selected PDF points. Ten group-accumulation
rates match the saved pre-shuffle main measurements exactly (up to 2.45% below
the older PDF points). Other differences include spill cases on different
fabrics. The additional 104-case, 4x4-chiplet DAM sweep also passed all payload
checks. Its strict historical-PDF comparison flags 28 of 142 target rates below
the selected reference points. These comparisons span different revisions and
fabrics and do not establish merge-induced regressions or exact equivalence to
the historical full-fabric PDF.

Flash decode used dynamic_combined_elasticy_fa, batch=16, default workload
settings, placement seed 42, four-bit scalars, and 4x4 DAM chiplets with
GRID_N=1. The established performance settings mock tensor reads/writes while
preserving real control metadata; this validates completion and timing rather
than numerical attention output. Fresh compilation on main reproduced all four
executed graphs and every input sidecar byte-for-byte.

| Chunk count | Execution cycles | Speedup over C=1 |
|---:|---:|---:|
| 1 | 134729 | 1.00x |
| 2 | 73323 | 1.84x |
| 4 | 41914 | 3.21x |
| 8 | 33603 | 4.01x |
