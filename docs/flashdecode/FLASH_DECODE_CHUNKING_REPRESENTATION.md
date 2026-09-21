# Chunking is expressed invisibly, and that causes three separate problems

Status: 2026-08-30. Concerns `ELASTICY_FLASH_DECODE_CHUNKS=C` (flash decoding).

## The representation

The STeP graph expresses chunking almost entirely as **a division of one number**:

```python
seq_len_tiled  = ((seq_len_tiled + C - 1) // C) * C   # pad UP to a multiple of C
chunk_ctr_tiled = seq_len_tiled // C                  # per-chunk trip count
```

`chunk_ctr` then becomes the scans' trip count, while `seq_len` keeps driving the
KV cache walks. Critically:

* **No stream shape changes.** No rank anywhere in the graph says "there are C
  chunks". The KV walk is one contiguous stream of `n_padded` tiles per
  (request, head), exactly as at C=1.
* **`chunk_ctr` is `[DynB]`** -- ONE trip count per request, shared by all C
  chunks. It is repeated across heads only (`RepeatStatic(num_kv_heads)`).

In hardware this works because `Select` genuinely instantiates C contexts and
iterates the whole attention region C times; the chunk boundary is implicit in
the hardware's control flow rather than in the dataflow graph.

## Consequence 1: C>1 cannot be numerically validated in step_perf

step_perf's functional model derives invocation boundaries from **stop tokens in
the data stream**. Since no stream carries a chunk boundary, the Scan cannot see
chunking at all, and a C=2 graph is computed as C=1.

This was not a hypothetical. A C=2 run completed, reported `Passed: true`, and
matched C=1 on every unpadded request -- because it had computed exactly C=1.
Measured counts (`STEP_PERF_OP_COUNTS=1`):

| | C=1 | C=2 | required if chunked |
|---|---|---|---|
| Scan elements | 6776 | 6912 | 6912 (padding is real) |
| Scan stop tokens | 256 | 256 | 512 |
| ctr dequeues | 256 | 256 | 512 |
| TakeLast finals | 256 | 256 | 512 |

With one final instead of C, the merge epilogue's `Accum` sums a single term and
`exp(m)O / exp(m)l` collapses to `O/l` -- an identity pass-through. The merge was
structurally present and semantically absent.

**Synthesizing the boundary at the Scan does not work.** A chunk boundary must be
visible in EVERY stream in the region, because siblings get paired: emitting a
`ValStop` its sibling lacks trips `BinaryMap`'s shape check
(`map.rs:110: "The two input streams' shape don't match!"`). The siblings come
from the KV walk, driven by unchunked `seq_len`. Measured: C=2 dies after 6
elements (the first `chunk_ctr` value). Available as
`STEP_PERF_SCAN_CHUNK=synth` for whoever fixes the representation.

step_perf now **fails loudly** on `chunk_factor > 1` rather than returning the
unchunked answer. `STEP_PERF_ALLOW_UNCHUNKED=1` restores the old behaviour for
performance-only runs, where the wrong values do not matter.

## Consequence 2: padding is forced, and it is unmasked junk

Because ONE trip count is shared by all C chunks -- enforced in HARDWARE, see
the correction below -- the chunks must be equal length, so `seq_len` is padded
up to a multiple of C. Those pad tiles read zero-initialized cache rows and
nothing masks them. Masking them (GH#3 / T5) is the only route that does not
require an RTL change to `Select`.

## Consequence 3: the C-sweep performance numbers measure wrong arithmetic

The drainage and cycle-count results stand -- they are about scheduling, not
values. But the graphs they were measured on compute wrong values for any request
whose tile count does not divide C. Worth restating in any writeup rather than
discovering later.

## CORRECTION: padding is required by the HARDWARE, not just the frontend

An earlier version of this document claimed the padding could be removed with a
frontend-only change (per-chunk trip counts, `chunk_ctr` as `[B,C]`), with no
fabric change. **That was wrong.** Two facts refute it.

`downtiler.rs:3371` folds the chunk count into Select's context count:

```rust
let num_contexts =
    (fold(&tile_size[0]) * fold(&tile_size[1])).max(1) * node.chunk_factor.max(1);
```

So the C chunks are CONCURRENTLY-ACTIVE Select contexts. And the trip count is
replicated, not per-context (`downtiler.rs` ~3394):

> `Select` consumes one `ctr_max` tile per invocation PER CONTEXT (S x outer
> total) ... a dynamic ctr stream carries one tile per LOGICAL invocation, so
> replicate it xS here -- **every context of one invocation shares the same real
> trip count.**

`Select.bsv` says the same from the RTL side: of the per-invocation state "only
`phase` is banked per context"; the step counter and trip count "are shared,
because the round-robin schedule keeps every active context in the same round".

**Therefore all C chunks of one request MUST have the same length, and padding is
structural.** The pad-and-mask design was the right call, not an oversight.

Supporting unequal chunks would need RTL work in `Select`: per-context `ctr_max`
banking, plus a round-robin that lets a context retire early while others keep
stepping. That is a real fabric change, not a frontend one.

Note also that hardware DOES deal strided (`Select.bsv`: a message "belongs to
context (output position mod S)"), which is what the proto comment describes.
The strided reading was right about the FABRIC and wrong only about what
step_perf's stream sees.

## The fix for verifiability: give chunking a real rank

Independent of padding, chunking should be visible in the stream shapes rather
than hidden in a divided trip count. That is what makes C>1 numerically
verifiable in step_perf: chunk boundaries become ordinary stop tokens, and the
Scan needs no further change (`run` is already written against a per-chunk
`trip`). This does NOT remove the padding -- see the correction above -- but it
does let us prove the chunked arithmetic is right, which today we cannot.

### What this does NOT fix

**Intra-tile ragged padding** is a separate junk source and still needs masking
(GH#3 / CHECKLIST T5). The last KV tile of each request is partly padding
regardless of chunking -- ~510 junk slots against 26,594 real tokens in this
workload -- and it exists at C=1 too. The two padding sources are independent;
only the chunk one is removable by representation.

## Open question nobody has measured

`FA C=1 == naive to 2.31e-07` establishes that the two ALGORITHMS agree, which
validates the `Scan`/`TakeLast` operators against an independent reference. It
does NOT establish that either matches ground-truth attention: both share the
same intra-tile junk, so a common error would cancel in the comparison. A torch
reference for the whole decode layer would settle it. `test_flash_decode_merge_
numerics.py` does this for the merge algebra only.

## Can C be chosen automatically?

Three different questions, with three different answers.

**(a) Compiler picks a static C from workload statistics -- YES, cheap.**
`C` is a compile/PnR-time constant: it lands in `MetaCfg::SelectMeta.num_contexts`
as a `u8`. Nothing stops the frontend from choosing it instead of taking it from
`ELASTICY_FLASH_DECODE_CHUNKS`. The sweep data already gives the shape of the
cost model (optimum C grows with context length), so a heuristic over the
expected sequence-length distribution is straightforward. This removes hand-
tuning, which is probably what "automatic" needs to mean near-term.

**(b) Per-request dynamic C -- NO, not without RTL work.**
`num_contexts` is a static config field, so C is fixed for the whole program at
configuration time. Worse, all contexts share one trip count (see the
correction above), so even at fixed C the chunk LENGTHS cannot vary per request.
Per-request C needs both a dynamic context count and per-context trip counts in
`Select`. This is the NEXT_STEPS "data-dependent (per-request) chunk factor"
item; the blocker is now identified rather than speculative.

**(c) Multiple specialized regions, requests routed by length -- POSSIBLE today.**
Two or more attention regions built at different C, with requests dispatched by
sequence length, uses only existing machinery. It costs area and adds a routing
decision, and it is a coarse approximation of (b). Worth considering only if the
measured spread justifies it -- and it might: this workload's lengths span 91 to
4085 tokens, a ~45x range, against a single static C.
