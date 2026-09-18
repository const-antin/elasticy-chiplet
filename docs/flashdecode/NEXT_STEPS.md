# Next steps after flash decoding lands

Written 2026-08-29. Current state: flash decoding completes on the fabric at
C=1/2/4/8/16, peak 2.8x at scale 2, memory traffic already better than naive.
See `BASELINE_STATS.md` sections 9-11 and `FLASH_DECODE_EXPLAINED.md`.

Ordered by "unblocks the most" rather than by effort.

---

## 0. WHY NAIVE CURRENTLY BEATS FLASH DECODING, AND THE TWO EXPERIMENTS THAT SHOULD FLIP IT

Read this before concluding anything from `BASELINE_STATS.md` section 11. Naive
beats flash decoding on cycles at every scale measured (1.97x -> 1.54x, closing).
That is NOT in conflict with production practice; it means our test config sits
in the one regime where flash decoding's advantage structurally cannot appear.

Flash decoding wins in production for two reasons:

1. **Occupancy.** Decode has ONE query row, so it parallelises only over
   `batch x heads`. Splitting KV into C chunks gives `batch x heads x C` units of
   work. This is the headline reason real serving stacks use it -- and it is the
   benefit we DO measure (2.8x from C=1 to C=4/8).
2. **One pass over the KV cache.** Naive's single-shot softmax needs the max and
   sum over ALL N before it can start the weighted sum, so it must either hold
   the whole score row on-chip or make a SECOND pass over KV. Decode is entirely
   KV-read-bound, so a second pass is ~2x the memory traffic. Online softmax
   makes it one pass. **This is FA's memory win and it does apply to decode --
   but only once the score row stops fitting on chip.**

Our score rows fit trivially, which is why reason 2 never engages:

| context | score row |
|---|---|
| scale-2 median (776 tok) | 25 tiles ~ 3 KB |
| scale-4 max (16,340 tok) | 511 tiles ~ 64 KB |

PMU capacity is ~1024 tiles (section 6), so even the longest request measured
needs HALF OF ONE PMU. Naive holds it, does one pass, and pays nothing. It would
take roughly **>32k tokens per request** to force naive to spill.

Meanwhile `head_dim=16` suppresses reason 1 as well: the O accumulator is a
single 16x16 tile, so every Scan gets ONE context (section 8) and FA is
parallelism-starved before chunking even starts.

### 0a. head_dim = 64 or 128 -- CHEAPEST test, most likely to flip the result

At `head_dim=128` the O accumulator yields **8 contexts for free** (section 8), so
FA stops being parallelism-starved even at C=1. This isolates hypothesis 1 from
chunking entirely.

BLOCKED: `_fa_wide` (head_dim=128) deadlocks in phase 1 of 4 at CC 3,475, 0/4
schedulers (section 8). Unblocking it is therefore high value -- it is the
difference between measuring FA in a pathological configuration and a
representative one. Note real models are head_dim 64/128; 16 is not a real
configuration.

### 0b. Context beyond on-chip capacity -- the regime where reason 2 engages

Push a single request past the score-row capacity limit (~>32k tokens, i.e. >1024
tiles) so naive is forced into a second KV pass or a spill. That is where the
memory-traffic crossover we ALREADY measured (52.6 vs 58.4 reads/KV tile at scale
2, section 11.2) should become a cycle crossover.

Needs `maxN` well above today's 16,384. Host cache memory is not the constraint
(~0.27 GB at scale 4), so this is mostly a matter of raising the limit and
checking placement still fits.

**Note the strongest existing signal:** flash decoding already beats naive on
reads per KV tile at scale 2, in a regime this unfavourable to it. That is the
best evidence we have that the production ordering reasserts itself at realistic
dimensions.

## 1. Masking (GH#3 / CHECKLIST [T5]) -- blocks EVERY numerics claim

Nothing in this project can claim numerical correctness until this lands. Full
evaluation in `../../MASKING_EVALUATION.md`; the summary:

The 4-node mask chain already exists and is correctly placed (before
`RowWiseMax`), and `Leq` is plumbed end to end. The only missing piece is a
per-KV-step index `n` for the predicate `valid(n,c) = (n*tileN + c) < total_tokens`,
and no BSV operator provides one (verified: `Counter.max` is static, `RepeatRef`
is constant across steps, `Tag_Counter2D`/`Tag_FlatMapCounter` absent from
`Configs.bsv`, and the `Scan` lowering's synthesized `Counter` emits one tile per
INVOCATION not per step).

**Recommended route, needs no per-step index.** Pad rows read exactly-zero cache
(verified in the harness source), so a pad row scores 0, contributes
`weight * 0 = 0` to `O` -- the numerator is ALREADY correct -- and `exp(-m)` to
`l`. So `l_true = l_polluted - n_invalid * exp(-m)` with `n_invalid` known per
request at compile time. Cost: one metadata stream on the existing `MetadataGen`
path plus Exp/Mul/Sub. No BSV change, no fabric rebuild.
Limitation: requires zeroed pad rows, false for a production KV cache with slot
reuse. Unblocks validation now; does not retire GH#3.

**General route, later, own track:** expose `Select`'s loop counter as a third
`Scan` output. `Select` already tracks the index (it must, to detect
`idx+1 == ctr_max`), so this is "expose a value that exists". High risk -- it
changes the handshake surface of the most delicate module in the fabric.

Also note an incidental finding: an INFLATED running max is harmless for
correctness (`m` is only a stabiliser; `O` and `l` scale identically so `O/l` is
invariant). The existing comment treats it as a defect. It costs range, not
accuracy.

## 2. Numeric validation on the functional path -- cheap, and gated only by (1)

Bluesim CANNOT check numerics at all: `mkALU`'s `compute_binary` returns `x + y`
regardless of opcode, so the merge's `exp` is never evaluated. Every "it works"
result in this project is a dataflow result.

So flash-decode numerics must be validated on the functional/numeric path
(`flash_decoding_numeric_test`), not the fabric. Two things to check:
1. The shift-free merge against a reference softmax attention, at C=1/2/4/8.
2. The `m* = 0` dynamic range specifically -- how large do the logits have to get
   before `exp(m_c)` overflows in bf16? That number decides whether the streaming
   pairwise merge (item 5) is urgent or merely tidy.

Note: with UNIFORM lengths divisible by C, padding is empty and the chunked graph
should match the unchunked one EXACTLY. That is the cleanest correctness test and
it does not need masking -- worth doing first even though uniform lengths are not
a realistic performance workload.

## 3. Cache subsystem -- the COMPARISON BASELINE, not a debugging tool

Read `../../CACHE_HANDOFF.md` first; it warns that two different things are called "the
cache" and that talking past each other is the default failure.

- **memory-hierarchy cache** (`src/Cache/{L1Cache,L2Cache,OffChipMemory}`,
  `src/SMU/CachePMU.bsv`): genuinely orphaned -- not instantiated by the system,
  zero tests. This is the REPLACEMENT MEMORY SYSTEM, i.e. the conventional
  cache-hierarchy design that Elasticy's explicit dataflow is meant to beat. Its
  value is as a head-to-head baseline for the research claim.
- **`mkKvCacheRead`**: live on the critical path (`Tag_KVRead = 2` in all four
  graphs), and its only test has never run.

Why it matters now specifically: section 11 shows naive at **67.3% of peak read
bandwidth with 21.2% stalls** -- the most memory-saturated configuration measured
anywhere -- while FA C=8 gets nearly the same cycles at 45.7%/18.0%. A
cache-based memory system is exactly the alternative that would be expected to
help the saturated case, so the comparison is now well-motivated by data rather
than by principle.

Bring-up work: instantiate it in the system, get its test running, then run the
SAME workload (scale 2 and 4, ragged) through both memory systems.

## 4. Performance: measure the Amdahl fraction directly

The peak speedup is ~2.8x and there is an interior optimum at C=4-8. The ceiling
is the non-attention work that chunking does not touch (qkv_gen, o_proj, MoE, RMS
norm). Curve-fitting suggests attention is ~60% of C=1 cycles
(`1/(1-0.6)` = 2.50x vs 2.82x measured), but that is INFERRED from the curve
shape, not measured.

Do this instead: get a per-phase cycle breakdown from the phase plan and the
per-config activation windows already in the Bluesim log. That gives `f` directly
and says whether the next win is in attention at all. If attention is only 60% of
cycles, further attention work has a hard 2.5x ceiling and the leverage is
elsewhere.

Secondary, cheap: the C sweep showed higher C does strictly more work -- padding
inflates the KV walk (+12.4% at C=16) and the merge finals volume is `regions x C`.
A per-request C (rather than one global C) would let long requests use a large C
while short ones stay at 1. The scale-2 data motivates it: with a 45x length
spread, no single C suits every request.

## 5. Streaming pairwise merge -- removes the one real caveat in the current fix

The shipped merge takes `m* = 0`, which is algebraically exact but has less
exponent headroom than `m* = max`. The fix that keeps a tight shift WITHOUT
reintroducing the reconvergence is a sequential fold over the chunk axis:

```
(m, l, O) (+) (m_c, l_c, O_c):
    m' = max(m, m_c);  a = exp(m - m');  b = exp(m_c - m')
    l' = a*l + b*l_c;  O' = a*O + b*O_c
```

This is a SCAN over chunks, not a reduction-then-rejoin, so there is no
reduce-and-re-expand and no dependence on `accum_rank` reaching a chunk boundary.
It is the same computation the attention already performs over the TOKEN axis as
three coupled `Scan`s (`flashattn.py:880/1001/1016`), and the chunk-axis trip
count already exists as `chunk_ctr`. Priority depends on what item 2 finds about
the actual overflow margin.

## 6. Longer context -- a third scaling point

Scale 4 is running (tokens 364/1,552/16,340, 3,342 KV tiles, `maxN` auto-scales
to 16,384). It tests the two-point crossover extrapolation in section 11.3, which
is currently a weak fit.

If a further point is wanted, `maxN` has to grow beyond 16,384; host cache memory
is only ~0.27 GB at scale 4 so that is not the constraint. Note the extrapolation
predicts the CYCLE crossover near ~27,000-token requests, which would need scale
~7; the MEMORY-TRAFFIC crossover has already happened at scale 2.

## 6b. Placement nondeterminism -- SOMETIMES THINGS DEADLOCK AND SOMETIMES THEY DO NOT

Same config, two compiles, two different programs, two different outcomes.
Measured live on 2026-08-29, scale-4 C=8:

| compile | instructions.hex | outcome |
|---|---|---|
| first  | `da288233` | **DEADLOCK at cycle 10,285** |
| second | `e3f4ef3a` | ran past 60,000 cycles, healthy |

Cause: the placer is nondeterministic AND annealing is WALL-CLOCK bounded
(`placer.rs`), so the iteration count -- and therefore the placement -- varies
with machine load. `HWSIM_PLACER_SEED` alone is NOT enough; `HWSIM_ANNEAL_SECS`
must be pinned too. `layer_v2.sh` pins both. `sweep_par.sh` originally did not,
which produced a false "C=8 and C=16 deadlock at scale 4" conclusion (now
withdrawn); it pins both as of this note and prints each arm's program md5 in the
verdict so divergence is visible instead of silent.

Why this deserves its own investigation rather than just discipline:

1. **A placement-dependent deadlock is a real bug, not just noise.** If some
   placements deadlock and others do not on an identical graph, there is a
   latent ordering/capacity fragility that a lucky seed is hiding. Seed 42 being
   green is not the same as the design being correct.
2. **It contaminates every comparison.** `BASELINE_STATS.md` section 6.1 records
   ~13% run-to-run variance from this. The scale-2 C sweep that produced the
   C=4-8 interior optimum ran UNPINNED; its 22% spread is larger than 13% so the
   conclusion probably survives, but it should be re-run pinned before the
   optimum is treated as settled.
3. **It is cheap to characterise.** A deadlock is detected after 5,000 idle
   cycles, so a failing run terminates in ~3 minutes. Sweeping N seeds on one
   config and counting deadlocks gives a fragility rate per configuration -- and
   the failing placements are then a concrete, small input to diagnose against
   the passing ones.

Suggested first experiment: fix scale 4 / C=8, sweep `HWSIM_PLACER_SEED` over
~10 values with `HWSIM_ANNEAL_SECS` pinned, and record the deadlock rate. If it
is non-zero, diff a failing placement against a passing one (same graph, so the
only difference is unit assignment and order_index) and look for the ordering
inversion.

## 8. NICE TO HAVE, LATER: data-dependent (per-request) chunk factor

Speculative. Do not touch until the items above are done -- this is an
optimisation for an already-working, already-tuned system.

### Why the data motivates it

The optimum C GROWS with sequence length, measured at two scales:

| | C=2 -> C=4 penalty | best C |
|---|---|---|
| scale 2 (median 776 tok) | 1.24x | C=4-8 |
| scale 4 (median 1,552 tok) | 1.81x | C=4 |

And a single batch spans a **45x length spread** (at scale 4: 6 to 511 KV tiles).
So one global C is a compromise for every request simultaneously: the 511-tile
request wants a large C to get parallelism, the 6-tile request wants C=1 because
splitting it further just adds merge overhead to a chunk that has no recurrence
left to overlap.

### PREREQUISITE: we cannot currently estimate the win

Every number in `BASELINE_STATS.md` is a BATCH AGGREGATE. There is no per-request
cycle attribution, so the benefit of per-request C is currently unquantified --
it could be a few percent or it could be large. **Measure that first**: per-request
(or at least per-length-bucket) cycle cost at several C, then compute the win of
picking the best C per bucket versus the best single global C. If the answer is
5%, stop here.

### Three routes, very different costs

`C` is currently COMPILE TIME: `Scan(chunk_factor=C)` becomes `num_contexts=C`
in `PackedConfigs.bsv`, and `Select` is configured with that many control
contexts. It is structural, not a runtime input.

**(a) Length bucketing -- no hardware change, do this one first.** Group requests
into a few length buckets, run each bucket as its own invocation batch with its
own compiled C. This is exactly what real serving stacks do (bucketing by
sequence length is standard practice) and needs no fabric change -- only multiple
resident programs or a reconfiguration between buckets. Open question is the
reconfiguration cost; the fabric already reconfigures per phase, so it may be
cheap. Cheapest path to most of the benefit.

**(b) Compile at C_max and idle unused contexts.** Compile once with C = C_max
(say 8) and give short requests a per-chunk trip count of 0 for the chunks they
do not need. CONCRETE BLOCKER: a zero-trip context trips
`Select: ctr_max must be at least 1, got 0` (`select.rs:301`, and the BSV
equivalent) -- this was hit live during the L4 bring-up. `Select` would need to
retire a zero-trip context immediately instead of asserting. That is a contained
change but it IS a BSV change plus a fabric rebuild. Also wasteful: a short
request occupies C_max contexts' worth of state to use one.

**(c) Truly runtime-variable C.** `Select` activates a data-dependent NUMBER of
contexts, driven by a per-invocation metadata value. This is the "real" version
and by far the most invasive: `num_contexts` is a config field consumed at
configuration time, so this changes Select's control structure, not just a
parameter. Given `Select` is the module whose failures are hardest to diagnose
(see item 1's note on the third-output route), this is a last resort.

### Recommendation

Measure the win first (prerequisite above). If it is worth having, do (a) --
bucketing gets most of the benefit with zero hardware risk. Treat (b) as the
fallback if bucketing's reconfiguration cost turns out to dominate, and (c) as
unlikely to be worth it.

## 7. Latent, real, and not blocking: the t_st/st token defects

Found while debugging flash decoding, unfixed, and NOT what blocked it:

- `TakeLast` decides "last" from `t_st`; the merge `Accum` drains on `st`
  (`buffer.rs::accum_ingest`, and the BSV PMU is likewise st-keyed).
- On the finals stream `st` carries no chunk structure (`count(st>=3)` = 4 at both
  C=2 and C=4) while `t_st` does.
- The Scan fold's `t_st` combine is a MAX in both dfsim and
  `BinaryMap.bsv:76-78`, conflating the loop's level with the streamed operand's
  data nesting. Its own comment says it "adds the loop's on top", but max does not
  add.

Knobs exist for all of these, all opt-in and defaulting to stock behaviour:
`HWSIM_DF_TST_MODE`, `HWSIM_DF_ACCUM_DRAIN_ON_TST`,
`HWSIM_CHUNKED_ACCUM_BUF_RANK`, `HWSIM_DERIVED_CHUNKED_ACCUM_BUF_RANK`.
Worth fixing on their own terms; nothing currently depends on them.
