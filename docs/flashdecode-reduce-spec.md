# FlashDecode with a local tuple reduction

Each KV shard summarizes its blocks with one temporal `Reduce`. The output is
a triple of streams, one record per invocation. A separate STeP graph merges
shards and divides the numerator by the mass once at the root.

## Local block and iteration body

For scores S and values V, the feed-forward maps compute row maxima m,
weights W = exp(S − m), mass l = rowsum(W), and numerator O = WV. Masking
happens before the fold. A fully masked block uses a finite FP32 minimum
for m so that the exponential weights are zero even for empty shards.

```python
from step_py.ops import Reduce
from step_py.kernels.online_softmax import SOFTMAX_INIT, softmax_merge

m, mass, numerator = Reduce(
    graph, (block_max, block_mass, block_numerator),
    softmax_merge, SOFTMAX_INIT, ctr=block_count, commutative=True,
)
```

The callback receives a graph and two tuples of local stream arguments.
For partials a and b it builds ordinary unary and binary maps.

- M = max(a.m, b.m)
- A = exp(a.m − M) and B = exp(b.m − M)
- Return (M, A a.l + B b.l, A a.O + B b.O)

The identity is (lowest finite FP32, 0, 0). Associativity and commutativity
describe the mathematical operation. Floating-point rounding can change with
the order of evaluation. Spatial tree and linear merges use the same
`merge_partials` function with the destination's placement and group.

## Scan and Reduce in step_perf_ir

Both operators embed an `Iteration`. Its `body_ops` are ordinary `Operation`
messages with locally scoped IDs. Each input binds an outer operation and port
to an `IterationBodyArg`. Each state binds an initializer and two local IDs
for the previous and next value. The Rust importer resolves these references
in a separate scope. Current bodies support unary and binary maps.

| Property | Scan | Reduce |
| --- | --- | --- |
| State | One tile, one or two streamed operands | One state per aligned input |
| Output | Prefix stream with ordered updates | Final tuple over the innermost rank axes |
| Count | Explicit counter | Static extent or explicit counter |
| Reordering | Preserves order | Requires declared associativity and commutativity for interleaving |

`Scan.from_body` accepts a graph callback. The short Scan constructor builds
the same body from its map functions. Regenerate old Scan protobufs with
the pinned schema and frontend. The old chunk setting has no wire equivalent.

## Where scheduling happens

The compiler selects a divisor of the static block count subject to context
and feedback storage limits. With C > 1, block i updates context i mod C,
then a serial epilogue merges the C partials using the same body. Explicit
runtime counters and order-sensitive reductions use C = 1. KV padding
alignment in the attention builder does not select C.

Single-field add or max can lower to Accum. The coupled FlashDecode body
uses Select feedback rings, maps, broadcasts and optional carry buffers.
A consumed final port uses emit_final. An unused maximum still participates
in the recurrence. Local final results need no TakeLast filter.

## Spatial composition

Topology and routing stay in the attention builder. Tree pairs partials
by level. Linear merges neighboring partials in sequence. Gather routes
records to the accumulator and uses the existing ordered Scan graph with
fixed-count selection. None adds a Reduce node. A four-shard attention
graph exports four local reductions for all three choices. The GPT-OSS
layer wrapper exposes tree and linear. The attention kernel also exposes gather.

## Verification

Run the following from the project root with the pinned Python bindings
generated and the project environment active.

```sh
(cd compiler && cargo test --test flashdecode_reduce_bench --test scan_feedback)
PNR="$PWD/compiler/target/debug/pnr" python -m pytest -q tests/test_reduce_flash_decode.py
python -m pytest -q tests/test_gpt_oss_flashdecode.py -k only_local_blocks
```

The Python checks cover serialized graph structure, the local map body
against dense attention, and generation of PackedConfigs.bsv. Rust tests
exercise lowering and synthetic dataflow fixtures. These checks do not
measure full-kernel throughput or establish end-to-end RTL accuracy.
