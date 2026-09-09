# Decode: shard-private ownership and floating shared groups

## Latest: shared bases and resource-aware packing fit GRID_N=2

The B16/S2048/D128 example now compiles, places, and generates configurations on
2x2 chiplets with `GRID_N=2`. This supersedes the earlier capacity failures below.

- Cache bases are shared once per sequence lane, outside shard ownership:
  eight sources become two. If empty-lane scratch indices differ because K/V
  backing allocations differ, the builder retains distinct sources for those
  different indices. Each shard still has its own KV reader and GEMVs.
- Metadata folding can combine two metadata-only groups, without requiring an
  active compute/IO/buffer host. It retains execution-context, owner, slot and
  exact port-lane checks; whole-donor merges guarantee progress.
- After port-safe packing, chiplet mode rebalances flexible metadata/elementwise
  groups off overloaded tile pools onto compatible spare pools. Counts use the
  configured fabric, per context and per owner. Group membership and graph
  operations are unchanged; real slots and lanes must fit the alternate
  template. No read, GEMV, or buffer is retyped. Phase reservations remain the
  phase planner's responsibility, not an assumed packing guarantee.
- In this graph, folding removes three additional groups and rebalancing
  retypes seven groups. Sharing alone was insufficient: it produced an
  attention demand of 25 IO / 24 CU / 32 PMU / 8 MMU including boundary costs.

The successful run uses these phases (counts include carry-over reservations):

| Contexts | IO | CU | PMU | MMU |
| --- | ---: | ---: | ---: | ---: |
| 7: input | 3 | 0 | 3 | 0 |
| 8: attention + KV | 24 | 16 | 39 | 8 |
| 12, 9: merge + output | 5 | 3 | 6 | 0 |
| Fabric capacity | 24 | 16 | 40 | 16 |

All four shards remain concurrent in context 8. Six boundary PMUs were added;
three PMUs carry into attention and six into the epilogue. Attention's 84 native
groups comprise 54 owned and 30 floating groups. An independent placement-JSON
audit checked type compatibility, unique positions per phase, owner colocation,
and all four owners on distinct chiplets. Headroom is very tight; this is not a
promise that larger/different graphs or context choices fit.

Verification: 45 Python sequence/decode tests (including numerical output and
cache writeback) passed; 48 Rust chiplet/packing regression tests passed, with
one existing benchmark ignored. No Bluesim/Verilog runtime verification was
performed. Placement success does not establish phased hardware execution
correctness or a runtime speedup.
The existing 1024-cubed spatial GEMM also passed compilation, placement and
codegen on 4x4 `GRID_N=1` chiplets with zero annealing iterations as a packing
regression (`example/out/gemm_chiplet_packing_regression_20260909`).

```bash
HWSIM_CHIPLET_ANNEAL_MODE=two_stage HWSIM_PLACER_SEED=2 HWSIM_ANNEAL_SECS=30 \
python3.11 scripts/run_flow.py decode_chiplet_b16_s2048_d128 -cp \
  --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 2 \
  --out-dir example/out/kv_chiplet_packed_n2_20260909
```

Viewer: `example/out/kv_chiplet_packed_n2_20260909/hwsim/placement.html`.
The run directory retains `run_flow.log`, generated code and per-phase placement
JSON. Select the attention phase to see all four shard-private KV/GEMV chains.

## Earlier ownership-only changes

The sequence/K/V-parallel decode builder no longer tags the entire graph or
entire sequence lanes. With `chiplet_domain` set, ownership is limited to the
shard-private cache read/write chains and QK/PV GEMVs (including their local
formatting and repeat helpers). The cache-write address/append pattern stays
colocated so compiler contraction remains supported.

Shared Q/K/V sources and dispatch, sequence-length/offset distribution,
cross-shard sums, exponential/denominator computation, normalization, final
reassembly and output store are unowned. Caller-supplied input annotations are
not overwritten. Group IDs still identify execution contexts, not chiplets.

Broadcast inference only gives a new broadcast an owner when its producer and
all consumers have the same explicit owner. Existing broadcasts are preserved,
including the shard-private cache-write taps.

## Verification (2026-09-09)

The measurements in this section used the original single-context pilot, before
the execution-context restoration described below. The current example has
multiple execution contexts, so rerunning the command uses the restored groups.

- 42 sequence/decode tests passed, including functional execution against Torch
  and cache-writeback checks for batch 16, sequence 2048, head dimension 128.
- 80 additional linear/chiplet/flow tests passed.
- The example still builds 168 Python operators: 112 owned and 56 floating.
  With `chiplet_domain=None`, all 168 remain unowned.
- Full compilation, placement and configuration generation succeeded on a
  2x2-chiplet fabric with `GRID_N=3`, using normal metadata packing. The previous
  blanket-owned decode attempt required `GRID_N=4` and disabled metadata merge.
- The new packed graph has 92 groups: 60 owned and 32 floating. The four owners
  occupy four distinct chiplets. The floating groups span all four chiplets,
  and 26 changed chiplets between the initial and final placement.
- An independent audit checked unique physical locations, tile-type
  compatibility, owner colocation/separation, and directed XY link metrics.
  The `GRID_N=3` run has peak channel overlap count 3, total excess channel
  overlap 162, and channel-weighted wirelength 665.
- A second full compile/place run on `GRID_N=4` also succeeded with normal
  metadata packing and the same 60 owned / 32 floating groups. Independent XY
  metrics were peak 3, excess overlap 142, wirelength 826. The prior all-owned
  `GRID_N=4` run had 3 / 45 / 523, but also used a different packing policy
  (`HWSIM_NO_META_MERGE=1`) and 103 groups. This is not a controlled comparison
  isolating ownership, and no congestion improvement is claimed.
  Its viewer is `example/out/kv_chiplet_floating_n4_20260909/hwsim/placement.html`.

No DFSIM or hardware simulation was run for this ownership change; numerical
verification uses the functional step-perf simulator. These are placement
results, not a measured runtime improvement.

## Reproduce the smaller placement

```bash
HWSIM_CHIPLET_ANNEAL_MODE=two_stage HWSIM_PLACER_SEED=2 HWSIM_ANNEAL_SECS=30 \
python3.11 scripts/run_flow.py decode_chiplet_b16_s2048_d128 -cp \
  --chiplets --chiplet-grid-x 2 --chiplet-grid-y 2 --chiplet-grid-n 3 \
  --out-dir example/out/kv_chiplet_floating_20260909
```

Viewer: `example/out/kv_chiplet_floating_20260909/hwsim/placement.html`.
The adjacent placement JSON and `run_flow.log` contain the placement and log.
Wall-clock annealing is not bit-reproducible.

## Search limitation exposed by floating reductions

Unlike spatial GEMM, this decode graph has no direct cross-owner edges after
shared reductions become unowned. The current shard-only coarse objective is
therefore `(0,0,0)`: it cannot distinguish shard arrangements via those floating
intermediates. Physical refinement still scores every connection and permits
unowned groups to move between chiplets, while keeping the selected owner
chiplets fixed. Better coarse guidance for paths through shared operators is a
separate annealer improvement, not part of this annotation change.

## Restored execution contexts

The pilot now explicitly passes the dynamic layer's execution groups instead of
defaulting everything to zero. The current dynamic driver uses **the same value
8** for `BUILD_STATIC_LOAD`, `BUILD_STATIC_KCACHE`, `BUILD_STATIC_VCACHE`, and
`BUILD_STATIC_ATTN`; these names are not four distinct execution contexts.
The standalone Q/K/V input sources use upstream context 7, attention/cache use
8, the sequence-TP merge epilogue uses merge context 12, and final output
formatting/store use output context 9. These tags do not change shard ownership.

The four-context regression and all three numerical/writeback tests passed,
including B16/S2048/D128. The compiler derives the order `7 -> 8 -> 12 -> 9`.
On the 2x2 `GRID_N=2` fabric, context 8 alone (including phase-boundary costs)
needs 31 IO, 20 CU, 32 PMU and 8 MMU, whereas capacity is 24 IO, 16 CU, 40 PMU
and 16 MMU. Phased planning therefore still rejects this case: context 8 is
indivisible to the current phase planner.

Logs are in `example/out/kv_chiplet_grouped_n2_20260909/run_flow.log`.
Use the command above with `--out-dir example/out/kv_chiplet_grouped_n3_20260909`
for the grouped `GRID_N=3` placement.

The grouped `GRID_N=3` run completed placement and code generation successfully
in two phases: contexts `[7, 8]`, then `[12, 9]`. Four boundary PMUs were inserted;
the second phase reserves six carry-over PMUs. Its phase-selectable viewer is
`example/out/kv_chiplet_grouped_n3_20260909/hwsim/placement.html`.

Context 8's 31 IO tiles break down into eight KV readers, four KV writers,
eleven metadata SelectGen sources (eight cache-base streams, two lane-length
streams, one offset stream), and eight metadata-only routing/formatting groups.
The last category uses IO tiles for their Meta slots; the current packing
fallback chooses a small compatible template without checking fabric-wide
resource balance. The three Q/K/V input address readers belong to context 7,
so they are not included in 31 (the combined first phase uses 34 IO tiles).
