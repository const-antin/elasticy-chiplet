# FlashAttention on Elasticy — status and checklist

Living doc. Numbers here are measured on Bluesim unless marked otherwise.

## Reference numbers

| config | result | notes |
|---|---|---|
| naive decode layer (`dynamic_combined_elasticy`) | **40,663 cycles** | baseline; reproduced identically across 4 fabric builds |
| FA decode layer (`dynamic_combined_elasticy_fa`) | **156,111 cycles** | ~3.8x naive |
| naive + II=2.0 | **40,183 cycles** | −1.2% |
| FA + II=2.0 | **156,071 cycles** | −0.03% |
| full Qwen1_5b + FA (`..._fa_big`) | **deadlock ~19.5–22.8k** | see [T1] |
| simulation rate | **68 cycles/sec** | measured, not the 75 assumed earlier |

### Decode-layer shapes (`SmallerQwen1_5b`, `is_small=True`)

`hidden_dim=128, head_dim=16, num_heads=8, num_kv_heads=8, query_per_kvhead=1,
dim=128, moe_inter_dim=128, n_routed_experts=60, n_activated_experts=4`

Workload: 32 requests, ragged KV from `dynamic_par/azure_trace/b64/conv_stdev1034_0001_0064.npy`
— 91–4085 tokens/request (mean 831, total 26,594), 3–128 KV tiles/request (total 847),
`tile_seq_len=32`, `maxN=8224`, `scale_seq=1`, `seed=5`.

Derived: 192 proto ops → 343 downtiled nodes → 136 groups. Scan invocations
= 32 × 8 = **256** (= `Counter max`). All three Scans `num_contexts: 1`.
Cross-check: 847 KV tiles × 8 heads = 6,776 = measured score-stream volume.

Full `Qwen1_5b`: `hidden_dim=2048, head_dim=128, num_heads=16, num_kv_heads=16`.
Scans get `num_contexts: 1, 1, 8`; `Counter max: 512, 512, 4096`.

## Done and committed (`a202dd1` + submodule commits)

FlashAttention runs end-to-end in the decode layer. Five defects, each at the
node that actually failed:

1. `Sub(qkt, m_next)` stuck in strict-match — the provenance pass only handled
   `Scan` `prior` taps, not `next` taps
2. `st_from_input` silently dropped on the MMU path (`packed_codegen.rs`
   hardcoded both flags off) — a matmul's token choice was unrepresentable
3. **Root cause:** the `Scan` loop never emitted the logical level it adds
   (`T_ST.md` rule 2), so `TakeLast` saw `t_st >= 1` on all 20,328 tiles and
   reduced nothing. Fixed in `Select` (marks the level) + `BinaryMap` (takes
   `max` of both operands' `t_st` so the fold preserves it)
4. `TakeLast` rank 1 → 2
5. Self-inflicted: the `TakeLast` provenance rule over-applied to the
   post-attention residual `ADD`, starving the MLP path. Now matmul-only, with
   a hermetic regression test verified to fail when the guard is removed

Why the suite missed all of it: every cascade oracle runs a **single**
invocation, where "keep the last tile" and "keep every tile" are
indistinguishable; the multi-invocation ones hand-mark `t_st` with
`close_last_logical`. The decode layer is the first case that is both
multi-invocation (256) **and** fed by real reader-generated `t_st`.

## Validated, not yet committed

- [x] **32-way parallel heads** (`elasticy`) — `typedef 32 MAX_PARALLEL_HEADS`.
      Three independent bounds, each masking the next:
      | # | bound | symptom |
      |---|---|---|
      | 1 | `Vector#(8, VPStorageLoc)` (storage) | config rejected by validation |
      | 2 | `UInt#(4)` head counter (couldn't *count* to 16) | `Tiles: 0/256` |
      | 3 | `for (i = 0; i < 8)` (couldn't *populate* past 8) | B2L exactly 8 tiles, any `n` |
      All 4 unit tests pass (B2L n=16 256/256, n=32 1024/1024, both L2B).
      Cost ~1,516 flops/PMU. Naive unaffected.
- [x] **`storage_limit` parallel floor** (`hwsim`) — cleared 4 real validation errors
- [x] **II 2.5 → 1.997** (`abeeb3f` PMU half re-landed) — **safe on both layers**
      (naive 40,183 / FA 156,071, zero errors, o_proj still 128/128). The
      cycle-36,153 failure that forced the original revert does not reproduce.
- [x] Test watchdog scaled with tile count (was a flat 50k tuned on 64-tile cases)
- [x] `scripts/compile_layer_step23.py` — CompileLayer steps 2–3, was manual
- [x] **Merge verified**: II=**1997** on the merged tree (histogram `1=192,
      3=191` -- alternating 1,3, i.e. mean 2, not a uniform 2), with 32-head
      coexisting (`mkPMUParL2B_16x16_16heads` and `mkPMUParB2L_32x32_n32`
      both PASSED).

### Compile-pending (edited 2026-08-24, not yet built)
- [ ] **Logging value-test conversion**, 61 sites -- see [T8]. ~41% fewer log
      lines. PMU logging untouched.
- [ ] **PMU stall diagnostics reachable** -- see [T1]. `oom_stall_cycles`
      20000 -> 3000 (was above the 5000-cycle watchdog, so the OOM report
      could never print) plus a one-shot non-fatal `PMU[..] STALLED` dump.
- [ ] **Reverted**: the `logicalTileStop` exclude-zero-dims change, in both
      `ReconfigurableIOUnit.bsv` and `address_readers.rs`. Diagnosis was
      wrong -- see [T1].

## Open

### [T1] Full model deadlock — highest priority

**Status 2026-08-24: the `logicalTileStop` diagnosis below is RETRACTED.**
It was built on the wrong field. Evidence against it:

- The three stalled Bufferizes (PMU9/11/13) both report
  `accum_reduces_t_st_level: False` and `token_promotes_t_st_level: False`,
  so `t_st` is inert at those nodes.
- Every PMU **release/admission** decision reads `st`, not `t_st`:
  `processStopToken(drain_st, rg_rank)` (`BSV_PMU.bsv:1731`),
  `tt.st >= rg_repeat_rank` (2154), `np_emit_st >= par_eff_rank` (1794).
  `t_st` is only carried, plus two transforms gated by the two flags above
  (`drainTileSt` 99-101, `store_t_st` 1051-53, `drain_t_st` 1738).
- `st` on the stalled port **does** reach the release value: `st=0` x5082,
  `st=1` x35, `st=2` x5 against `rank: 2`. The claim "no release condition
  ever occurs" was false.

Both files reverted to HEAD (`ReconfigurableIOUnit.bsv`,
`address_readers.rs`); `git diff` is empty in each.

**What the evidence actually shows** (`get_stuck.py` on `A_full_run.log`):
98 stuck messages = 7 destinations x exactly 14 each, and the 7 map 1:1 onto
the units that never finished in the finalDONE_DBG snapshot.

| sid | dest | stuck since | payload |
|---|---|---|---|
| PMU 9 | (1,2) | CC 11570 | tile 0x1402 = 5122, st=0 |
| PMU 11 | (8,1) | CC 11015 | tile 5122, st=0 |
| PMU 13 | (6,9) | CC 14484 | tile 5122, st=0 |
| PMU 38 | (5,2) | CC 663 | tile 6, st=0, t_st=2 |
| MMU 0/1/2 | (1,3),(7,1),(5,7) | CC ~2761 | tile 2, st=0 |

Tile index 5122 matches the 5,082 `st=0` tiles counted on that port. So each
of PMU9/11/13 swallowed ~5,122 tiles of one rank-2 stream and stopped
accepting. Per-PMU capacity is 128 sets x 8 tiles = **1,024 tiles**, so a
5,122-tile stream *must* spill to neighbours/off-chip.

**Blocker found in the diagnostics, not the design.** `BSV_PMU.bsv` has a
`detect_storage_exhausted` rule that prints exactly the needed breakdown
(own vs hosted tiles, sets/pages/vp free, and a rank-hoarding hint), but it
required `oom_stall_cycles = 20000` non-draining cycles while
`ModernHeteroSystem.bsv:666` kills the sim at **5000** idle interconnect
cycles. **The report could never fire** — which is why T1 has been guesswork.

Now fixed (uncommitted, compile-pending):
- `oom_stall_cycles` 20000 -> 3000, below the watchdog.
- Added a one-shot **non-fatal** `PMU[..] STALLED` dump at 3500 cycles that
  fires whether or not `no_space` holds, so a wedged run distinguishes true
  OOM from rank-hoarding from downstream backpressure. One line per PMU.

**Next step is to read that output, not to theorise.** The report's own
closing hint is the leading hypothesis and matches our numbers: "if its
producer closes groups below N it will hoard every group instead of draining
one at a time (GH #2: rank 4 fed by a producer closing at st=3)" — here
rank=2 fed by a producer emitting st=0 on 5,082 of 5,122 tiles.

**Ruled out by experiment (still valid):**
- `storage_limit` (5 -> 64, and a global floor): identical 5,122 stall. It
  counts **concurrent streams at the PMU's rank**, not tiles, and
  `rank_count_r` never left 0 — the limit was never the gate.
- Fixing it in the emitted shape (append two `extent-1` dims): `st` and
  `t_st` are both `stop_of` over the *same* vectors, so this shifted `st` up
  by 2 everywhere and broke every strict `st1 == st2` check. Naive failed
  immediately.

Gate: naive and FA must stay at 40,663 / 156,111 (or improve).

### [T2] Is Scan interleaving actually faster? — unmeasured

**FA vs naive is not apples-to-apples — do not put the raw ratio on a slide
without these caveats.**

1. **FA does strictly more work.** Naive's tail: `exp -> mult_v ->
   tile_rowsum -> intra_tile_rowsum -> divide`. FA's: `rowmax -> Scan A
   (running max) -> Sub+Exp (rescale) -> Sub+Exp (exp_term) -> pv matmul ->
   rowsum -> Scan B (denom) -> Scan C (accum) -> TakeLast x2 -> divide`. Extra
   `RowWiseMax`, 2 extra `Sub`, 1 extra `Exp`, **3 fabric round-trip Scan
   loops** replacing straight-line accumulation, and 2 `TakeLast`. Part of the
   3.8x is buying numerical stability.
2. **Bluesim measures dataflow, not arithmetic.** `mkALU` is a stub
   (`compute_unary` returns `x`, `compute_binary` returns `x+y`, opcode
   ignored), so the extra ops cost cycles for their channels/latency/
   interconnect, but their arithmetic is free. A cycle ratio is not a FLOP
   ratio.
3. **It overstates FA twice over** while `num_contexts=1` makes the Scan
   serial -- an implementation state, not intrinsic to FlashAttention.
4. **The real FA win is memory, and is invisible here.** FA exists to avoid
   materialising the SxS score matrix -- asymptotic in sequence length. At
   decode with short KV it is close to pure overhead by construction.

So the defensible comparison is a **sweep over sequence length plus peak
on-chip/off-chip footprint**, where naive should degrade or spill badly and FA
should not -- not one point at one small config. Also pin
`HWSIM_PLACER_SEED` per [T10], or the sweep measures placement noise.

### [T3] Off-chip bandwidth 35% → 90%
Peak is **2 reads/cycle** (`OFFCHIP_READ_REFILL_PER_CYCLE=2`,
`OFFCHIP_READ_BURST_CREDITS=1`).

| | reads/cycle | utilization | stall rate |
|---|---|---|---|
| naive | 1.31 | 66% | 18.9% |
| FA | 0.69 | **35%** | 10.4% |
| full model (pre-deadlock) | 1.98 | **99%** | 43% |

FA's *low* stall rate at *low* utilization is **demand starvation**, not
contention — its PMUs idle ~22 cycles between outputs waiting on the serial
Scan. The full model reaching 99% proves the fabric isn't the ceiling.
⇒ [T2] is the dominant term for FA; II is a rounding error until it lands.

### [T4] II → 1 (deferred — measured as not the bottleneck)
`II = 1 + k/n` for `n` tiles per closed set; `k=3` originally, **`k=2` now**.
Delta histogram is bimodal (`1=192, 3=191`): the read path already achieves a
true II=1 *within* a set, and the entire loss is a fixed boundary bubble.
Remaining two cycles, per `test/PMUIssue17IITest.bsv`'s header:
- load issue welded to tile hand-out via `rg_next_to_dequeue`
- `mem_nk`'s single write port (also sets the write path's own `1 + 1/n` floor)
  — 9 write sites contend; a `Vector` of regs would give concurrent writes

Deferred because 2.5→2.0 bought 1.2% (naive) / 0.03% (FA), so II=1 is likely
low single digits. Revisit after [T2].

### [T5] Causal masking — GH#3 (best parallel track)

GH issue #3 "FlashAttention needs masking". Nothing in the cascade masks; none
of the 11 fixtures contain a mask, so causal/decoder attention is not
expressible. Issue scope: (1) constant-value init, (2) fix the `CausalMask`
lowering + dfsim numeric test, (3) masked fixture + Bluesim structural drain.

**Re-scoped after reading the code — step 1's backend is already done.**
The whole constant-init path exists and is tested:

```
step_py Scan(init_fn=..)  ->  Select.init.value: Scalar
  -> codegen_config.rs:420 scalar_to_bf16_bits()
  -> packed_codegen.rs:194 init_data: 16'hXXXX
  -> Select.bsv:426 scalar_to_tile(init_data)   // step-0 broadcast
```

`scan_init_min_sentinel_lowers_and_compiles_to_real_bluespec`
(`prepack_df_sim_graph_examples.rs:1273`) asserts `init_data: 16'hf14a` = bf16
of **-1e30**, and **passes**. `init_data` is a 16-bit `Scalar`, not the old
256-bit `Tile`. So the hardware already accepts an arbitrary constant seed and
**no BSV change / fabric rebuild is needed**.

The only gap is the Python front end: `step_tl/src/step_py/functions/init_fn.py`
has just `Zero`, `Empty`, `DynEmpty` -- all zero-filled, no constant-value
class. That is also why the decode layer's Scan A running max seeds at `0`
rather than a min sentinel, which is wrong for any tile whose scores are all
negative. One small Python change fixes both.

**The `CausalMask` lowering is genuinely broken** (`hwsim/src/hwsim/proto/lib.rs:615`).
It blends `out = -inf*(1-p) + s*p` with `p = (j<i)`. Verified by hand:

| p | meaning | `-inf*(1-p)` | `s*p` | out |
|---|---|---|---|---|
| 0 | mask it | `-inf*1 = -inf` | 0 | `-inf` OK |
| 1 | **keep** it | `-inf*0 = NaN` | `s` | **NaN** WRONG |

It poisons exactly the elements it should preserve. Fix: use the same -1e30
sentinel (which also survives `exp`) instead of `-inf`, or a true select rather
than arithmetic blending. The final op also carries the author's own
`// .. assume number 0 is the output?` -- output indexing wants a second look.
Nothing exercises this path: no Rust test, no Python use, no fixture.

**Not visible in Bluesim by construction:** `mkALU` is a stub
(`compute_unary` returns its input, `compute_binary` returns `x+y`), so `max`,
`exp` and division do not exist in hardware. A masked numeric test has to land
in dfsim/rustsim.

**Masking is on the LOGICAL tile, not the hardware tile.** The issue comment:
"This needs a node with a 2D counter so we can causal-mask logical tiles."
A logical tile spans several hardware tiles, so the predicate `j < i` needs
*logical* row/col indices, not within-hardware-tile ones. `Counter`
(`nodes.rs:3882`) is **1D** -- one `max`, one output -- and nothing in the tree
emits 2D indices. **This node is the main new piece of work.**

**Two masking primitives exist -- and the fork resolves itself: use `MaskRow`.**

`CausalMask`'s lowering lives in `hwsim/src/hwsim/proto/lib.rs`, but
`hwsim/src/hwsim/proto/mod.rs` is **empty**, so that file is *never compiled*.
That is why it can match `ElemElemFn::CausalMask` when no such proto variant
exists (absent from both `.proto` copies and from the generated
`step_perf_ir.rs`). The NaN bug is real but sits in dead code. Correcting the
issue's framing: this is not "an IR path that exists but is unused" -- it is
outside the build.

`MaskRow` is plumbed end to end, structurally:

| layer | CausalMask | MaskRow |
|---|---|---|
| Python front end | absent | `map_fn.MaskRow` (`map_fn.py:595`) |
| Python -> proto | absent | `sim/__init__.py:124` |
| `.proto` message | **absent** | `MaskRow{row, col}` (`func.proto:40`) |
| generated Rust | **absent** | present |
| parser | absent | `simple_step_perf_parser.rs:577` |
| `Operation` enum | absent | `function.rs:96` |
| downtiler | absent | `downtiler.rs:1718` |
| BSV opcode emitted | absent | `MASK_ROW_BF16` (`codegen_config.rs:891`) |
| lowering written | in a **dead file** | absent |
| dfsim evaluator | absent | **absent** (only an `op_name` label, `prepack_df_sim.rs:466`) |
| BSV implementation | absent | **absent** (enum value only, `Configs.bsv:608`) |

**`MaskRow` is the 1D version of exactly what causal masking needs.** Its
signature is `int -> Tile`: a scalar index in, a `(rows, 1)` mask column out
(`map_fn.py:608-616`). And the serializer already hints at the generalisation:

```python
map_fn_pb.row = op_fn.tile.shape[0]
map_fn_pb.col = 1  # op_fn.tile.shape[1]      <- 2D stubbed out
```

So the 2D counter the issue asks for is the operand side of a 2D `MaskRow`:
`(i, j) -> (rows, cols)` in **logical**-tile coordinates.

**Real cost note -- the proto is a third-level nested submodule.**
`step_perf_ir` is a submodule of *both* hwsim and step_tl, pinned at
**different commits**: hwsim `e03e8778`, step_tl `7a750e2` (step_tl is ahead,
adding `BroadcastRows`/`Pow`/`Tanh` at fields 27-29). Any proto change means an
upstream commit plus two pointer bumps, and the two copies are already out of
sync. Budget for that before starting step 1.

**Why this is the right parallel track:** steps 1-4 need no fabric rebuild and
are disjoint from the BSV/deadlock work in [T1]. Only step 5 needs Bluesim.

### [T6] Cache subsystem
~4,000 lines, no L2, not wired into the fabric, no tests. `Tag_KVWrite` is
known-buggy (CompileLayer step 3 replaces it with printers; our lowering emits
zero, so the step is a no-op for us). Independent of everything above — good
parallel track for a second person.

### [T7] Numerics are unvalidated at fabric level
`mkALU` is a stub (`MUL_BF16` adds), `AR_Linear` synthesizes payloads, and
CompileLayer step 2 blanks every `file_path_id`. A green Bluesim run means
"drains with consistent tokens", never "computes the right answer". Arithmetic
is covered only by hwsim's S=1/S=2/S=8 numeric oracles.

### [T8] Simulation speed — logging fixed 2026-08-24 (uncommitted, compile-pending)

`DebugFlags.bsv` `define`s every flag (even as `0`), and the use sites tested
**definedness** via `` `ifdef ``, so flags declared off were printing anyway.
Two idiom variants, 61 sites total, all now converted to the value-test form
already used by `VCInterconnect.bsv` and `` `PMU_L1 `` — which honours 0/1:

```
`define X_DISPLAY(args) if (`X != 0) $display args
```

- 7 single-line sites, 54 multi-line sites. Of the 54: 34 flag=0 (the win),
  9 flag=1 (unchanged), 11 previously **absent** from `DebugFlags.bsv` and so
  off — declared as `0` to preserve that.
- Two files had `import DebugFlags::*` but not the textual `` `include ``
  (`Partition.bsv`, `Reshape.bsv`); the value test needs the include, added.
- Static check: 75 flags defined, 0 value tests referencing an undefined
  flag, 0 `_DISPLAY` macros used-but-undefined.

Measured on the real FA run (`B_fa_run.log`, 1,968,917 lines / 323 MB):

| lines | % | flag | fate |
|---|---|---|---|
| `RMU_TRACE` 372,503 | 18.9 | `DEBUG_RECONFIGURABLEMETAUNIT`=0 | now off |
| `Counter .. Cur_idx` 440,705 | 22.4 | `DEBUG_HWSIMCOUNTER`=0 | now off |
| `CU<->VC Interconnect` 670,934 | 34.1 | `DEBUG_INTERCONNECT`=1 | **kept** |
| PMU `ISSUE`/`DATA_OUT`/`STORE_DBG`/... ~19 | | `PMU_L1`/`L2`=1 | **kept** |

**~41% fewer lines, no debuggability loss:** both silenced flags were already
declared `0`, and `grep` over all `*.py`/`*.sh` finds **no consumer** for
`RMU_TRACE`, `Cur_idx`, or `SELECT_TRACE`. Everything the analysis scripts
parse (`CU -> VC Interconnect`, `VC Interconnect -> CU`, `DONE_DBG`) is on a
flag set to 1 and untouched. **PMU logging deliberately left fully on** --
it is what every stop-token diagnosis reads.

Correction to the earlier note here: it claimed `Counter`/`Cur_idx` (22%) had
to stay on for pacing. It has no consumer, and its flag was already 0.

### [T9] Unrun gates
- [ ] `elasticy/fa_runs/sweep.sh` — expect 9/9 (standalone FA vs the shared lowering changes)
- [ ] `mkScanLoopUtilizationS4Test` / `S8Test` — thresholds 90–100%
- [ ] 6 parallel test files don't compile — stale `tuple4` where `Tag_Data` is now `Tuple3`
      (`PMUParallelB2LTest`, `...B2LMultiBlock`, `...Repeat`, `...RepeatPromote`,
      `...MultiBlock`, `...RepeatPromoteRank4`)
- [ ] Stale docstring: `run_dynamic_layer` claims `tile_seq_len` must be ≤16 for
      the online-softmax path or it dies with "different stop tokens". That was a
      pre-fix hypothesis; we now run at the default 32.
### [T10] Placement is non-deterministic — invalidates cycle comparisons

`hwsim/src/hwsim/passes/placer.rs:1237 placer_rng()` falls back to
`rand::thread_rng()` unless **`HWSIM_PLACER_SEED`** is set, and
`example/out/<stem>/hwsim/graph/PackedConfigs.bsv` is **untracked** -- so there
is no record of which placement any past cycle count came from.

This already produced one false result. A naive run measured **34,896** vs a
40,183 reference and looked like a 13% win from the PMU changes. It was a
different placement:

| run | parallel PMUs | emitting set includes | off-chip rd |
|---|---|---|---|
| base 40,663 | (0,2) (0,7) (3,7) | [2,7] [3,7] | 52,416 |
| +II 40,183 | (0,2) (0,7) (3,7) | [2,7] [3,7] | 50,117 |
| "win" 34,896 | (0,2) **(1,6) (1,8) (2,8)** | **[3,3] [3,8]** | 42,838 |

Work migrated off the parallel PMUs (14,380 -> 908 emissions), off-chip reads
fell 18%, cycles fell 13%. Total work was identical in all three (68,983
`DATA_OUT`, 186/186 end tokens, identical `t_st` histogram 222/578/2).

base vs +II is the one controlled pair (identical parallel-PMU set *and*
emitting set), which pins **II at -480 cycles = 1.2%** and -4.4% off-chip
reads. II is a rounding error, as previously measured.

**Rules going forward:**
1. Pin `HWSIM_PLACER_SEED` for any run whose number will be compared, and
   record the seed next to the number.
2. Before attributing a delta to a hardware change, confirm both runs share a
   placement (compare configured parallel-PMU coords and the emitting-PMU set).
3. Worth doing properly at some point: track `PackedConfigs.bsv` per
   measurement, or emit the seed into the file header.

Separately: placement quality is itself a lever. An unseeded reroll found 13%
and -18% off-chip traffic for free, which suggests the annealer is leaving
real performance on the table -- a candidate optimisation target once
correctness work is done.


## How to run it

```bash
cd elasticy-integrated

# 1. graph -> proto -> place & route -> PackedConfigs.bsv
#    Needs python 3.11 with networkx AND torch:
~/opt/anaconda3/envs/step_tl/bin/python scripts/build_and_simulate.py <program> \
    --out-dir $PWD/example/out/<program> --seed 42        # --out-dir MUST be absolute
#    (build_and_simulate.py:79 chdirs. Bare python3 is 3.14/no networkx;
#     /usr/bin/python3 is 3.9, too old for `int | DynDim`.)
cd hwsim && cargo run --bin pnr -- --pb <abs>.pb --out-dir <abs>/hwsim && cd ..
#    (run pnr from inside hwsim/ or codegen fails on examples/templates/ paths)

# 2+3. CompileLayer steps 2 and 3, scripted
python3 scripts/compile_layer_step23.py example/out/<program>/hwsim/graph/PackedConfigs.bsv

# 4. encode config, then run
cd elasticy
LC_ALL=C LANG=C make lightning \
    TOPFILE=../example/out/<program>/hwsim/graph/PackedConfigs.bsv \
    TOPMODULE=mkPackedConfigsSmoke
LC_ALL=C LANG=C make b_sim \
    TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest
```

**Trap:** step 4 in `CompileLayer.txt` says `make b_sim`, which only *runs* a
prebuilt binary (`res/Include_Makefile.mk:240`). After **any** BSV edit you must
use `make lightning TOPFILE=src/System/ModernHeteroSystem.bsv` instead, or you
silently run stale hardware. With a `Bits`-derived config struct that shows up as
a bogus `DEADLOCK` around cycle 6k. Verify by checking that
`build/bluesim/src_System_ModernHeteroSystem_mkModernHeteroSystemTest/Configs.bo`
is newer than the `.bsv` you edited.

## Analysis recipes

**Effective II per PMU** (gap between consecutive `DATA_OUT`; timestamps are 10× cycle):
```bash
awk 'match($0,/^\[[0-9]+\] PMU\[[0-9]+,[0-9]+\] DATA_OUT/){
  t=$0;sub(/^\[/,"",t);sub(/\].*/,"",t);cyc=t/10
  p=$0;sub(/^\[[0-9]+\] /,"",p);sub(/ DATA_OUT.*/,"",p);cnt[p]++
  if(p in prev){d=cyc-prev[p];if(d>=1){sum[p]+=d;n[p]++;if(d<=1)ones[p]++}} prev[p]=cyc}
END{for(p in cnt)printf "%d\t%s\t%.2f\t%.0f%%\n",cnt[p],p,sum[p]/n[p],ones[p]*100/n[p]}' run.log \
| sort -rn | head
```

**Ports that got data but never an EndToken** (finds the one stalled port):
```bash
awk '/VC Interconnect -> CU/{
  if(!match($0,/id: +[0-9]+, compute_type: ComputeType_[A-Z]+/))next
  k=substr($0,RSTART,RLENGTH);gsub(/id: +/,"",k);gsub(/, compute_type: ComputeType_/,"/",k)
  pid="?";if(match($0,/pid: [0-9]+/)){pid=substr($0,RSTART,RLENGTH);gsub(/pid: /,"",pid)}
  kk=k"#"pid
  if(index($0,"Tag_EndToken"))e[kk]++;else if(index($0,"Tag_Tile"))d[kk]++}
END{for(k in d)if(!(k in e))printf "  %-14s data=%d\n",k,d[k]}' run.log
```

**Per-hop token structure** — resolve stream ids via
`example/out/<program>/hwsim/graph/bluesim_channel_map.json` (`dst_sid`,
`dst_ct`, `dst_pid`, `src_gid`), then read `config_<gid>` in `PackedConfigs.bsv`.
Stream ids are **per-run**; never compare them across configs without checking
both map to the same group first.

## Method notes (things that cost time)

- **Bluesim is the wrong instrument for stream-rate and token bugs.** All five
  cascade defects were ultimately settled at IR level. The dfsim tests run in
  **0.01s**; Bluesim runs take 40+ min with no numeric checking.
- **Reproduce the rule in standalone Rust before theorizing.** Copying
  `logical_tile_stop` into a 20-line program settled in one shot what three
  rounds of inference did not — and matched both measurements exactly.
- **A test that can't fail is worse than none.** The first version of the
  defect-5 regression test passed with the bug reintroduced, because no
  committed fixture contained the shape. Always verify a new test fails.
- **Prefer Rust-only changes.** They need no fabric rebuild (~1.5h). One FA
  iteration went from ~2h to ~50min by exploiting this.
- **Unit tests that store one matrix can't catch streaming bugs.** The 32-head
  tests pass 1024/1024 on a single matrix; the documented failure mode is "a
  single matrix works, streaming a second wedges".
