# From ML parameters to Scan tiles to interleaved contexts

*How each model parameter shapes each tile, and why growing certain dimensions —
and only those — lets the hardware interleave Scan contexts. Written 2026-08-26;
every claim tied to a file:line and checked against measured runs.*

---

## 1. The ML computation we are actually running

One **decode step**: every request has already generated `N` tokens and is
producing the next one. So there is exactly **one query token per request** — but
that token has `H` query heads.

With grouped-query attention (GQA), `H` query heads share `H_kv` key/value heads:

```
        R  =  H / H_kv        queries per KV head  ("query_per_kvhead")
```

For **one request and one KV head**, the attention is:

```
    Q      : [R, d]        R query vectors (one per query head in this group)
    K, V   : [N, d]        that request's KV cache,  N tokens
    scores : [R, N]   =  Q @ Kᵀ
    out    : [R, d]   =  softmax_N(scores) @ V
```

Read the shapes as ML objects: **there are `R` completely separate softmaxes
here** — one per query head. They happen to read the same `K`/`V` (that is the
entire point of GQA: share KV, save memory bandwidth), but head `i`'s softmax has
nothing to do with head `j`'s.

**Hold onto that. It is the reason interleaving is possible at all.**

---

## 2. What FlashAttention keeps, and what it throws away

FlashAttention walks the KV cache in tiles of `tileN = 32` tokens. For KV tile `j`:

```
    S_j = Q @ K_jᵀ        [R, tileN]        scores against this chunk of keys
```

Then it maintains three running quantities across `j` (the online-softmax
recurrence, `flashattn.py` lines 725 / 808 / 822):

| quantity | ML meaning | shape | why that shape |
|---|---|---|---|
| `m` | running max of scores | **[R, 1]** | softmax stability needs **one scalar per query row** |
| `ℓ` | running denominator `Σexp` | **[R, 1]** | one scalar per query row |
| `O` | running output accumulator | **[R, d]** | one output **vector** per query row |

**The critical structural fact:** the `tileN` axis is the *reduction* axis. `m`
and `ℓ` reduce it away (`RowWiseMax`, `RowWiseSum`); `O` contracts it against `V`.
So **`tileN` and `N` do not appear in the state at all.** What survives is
`R` (the query rows) and, for `O` only, `d`.

That is why the state is `[R,1]`, `[R,1]`, `[R,d]` — it is dictated by the ML, not
by the hardware.

---

## 3. State → tiles

The hardware tile is **16×16**. A logical state matrix `[rows, cols]` occupies

```
    ceil(rows/16) x ceil(cols/16)     physical tiles
```

So:

```
    m :  [R, 1]  ->  ceil(R/16) x 1          tiles
    ℓ :  [R, 1]  ->  ceil(R/16) x 1          tiles
    O :  [R, d]  ->  ceil(R/16) x ceil(d/16) tiles
```

Note `m` and `ℓ` use **one column out of sixteen** — 15/16 of each tile's width
is empty. That waste is unavoidable: a running max *is* one number per query row.

---

## 4. Why more tiles ⇒ more interleaved contexts

This is the heart of it, and it is an **ML argument**.

Look at the recurrence element by element. For query row `i`:

```
    m[i]    <- max( m[i], rowmax_j[i] )
    ℓ[i]    <- ℓ[i] * rescale[i]  +  rowsum_j[i]
    O[i,:]  <- O[i,:] * rescale[i]  +  pv_j[i,:]
```

Row `i` reads **only** row `i` of the previous state. Rows never mix — because
they are *different attention heads*. Likewise for `O`, each of the `d` output
components accumulates independently, because the `V`-contraction has already
happened and what remains is elementwise scaling and addition.

**Therefore every physical tile of the state is an independent recurrence chain.**

A recurrence has a round-trip latency `L`: step `k+1` cannot start until step
`k`'s result comes back through the feedback path. One chain alone leaves the
pipeline idle for `L-1` of every `L` cycles. But `S` independent chains can occupy
`S` different pipeline stages simultaneously — chain 2 computes while chain 1's
result is in flight. Nothing is speculated and nothing is reordered; they are
simply unrelated problems sharing a datapath.

```
    contexts  S  =  number of physical tiles in the Scan state
                 =  number of independent softmax sub-problems carried at once
```

So:

```
    S_m = S_ℓ = ceil(R/16)            S_O = ceil(R/16) * ceil(d/16)
```

**Verified on all four configs measured** (`num_contexts` read from the
`SelectConfig` in the `PackedConfigs.bsv` actually used by each run):

| config | R | d | predicted (S_m, S_ℓ, S_O) | observed |
|---|---|---|---|---|
| small (h128, heads 8, d16) | ≤16 | 16 | (1,1,1) | `[3×1]` ✓ |
| intermediate (h512, heads 16, d32) | 1 | 32 | (1,1,**2**) | `[2×1, 1×2]` ✓ |
| rows_q16 (h512, heads 32, d16) | 16 | 16 | (1,1,1) | `[3×1]` ✓ |
| rows_q32 (h512, heads 32, d16) | 32 | 16 | (**2,2,2**) | `[3×2]` ✓ |

---

## 5. Every dimension falls into exactly one of three classes

This is the answer to "which dimensions can I grow to get interleaving?"

### Class A — parallel **and** in the state ⇒ becomes tiles ⇒ becomes contexts

| dim | ML meaning | which tile axis | gives contexts to |
|---|---|---|---|
| **`R`** (= `H/H_kv`) | query heads sharing one KV head | **rows** of all three states | **`m`, `ℓ`, and `O`** |
| **`d`** (head_dim) | width of each output vector | **columns of `O` only** | **`O` only** |

These are independent *inside* one invocation, so the hardware can carry them
concurrently.

### Class B — sequential ⇒ can **never** be a context

| dim | ML meaning | why not |
|---|---|---|
| `N`, `tileN` | KV cache length / chunk | This **is** the loop. `m_j` depends on `m_{j-1}`; that dependency is the online-softmax algorithm. Reduced away, never in the state. |

Growing sequence length gives you *more steps*, never more parallelism.

### Class C — parallel but **not** in the state ⇒ contexts *possible*, not realized

| dim | ML meaning | status |
|---|---|---|
| `B` (batch) | independent requests | Genuinely independent, so in principle `[B,1]` state → `ceil(B/16)` contexts. **Measured fact: does not happen.** Batch 32 → 64 leaves `num_contexts` at `(1,1,1)`; the compiler maps batch to an outer *streaming* axis instead. |
| `H_kv` | KV heads | Becomes the number of Scan *invocations*, not state size. |

**This is the big unrealized opportunity.** At batch 32 there are 32 independent
attention problems sitting right there, and they are streamed one after another
rather than interleaved.

---

## 6. Parameter-by-parameter: what each knob does to each tile

| ML parameter | `m` tile count | `ℓ` tile count | `O` tile count | notes |
|---|---|---|---|---|
| `R` ↑ (fewer KV heads at fixed `H`) | **↑** `ceil(R/16)` | **↑** | **↑** | the only knob that touches `m`/`ℓ` |
| `d` ↑ (head_dim) | — | — | **↑** `ceil(d/16)` | widens `O` only |
| `H` ↑ at fixed `H_kv` | ↑ (via `R`) | ↑ | ↑ | same as raising `R` |
| `H_kv` ↑ at fixed `H` | **↓** (`R` falls) | ↓ | ↓ | more KV diversity, less scan parallelism |
| `N` ↑ (context length) | — | — | — | more loop steps only |
| `B` ↑ (batch) | — | — | — | outer streaming axis today |

### Why `m` and `ℓ` are stuck, in ML terms

A running maximum and a running sum are **one number per query row**. There is no
ML quantity that would make them wider. `head_dim` widens the *output vector*, and
`m`/`ℓ` are not vectors — they are the scalar normalizers of a softmax. So

```
    S_O / S_m  =  ceil(d/16)
```

and growing the model (`d`: 16 → 32 → 128) moves **only** `O`:
`(1,1,1) → (1,1,2) → (1,1,8)`. Two of the three loops never improve.

**Consequence:** the cascade is `m → rescale → (ℓ, O)`, pipelined, so its
throughput is the slowest stage. Making `O` wide while `m` and `ℓ` stay at one
context buys nothing at the cascade level. Measured confirmation: all three
streams are **rate-locked** at identical mean period 11.1 and throughput 0.091.

---

## 7. How much interleaving is enough

With `L` = recurrence round-trip latency:

```
    utilization  U(S) = min(S, L) / L
    time         = N_steps * max(L, S)          (independent of S while S <= L)
    tiles moved  = S * N_steps
```

**Measured, small layer, S=1:** flits/step = **1.00** exactly (confirming
flits-per-step *is* the context count), mean step period **11.1**, throughput
**0.091** — and `1/11.1 = 0.0901`. So `L ≈ 11` and `U(1) ≈ 9%`.

Since time is flat in `S` up to `L`, you get `S×` the work for free. Interleaving
buys **throughput, never latency** — which is why comparing wall-clock spans can
never demonstrate it.

Saturation needs `S ≥ L ≈ 11`:

```
    ceil(R/16) >= 11   =>   R >= 161
```

At `R = 32` you get `S = 2` → **≈18%**, not 100%. (The operator tests
`mkScanLoopUtilizationS4Test` hit 100% at `S=4` because that topology has `L=4`.)

**So on the real layer, `R` alone cannot saturate the scans** — 161 queries per
KV head is not a real model. Saturation requires Class C: interleaving across
**batch**.

---

## 8. The constraint that bites: interleaving vs ragged lengths

`flashattn.py:596-602`:

> *"Ragged lengths are safe here **only because each Scan gets a single control
> context**: `Select` shares its step counter and trip count across
> concurrently-active contexts, so with S > 1 the contexts in one round would all
> have to agree on the count. That holds while `query_per_kvhead * head_dim` fits
> one hardware tile."*

`Select` has one `rg_step` and one `rg_mx` for all co-active contexts, so they
must run the **same number of steps**. Per the comment the safe condition is
`R·d ≤ 256` (the whole state in one tile, i.e. `S = 1`):

| config | `R·d` | ragged-safe? | contexts |
|---|---|---|---|
| rows_q16 | 16·16 = 256 | ✓ (exactly at the limit) | 1 |
| rows_q32 | 32·16 = **512** | ✗ | 2 |

**Practical consequence: any `S > 1` experiment must pin sequence lengths uniform
(`ELASTICY_UNIFORM_TOKENS`)**, or some contexts get the wrong trip count. This is
a correctness precondition, not a tuning choice.

### An honest open question

If the `S` contexts are the row-tiles of **one** `[R,d]` state, they all belong to
the *same request* and therefore share the same `N` — so the trip counts would
agree automatically and the constraint would be vacuous. The constraint only
bites if co-active contexts can span **different requests** (i.e. the hardware
pipelines contexts across invocations). I have not verified which is the case,
and the distinction matters: if contexts never span requests, `R > 16` may be
ragged-safe after all and the `R·d ≤ 256` limit is more conservative than needed.
**Worth resolving before treating uniform padding as mandatory.**

---

## 8b. Why simply increasing batch size does not work

Batch is the *right* kind of parallelism — 32 requests are 32 fully independent
attention problems. It fails for five distinct reasons, three of them measured.

**(1) Batch never enters the Scan state.** The state is `[R,d]` per
*(request, kv_head)* invocation; batch is realized as **more invocations**,
sequenced. Since `S = ceil(R/16)*ceil(d/16)`, batch does not appear.

*Measured:* batch 32 -> 64 (config md5s differ, token list correctly 32 -> 64
entries) leaves `num_contexts` at `[3x1]`. Zero contexts gained.

**(2) Making it enter needs a graph change**, stacking requests' query rows into
`[B*R, d]` so tiling yields `ceil(B*R/16)` row-tiles. Not a config knob.

**(3) Ragged lengths then break it — and note the asymmetry:**

| contexts from | who are they | share a trip count? |
|---|---|---|
| `R` (query heads) | different heads of **the same request** | **yes**, same `N` automatically |
| `B` (batch) | **different requests** | **no**, different `N` by construction |

`Select` has one `rg_step`/`rg_mx` for all co-active contexts. Interleaving query
heads is safe because they are one request. Interleaving *requests* **guarantees**
mismatched trip counts, since raggedness is per-request. Batch violates the
invariant by definition, not by accident.

(This also bears on the open question in section 8: `R`-contexts are same-request,
so `R*d <= 256` may be more conservative than needed. For batch the constraint is
unambiguous.)

**(4) Raising batch actively breaks placement.** Barrier volume is
`batch * hidden_dim / 16` against a 1024-entry PMU:

    hidden 512, batch 32 -> 1024 tiles = exactly capacity -> DEADLOCK 16,325 (measured)
    hidden 512, batch 16 ->  512 tiles                    -> capacity guard silent

Batch is the one dimension that costs you on both sides: it fails to buy contexts
*and* pushes toward a placement deadlock.

**(5) Hard-capped at 64** by `dyn_tiling/expert_routing/..._b64/*.npz` (128
overruns the slice).

**Upshot:** batch is the only axis with enough independent work to saturate the
scans (`R >= 161` is not a real model; 32 requests is). It is blocked by a
plumbing gap (batch -> contexts unmapped) on top of a semantic one (shared trip
counter vs ragged lengths). Fixing it means uniform padding within a round, or
per-context trip counts in `Select` — the latter being a fabric change.

## 9. What raising `R` costs, in ML terms

`R = H/H_kv`, so raising `R` at fixed `H` means **fewer KV heads** — more
aggressive multi-query attention:

```
    invocations per request = H_kv
    rows per invocation     = R
    query heads covered     = R * H_kv = H
```

You are trading **KV-cache expressiveness** (how many distinct key/value
projections the model has) for **scan parallelism**. That is a model-architecture
decision with quality implications, not a scheduling knob. MQA/GQA literature is
the relevant tradeoff.

**What `R` does not cost:** the phase-crossing barrier volume is
`batch · hidden_dim / 16`; `R` does not appear. So `R` is orthogonal to the PMU
capacity limit (1024 entries = `SETS_C 128 × FRPS_C 8`) that constrains batch.

---

## 10. Summary

```
   ML dimension          ->  tile axis           ->  contexts?
   ------------------------------------------------------------------
   R = H/H_kv            ->  rows of m, ℓ, O     ->  YES  ceil(R/16)
   d = head_dim          ->  cols of O only      ->  YES  ceil(d/16), O only
   N = KV length         ->  (reduced away)      ->  NEVER - this is the loop
   B = batch             ->  outer stream axis   ->  possible, NOT realized today
   H_kv                  ->  invocation count    ->  no
```

**The three takeaways:**

1. **Contexts = independent softmaxes carried at once.** Tiles map to contexts
   because different query heads' softmaxes never interact.
2. **Only `R` helps all three loops; `d` helps only `O`.** Since the cascade runs
   at the slowest loop, widening `O` alone gains nothing — which is why growing
   the model has not improved scan utilization.
3. **`R` cannot get you to saturation on the real layer** (`R ≥ 161` needed). The
   parallelism that *would* — 32 independent requests in the batch — exists but is
   streamed rather than interleaved. That is the highest-value target.

---

## 11. Sources

| claim | location |
|---|---|
| `rows = query_per_kvhead` | `step_tl/end_to_end/attention/flashattn.py:583` |
| tile dtypes from `rows` | `flashattn.py:587-588` |
| Scan `init_fn` shapes `[R,1]`,`[R,1]`,`[R,d]` | `flashattn.py:731, 814, 828` |
| ragged-safety constraint | `flashattn.py:596-602` |
| `S = ceil(r/16)·ceil(c/16)`, `MAX_SCAN_CONTEXTS=256` | `hwsim/src/hwsim/passes/downtiler.rs:2617` |
| `num_contexts` per Select | `SelectConfig` in emitted `PackedConfigs.bsv` |
| utilization bounds `[10,50]` / `[90,100]`; `S=1`→27%, `S≥4`→100% at `L=4` | `elasticy/test/SCU/ScanLoopIntegrationTest.bsv:727,733,741` and `mkScanLoopUtil` comment ~559 |
| PMU capacity 1024 | `elasticy/src/Parameters.bsv:2-3` |
| `S=256` silently becomes 1 (u8 cast) — stay ≤255 | `hwsim/.../codegen_config.rs:429` |
| batch does not change `num_contexts` | measured: batch 32 vs 64, differing config md5s, `num_contexts` `[3×1]` both |

### Measurement hygiene this document depends on

- **Read `num_contexts` from the config used by that run**, never infer it from
  traffic. Inferring produced four retracted claims (CHECKLIST [T2]).
- **Use the mean step period, not the median.** Median on a skewed distribution
  invents differences between streams that are provably rate-identical.
- **Never compare wall-clock spans across streams** — differing step counts
  confound it. Compare per-cycle emission density.
- **Pin `HWSIM_PLACER_SEED`.** Placement alone moved one config 13%.
