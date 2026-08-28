# Decode-layer baseline statistics

Recorded 2026-08-27. Superproject `4958656`; submodules
elasticy `70dda75` (`fix/metadatagen-stream-bounds`),
hwsim `288dcd4` (`wip/pnr-passes-and-diagnostics`),
step_tl `f1a0462` (`working/fa-decode`).
Fabric binary built 11:14 from the elasticy branch.

Reproduce with `scripts/run_decode_layer.sh <prog>` — no env vars, no retag.
Utilization from `scripts/hbm_util.py <run.log>`.

---

## 1. Headline: the two working configurations

| | naive `dynamic_combined_elasticy` | FA `dynamic_combined_elasticy_fa` |
|---|---|---|
| **cycles** | **34,731** | **136,224** |
| documented reference | 40,663 (`a202dd1`) | 156,111 (`a202dd1`) |
| vs reference | **−14.6%** | **−12.7%** |
| off-chip read utilization | **56.8%** of peak | **38.9%** of peak |
| read-demand cycles denied | 23.0% | 10.6% |
| `rd_grants` | 39,481 | 105,862 |
| `rd_stalls` | 11,775 | 12,550 |
| `wr_grants` | 21 | 21 |
| total `Tag_Data` flits | 278,882 | 544,443 |
| config size | 157,785 B | 181,123 B |
| Scan contexts | (no Scan) | 3 Scans, all `num_contexts: 1` |
| parallel factors | `n=8` x3, `n=2` x1 | `n=8` x3, `n=2` x1 |

FA is ~3.9x naive's cycles. Not a bug: at `head_dim=16` the O accumulator is a
single 16x16 tile, so every Scan gets one context and the recurrence is serial
(`a202dd1`: ~2,441 cycles/step in the tail vs ~57 pipelined).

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

## 3. Fabric parameters (source of truth for the denominators)

    GRID_N = 4  ->  NUM_IO = 12, NUM_PMU = 36, OFFCHIP_CREDIT_CLIENTS (n_oci) = 48
    OFFCHIP_READ_REFILL_PER_CYCLE = 2      <- the "2 tiles/cycle peak"
    OFFCHIP_READ_BUCKET_MAX       = 2      <- cannot bank unused bandwidth
    OFFCHIP_READ_BURST_CREDITS    = 1      <- one grant costs one credit
    OFFCHIP_WRITE_REFILL_PER_CYCLE = 1
    INTERCONNECT_CREDIT_SLOTS = 14         <- hard-capped at 15 (4-bit field)
    MAX_PARALLEL_HEADS = 32                <- raised 8 -> 32 by elasticy 74bc04e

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

## 5. Input data (real, generated by `-x`)

Sidecars for naive are ids 90/91/92, 32 entries each, 32-bit width:

    90.hex  idx      [0,1,2,...,31]
    91.hex  seq_len  [12,13,28,3,3,12,42,13,8,7,13,13,42,70,13,13,
                      4,12,7,43,7,6,13,128,81,7,4,13,80,3,128,6]   sum = 847 rows
    92.hex  offset   [22,12,15,27,27,29,1,4,18,17,10,10,3,13,5,31,
                      24,17,14,9,5,21,4,21,24,11,30,5,20,27,17,21]

## 6. What these numbers do NOT support

1. **No published cycle count.** Reproducibility is ~13% (see
   `WORKING_CONFIG.md`): naive 40,013 vs 34,731 and FA 156,324 vs 136,224 across
   runs whose only tree delta was provably inert. Two identical pnr invocations
   also produced different config md5s. Resolve before quoting a number.
2. **No roofline claim.** `wr_grants = 21` against ~100k reads — the KV write
   path is absent from the graph entirely (`Tag_KVWrite` count = 0), so write
   traffic is ~0. Issue #4 lists KVWrite as open.
3. **No numerics.** Bluesim cannot check them: `mkALU` is a stub
   (`compute_binary` returns `x + y` regardless of opcode), `mkAR_Linear` has no
   `$fopen` and synthesizes, `mkKvCacheRead` emits `HELLO_FROM_IO_RD`. A green
   run means "drains with consistent end tokens".
4. **IO-tile flit counts are NOT HBM traffic**, for the reason in (3). Only the
   `OC_CREDIT` counters measure memory. Counting IO flits against the 2/cycle
   peak yields 121%/140%/229% — all artifacts.

## 7. Full cycle-count history (same fabric unless noted)

### naive
| config | cycles |
|---|---|
| old fabric `1d85345` + old compiler (CompileLayer recipe) | 40,369 |
| new fabric + old compiler config | 34,828 |
| step_tl #8 `555b483` + retag | 33,834 |
| step_tl #12 `3b507aa` + knob + retag | 34,907 |
| step_tl HEAD + knob + retag | 34,690 |
| committed branches + retag | 33,837 |
| out-of-the-box, no retag, `NO_NORM_BUFFER=1` | 40,013 |
| **out-of-the-box, no env vars (final)** | **34,731** |
| `74bc04e`'s own report | 34,896 |

### FA
| config | result |
|---|---|
| step_tl #8, splice ON, + retag | 136,372 |
| step_tl #8, splice OFF, + retag | 136,453 |
| step_tl #12 + retag | 136,393 |
| committed branches + retag | 156,231 |
| out-of-the-box, no retag | 156,324 |
| **out-of-the-box, no env vars (final)** | **136,224** |
| `74bc04e`'s own report | 155,893 |
| step_tl HEAD (`bf59198`) | DEADLOCK 24,705 |
| step_tl #11 `e59ea0f` | DEADLOCK 140,072 |
| all-old vintage (hwsim `0b7ad4a` + step_tl `fb77fb8`, old fabric) | DEADLOCK 139,866 |
| step_tl #8, earlier run | LIVELOCK past 175,060 |

The upstream barrier splice (hwsim `39afc0b`) is **null at this size**:
136,372 on vs 136,453 off, 0.06%. Its rationale is width-dependent
(`batch x hidden_dim/16` -> `2 x head_dim`), so it should matter at
intermediate/full widths.

`EliminateSingletonBroadcastPass` costs FA **~14.5%**: 136,393 without vs
156,231 with, same step_tl. Removing 6 Broadcast nodes tightens the critical
path.

## 8. Scaling knobs, measured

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
