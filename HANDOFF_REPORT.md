> **SUPERSEDED (2026-08-30) — read `START_HERE.md` first.** Kept for history; statements below may be false. This document predates chunked flash decoding draining on the fabric and the C=1 numeric validation.

# Elasticy FlashAttention Decode Layer — Status, Bugs, and Roadmap

*Written 2026-08-26. Intended as a thinking aid for a reader who will NOT edit code.
Confidence is marked throughout: **[measured]**, **[inferred]**, **[retracted]**.
Anything marked retracted was previously asserted by me and later disproved — those
are included deliberately, because several were plausible and wrong.*

---

## 0. One-paragraph summary

The decode layer implements real online-softmax FlashAttention (three `Scan`
loops: running max `m`, denominator `ℓ`, output accumulator `O`). **Right now
nothing completes.** Attention enters an infinite loop — a perfectly constant
flit rate forever — so no configuration drains in Bluesim, and therefore no
performance number is trustworthy. The cause is localized to 9 fabric commits
and is under active bisection. Separately, two structural findings dominate the
longer-term picture: **scan interleaving cannot be reached through the head axis
on any real model** (arithmetic in §5), and **masking is blocked by a stream
synchronization problem, not by arithmetic** (§6). Bluesim can never validate
numerics because the ALU is a stub; layer-scale dfsim can, and works today (§7).

---

## 0b. LATE-BREAKING: there is no working baseline at ANY workload size

**This supersedes the "regression" framing in §1.** A workload ladder (no rebuilds,
~6 min per rung) shows nothing drains:

| rung | pnr | lastCC | attn flits | outcome |
|------|-----|--------|-----------|---------|
| batch 1, 1 token | ok | 2,006 | 3 | **quiescent** (sim ends, all rules idle) |
| batch 1, 32 tokens | ok | 1,961 | 3 | **quiescent** |
| batch 4, 32 tokens | **PNR FAIL** | -- | -- | tile x-dim 4 not a multiple of 16 |
| batch 32, 32 tokens | ok | 60,547 | 20,630 | **looping** (~3,635/10k, flat) |
| batch 32, real | ok | >122,000 | flat ~6,955/20k | **looping** |

So "regression from commit X" was the wrong frame from the start, and the
nine-commit elasticy bisection was chasing a ghost. **The 156,111 reference was
never reproduced in this environment, and CHECKLIST's own table marks that row
`unseeded / comparable? no`.** Establishing a reproducible baseline should have
been the first task, not the last.

**Two failure modes, previously conflated:**
- **active looping** -- constant flit rate forever (batch 32)
- **silent quiescence** -- every rule stalls and Bluesim simply exits, printing
  nothing. The 5,000-idle-cycle watchdog cannot fire because the design has
  stopped. So "no terminal line" does NOT imply a long run.

**The tiny case is the tractable target.** batch 1 / 32 tokens fails in 1,961
cycles with a 2 MB log: 61 streams, **56 ENDED, only 5 stuck**, QKV clean
(sids 0/1/2, 256 flits, ET=4, done by CC 1,267). Frontier, identified via
`HWSIM_SID_MAP` (not guessed):

    PMU sid=20  [Bufferize#305, Flatten#51-53]        ctx=5   last CC 1961
    MMU sid=5   [Map#166, Accum#410]                  ctx=9   last CC 1901
    CU  sid=13  [Map#363, Map#367, Broadcast#368]     ctx=8   last CC 1480
    CU  sid=14  [Map#145, Broadcast#146]              ctx=8   last CC 1460
    PMU sid=43  [Counter#364, Select#365, Broadcast#366]  ctx=8  last CC 1415  <- A SCAN GROUP

`MMU sid=3 [Map#138, Accum#360]` and `sid=4 [Map#151, Accum#377]` -- the attention
matmuls -- produce **zero** flits. Scan groups sid=44 and sid=45 ended; **sid=43
did not**. All three Selects are `num_contexts: 1`; all three Counters are
`{input_idx: Invalid, output_idx: 2, max: 8}` while `seq_len_tiled = 2`.

**Batch is a tile x-dimension**, so legal batches are **1 or multiples of 16**
(1/16/32/48/64). batch 4 and 8 panic in the downtiler. Use 16/32/64 in any matrix.

**Both targeted fixes are EXONERATED** (kept anyway, both are correct):
- `DEBUG_IC_STATS` restored to 0 -- `53efc00` had flipped it during a supposedly
  pure relocation. Still loops.
- `7b36525`'s unguarded PMU/RMU diagnostic state moved behind
  `` `ifdef RMU_GATE_DIAG `` / `` `ifdef PMU_STALL_DIAG_EXTRA ``. Still loops.

**MEASUREMENT WARNING, hit three times:** `ET_ACK`, `Counter computed output`,
`STALLED`, `SELECT_CFG` are all emitted by flag-gated displays. Counting them with
the flag at 0 yields 0 and means **nothing**. Before drawing any conclusion from
the absence of a log line, check the flag. Use un-gated signals (interconnect flit
counts per sid) instead.

## 1. The blocking bug: attention never terminates

**[measured]** Per-MMU flits bucketed by 40,000 cycles, small model, batch 32:

```
  sid    0k     40k     80k    120k    160k    200k
    0   512      0       0       0       0       0    QKV, done CC 1,395, ET=4
    1   512      0       0       0       0       0    QKV, done, ET=4
    2   512      0       0       0       0       0    QKV, done, ET=4
    3 12898  13912   13912   13914   13915   13915    attention: CONSTANT, ET=0
    4 12558  13912   13914   13914   13914   13914    attention: CONSTANT, ET=0
    5    18      0       0       0       0       0    downstream: STARVED, ET=0
```

- **QKV is healthy** — completes in the first bucket with EndTokens.
- **The attention matmuls never end.** ~13,913 flits per 40k cycles, perfectly
  flat for the whole run. Expected total for `QKᵀ` is ~3,400
  (847 KV tiles × 2 tiles × 2 kv_heads); it emits 12,898 in the *first* bucket.
- **Everything downstream starves** (sid=5: 18 flits, dead since CC 4,029).
- 5 stalled rank-15 barriers (`rel_on_et=1`) wait forever for an EndToken.
  `min sets_free = 99`, so **this is not a capacity problem.**

**Not slow — broken.** A shrunk workload (`ELASTICY_UNIFORM_TOKENS=32` → 64 KV
tiles instead of 847, 13× less attention work) also fails to terminate.

### Bisection state

Known-good reference: superproject `1ca2943` (08-24 17:14) recorded FA at
**156,111** cycles. Naive attention finishes at **40,663**.

| scope | commits | status |
|---|---|---|
| total range | 43 | narrowed |
| step_tl | 10 | **cleared** |
| hwsim (compiler) | 24 | **cleared** |
| **elasticy (fabric)** | **9** | **confirmed location** |

**[measured]** Reverting step_tl **and** hwsim together to the good pointers
(elasticy left current) still failed at 200k with the identical constant-rate
signature. Both had to move together because `step_perf_ir` was bumped in the
range (Counter, Counter2D, Leq), so the proto would skew.

### The 9 fabric commits, and what has been eliminated

```
1. 498f2eb  Make the DISPLAY macros Action expressions, not statements
2. 7b36525  PMU/RMU diagnostics
3. 53efc00  Decentralize DebugFlags + fix FlatMapCounter decode & metaunit wiring
4. 3403204  Cache subsystem: isolated build targets and tests
5. 266ee07  Select/AR_Linear stall heartbeats + two multi-context Select tests
6. 55a6024  Guard the stall heartbeats with `ifdef
7. 9b5aaca  Restore INTERCONNECT_CREDIT_SLOTS default
8. 29da448  Track the decode-layer SelectGen selector files
9. ae0f42e  Turn the debug flags back ON        <- UNDER TEST NOW
```

**Eliminated by reading source, not by running:**
- **`HwSimCounter` max-decode change** — the diff replaced `max_idx.Valid` with
  `max_to_use = fromMaybe(0, max_idx)`. Inside the rule `max_idx` is always Valid
  (it is in the guard), so this is a **no-op for static counters**.
- **The metaunit `counter.recv.datain(v)` wiring** — I hypothesised the Counter
  now steals the Select's trip-count tile from port 0 (the scan group is
  `[Counter, Select, Broadcast]` sharing a metaunit, and `ctr_max_input_idx: 0`).
  **[retracted]** For `Tag_Counter` with `input_idx: tagged Invalid`, config decode
  sets `triggered <= False`, and the accept guard is
  `!isValid(cur_idx) && triggered && ...` — so accept never fires and the tile is
  not consumed. Plausible and wrong.
- **`INTERCONNECT_CREDIT_SLOTS`** — still 14; the commit only added a comment.

**Currently testing `ae0f42e` (debug flags on).** Rationale: `498f2eb` made the
DISPLAY macros *Action expressions*, so they became usable in new positions;
turning all flags on then changes what elaborates. In BSV, displaying a value
requires *reading* it, and reads create scheduling dependencies — this repo has
already hit `G0041` (reading a DWire in a heartbeat closes a scheduling cycle),
and the build emits conflict-cycle warnings like *"sched_io_to_fabric cannot fire
before put_scheduler_io_to_fabric"* which the compiler breaks by choosing an
order. **If debug flags change draining behaviour, the flags are not the bug —
they expose an unpinned rule-ordering dependency, which is the real defect.**

If `ae0f42e` is exonerated, `3403204` (cache subsystem — the KV read path) is the
only remaining commit touching functional dataflow rather than diagnostics/tests.

---

## 2. Bugs found and fixed this session

| bug | evidence | fix |
|---|---|---|
| **RMSNorm reconvergence** | hidden 512 deadlocked at 5,994; `served` frozen at 24 | Buffer the fast path at rank 1 (one logical tile). Full layer went 21,000 → 125,306 cycles, `served` 24 → 15,456 |
| **My own regression from that fix** | pnr panicked at `downtiler.rs:888` — `Bufferize` tile x=8 not a multiple of 16 (small model has `num_heads=8`) | Gate on `get_stream(in_i).stream_dtype.shape[0] % 16 == 0` rather than making the whole fix opt-in |
| **Inert mask chain** | 9 dead nodes + `Broadcast(qkt,2)` fan-out with a 4-node slow path and 0-node fast path rejoining at a BinaryMap — same T1 class | Removed (103 lines → 38). **[retracted as the cause]** of the infinite loop: removing it changed nothing (still no terminal at CC 239,827). Kept as correct cleanup |
| **Barrier capacity blindness** | 3 crossings needed 1024 tiles against a 1024-entry PMU; `Flatten`/`TiledRetileStreamify` don't populate `meta.out_shape`, so `plan_phases` splices blind | Added a compile-time guard walking upstream for the last known shape; `HWSIM_STRICT_BARRIER_CAPACITY=1` makes it fatal |
| **Stream attribution** | Four retracted measurements came from guessing which sid was which scan | `HWSIM_SID_MAP=1` emits `sid → group → node kinds` |

---

## 3. Capacity / placement (understood, currently secondary)

**[measured]** Phase-crossing barriers are rank-15 (release-on-EndToken), so one
PMU must hold a producer's entire stream. On-chip capacity is
`SETS_C(128) × FRPS_C(8) = 1024` entries.

```
barrier volume = batch × hidden_dim / 16
  small        (h128, b32):  256  -> fits,  drains
  intermediate (h512, b32): 1024  -> exactly at capacity, DEADLOCK 16,325
  intermediate (h512, b16):  512  -> guard silent
  full Qwen1.5B (h1536)    : 3072 at b32 -> 3x over
```

**[measured]** Confirmed on a fresh binary: 4 rank-15 stalls, `sets_free=6`.
**[retracted]** An earlier note claimed this scaled as `head_dim²` and projected
16,384 tiles; that derived an exponent from two configs in which `num_heads` had
*also* doubled. The law is linear.

**Root shape:** the barrier is spliced *downstream* of a `num_heads` re-expansion
(`PromoteOuter` carries 64 tiles → `Bufferize` expands ×16 → 1024). Splicing
*upstream* makes the volume `2 × head_dim` — 32/64/256 — **independent of batch**,
removing the batch ceiling at every model size. This is a software fix in
`hwsim/src/phased_pnr.rs:354` (`splice_boundary_pmu` hardcodes `rank = 15`).

**Ruled out by measurement:** merging ctx7+ctx8 into one phase (phase 4 already
uses 31 of ~32 PMU tiles); splitting the hold (needs ~6 spare PMUs, 1 free); a
misplaced `TakeLast` (none within 8 hops downstream); spurious barriers (0 of 9).

---

## 4. What the Scan loops are, in ML terms

One decode step, one request, one KV head, with `R = num_heads / num_kv_heads`:

```
Q : [R, d]      R query vectors (the GQA group sharing this KV head)
K,V : [N, d]    that request's KV cache
scores = Q Kᵀ ; out = softmax_N(scores) V
```

FlashAttention walks KV in `tileN=32` chunks and keeps three running quantities:

| state | ML meaning | shape | why |
|---|---|---|---|
| `m` | running max | `[R,1]` | one **scalar** per query row (softmax stability) |
| `ℓ` | running denominator | `[R,1]` | one scalar per query row |
| `O` | running accumulator | `[R,d]` | one **vector** per query row |

The `tileN`/`N` axis is *reduced away*, so it never appears in state — **sequence
length can never become parallelism; it is the loop.**

`R` query rows are **independent softmaxes** (different attention heads). That
independence is what makes interleaving possible at all.

---

## 5. Scan interleaving: the arithmetic, and why the head axis fails

Contexts = number of physical `16×16` tiles the state occupies:

```
S_m = S_ℓ = ceil(R/16)              S_O = ceil(R/16) · ceil(d/16)
```

**[measured]** Verified on four configs (contexts read from the `SelectConfig` in
the `PackedConfigs.bsv` each run actually used):

| config | R | d | predicted | observed |
|---|---|---|---|---|
| small | ≤16 | 16 | (1,1,1) | `[3×1]` |
| intermediate | 1 | 32 | (1,1,2) | `[2×1, 1×2]` |
| rows_q16 (H=32, Hkv=2) | 16 | 16 | (1,1,1) | `[3×1]` |
| rows_q32 (H=32, Hkv=1) | 32 | 16 | (2,2,2) | `[3×2]` |

Note `rows_q16` and `rows_q32` have **identical H=32** — only the *ratio* differs.
So it is the GQA ratio, not head count.

### The asymmetry

`m` and `ℓ` have column extent exactly 1 — they are per-row *scalars*. So
`S_O / S_m = ceil(d/16)`: **`head_dim` only ever widens `O`.** Growing the model
(d: 16→32→128) gives `(1,1,1) → (1,1,2) → (1,1,8)` — only the middle moves. Since
the cascade `m → rescale → (ℓ,O)` runs at its slowest stage, O's extra contexts
are wasted headroom. **[measured]** all three streams are rate-locked at identical
mean period and throughput.

### Throughput model, and the measurement that validates it

```
U(S) = min(S,L)/L     time = N·max(L,S)     tiles moved = S·N
```

**[measured]** small layer, S=1: flits/step = **1.00 exactly** (confirming
flits-per-step *is* the context count), mean step period **11.1**, throughput
**0.091** — and `1/11.1 = 0.0901`. So `L ≈ 11`, `U(1) ≈ 9%`.

**Time is flat in S while S ≤ L** — you get S× the work free. Interleaving buys
**throughput, never latency**, which is why comparing wall-clock spans can never
demonstrate it.

**CAVEAT [important]:** these numbers were measured on a run that never
terminates. `L` is plausibly a real hardware property, but the *work* counted may
be reprocessed data. **No scan measurement is trustworthy until the layer drains.**

### Why the head axis cannot get there

Saturation needs `S ≥ L ≈ 11` → `R ≥ 161`. Actual models:

| model | H | H_kv | native R | native S | S at full MQA |
|---|---|---|---|---|---|
| **Qwen1_5b** | **16** | 16 | 1 | **1** | **1** (R=16) |
| Qwen30B | 32 | 4 | 8 | **1** | 2 (R=32) |
| Mixtral8x7B | 32 | 8 | 4 | **1** | 2 (R=32) |

**Every model's native ratio gives exactly 1.** `R=4` and `R=8` both floor to one
tile. Full MQA caps at 2, and for **Qwen1.5B it is mathematically impossible** —
H=16 equals the tile width, so `ceil(16/16)=1` at any ratio.

**The root cause is a granularity mismatch:** `m` and `ℓ` are one scalar per query
head, the tile is 16 wide. For Qwen1.5B (R=1) `m` is literally `[1,1]` — **one
scalar in a 16-scalar tile (6.2% of the datapath) × 9% of the time slots ≈ 0.6% of
peak.**

### Batch: the only axis with enough work — and the trade

`S = ceil(B·R/16)` — the two axes **multiply**. Net gain = contexts ÷ padding
work multiplier, computed on the real length distribution (32 requests, 3–128 KV
tiles, 847 real tiles):

| R | B=2 | B=4 | B=8 | B=16 | B=32 |
|---|---|---|---|---|---|
| **1** (Qwen1_5b) | 0.95× | 0.78× | 0.60× | 0.38× | 0.41× |
| 4 (Mixtral) | 0.95× | 0.78× | 1.20× | 1.50× | 1.65× |
| **8** (Qwen30B) | 0.95× | 1.56× | **2.41×** | **3.00×** | **3.31×** *(saturated)* |
| 16 (full MQA) | 1.89× | 3.13× | 4.81× | **6.01×** *(sat)* | 6.62× *(sat)* |

**`R` is free contexts; `B` is expensive contexts.** R-contexts are the same
request, so they share a trip count automatically. B-contexts are different
requests with different lengths, so they need padding. GQA's real value is that it
lets you use a *small* bucket where padding is cheap:

```
R=8, B=8   -> S=4, 1.66× work -> 2.41× net   WIN
R=1, B=32  -> S=2, 4.84× work -> 0.41× net   LOSS
```

**Two conclusions:** you need both, and **GQA models are structurally better
targets than MHA models for this hardware. Qwen1.5B is the worst case.**

### Blockers on batch interleaving

1. **Ragged trip counts.** `Select` shares one `rg_step`/`rg_mx` across co-active
   contexts. `flashattn.py:596-602` states ragged safety holds only while
   `query_per_kvhead × head_dim` fits one tile (i.e. `S=1`). Batched contexts are
   different requests → different `N` → violates it by construction.
   *Open question:* R-contexts are same-request and would share `N`
   automatically, so `R·d ≤ 256` may be more conservative than necessary. Worth
   resolving.
2. **Batch is not mapped to contexts at all.** **[measured]** batch 32 → 64 (config
   md5s differ, token list correctly grows) leaves `num_contexts` at `[3×1]`. The
   compiler maps batch to an outer *streaming* axis. Making it a state row axis
   (`[B·R, d]`) is a graph change; `actual_batch_size` is a Python int so a static
   tile shape is feasible.
3. **Barrier volume ∝ batch** (§3) — fixable in the compiler.
4. **Padding requires masking** (§6), which is unsolved. Circular dependency.
5. Batch is hard-capped at **64** by the `dyn_tiling/expert_routing/..._b64/*.npz`
   fixture.

---

## 6. Masking: blocked by synchronization, not arithmetic

Authoritative record: **`mask_wip/README.md`**. Masking is **not in the current
tree** (0 mask nodes in every config); the builders are parked as ~4,450 lines in
`mask_wip/` plus hwsim branch `feature/2d-maskrow`. The 136,216 "masked layer"
figure is **not reproducible from this tree.**

### The arithmetic problem (simple)

Sequence lengths are ragged; KV tiles are fixed at 32; the last tile is part
padding. Zero-padding fixes the `P·V` numerator (V=0 contributes nothing) but not
the denominator, because **`exp(0) = 1`** — each padding slot adds 1 to `Σexp`.
**In softmax, zero is not neutral.**

### The real blocker

A mask needs one value per KV tile that **differs on the last tile of each
request**, and that value must vary per tile **and** advance in lockstep with
`qkt`. Nothing does both:

| mechanism | varies/tile | coupled to qkt | result |
|---|---|---|---|
| `RepeatRef(x, ref=qkt)` | NO | YES | runs, over-masks every earlier tile |
| `FlatmapCounter` | YES | NO | deadlock ~9,000 (5 variants) |
| `FilterLastTile`+`FlatPartition` | YES | NO | deadlock 10,120 (furthest: activity to CC 5,118) |
| `Scan` over qkt's axis | YES | YES | **not tried** |

> `BinaryMap` does not couple its inputs, and neither does `FlatPartition`'s
> control: matching tile **counts** is not enough to keep two independently
> generated ragged streams advancing together.

*Note:* `Configs.bsv:429` records that the ~9,000 figure had a **different** cause
— a missing `Tag_FlatMapCounter` routing case meant the unit never fired ("looks
like a synchronization bug and is not"), since fixed. The genuine tile-granularity
decoupling is the residual blocker.

### Why Scan wasn't used — and why this is the same question as §5

> Scan is the only operator both stateful **and** driven by its input stream, so
> it would work. But its state is a **scalar ⇒ S = 1**, measured at 27%
> utilization vs 100% at S≥4; and because the mask gates `qkt` through the
> multiply, that throttles the whole cascade **~3.7×**.

**So the masking blocker and the scan-utilization question are the same question.**

### Cost of shipping unmasked

~510 junk slots of 27,104 KV positions = **1.9% aggregate**, concentrated in the
last tile per request:

| sequence length | denominator error |
|---|---|
| 1000 tokens | ~3% |
| 100 tokens | ~28% |
| 33 tokens | **~2×** |

### The real fix is hardware

Tiles carrying **their own valid extent**, honored by `RowWiseMax` / `RowWiseSum`
/ `P·V`. Masking is needed *only* because those three reductions mix lanes;
element-wise ops never contaminate real positions. `SetOffset` already attaches
an offset to K/V tiles — it just doesn't propagate through the matmul or get
honored by the reductions. A lane-index compare opcode does **not** help: mask
*generation* was never the bottleneck.

---

## 7. What can and cannot be validated

**Bluesim cannot check numerics — the ALU is a total stub.** Entire implementation:

```bsv
module mkALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);   return x;      endmethod
    method Tile compute_binary(Tile x, Tile y, Opcode opc); return x + y; endmethod
endmodule
```

It **ignores the opcode**: MUL, MATMUL, MAX, DIV all add; unary ops are identity.
Also `ReconfigurableIOUnit.bsv:103` — *"Reader mode children (stubs)"* — readers
synthesize data rather than loading weights. (**[retracted]**: I initially blamed
`mock_bf16`; that only sets `n_byte=2` to model bf16 *footprint*, not arithmetic.)

**So a Bluesim run proves it drains, nothing more. A wrong-but-draining cascade is
indistinguishable from a correct one.**

| tool | scale | arithmetic | PnR | answers |
|---|---|---|---|---|
| dfsim (`run_flow.py -d`) | **whole layer** | **REAL** | no | is the math right? |
| Bluesim | whole layer | **stubbed** | yes | does it fit and drain? |
| dfsim operator tests | one cascade | REAL | no | is the recurrence right? |

**dfsim at layer scale works today:** 361,081 records, 440 channels, 29,675 ticks,
**0 errors**, real float32 values per tile, ~5 minutes. This is the only path to
layer-scale numeric validation and **nobody has used it for that yet.**

**The Scan's arithmetic IS verified at cascade scale** — real numeric oracles
including a negative control (`flash_attention_line9_cascade_with_scans_own_filter_gives_wrong_answer`),
plus 6 mask-specific oracles and BSV fixtures at S=4/16/25. The scan is not fake;
the *layer-level evidence* for it currently is.

---

## 8. Metrics

### HBM utilization

Definition (per project owner): fraction of the **2 off-chip tile reads/cycle**
peak achieved.

```
HBM utilization = (ComputeType_IO Tag_Data flits) / (2 × cycles)
```

**[measured]** small model batch 32: 74,416 off-chip tile reads over 205,998
cycles = 0.3612 tiles/cycle = **18.1% of peak**. Computable from any Bluesim log
with no new instrumentation. *Caveat: measured on a non-terminating run.*

**Subtlety worth holding:** better KV reuse *reduces* bytes read, which lowers
tiles/cycle even as performance improves. High utilization and good reuse pull
against each other as headline numbers. What you want is full-rate reads on the
traffic you genuinely need.

### K/V reuse — claimed but NOT implemented

**[retracted]** I asserted K is held stationary in a systolic array while Q
streams past. `GemmNode.bsv` *does* implement weight-stationary GEMM
(`stored_weight`, an 8-deep weight prefetch ring, `num_weight_loads`) — **but the
decode layer does not use it:**

```
Tag_GemmNode in the config : 0
SystolicArray             : 0
MMU slots                 : 6, ALL "tagged Tag_BinaryMap"
```

`ReconfigurableMatmulUnit` instantiates `mkBinaryMap(alu.compute_binary)` with
`mkMatmulALU()`. One operation = one Q tile × one K tile, dequeuing one tile from
*each* port. **There is no weight residency.** At `R > 16` (two Q row-tiles), K
must be re-presented. `weight_transposed=True` is a *transpose convention*, not a
residency guarantee.

Whether the re-presentation costs HBM or just a PMU re-read is **untested**, and
is directly measurable: compare `ComputeType_IO` flits between `rows_q16` (one Q
row-tile) and `rows_q32` (two). A preview attempt gave 64 vs 72 flits but both
runs died at CC 3–4k, so it is uninformative. Needs a clean pair.

### Scan utilization

`U(S) = min(S,L)/L`. Operator tests assert the property:
`mkScanLoopUtilizationS1Test` bounds **[10,50]%**, `S4`/`S8` bound
**[90,100]%**; measured 27% at S=1 and 100% at S≥4 on a topology with `L=4`. The
real layer has `L≈11`, so `U(1)≈9%` and saturation needs `S≥11`.

---

## 9. Roadmap

### Immediate (hours) — unblock measurement

1. **Finish the fabric bisect.** 9 commits; `ae0f42e` under test. If exonerated,
   `3403204` (cache subsystem) is the only functional-dataflow candidate left.
2. **Fix the infinite loop.** Nothing downstream means anything until the layer
   halts.
3. **Re-establish the baseline**: small/batch-32 printing `Test complete at
   ~156,000`, against naive 40,663.

### Short term (days) — get a measurable matrix

4. **Run the config matrix**, pipelined: small × batch {16,32,64}, intermediate ×
   batch {16,32}, plus the `rows_q16`/`rows_q32` pair. Harness exists
   (`matrix.sh`) and exploits the fact that `mkRegFileLoad` slurps
   `instructions.hex` once at init, so sims can overlap.
5. **Fix the barrier splice point** (upstream of the `num_heads` re-expansion) so
   volume becomes `2 × head_dim` and the batch ceiling disappears. Required for
   the intermediate model at batch 32 and for the full model at all.
6. **Re-measure the scan table on a draining run.** The current
   `f/step`/`L`/throughput numbers are from an infinite loop.
7. **Measure HBM utilization per matrix cell** and settle the K/V reuse question
   (`rows_q16` vs `rows_q32` IO flits).

### Medium term (weeks) — make the numbers mean something

8. **Layer-scale numeric validation via dfsim**, compared against a PyTorch
   reference. This is the only way to distinguish a correct cascade from a
   wrong-but-draining one, and the tool already works.
9. **Batch → contexts.** Fold batch into the scan state row axis (`[B·R, d]`),
   plus length-bucketed batching to satisfy the shared trip count. This is the
   only route to `S ≥ 11`. Note the padding/masking dependency.
10. **Un-park masking**, or adopt the hardware alternative (valid extent carried
    on tiles, honored by the three lane-mixing reductions). Required before any
    padded-batch scheme is *correct*, not merely fast.

### Long term — baseline comparisons

11. **Cache baselines.** Compare KV-cache strategies on equal footing: on-chip
    PMU-resident vs off-chip with re-fetch, and the effect of `SetOffset`-style
    extent propagation. All comparisons must pin `HWSIM_PLACER_SEED` and hold the
    workload fixed.
12. **Naive vs FA vs masked FA at one seed.** Currently naive 40,663 and FA
    156,111 came from *unseeded* runs, and masked FA 136,216 from a seeded run on
    a parked branch. **No two of these are comparable.** The missing measurement
    is unmasked FA at seed 20260825. Also: do **not** put the raw FA-vs-naive
    ratio (~3.8×) on a slide — different on/off-chip footprints, and naive should
    degrade or spill badly at scale where FA does not.
13. **Model-selection guidance.** The interleaving arithmetic says GQA models
    (Qwen30B, R=8) are structurally better targets than MHA models (Qwen1.5B,
    R=1), which cannot benefit at any batch size. This is worth stating as a
    finding.

---

## 10. Traps that cost real time (please don't re-pay these)

- **Stale simulator binary.** `make b_sim` only *runs*; only `lightning`/`b_all`
  compiles. Check every session:
  `find src -name '*.bsv' -newer build/bin/mkModernHeteroSystemTest_b_sim`.
  **`git diff HEAD` being clean does NOT imply a fresh binary** — a revert
  restores content but leaves a newer mtime.
- **`make lightning` also RUNS the sim** (`b_all: b_compile b_link b_sim`). With a
  non-terminating config, a build step hangs forever. Use `make b_compile b_link`.
- **One pnr/dfsim per machine.** Unlicensed Symbolica permits a single instance
  ("Cannot start new unlicensed Symbolica instance", exit -6). Serialize
  graph→pnr→encode; only sims may overlap.
- **`pkill -f` is dangerous here.** It kills orchestration scripts that merely
  *contain* the pattern in a `pgrep` wait-loop, and it leaves the real
  `target/debug/pnr` child alive holding the Symbolica lock. Kill by PID.
- **Never `while pgrep -f "<string in this script>"`** — it matches itself.
- **Gate on `instructions.hex` md5 changing.** `run_flow.py` exits 0 on stage
  failure and pnr can leave a valid older config in place.
- **Pin `HWSIM_PLACER_SEED`.** Placement alone moved one config 13% (40,183 →
  34,896) with *identical* total work (68,983 `DATA_OUT` events). That 13% is
  **not a result** and must not be presented as one.
- **Measurement hygiene for scans.** Read `num_contexts` from the config that run
  used — never infer it from traffic (four retracted claims). Use the **mean**
  step period, not the median (median on a skewed distribution invented
  differences between provably rate-identical streams). Never compare wall-clock
  spans across streams. **Bucket per-stream flits by cycle window** — a constant
  rate proves an unbounded loop, which a total count cannot distinguish from
  slow-but-converging. That diagnostic is what finally cracked this bug after
  hours of treating it as slowness.

---

## 11. Questions a fresh reader could most usefully attack

1. Is the infinite loop a **rule-scheduling** artifact (debug flags / DISPLAY
   macros perturbing conflict-cycle resolution) or a **functional** change in the
   cache subsystem? The bisect will say which commit, but not necessarily *why*.
2. Does `Select` interleave contexts **within** one invocation only, or **across**
   invocations? This decides whether the `R·d ≤ 256` ragged constraint is real or
   over-conservative, and therefore whether `R > 16` is usable with ragged input.
3. When Q spans multiple row-tiles, is K **re-fetched from HBM** or re-read from a
   PMU? Determines whether GQA's arithmetic-intensity benefit survives past R=16.
4. Is there a cheaper route to `S ≥ 11` than batching — e.g. **sub-tile contexts**
   (interleaving at row granularity within a tile)? The 16 rows of a `[16,1]`
   state are already independent; they are currently consumed as SIMD width in a
   single tile op rather than as separate contexts.
5. Given the ALU is a stub, what is the **minimum** work to make dfsim a trusted
   layer-scale oracle (real weights, PyTorch comparison)?

---

# Session 2026-08-26/27 — the measurement was broken; two real fixes

## §A. The finding that invalidates prior sessions' numbers

Every `$finish`/`$fatal` in the fabric had its only diagnostic behind a
`DEBUG_<FILE>_DISPLAY` macro. Since elasticy `635a59a` ("Honor DebugFlags
values") those macros test `!= 0` rather than `` `ifdef `` definedness, so a flag
left at 0 — the default for all of them — makes the assertion **silent**: no
stdout, no stderr, exit status **0**, log stops mid-flit.

That is indistinguishable from a deadlock, from a slow run, and from a run still
in progress. A 43-commit bisect was run against "does the log contain
`Test complete`" — a predicate with no information in it. That is why it came
out one-sided and why candidate commits kept being exonerated and resurfacing.

**Fixed: elasticy `b0ab1d1`** — messages adjacent to a `$finish`/`$fatal` are now
unconditional `$display`; the seven flags flipped for diagnosis are back to 0.
Verified in a clean build (0 errors) that the assertion still prints. Four sites
still have *no* message at all and need one written: `SelectGenHelper.bsv:135`,
`MetaDataGenHelper.bsv:135`, `ReconfigurableIOUnit.bsv:1648` and `:2105`.

**Cheap check before trusting any Bluesim number:** `sim run` then
`sim step 200`. If the step *errors*, the model was terminated by an assertion,
not wedged. `-m <cycles>` does not help — the model self-terminates. Note also
that `rule count_cycles` is unguarded, so genuine quiescence is impossible: a sim
that stops has called `$finish`.

## §B. Real compiler bug found and fixed

`normalize_ar_linear_shapes` prepends a leading singleton axis to a linear
reader's shapes **only if** the last tiled extent is > 1.
`packed_codegen::cut_leading_one` exists to undo exactly that prepend for
`out_shape` — but fired **unconditionally**, destroying a genuine axis whenever
the prepend was skipped.

The decode layer's two weight readers (`AddressReader#75/#78`) have tiled shape
`[1,1,1,1,1]` — every extent 1, so nothing anchors the rank. The fabric received
a 4-axis walk for a 5-axis tensor; `mkAR_Linear`'s `stopOf()` derives `st` from
the count of active axes, so it emitted `st=4` where dfsim emits `st=5`, and
`Map#76` (the Mul pairing that weight with an `st=5` activation) hit
`BinaryMap.bsv`'s `st1 != st2` `$fatal(-1)`.

**Fixed: hwsim `b3ac900`.** Verified surgical: the two all-ones readers go from
`out_shape` nonzero 4 → 5; the other five readers stay at 4. Effect: `$fatal`
gone, default FA config advances CC 2029 → 4558, streams ending 53 → **94 of
126**. `KVRead` also calls the unconditional `cut_leading_one` and is *not*
normalized, so it may carry the same latent bug — left alone as out of scope.

## §C. The reframe: this is not FlashAttention-specific

The **naive** decode layer also fails: CC 229,328, perfectly flat log rate
(~780k lines per 40k cycles in every bucket = looping, not draining), zero
assertions — against a reference of `Test complete at cycle 40,663`. Its program
file is **byte-identical** to `a202dd1`.

So "FA regressed, naive is the healthy control" was wrong. 40,663 and 156,111
were both inherited from `a202dd1`'s commit message and never reproduced on this
stack.

## §D. Where the regression is

| test | result |
|---|---|
| current compiler + current fabric | naive fails (flat loop past 80k) |
| **a202dd1 compiler** (hwsim 0b7ad4a + step_tl fb77fb8) + current fabric | naive **still fails**, CC 80,132 |
| a202dd1 fabric (elasticy 1d85345) + current compiler | **running** — the positive control |

The compiler diff is exonerated by row 2. That points at **elasticy's 12 commits
since `1d85345`** — and my earlier audit calling them "debug/test only" is
therefore wrong. `53efc00` is the standout: 748 BSV lines, only 426 of them
debug/comment, and its own subject admits *"+ fix FlatMapCounter decode and
metaunit wiring"* — it adds a member to the `ReconfigurableMetaUnitConfig`
tagged union and wires `counter.recv.datain()` into `demuxed_inputs[0]` plus
`counter.recv.accept` into the `deq_from[0]` chain, i.e. the **shared** metaunit
input path used by every unit in both programs. Its message also describes our
exact symptom: *"deadlocked the decode layer ~4000 cycles in, with no error
anywhere."*

If the positive control passes near 40,663, bisect those 12 commits (~4 builds,
~35 min each). If it fails, the baseline is not reproducible here and 40,663 was
never real on this machine.

## §E. Ruled out this session, with evidence

- **PMU / barrier capacity** — every stalled PMU reports `no_space=0`,
  `sets_free=126`, `oc_free=512`, `vp_free=638`. The "barrier volume vs 1024
  entries" theory is not the current blocker.
- **Opcode coverage** — all six opcodes used (`SIN/ADD/MUL/SUB/MAX/DIV_BF16`)
  exist in the fabric enum, and `UnaryMap` has `default: return x`, so an
  unknown opcode cannot hang.
- **The upstream barrier splice** (hwsim `39afc0b`, mine) — naive fails
  identically with it on (CC 80,205) and off (CC 80,478).
- **The RMSNorm fast-path buffer** — `ELASTICY_NO_NORM_BUFFER=1` changes the hex
  and the fatal still fires.
- **All four knob configs** — `no_upstream_splice`, `no_norm_buffer`,
  `no_splice_no_norm` each *reintroduce* the BinaryMap fatal (CC 4375–4541), so
  every knob stays at its default.
- **"The program is badly sized"** — no: the docstring documents
  `[query_per_kvhead, head_dim] = [1,16]`, one 16x16 tile, all-ones tiling
  intended. It is the correctness milestone, not the throughput one.
  `head_dim=128` folds to 8 contexts; `dynamic_combined_elasticy_fa_wide.py` and
  `_fa_big.py` already exist and are the configs that can demonstrate
  interleaving.

## §F. Retracted this session

My watchdog was *not* killing runs (27 s, not 600 s). Stdout buffering was *not*
hiding the terminal line. `ctx=Some(N)` in `HWSIM_SID_MAP` output is the
**placement phase**, not scan contexts — `num_contexts: 1` is correct at this
config, confirmed independently by `a202dd1`'s own commit message. And dfsim
drains this graph with **0** errors, so the graph is sound; divergences are
fabric-side.

## §G. CORRECTIONS to §D — most of it was measured on fabricated input data

My harness was feeding the fabric invented reader data. The chain, all of it
silent:

1. I ran only `run_flow.py -p`, skipping the stages that build reader data.
2. My scripts covered the resulting gaps with `cp 90.hex $id.hex`, fabricating
   **18** copies of a 260-byte file. `MetaDataGen`/`SelectGen` read those, and
   they set dynamic loop bounds.
3. `-x` needs the plan written by **`-d`**. Without it `stage_hex` prints one
   stderr line and **returns `True`**, so the flow reports "All stages completed
   successfully" having generated nothing.
4. `-c` does not clean `example/out/<prog>/`, so `.npy` from a previous config
   survive; `-x` then dies with e.g. `op id=70: need 32 stream tiles but npy has
   only 16 elements`.
5. `-x` writes into `example/out/<prog>/step/`, but Bluesim reads `<id>.hex`
   from `elasticy/`. Generated files still need staging.

**Correct recipe:** `rm -rf example/out/<prog>` then
`run_flow.py <prog> -c -d -x -p`, then copy `example/out/<prog>/step/*.hex` into
`elasticy/`, then encode + run. Verify by *counting* missing sidecars against
`file_path_id`s in `PackedConfigs.bsv` — never substitute a file.

For `dynamic_combined_elasticy` that yields 10 genuine sidecars from real `.npy`;
ids **105/121** (`Tag_KVRead`) and **165** (`Tag_AW_Linear`) are deliberately not
in the plan (the KV cache is not a saved tensor; a writer's file is an output),
so zero-init is appropriate and should be labelled as such.

**Therefore WITHDRAWN:** "the true a202dd1 baseline fails", the compiler-vs-fabric
split built on it, the knob-sweep verdicts, and the workload ladder. All were run
with fabricated sidecars.

**Also withdrawn:** "fabricated data caused the infinite MetaDataGen emission."
Normalized by run length the rate is unchanged — 115,931/120,501 = 0.96
flits/cycle fabricated vs 156,523/160,855 = 0.97 with real data. My "52 flits"
comparison was invalid: that run died at CC 4088, so the absolute count was small
for an unrelated reason. Bad input data was a real defect, but not the cause of
non-termination.

## §H. The likely root cause of non-termination — MetaDataGen stub reopen loop

`ReconfigurableIOUnit.bsv`, section literally titled "MetaDataGen child (stub)":

```bsv
rule kick_open       (!opened && ...)                 : r.open(...); opened <= True
rule stream          (opened && nextIdx < 64 && ...)  : emit; nextIdx+1
rule close_when_done (opened && nextIdx == 64 && ...) : r.close(); opened <= False
```

`close_when_done` clears `opened` at `nextIdx == 64`; `kick_open` fires on
`!opened` and **deliberately does not reset `nextIdx`** ("Don't reset nextIdx
here — it should be set by set_new_config"). Nothing prevents the reopen, so once
a stream completes the unit oscillates open/closed indefinitely (one toggle per
cycle, gated only by `r.open`'s `if (!loading && !isOpen)`), never reaching a
stable done state. Consistent with `sched_io.is_finished: 0` and with IO sources
showing data flits but no EndToken.

`git cat-file` confirms this code is **identical at 1d85345 (a202dd1's own
fabric), 635a59a, 53efc00 and HEAD** — it predates every commit examined, which
fits "no vintage completes on this machine".

**Not yet proven:** that the ~1 flit/cycle from `IO sid=7` comes from this loop.
`stream` cannot fire once `nextIdx == 64`, so the oscillation should be silent;
something else is still moving flits. Verify before fixing.

**Suggested fix to evaluate:** latch a per-configuration `done` bit that gates
`kick_open`, so the unit opens once per `set_new_config` rather than once per
`!opened`. Do not simply reset `nextIdx` in `kick_open` — that would restart the
stream and re-emit all 64 entries.
