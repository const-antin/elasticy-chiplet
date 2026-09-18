# Why the decode layer fails at hidden_dim >= 512

Investigation of `NEXT_STEPS.md` item 0a (head_dim=64/128), 2026-08-30.
All arms NAIVE unless stated, placement pinned (seed 42, anneal 30s).

## 1. It is NOT an FA bug and NOT a flash-decode bug

At head_dim=128 (heads 16, hidden 2048) EVERY config deadlocks:

| config | result |
|---|---|
| naive | DEADLOCK 22,433 |
| FA C=1 | DEADLOCK 21,757 |
| FA C=4 | DEADLOCK 21,434 |

So `_fa_wide` failing is a LAYER-WIDE failure at width. Naive is therefore the
right debugging vehicle (no scans, no contexts, no merge).

Corollary: item 0a is blocked behind a pre-existing bug that also breaks naive,
and fixing it benefits both.

## 2. The threshold is exactly hidden_dim >= 512

Bisect on naive, heads=16 throughout:

| head_dim | hidden | result |
|---|---|---|
| 16 | 256 | **Test complete 71,028** |
| 32 | 512 | DEADLOCK 6,153 |
| 64 | 1024 | DEADLOCK 8,600 |
| 128 | 2048 | DEADLOCK 22,433 |

hidden 256 drains; 512 dies. This matches `qkv_gen.py`'s documented rms_norm
limit to the value: *"The reconvergence only overflows a PMU once
hidden_dim >= 512."*

The hd16 arm is a CONTROL and matters: the shipped baseline runs heads=**8**,
this bisect forces heads=**16**. Its clean drain proves heads=16 alone is not the
problem, so the variable really is width.

## 3. The rms_norm buffer is load-bearing but NOT sufficient

`ELASTICY_BUFFER_NORM_FASTPATH=1`, and a new
`ELASTICY_NORM_BUFFER_PASSTHROUGH=1` variant:

| head_dim | no buffer | storing buffer | passthrough buffer |
|---|---|---|---|
| 32 | 6,153 | **19,580** (3.2x further) | 22,814 |
| 64 | 8,600 | **26,004** (3.0x further) | 23,187 |
| 128 | 22,433 | **122,817** (5.5x further) | (running) |

Two conclusions:

- **The buffer helps a lot and is genuinely load-bearing** at hidden >= 512, but
  it does NOT fix the deadlock. A SECOND defect remains.
- **`qkv_gen.py`'s comment that default-on is "the BROKEN configuration" is
  STALE.** The storing buffer is strictly better than no buffer at every width
  measured. Whatever context-11 deadlock motivated turning it off has evidently
  been fixed by other work since.

### REFUTED: passthrough is not the answer

Hypothesis was that the buffer fails for the same reason `flashattn.py`'s qkt
fast path needs `passthrough=True` ("a STORING Bufferize gates chunk release on
the token slot"). Measured: passthrough is a WASH -- better at hd32 (22,814 vs
19,580), WORSE at hd64 (23,187 vs 26,004). Reasoning by analogy from the other
fast path did not transfer. The knob is kept, defaulting off.

## 4. REFUTED: boundary-barrier capacity

Section 6 gives the barrier volume as `batch x hidden_dim/16` tiles against a
1024-entry PMU, which at batch 32 is 1024 (hd32), 2048 (hd64), 4096 (hd128) --
suggesting hd32 should be fine and hd64+ over budget. But **hd32 is exactly AT
budget and still deadlocks**, so capacity does not explain the threshold.

The intended test (reduce batch) is also not available at hd128: batch 8 fails to
COMPILE, with

    downtiler does not support transformation RepeatStatic for node output tile
    size [Static(8), Static(2048)]: x dimension 8 is not a multiple of hardware
    tile size 16

The x dimension is the BATCH, so **batch must be a multiple of 16**. Batch 8 is
not a legal configuration. Batch 16 is legal but still leaves hd128 at 2x over
budget, so batch sizing alone cannot bring hidden 2048 within the barrier limit.

## 5. Where the residual failure is

With the buffer at hd32, the run produces ~6x more config-activation events than
without (115 vs 18) across a 4-phase plan, and stalls with all four schedulers
not-finished and ~10 units still busy. So the buffer clears an EARLY (phase-1)
failure and the residual stall is later in the layer.

CAUTION on counting: `Next config:` log lines carry no id and `write_config id N`
repeats ids across unit types, so neither count is a number of DISTINCT configs.
"115 vs 18" is a ratio of activation EVENTS, nothing more. An earlier draft of
this note read it as "115 of 124 configs", which is wrong.

## 6. Open

- Does the buffer let **FA** (not just naive) run at hidden >= 512? Arms in
  flight at hd32, C=1 and C=4, storing and passthrough. This is what item 0a
  actually needs -- fixing naive proves nothing about FA.
- What is the second defect? It is late in the layer, not the rms_norm
  reconvergence.
- Note item 0a's premise needs revising regardless: head_dim only widens **O**.
  m and l stay at ONE context unless `query_per_kvhead >= 17`, which needs
  `num_heads >= 32`. So even a working head_dim=128 would not test the
  serial-recurrence hypothesis for m/l.
