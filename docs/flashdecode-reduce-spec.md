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

m, mass, numerator = Reduce.from_body(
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
| Output | One ordered prefix stream by default | Final tuple over the innermost rank axes |
| Count | Explicit counter | Static extent or explicit counter |
| Reordering | Explicit C>1 requests strided prefixes | Requires declared associativity and commutativity for interleaving |

Both operators use `from_body(graph, inputs, body, init, ...)`. The original
Scan constructor still translates its fold functions into an iteration.
Regenerate old protobufs using the pinned schema and frontend. Scan field
17 remains reserved. The new optional `chunk_factor` uses Scan field 20 and
Reduce field 8.

## Automatic scheduling and explicit factors

```python
def add(g, states, elements):
    return BinaryMap(g, states[0], elements[0], map_fn.Add(), False, 256)

prefix = Scan.from_body(g, (x,), add, init=0, ctr=ctr)
striped = Scan.from_body(g, (x,), add, init=0, ctr=ctr, chunk_factor=2)

total, = Reduce.from_body(g, (x,), add, init=0, commutative=True)
forced, = Reduce.from_body(g, (x,), add, init=0, commutative=True, chunk_factor=2)
```

Omit `chunk_factor` or pass `None` to leave the field unset. A value of 1
selects a single logical context. Physical state tiles still fold separately.
For a positive static length N and explicit C > 1, each context receives N/C
steps. Use the original length at the call site. C must divide N and the
largest field must fit in 255 physical contexts after folding.

| Input [1, 2, 3, 4] | Inclusive Scan | Reduce with addition |
| --- | --- | --- |
| Automatic | [1, 3, 6, 10] | 10 |
| C = 1 | [1, 3, 6, 10] | 10 |
| C = 2 | [1, 2, 4, 6] | 10 |

An explicit Scan factor requests independent strided prefixes. Element i
advances prefix i mod C. Automatic Scan preserves a single ordered prefix.
Reduce recombines its partials, so it only accepts C > 1 for a commutative
body with a static extent and no external counter. Runtime lengths have no
padding or equal-trip-count guarantee.

## Where scheduling happens

The compiler selects a divisor of the static block count subject to context
and feedback storage limits. With C > 1, block i updates context i mod C,
then a serial epilogue merges the C partials using the same body. Explicit
runtime counters and order-sensitive reductions use C = 1. KV padding
alignment in the attention builder does not select C.

The scheduler scores the recurrence as `N × max(Tff, L/C)`. For C > 1 it adds
`17 + C × max(L, 2F)` cycles because each serial merge depends on its predecessor.
F is the largest physical tile count of a state field. Tff estimates the
feed-forward interval and defaults to F. L estimates the feedback round trip
at 17 cycles without a carry buffer or 21 with one. Ties favor the smaller C.
A direct single-tile add or max can use Accum, so Auto keeps C=1 in those cases.
Explicit factors take precedence.

At C = 1, a static single-field add or single-tile max can lower to Accum.
The coupled FlashDecode body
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

Run from the root of a checkout with initialized submodules, the pinned
Python bindings generated and the project environment active.

```sh
export PYTHONPATH="$PWD/step_tl/src:$PWD/step_tl/src/proto:$PWD/step_tl:$PWD/example:$PWD/scripts:$PWD/tests"
(cd compiler && cargo build --release --bin pnr && cargo test --release --test flashdecode_reduce_bench --test scan_feedback)
export PNR="$PWD/compiler/target/release/pnr"
python -m pytest -q --import-mode=importlib step_tl/tests/test_iteration_body.py tests/test_reduce_flash_decode.py
python -m pytest -q tests/test_gpt_oss_flashdecode.py -k only_local_blocks
python scripts/benchmark_reductions.py --compile-only
```

### Placed Bluesim

```sh
export BSC="$(command -v fastbsc)"
export DAM_BUILD_JOBS=8
python scripts/benchmark_reductions.py --output /tmp/reduce-auto
for c in 2 4 8 16; do
    python scripts/benchmark_reductions.py --chunk-factor "$c" --output "/tmp/reduce-$c" \
        --case sum --case max --case prod --case sum+max --case flash --case scan
done
```

Each case exports a fresh STeP protobuf, runs PnR with 500 annealing iterations,
encodes `PackedConfigs.bsv` and runs the DAM Bluesim backend. The output has
a `summary.json` plus per-case PnR logs and hardware reports. A timeout is a
failure. The runner requires hardware completion and a quiet suffix before
recording execution cycles.

The static cases use eight invocations of 32 steps with 16×16 tiles on
`monolithic-n2-1x1`. The `-ordered` controls pin C = 1. The sum+max case
combines two independent fields and consumes both. Flash starts with scores
and V and ends at normalization. The masked fixture on `monolithic-n4-1x1`
uses Q/K/V and cache streams, two heads, width 16 and lengths 1, 17 and 33.

Timing uses ordinary links, legacy transport, 4-bit simulation scalars,
mock tensor reads/writes and real generator metadata. Native Bluesim model
code uses global `-O0` with no per-source overrides. The DAM compiler wrapper
splits the generated C++ schedule, so the script sets
`BSC_SPLIT_MODEL_PARTS=1` for fastbsc. A checkout without spaces works with
the parallel BSV Makefile. The runner selects the serial BSV dependency
pass by default when the checkout path contains spaces.

These are control and transport measurements. Numerical checks use the
traced STeP maps against dense attention and separate Rust dataflow tests.
The standalone step_perf simulator requires its own parser migration.

### Placed Bluesim execution cycles

Each static case runs eight invocations of 32 steps with 16×16 tiles on
`monolithic-n2-1x1`. Auto is a separate run with the field absent.
The last column reports the compiler's choice and the measured cycles.

| Operation | C=1 | C=2 | C=4 | C=8 | C=16 | Auto (C / cycles) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Sum | 1,440 | 3,072 | 1,644 | 1,582 | 2,868 | 1 / 1,440 |
| Max | 1,422 | 3,072 | 1,644 | 1,582 | 2,868 | 1 / 1,422 |
| Product | 5,460 | 3,072 | 1,644 | 1,582 | 2,868 | 4 / 1,644 |
| Sum and max | 6,319 | 3,826 | 2,765 | 4,092 | 6,868 | 4 / 2,765 |
| Local FlashDecode | 6,477 | 4,035 | 3,009 | 4,336 | 7,134 | 4 / 3,009 |
| Add Scan | 5,460 | 3,740 | 2,462 | 1,827 | 1,588 | 1 / 5,460 |

The local FlashDecode case starts with scores and V and ends at normalization.
The revised model selects C=4, giving a 2.15× speedup over C=1 and 2.37×
over the previous choice of C=16 on the same corrected hardware. The compiler
reserves three PMU feedback loops. The number of consumed final ports rises
from two at C=1 to five with the serial merge. Product still benefits from
an explicit C=8, which saves 62 cycles over Auto.

For Scan, C>1 computes independent strided prefixes and changes the result.
Only C=1 and Auto compute a single ordered prefix in this table.

The separate masked Q/K/V test on `monolithic-n4-1x1` completed in **2,572
cycles** with 29 instructions, cache traffic, two heads of width 16 and
runtime lengths 1, 17 and 33. It kept C=1 and emitted two final streams.
Its graph, workload and fabric differ from the static table.
