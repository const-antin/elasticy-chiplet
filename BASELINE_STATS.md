# Decode-layer baseline statistics

## READ THIS FIRST -- where the CURRENT numbers are

This file grew by accretion and the early sections are now HISTORY. For current
results go straight to:

| you want | go to |
|---|---|
| **the headline comparison, naive vs flash decoding, both scales** | **section 11** |
| longer-sequence C sweep (scale 2), and why C has an interior optimum | section 10 |
| flash decoding at scale 1, the A/B vs the deadlocking control | section 9 |
| how "read util" / "stall %" are actually computed | `UTILIZATION_METHOD.md` |
| what flash decoding is and why the merge is valid | `FLASH_DECODE_EXPLAINED.md` |
| what to do next | `NEXT_STEPS.md` |

**Sections 1-8 are SUPERSEDED for headline numbers.** They predate flash decoding
and their FA figures (136,224 cycles, 38.9% read util) are the C=1 unchunked path
measured at scale-1 lengths. They are kept, not deleted, because sections 2-4, 6
and 8 are still the only record of the demand-bound analysis, the fabric
parameters that set every denominator, the II model, and the measured scaling
knobs -- and section 6's list of what the numbers do NOT support still applies in
full to everything below it.

Two corrections to carry forward when reading the old sections:
- Section 9.5's explanation of the C=4 dip (short sequences) is SUPERSEDED by
  section 10.3.
- Section 1's "FA is ~3.9x naive" is a scale-1, C=1 figure. At scale 2 with C=4
  the ratio is 1.54x and closing (section 11.1).

---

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

---

# 9. FLASH DECODING (added 2026-08-29)

Chunked FlashAttention decode now COMPLETES on the fabric. Config:
`ELASTICY_FLASH_DECODE_CHUNKS=<C>` and `HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1`.
Nothing else — no rank knobs, no BSV change, no fabric rebuild.

The shift-free merge is now the DEFAULT for `chunk_factor > 1` (it was
`ELASTICY_FLASH_DECODE_EXPW_MERGE=1` while under test), following this tree's own
convention that the working path should be the default. It is inert at C=1, which
builds no merge at all. Opt out with `ELASTICY_FLASH_DECODE_MAXSHIFT_MERGE=1` for
the textbook max-shift epilogue, which has better exponent headroom but does not
run on the fabric.

Reproduce: `scripts/flash_decode_drivers/run_queue.sh <C> "lbl:HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1 ELASTICY_FLASH_DECODE_EXPW_MERGE=1"`

## 9.1 Headline: scan-loop initiation interval vs chunk factor

Each KV tile is exactly one scan step, so **cycles / KV tile IS the scan loop's
effective initiation interval.** KV tile counts are the real ragged per-request
lengths (32 requests), taken from each run's own log, not assumed equal.

| | C=1 | C=2 | C=4 |
|---|---|---|---|
| `num_contexts` per Scan | **1** | **2** | **4** |
| cycles | 183,432 | **73,457** | **66,933** |
| KV tiles processed | 847 | 864 | 892 |
| **cycles / KV tile (scan II)** | **216.6** | **85.0** | **75.0** |
| **speedup vs C=1 (work-normalized)** | 1.00x | **2.55x** | **2.89x** |
| max scan trip count (`max_i`) | 127 | 63 | 31 |
| configs activated | 133 | 142 | 142 |
| `commit_discard` (contexts retired) | 768 | 1,536 | 3,072 |
| `rd_grants` (OC_CREDIT, real HBM) | 118,233 | 72,807 | 62,116 |
| **HBM read utilization** | **32.2%** of peak | **49.6%** of peak | **46.4%** of peak |
| read stall % | 9.5% | 11.2% | **16.4%** |
| `wr_grants` | 21 | 21 | 21 (KVWrite stubbed, issue #4) |

This is the utilization barrier from section 1 being removed. That section
recorded FA at C=1 as "3 Scans, all `num_contexts: 1`" with a serial recurrence
(~2,441 cycles/step in the tail vs ~57 pipelined). Chunking gives each Scan C
INDEPENDENT recurrences to interleave, and `num_contexts` tracks C exactly
(verified in each run's own `PackedConfigs.bsv` snapshot, 1/2/4). `max_i` halving
per doubling of C (127 -> 63 -> 31) confirms the recurrence really is being split.

`commit_discard = 768 x C` exactly, confirming all C chunk contexts run and retire.

**Diminishing returns at C=4 are workload-limited, not fundamental**: C=1->2
gives 2.55x but C=2->4 only adds 13% (85.0 -> 75.0 cycles/tile). At these
sequence lengths C=4 already splits 5 of 32 requests into single-tile chunks
(section 9.5), which have no recurrence left to overlap. Whether C>=4 pays off at
realistic context lengths is UNTESTED -- there is 16x headroom to the cache
ceiling.

## 9.2 The A/B that proves the merge fix

Same tree, same seed, same fabric, ONLY `ELASTICY_FLASH_DECODE_EXPW_MERGE`
differs:

| arm | result | cycles | act | 
|---|---|---|---|
| `expwL_c2` (fix on) | **Test complete** | 73,457 | 142 |
| `stockL_c2` (fix off) | **DEADLOCK DETECTED** | 10,546 | 131 |

## 9.3 Completion verified, not a silent `$finish`

The fabric can assert with no output and exit 0, so every arm was checked:

| check | C=1 | C=2 | C=4 |
|---|---|---|---|
| `DEADLOCK` mentions | 0 | 0 | 0 |
| ERROR / FATAL / assert | 0 | 0 | 0 |
| `commit_discard` (contexts retired) | 768 | 1,536 | 3,072 |
| `rd_grants` > 0 (fabric really read memory) | yes | yes | yes |
| spin ratio `i1/(i3+1)` | — | 1.28 | — |

`commit_discard` is the decisive one: it equals `768 x C`, i.e. every scan context
retired, so the run ended because the work finished.

## 9.4 What these numbers do NOT support

1. **No numerics claim, and none is possible here.** Section 6.3 applies
   unchanged: `mkALU` is a stub whose `compute_binary` returns `x + y`
   REGARDLESS OF OPCODE. So Bluesim never evaluates the merge's `exp` at all.
   These are drainage / dataflow results only.
2. **The `EXPW` merge trades numerical range for structure.** It uses the fact
   that the softmax shift cancels exactly, so `m* = 0` replaces
   `m* = max_c m_c`. Algebraically identical, but `exp(m_c)` has less headroom
   than `exp(m_c - max)`. Untestable on Bluesim per (1). A merge that keeps a
   shared shift WITHOUT reintroducing the reconvergence (streaming pairwise fold)
   is the proper fix.
3. **CORRECTED: the first draft of this section quoted `wr_grants` of
   180 / 72 / 66.** Those were line counts from a grep that matched one summary
   line per run, not counter values. `scripts/hbm_util.py` reads the real
   `OC_CREDIT` counters: `wr_grants = 21` in ALL THREE runs (KVWrite is stubbed
   to printers, issue #4, exactly as section 6.2 records). Any conclusion drawn
   from 180/72/66 is void -- including a draft claim that write grants were a
   "spill indicator" explaining the speedup. Never line-count a counter.
4. **The read-count drop is measured but UNEXPLAINED.** `rd_grants` falls 118,233
   -> 72,807 -> 62,116 while KV work is flat (847 / 864 / 892 tiles), i.e. 1.62x
   fewer off-chip reads for the same work at C=2. Better on-chip reuse is a
   plausible story but is NOT established here. Note the utilization arithmetic
   is self-consistent either way: 2.50x fewer cycles / 1.62x fewer reads = 1.54x
   utilization, which matches 32.2% -> 49.6%.
5. **C=8 is not measured on the layer.** It drains in isolation (L4) only.
6. **Reproducibility caveat from section 6.1 still applies** (~13% run-to-run,
   placer nondeterminism). `HWSIM_PLACER_SEED=42` and `HWSIM_ANNEAL_SECS=30` were
   pinned for all three arms, but no cycle count here should be quoted as
   canonical without a repeat.

## 9.5 HBM read bandwidth: the demand-bound regime is relieved, then re-binds

Section 2 recorded the C=1 decode layer as DEMAND-bound rather than
bandwidth-bound (FA at 38.9% of peak with only 10.6% of read-demand cycles
denied). Flash decoding converts that idle bandwidth into used bandwidth:

| C | HBM read util | read stall % | scan II (cyc/KV tile) |
|---|---|---|---|
| 1 | 32.2% | 9.5% | 216.6 |
| 2 | **49.6%** | 11.2% | 85.0 |
| 4 | 46.4% | **16.4%** | 75.0 |

C=1 -> C=2 is the intended result: utilization rises 1.54x while the stall rate
barely moves (9.5% -> 11.2%), which is what "the machine was starved for work,
not for bandwidth" looks like.

**C=4 inverts it** on THIS workload: utilization falls (49.6% -> 46.4%) while
stalls rise (11.2% -> 16.4%).

**Do NOT read that as a knee in the design.** These sequence lengths are
unrealistically short, and at C=4 the split is already degenerating:

| | median tiles/chunk | requests with <2 tiles/chunk |
|---|---|---|
| C=1 | 16.0 | 0 / 32 |
| C=2 | 8.0 | 0 / 32 |
| C=4 | 4.0 | **5 / 32** |
| C=8 | 2.0 | **15 / 32** |

Per-request KV tiles are
`[4,4,4,4,4,8,8,8,8,8,8,8,12,12,12,16,16,16,16,16,16,16,16,28,44,44,44,72,80,84,128,128]`
-- median 16 tiles = **512 tokens**, mean 27.9. A chunk with one KV tile has no
recurrence left to overlap, so at C=4 a sixth of the batch contributes nothing
but merge overhead, and at C=8 nearly half does.

The cache ceiling is `maxN = 8224` tokens at `tile_seq_len = 32`, i.e. 257
tiles/request -- **16x more context than the median request here**. The C>=4
behaviour is therefore untested at realistic lengths, and the honest reading is
"C=4 buys little AT 512-token median context", not "C=4 buys little". The
long-context sweep is the experiment that settles it.

Caveat: `IO-tile egress` (0.873 / 2.686 / 3.056 tiles/cyc) is NOT HBM traffic --
it includes synthesized reader data and exceeds the 2 tiles/cycle peak at C=2 and
C=4, which is the artifact section 6.4 warns about. Only the `OC_CREDIT` figures
above measure memory.

## 9.6 Out-of-the-box verification, and naive as the comparison point

Both layers run from a clean checkout with no env vars
(`scripts/run_decode_layer.sh <prog>`), on the committed pointers
`elasticy=70dda75 hwsim=0804081 step_tl=996332b`:

| config | cycles | read util | read stall % | note |
|---|---|---|---|---|
| naive `dynamic_combined_elasticy` | 34,010 | **53.4%** | **24.5%** | matches the 34,731 baseline within 2% |
| FA C=1 | 183,432 | 32.2% | 9.5% | |
| FA C=2 | 73,457 | 49.6% | 11.2% | |
| FA C=4 | 66,933 | 46.4% | 16.4% | |

**Naive still wins on cycles at this context length** -- 34,010 vs FA C=2's
73,457, i.e. 2.16x. Flash decoding closes most of the 3.9x FA-vs-naive gap
recorded in section 1, but not all of it.

The more interesting number is the STALL RATE. Naive runs at 53.4% of peak read
bandwidth but stalls on **24.5%** of read attempts; FA C=2 reaches nearly the
same utilization (49.6%) at **11.2%**. Naive is much closer to memory-bound,
while FA + flash decoding has roughly twice the headroom left. Combined with FA's
O(1)-in-N state versus naive's single-shot softmax needing the whole score row,
that is the argument for a crossover at longer context -- and it is an ARGUMENT,
not a measurement. Median context here is 512 tokens against a 8,224-token
ceiling (section 9.5), so the regime where FA should win is entirely untested.

**The experiment that would settle it:** a context-length sweep at fixed batch,
naive vs FA C=1 vs FA C=4, out to the maxN ceiling, reporting cycles, read
utilization and stall rate. If naive's stall rate climbs toward saturation while
FA's stays flat, the crossover is real and locatable.

---

# 10. LONGER SEQUENCES (scale 2), and the C sweep that supersedes section 9.5

`ELASTICY_SCALE_SEQ=2` doubles every request's real token count and KEEPS the
ragged distribution's shape (uniform lengths were tried and rejected as
unrealistic). Batch 32, same as sections 9.1/9.5, so the numbers compare directly.

Workload: 32 requests, tokens 182 / **776** / 8,170 (min/median/max) -- 2x the
scale-1 388 median and 4,085 max, a 45x ragged spread, longest request at the
`maxN` ceiling. Real KV tiles 1,679 (scale 1: 847).

## 10.1 Results -- an INTERIOR OPTIMUM at C=4-8, not a plateau

All arms `Test complete`, ERR=0, and `commit_discard = 768 x C` exactly
(768 / 1,536 / 3,072 / 6,144 / 12,288), i.e. every scan context retired.

| C | cycles | padded KV tiles | cyc/KV tile | speedup | read util | stall % | rd_grants | reads/KV tile |
|---|---|---|---|---|---|---|---|---|
| 1 | 302,725 | 1,679 | 180.3 | 1.00x | 30.6% | 12.5% | 185,378 | 110.4 |
| 2 | 136,370 | 1,694 | 80.5 | 2.24x | 45.1% | 15.3% | 122,875 | 72.5 |
| **4** | **111,977** | 1,728 | 64.8 | **2.78x** | 40.6% | 18.0% | **90,948** | **52.6** |
| **8** | 114,122 | 1,784 | **64.0** | **2.82x** | **45.7%** | 18.0% | 104,282 | 58.5 |
| 16 | 134,512 | 1,888 | 71.2 | 2.53x | 37.9% | 21.4% | 101,945 | 54.0 |

`max_i` = 255 at C=1, confirming the deepest scan really is 256 tiles.

## 10.2 The dominant effect is FEWER READS, not higher utilization

Read utilization rises (30.6% -> ~45%) but NON-monotonically, because
`util = reads / (2 * cycles)` and both terms move. The larger and cleaner effect
is off-chip read traffic per unit work: **110.4 -> 52.6 reads/KV tile at C=4, a
2.1x reduction.** C=4 is simultaneously the fastest AND the lightest on memory,
which is why its utilization reads LOWER than C=8's.

Stall rate climbs monotonically with C (12.5 -> 15.3 -> 18.0 -> 18.0 -> 21.4%).
That is the mechanism that closes the inverted-U: past C=8 the memory path is
pressured enough to outweigh further interleaving.

Higher C also does strictly more work -- padding each request up to a multiple of
C inflates the KV walk (+0.9% at C=2, +2.9% at C=4, +6.3% at C=8, **+12.4% at
C=16**) and the merge finals volume is `regions x C` (64 -> 1,024 from C=1 to 16).

## 10.3 CORRECTIONS this sweep forces

**(a) Section 9.5's explanation of the C=4 dip is SUPERSEDED.** It attributed the
flat C=2->C=4 at scale 1 to unrealistically short sequences degenerating the
split. At scale 2 C=4 is FULLY non-degenerate (0/32 requests below 2 tiles per
chunk) and C=4 still beats C=2 by only ~19% in cyc/KV tile, with C=8 flat and
C=16 worse. Degeneracy was at most a contributor; the real shape is an interior
optimum set by padding + merge overhead + memory pressure, under an Amdahl
ceiling from the non-attention work (qkv_gen / o_proj / MoE / RMS norm) that
chunking does not touch. Measured peak 2.82x against `1/(1-f)` = 2.50x at
f = 0.6.

**(b) Longer context does NOT increase flash decoding's relative advantage.**
This was predicted here and is refuted:

| | C=1 cyc/tile | best chunked | speedup |
|---|---|---|---|
| scale 1 | 216.6 | 75.0 (C=4) | **2.89x** |
| scale 2 | 180.3 | 64.0 (C=8) | **2.82x** |

Everything got more efficient at longer context, but C=1 improved MOST
(216.6 -> 180.3, -17%), because longer scans amortise the ring latency for the
unchunked case too. So the ratio slightly SHRANK. Absolute efficiency improves
with context; the advantage over C=1 does not. Do not build a "scales with
context" claim on this data.

**(c) A mid-sweep "~4% band / Amdahl plateau" reading was wrong.** It was taken
when only the two FASTEST arms had reported. The final spread is 22%
(64.0 to 80.5 cyc/KV tile). Never read a sweep from its early finishers.

## 10.4 What this does NOT support

1. No numerics, as always: `mkALU` returns `x + y` regardless of opcode.
2. Ragged lengths mean padding is non-empty, so the inert mask (GH#3/T5) does
   distort numerics here -- unlike a uniform-length run, where padding is empty.
   These are dataflow and bandwidth results.
3. `wr_grants = 21` in every arm (stubbed KVWrite, issue #4); write traffic absent.
4. The four C>1 arms ran CONCURRENTLY (private stage dirs, `sweep_par.sh`), so
   their WALL-CLOCK times are not comparable to each other. Cycle counts are
   unaffected and every metric here derives from cycles.
5. Reproducibility caveat from section 6.1 still applies (~13% run to run).

---

# 11. CONSOLIDATED: naive vs flash decoding, both scales

Every configuration measured on this fabric, in one place. `cyc/tile` and
`reads/tile` normalise by KV tiles actually walked (padded, where C > 1), which is
what makes the rows comparable. Reproduce with
`scripts/run_decode_layer.sh dynamic_combined_elasticy` and
`scripts/flash_decode_drivers/sweep_par.sh`; add `ELASTICY_SCALE_SEQ=2` for scale 2.

## Scale 1 -- tokens 91 / 388 / 4,085 (min/median/max), 847 KV tiles

| config | cycles | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|
| **naive** | **34,010** | **40.2** | **42.9** | 53.4% | 24.5% |
| FA C=1 | 183,432 | 216.6 | 139.6 | 32.2% | 9.5% |
| FA C=2 | 73,457 | 85.0 | 84.3 | 49.6% | 11.2% |
| FA C=4 | 66,933 | 75.0 | 69.6 | 46.4% | 16.4% |

## Scale 2 -- tokens 182 / 776 / 8,170, 1,679 KV tiles

| config | cycles | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|
| **naive** | **72,827** | **43.4** | 58.4 | **67.3%** | 21.2% |
| FA C=1 | 302,725 | 180.3 | 110.4 | 30.6% | 12.5% |
| FA C=2 | 136,370 | 80.5 | 72.5 | 45.0% | 15.3% |
| **FA C=4** | **111,977** | 64.8 | **52.6** | 40.6% | 18.0% |
| FA C=8 | 114,122 | **64.0** | 58.5 | 45.7% | 18.0% |
| FA C=16 | 134,512 | 71.2 | 54.0 | 37.9% | 21.4% |

## 11.1 naive still wins on cycles, but FA scales better

| | naive | FA C=4 |
|---|---|---|
| growth, scale 1 -> scale 2 (2x the KV work) | **2.14x** | **1.67x** |
| naive's cycle advantage | 1.97x | **1.54x** |

Naive grows SUPER-linearly with context (2.14x for 2x work); FA grows
SUB-linearly (1.67x). That is the O(N)-storage single-shot softmax versus FA's
O(1) running state, showing up directly in cycles. The gap narrowed from 1.97x
to 1.54x over one doubling.

## 11.2 Memory traffic has ALREADY crossed over

| reads per KV tile | naive | FA C=4 |
|---|---|---|
| scale 1 | **42.9** | 69.6 (FA 62% worse) |
| scale 2 | 58.4 | **52.6** (FA 10% BETTER) |

At scale 1 naive touched far less memory per unit work. At scale 2 flash decoding
is already lighter. Naive's reads/tile grew 36% (42.9 -> 58.4) while FA C=4's FELL
24% (69.6 -> 52.6). So on the metric that matters for a memory-bound accelerator,
flash decoding overtakes naive at ~776-token median context, well before the
cycle crossover.

Corroborating: naive is now at **67.3% of peak read bandwidth with 21.2% stalls**
-- the most memory-saturated configuration measured anywhere in this document.
FA C=8 delivers nearly the same cycle count as C=4 at 45.7% utilization and 18.0%
stalls. Naive is close to its bandwidth ceiling; FA is not.

## 11.3 Where the cycle crossover might be -- WEAK, two points only

Extrapolating the growth ratios (2.14x vs 1.67x per doubling) puts the cycle
crossover ~2.7 doublings beyond scale 1, i.e. around scale 7: median ~2,600
tokens, longest request ~27,000 tokens.

Treat that as an order-of-magnitude hint, NOT a prediction:
- It is a two-point fit. Two points cannot distinguish a power law from a curve
  that flattens, and naive's growth exponent is exactly the thing most likely to
  change once it saturates bandwidth (already at 67.3%).
- ~27,000 tokens needs `maxN` far above today's 8,224, so the cache must grow
  before it can even be measured.
- A third point (scale 4) would test the fit cheaply and is the obvious next
  measurement.

## 11.4 What this does NOT support

1. No numerics anywhere: `mkALU` returns `x + y` regardless of opcode.
2. Ragged lengths mean padding is non-empty, so the inert mask (GH#3/T5) distorts
   numerics in every FA row. Dataflow and bandwidth only.
3. `wr_grants = 21` throughout (stubbed KVWrite, issue #4) -- no write traffic.
4. The four scale-2 FA C>1 arms ran CONCURRENTLY, so wall-clock times are not
   comparable; all metrics here derive from cycle counts, which are unaffected.
5. Section 6.1's ~13% run-to-run reproducibility applies to every cycle count.

---

# 12. SCALE 4 (4x context): the naive gap is STABLE, and the optimum C GROWS

`ELASTICY_SCALE_SEQ=4`, batch 32, ragged. Tokens 364 / 1,552 / **16,340**
(min/median/max), 3,342 real KV tiles, longest request 511 tiles. `maxN`
auto-scales to 16,384.

| config | cycles | padded tiles | cyc/tile | vs naive |
|---|---|---|---|---|
| **naive** | 113,624 | 3,342 | **34.0** | 1.00x |
| FA C=1 | 515,434 | 3,342 | 154.2 | 4.54x |
| FA C=2 | 316,748 | 3,358 | 94.3 | 2.77x |
| **FA C=4** | **176,635** | 3,388 | **52.1** | **1.53x** |
| FA C=8 | 185,878 | 3,456 | 53.8 | 1.58x |
| FA C=16 | 202,997 | 3,568 | 56.9 | 1.67x |

Placement: C=8 and C=16 are PINNED (seed 42, anneal 30s). naive, C=1, C=2 and C=4
came from the earlier unpinned batch -- see 12.3.

**Chunking speedup (best FA vs FA C=1) is STABLE at ~2.9x across all three
scales**, which is the cleanest single statement of what flash decoding buys on
this fabric:

| | FA C=1 | best chunked | speedup |
|---|---|---|---|
| scale 1 | 216.6 | 75.0 (C=4) | **2.89x** |
| scale 2 | 180.3 | 64.0 (C=8) | **2.82x** |
| scale 4 | 154.2 | 52.1 (C=4) | **2.96x** |

Note FA C=1 improves on its own with context (216.6 -> 180.3 -> 154.2 cyc/tile):
longer scans amortise the ring latency even without chunking. Chunking then
delivers a further ~2.9x on top, consistently.

So two things hold simultaneously and should be stated together: **chunking works
and its benefit is stable**, while **the residual gap to naive is also stable at
~1.5x** (section 12.2). The first is the achievement; the second is structural
(`head_dim=16`, on-chip score row) and is what `NEXT_STEPS.md` items 0a/0b
target.

## 12.1 The optimum C grows with context

| | C=2 -> C=4 penalty |
|---|---|
| scale 2 | 1.24x |
| scale 4 | **1.81x** |

C=2 costs 94.3 cyc/tile at scale 4, nearly DOUBLE C=4's 52.1. Mechanistically:
at scale 4 a two-way split still leaves chunks of up to 128 KV tiles, so the
serial chain per chunk is long and two-way parallelism no longer covers the ring
latency. Four-way does.

Design consequence: **the right C is a function of sequence length**, and with a
45x ragged spread within a single batch no global C is right for every request.
This is now motivated by data at two scales, not just by the degeneracy argument
-- see `NEXT_STEPS.md` item 4 (per-request C).

## 12.2 The naive gap is STABLE across 4x context -- prediction refuted

| | naive cyc/tile | best FA cyc/tile | ratio |
|---|---|---|---|
| scale 1 | 40.2 | 75.0 (C=4) | 1.87x |
| scale 2 | 43.4 | 64.0 (C=8) | 1.47x |
| scale 4 | 34.0 | 52.1 (C=4) | 1.55x |

**A prediction recorded in section 11.1 is REFUTED.** That section argued the gap
would keep closing, on the grounds that flash decoding's MARGINAL cost was only
15% worse than naive's (53.9 vs 46.7 cyc/tile) so its larger fixed overhead
should amortise away. It did not: 1.47x -> 1.55x, flat.

Why the argument was wrong: it treated naive's cost structure as static while
FA's improved. In fact BOTH amortised -- naive's marginal cost fell from 46.7 to
24.5 cyc/tile over the same interval. When both improve proportionally the ratio
is stable.

The corrected reading is more useful: **at `head_dim=16` flash decoding sits a
stable ~1.5x behind naive across a 4x context range.** A ratio that is flat over
4x context is evidence the limiter is STRUCTURAL, not scale-dependent -- i.e. the
score row fitting on-chip and `head_dim=16` giving one context per Scan
(`NEXT_STEPS.md` items 0a/0b), not anything that more context will fix.

## 12.3 Two corrections and one refuted hypothesis

**(a) "C=8 and C=16 deadlock at scale 4" -- WITHDRAWN.** Placement artifact. The
same C=8 config compiled three times gave three placements: one deadlocked at
cycle 10,285, the other two completed (186,278 and 185,878). `sweep_par.sh` did
not pin `HWSIM_PLACER_SEED`/`HWSIM_ANNEAL_SECS` at the time; it does now and
prints each arm's program md5. See `NEXT_STEPS.md` item 6b -- a
placement-dependent deadlock is a latent fragility worth investigating, not just
noise to pin away.

**(b) Ragged lengths are NOT the cause of anything.** A work-matched A/B at C=8,
scale 4:

| | cycles | tiles | cyc/tile |
|---|---|---|---|
| uniform (3,327 tok each) | 187,403 | 3,328 | 56.3 |
| ragged (scale-4 dist) | 186,278 | 3,342 | 55.7 |

0.6% apart. The hypothesis that short chunks at high C let contexts from adjacent
requests with disagreeing trip counts overlap and stall `Select` (shared
`rg_step`/`rg_mx`) is REFUTED.

**(c) The scale-2 C sweep was also unpinned**, so its interior-optimum conclusion
(section 10.1) carries placement noise. Its 22% spread exceeds the ~13%
documented run-to-run variance so the conclusion likely survives, and scale 4
independently reproduces C=4 as the optimum -- but a pinned re-run is still owed.
