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

Because ONE trip count is shared by all C chunks, the chunks must be equal
length, so `seq_len` is padded up to a multiple of C. Those pad tiles read
zero-initialized cache rows and nothing masks them.

## Consequence 3: the C-sweep performance numbers measure wrong arithmetic

The drainage and cycle-count results stand -- they are about scheduling, not
values. But the graphs they were measured on compute wrong values for any request
whose tile count does not divide C. Worth restating in any writeup rather than
discovering later.

## The fix that addresses all three: give chunking a real rank

Make the chunk axis a genuine rank in the stream shapes, and make `chunk_ctr`
`[B, C]` instead of `[B]`, carrying per-chunk counts:

```
count(c) = floor(n / C) + (1 if c < n mod C else 0)      # sums to exactly n
```

This is a frontend change; no fabric or address-generator change is implied,
because the KV walk stays one contiguous stream and is merely partitioned
unevenly. It yields, in one step:

1. **Validatable numerics** -- chunk boundaries become stop tokens, so step_perf
   models C>1 with no operator changes (the Scan is already written against a
   per-chunk `trip`).
2. **No chunk padding** -- the per-chunk counts sum to exactly `n`, so the walk
   is consumed exactly and no junk tile enters the softmax.
3. **No mask needed for chunk padding** -- there is none to mask.

The merge epilogue needs no change: `out = sum_c exp(m_c) O_c / sum_c exp(m_c) l_c`
is already length-agnostic, so unequal chunks are mathematically fine.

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
