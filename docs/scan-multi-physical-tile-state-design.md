# FlashAttention in the decode layer: state of play, and the `Scan` multi-physical tile design

**Branch:** `integration/flashattention-decode-merge` (same name in `elasticy-integrated`, `hwsim`, `step_tl`, `elasticy`)
**Written:** 2026-08-14, after a long debugging session. Read §1-§3 before touching anything; several
"obvious" conclusions in this area are wrong and cost real time.

---

## 0. TL;DR

The original goal (GH issue #1, `const-antin/elasticy-integrated`) was to take a working FlashAttention
online-softmax cascade and run it inside a working decode layer.

**Done and verified:** the cascade is integrated into the decode layer that actually runs in
`hwsim`'s post-placement fabric simulator; three real, previously-unknown compiler bugs were found and
fixed along the way (one of which also repaired a *separately* failing test); `Scan`/`Select`/`TakeLast`
hardware units were implemented in that simulator for the first time.

**Not done:** the cascade doesn't fully drain. It reaches 87/89 groups in a deliberately restricted
config, and the restriction hides a **numerical-correctness** bug, not just a throughput one. Fixing
it properly is the design in §6, and it's cheap — cheaper than three alternatives that were seriously
considered and rejected (§7).

---

## 1. Orientation: there are FOUR simulators, and conflating them wasted hours

This is the single biggest source of confusion in this codebase. When someone says "it works in the
simulator," always ask *which one*.

| # | Name | Where | What it is | `Scan` support |
|---|---|---|---|---|
| 1 | **Bluesim** | `elasticy/` (Bluespec) | The real hardware description, compiled and simulated. Ground truth. | Yes — `src/SCU/Operators/Select.bsv` |
| 2 | **DAM dfsim** | `hwsim/src/hwsim/hwsim-df/` | Abstract *pre-placement* dataflow sim (DAM framework, thread-per-operator). | Yes — `operators/select.rs`, `take_last.rs` |
| 3 | **rustsim** | `hwsim/src/hwsim/elasticy/` | Cycle-accurate Rust re-implementation of the CGRA fabric. Runs the graph **after** real packing+placement, executing the same per-tile configs that would become Bluespec. Entry point `pb_to_rustsim()`. | Yes, **as of this session** (`b6c22b7`) — previously none at all |
| 4 | **step-perf** | `hwsim/step-perf/` (separate crate, PyO3) | What `step_tl`'s Python `sim.simulate()` calls. | **None.** `todo!()` panic. Out of scope. |

**Critical asymmetry:** `pb_to_rustsim()` hardcodes `par_factor = 1`
(`hwsim/src/test/step_graphs/nonparallel/mod.rs`, ~line 296), so it downtiles every node through the
`p == 1` branch of `Operation::MatmulT`. The real Bluespec path uses `downtile_heterogeneous` with each
node's own `parallel_factor` (4 for `par_dispatch=4`) → the `p > 1` systolic branch. **These are
different lowering paths.** A green rustsim result proves the cascade's *dataflow*, not hardware
equivalence. If you want hardware confidence, target Bluesim on the generated `PackedConfigs.bsv`.

---

## 2. There are also TWO decode layers, and only one of them ever ran

Also a major time sink. They are unrelated implementations.

**(a) `step_tl/end_to_end/dynamic_combined_elasticy.py`** — the "real" production decode layer:
ragged per-request KV cache, MoE, `attention/flashattn.py::build_flashattn_graph_unpar`,
`attention/static_parallel.py::build_static`. **Has never run end-to-end in any simulator.** Its
rustsim tests (`qwen_dynamic_tiling`, `qwen_static_tiling`, `mixtral_*_tiling`) are all pre-existing
`#[ignore]`s blocked on an unrelated MoE front-end gap: `"Unsupported operation type: ExpertAddrGen"`.

**(b) `step_tl/tests/test_elasticy_full_decoder.py::test_full_decoder`** — a simpler, self-contained
decoder (LayerNorm → attention → out_proj → residual → LayerNorm2 → SwiGLU → residual2), no KV cache,
no MoE. **This one genuinely runs in rustsim** and is the only decode layer that does.

Early in the session the cascade was ported into (a). That was the wrong target — reverted in
`step_tl@ca1ee99` — and re-targeted at (b) in `step_tl@94eb534`. If you're picking this up: **(b) is
the one with a green baseline.** (a) needs the MoE front-end gap fixed first, which is a separate task.

---

## 3. What works right now (all verified by running it, not inferred)

### FlashAttention itself
| Test | Result |
|---|---|
| `hwsim_df::flash_attention_numeric_test::flash_attention_line9_cascade_computes_correct_numbers` | passes — IR-level **numeric** correctness of the recurrence, incl. `-inf` init |
| `simple_step_perf_parser::test::parses_real_python_flash_attention_cascade_to_bsv` | passes — real Python cascade → real Bluespec |
| `simple_step_perf_parser::test::parses_real_python_scan_program_to_bsv` | passes |
| `prepack_df_sim_graph_examples::` (13 tests, `--test-threads=1`) | **11 passed**, 2 failed (`downtiled_matmul_t_*`, pre-existing, unrelated) |
| `step_tl/tests/test_flash_attention_full_cascade.py` | builds; its Bluesim fixture `elasticy/test/flash_attention_full_cascade_realmatmul` was validated on the `scan` branch |

⚠️ Note the numeric test uses a **single physical tile**. See §5 — that's exactly the regime where the
bug in §5 cannot appear. So "FlashAttention is numerically verified" is true only for 1-tile states.

### The decode layer
| Test | Result |
|---|---|
| `rustsim_instantiator_full_decode_stitched_tile_d_32` | **passes** — 112/112 groups, ~29750 cycles |
| `rustsim_instantiator_full_decode_stitched_tile_d_512` | **passes** — 108/108, 25000 cycles. *Was failing* (stalled at 60k) before `ad4554b` |
| `test_full_decoder` through step-perf (`simulate()`) | passes, 230540 cycles |
| Full `cargo test --lib` | 48 failures / 305 tests recorded — **identical to pre-session baseline**, no regressions |

The suite pre-existingly SIGABRTs partway through on an unrelated crash
(`test::overlap::test::lin_square_over_lin_lin` area); the abort point varies, so compare only the
intersection of tests recorded in both runs.

### FlashAttention *in* the decode layer
| Path | Result |
|---|---|
| → full `hwsim` PnR → real Bluespec | **works**: 3 `SelectConfig` with real wired `ctr_max`, 2 `Tag_TakeLast`, 0 `AR_Const` fallbacks, 0 `InlineOuterEnd` |
| → rustsim | **87/89 groups**, one stall left (§4) |
| → step-perf | impossible, no `Scan` support |
| → Bluesim | blocked on `Tag_InlineOuterEnd` being unimplemented in `elasticy`'s BSV (KV-cache path, unrelated to FlashAttention — `grep -rn InlineOuterEnd elasticy/src/` is empty) |

---

## 4. Commits from this session

In `hwsim` (all on `integration/flashattention-decode-merge`):

1. **`5062bd6`** — *Support genuinely dynamic `Scan` trip counts in codegen.* `Select.bsv` always
   supported a runtime `ctr_max` via its `recv_ctr_max` port, but `simple_step_perf_parser.rs`
   panicked unless the trip count was statically known, and unconditionally discarded the real `ctr`
   edge. Now routes that edge through when the count isn't static. Also removed a nonexistent
   `--from-npy` flag from `dfsim.rs`.
2. **`b6c22b7`** — *Real `Select` and `TakeLast` units in rustsim.* rustsim had **no** implementation
   of either; `fabric_builder.rs` silently substituted a degenerate, unwired `Counter`. So rustsim
   could not correctly execute *any* graph containing a `Scan`. Added `SelectConfig`/`TakeLastConfig`
   plus per-thread stateful eval mirroring `Select.bsv`'s `compute` rule. 7 new unit tests.
3. **`b50a706`** — *`ARConst` delivers per invocation.* Was a one-shot placeholder (single-element
   `ArLinear`). A first attempt made it free-running, which flooded a 16384-deep buffer and deadlocked
   the mesh — that reasoning is preserved in a long comment; **do not make it free-running again.**
4. **`ad4554b`** — *Keep a `Streamify`'s `RepeatStatic` when `repeat_factor == 1`.* `step_py` builds a
   `Streamify`'s shape as `in_shape + repeat_factor + buffer_shape`, so `[1]` is a **degenerate axis,
   not an absent one**. The parser optimized the node away, building a stream one nesting level too
   shallow, which shifts every downstream stop-token **depth** threshold by one — an
   `AddressReaderRef` with `trigger_rank = r` then saw `r-1` and pulsed once instead of once per
   row-block, delivering half the weight tiles its matmul's strict 1:1 zip needed. This is what fixed
   `tile_d_512`. Regression test:
   `simple_step_perf_parser::test::streamify_repeat_factor_one_still_emits_a_repeat_static`.
5. **`ecf72e0`** — *Multiple `Scan` loop invocations.* Two counts were independently pinned to 1: the
   downtiler's trigger `Counter(max=1)` and the parser's one-shot `ctr_max` Literal. `Select` consumes
   **a trigger AND a `ctr_max` per invocation**, so any graph scanning per (batch, query-tile) ran once
   and starved everything downstream. Both halves now read one shared
   `downtiler::compute_scan_invocations` map keyed on the `Scan`'s `ctr` channel so they cannot drift.

In `step_tl`: **`94eb534`** — `build_flashattn_prefill_attention` + `test_full_decoder_flashattn`,
wiring the cascade into decode layer (b). Plus `ca1ee99` reverting the wrong-target port.

### Hard-won constraints encoded in those commits — please don't relearn these

- **The trigger count and `ctr_max` supply must move together.** Raising only the trigger measurably
  made things *worse* (79/89 → 63/89 groups) because `Select` blocked forever awaiting a `ctr_max`
  that never came.
- **Do not put a `RepeatStatic` on the `ctr` path** to produce N copies. Tried it; the stall moved onto
  those exact new nodes. `RepeatStatic` promotes stop-token depth — the very signal `Select` reads its
  trip count from (same property as bug #4 above). `ecf72e0` instead gives `nodes::Literal` a `count`
  so one `mkAR_Const` answers N times: no extra nodes, **no extra IO slots** (the fabric has only
  ~12-15 IO tiles).
- **Invocations ≠ product of outer stream axes.** The downtiler appends the state tile's fold axes
  *inside* the scanned axis, and each physical tile is an independent loop carry, so
  `invocations = outer axes × tile fold`. Verified against post-downtile stream lengths: m-scan 4,
  o-scan 16, l-scan 4.
- **`IOCfg::ARConst` carries `count`, but `packed_codegen.rs` destructures it away with `..`.** Real
  `mkAR_Const` is a register that's always ready; cardinality is a simulation-modelling detail.
  Verified empirically: regenerating `PackedConfigs.bsv` stashed-vs-applied leaves every
  `AR_ConstCfg{ output_idx, value }` line byte-identical. **Keep it that way.**

---

## 5. The remaining problem — and it's about numerics, not just draining

**The hardware only ever operates on 16×16 tiles.** A larger logical tile is split into several
physical tiles by the downtiler.

The cascade's output accumulator carries state of shape `[tile_n, head_dim]`. At `[32, 64]` that's
**8 physical tiles** (2 rows × 4 cols). Each physical tile's recurrence is **completely independent** —
it's 8 separate accumulators that merely happen to be described as one tensor.

The downtiler flattens the axes so physical tiles arrive *consecutively within each step*:

```
step 0: sub0 sub1 ... sub7    step 1: sub0 sub1 ... sub7   ...
```

`Select` chains "whatever arrived last into what arrives next", so it produces
`sub0 → sub1 → … → sub7 → step1's sub0` — **feeding column 0's accumulator into column 1's.** Unrelated
columns of the head dimension get mixed.

The *tile count* is right either way (8 physical tiles × 2 steps = 16 messages), so **the design can drain
and look healthy while computing the wrong answer.** Nothing in rustsim or Bluesim checks numerics
here; the only numeric check that exists (`flash_attention_numeric_test`) uses one physical tile.

**This is not FlashAttention-specific.** *Any* `Scan` whose carried state exceeds 16×16 has it. It went
unnoticed because every prior `Scan` user is a toy test with 4×4 tiles → one physical tile per state →
one loop → trivially correct chaining. The cascade's own correctness was established in exactly the
regime where the bug cannot appear, which is why "it worked standalone, so it should be plug-and-play"
was a reasonable expectation and still wrong.

### The current uncommitted working state

`step_tl/tests/test_elasticy_full_decoder.py::test_full_decoder_flashattn` is set to
`n=64, d=d_qkv=16, tile_n=tile_d=tile_d_qkv=16` so **every** scan state is one physical tile
(`[16,1]` and `[16,16]`). This is **not a fix** — it's a restriction that stays inside the regime where
the lowering is sound, so the numbers mean something. It takes the target 79/89 → **87/89**.
Also uncommitted: a doc-comment update on `full_stitched_flashattn.rs`, and the regenerated
`.pb` fixture. Commit or discard as you see fit; the config choice is documented inline.

### The one remaining stall at 87/89 (separate bug, not §6)

```
stalled groups: g79(PMU at (1,2)), g80(IO at (1,0))
mesh holds 0 undelivered packet(s)
g79 stages: s0[] s1[] s2[] s3[l2=2/2] s4[l2=2/2] s5[] sends[]
FRONTIER g79 'PMU_3META_COMPUTE' nodes=[165, 166] upstream=[78, 7] (all upstream done)
```

`g79` is the final residual-add / write-back `Bufferize`; `g80` is the `IO` store waiting on it. Mesh is
empty and all producers finished, so this is **not** backpressure — g79 holds 2 tiles on lane 2 at
stages 3-4 and never advances. Unrelated to `Scan`/`Select`/`TakeLast`; the same pair also stalled
behind the (now-fixed) invocation bug. **Start here if you want the quickest win** — it's likely
smaller than §6.

---

## 6. Proposed design: S independent control contexts in `Select`

### The key fact that makes this cheap

**`Select.bsv` stores no tile data at all.** Its entire state (`src/SCU/Operators/Select.bsv`, ~line 100):

```bsv
Reg#(ConfiguredState) configured    <- mkReg(NOT_SELECTED);
Reg#(UInt#(16))       cur_idx[2]    <- mkCReg(2, 0);
Reg#(UInt#(16))       max_idx[2]    <- mkCReg(2, 0);
Reg#(SelectPhase)     phase[2]      <- mkCReg(2, ReadyForTrigger);
Reg#(EndToken)        captured_trigger_et[2] <- mkCReg(2, 0);
Reg#(Bool)            truly_done[2] <- mkCReg(2, False);
Reg#(Scalar)          init_data     <- mkReg(0);   // a SCALAR, not a Tile (GH #9)
```

`Select` is a **mux with a step counter**. The loop-carried *value* is never inside it — it is in flight
on the feedback channel through the FIFOs and the mesh. (The `[2]`s are `mkCReg` concurrent registers
for same-cycle rule ordering — **not** thread banks.)

### The design

Give `Select` **S independent control contexts** — one per physical tile of the carried state —
where a context is just `(cur_idx, max_idx, phase, captured_trigger_et, truly_done)`. Select among them
per arriving physical tile.

Cost: **~50 bits of counters and flags per context.** No tile storage, no datapath replication, no
memory. For `[32,64]` (S=8) that's a few hundred bits total.

Why it's also the *throughput* answer: the stream already arrives `(step, sub0…subS)`, so consecutive
messages belong to **different** contexts and are mutually independent. The long loop-carried round trip
(fold `Map` + mesh hops) gets filled structurally — S iterations in flight, no stalls. If the round trip
is L cycles, a single recurrence runs at `1/L` utilization; S interleaved contexts give `min(S,L)/L`.
This is classic C-slow retiming, and it comes for free from the ordering that currently causes the bug.

### Sketch of the work

1. **Bluespec** (`elasticy/src/SCU/Operators/Select.bsv`): promote the five control registers to
   `S`-element vectors; add a context selector. `S` needs to be a config field (or a fabric parameter
   bounded by the largest supported tile ratio) since it's a property of the graph, not the unit.
   `SelectConfig` in `elasticy/src/SCU/Configs.bsv` and hwsim's
   `passes/codegen_config.rs::MetaCfg::SelectMeta` grow a field.
2. **Context index derivation.** The unit must know which physical tile an arriving message belongs to. Two
   options: (i) a modulo-S counter advanced per message — trivial, valid because arrival order is a
   dense `(step, sub)` walk; (ii) derive from the message's stop-token/`t_st` depth. (i) is simpler;
   confirm against the actual `st`/`t_st` pattern in a trace before committing.
3. **rustsim** (`hwsim/src/hwsim/elasticy/elements/meta.rs`, `Cfg::Select` arm): its state is already
   banked as `[Reg<…>; NUM_THREADS]` — the right *shape*, wrong index (a thread id nothing assigns) and
   wrong bound (`NUM_THREADS = 2`). Re-index by physical tile context and size by S.
4. **DAM dfsim** (`hwsim/src/hwsim/hwsim-df/operators/select.rs`): same change; single-context today.
5. **Lowering** (`hwsim/src/hwsim/passes/downtiler.rs::visit_scan`): compute S from the state tile's
   fold (it already computes the closely-related `compute_scan_invocations` — note the *invocation*
   count currently multiplies in the tile fold, so if `Select` handles physical tiles as contexts, that
   multiplication likely moves here and should be re-derived, not just copied).
6. **Also needed for the cascade specifically:** `visit_scan` builds its fold `Map`s directly from the
   `Scan`'s logical tile size and so never gets `visit_map`'s
   `handle_implicit_broadcast_map_elementwise` adapter (`RepeatStatic(col_fold)` + `Flatten`). That's
   why the o-scan's fold zipped 8 against 32 at `[32,64]`. Compare `g86`/`g88` in a `[32,64]` trace,
   which *do* have that adapter.

### How to validate it

Numerics are the point, so a drain check is not sufficient. Extend
`hwsim_df::flash_attention_numeric_test` to a **multi-physical-tile** state (e.g. `[32,64]`) and assert
the values — that test is the only real numeric oracle in the tree, and it currently only covers S=1.
Then re-run `rustsim_instantiator_full_decode_stitched_flashattn` at a realistic `head_dim` (64) and
confirm both drain **and** agreement with a PyTorch reference.

---

## 7. Alternatives considered and rejected (with reasons — don't re-derive these)

| Option | Why rejected |
|---|---|
| **S replicated `Select` units** | Assumed it replicated a datapath; it doesn't (see §6 — no tile state), but it still replicates whole fabric tiles, ports, routing and placement pressure for what is ~50 bits of counters. Strictly worse than S contexts inside one unit. |
| **Reorder so the scanned axis is innermost** (arrive `(sub, step)`) | Correct, and needs only one context — but upstream *produces* `(step, sub)`, so it requires transposing the stream: buffer `ctr_max × S` tiles before emitting anything, plus it serializes the physical tiles and throws away the latency-hiding opportunity. Pays memory *and* latency to avoid a few counters. |
| **PMU-resident loop state** (like `Accum`'s `accum_rank` Bufferize) | Tempting because `Accum` demonstrably scales to `[32,64]` this way, which is exactly why the naive decoder has no such trouble. But `Accum`'s fold is a *single* elementwise op that fits the PMU group's one compute slot; a `Scan` fold is `fn1` **and** `fn2` (`O_prior*rescale + pv` = Mul + Add) — too much logic for a PMU group. Splitting state-in-PMU from logic-in-CU would work but is far heavier than §6, and unnecessary once you know `Select` holds no tile data. |
| **Use the fabric's existing thread mechanism** (`NUM_THREADS`, per-thread banks, `RoundRobin`) | This is the *right idea* and §6 is its narrow form. But: (a) **the real Bluespec has no thread concept at all** — zero mentions of "thread" in `Select.bsv` or fabric-wide, no thread tag on `ChannelMessage` in `Types.bsv`; `NUM_THREADS = 2` is a **rustsim-only modelling construct**; and (b) **no compiler pass ever assigns a nonzero thread id** — every `with_thread` call merely forwards an incoming one. So the general mechanism is unexercised and unimplemented in hardware. §6 gets the same benefit for this specific case without inventing fabric-wide multithreading. |
| **Shrink tiles so every state is one physical tile** | What the current uncommitted config does. Fine as an honest smoke config; useless at realistic `head_dim`. Not a fix. |

---

## 8. Dead ends and false root causes from this session

Recorded because each looked convincing and none survived evidence. If you find yourself reaching one
of these, it's already been tested.

1. **"Asymmetric matmul replay counts (`repeat_n=4` vs `repeat_m=2`)"** — measured on a config that
   later changed. At the failing config both are `2` and it still deadlocked.
2. **"`downtiler.rs`'s `b_transposed` / `len-3` vs `len-4` selection is inverted"** — it isn't. The
   design comment above `Operation::MatmulT` (~line 1611) documents weight tiles as `[LN, LK]`, so
   `b_transposed` means `[LK, LN]` layout and both branches are correct.
3. **"The `p == 1` MatmulT branch breaks at contraction extent 1"** — directionally right about the
   degenerate axis, but the defect was one layer upstream in the parser (bug #4 in §4). Instrumenting
   that branch showed **every** quantity it computes was identical between a passing and a failing
   graph; only the outer stream shape differed (`[1,2,16]` vs `[1,2,1]`).
4. **"`tile_n != tile_d` is the trigger"** — tested directly; identical stall with `tile_n == tile_d`.
5. **"`tile_d_512` is an unrelated pre-existing failure"** — it was the *same* bug (`d == tile_d` →
   `repeat_factor [1]`) and `ad4554b` fixed it.

**The technique that actually worked, every time:** instrument the suspect code to dump its computed
quantities, run a **passing** graph and a **failing** graph, and diff. Reasoning from the code alone
produced three wrong answers in a row.

---

## 9. Useful commands

```bash
# The target (currently #[ignore]d)
cd hwsim && cargo test --lib \
  "full_system_tests::full_stitched_flashattn::stitched_flashattn_tests::rustsim_instantiator_full_decode_stitched_flashattn" \
  -- --exact --nocapture --ignored          # ~160s

# The green baselines — must not regress
cargo test --lib "full_system_tests::full_stitched::stitched_tests::rustsim_instantiator_full_decode_stitched_tile_d_32" -- --exact --nocapture   # ~200s
cargo test --lib "prepack_df_sim_graph_examples::" -- --test-threads=1   # expect 11 passed / 2 pre-existing failures
cargo test --lib "simple_step_perf_parser::test::parses_real_python_flash_attention_cascade_to_bsv" -- --exact

# Regenerate the flashattn graph after editing the Python
cd step_tl && PYTHONPATH="src:src/proto:." \
  ~/opt/anaconda3/envs/step_tl/bin/python3 -c \
  "import tests.test_elasticy_full_decoder as m; m.test_full_decoder_flashattn()"
cp step_tl/elasticy_data/rebuttal/full_decoder_flashattn.pb \
   examples/full_decode_stitched_flashattn/full_decoder_flashattn.pb

# Full PnR to real Bluespec (the path that already works for this graph)
cd hwsim && ./target/debug/pnr \
  --pb ../examples/full_decode_stitched_flashattn/full_decoder_flashattn.pb \
  --out-dir /tmp/out --auto-size-fabric        # PackedConfigs.bsv in /tmp/out/graph/
```

Notes: use `~/opt/anaconda3/envs/step_tl/bin/python3` explicitly — `conda activate step_tl` does not
change `python3` on this machine, and the system 3.9 can't parse `int | DynDim` annotations. Cleanup
`git checkout -- examples/ scan_real_bsv_codegen_test/` and `rm -rf scan_init_min_sentinel_test` after
test runs; several tests regenerate artifacts there.
