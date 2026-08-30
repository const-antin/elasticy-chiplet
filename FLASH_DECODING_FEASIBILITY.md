> **SUPERSEDED (2026-08-30) — read `START_HERE.md` first.** Kept for history; statements below may be false. This document predates chunked flash decoding draining on the fabric and the C=1 numeric validation.

# Flash-Decoding Feasibility: Prototype Results and Required Changes

**Verdict: feasible, and cheaper than expected. No BSV changes required.**

A working numeric prototype lives in
`hwsim/src/hwsim/hwsim-df/flash_decoding_numeric_test.rs` (3 tests, all
passing). It runs the full FlashAttention decode cascade (m → ℓ, O) with the
KV sequence split into `C` independent chunks mapped onto `Select`'s
existing `num_contexts` machinery, plus the rescale-and-sum merge epilogue,
and matches a closed-form softmax reference exactly — including a ragged
tail handled by neutral-element padding with **no masking**.

## Why this attacks the real bottleneck

The scan cascade is ~75–80% of the layer's fabric runtime because each ring
lap costs ~23 cycles of pipeline+interconnect latency and processes exactly
one KV tile: utilization ≈ 1/23 ≈ 4%. Chunking gives the ring `C`
independent recurrences to interleave; with `C` at or above the ring's
in-flight capacity, the loop becomes throughput-bound (initiation interval
→ 1 tile/cycle) instead of latency-bound — up to ~23x on the scan segment,
~3–4x end-to-end per the dfsim gantt scaling. Parallelism scales with
context length `N` (the dimension that is actually large in decode) and is
independent of head count.

## The structural insight that collapses the cost

Chunk `c` owns KV tiles `j ≡ c (mod C)` (**strided dealing**, legal because
online softmax is order- and partition-invariant). Under strided dealing,
the natural KV stream order **is already** the `(step, context)`-interleaved
order the multi-context `Select` expects. Consequences:

- **No stream restructuring anywhere in the loop body.** `qkt`, `rescale`,
  `exp_term`, `pv` all stay per-KV-tile in their current order; the three
  rings interleave contexts in the same round-robin order, so cross-ring
  alignment is preserved automatically (verified numerically in the
  prototype).
- The column-stacking / unstacking operator questions from the earlier
  analysis (SCAN_INTERLEAVING_MATH.md) simply do not arise in this
  formulation.
- Uniform per-chunk trip counts (`⌈T/C⌉` after padding) satisfy `Select`'s
  shared `rg_step`/`rg_mx` constraint — the thing that blocked
  batch-interleaving does not block this.

## Prototype contents

`cargo test flash_decoding` (in `hwsim/`):

| test | what it proves |
|---|---|
| `flash_decoding_c4_chunked_cascade_computes_correct_numbers` | C=4 chunked cascade + merge == direct softmax reference |
| `flash_decoding_c1_degenerates_to_plain_cascade` | chunked graph is a strict generalization of today's |
| `flash_decoding_ragged_tail_neutral_padding_is_exact` | T=10, C=4 with `(-inf, 0)` tail padding is EXACT — no masking needed |

The merge epilogue (`m_glob = max_c m_c`; `w_c = exp(m_c − m_glob)`;
`ℓ_glob = Σ w_c ℓ_c`; `O_glob = Σ w_c O_c`; `out = O_glob/ℓ_glob`) is built
entirely from existing operators: `Accum`, `RepeatStatic`, `BinaryMap`,
`UnaryMap`, `TakeLast`, `Broadcast`.

## Required changes (in dependency order)

> **STATUS UPDATE (Aug 27, evening): items 1 AND 2 are DONE — the full
> dynamic path is implemented and validated through PnR.**
>
> - **Knob**: `ELASTICY_FLASH_DECODE_CHUNKS=C` on any
>   `dynamic_combined_elasticy*` compile. Fully dynamic: per-request ragged
>   lengths stay ragged; each request's KV-tile count is padded up to a
>   multiple of C at the metadata SOURCE (host tensor math in
>   `dynamic_combined_elasticy.py`), so every DynN walk pads consistently
>   and the per-chunk trip count (`seq_len_tiled / C`, exact) rides a new
>   MetadataGen stream into the scans' ctr.
> - **Proto**: `Scan.chunk_factor` (field 17, optional) carries C from the
>   frontend; the hwsim parser sets `nodes::Scan::chunk_factor` from it
>   WITHOUT dividing (the frontend already divided the dynamic ctr). The
>   env knob `HWSIM_SCAN_CHUNK_FACTOR` remains for static-ctr experiments;
>   the proto field takes precedence.
> - **Merge epilogue**: implemented in `_online_softmax_tail`
>   (`flashattn.py`) — m-tap `TakeLast(keep_last=C)`, `m_glob` max-Accum,
>   `w = exp(m_c - m_glob)`, weighted add-Accums for `l`/`O`, final div.
>   Runs in its own group (`FLASH_DECODE_MERGE = 12`): the attention color
>   was already at the fabric's 16-CU capacity, and only the tiny C-finals
>   streams cross the new phase boundary.
> - **Validated**: ragged C=4 (per-chunk counts 1–32) compiles, downtiles,
>   and FULLY DRAINS in dfsim (0 errors, 0 shape mismatches); uniform
>   1023-token C=1 vs C=4 both drain with matching stream cardinalities
>   (dfsim is zero-payload by design, so layer-level numerics are not
>   checkable there for ANY graph — numerics rest on the hwsim-df tests
>   below); PnR places (12 colors) and PackedConfigs.bsv carries all three
>   Selects with `num_contexts: 4`. Numeric correctness of the chunked
>   cascade + merge (incl. ragged tails with neutral padding, C=1
>   degeneration): `flash_decoding_numeric_test.rs`, 3 tests, exact.

> **Older status**: item 2 (downtiler) — `nodes::Scan` carries a
> `chunk_factor` field (default 1; contract documented on the field),
> `compute_scan_invocations` and `visit_scan` include it in the context
> product, and two lowering tests in `prepack_df_sim_graph_examples.rs`
> (`scan_with_chunk_factor_*`, `scan_chunk_factor_composes_*`) assert the
> invariants and drain in the df-sim. Additionally,
> `HWSIM_SCAN_CHUNK_FACTOR=C` in the environment makes the parser chunk
> every static-trip-count Scan (dividing the ctr literal to the per-chunk
> count; requires divisibility) — this is the **bluesim C-sweep knob**.
> Caveat: without the frontend merge, each Scan's `TakeLast` emits C
> context-finals per invocation instead of 1, so the run's numerics and
> egress drainage past the scans are NOT meaningful — use it to measure
> ring throughput/II of the scan region against the recorded baseline.

1. **Frontend (`step_tl/end_to_end/attention/flashattn.py`)** — the bulk of
   the work, all program-level:
   - give the decode scans a chunk factor `C` (new Scan attribute or an
     explicit chunk axis), keeping state per chunk at its current shape;
   - tap the m-scan's `next` with a `TakeLast` (the merge needs each
     chunk's final running max; the current graph never exposes it);
   - add the merge epilogue subgraph above (one small phase after the
     scans; barrier volume is 3 streams × C tiles — trivial);
   - pad `N` to a multiple of `C·tileN` with neutral elements, or assert it
     (all current benchmark configs can just choose divisible `N`).
2. **Downtiler (`hwsim/src/hwsim/passes/downtiler.rs`, `visit_scan`)** —
   small: `num_contexts = chunk_factor × tile_fold` (today it is tile_fold
   only, line ~2761), and divide the adapted ctr trip count by
   `chunk_factor`. The multi-context ctr adaptation and the
   `MAX_SCAN_CONTEXTS = 256` guard already exist.
3. **BSV: nothing.** `Select` banks one phase bit per context
   (`Vector#(MAX_SCAN_CONTEXTS, SelectPhase)`); state values live in-flight
   in the ring, not in registers. Uniform trip counts keep the shared
   `rg_step`/`rg_mx` legal.

## Choosing C, and the one measurement to take

Steady-state concurrency is `min(C, K)` where `K` is the ring's token
capacity (pipeline slots + interconnect credit slots along the ~23-cycle
loop; elastic pipelines hold roughly one tile per cycle of latency, so K is
plausibly ~16–23 but has never been measured). Utilization on the scan
segment ≈ `min(C, K)/23`.

- Pick `C ≥ K` (C = 16 or 32; `MAX_SCAN_CONTEXTS = 256` is nowhere near
  binding; `C ≤ T = N/tileN` requires only `N ≥ C·32`).
- **First bluesim experiment**: sweep C ∈ {2, 4, 8, 16, 32} on the small FA
  config and measure ring throughput. The knee of that curve IS K. This
  also validates contexts beyond S=2, the largest value exercised in
  hardware so far.

## Risks / open items

- **Contexts only hardware-validated at S=2.** The BSV design supports 256,
  but S=16–32 has never run in bluesim. (The C-sweep above covers this.)
- **Ring capacity K unmeasured.** If K turns out small (e.g. 8), scan
  utilization caps at K/23 ≈ 35% — still ~8x better than today, and
  raisable later with deeper ring FIFOs (a contained BSV change, only if
  needed).
- **Production raggedness** (arbitrary per-request lengths) needs
  per-invocation neutral padding of the score/value streams — a small
  graph-level pad, *not* masking. Benchmark/paper runs with divisible `N`
  need nothing.
- Composes multiplicatively with head/batch interleaving later (contexts
  multiply), but chunking alone already saturates the ring — the other two
  stop being on the critical path.

## What this replaces on the roadmap

Flash-decoding subsumes both "scan interleaving" (it IS the interleaving,
with a source of parallelism that actually scales) and "masking as a
performance blocker" (neutral padding sidesteps it; masking remains only
for its original correctness use cases elsewhere).
