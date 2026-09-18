# START HERE — flash decoding on Elasticy

Written 2026-08-30. **This is the entry point.** There are ~20 markdown docs in
this repo and most are point-in-time; §5 says which are current and which lie.

---

## 1. One paragraph

The decode layer runs real online-softmax FlashAttention on the CGRA fabric, and
chunked flash decoding (`ELASTICY_FLASH_DECODE_CHUNKS=C`) drains at C=1/2/4/8/16
across three sequence scales. As of today the **C=1 path is numerically
validated** end-to-end against the naive layer (2.31e-07 max relative diff).
**C>1 is NOT numerically validated** — not because it looks wrong, but because the
functional simulator structurally cannot represent chunking (§3). Performance and
drainage results are unaffected by that gap and stand as measured.

## 2. Verified vs not — with the evidence

| Claim | Status | Evidence |
|---|---|---|
| FA C=1 == naive | **verified** | 2.31e-07 max rel, 4096 values, `allclose` True |
| C=1 reproducible | **verified** | bit-identical across 4 rebuilds; 178,550 cycles |
| Merge algebra (all C) | **verified** | torch, ~1e-16 vs fp64 reference, C=1/2/4/8 |
| fp32 overflow limit | **measured** | safe while max logit < ~88 |
| C>1 drains on fabric | **measured** | C=1/2/4/8/16, three scales |
| C>1 output cardinality | **measured** | volume = `regions` independent of C; `commit_discard = 768*C` |
| **C>1 numerics** | **NOT VERIFIED** | no value-level evidence anywhere in the stack |
| **Layer vs ground truth** | **NOT VERIFIED** | FA==naive shows they AGREE; both carry the same intra-tile junk, so a shared error cancels. No torch reference for the full layer exists. |

### Retracted today — do not resurrect
* "C=2/4/8 validated to 1.788e-07." **False.** step_perf computed them as C=1;
  the merge degenerated to an identity pass-through. Identical error at every C
  was the tell (real chunking reassociates differently per C).
* "Padding removal is frontend-only, no fabric change." **False.** Hardware
  enforces equal chunks (§4).
* "No value comparison can distinguish strided from sequential dealing."
  **False** — measured 4.0e+03 relative difference.

## 3. Why C>1 cannot be validated yet

Chunking is expressed in the STeP graph as **a division of one number**
(`chunk_ctr = padded_seq_len / C`) with **no stream-shape change**. step_perf
derives invocation boundaries from stop tokens, so it cannot see chunking at all.

Diagnose with `STEP_PERF_OP_COUNTS=1`. Chunked requires 512 stops where C=1 has 256:

| | C=1 | C=2 (observed) | required |
|---|---|---|---|
| Scan stop tokens | 256 | 256 | 512 |
| TakeLast finals | 256 | 256 | 512 |

Synthesizing the boundary at the Scan **does not work** and the failure is
structural: a boundary must exist in every stream in the region because siblings
get paired, so a lone `ValStop` trips `BinaryMap`'s shape check (`map.rs:110`).
Available as `STEP_PERF_SCAN_CHUNK=synth` for whoever fixes the representation.

step_perf now **panics** on `chunk_factor > 1` rather than returning a plausible
wrong answer. `STEP_PERF_ALLOW_UNCHUNKED=1` for performance-only runs.

**The fix:** give the chunk axis a real rank in the stream shapes. Chunk
boundaries then become ordinary stop tokens and the Scan needs no further change
(`run` is already written against a per-chunk trip count).

## 4. Padding is required by the HARDWARE

Not a frontend choice. `downtiler.rs:3371` folds C into Select's context count:

```rust
let num_contexts = (fold(&tile_size[0]) * fold(&tile_size[1])).max(1) * node.chunk_factor.max(1);
```

so the C chunks are concurrently-active contexts, and the trip count is
*replicated* across them (`downtiler.rs` ~3394: "every context of one invocation
shares the same real trip count"). `Select.bsv` agrees: only `phase` is banked
per context; step counter and trip count are shared because the round-robin keeps
every active context in the same round.

**Consequences.** All C chunks of a request must be equal length → `seq_len` is
padded to a multiple of C → those pad tiles read zero-initialized cache and are
unmasked junk. **Masking (GH#3 / CHECKLIST T5) is the only route that avoids an
RTL change to `Select`.** Per-request dynamic C needs per-context `ctr_max`
banking plus a round-robin that lets contexts retire early — real RTL work.

Note hardware *does* deal strided (`output position mod S`), matching the proto
comment. The strided reading was right about the fabric, wrong only about
step_perf's stream.

## 5. Which docs to trust

**Current:**
* `START_HERE.md` (this file)
* `FLASH_DECODE_CHUNKING_REPRESENTATION.md` — §3/§4 in full detail
* `NEXT_STEPS.md` (2026-08-29) — ranked roadmap
* **`BASELINE_STATS.md` — the primary results artifact.** Parameters, II, C-sweep. **Caveat: the C-sweep table is
  drainage/cycle data measured on graphs whose C>1 arithmetic is unverified.**
* `FLASH_DECODE_EXPLAINED.md`, `UTILIZATION_METHOD.md`, `../../MASKING_EVALUATION.md`

**Removed 2026-08-30** (recoverable via `git log --diff-filter=D --name-only`):
`HANDOFF_NEXT.md`, `HANDOFF_REPORT.md`, `FLASH_DECODE_DEBUG_STATUS.md`,
`FLASH_DECODE_FINISH_PLAN.md`, `FLASH_DECODING_FEASIBILITY.md`,
`FLASH_DECODE_PROGRESS.md`. All predated chunked flash decoding draining; the
first was titled "decode layer does not drain", which is false.

**Not reviewed, may be stale** — from 2026-08-27, kept pending a judgement call:
`../../EFFICIENCY_NOTES.md`, `../../FIX_INVENTORY.md`, `../../WORKING_CONFIG.md`,
`../../SCAN_INTERLEAVING_MATH.md`, `../../CACHE_HANDOFF.md`.

## 6. Commands

```bash
PY=~/opt/anaconda3/envs/step_tl/bin/python3.11

# Functional sim (C=1 is the only numerically meaningful one today)
ELASTICY_FLASH_DECODE_CHUNKS=1 $PY scripts/run_flow.py dynamic_combined_elasticy_fa \
    -c -s --detailed-step-perf --out-dir example/out/mytest
# -> "Passed: true, Elapsed Cycles: 178550"; tensor at <out-dir>/step/output.npy

# Compare two outputs (fails loudly if the REFERENCE is degenerate)
$PY scripts/flash_decode_drivers/compare_outputs.py ref.npy cand.npy "label"

# Did chunking actually happen?
STEP_PERF_OP_COUNTS=1 ...   # Scan elems/stops/ctr-deqs + TakeLast finals

# Naive control
$PY scripts/run_flow.py dynamic_combined_elasticy -c -s --detailed-step-perf ...
```

### Rebuilding step-perf — READ THIS
```bash
cd step_tl/step-perf && cargo build --release
SO=~/opt/anaconda3/envs/step_tl/lib/python3.11/site-packages/step_perf/step_perf.cpython-311-darwin.so
rm -f "$SO" && cp target/release/libstep_perf.dylib "$SO" && codesign --force -s - "$SO"
```
`rm` then `cp` then **re-sign**. Copying over the signed `.so` in place
invalidates the code signature and macOS SIGKILLs on load — **exit 137 at 0s**,
which looks exactly like OOM and is not.

## 7. Traps that cost real time

* `timeout` does not exist on macOS (exit 127).
* `pgrep` for stale runs must include **`build_and_simulate.py`**, not just
  `run_flow.py` — that omission hid an 81-minute orphan burning two cores.
* Placement is nondeterministic — pin `HWSIM_PLACER_SEED`.
* `TOPFILE` must be the **generated** `PackedConfigs.bsv`, not `src/System/`.
* Sids are reassigned every PnR run — pair a bsim log only with its own
  `PackedConfigs.bsv`.
* `run_flow.py` and a Bluesim queue cannot run concurrently (Symbolica is
  single-instance) — a stray run silently kills every remaining arm.
* Bluesim **cannot check numerics at all**: `mkALU`'s `compute_binary` returns
  `x + y` regardless of opcode.
* More in the auto-loaded memory index (`MEMORY.md`), which arrives in context
  automatically each session.

## 8. Next steps, ranked

1. **Masking (GH#3 / CHECKLIST T5).** The only correctness item needing no RTL
   change, and now the only route to correct ragged C>1 given §4. Recommended
   route is the analytic `l` correction, which needs no per-step index.
2. **`hidden_dim >= 512` layer failure.** Affects naive too. The rms_norm buffer
   helps 3-5x but a second defect is unidentified. Blocks bigger models.
3. **Chunk rank in stream shapes** (§3) — unblocks C>1 numeric validation.
4. **Torch reference for the full layer** — closes the last row of §2.
5. Placement nondeterminism characterization (`NEXT_STEPS.md` item 6b).
6. Per-request dynamic C — needs `Select` RTL work; see §4.

## 9. Repo state

All work committed at five levels: super, `step_tl`, `step-perf`,
`step-perf/step_perf_ir`, and pointers bumped. Branch
`integration/flashattention-decode-merge`.

* **~160 commits were unpushed as of this writing** — verify with
  `git log --oneline @{u}..HEAD`.
* `step_tl/step_perf_ir/proto/ops.proto` is still **uncommitted in its own
  checkout**, carrying `chunk_factor`, `passthrough`, `st_from_input`.
  Pre-existing. The generated `ops_pb2.py` IS committed with `chunk_factor`, so
  the frontend builds from a clean clone; it is a source-of-truth inconsistency,
  not a build break. Worth committing.
* Dirty working trees in `elasticy` and `hwsim` are generated `.hex` /
  `PackedConfigs.bsv` artifacts, not source.
