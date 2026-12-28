# FlashDecode with a local fold and partial-state merge

Each KV shard uses one temporal `Reduce` on score and value streams. It
emits three streams, one record per invocation. A separate STeP graph
merges shards and divides the numerator by the mass once at the root.

## Local block and iteration body

Block i enters context i mod C **before** the fold computes its maximum.
For scores S [R,K] and values V (stored as [D,K]), the local state is
(m, l, O) with shapes [R,1], [R,1], [R,D]. Its typed seeds are two column
tiles and a numerator tile. The kernel derives their types from rowmax
and matmul. The following call is inside `online_softmax.reduce_blocks`.

```python
return tuple(Reduce(
    g, (scores, values), fold=fold, init=seeds, combine=combine, ctr=ctr,
    commutative=True, group_id=group_id, chunk_factor=chunk_factor,
))
```

Within each context the fold runs in order.

- m′ = max(m, rowmax(S))
- r = exp(m − m′), P = exp(S − m′)
- l′ = r l + rowsum(P)
- O′ = r O + P Vᵀ

Both updates share r and P. The finite seed keeps a fully masked block
with scores −∞ at zero weight. A fully masked context contributes zero
mass and numerator. Normalizing a row requires positive total mass.

Only the final C summaries enter `combine` for C > 1. Its callback
uses `softmax_merge` to build ordinary STeP maps for partials a and b.

- M = max(a.m, b.m)
- A = exp(a.m − M) and B = exp(b.m − M)
- Return (M, A a.l + B b.l, A a.O + B b.O)

The identity is (lowest finite FP32, 0, 0). Associativity and commutativity
describe the mathematical operation. Floating-point rounding can change with
the order of evaluation. Spatial tree and linear merges use the same
`merge_partials` function with the destination's placement and group.

## Scan and Reduce in step_perf_ir

Both operators embed an `Iteration`. Its `body_ops` are ordinary `Operation`
messages with locally scoped IDs. Scan and Reduce.fold (field 1) bind outer streams
to local `IterationBodyArg` nodes. Reduce.combine (field 9) binds its
right state by position with no enclosing stream dependencies. Each state binds an initializer and two local IDs
for the previous and next value. The Rust importer resolves these references
in a separate scope. Current bodies support unary and binary maps.

| Property | Scan | Reduce |
| --- | --- | --- |
| State | One tile, one or two streamed operands | Independent input and state tuples |
| Output | One ordered prefix stream by default | Final tuple over the innermost rank axes |
| Count | Explicit counter | Static extent or explicit counter |
| Reordering | Explicit C>1 requests strided prefixes | Requires declared associativity and commutativity for interleaving |

Both operators support `from_body(graph, inputs, body, init, ...)`.
Numeric seeds inherit the matching input type. Use typed initializers if
counts or tile types differ. The fold must preserve every state type.
Both operands and the result of combine must match the state tuple.
Omitting combine requires matching input and state types. The algebraic
contract covers partitioning followed by merging, including equivalent
results under striding when commutativity is declared. The original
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
then a serial epilogue merges the C partials using combine, or fold if
combine is absent. Explicit runtime counters and order-sensitive reductions use C = 1. KV padding
alignment in the attention builder does not select C.

Auto minimizes **steady-state initiation interval (II)** in cycles per
logical input step. For each legal divisor C of the static length N, the
compiler models three stages that can work on different invocations at once.

| Stage | Cycles per logical step |
| --- | --- |
| Feed-forward producer | Tff, largest input or state tile count for explicit combine |
| Local feedback | Lfold / C |
| Serial merge | 0 at C=1, otherwise C × max(Lcombine, 2F) / N |

F is the maximum physical tile count per state field. The compiler takes
the maximum interval, keeps the smallest C on ties and stops at Tff.
With an explicit combine, count state-dependent map stages separately in
each graph. Charge 17 cycles for the first stage (21 with a carry buffer)
and two per extra stage. The serial merge keeps the 17-cycle base
when its local carry fits inside the same PMU. With no
combine, use the original 17/21 round trip for both and default Tff to F.

PnR reports `estimated_ii_cycles_per_step` before placement. For the
16×16 online fold, Lfold=29 with a carry buffer and Lcombine=25. At
N=1,024 the estimated intervals at C=16, 32, 64 are 1.8125, 1, 1.5625.
Auto picks 32. For the earlier closed tuple the corresponding estimates
were 1.3125, 1, 1.3125. The former additive model picked 16. These
estimates exclude fill, drain, actual routing and credit stalls.

At C = 1, a static single-field add or single-tile max can lower to Accum.
The coupled FlashDecode body uses Select feedback rings, maps, broadcasts and optional carry buffers.
A consumed final port uses emit_final. An unused maximum still participates
in the recurrence. Local final results need no TakeLast filter.

Packing estimates channel demand from static trips and context counts.
For a single-tile fold with a separate merge, buffered feedback and more
contexts than the 16-credit window, the compiler adds local carries to
the serial merge and isolates reads of the old and updated state. This
fold uses four 64-tile passthrough FIFOs. Packing groups adapters with
their producers, reserves PMUs for complete feedback loops and can use
spare MMU memory for FIFOs. If separate groups overflow capacity, packing
retries without the extra reservations.

Placement quantizes the highest demand to 32. For monolithic graphs with
at most 64 groups, a full-rate edge and no external traffic trace, the
shared annealer penalizes each directed hop over 32 by its full load
divided by 32. Weighted wirelength contributes its value divided by
32². The annealer restarts every 2,500 proposals within the caller's
budget and keeps the best placement. Set
`HWSIM_REDUCE_TRAFFIC=0` or `HWSIM_REDUCE_FORK_FIFO=0` to disable the
corresponding heuristic.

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
python -m pytest -q tests/test_flash_scan.py tests/test_reduction_ii.py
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

Each case exports a fresh STeP protobuf, runs PnR (50,000 iterations by default),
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

### Online fold with Auto-C

**Auto C=32 sustains one KV block per cycle** on the placed path from
scores and V through normalization. Each invocation produces one final
tile after consuming N blocks. Every one of the eleven measured output
gaps equals N. All three local feedback ports sustain II=1 individually.
These are steady-state measurements. Batch execution includes startup
and drain.

| 16 calls | Blocks | C | Local II | Mean gap (range) | Output II/block | Total cycles |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fold | 1024 | Auto 32 | 1.000 | 1024 (1024–1024) | 1.0000 | 18433 |
| Fold | 2048 | Auto 32 | 1.000 | 2048 (2048–2048) | 1.0000 | 34817 |
| Scan + TakeLast | 1024 | 16 | 2.000 | 2256 (2256–2256) | 2.2031 | 37526 |
| Tuple at fa471ef3a | 1024 | 16 | 2.614 | 2680.27 (2676–2686) | 2.6175 | 44933 |

The long run measures outputs 4–15 and the middle half of each loop
in calls 2–15. The four-call sweep below measures outputs 2–4 and the
middle half of calls 2–3. Each row uses the same monolithic-n2-1x1 fabric,
16×16 tiles, native Exp and a 20,000-iteration placement budget. The
trace reader checks the total number of tiles at every measured port.
Peak load counts data flits per KV block on the busiest directed XY hop.

| Path | Blocks | C | Local II | Cycles/output | Output II/block | Peak flits/block |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fold | 1024 | 8 | 2.500 | 2559 | 2.4990 | 1.023 |
| Fold | 1024 | 16 | 1.500 | 1535.5 | 1.4995 | 1.047 |
| **Fold** | **1024** | **Auto 32** | **1.000** | **1024** | **1.0000** | **1.000** |
| Fold | 1024 | 64 | 1.989–2.000 | 2390 | 2.3340 | 2.000 |
| Fold | 2048 | Auto 32 | 1.000 | 2048 | 1.0000 | 1.000 |
| Scan + TakeLast | 1024 | 8 | 3.000 | 3072 | 3.0000 | 2 |
| Scan + TakeLast | 1024 | 16 | 2.000 | 2256 | 2.2031 | 2 |
| Scan + TakeLast | 1024 | 32 | 2.000 | 2540 | 2.4805 | 2 |
| Scan + TakeLast | 1024 | 64 | 2.000 | 3116 | 3.0430 | 2 |
| Tuple | 1024 | 8 | 3.000 | 3072 | 3.0000 | 2 |
| Tuple | 1024 | 16 | 2.6035–2.6045 | 2659.5 | 2.5972 | 2 |
| Tuple | 1024 | 32 | 2.6035–2.6045 | 2659.5 | 2.5972 | 2 |
| Tuple | 1024 | 64 | 2.713–2.715 | 4012 | 3.9180 | 2 |

C=32 is the smallest tested width that sustains the full local and
output rates. C=64 doubles the number of partials. At 50,000 iterations
it reaches local II=1 with a 1,577-cycle output interval and peak load 1.
The 20 cycles per partial in the middle of the Auto merge exclude gaps
between batches of partials.

The benchmark now inherits the compiler default of 50,000 iterations.
For both 16-call runs and the four-call N=1024 check, Auto gives
byte-identical BSV configurations at 20,000 and 50,000 iterations.
Forcing 500 iterations at N=1024 regresses to local II 2.000–2.012 and a 2,048-cycle
output interval. The [previous separate search and sweep](https://github.com/const-antin/elasticy-chiplet/blob/fa471ef3a57507523793036b3817d56f81bfb072/docs/flashdecode-reduce-spec.md#online-fold-with-auto-c)
reached II=1 even at 500. The shared annealer has no such guarantee.

Compared with the previous Auto run, the busiest link dropped from
4,352 to 4,096 data flits for 4,096 blocks. Bursts on a shared link can
stall a feedback path when credits run out. Link load alone explained
a lower bound of 1.0625, below the measured 1.4814. Buffering and mapping
both stages together reduced the slowest merge interval from 44 to 20
cycles per partial. The four-call batch fell from 8,814 to 6,145 cycles.
The compiler uses 18 groups here, including six PMU_SCAN recurrences.
The standalone Scan PMU pipeline also reproduced II=1 in all three modes
at C=32, 64 and 128 over the central 1,024 tile intervals. The hardware
and interconnect are unchanged by this optimization.

The selected suites passed 174 Python tests (48 deselected) and 12 Rust
integration tests. Numerical validation includes 54 dense attention
comparisons using the traced STeP maps in FP32 and FP64. The 4-bit
Bluesim runs measure control timing with mock tensor data.

The Rust library test target still fails to build with 36 errors. These
include missing TopK fixtures, obsolete `parallel_factor` fields and
references to `collateral_cost` in `placer/scan_placement.rs`. Even a
placer-only filter builds the whole test target before filtering.

### Packer comparison and buffer placement

PR #21 builds on the packer from #5 and #7. The packing and placement
modules are identical in [#13](https://github.com/const-antin/elasticy-chiplet/pull/13)
(`0d3b1b0c5`) and [#14](https://github.com/const-antin/elasticy-chiplet/pull/14)
(`761af1d24`). We tested those modules in isolation and with their phase
planner and port checks in a separate worktree. The latter uses one
monolithic XY phase. To run on the same #21 RTL we checked all targets
for default XY and context zero, then omitted the two extra target fields.
These tests do not exercise YX routing, HybridVC or chiplet RTL.

All rows use Auto C=32, 1,024 blocks, four calls and 20,000 placement
iterations with seed 42. The first row is the previous #21 implementation.
The other rows use the ordinary annealer.

| Compiler configuration | Groups | Local II | Cycles/output | Peak flits/block |
| --- | ---: | ---: | ---: | ---: |
| #21 at fa471ef3a with separate search | 18 | 1 | 1024 | 1 |
| #13/14 packing and placement alone | 12 | 2.000–2.005 | burst | 2.001 |
| #21 packing, previous annealing cost | 18 | 1.042–1.051 | 1113 | 1.031 |
| #13/14 modules with #21 packing rules, previous cost | 17 | 1.090–1.095 | 1162 | 1.031 |
| #21 with updated annealing cost | 18 | 1 | 1024 | 1 |
| #13/14 modules with #21 packing rules and updated cost | 17 | 1 | 1024 | 1 |
| #13/14 phase and port checks, before splitting the FIFO | 13 | 2.248–2.272 | 2326 | 2.031 |
| Same checks, FIFO on its own PMU | 18 | 1 | 1024 | 1 |

The unmodified #13/14 modules produced outputs at cycles 9419, 9420,
9421 and 10262. Input spacing was 2048 cycles. Draining queued results
in a burst makes the two-gap average of 421 misleading.

The stricter port check rejects a map result returning to memory on the
same PMU without a Select. Reserving an MMU for the FIFO would displace
a matrix operation. The packer can now keep Sub, Exp and Broadcast
together and use a separate PMU for the FIFO. The port check stays active.

The 16-call runs used the same seed and budget. Each of the eleven
output gaps from calls 4 through 15 equaled N in every run. Each of
the three local loops sustained II=1 and the busiest directed link
carried one data flit per block.

| Placement with #21 rules | Total cycles at N=1024 | Total cycles at N=2048 |
| --- | ---: | ---: |
| Shared annealer on #21 | 18433 | 34817 |
| #13/14 packing and placement modules | 18486 | 34870 |
| #13/14 including phase and port checks | 18487 | 34871 |

The following runs removed one bypass FIFO at a time and repeated packing
and placement. All six feedback buffers remained in place. The slowdowns
include the effect of rerouting.

| Omitted FIFO | Local II | Cycles/output | Peak flits/block |
| --- | ---: | ---: | ---: |
| None | 1 | 1024 | 1 |
| Previous maximum → subtraction for scale | 1.142–1.143 | 1187.5 | 1.031 |
| Scores → subtraction for probabilities | 2.754 | 2828 | 1 |
| Updated maximum → subtraction for probabilities | 1.438 | 1472 | 1.031 |
| Scale → multiplication of previous numerator | 2.484–2.485 | 2549 | 2.001 |

With placement fixed, limiting all four FIFOs to 8, 16, 32 and 64 tiles
gave mean output intervals of 1430.5, 1272, 1088 and 1024 cycles respectively.
We kept 64 tiles per FIFO. The experiment does not establish a minimum
for each individual depth.

### Reproduce the steady-state check

Run the following check on the current branch. It fails on any output
gap different from N or a local feedback interval different from one
in the requested window. The sweep commands below also work on this
branch. Use the specified historical revision to reproduce the older table.

```sh
for n in 1024 2048; do
    HWSIM_ANNEAL_ITERS=20000 python scripts/benchmark_reductions.py \
        --case flash --steps "$n" --batch 16 --ii-window 4 15 \
        --require-ii-one --max-cycles 65000 --output "/tmp/online-$n"
done
```

### Previous online fold at 9230d2dc0

**This revision missed II=1.** At 1,024 blocks Auto chooses the best output
interval in the sweep. The fold sustains 0.675 blocks per cycle, 48.7%
more throughput than the best Scan and 76.5% more than the best tuple
configuration. C=64 slightly improves the local loop but increases the
serial merge work and almost doubles the output interval.

| Path | Blocks | C | Local II | Cycles/output | Output II/block | Peak flits/block |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fold | 1024 | 8 | 2.500 | 2560.5 | 2.5005 | 1.016 |
| Fold | 1024 | 16 | 1.500 | 1571.5 | 1.5347 | 1.031 |
| **Fold** | **1024** | **Auto 32** | **1.457–1.464** | **1517** | **1.4814** | **1.063** |
| Fold | 1024 | 64 | 1.444–1.445 | 2818 | 2.7520 | 1.126 |
| Fold | 2048 | Auto 32 | 1.457–1.458 | 3007 | 1.4683 | 1.031 |
| Scan + TakeLast | 1024 | 8 | 3.000 | 3072 | 3.0000 | 2 |
| Scan + TakeLast | 1024 | 16 | 2.000 | 2256 | 2.2031 | 2 |
| Scan + TakeLast | 1024 | 32 | 2.000 | 2540 | 2.4805 | 2 |
| Scan + TakeLast | 1024 | 64 | 2.000 | 3116 | 3.0430 | 2 |
| Tuple | 1024 | 8 | 3.000 | 3073 | 3.0010 | 2 |
| Tuple | 1024 | 16 | 2.618–2.620 | 2677.5 | 2.6147 | 2 |
| Tuple | 1024 | 32 | 2.622–2.624 | 2679.5 | 2.6167 | 2 |
| Tuple | 1024 | 64 | 2.562–2.563 | 3800 | 3.7109 | 2 |

All paths use 16×16 scores and V through normalization, native Exp,
`monolithic-n2-1x1`, 20,000 placement proposals and the default seed.
Placed fastbsc Bluesim uses ordinary links and four-bit mock tensor I/O.
Local II spans the three feedback means over the central half of calls
2 and 3. Output II divides the mean gap between outputs 2–4 by N.
Peak load counts data flits per block on the busiest directed XY hop.

For a longer check, repeat the best schedule of each path at N=1,024
for 16 calls. The table uses 11 output gaps (outputs 4 through 15).
Local feedback means cover the central half of calls 2 through 15.
Total execution cycles also include pipeline fill and drain.

| Path | C | Local II | Mean gap (range) | Output II/block | Total cycles |
| --- | ---: | ---: | ---: | ---: | ---: |
| Fold | Auto 32 | 1.463–1.466 | 1517.09 (1516–1519) | 1.4815 | 27020 |
| Scan + TakeLast | 16 | 2.000 | 2256 (2256–2256) | 2.2031 | 37526 |
| Tuple | 16 | 2.614 | 2680.27 (2676–2686) | 2.6175 | 44933 |

The trace reader checks N local updates and C serial updates per field
per call across the batch. At N=1,024 and C=32 the three serial feedback
ports averaged 44, 31.8125 and 44 cycles per partial in their middle windows.
The pre-placement model estimates 25. At C=64, a 44-cycle merge would
require 64 × 44 / 1,024 = 2.75 cycles per block, close to the observed 2.752.
At C=32 the same calculation gives 1.375, below the measured local II.
At N=2,048 this drops to 0.6875 while local II stays around 1.46.
Improving only the serial merge cannot reach the target.

The 1,024-block Auto run finished in 8,814 cycles for four calls.
The two measured output gaps were 1,512 and 1,522. An earlier placement
at the same budget before fork buffering and producer grouping averaged
2,609.5 cycles per output. A third FIFO on the prior-state path gave
1,566.5 cycles, so the final version keeps two. These experiments include
placement changes.

At (1,5) → (1,4), 4,096 full-rate flits share the hop with two streams of
128 flits each. At one flit per cycle, demand alone requires 1.0625 cycles
per block over repeated batches. The same calculation gives 1.03125 at
2,048 blocks. This explains only part of the gap. On (1,0) → (1,1),
all 663 injection gaps longer than one cycle for zero-based indices
256–2,999 ended three cycles after receipt of flit i−14, consistent with
credit backpressure. The next placement objective should consider round-trip
credit latency and the separation of full-rate routes from merge traffic.
The earlier isolated PMU II=1 covers a smaller path.

Numerical validation evaluates traced STeP maps separately. All 54 cases
across three graphs, FP32 and FP64 and nine (N,C) pairs matched dense
double-precision attention. These include masked contexts with valid blocks
elsewhere. The selected suites passed 172 Python tests (48 deselected) and
12 Rust integration tests. The standalone step_perf parser still needs
migration.

```sh
export HWSIM_ANNEAL_ITERS=20000
for n in 1024 2048; do
    python scripts/benchmark_reductions.py --case flash --steps "$n" --batch 4 \
        --ii-window 2 4 --output "/tmp/fold-auto-$n"
done
for variant in flash flash-scan flash-tuple; do
    for c in 8 16 32 64; do
        python scripts/benchmark_reductions.py --case "$variant" --steps 1024 --batch 4 \
            --chunk-factor "$c" --ii-window 2 4 --output "/tmp/$variant-$c"
    done
done
python scripts/benchmark_reductions.py --case flash --steps 1024 --batch 16 \
    --ii-window 4 15 --max-cycles 65000 --output /tmp/long-auto
for variant in flash-scan flash-tuple; do
    python scripts/benchmark_reductions.py --case "$variant" --steps 1024 --batch 16 \
        --chunk-factor 16 --ii-window 4 15 --max-cycles 65000 --output "/tmp/long-$variant"
done
unset HWSIM_ANNEAL_ITERS
```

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

### Earlier tuple FlashDecode with native EXP_BF16

The next two sections preserve measurements from [0fb3db723](https://github.com/const-antin/elasticy-chiplet/commit/0fb3db723567ee87caa7cebf7952f255b3651fa8).
Use that revision, its pinned submodules and 500 placement iterations to
reproduce them. In that version `flash` referred to the precomputed tuple.
The current comparison uses `flash-tuple` for this path.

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
then-current four-bit build apart from the generation date. The separate 16-bit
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
Two further Scans compute `l' = r·l + rowsum(P)` and `O' = r·O + P@Vᵀ`.
The scale stays paired with its block. Three `TakeLast` operators feed the
C final tuples into the same associative softmax Reduce at width one.
A single division normalizes the result. This uses four native Exp maps
versus five in the interleaved tuple path. Compiler and hardware are unchanged.

The inputs are 16×16 score and value tiles. Both runs use the same
`monolithic-n2-1x1` fabric with 500 placement iterations. The Scans
share one metadata stream of logical lengths. The tuple path uses
the static length inferred from the shape. The fixture requires a
static length divisible by C. An omitted factor means one context
for `flash-scan`. Tuple Reduce was the default in that revision.

Run the paired test at C=32 as follows. For the other rows use the same
factors, batch sizes and windows shown above.

```sh
for variant in flash flash-scan; do
    python scripts/benchmark_reductions.py --case "$variant" --steps 1024 --batch 4 \
        --chunk-factor 32 --ii-window 2 4 --output "/tmp/compare-$variant-1024-32"
done
```

### Reproducing the earlier interval measurements at 0fb3db723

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

The following FlashDecode and masked results are retained from [revision 17fc4ec4b](https://github.com/const-antin/elasticy-chiplet/commit/17fc4ec4b14aec29afe4ec2b443ff0a9ed2c4815). See the online fold table for current measurements.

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
