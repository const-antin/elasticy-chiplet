# Decode-layer statistics

Current as of 2026-08-30. Flash decoding COMPLETES on the fabric at C=1/2/4/8/16
across three sequence-length scales. This file was cleaned up on 2026-08-30:
superseded headline numbers and the per-config cycle-count history were removed,
the measurement sections that set the denominators were kept.

> ## THE MEASURED GRAPH CARRIES 8 NO-OP NODES (added 2026-08-31)
>
> Every number in this file was measured on a graph containing the **inert mask
> chain** — `Broadcast(qkt, 2)` -> 4 element-wise maps -> a reconvergent
> `BinaryMap`, built by the `else` branch of `_online_softmax_tail`. Its
> predicate is all-ones, so it computes **nothing**. "Mask off" is NOT
> chain-free.
>
> It is not removable, and the reason is not what the code comment says. It is
> **ballast for the phase packer**: `plan_phases` is a greedy sliding window,
> and those nodes are what make `color_8` (attention) + `color_9` (o_proj)
> pack into ONE phase. Without them `color_9` is stranded behind a
> release-on-end-token barrier that cannot drain
> (`packed_packing.rs:966` — "the consumer phase never starts, so no buffer
> size helps").
>
> Measured 2026-08-31, same fabric, same workload (uniform-91, C=1):
>
> | arm | inert chain | phase | result |
> |---|---|---|---|
> | `RCTRL`   | present (default)                | `color_8_color_9` | **completes 25,284** |
> | `NOMASK0` | deleted (`ELASTICY_NO_MASK=1`)   | `color_8`         | **DEADLOCK 13,374** |
> | `QD3`     | deleted, **+3 `AddImmediate(0.0)`** | `color_8_color_9` | **completes 22,120** |
>
> Deleting the chain breaks the layer; putting back three nodes that compute
> literally nothing fixes it. So the chain has no semantic role at all.
>
> **What this means for the numbers below:** latency, energy and utilization
> figures include ~8 element-wise nodes of dead weight that exist only to
> influence placement. `QD3` gives a rough sense of the tax — 22,120 cycles
> with 3 ballast nodes vs 25,284 with the 8-node chain, i.e. the reported
> baseline is roughly **13% slower than the same computation needs to be**.
> Treat the cycle counts as an upper bound on the real cost, and do not
> present them as the cost of the attention math alone.
>
> It also means the layer is on a knife edge: ANY change to node count in the
> attention colour can flip the phase packing. That is the mechanism behind
> most of the "unrelated change caused a deadlock" episodes in the mask
> handoffs.

> ## VERIFICATION STATUS — read before quoting any number here
>
> **Every cycle count, utilization figure and reads/tile number in this file is
> valid.** They measure scheduling and memory behaviour, which does not depend on
> the arithmetic being right.
>
> **But the C>1 rows were measured on graphs whose arithmetic is UNVERIFIED.**
> As of 2026-08-30 only C=1 is numerically validated (2.31e-07 max relative diff
> vs the naive layer). Chunked flash decoding has no value-level evidence anywhere
> in the stack, because the functional simulator structurally cannot represent
> chunking. See `START_HERE.md` §3.
>
> So: quote the performance numbers freely; do **not** present the C>1 rows as
> evidence that chunked flash decoding computes correct attention.
>
> Related: at C>1 `seq_len` is padded to a multiple of C and those pad tiles are
> unmasked junk. That padding is a **hardware** requirement, not a frontend
> choice (`Select` shares one replicated trip count across concurrently-active
> contexts), so masking — not a smarter split — is the route to correct ragged
> C>1. See `START_HERE.md` §4.

| you want | go to |
|---|---|
| the headline comparison, naive vs flash decoding, all scales | **section 1** |
| how "read util" / "stall %" are computed, and why cyc/tile is the real metric | `UTILIZATION_METHOD.md` |
| what flash decoding is and why the shift-free merge is valid | `FLASH_DECODE_EXPLAINED.md` |
| why naive currently wins, and the 2 experiments that should flip it | `NEXT_STEPS.md` items 0a/0b |
| the hidden_dim >= 512 layer failure | `WIDTH_INVESTIGATION.md` |
| what to do next | `NEXT_STEPS.md` |

Reproduce: `scripts/run_decode_layer.sh dynamic_combined_elasticy[_fa]` for a
single out-of-the-box run; `scripts/flash_decode_drivers/sweep_par.sh` for
parallel arms (pinned placement, private stage dirs). Add
`ELASTICY_SCALE_SEQ=2|4` for longer sequences.

---

# 1. Headline: naive vs flash decoding, three scales

`cyc/tile` and `reads/tile` normalise by KV tiles actually walked, which is what
makes rows comparable. **Padding applies only at C>1** (`seq_len_tiled` is rounded
up to a multiple of C so the per-chunk trip count is exact); naive and C=1 walk
the raw tile count, so for those rows "tiles walked" IS the real count.

## Scale 1 -- tokens 91 / 388 / 4,085 (min/median/max), 847 real KV tiles

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| **naive** | **34,010** | 847 | **40.2** | 42.9 | 53.4% | 24.5% |
| FA C=1 | 183,432 | 847 | 216.6 | 139.6 | 32.2% | 9.5% |
| FA C=2 | 73,457 | 864 | 85.0 | 84.3 | 49.6% | 11.2% |
| FA C=4 | 66,933 | 892 | 75.0 | 69.6 | 46.4% | 16.4% |

## Scale 2 -- tokens 182 / 776 / 8,170, 1,679 real KV tiles

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| **naive** | **72,827** | 1,679 | **43.4** | 58.4 | **67.3%** | 21.2% |
| FA C=1 | 302,725 | 1,679 | 180.3 | 110.4 | 30.6% | 12.5% |
| FA C=2 | 136,370 | 1,694 | 80.5 | 72.5 | 45.0% | 15.3% |
| **FA C=4** | **111,977** | 1,728 | 64.8 | **52.6** | 40.6% | 18.0% |
| FA C=8 | 114,122 | 1,784 | **64.0** | 58.5 | 45.7% | 18.0% |
| FA C=16 | 134,512 | 1,888 | 71.2 | 54.0 | 37.9% | 21.4% |

## Scale 4 -- tokens 364 / 1,552 / 16,340, 3,342 real KV tiles

| config | cycles | tiles walked | cyc/tile | vs naive |
|---|---|---|---|---|
| **naive** | **113,624** | 3,342 | **34.0** | 1.00x |
| FA C=1 | 515,434 | 3,342 | 154.2 | 4.54x |
| FA C=2 | 316,748 | 3,358 | 94.3 | 2.77x |
| **FA C=4** | **176,635** | 3,388 | **52.1** | **1.53x** |
| FA C=8 | 185,878 | 3,456 | 53.8 | 1.58x |
| FA C=16 | 202,997 | 3,568 | 56.9 | 1.67x |

Placement: scale-4 C=8/C=16 are PINNED (seed 42, anneal 30s). Everything else
predates the pinning fix -- see section 6.

## 1.1 What the numbers say

**Chunking works, and its benefit is STABLE at ~2.9x** across a 4x context range:

| | FA C=1 | best chunked | speedup |
|---|---|---|---|
| scale 1 | 216.6 | 75.0 (C=4) | **2.89x** |
| scale 2 | 180.3 | 64.0 (C=8) | **2.82x** |
| scale 4 | 154.2 | 52.1 (C=4) | **2.96x** |

FA C=1 also improves on its own with context (216.6 -> 180.3 -> 154.2 cyc/tile) as
longer scans amortise the ring latency; chunking adds ~2.9x on top of that.

**The optimum C GROWS with context.** The C=2 -> C=4 penalty is 1.24x at scale 2
and **1.81x** at scale 4: a two-way split at scale 4 still leaves 128-tile chunks,
so two-way parallelism no longer covers the ring latency. With a 45x ragged length
spread inside one batch, no single global C suits every request (`NEXT_STEPS.md`
item 8).

**The naive gap is STABLE, not closing** -- 1.87x / 1.47x / 1.55x across 4x
context. A ratio flat over 4x context is evidence the limiter is STRUCTURAL
(head_dim=16 giving one context per Scan; the score row fitting on chip), not
scale-dependent. See `NEXT_STEPS.md` items 0a/0b.

**Memory traffic has ALREADY crossed over.** Reads per KV tile:

| | naive | FA C=4 |
|---|---|---|
| scale 1 | **42.9** | 69.6 (FA 62% worse) |
| scale 2 | 58.4 | **52.6** (FA 10% BETTER) |

naive's grew 36%; FA C=4's FELL 24%. On the metric that matters for a
memory-bound accelerator, flash decoding overtakes naive at ~776-token median
context, well before any cycle crossover. Corroborating: naive at scale 2 is the
most bandwidth-saturated configuration measured anywhere (67.3% of peak read
bandwidth, 21.2% stalls) while FA C=8 gets nearly the same cycles at 45.7%/18.0%.

## 1.2 The A/B that proves the merge fix

Same tree, same seed, only `ELASTICY_FLASH_DECODE_EXPW_MERGE` differing (it is now
the default for chunk_factor>1):

| arm | result | cycles | act |
|---|---|---|---|
| shift-free merge | **Test complete** | 73,457 | 142 |
| max-shift merge | **DEADLOCK DETECTED** | 10,546 | 131 |

## 1.3 Completions verified, not silent `$finish`

The fabric can assert with no output and exit 0, so every arm was checked:
`DEADLOCK` mentions 0, ERROR/FATAL/assert 0, and **`commit_discard = 768 x C`
exactly** (768 / 1,536 / 3,072 / 6,144 / 12,288), i.e. every scan context retired.
That last one is decisive: the runs ended because the work finished.

---

## 2. Off-chip behaviour: DEMAND-bound, not bandwidth-bound

Peak is `OFFCHIP_READ_REFILL_PER_CYCLE = 2` tiles/cycle, and
`OFFCHIP_READ_BUCKET_MAX = 2` means unused bandwidth cannot be banked — an idle
cycle is lost permanently, as with real HBM. The credits model HBM and are a
valid baseline; do not raise them.

|  | naive | FA |
|---|---|---|
| grants/cycle | 1.14 | 0.78 |
| stalls/cycle | 0.34 | 0.09 |
| **total demand/cycle** | **1.48** | **0.87** |
| **ceiling if every request were granted** | **74%** | **43%** |
| actual | 56.8% | 38.9% |

**No scheduling change can exceed those ceilings** — the fabric never asks HBM
for more. naive's gap splits into ~18% demand shortfall and ~17% intra-cycle
contention (3+ clients wanting 2 credits in one cycle). FA is barely asking at
all: it waits on the serial recurrence.

### Per-1024-cycle window distribution

| | windows | mean | median | p10 | p90 | max | <10% | >90% |
|---|---|---|---|---|---|---|---|---|
| naive | 33 | 58.4% | 62.8% | 51.2% | 66.7% | 67.6% | 1 | 0 |
| FA | 133 | 38.9% | 31.6% | 31.2% | 65.1% | 100.0% | 4 | 2 |

naive is a *sustained* ceiling — it never exceeds 67.6% in any window, so it is
not bursty and smoothing will not help. FA is bimodal: mostly ~31% while the
recurrence grinds, with brief 100% excursions.


---

## 3. Fabric parameters (source of truth for the denominators)

    GRID_N = 4  ->  NUM_IO = 12, NUM_PMU = 36, OFFCHIP_CREDIT_CLIENTS (n_oci) = 48
    OFFCHIP_READ_REFILL_PER_CYCLE = 2      <- the "2 tiles/cycle peak"
    OFFCHIP_READ_BUCKET_MAX       = 2      <- cannot bank unused bandwidth
    OFFCHIP_READ_BURST_CREDITS    = 1      <- one grant costs one credit
    OFFCHIP_WRITE_REFILL_PER_CYCLE = 1
    INTERCONNECT_CREDIT_SLOTS = 14         <- hard-capped at 15 (4-bit field)
    MAX_PARALLEL_HEADS = 32                <- raised 8 -> 32 by elasticy 74bc04e


---

## 4. PMU initiation interval

**Current fabric (includes elasticy `74bc04e`): `II = 1 + 2/n`**, where
`n` = tiles per closed set = product of dims at rank <= 1.

    n=2 -> 2.00 (the decode layer's shape)   n=4 -> 1.50   n=8 -> 1.25

Confirmed by `74bc04e`'s own measurement: "GH#17 II report now 1997" = 1.997 at
n=2, "histogram 1=192 3=191 -- alternating 1,3, i.e. mean 2, not uniform".
`1+2/n` gives 2.000 at n=2; the older `1+3/n` gives 2.500 and does not match.

`test/PMUIssue17IITest.bsv`'s header documents `II = 1 + 3/n` (n=2 -> 2.496).
That is the PRE-FIX DIAGNOSIS of GH#17 -- it labels n=2 as "(issue's shape)" --
not the current state. Do not quote it as current.

Within a set the read path is already a true II=1; the remainder is a FIXED
per-set bubble, so larger `n` amortizes it. Interconnect is NOT implicated (the
harness loops the token straight back and still reproduced the old 2.5).

The bubble was 3 cycles and is now 2. `74bc04e` removed one of them by dropping a
`preempts` attribute -- the `mem_nk` single-write-port cycle, where
`drain_pending_ack_dealloc` both `preempts phase7_store` and blocked
`phase8_issue_load_req`, losing one store AND one load issue. **That cause is
closed.**

The two remaining cycles share ONE root cause: load issue is fused with tile
hand-out through `rg_next_to_dequeue`, a single read cursor that stays Valid for
the whole set, so loads cannot run ahead into set k+1 while set k is still
draining. That accounts for the T+0 cycle directly and for the
ISSUE -> LOAD RSP -> DATA_OUT BRAM pipeline draining at the set boundary "for the
same reason as T+0". Unfuse them and `II -> 1`, i.e. **2x at the decode layer's
n=2**.

Measured effect of `74bc04e` end to end: naive 40,369 -> 34,828, **-13.7%** on
identical input. Note 25% II improvement yielded 13.7% fewer cycles -- sub-linear,
so II is dominant but not the only limiter.

NOTE: II is a THROUGHPUT lever, so it helps naive (demand 1.48/cycle) far more
than FA (demand 0.87/cycle, latency-bound on the serial recurrence).


---

## 5. Input data (real, generated by `-x`)

Sidecars for naive are ids 90/91/92, 32 entries each, 32-bit width:

    90.hex  idx      [0,1,2,...,31]
    91.hex  seq_len  [12,13,28,3,3,12,42,13,8,7,13,13,42,70,13,13,
                      4,12,7,43,7,6,13,128,81,7,4,13,80,3,128,6]   sum = 847 rows
    92.hex  offset   [22,12,15,27,27,29,1,4,18,17,10,10,3,13,5,31,
                      24,17,14,9,5,21,4,21,24,11,30,5,20,27,17,21]


---

## 6. Scaling knobs, measured

`ELASTICY_HEAD_DIM` gates `ELASTICY_NUM_HEADS` / `ELASTICY_QUERY_PER_KVHEAD`
(all three must be set together). Contexts:
`S_m = S_l = ceil(R/16)`, `S_O = ceil(R/16)*ceil(d/16)`, `R = query_per_kvhead`.

| head_dim | heads | qpk | hidden_dim | m/l ctx | O ctx |
|---|---|---|---|---|---|
| 16 | 8 | 1 | 128 | 1 | 1 | <- today's baseline |
| 16 | 16 | 16 | 256 | 1 | 1 |
| 16 | 32 | 32 | 512 | **2** | 2 | <- first config with m/l > 1 |
| 128 | 8 | 1 | 1024 | 1 | 8 |
| 128 | 32 | 32 | 4096 | 2 | 16 |

`rows >= 17` is required for m/l contexts, and `rows` must divide `num_heads`, so
the cheapest m/l interleaving sits at `hidden_dim = 512` — the regime where the
rms_norm buffer is load-bearing (`6ea44b0`: DEADLOCK 5,994 without it) and
currently broken. `head_dim=128` via `_fa_wide` deadlocks in phase 1 of 4 at
CC 3,475, 0/4 schedulers.

Real GQA ratios make the contexts lever unattractive regardless: Llama-3-8B
R=4, Llama-3-70B R=8, Qwen1.5-MoE R=1. KV-sequence chunking (flash-decoding)
scales with context length instead of head count.

---


---

# 7. What these numbers do NOT support

1. **No numerics, anywhere, and none are possible from Bluesim.** `mkALU`'s
   `compute_binary` returns `x + y` REGARDLESS OF OPCODE, so the merge's `exp` is
   never evaluated. Every result in this file is a DATAFLOW result. The
   `--detailed-step-perf` functional path currently panics on this program
   (`assertion left == right failed, left: [0, 128], right: [16, 128]`) for naive
   AND FA, so numeric validation is presently BLOCKED. See `NEXT_STEPS.md` item 2.
2. **Ragged lengths mean padding is non-empty**, so the inert ragged mask
   (GH#3/T5) distorts numerics in every row above. With UNIFORM lengths divisible
   by C, padding is empty and the chunked graph should match the unchunked one
   exactly -- that is the clean correctness test and it needs no masking.
3. **The shift-free merge trades numerical range for structure.** `m* = 0`
   replaces `m* = max_c m_c`; algebraically identical, but `exp(m_c)` has less
   headroom. Untestable per (1).
4. **`wr_grants = 21` in every run** (KVWrite stubbed to printers, issue #4), so
   write traffic is absent throughout. No roofline claim is possible.
5. **`IO-tile egress` is NOT HBM traffic.** It includes synthesized reader data
   and exceeded the 2 tiles/cycle peak at scale 2 (2.686, 3.056 tiles/cyc). Only
   `OC_CREDIT` measures memory. See `UTILIZATION_METHOD.md`.
6. **Reproducibility is ~13% run to run** and placement is nondeterministic; see
   section 6 below.
7. **head_dim >= 32 (hidden >= 512) does not run at all** -- naive included. See
   `WIDTH_INVESTIGATION.md`.

# 8. Corrections and refuted hypotheses

Recorded because each was asserted at some point and then disproved by
measurement. Do not re-derive these.

| claim | status |
|---|---|
| "C=8/C=16 deadlock at scale 4" | **WITHDRAWN** -- placement artifact. Three compiles of one config: one deadlocked at 10,285, two completed (186,278 / 185,878). |
| "The gap to naive will keep closing as context grows" | **REFUTED** -- 1.47x -> 1.55x, flat. The argument treated naive's cost as static while FA's amortised; in fact naive's marginal cost also fell (46.7 -> 24.5 cyc/tile). |
| "The C=4 dip is caused by short sequences degenerating the split" | **SUPERSEDED** -- at scale 4 C=4 is fully non-degenerate and the interior optimum persists. |
| "Ragged lengths cause the high-C failures" | **REFUTED** -- work-matched uniform vs ragged at C=8 differ by 0.6% (187,403 vs 186,278). |
| "Naive is padded in these tables" | **NO** -- padding is inside `if flash_decode_chunks > 1`. naive and C=1 walk the raw tile count. |
| "boundary-barrier capacity explains the hidden>=512 failure" | **REFUTED** -- hd32 is exactly at the 1024-tile budget and still deadlocks. |
| "the rms_norm buffer needs `passthrough`" | **REFUTED** -- a wash (better at hd32, worse at hd64). |
| "`qkv_gen.py`: buffer default-on is the BROKEN configuration" | **STALE** -- the storing buffer is strictly better than none at every width (3.2x/3.0x/5.5x further). |
| a two-point crossover extrapolation (~scale 7) | **REFUTED** -- naive's growth decelerated 2.14x -> 1.56x. |

## 8.1 Placement nondeterminism

The placer is nondeterministic AND annealing is wall-clock bounded, so two
compiles of the same config produce different programs. `HWSIM_PLACER_SEED` alone
is not enough; `HWSIM_ANNEAL_SECS` must be pinned too. `sweep_par.sh` and
`layer_v2.sh` pin both and print each arm's `instructions.hex` md5. Everything in
section 1 except scale-4 C=8/C=16 predates that fix, so those cycle counts carry
placement noise on top of the ~13% run-to-run variance. The qualitative
conclusions rest on spreads larger than that; the absolute numbers should be
re-run pinned before being quoted as canonical. See `NEXT_STEPS.md` item 6b --
a placement-dependent deadlock is a latent fragility, not just noise.
