# PMU shuffle implementation notes

Shuffle accepts data and a separate stream of global multihot masks.
It shifts each mask right by `index_offset` and takes the low 128 bits;
local bit i selects bucket i, representing global index `index_offset + i`.
Bits outside that window are ignored. Within the window, bits above the
configured bucket count must be zero. Compiler-generated graphs use offset zero.
A zero local mask drops its complete item without storing it. Entirely empty groups
are rejected, matching step-perf. Padding is downstream. The bucket count is
configured from 1 through 128. Both input ports use `Tag_Tile` data followed by
`Tag_EndToken`; the compiler enforces stream datatypes. Arbitrary payload tags
such as references on these ports are outside this typed hardware contract.

There are separate data and bucket-mask outputs. Each nonempty bucket emits a
local one-hot mask before its data, in ascending bucket order. All masks except the
last in a group have stop zero. The last has input group stop minus (rank - 1).
The mask stream is scalar: its physical and logical stops match. The PMU waits
for mask acceptance before starting that bucket's reads. Both output streams
end with an end token. Input index stops must equal the completed item's input
physical stop minus (physical rank - 1); masks are not downtiled.

This mode uses the linked-storage BSV_PMU backend. CachePMU rejects shuffle
configuration. The hardware configuration is available as Tag_Shuffle with
separate data/index input and output ports, physical rank, logical rank, bucket
count, index offset and eviction priority. Re-encode instruction files when
rebuilding this version because adding the tag changes the configuration union
encoding. Adding `index_offset` afterwards changed only the Tag_Shuffle payload
layout -- BufferizeConfig still sets the union width -- so saved shuffle
instruction files must be re-encoded, but other modes' encodings are unaffected.

## Index offset

`ShuffleConfig.index_offset` is subtracted from every incoming expert index, so
local bucket b holds global expert `index_offset + b`. The hardware implements
this as one right shift of the index tile before the 128-bit truncation in
`shuffle_accept_mask`; nothing else in the datapath sees the offset. Global
indices below `index_offset`, and at or above `index_offset + 128`, belong to
another shuffle over the same global mask stream and are ignored. Several
shuffles can therefore partition a larger global expert count -- 256 experts as
two 128-bucket shuffles at offsets 0 and 128 -- while each PMU keeps addressing
only 128 local buckets.

The offset is a plain configuration constant of `ShuffleOffset` width
(`TLog#(SizeOf#(Tile))`, 10 bits at the default four-bit scalar), so the usable
range is bounded by the index tile that delivers the global mask: 1024 global
experts at the default scalar width.

Cost: the shift is a full dynamic barrel shift of the index tile, evaluated once
per segment mask rather than per flit. If its area ever matters, restricting the
offset to multiples of 128 would reduce it to a 128-bit slice select, at the
price of no longer supporting the arbitrary offsets the fixtures below cover.

Limitation: the nonzero-mask contract still applies, and it is now checked after
the shift. A global mask whose only set bits fall outside this shuffle's window
leaves it with no destination and traps, exactly as an all-zero mask always did.
A partitioned deployment must therefore route each token to a shuffle that owns
at least one of its experts; dropping a whole segment is not implemented.

The physical rank R includes the dimensions introduced by downtiling. The
logical rank r is retained separately. Scalar/control streams are not
downtiled and use R = r. With the current two-dimensional tensor downtiler,
R = r + 2. One mask covers data through st >= R - 1. A boundary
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
short segment can leave unused frames in its final page. In particular, a
scalar rank-1 item occupies one page in each selected bucket. Multihot fanout k
requires k payload stores for each physical input tile. Local storage, neighbor
storage, and off-chip storage use the existing allocation/read/retirement paths.

## Neighbor link ordering (issue #72)

The PMU mesh carries page-link updates separately from payloads on the buffered
PMU NoC. A `NEXT_SET` update can overtake the predecessor page's final store.
That store publishes `NEXT_NONE` for an item ending, so applying the update
early loses the successor and truncates the bucket even though every payload
was stored. The direct two-PMU test connection hid this ordering; the neighbor
fixture now includes the then-production NoC's 16-entry bus and 8-entry
destination queues. Production now routes the NoC over a mesh; the fixture keeps
the bus, whose deep shared queue maximises the reordering window.

A one-bit completion table per on-chip set now holds incoming remote link
updates until the predecessor page's final store commits. A local page grant
clears the bit, so recycled pages cannot inherit completion. An evicted page
is already complete and does not need to wait. Updates stay in the incoming
mesh FIFO while waiting, leaving the store/link queue free to drain payloads.
Shuffle retirement also checks that a terminal link matches the recorded
bucket tail and reports a fatal error if the chain ends prematurely.

The `row_spill_b4/b8/b12/b16` fixtures use issue #72's seed-42 routing masks,
128 physical tiles per row, and distinct payloads. Additional fixtures cover
independent input/output stalls and singleton pages in the head-link bank.
Every case checks payload order, both stop levels, masks, end tokens and a
second configuration/run cycle. Run them with the buffered neighbor topology:

```sh
make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleNeighborTest
python3 test/run_shuffle_tests.py --neighbor --output build/shuffle-neighbor-tests
```

Validation on main `88ead75b` plus this repair: the buffered baseline passes
batch 4 and fails batches 8/12/16 at output 1407/1919/2431 respectively, with
an unexpected `st=3` where the oracle requires `st=2`. The repaired model
passes all 57 neighbor Shuffle cases, each with two configuration/run cycles;
the row cases deliver 1024/2048/3072/4096 data tiles plus four bucket masks.
Resident fanout 1/2/4 store rates are 1.008/0.948/0.946 copies per cycle and
read rates are 1.008/0.981/0.966 flits per cycle, above the 0.90 floors.
The 23 functional-model tests pass. `mkPMUNeighborOffchipReplayTest` also
passes all 4256 outputs, zero payload mismatches, and its end token. The
Shuffle compile has the same 16 disabled out-of-bounds store variants as
the baseline, with no newly disabled rules.

Local logs and source/binary fingerprints are in
`build/issue72-buffered-baseline`, `build/issue72-fixed-neighbor`, and
`build/issue72-neighbor-offchip-replay.log`. These are isolated Bluesim
checks with the buffered PMU transport; the full compiler/DAM flow from the
issue was not rerun.

## Verification commands

Functional model, including randomized downtiling equivalence:

```sh
python3 -m unittest discover -s test/golden_model -p 'test_pmu_shuffle_model.py' -v
```

File-driven hardware checks (run from elasticy/):

```sh
make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleTest
python3 test/run_shuffle_tests.py
python3 test/run_shuffle_invalid_tests.py
make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleNeighborTest
python3 test/run_shuffle_tests.py --neighbor --output build/shuffle-neighbor-tests
make b_compile b_link TOPFILE=test/PMUShuffleTest.bsv TOPMODULE=mkPMUShuffleWrapperTest
python3 test/run_shuffle_tests.py --wrapper --output build/shuffle-wrapper-tests
```

Fabric-harness and comparison unit tests (run from `elasticy/test/`):

```sh
python3 -m unittest test_dam_shuffle test_compare_membench -v
```

The hardware checks compare payload order, physical stops, logical stops,
bucket masks, mask-before-data ordering, and both trailing end tokens. Each simulation has private fixture files. They include
bucket indices 0/63/64/127, all 128 buckets, repeated regions, randomized masks,
independent input/output gaps, long streams requiring spill, and index offsets
1/64/128/383 whose expected output is byte-identical to the zero-offset fixture
it mirrors. Timing records separate input, duplicated stores, and output flits
per cycle. These commands
describe the verification harness; passing results must be recorded separately.

The wrapper fixture uses the same pipeline FIFOs as the production PMU stage.
This matters for commit handshakes: replacing them with ordinary FIFOs can
schedule an upstream enqueue ahead of, and in conflict with, retirement of a
beat already accepted by the PMU. The logical_tile_masks case changes the mask
at each logical tile while splitting each tile into six physical beats, with
independent input and output stalls. The spec fixture covers masks held across
multiple logical tiles in a rank-2 segment.

Cases include empty streams, dropped items and segments, two complete
configuration/run cycles per case, the spec example, independent backpressure,
asserted spill, and index-offset cases. Case counts are derived from
`run_shuffle_tests.cases()` rather than
hardcoded, so the harness and the assessment entry point track new fixtures.
Resident fanout-1/2/4 cases require at least 0.90 destination copies per store
cycle and 0.90 output flits per read cycle, and assert that no spill occurred. Input
throughput alone is not the replication efficiency: fanout k requires k
destination copies per accepted input. Results and source/binary fingerprints
are written to the selected output directory.

## Existing-mode throughput gate

For new issue #33 assessments, use only **4×4 DAM chiplets with `GRID_N=1`**,
including shuffle. The reproducible combined entry point is
`python3 test/run_throughput_assessment.py --work /tmp/pmu-assessment-FRESH --tag FRESH`
(run from `elasticy/`). It runs 104 existing-mode cases and every fabric shuffle
case (46 as of the index-offset change). See
`membench_results/gh18/throughput-assessment/README.md` for the test source/sink
adapter, correctness limits, and interpretation of timing windows.
The isolated test commands above remain historical/unit-test utilities; their
timings are not the current assessment baseline.

The historical pre-shuffle reference is the solid "Current verified" curves in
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

## Index-offset validation (2026-09-16)

- The 19 shuffle-model tests pass, including randomized equivalence between a
  mask stream and the same stream shifted by a shared offset, under downtiling.
- The six fabric-harness tests and four comparison tests pass; the offset
  reaches the real `Tag_Shuffle` instruction encoding.
- `mkPMUShuffleWrapperTest` and `mkPMUShuffleTest` each passed all 46 cases,
  checking payloads, physical stops, logical stops and end tokens.
- Resident throughput is unchanged. The wrapper build reported 0.992/0.941/0.945
  destination copies per store cycle and 1.008/0.988/0.979 output flits per read
  cycle, matching the pre-offset main measurements exactly; the direct build
  reported 1.008/0.948/0.946 and 1.008/0.988/0.979.
- Each offset fixture matched its zero-offset mirror cycle for cycle on both
  builds: offset_spec_1/64/128 and spec at 963 cycles on the wrapper and 960 on
  the direct build, offset_logical_tile_masks and logical_tile_masks at 1019 and
  1033 respectively. The offset costs no cycles.
- Not run: the full-fabric DAM sweep. The archived `shuffle-dam-2026-09-16`
  results predate the offset fixtures and hold 40 cases, so `--revalidate-only`
  against them reports the six new cases as missing. A fresh
  `run_throughput_assessment.py` run is still needed to cover the offset on the
  4x4 GRID_N=1 fabric and to re-record the assessment plots.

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

## Step-perf stream-contract extension validation (2026-09-16)

Both the direct and production-wrapper Bluesim suites passed all 45 cases
(two configuration/run cycles per
case), including scalar rank-1/rank-2 streams without downtiling, zero-mask
drops, moved group endings, empty streams, all 128
buckets, independent mask/data stalls and off-chip spill. Both fixtures rejected all eight malformed
stream cases: empty groups, mismatched index stops, incomplete
items, missing indices, unclosed groups with retained or only dropped items,
stop overflow and masks above the configured bucket count. The 17 functional
model tests and the ordinary-mode replay-order regression (768 outputs) also
passed.

Direct resident fanout 1/2/4 measured 1.008/0.948/0.946 destination copies per
store cycle and 1.008/0.981/0.966 output flits per read cycle. The production
wrapper measured 0.992/0.941/0.945 copies per store cycle and
1.008/0.981/0.968 output flits per read cycle. All exceed the existing 0.90 floors
without spill. Results and source/binary fingerprints are under
`build/shuffle-step-perf-direct` and `build/shuffle-step-perf-wrapper`; invalid
fixtures are under `build/shuffle-invalid` and `build/shuffle-invalid-wrapper`.
This extension's validation did not rerun the neighbor topology or the full
historical ordinary-mode throughput matrix described above.

## Combined index-offset validation (2026-09-17)

After merging main `5f29ef98`, both direct and production-wrapper Bluesim
suites passed all 51 cases and rejected all nine malformed cases. The 23
functional model tests passed. Offset fixtures cover 1, 64, 128 and 383,
ignored out-of-window bits, local one-hot outputs and selectors spanning
multiple physical tiles. Results and binary fingerprints are under
`build/shuffle-merge-direct` and `build/shuffle-merge-wrapper`.
The compiler's offset-zero configuration regression and encoding of all 35
Mixtral packed configs also passed. The full-fabric MoE/Mixtral runs recorded
in the migration notes predate this merge.

## Integer routing arithmetic

Routing uses dedicated `MUL_CONST_U64`, `TO_CONST_U64` and `ADD_U64` opcodes.
Scalar values occupy the low 64 payload bits; arithmetic wraps at 64 bits and
clears the remaining tile bits. `UnaryMapConfig.constant` holds a raw unsigned
16-bit immediate for these metadata operations. UnaryMap retains that immediate
across input beats and preserves stop tokens and message IDs. Tensor ALU stubs
retain their existing behavior; tensor immediate opcodes do not use this path.

`MetadataArithmeticTest` passed eight real Bluesim cases covering configured
integer multiplication/constants, wrapping addition/multiplication, high-bit
clearing, and unchanged tensor stubs. `ShuffleMaskConversionTest` passed all
128 bucket round trips after these additions.

```sh
make b_compile b_link TOPFILE=test/MetadataArithmeticTest.bsv TOPMODULE=mkMetadataArithmeticTest
build/bin/mkMetadataArithmeticTest_b_sim
make b_compile b_link TOPFILE=test/ShuffleMaskConversionTest.bsv TOPMODULE=mkShuffleMaskConversionTest
build/bin/mkShuffleMaskConversionTest_b_sim
```
