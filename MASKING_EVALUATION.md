# Masking: difficulty evaluation

Written 2026-08-29. Question: how hard is finishing the ragged-padding mask
(GH#3 / CHECKLIST [T5]), given previous attempts stalled?

## 1. What is already done -- this is "swap in a predicate", not "build masking"

- The **full 4-node mask chain exists** in `flashattn.py` and is correctly
  placed: `qkt' = qkt*mask + (mask-1)*BIG`, applied to `qkt` BEFORE
  `RowWiseMax`, not just to `exp_term`.
- **`Leq` is plumbed end to end**: proto f30 -> parser -> `LEQ_BF16` ->
  `Opcode::LeqBf16`.
- A test pins the decomposition against the fused algebra
  (`decomposed_mask_chain_matches_the_fused_form`).
- The predicate is a literal all-ones, so it masks nothing.

So the cost is entirely in producing ONE value: a per-KV-step index.

## 2. Why it stalled before -- the blocker is real, and I verified it

The correct predicate is `valid(n, c) = (n*tileN + c) < total_tokens`, which
needs the per-KV-step index `n` over the ragged `DynN` axis. The existing
analysis says no BSV-supported operator provides one. Checked:

- `Counter.max` is static; tile counts are per-request ragged.
- `RepeatRef` yields a value constant across steps.
- `Tag_FlatMapCounter` and `Tag_Counter2D` are both absent from `Configs.bsv`.
- The `Scan` lowering DOES synthesize a `Counter` (`downtiler.rs` ~3339), but
  its `max = invocations` and it emits **one tile per loop INVOCATION** (the
  `Select` trigger), not per step.
- An earlier design did drive a `Filter` from `ctr`'s per-element value, but
  `downtiler.rs:3313` records that step as **removed**.

Conclusion: the blocker is accurately described. There is no per-step index
stream in the graph today.

## 3. A route that needs NO per-step index

### 3.1 Two observations

**(a) An inflated running max is harmless.** The existing comment worries that
"masking only `exp_term` leaves an inflated running max". For CORRECTNESS it
does not matter: `m` is only a stabiliser, and `O` and `l` scale identically
with it, so `out = O/l` is invariant to `m` -- the same cancellation argument
that makes the shift-free merge exact (`docs/flashdecode/FLASH_DECODE_EXPLAINED.md` section 3).
An inflated max costs floating-point range, not accuracy.

**(b) Padding corrupts ONLY the denominator, by a computable amount.**
Verified in `dynamic_combined_elasticy.py:312-577`: `k_cache` and `v_cache` are
`torch.zeros(...)` with only `[:num_token_list[i]]` filled by `randn`. So pad
positions are exactly zero in BOTH K and V. Therefore, for a pad row:

    score  = q . 0 = 0
    weight = exp(0 - m)
    contribution to O = weight * v = weight * 0 = 0     <- O is ALREADY CORRECT
    contribution to l = weight     = exp(-m)            <- only l is wrong

So the entire error is

    l_polluted = l_true + n_invalid * exp(-m)

and `n_invalid` (= padded rows - real tokens, covering BOTH the intra-tile
ragged tail AND flash decoding's whole pad tiles) is known AT COMPILE TIME per
request, on the host.

### 3.2 The correction

    l_true = l_polluted - n_invalid * exp(-m)

Cost: one metadata stream on the EXISTING `MetadataGen` path (the same one
`seq_len` and `chunk_ctr` already ride), one `Exp`, one `Mul`, one `Sub`. No
BSV change, no new operator, no fabric rebuild, no per-step index.

Padding always lands at the END of the sequence, so under flash decoding all of
it falls in the LAST chunk. The metadata is therefore a `[B, C]` stream that is
zero except at `c = C-1`, which is compile-time computable.

### 3.3 The assumption, stated plainly

This requires pad cache rows to be **exactly zero**. True by construction in the
current harness. In a production KV cache with slot reuse it is NOT true --
stale rows from other requests would produce arbitrary scores and this
correction would be wrong (and silently so). Mitigations: zero-fill on
allocation, or keep this as the research-demo path and land the predicate for
production.

That is a real limitation, not a footnote. It makes route 3 the right way to
UNBLOCK numerics validation now; it does not retire GH#3.

## 4. Difficulty assessment

| route | what it needs | effort | risk | generality |
|---|---|---|---|---|
| **3. analytic `l` correction** | 1 metadata stream + Exp/Mul/Sub in the epilogue | **low** -- days, no fabric rebuild | **low**, and testable on the functional/numeric path immediately | zeroed pad rows only |
| **A. third `Scan` output exposing `Select`'s loop counter** | `Select.bsv` output port, `Configs.bsv` field, hwsim codegen, parser, STeP `Scan` third output, fabric rebuild | high | **HIGH** -- `Select` is the most delicate module (contexts, end tokens, ordering) and this changes its handshake surface. Note the recorded hazard that BSV struct changes need a full system-sim rebuild and width mismatches present as deadlocks | full |
| **B. `Counter2D` / `FlatmapCounter` BSV support** | a whole new operator: config tag, BSV module, codegen, placement slot | highest | high | full |

`Select` already tracks the step index internally -- it must, to detect
`idx + 1 == ctr_max` -- so route A is "expose a value that exists" rather than
"compute a new one". That is what makes it the right eventual fix. But it is
also surgery on the one module whose failures are hardest to diagnose.

## 5. Recommendation

1. **Do route 3 first.** It is cheap, exact under a stated assumption, needs no
   hardware change, and it unblocks the thing actually blocked right now:
   validating flash-decode numerics on the functional path. It also removes the
   interaction where unmasked padding inflates the `m_c` that the shift-free
   merge exponentiates.
2. **Then route A** for generality, as its own track, with the `Select` change
   landed and regression-tested independently of flash decoding.
3. Do NOT do route B unless `Counter2D` is wanted for other reasons.

## 6. Honest uncertainty

- Route 3's arithmetic is straightforward, but I have NOT measured it. The claim
  "O is already correct" depends on pad V rows being exactly zero, which is
  verified in the harness source but not verified end to end in a run.
- Numerics cannot be checked on Bluesim at all (`mkALU` returns `x + y`
  regardless of opcode), so route 3 must be validated on the functional /
  numeric path, not the fabric.
- Route A's risk rating is a judgement about `Select`, not a measurement. It
  could turn out to be a contained change; the recorded history of that module
  is what drives the caution.
