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

The two lowering paths share `rewrites/iteration.rs`. It connects arguments,
maps, broadcasts and result ports using graph edges and tile shapes. Scan
exposes aligned pre- and post-fold taps. Reduce feeds each result back and
requests the final state. The online softmax formula and its field order
live in the STeP kernel. Neither the downtiler nor Select interprets them.

With `HWSIM_SCAN_TRAFFIC`, packing and placement infer the relevant context
IDs from Select nodes. Set `HWSIM_SCAN_CONTEXTS` to a comma-separated list
to select specific contexts for a partial trace.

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

Auto minimizes **steady-state initiation interval (II)** in cycles per
logical input step. For each legal divisor C of the static length N, the
compiler models three stages that can work on different invocations at once.

| Stage | Cycles per logical step |
| --- | --- |
| Feed-forward producer | Tff, defaulting to the largest state tile count F |
| Local feedback | L / C |
| Serial merge | 0 at C=1, otherwise C × max(L, 2F) / N |

The score is the **maximum** of these three intervals. The compiler visits
divisors in ascending order, keeps the smaller C on ties and stops when the
score reaches Tff. With a one-cycle producer, the first feasible II=1 wins.
The model uses L=17 cycles without a carry buffer or 21 with one. It uses
the body round trip as a proxy for the dependent merge and excludes one-time
fill and drain costs. A direct single-tile add or max can use Accum, so Auto
keeps C=1 in those cases. Explicit factors take precedence.

PnR prints `estimated_ii_cycles_per_step` for modeled choices. This estimate
precedes placement. In particular it cannot see contention on the eventual
physical links. The former additive model preferred C=16 at N=1,024 with
F=1 and buffered feedback. The new scores at C=16, 32 and 64 are 1.3125,
1 and 1.3125 cycles per step respectively, so Auto selects C=32.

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
python scripts/benchmark_reductions.py --case sum+max+max+sum --chunk-factor 4 \
    --ii-window 2 7 --output /tmp/reduce-four
python scripts/benchmark_reductions.py --case sum+max+max+sum --steps 256 \
    --ii-window 2 7 --output /tmp/reduce-four-auto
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
combines two independent fields and consumes both. The optional
`sum+max+max+sum` case reduces four streams and adds all four final tiles,
so every field has a consumer. Flash starts with scores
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

### Four-field reduction without attention

The optional `sum+max+max+sum` fixture consumes four independent input streams
and adds the four final tiles. Both runs placed four PMU recurrences and
used eight Select final ports across the local and merge stages. The table
uses eight invocations, measures input spacing over the middle half of each
of invocations 2–7 and measures output spacing between results 2 and 7.

| Steps | Schedule | Input cycles per step | Cycles per output | Total execution cycles | Quiet cycles |
| ---: | --- | ---: | ---: | ---: | ---: |
| 32 | Explicit C=4 | 5.365 | 176.0 | 2,765 | 32 |
| 256 | Auto C=16 | 1.637 | 860.8 | 8,413 | 272 |

These runs check placement, tile counts, timing and completion with mock
tensor I/O. They do not compare numerical outputs. The two rows have
different lengths and cannot isolate the effect of C.

### Native exponential in UnaryMap

The existing STeP `Exp` function and `EXP_BF16` opcode now survive from the
parser through placement and instruction encoding. SiLU decomposition uses
the same path. Only Softplus still expands to a polynomial. No wire fields
or opcode numbers changed.

The [BF16 datapath](https://github.com/const-antin/elasticy-chiplet/blob/feat/flashdecode-reduce/hardware/src/SCU/BF16Exp.bsv)
splits x × log₂(e) into an integer exponent and a fraction. It interpolates
between 256 power-of-two segments and rounds the result to BF16, including
subnormals. The [ALU](https://github.com/const-antin/elasticy-chiplet/blob/feat/flashdecode-reduce/hardware/src/SCU/ALU.bsv)
applies this operation to all 256 lanes of a full tile. The Rust fabric model
interprets the low 16 bits of each lane as BF16.

The [UnaryMap test](https://github.com/const-antin/elasticy-chiplet/blob/feat/flashdecode-reduce/tests/test_unary_exp.py)
checked all 65,536 bit patterns against a double-precision reference in
Bluesim. It observed one 16×16 tile per cycle across 256 consecutive tiles
and checked both stop levels and the stream ID. The shared ALU also compiled
to Verilog with `RTL_FREEZE`. This combinational implementation has no
measured area or post-synthesis clock frequency.

### FlashDecode with native EXP_BF16

The local fixture consumes precomputed scores and V, reduces KV blocks,
merges partials and normalizes one output tile. Each interleaved configuration
contains five `EXP_BF16` maps. The compiler emits three at C=1.
With Auto at N=1,024 the graph drops from 43 maps to 28. The busiest directed
XY link carries 8,320 data flits for 4,096 blocks, down from 12,288.
This load alone rules out one block per cycle on the measured placement.

**At N=1,024 the output interval falls from 3,070 to 2,576.5 cycles per
invocation, a 19.2% throughput increase.** At N=256 the interval falls from
767.25 to 704 cycles, an increase of 9.0% in throughput. The Auto factors
are unchanged. Both comparisons use the same windows and simulation settings.

| Blocks | C | Local II | Cycles per output | Output II per block | Batch cycles |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 32 | **4 (Auto)** | 5.000 | 176 | 5.500 | 2,981 |
| 256 | 4 | 5.000 | 1,280 | 5.000 | 11,772 |
| 256 | 8 | 3.000 | 768 | 3.000 | 7,837 |
| 256 | **16 (Auto)** | 2.522–2.525 | 704 | 2.750 | 7,717 |
| 256 | 32 | 2.323–4.620 | 1,408 | 5.500 | 13,349 |
| 1,024 | 8 | 3.000 | 3,072 | 3.000 | 13,981 |
| 1,024 | 16 | 2.514–2.515 | 2,576 | 2.516 | 12,358 |
| 1,024 | **32 (Auto)** | 2.517 | 2,576.5 | 2.516 | 13,069 |
| 1,024 | 64 | 2.520–2.521 | 3,756 | 3.668 | 18,097 |

At N=1,024, C=16 matches Auto C=32 within half a cycle per output
and finishes this batch 711 cycles sooner. C=8 needs 3 cycles per block.
The model still predicts 1 cycle per block for C=32 before placement.
Its score omits contention on the routed links. At N=256 the fastest
measured setting is Auto C=16.

Local II is the range of the three feedback ports' mean cycles per update
over the central half of the blocks in interior invocations. Output II is
the mean gap between normalized results divided by N. The windows span
invocations 3–7 of eight at N=32 and 256, and 2–4 of four at N=1,024.
The short 32-block run samples a buffered transient and cannot establish
the sustained output rate over many invocations.

Timing uses the cached four-bit Bluesim transport model with mock tensor
I/O and real generator metadata. Its generated ALU Verilog matches the
current four-bit build apart from the generation date. The separate 16-bit
test above checks arithmetic. These results do not measure a full decoder
or physical clock speed.

### Strided Scans followed by Reduce

**At 1,024 blocks the best tuple schedule delivers 25% more outputs per cycle
than the best Scan schedule in this sweep.** Tuple C=16 takes 2,576 cycles
per output and Auto C=32 takes 2,576.5. Scans are fastest at C=8 with
3,218.5 cycles. At 256 blocks Scans win at fixed C=32, but the shortest
interval across both variants is 704 cycles with tuple C=16.

Each cell shows **tuple / Scans** with the same fabric, native Exp,
tensor shapes and measurement windows as above. Link load counts data
flits per KV block on the busiest directed XY hop.

| Blocks | C | Local II | Cycles per output | Output II per block | Link load |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 32 | 4 | 5.000 / 5.000 | 176 / 160 | 5.500 / 5.000 | 2.125 / 3.000 |
| 256 | 4 | 5.000 / 5.000 | 1,280 / 1,280 | 5.000 / 5.000 | 2.016 / 3.000 |
| 256 | 8 | 3.000 / 3.000–3.065 | 768 / 774.75 | 3.000 / 3.026 | 2.031 / 3.000 |
| 256 | 16 | 2.522–2.525 / 3.259–3.697 | 704 / 912 | 2.750 / 3.562 | 2.062 / 3.000 |
| 256 | 32 | 2.323–4.620 / 3.227–3.703 | 1,408 / 1,172 | 5.500 / 4.578 | 2.125 / 3.000 |
| 1,024 | 8 | 3.000 / 3.140–3.148 | 3,072 / 3,218.5 | 3.000 / 3.143 | 2.008 / 3.000 |
| 1,024 | 16 | 2.514–2.515 / 3.117–3.135 | 2,576 / 3,308 | 2.516 / 3.230 | 2.016 / 3.000 |
| 1,024 | 32 | 2.517 / 3.117–3.135 | 2,576.5 / 3,584 | 2.516 / 3.500 | 2.031 / 3.000 |
| 1,024 | 64 | 2.520–2.521 / 3.117–3.135 | 3,756 / 4,116 | 3.668 / 4.020 | 2.062 / 3.000 |

At 1,024 blocks and C=32, three Scan streams share (3,3) → (3,2).
They send 12,288 data flits for 4,096 blocks. That hop alone needs at
least three cycles per block at one flit per cycle. The busiest tuple
hop (0,3) → (1,3) carries 8,320 flits. Increasing C from 16 to 64 barely
changes local Scan II while the output gap grows from 3,308 to 4,116 cycles.

The traced STeP maps match dense attention in FP32 and FP64, including
fully masked contexts with valid blocks elsewhere. Bluesim traces confirm
N updates per local loop and C updates per merge field per request on
average across each batch. The timing model uses mock tensors.

The opt-in `flash-scan` fixture uses the recurrence from step_tl `82e7fb3`.
Block j enters context `j % C` before the maximum Scan. Within each context,
`m' = max(m, rowmax(S))`, `r = exp(m − m')` and `P = exp(S − m')`.
Two further Scans compute `l' = r·l + rowsum(P)` and `O' = r·O + P@V`.
The scale stays paired with its block. Three `TakeLast` operators feed the
C final tuples into the same associative softmax Reduce at width one.
A single division normalizes the result. This uses four native Exp maps
versus five in the interleaved tuple path. Compiler and hardware are unchanged.

The inputs are 16×16 score and value tiles. Both runs use the same
`monolithic-n2-1x1` fabric with 500 placement iterations. The Scans
share one metadata stream of logical lengths. The tuple path uses
the static length inferred from the shape. The fixture requires a
static length divisible by C. An omitted factor means one context
for `flash-scan`. The default FlashDecode path remains tuple Reduce.

Run the paired test at C=32 as follows. For the other rows use the same
factors, batch sizes and windows shown above.

```sh
for variant in flash flash-scan; do
    python scripts/benchmark_reductions.py --case "$variant" --steps 1024 --batch 4 \
        --chunk-factor 32 --ii-window 2 4 --output "/tmp/compare-$variant-1024-32"
done
```

### Reproducing the interval measurements

Run the static fixtures with real generator metadata and the same Bluesim
settings as above. The default 30,000-cycle limit covers most cases.
The commands below increase it for the longer runs.

```sh
python scripts/benchmark_reductions.py --case flash --steps 32 --batch 8 --ii-window 3 7 --output /tmp/reduce-32-auto
python scripts/benchmark_reductions.py --case flash --steps 256 --batch 8 \
    --ii-window 3 7 --output /tmp/reduce-256-auto
python scripts/benchmark_reductions.py --case flash --steps 1024 --batch 4 \
    --ii-window 2 4 --output /tmp/reduce-1024-auto
for c in 4 8 16 32; do
    python scripts/benchmark_reductions.py --case flash --steps 256 --batch 8 \
        --chunk-factor "$c" --ii-window 3 7 --output "/tmp/reduce-256-$c"
done
for c in 8 16 32 64; do
    python scripts/benchmark_reductions.py --case flash --steps 1024 --batch 4 \
        --chunk-factor "$c" --ii-window 2 4 --output "/tmp/reduce-1024-$c"
done
for c in 1 2 4 8 16; do
    python scripts/benchmark_reductions.py --batch 40 --ii-window 17 37 \
        --chunk-factor "$c" --output "/tmp/reduce-ii-$c" \
        --case sum --case max --case prod --case sum+max --case flash --case scan
done
python scripts/benchmark_reductions.py --case flash --batch 128 \
    --ii-window 97 117 --output /tmp/reduce-ii-auto
python scripts/benchmark_reductions.py --case flash --batch 256 \
    --ii-window 225 245 --max-cycles 55000 --output /tmp/reduce-ii-long
python scripts/benchmark_reductions.py --case flash --batch 40 --chunk-factor 32 \
    --ii-window 17 37 --max-cycles 68000 --output /tmp/reduce-ii-32
python -m pytest -q tests/test_reduction_ii.py tests/test_unary_exp.py
```

The `ii` object in `summary.json` includes all invocation timestamps and the
mean, minimum and maximum gaps in the selected window. Endpoints are one-based
and inclusive. For example, 17 through 37 gives 20 differences. Window choice
is explicit so the trace can be checked for warm-up, buffering and drain.

The parser finds tensor I/O coordinates and port numbers in `PackedConfigs.bsv`.
It counts only data tiles at the corresponding injection and acknowledgement
sites in `VCInterconnect.bsv`. It checks tile counts on every tensor port.
The trace requires `DEBUG_INTERCONNECT` enabled. The variable-length masked
fixture has no fixed work per invocation and is excluded from this metric.

### Earlier measurements with the Taylor expansion

The following FlashDecode and masked results are retained from [revision 17fc4ec4b](https://github.com/const-antin/elasticy-chiplet/commit/17fc4ec4b14aec29afe4ec2b443ff0a9ed2c4815). Use the native exponential table above for the current branch.

### Steady-state II on long FlashDecode inputs

**Lower II means higher throughput.** A step here consumes a score tile and a
value tile for one KV block. Each invocation reduces N such blocks and writes
one normalized result. Timing starts at tensor I/O for precomputed scores and
V and includes the local reduction, merge and normalization. QK, cache updates,
other shards and the rest of the model are outside this fixture.

| Blocks N | C | Predicted Auto II | Local loop II range | Output cycles per block | Cycles for the batch |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 256 | 4 | | 5.000 | 5.000 | 11,804 |
| 256 | 8 | | 2.995–3.000 | 3.000 | 7,805 |
| 256 | **16 (Auto)** | 1.3125 | 3.000–3.004 | 2.997 | 8,147 |
| 256 | 32 | | 2.641–7.137 | 5.500 | 13,429 |
| 1,024 | 8 | | 3.000–3.004 | 2.999 | 13,944 |
| 1,024 | 16 | | 2.996–3.000 | 2.999 | 14,289 |
| 1,024 | **32 (Auto)** | 1.000 | 2.996–3.000 | 2.998 | 14,993 |
| 1,024 | 64 | | 2.994–3.000 | 4.154 | 20,052 |

- **Local loop II** measures the central half of the blocks inside each invocation.
  For each of the three local Select feedback ports, average the observed
  cycles per update over the interior invocations. The range spans those three
  means. Buffering and backpressure can make them differ.
- **Output cycles per block** divides the mean gap between completed output
  tiles by N. For N=256 the window spans invocations 3–7 of eight. For N=1,024
  it spans 2–4 of four. These are finite samples. Differences of a few
  thousandths around 3 are within the variation of the measured intervals.
- **Placement limits throughput.** The broadcast at (1,2) sends three data
  flits per block over the same directed XY link to (2,2). For N=1,024 the
  trace contains 12,288 such flits for 4,096 blocks. The link carries one flit per
  cycle. C=8 already reaches approximately three cycles per block here.
  Increasing C to 32 can hide more loop latency but cannot raise link capacity.
  The isolated `ReducePMUPipelineBench` reaches II=1 per feedback update without
  this traffic or the serial merge.

The same trade-off appears at N=256. C=32 produces 32 partials per result.
Two merge feedback paths accept a partial every 44 cycles. Their 1,408-cycle
service interval limits output to 5.5 cycles per block. At C=16 the corresponding
704 cycles fit under the roughly 768 cycles needed to stream 256 blocks.

### Initiation interval for repeated 32-step invocations

Each entry is the measured mean interval in **cycles per invocation**, rounded
to whole cycles. A start is the cycle when every input stream has injected
its first tile for that invocation. A completion is the acknowledgement
at the output I/O port, using the last prefix for Scan. The two rates agree
to the precision shown in the stated windows.

| Operation | C=1 | C=2 | C=4 | C=8 | C=16 | Auto C | Auto cycles per step |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Sum | 35 | 368 | 184 | 172 | 338 | 1 | 1.094 |
| Max | 32 | 368 | 184 | 172 | 338 | 1 | 1.000 |
| Product | 672 | 368 | 184 | 172 | 338 | 4 | 5.750 |
| Sum and max | 640 | 320 | 192 | 352 | 704 | 4 | 6.000 |
| Local FlashDecode | 640 | 320 | 192 | 352 | 704 | 4 | 6.000 |
| Add Scan | 672 | 320 | 160 | 80 | 48 | 1 | 21.000 |

The default measurement spans invocations 17–37 of 40. Explicit Scan factors
above one compute independent strided prefixes. The model ties C=4 and C=8
for Product. C=8 sustains a higher measured rate on this placement.

**FlashDecode at C=4 needs a longer run.** The 40-invocation trace shows
160 cycles between starts and 176 between completions. Buffers absorb the
difference. With 256 invocations, both intervals settle at **192 cycles**
over invocations 225–245. At that point two serial feedback paths show
three 44-cycle gaps and a 60-cycle gap per result. Dividing the original
eight-invocation total of 3,009 by eight would instead include startup and
drain overhead.

At N=32 and C=32 each local context processes just one block. A single
context then merges all 32 partials, with a measured output interval of
**1,408 cycles**. This case illustrates why a one-cycle isolated PMU update
does not guarantee one completed KV block per cycle in the placed graph.

### Total execution cycles per batch in placed Bluesim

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
For 32 blocks, Auto selects C=4, giving a 2.15× speedup over C=1 and 2.37×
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
