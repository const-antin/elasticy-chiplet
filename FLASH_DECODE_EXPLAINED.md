# Flash decoding on Elasticy: what it is, how this implementation works, why it is valid

Written 2026-08-29, after the C=1/2/4 decode layer began completing on the fabric.
Companion documents: `BASELINE_STATS.md` section 9 (measurements),
`FLASH_DECODE_PROGRESS.md` (the debugging history and every retraction).

---

## 1. The problem flash decoding solves

Decode attention computes, for ONE query row against N cached keys/values:

    out = softmax(q K^T) V

FlashAttention computes this in a single pass over the KV sequence, carrying
three running values instead of materialising the length-N score row:

    m  = running max of the scores          (for numerical stability)
    l  = running sum of exp(score - m)      (the softmax denominator)
    O  = running sum of exp(score - m) * v  (the weighted output)

That is a **sequential recurrence**: step n+1 needs step n's `(m, l, O)`. Storage
is O(1) in N, which is why FlashAttention wins on memory. But the recurrence is
also the problem: on a dataflow fabric the loop's initiation interval is set by
the ring latency, and there is nothing to overlap with.

**Measured on this fabric** (`BASELINE_STATS.md` section 1): the FA decode layer
ran ~2,441 cycles/step in the tail versus ~57 when pipelined, with all three
Scans reporting `num_contexts: 1`. One serial chain, a mostly idle machine, and
HBM read utilization at 32.2% of peak with only ~9.5% of read attempts stalled --
i.e. **starved for work, not for bandwidth.**

Prefill does not have this problem: it has many query rows, so there is natural
parallelism. Decode has exactly one query row per request. That is the asymmetry
flash decoding attacks.

## 2. What flash decoding is, and why it is NOT flash attention

Flash decoding splits the KV sequence into **C contiguous chunks** and runs C
INDEPENDENT online-softmax recurrences, one per chunk. Each chunk `c` produces
its own partial result:

    (m_c, l_c, O_c)   = FlashAttention over chunk c only

Then a **merge epilogue** combines the C partials into the exact same answer the
unchunked pass would have produced.

The difference from flash attention is only where the parallelism comes from:

| | FlashAttention | Flash decoding |
|---|---|---|
| parallelism over | query rows | **KV sequence chunks** |
| decode (1 query row) | none available | **C-way** |
| running state | O(1) | O(C), still O(1) in N |
| extra work | -- | the merge epilogue |
| scales with | batch / heads | **context length** |

That last row is the point. Real GQA ratios are small (Llama-3-8B R=4,
Llama-3-70B R=8, Qwen1.5-MoE R=1), so head-count parallelism is a dead end on
this fabric (`BASELINE_STATS.md` section 8). Context length is the axis that
actually grows.

## 3. Why the merge is exact

Each chunk's partial is a softmax over its own subset, stabilised by its own
maximum. To combine them, rescale every chunk to a COMMON reference `m*`:

    w_c = exp(m_c - m*)

    out = ( sum_c w_c * O_c ) / ( sum_c w_c * l_c )

This is exact, not an approximation. The reason: `O_c` and `l_c` are both
homogeneous of degree one in their own exponential scaling, so multiplying both
numerator and denominator terms by `exp(m_c - m*)` re-expresses every chunk in a
common exponential basis, and the sums then telescope into the global softmax.
Concretely, if `S_c` is the set of scores in chunk c,

    l_c = sum_{s in S_c} exp(s - m_c)      =>  w_c * l_c = sum_{s in S_c} exp(s - m*)
    O_c = sum_{s in S_c} exp(s - m_c) v_s  =>  w_c * O_c = sum_{s in S_c} exp(s - m*) v_s

Summing over c reconstructs `sum_{all s} exp(s - m*) v_s / sum_{all s} exp(s - m*)`,
which is the definition of the full softmax attention, for ANY `m*`.

**`m*` cancels.** It is present purely for floating-point range.

## 4. How THIS implementation works, and why it looks unusual

### 4.1 The conventional choice, and why it does not run here

Textbook flash decoding takes `m* = max_c m_c` -- the tightest possible shift, so
every `w_c <= 1` and nothing overflows. But computing `max_c m_c` requires:

1. a REDUCTION over the chunk axis (all C chunks -> one global max), then
2. a RE-EXPANSION back to C (broadcast the global max to each chunk), then
3. a ZIP of that re-expanded stream against the un-reduced per-chunk finals.

That reduce-and-re-expand-then-rejoin shape is the `[T1]` reconvergence bug class
this project already knows: one operand takes a long path through a reduction
while its sibling takes a short path, and the short path must be held for the
reduction's entire latency. On this fabric it also deadlocks for a second,
deeper reason (section 5).

Measured: with the max-shift epilogue the C=2 decode layer **deadlocks at cycle
10,546**, having activated 131 of 142 configs and completed 5 invocations.

### 4.2 What this implementation does instead

Take `m* = 0`. Then `w_c = exp(m_c)` and the epilogue becomes:

    w_c    = exp(m_c)                       one UnaryMap
    l_glob = sum_c w_c * l_c                one weighted Accum
    O_glob = sum_c w_c * O_c                one weighted Accum
    out    = O_glob / l_glob                one BinaryMap

No global max. No re-expansion. No reconvergent zip. Algebraically identical by
section 3.

Measured: the same C=2 layer **completes at cycle 73,457**, 142/142 configs, all
256 invocations, output reaching DRAM.

### 4.3 The cost, stated plainly

`m* = 0` gives `exp(m_c)` less exponent headroom than `exp(m_c - max)`. This is
**exact arithmetic with a reduced dynamic range, not an approximation.** Two
mitigating facts and one aggravating one:

- Mitigating: `m_c` is already a per-chunk online-softmax maximum of *stabilised*
  scores, not a raw logit, so the range is far better than `exp(raw score)`.
- Mitigating: Bluesim cannot exercise it at all -- `mkALU`'s `compute_binary`
  returns `x + y` regardless of opcode, so `exp` is never evaluated. The fabric
  result is a dataflow result.
- Aggravating: unmasked ragged/chunk padding (section 6) INFLATES `m_c`, which is
  exactly the quantity being exponentiated. Masking and this design interact.

The principled fix is a **streaming pairwise merge**: fold the C partials
sequentially with the standard online-softmax combine

    (m, l, O) (+) (m_c, l_c, O_c):
        m' = max(m, m_c);  a = exp(m - m');  b = exp(m_c - m')
        l' = a*l + b*l_c;  O' = a*O + b*O_c

This keeps a tight shift AND has no reduce-and-re-expand, because it is a scan
over the chunk axis rather than a reduction followed by a rejoin. It is the same
computation the attention already performs successfully over the TOKEN axis
(three coupled `Scan`s), and the chunk-axis trip count already exists as
`chunk_ctr`. Not yet implemented.

## 5. Why the max-shift version could not be fixed by tuning

Worth recording, because a great deal of effort went into ranks. The fabric marks
stream structure with two separate stop-token fields:

- `st`   -- physical stop token, counts innermost physical dims rolling over.
- `t_st` -- logical stop token, unaffected by downtiling/scatter/lane merges.

Two facts, both measured:

1. **`TakeLast` decides "last" from `t_st`** (`take_last.rs`: *"`st` cannot
   express this"*). So the per-chunk finals boundary is written in `t_st`.
2. **The merge `Accum` drains from `st`** (`buffer.rs::accum_ingest`:
   `t.st >= drain_at`; BSV `PMUTypes.bsv:152 processStopToken(st, rank)`).

And on the finals stream, `st` carries no chunk structure at all: `count(st>=3)`
was 4 at BOTH C=2 and C=4, while `count(t_st>=3)` was 2 and 4 -- scaling with C.
**The reduction reads the one field that does not encode chunks.** No
`accum_rank` can express a chunk-axis reduction, which is why the measured
reduction factor was exactly 2 in every configuration tried (all four `t_st`
combine policies, both `TakeLast` ranks, `accum_rank` 2..6, `buf_rank` 1..5,
C in {1,2,4,8}, tiles/chunk in {2,4}).

A contributing defect: the Scan fold's `BinaryMap` combines the two operands'
`t_st` with a **MAX** (dfsim `binary_map.rs`, and identically BSV
`BinaryMap.bsv:76-78`), conflating the loop's own level with the streamed
operand's `[B, KV]` data nesting. Its comment says it "adds the loop's on top",
but `max` does not add.

These are real and unfixed. They did NOT block flash decoding once the
reconvergence was removed, so they are now latent rather than blocking.

## 6. Masking: the open correctness gap

**Masking is currently INERT and this is pre-existing, not introduced by flash
decoding.** `flashattn.py` builds the full 4-node mask chain
(`qkt' = qkt*mask + (mask-1)*BIG`, placed before `RowWiseMax` so the running max
is also masked), but the predicate is all-ones, so it masks nothing.

The correct predicate is

    valid(n, c) = (n * tileN + c) < total_tokens

which needs the per-KV-step index `n` over the ragged `DynN` axis. No
BSV-supported operator provides one: `Counter.max` is static while tile counts
are per-request ragged, `RepeatRef` is constant across steps, and
`Tag_FlatMapCounter` / `Tag_Counter2D` are both absent from `Configs.bsv`. It
needs either a third `Scan` output exposing its loop counter, or BSV support for
one of those -- `CHECKLIST [T5]` / GH#3.

**What flash decoding adds.** Each request's KV-tile count is padded up to a
multiple of C so the per-chunk trip count is exact. Those pad tiles read
zero-initialised cache rows -- the same junk class as the existing intra-tile
ragged padding, and neutralised by the same predicate. But the amount grows: up
to `C-1` extra tiles per request, so larger C means more unmasked junk.

**When numerics are exact today:** uniform lengths divisible by C. Then padding
is empty and the chunked graph matches the unchunked graph exactly (modulo the
`m* = 0` range question). Under ragged lengths, numerics are as approximate as
the existing cascade already is.

## 7. Summary of validity

| claim | status |
|---|---|
| the merge algebra is exact for any `m*` | **proven** (section 3) |
| `m* = 0` is algebraically identical to `m* = max` | **proven** (section 3) |
| `m* = 0` has less floating-point headroom | **true, unquantified** |
| the C chunks actually overlap on hardware | **measured**: II 216.6 -> 85.0 -> 75.0 cyc/KV tile; `num_contexts` 1/2/4 |
| HBM read utilization improves | **measured**: 32.2% -> 49.6% of peak |
| the layer completes at C=1/2/4 | **measured**, and verified not a silent `$finish` |
| numerics are correct | **UNVERIFIED**, and unverifiable on Bluesim (`mkALU` stub) |
| ragged-length numerics | **approximate** -- masking predicate is inert (GH#3/T5) |
