> **SUPERSEDED (2026-08-30) — read `START_HERE.md` first.** Kept for history; statements below may be false. This document predates chunked flash decoding draining on the fabric and the C=1 numeric validation.

# Flash-Decoding Bluesim Bring-Up — Debug Status

Date: Aug 28, 2026 (updated same day, afternoon session — see "Session 2"
near the bottom). Covers the C=2 chunked FlashAttention decode config
(`ELASTICY_FLASH_DECODE_CHUNKS=2`, `dynamic_combined_elasticy_fa`, ragged lengths).

## TL;DR

Two real bugs found and fixed this session. The run now gets much further:
dynamic per-chunk trip counts load correctly, scan loops open and close
properly, ~98 loop-close events execute across both interleaved contexts, and
no protocol errors fire. The run still deadlocks, but the failure moved from
"loop never terminates" (cycle 19637) to a **downstream backpressure jam at
~cycle 6,600** while request 3 of 32 is mid-loop. The remaining bug is almost
certainly in the drainage path of the per-chunk finals / merge epilogue, not
in the scan loop mechanics.

## Fix 1: stop-token mismatch in the merge epilogue (protocol bug)

**Symptom (previous session):** C=2 Bluesim died at cycle 14778 with
`ERROR: BinaryMap received inputs with different stop tokens` (st=3 vs st=2)
in the SUB_BF16 that computes the merge weight `w_c = exp(m_c - m_glob)`.

**Root cause:** BSV's `BinaryMap` enforces strict `st1 == st2` unless
configured otherwise. The merge epilogue's four zips legitimately mix streams
with different stop-token structures: a `TakeLast`-derived finals stream
(carries per-chunk physical rollover) against an Accum-then-Repeat global
(re-derives its own tokens). The existing downtiler heuristic
(`resolve_binarymap_st_provenance`) couldn't disambiguate because *both*
inputs descend from `TakeLast`, and its TakeLast rule is deliberately
matmul-only.

**Fix (mirrors the verified `flash_decoding_numeric_test.rs` choices):** an
explicit `st_from_input` knob threaded end-to-end:

- `ops.proto` (both `hwsim/` and `step_tl/` copies): `optional uint32
  st_from_input = 11;` on `message BinaryMap`.
- `step_tl/src/step_py/ops.py`: `BinaryMap(st_from_input=...)` parameter.
- Both serializers (`step_tl/src/sim/hwsim_ser.py`, `step_tl/src/sim/__init__.py`)
  emit it when set.
- `hwsim/src/simple_step_perf_parser.rs`: copies the proto field onto
  `nodes::Map.st_from_input` (explicit frontend choice wins over the
  heuristic pass, which skips Maps that already have it set).
- `flashattn.py` merge epilogue: `st_from_input=0` (trust the finals side) on
  all four merge zips — the `w_c` Sub, the two weighted Muls (`w*l`, `w*O`),
  and the final `O_glob / l_glob` Div.

Verified in the generated `PackedConfigs.bsv`: those four BinaryMaps now emit
`skip_stop_token_check: True, tokens_from_input_1: False`. The old fatal is
gone. All hwsim regressions pass (`st_from_input` codegen test, 3
flash-decoding numeric tests, chunk-lowering tests).

## Fix 2: stale reader hex files in `elasticy/` (environment bug)

**Symptom:** after Fix 1, the run deadlocked at cycle 19637 with the Select
trace showing `mx=0` on all 2,694 loop steps and `is_last=1` never firing —
the scan loops never received a trip count, iterated forever (i≈449), and
jammed the fabric.

**Root cause:** Bluesim readers open `{file_path_id}.hex` **relative to the
`elasticy/` directory** (see `PathForId.bsv`), but the compile stage writes
fresh hexes to `example/out/dynamic_combined_elasticy_fa/step/`. **No flow
stage copies them** — previous bring-ups did this manually. The flash-decode
graph renumbers file ids (new chunk-counter stream = id 99), so the run read
a stale Aug-26 `99.hex` in an old format and got zeros. Two readers (9, 70)
had no file at all.

**Fix:** copied all 11 reader hexes for the current graph
(`0 9 12 15 70 73 90 91 92 99 180`) from `step/` into `elasticy/`. The fresh
`99.hex` carries the real per-request chunk trip counts (3, 4, 7, 1, …).

**Flow-hardening note:** `run_flow.py`'s compile stage also **continues on
failure** — an earlier sandboxed run had the Python graph-gen segfault (torch
import under sandbox), and the flow silently fell through to the stale `.pb`.
Worth making stage failures fatal, and adding a step→elasticy hex sync to the
`-e` stage.

## Current failure: backpressure jam at ~cycle 6,600

Latest run (`/tmp/fd_c2_hexfix.log`, log at
`example/out/dynamic_combined_elasticy_fa/hwsim/elasticy_bluesim.log`):

- `DEADLOCK DETECTED at cycle 11600` (5,000 idle cycles ⇒ last real activity
  ~cycle 6,600).
- Trip counts now correct: `mx` values observed are 3, 4, 7 — exactly the
  first entries of `99.hex`. No `ERROR` lines anywhere.
- 98 `is_last=1` loop-closes executed across both Select contexts — whole
  chunk invocations completed and their per-chunk finals were emitted.
- Failure signature: Select ctx=1 sits at step i=4 of an mx=7 invocation and
  refires **thousands of times without a `send.ack()`** — its output FIFO is
  full and nothing downstream is draining. Last commits: ctx=0 at
  next_idx=5, ctx=1 at next_idx=4 (t≈65,000, i.e. ~cycle 6,500).

Interpretation: the scan loop machinery (multi-context Select, folds,
chunked trip counts) is now working. Something downstream of the loops stops
consuming, and the stall propagates back through the loop ring to the
Select. Prime suspects, in order:

1. **The merge phase (group 12) never activates or can't fire.** It sits in
   its own phase; if the phase scheduler needs the attention phase to fully
   drain before configuring phase 12, the tiny finals streams (TakeLast
   keep_last=2 outputs) have nowhere to go, the barrier PMU fills, and
   backpressure reaches the loop. Check: `write_config` / `Next config`
   events for the merge-group units, and whether any merge-group CU ever
   fires.
2. **Barrier capacity between attention and merge phases.** The finals
   streams cross a phase boundary; if the boundary PMU's held volume exceeds
   capacity mid-run, same symptom. (Same class as HANDOFF roadmap item 5's
   splice-point concerns.)
3. **TakeLast with `keep_last=2` semantics in BSV.** The
   `ReconfigurableMetaUnit` TakeLast was only ever exercised with
   keep_last=1 in Bluesim; if it holds instead of forwarding the two
   per-chunk finals, its input backs up identically.
4. (Less likely) the three-consumer `m_next_bc` broadcast — its third tap
   (the new `m_final` TakeLast) not being consumed would also wedge the
   broadcast, and everything behind it.

Note the C=4 deadlock from two nights ago (cycle 15887, Select counters
barely advancing) was almost certainly the *hex* bug, not this one — worth
re-running C=4 only after the C=2 jam is fixed.

## How to reproduce

```bash
# full flow (compile + PnR + bluesim), ~16 min; needs to run OUTSIDE the agent sandbox
ELASTICY_FLASH_DECODE_CHUNKS=2 \
  ~/opt/anaconda3/envs/step_tl/bin/python3.11 scripts/run_flow.py dynamic_combined_elasticy_fa -cpe

# IMPORTANT after any recompile: refresh the bluesim reader hexes
for id in 0 9 12 15 70 73 90 91 92 99 180; do
  cp example/out/dynamic_combined_elasticy_fa/step/$id.hex elasticy/$id.hex
done
# (the id list = file_path_ids in step/dfsim_reader_hex_plan.json; it changes
# whenever the graph changes)

# bluesim only (if PackedConfigs.bsv is already current), ~2 min
ELASTICY_FLASH_DECODE_CHUNKS=2 \
  ~/opt/anaconda3/envs/step_tl/bin/python3.11 scripts/run_flow.py dynamic_combined_elasticy_fa -e
```

## Files touched this session

- `hwsim/step_perf_ir/proto/ops.proto`, `step_tl/step_perf_ir/proto/ops.proto`
  — `BinaryMap.st_from_input` field (+ regenerated `step_tl/src/proto/ops_pb2.py`).
- `step_tl/src/step_py/ops.py` — `BinaryMap` gains `st_from_input`.
- `step_tl/src/sim/hwsim_ser.py`, `step_tl/src/sim/__init__.py` — serialize it.
- `hwsim/src/simple_step_perf_parser.rs` — parse it onto `nodes::Map`.
- `step_tl/end_to_end/attention/flashattn.py` — `st_from_input=0` on the four
  merge-epilogue zips.
- `elasticy/{0,9,12,15,70,73,90,91,92,99,180}.hex` — refreshed from `step/`.

## Session 2: log analysis done, minimal repro fixture built (one small fix left)

### Log analysis verdict (the "which suspect" split — COMPLETE)

Mapped the merge datapath via `hwsim/graph/bluesim_channel_map.json` +
`PackedConfigs.bsv`, then grepped the deadlock log:

- All merge-unit configs were **written** at startup (`write_config` events
  present for CU 27/28/29, PMU 37/38/39).
- Activation (`Next config` events) is the problem: CU 27 (the `w_c` Sub,
  placed (2,4)), CU 28, CU 29, PMU 37 (m_glob Accum + RepeatStatic, (4,3)),
  PMU 38 (ow Mul, (8,3)) each activated 1–2×. **PMU 39 ((7,6)) and PMU 76
  activated ZERO times.** PMU 39 receives the weighted-l stream (op 174 via
  PMU 75) and the final Div output (op 178 via PMU 76) and stages the merge
  result for the o_proj phase.
- So the merge chain is **half-active**: active members consume finals and
  emit into ports of never-activated members; credits stall; the stall
  reflects back through boundary PMUs 73/74/75 (which did activate) →
  TakeLast → fold → Select. Consistent with the observed signature (Select
  refiring step 5-of-7 with no ack).
- Tile (7,6) hosts sids 20 (slot 0), 64 (slot 1), 78 (slot 2), 39 (slot 3):
  PMU 39 only activates after that tile's three earlier residents finish
  their streams — which never happens because the fabric is jammed. Likely a
  **circular wait between per-tile slot advancement and stream drainage**,
  introduced by putting the merge in its own late phase.
- Checked and (probably) cleared: BSV `TakeLastConfig` has NO `keep_last`
  field (`Configs.bsv:314` — only input/output/rank), but selection is
  `t_st`-rank-based and each chunk's loop-close stamps that level, so all C
  finals should pass a plain TakeLast. dfsim drained with correct shapes,
  supporting this. Not yet proven on Bluesim — the fixture below covers it.

### Minimal repro fixture (NEW, one small fix remaining)

Decision: unit-test at the fixture level (the `fa_runs/README.md` workflow —
the fabric binary is fixture-independent and already built; each fixture
replay is ~50 s vs the layer's 16-min builds).

Done:
- `step_tl/tests/test_flash_decode_chunked_cascade.py` — generates
  `hwsim/examples/flash_decode_chunked_cascade_c2.pb`: the same minimal
  3-Scan cascade as `test_flash_attention_full_cascade.py`, plus
  `chunk_factor=2` on all Scans, `TakeLast(keep_last=2)` finals taps, and
  the full merge epilogue (`Accum Max → RepeatStatic → Sub → Exp → two Muls
  → two Accum Adds → Div`, all `st_from_input=0`) in `group_id=1` so PnR
  gives it its own phase — the exact structure that deadlocks the layer.
  **Generates cleanly** (run with
  `PYTHONPATH=src:src/proto ~/opt/anaconda3/envs/step_tl/bin/python3.11
  tests/test_flash_decode_chunked_cascade.py` from `step_tl/`).
- hwsim test `flash_decode_chunked_cascade_compiles_to_bsv` (in
  `simple_step_perf_parser.rs`, next to the other cascade fixtures'
  tests) — loads the pb, downtiles, asserts 3 Selects × num_contexts=2,
  prints the AddressReader file ids (needed to stage the ctr hex), packs,
  places, emits `hwsim/examples/flash_decode_chunked_cascade_c2/PackedConfigs.bsv`.

**Current blocker (one line):** the test panics in the downtiler —
`Cannot tile a matmul without transposing things` (downtiler.rs:1816). The
fixture's `pv` matmul must use `Matmul(weight_transposed=True)`; the plain
form can't be tiled once chunk lowering touches the graph (same constraint
`gen_flash_attention_bigtile_cascade.py` documents). Flip it in
`test_flash_decode_chunked_cascade.py`, regenerate the pb, rerun the test.

### Remaining steps (in order)

1. Flip `weight_transposed=True` in the fixture generator, regenerate the
   pb, and rerun
   `cargo test --lib flash_decode_chunked_cascade -- --nocapture`
   (from `hwsim/`). Note the printed AddressReader file ids.
2. Stage the fixture for Bluesim:
   - `mkdir -p elasticy/test/flash_decode_merge_c2 && cp
     hwsim/examples/flash_decode_chunked_cascade_c2/PackedConfigs.bsv
     elasticy/test/flash_decode_merge_c2/`
   - Write the ctr reader's hex into `elasticy/{ctr_id}.hex`: raw integer
     lines (`00000003` for per-chunk trip count 3 — Select truncates the
     tile's low bits, so it must be a raw int, NOT f32 bits). The s/v
     readers can be left missing (AddressReaders default to zero payloads;
     numerics don't matter here).
3. Replay: from `elasticy/`,
   `make TOPFILE=test/flash_decode_merge_c2/PackedConfigs.bsv
   TOPMODULE=mkPackedConfigsSmoke b_all` then
   `./build/bin/mkModernHeteroSystemTest_b_sim`. Drained = suspects were
   layer-specific (capacity); deadlock = phase-activation bug reproduced at
   50-second iteration cost.
4. If reproduced: instrument slot advancement on the tile hosting the
   never-activated merge PMU (what stream is its slot-0/1/2 resident
   waiting on?). The fix likely lives in the phase scheduler / packer —
   either co-schedule the whole merge group's tile slots, or make the
   boundary between attention and merge hold the full finals volume.
5. After the fixture drains: re-run the full C=2 layer
   (commands in "How to reproduce" above — do NOT forget the step→elasticy
   hex copy), then C=4, then compare against `BASELINE_STATS.md`.

## Session 3: root cause found — `TakeLast.keep_last` never reaches hardware

### Verdict

The deadlock is **not** a merge-phase activation bug, **not** a phase-boundary
capacity bug, and **not** a buffering/reconvergence bug. It is a **stream
cardinality mismatch** created in the frontend:

`step_tl/src/step_py/ops.py:3966` — `TakeLast.__init__` widens its declared
output stream to `shape[:-1] + (keep_last,)`, and **that is the only thing
`keep_last` does**. It appears in neither copy of `ops.proto`, neither
serializer (`sim/hwsim_ser.py`, `sim/__init__.py`), nor anywhere in `hwsim/`.
The hardware operator receives only `rank`, and selects tiles by
`t_st >= rank` (`codegen_config.rs:71-74`, `TakeLast.bsv`).

So with `chunk_factor=C`:
- the frontend **declares** `[..., C]` finals per invocation, which is what
  sizes the downstream `AW_Linear.tensor_shape` (`(B, C, 1, 1)` — correct);
- the hardware **emits** one tile per `t_st >= rank` boundary, with no notion
  of keeping C;
- `RepeatStatic`'s `count=C` *does* reach hardware, so the reducing path
  (`Accum(rank=1) → RepeatStatic(C)`) re-expands ×C while the reconvergent
  fast path carries the under-emitted stream. The merge zip's two inputs have
  different lengths, so it emits short and **never forwards an end token** —
  and its `AW_Linear` waits forever.

The never-activated merge units from Session 2 were units sitting behind a
stream whose end token never arrives. Symptom, not cause.

This retires Session 2's assumption, which was flagged there as unproven:
> "selection is `t_st`-rank-based and each chunk's loop-close stamps that
> level, so all C finals should pass a plain TakeLast."

It does not. Measured on the fixture (C=2, B=2, tc=6), the tap's input carries
12 tiles distributed `t_st=0 ×8, t_st=1 ×3, t_st=2 ×1`. The parser hardcodes
`rank=2` (`simple_step_perf_parser.rs:2537`), which selects **1** tile where
the merge needs `B*C = 4`. **`t_st >= 1` selects exactly 4.**

The hardcoded `rank=2` carries its own LIMITATION comment predicting this:
> "this assumes exactly one logical level beneath the scanned axis ... needs a
> real derivation from the input stream's logical rank rather than this
> constant."

### The controls (all Bluesim, ~90 s per iteration)

Isolation of the trigger condition, before the root cause was known:

| variant | result |
|---|---|
| full cascade + merge (own phase), B=1 | drains 2132 |
| full cascade + merge (own phase), B=2 / B=4 | DEADLOCK 6218 / 6362 |
| full cascade + merge **in attention group** (no phase boundary), B=4 | DEADLOCK 6392 |
| 3 rings + matmul + finals taps, **no merge**, B=2 | drains 2006 |
| `Accum(rank=1)`→`RepeatStatic(C)`, **no zip**, B=2 | drains 2098 |
| minimal reconvergent zip, B=1 / B=2 / B=4 | drains 2076 / DEADLOCK 6101 / 6204 |
| minimal reconvergent zip, C=1, B=2 / B=4 | drains 2194 / 2487 |

Necessary and sufficient: `num_contexts > 1` AND `invocations > 1` AND a zip
rejoining the reduce-and-re-expand path. That is why no existing fixture caught
it: `multictx_s4` is 4 contexts × 1 invocation, `multiinv` is 1 context × 2
invocations. Nothing exercised both.

Refuted along the way (do not re-litigate):
- Suspects 1 and 2 from "Current failure" above — the merge in the *attention
  group*, with no phase boundary at all, deadlocks identically.
- The [T1] reconvergence class. `Bufferize(rank=1) + Streamify + Flatten` on
  the fast path (the `qkv_gen.rms_norm` idiom) does NOT fix it — still
  deadlocks at 6034 — and rank=1 is the nominally correct depth here.

### Fix under test

`HWSIM_TAKELAST_RANK` (new env knob at `simple_step_perf_parser.rs:2537`)
overrides the constant while the real derivation is pinned down.

dfsim, `rank=1` gives exactly `B*C` finals at every B, with an end token:

| rank | B | expect `B*C` | TakeLast out | zip out | zip End |
|---|---|---|---|---|---|
| 2 | 1 | 2 | 0 | 0 | y |
| 2 | 2 | 4 | 1 | 1 | **NO** |
| 2 | 4 | 8 | 1 | 1 | **NO** |
| 1 | 1 | 2 | 2 | 2 | y |
| 1 | 2 | 4 | 4 | 4 | y |
| 1 | 4 | 8 | 8 | 8 | y |

Bluesim with `HWSIM_TAKELAST_RANK=1`, every previously-deadlocking case drains:

| variant | rank=2 | rank=1 |
|---|---|---|
| minimal reconvergent zip, B=2 / B=4 | DEADLOCK 6101 / 6204 | **drains 2067 / 2222** |
| full cascade + full merge, B=2 / B=4 | DEADLOCK 6218 / 6362 | **drains 2131 / 2279** |
| C=1 control, B=4 | drains | drains 2647 |

Regressions: none. `cargo test --lib -- scan cascade flash df_sim
--test-threads=1` gives **identical** results at both ranks (50 passed, same 2
pre-existing `downtiled_matmul_t_*` failures). All 24 `take_last` tests pass at
both ranks — they build nodes with explicit ranks, so they never exercise the
parser constant, which is why this went uncaught.

NOTE on running those tests: `--test-threads=1` is required. `run_example`
sets `HWSIM_DF_GRAPH_JSON` / `HWSIM_DF_TRACE_FILE` with `std::env::set_var`,
which is process-global, so parallel dfsim tests race and report spurious,
*shifting* failure sets. A comparison run in parallel is worthless here.

### Open questions

1. Is `rank=1` correct in general, or only for Scan taps? The constant-2
   rationale (an `AR_Linear` stamps `t_st=1` on every physical tile, so level 1
   closes constantly) applies to a `TakeLast` fed *directly* by a reader; every
   real tap is fed by a Scan/Broadcast whose tiles are mostly `t_st=0`. The
   derivation the LIMITATION comment asks for is still the principled fix —
   a global flip merely happens to pass everything currently covered.
2. Does the unchunked (C=1) **layer** still drain and match `BASELINE_STATS.md`
   under `rank=1`? Must be verified before any global flip lands.
3. `keep_last` should either be plumbed for real (proto → ops.py →
   serializers → hwsim → a new `TakeLastConfig` field, needs BSV + the ~40 min
   fabric rebuild) or removed from `ops.py` as a shape-only fiction that
   silently desynchronises declared vs actual streams.

### Tooling added this session

- `step_tl/tests/test_flash_decode_chunked_cascade.py` — now parameterised:
  `argv[1]`=batch (outer invocation axis), `argv[2]`=tc_total, and env knobs
  `FD_CHUNKS`, `FD_MERGE_GROUP` (0 = merge in the attention group, no phase
  boundary), `FD_SCANS` (1 = single ring, 2 = ring + reconvergence, 4 = two
  rings, 5 = full cascade no merge, 6 = reduce+re-expand no zip, 7 = minimal
  reconvergent zip, 8 = 7 with each side of the zip teed to its own writer),
  `FD_BUFFER_FASTPATH` / `FD_BUFFER_RANK`. The `weight_transposed=True` fix
  from the Session 2 blocker is in (matches `flashattn.py:835`).
- `hwsim` test `flash_decode_fixture_df_sim_channel_counts` — runs the fixture
  graph through prepack dfsim in **0.04 s** and dumps the lowered topology.
  With `graph.json` + `trace.jsonl` this gives exact per-operator tile counts
  and `(st, t_st)` histograms. This is the oracle that found the bug; Bluesim
  can only show a hang.
- The `ctr` folds to `Tag_AR_Const value: 0x3, count: 2`, so the ctr-hex
  staging in Session 2's step 2 is unnecessary.

## Session 4: the layer's C=2 failure was a STALE READER HEX (again)

### The finding

The C=2 layer Bluesim run read **half the correct per-chunk trip counts**:

```
elasticy/99.hex  (what the fabric read):  [3, 4, 7, 1, 1, 3, 11, 4, 2, 2]
step/99.hex      (what compile emitted):  [6, 7, 14, 2, 2, 6, 21, 7, 4, 4]
compile log:     [flash-decode] C=2 per-chunk trip counts
                                          [6, 7, 14, 2, 2, 6, 21, 7, 4, 4]
```

Confirmed in the run itself: the Selects only ever reported `mx=3` and `mx=4`,
never the 6/7/14/21 the graph was built for. Every scan loop therefore closed
at half its KV tiles, so every downstream consumer's tile count was wrong, no
stream ever terminated, nothing reported done, all resources stayed busy, and
**20 late-phase configs never activated** (CU 27-31/34, IO 10/13, MMU 5, PMU
37/39-44/74-77). The "PMU 39 and PMU 76 never activate" signature from Session
2 is a downstream symptom of this, not a phase-scheduling bug.

### Root cause of the staleness: wrong stage

**`-cp` does not generate the reader hexes at all.** They are emitted by the
separate `-x` stage (`stage_hex`, `run_flow.py:1016`, gated on `args.x`), which
needs the plan produced by `-d`. So syncing step→elasticy after `-cp` copies
whatever stale hexes happen to be on disk. Measured mtimes for the bad run:

    elasticy/99.hex   15:12:47   <- my sync copied the OLD file
    step/99.hex       15:45:54   <- correct content written 33 min LATER

Session 2's reproduce recipe has the same flaw: `-cpe` never regenerates the
hexes either, so its manual copy step copies stale data whenever the graph's
sequence lengths change. (Session 2's own `99.hex` = [3,4,7,1,...] was correct
for *that* compile, whose padded KV tiles were [6,8,14,2,...]; today's compile
has [12,14,28,4,...]. The values silently became wrong when the graph changed.)

Correct order: **`-c -d -x -p`**, then sync, then VERIFY, then replay.
`scratchpad/layer_v2.sh` does this and aborts on any mismatch, and prints the
trip counts the fabric will actually read.

### Consequences for Session 3's conclusions

- The rank=1 layer run (DEADLOCK 10,390) is **invalid** — it ran with halved
  trip counts. It says nothing about whether rank=1 fixes the layer.
- Session 2's rank=2 layer failure (DEADLOCK 11,600) probably had *correct*
  hexes for its own graph, so that failure is likely genuine.
- The `TakeLast` rank/`keep_last` bug from Session 3 is still real and still
  measured (fixture drains at B=2/B=4 only with rank=1; layer dfsim emits 256
  finals at rank=2 where 512 are needed). It is a correctness bug independent
  of this one. Whether it is ALSO needed for the layer to drain is open.

### Four ways this flow produced numbers that were not measurements

Recorded because each one cost real time this session, and each is still live:

1. **dfsim truncation.** `stage_dfsim` defaults to
   `HWSIM_DF_SIM_TIMEOUT_SECS=15`; the layer needs ~990k send records. A
   truncated trace shows "pending nodes" and "missing end tokens" that look
   exactly like a deadlock. The C=1 control (known to drain) showed the same
   signature, which is what exposed it. Always pass `--dfsim-timeout-secs 0`
   and check `terminated == active` before reading any count.
2. **`-d` does not recompile.** `ELASTICY_FLASH_DECODE_CHUNKS` has no effect on
   a `-d`-only run; it reuses the `.pb` on disk. Identical send-record counts
   across supposedly different configs (989,532 twice) is the tell.
3. **Stale reader hexes** — this section.
4. **Non-fatal stage failures.** `run_flow` prints "All stages completed
   successfully" while a stage reports `FAILED (exit 1)` (seen: the gantt stage
   missing `step_perf_graph.json`). Making stage failures fatal is still worth
   doing.

Plus the placer: `HWSIM_PLACER_SEED` is unpinned by default, so cycle counts
across runs are not comparable unless it is set. `layer_v2.sh` pins it to 42.

## Session 4b: the layer blocker is a slot/dataflow circular wait

### With the hex bug fixed, the layer STILL deadlocks — and now cleanly

First fully valid C=2 layer run (correct trip counts verified in `99.hex`,
`TakeLast` rank=1, `HWSIM_PLACER_SEED=42`, current graph):

    DEADLOCK DETECTED at cycle 10457
    ERRORs=0   configs written=142 activated=123
    mx values Select saw: mx=6        <- CORRECT (was 3 with the stale hex)
    loop closes: 24                  <- of ~512 expected

So the stale hex was a real defect that had to be fixed to get a valid test,
but it was **not** the blocker.

The Selects themselves are textbook-correct: `mx=6`, both contexts stepping in
lockstep, `is_last=1` at i=5 (right for mx=6), `AwaitingDiscard` -> discard ->
next invocation's step0. They stall mid-invocation waiting on ring feedback,
i.e. downstream backpressure.

### The mechanism, confirmed 10/10

Tiles are time-multiplexed by `order_index`, and a later slot cannot activate
until the earlier resident reports done (`Scheduler.bsv:401-404`:
`resource_busy[i] <= False` happens ONLY in `put_done()`, which requires
`all_outputs_end_token_dequeued()`).

Every one of the 19 never-activated configs sits exactly ONE slot behind the
resident holding its tile:

| starved | tile | order | holder | order |
|---|---|---|---|---|
| CU 27 | (2,6) | 2 | CU 25 | 1 |
| CU 28 | (4,6) | 2 | CU 18 | 1 |
| CU 29 | (2,8) | 2 | CU 26 | 1 |
| CU 30 | (6,2) | 3 | CU 14 | 2 |
| CU 31 | (6,4) | 2 | CU 16 | 1 |
| CU 34 | (4,2) | 2 | CU 15 | 1 |
| PMU 37 | (3,6) | 2 | PMU 50 | 1 |
| PMU 39 | (5,6) | 3 | PMU 49 | 2 |
| PMU 40 | (6,5) | 2 | PMU 4 | 1 |
| PMU 41 | (7,6) | 3 | PMU 72 | 2 |

(`order_index` distribution over all 142 configs: {0:65, 1:47, 2:24, 3:6}.)

The attention-phase residents cannot report done because their finals have
nowhere to go until the merge activates; the merge cannot activate until they
release the tiles. **Circular wait between the slot schedule and the
dataflow.** Corroborating traces: `RS_DBG ... num_repeats=2 ... out_pending=1
dequeued=0` (a RepeatStatic at C=2 holding an output nobody takes, i.e.
`m_glob_rep`), and `wr_grants=0` (nothing ever written off-chip).

This vindicates Session 1's suspect 2 (boundary capacity), which Session 3
wrongly claimed to refute. The refutation was invalid because the fixture puts
21 configs on 64 tiles and **cannot oversubscribe a tile**, so it can never
exhibit this. Do not use the fixture to reason about this failure.

### Why a separate merge phase is architecturally wrong here

For the merge to live in its own phase, the attention phase must fully drain
first, which requires buffering the ENTIRE finals volume
(invocations x C x 3 streams = 512 x 3 tiles at C=2) somewhere outside the
producers. But the merge is a per-invocation epilogue that only needs C tiles
in flight. The separate phase was a CU-capacity workaround (`flashattn.py`:
"the attention color was already at the fabric's 16-CU capacity") and it
introduced this deadlock.

### Fix under test

`ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0` (new knob,
`dynamic_combined_elasticy.py:698`) passes `group_id_merge=None`, putting the
merge in the attention group so no phase boundary exists and the epilogue
interleaves per invocation. Risk: the attention color may exceed the 16-CU
capacity, in which case PnR fails fast and the alternative is a placer
constraint (never place a phase-N+1 unit in a slot behind a phase-N unit that
feeds it) or real boundary buffering.

## Session 4c: root cause is the 3-consumer broadcast; fix is a packing co-pack

### The causal chain (this is the one, with evidence at every link)

1. `m_next_bc` is a **3-consumer Broadcast** (rescale, exp_term, and the NEW
   `m_final` TakeLast). A Broadcast cannot advance until ALL consumers accept.
2. The merge lives in the LAST phase (`plan_phases` auto-merged color 12 with
   colors 9-11), so the `m_final` tap cannot drain: the last phase cannot start
   until attention finishes.
3. So the broadcast wedges -> the scan ring wedges behind it -> `Select` stalls
   mid-invocation. Measured: `mx=6` correct, both contexts in lockstep,
   `is_last=1` at i=5, then stalled at i=1 of the next invocation; 24 of ~512
   loop closes; `wr_grants=0`.
4. Attention therefore never completes, so `put_done()` never fires for its
   groups, `resource_busy` never clears (`Scheduler.bsv:401-404`), and the last
   phase's ~20 groups never activate -> the 19 never-activated configs, each at
   exactly `holder_order + 1` (verified 10/10).

This is Session 1's **suspect 4** ("the three-consumer `m_next_bc` broadcast --
its third tap not being consumed would wedge the broadcast, and everything
behind it"), which was never tested. Sessions 3-4 chased suspects 1/2/3 and the
`TakeLast` rank instead.

### Why the boundary machinery does not save it

`phased_pnr.rs:267` has three crossing kinds: `NeedsPmu` (splice a barrier),
`ForwardBuffered` (reserve the PRODUCER's tile), `BackwardBuffered` (reserve the
CONSUMER's tile). The finals crossings are classified already-buffered, so they
get a **reservation, not a barrier** -- and a reservation keeps the producer's
tile alive without letting it DRAIN. For the merge in a late phase, the
forward-holding buffer would have to hold the entire finals volume
(256 invocations x C x 3 streams = 512 x 3 tiles); T5's own comment records a
256-tile barrier being relieved because it "exceeds PMU's on-chip capacity".
That volume is large ONLY because of the phase split -- in-phase it is C=2
tiles. Measured: 12 true boundary crossings into the starved set, 11 of them
unbarriered.

### Therefore the merge must be in the attention phase, and what blocks that

`ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0` (merge -> attention color) fails PnR
with TWO errors:

    group 80 out-degree 5 exceeds usable_ports=4     (port_assignment.rs:378)
    bundle 7 (colors [8]) needs {IO:6, MMU:2, CU:17, PMU:34}
      vs fabric_capacity {IO:12, MMU:16, PMU:36, CU:16}

`ELASTICY_FLASH_DECODE_SPLIT_MERGE=1` (only the final `Div` left late, since its
inputs are two Accum outputs = a safe ForwardBuffered crossing) does NOT help:
still exactly CU:17. The Div was not one of the 3 tiles the merge adds.

### The fix: co-pack the merge's EW ops into existing PMU compute slots

Capacity by pool for the failing phase: **CU 17/16 (over), PMU 34/36,
MMU 2/16, IO 6/12.** The MMU headroom is unusable -- `MATMUL_0PRE_0POST` is
`[Matmul, ElementWise]` and REQUIRES a Matmul node, so a pure-ElementWise group
cannot be retyped onto a free MMU tile.

But `PMU_3META_COMPUTE` is `[PMU, Meta, Meta, Meta, ElementWise]` with a linear
chain, and its ElementWise slot is often idle. Concrete instance in the current
build:

    PMU sid=37 (PMU_3META_COMPUTE)        CU sid=27 (COMPUTE_DIRECT)
        pmu1: Bufferize (Accum m_glob)        cu1: BinaryMap (w_sub Sub)
        mu1:  Flatten                         cu2: EMPTY
        mu2:  Flatten                         mu1: Broadcast
        mu3:  RepeatStatic
        cu1:  EMPTY   <-- free

`PMU 37 -> CU 27` is a real edge, so the chain is
`Bufferize -> Flatten -> Flatten -> RepeatStatic -> BinaryMap`, which is EXACTLY
the `PMU_3META_COMPUTE` shape. That `Sub` belongs in sid 37's empty `cu1` at
zero tile cost, which removes CU tile 27 and lands the merged phase at 16/16.
The packer already does this elsewhere (PMU sids 74 and 75 host a `BinaryMap` in
`cu1`), so the capability exists -- it just did not fire here.

**Recommended fix:** in `packed_packing.rs`, prefer absorbing an ElementWise
node into an existing `PMU_3META_COMPUTE` group's free ElementWise slot when the
chain matches, instead of emitting a new `COMPUTE_DIRECT` group. Note the
caveat: those free slots are POSITIONALLY constrained (the EW node must be
downstream of that group's PMU in the template chain), so the count of idle
`cu1` slots (75 in this build) overstates fungible headroom. The `Sub` case
above is verified to match; the two Muls (`lw`, `ow`) sit UPSTREAM of their
Accums and so do not fit that template direction.

The port error (`group 80 out-degree 5`) must be fixed too -- it fires before
the capacity check.

### Do NOT retry these (measured dead ends)

- Freeing CUs by deleting the "inert" mask chain: `ecbf257` reverted exactly
  this; FA deadlocked at CC 24,705 because those nodes were incidentally
  holding tiles.
- Holding back only the merge's `Div`: no CU saving (still 17).
- Retyping EW groups onto free MMU tiles: template requires a Matmul.

## Session 4d: the merge MUST be in-phase, and in-phase needs 1 more CU tile

### No batch size avoids the late-phase wedge

The stall is at a FIXED point regardless of problem size. Loop closes = 24 in
every case, and 24 = 3 Selects x 2 contexts x **4 invocations**:

| config | invocations | loop closes | verdict |
|---|---|---|---|
| ELASTICY_BATCH=32 (default) | 256 | 24 | DEADLOCK 10457 |
| ELASTICY_BATCH=16 | 128 | 24 | DEADLOCK 9772 |
| ELASTICY_BATCH=1 | 8 | 24 | DEADLOCK 9396 |

(`ELASTICY_BATCH=2` is not expressible: it makes a tile dim of 2 and
`downtiler.rs:892` requires a multiple of 16, or exactly 1.)

So the finals path wedges after ~8 finals per stream no matter the total
volume -- consistent with the T1 note that "the only buffer on this edge was
interconnect credit space (~25 tiles)". **There is no small config that drains
with the merge in a later phase.** The merge must be in the attention phase.

### In-phase is blocked by exactly one CU tile, and packing is not at fault

`ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0` needs
`{CU: 17, MMU: 2, PMU: 34, IO: 6}` against `{CU: 16, MMU: 16, PMU: 36, IO: 12}`,
plus `group 80 out-degree 5 exceeds usable_ports=4` (which fires FIRST).

Packing is near-optimal, not broken:
- `merge_adjacent_groups` already runs as a post-pass and is aggressive:
  **178 -> 143 groups, 35 merges** (14 monotone, 21 via back-edge), plus
  "Merged 9 meta-only group(s) into spare Meta slots".
- The templates are hardware-accurate: `COMPUTE_DIRECT = [EW, EW, Meta]`
  matches the BSV tile's `cu1, cu2, mu1` exactly. So two `(EW + Meta)` groups
  (4 nodes) cannot merge into one 3-slot tile, and PMU 37 (4 nodes) + CU 27
  (2 nodes) = 6 nodes exceeds the largest template (5 slots).
- Instrumented every ElementWise packing rejection (`HWSIM_PACK_TRACE_EW=1`,
  added to `packed_packing.rs`): **all 11 rejections are `deps_ok=false`**, i.e.
  packing ORDER, and none are port-limit. But `deps_ok` is load-bearing --
  admitting a node whose other input is still unpacked can create a
  group-level dependency cycle, the same class of circular wait already
  causing this bug.

### Levers tried and measured dead (do not repeat)

| lever | result |
|---|---|
| Hold back only the merge's `Div` (`ELASTICY_FLASH_DECODE_SPLIT_MERGE=1`) | still CU:17 |
| `write_back_mu=True` on the merge Sub (`..._SUB_WB=1`) | no change; it is only a cost-model declaration, it inserts no buffer |
| Retype ElementWise groups onto the 14 free MMU tiles | `MATMUL_0PRE_0POST = [Matmul, ElementWise]` REQUIRES a Matmul node |
| Fuse `exp(a-b)` into one node | no composite `MapFn`, and BSV emits one `opc` per compute slot |
| `Bufferize(off_chip=True)` boundary buffer | `off_chip` is Python-only; absent from proto and serializer |
| `ELASTICY_BATCH` 1 / 16 / 32 | identical stall at 4 invocations |
| `ELASTICY_NUM_HEADS=4` | demand unchanged at CU:17 |
| Delete the "inert" mask chain to free CUs | `ecbf257` already reverted this: FA deadlocked at CC 24,705 |

### Systemic issue worth fixing on its own

THREE frontend fields are Python-only and silently never reach hardware:
`TakeLast.keep_last` (Session 3 -- caused wrong cardinality),
`Bufferize.off_chip`, and `BufferizeConfig.passthrough` (hardcoded `False` at
`packed_codegen.rs:416` though BSV implements it). Each looks like a working
knob and is not. A test that asserts every `ops.py` parameter appears in the
proto would have caught all three.

### What actually remains (architectural, needs a decision)

1. **Give the fabric one more usable CU tile in that phase.** The workload
   genuinely needs 17. Bumping fabric CU capacity is a ~40 min BSV rebuild and
   changes the platform, so `BASELINE_STATS.md` would need re-recording for a
   fair comparison.
2. **Cut one CU tile from the attention color by a graph change** -- the mask
   chain is the obvious candidate but `ecbf257` shows it must be paired with
   explicit buffering to replace what it was incidentally providing.
3. **Fix `group 80 out-degree 5 > usable_ports=4`** regardless; it blocks
   in-phase placement before capacity is even considered.
4. **Restructure the merge to use fewer than 4 ElementWise ops** entering the
   attention color (currently Sub, Exp, Mul, Mul; the two Muls cannot pair
   because of port pressure).

## Session 5: capacity solved, `passthrough` plumbed, C=2 still stuck at 4 invocations

### The knob stack that now PLACES a C=2 in-phase flash-decode graph

    HWSIM_TAKELAST_RANK=1                      # keep_last cardinality (Session 3)
    ELASTICY_NO_MASK=1                         # bypass the inert mask -> CU 17 -> 13
    ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0    # merge in the attention color
    ELASTICY_BUFFER_QKT_FASTPATH=1             # T1 buffer (passthrough) on the qkt fast path
    HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1         # avoid the post-splice port violation
    HWSIM_PLACER_SEED=42

Result: `flow exit=0`, PackedConfigs.bsv emitted,
`Phase 'color_8' (attention+merge): {CU: 13, PMU: 30, MMU: 2, IO: 6}` -- all
within `{CU: 16, PMU: 36, MMU: 16, IO: 12}`. **The CU 17 > 16 wall is gone with
the fabric unchanged.**

### `passthrough` is now plumbed end-to-end (was unreachable)

`BufferizeConfig.passthrough` was hardcoded `False` at `packed_codegen.rs:416`
even though the fabric implements it (`BSV_PMU.bsv` `rg_passthrough`). Threaded
it through following the `st_from_input` precedent: both `ops.proto` copies ->
regenerated `ops_pb2.py` -> `ops.py` -> `hwsim_ser.py` + `sim/__init__.py` ->
parser -> `nodes::Bufferize::passthrough` -> `codegen_config` -> emitted BSV,
plus `fabric_builder.rs` (rustsim had its own hardcoded `false`).

Why it matters, measured: a STORING Bufferize "chops the stream into per-rank
sub-streams and gates each chunk's release on the token slot" -- a token ROUND
TRIP that deadlocks a reconvergent fast path. Passthrough "appends one
continuous linked list: never emit a chunk ... and never gates on the token
slot", so it stores (PMU capacity `SETS_C x FRPS_C`) without gating.

| C=1, mask removed | deadlock cycle |
|---|---|
| no buffer | 22,311 |
| + storing `Bufferize(rank=1)` | 11,800 (WORSE) |
| + **passthrough** `Bufferize(rank=1)` | **82,988** (3.7x further) |

Baseline for reference: C=1 WITH the mask drains at 136,224. So passthrough
recovers ~61% of the gap but is not sufficient alone.

### C=2: unchanged plateau at 4 invocations

    step i=5 fired ... is_last=1  : 5093 times   <- ONE close, spinning
    step i=1..i=4 fired           :   20-24 each <- 4 invocations of real work
    AwaitingDiscard               : 5156
    commit_discard                :   18         <- the close never completes
    step i=5 send.ack()           :   18 of 5093

The Select asserts `is_last`, enters `AwaitingDiscard`, and the stale-fold
discard does not complete -- that needs ring FEEDBACK, which is not arriving.
So C=2's remaining blocker is downstream backpressure at loop close, distinct
from C=1's.

**METRIC WARNING:** a raw `is_last=1` count is NOT progress -- it counts
spinning. C=2 showed "5093 loop closes" while doing 4 invocations of work.
Count `step i=N fired` per index instead: a healthy run shows a broad
distribution across indices (C=1: i=1 1396, i=2 1287, ... i=8 941), a spinning
run shows one index dominating.

### New compiler bug found: port safety is not re-checked after splicing

`src/bin/pnr.rs` order is:

    run_packing()                    -> includes ensure_port_safe   OK
    derive_phases_from_color_dag()
    phase_concat(&mut packed, ...)   -> SPLICES boundary PMUs, NO port re-check
    place_packed_phases()            -> codegen -> assign_ports -> PANIC

So a spliced boundary PMU can exceed `usable_ports=4` and kill codegen
(`group 80` / `group 77 out-degree 5 exceeds usable_ports=4`). Worse,
`ensure_port_safe`'s own `group_degrees` counts ONLY cross-group edges, while
`port_assignment`'s assert also charges intra-group BACK-EDGES (`ppos >= cpos`)
-- and `merge_adjacent_groups` deliberately creates back-edges (21 of its 35
merges). `footprint_for_pack` agrees with `port_assignment`; the odd one out is
`ensure_port_safe`. Its repair also cannot fix a single-node group.
Workaround in use: `HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1`.

### Also added

- `HWSIM_SPILL_EW_TO_MMU=1` (`packed_packing.rs`): retypes SINGLETON
  ElementWise groups from `COMPUTE_DIRECT` onto idle MMU tiles. Legal because
  codegen partitions a group's nodes BY NODE TYPE and fills `tagged Invalid`
  for empty slots, and the BSV group tolerates an unconfigured primary slot
  (live precedent: PMU sid=74 has `pmu1` EMPTY, `cu1` BinaryMap). Reported
  "context 8 still 1 CU tile over capacity (0 spilled)" -- ineligible because
  every attention CU group also holds a Meta and `MATMUL_0PRE_0POST` has no
  Meta slot. Kept: it is correct, and useful once a Meta-relocation pass exists.
- `HWSIM_PACK_TRACE_EW=1`: reports why an ElementWise node is refused a
  group's ElementWise slot. All 11 refusals were `deps_ok=false` (ordering),
  none port-limited.

### Next steps

1. **C=2's loop-close discard** is the live blocker: find what feedback the ring
   is waiting on when `AwaitingDiscard` cannot commit (18 of 5093).
2. **C=1 still 82,988 vs 136,224** -- the mask removal needs more than the qkt
   passthrough buffer. Find the second reconvergence it exposed.
3. Fix the port-safety-after-splice ordering bug properly rather than via
   `HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1`.
4. Re-run `flash_decoding_numeric_test.rs` before trusting any numerics: the
   mask bypass should be byte-identical (mask==1, penalty==0) but Bluesim
   cannot check values (`mkALU` is a stub).

### Session 5 RETRACTION: passthrough never reached hardware; anneal time is unpinned

Two claims above must be withdrawn.

**1. `passthrough: True` appears ZERO times in either emitted BSV** (55 Bufferize
configs in the C=2 graph, 51 in C=1 -- all `False`). The flag is plumbed
proto -> ops.py -> serializers -> parser -> `nodes::Bufferize` -> codegen, but
the DOWNTILER drops it: it rebuilds Bufferize nodes via `Bufferize::new*` (13
call sites in `downtiler.rs`) and never carries `passthrough` across. So the
"passthrough took C=1 3.7x further" claim is UNSUPPORTED -- passthrough was
never active. This is the FIFTH instance of the field-does-not-reach-hardware
pattern (`keep_last`, `off_chip`, `passthrough`-in-codegen, `UnaryMap.opc` --
see below -- and now passthrough-through-downtiling).

**2. Annealing is WALL-CLOCK bounded and was not pinned.** `placer.rs:1084`:
"Annealing time budget, with `HWSIM_ANNEAL_SECS` as an override".
`HWSIM_PLACER_SEED=42` fixes the RNG but NOT the iteration count, so placement
still varies with machine load. The two C=1 runs (11,800 and 82,988) had
IDENTICAL graphs -- passthrough inactive in both -- so that 7x spread is
placement variance, not a fix.

**Consequence: no two layer runs in this session are strictly comparable.**
Any future comparison must pin BOTH `HWSIM_PLACER_SEED` and
`HWSIM_ANNEAL_SECS`, and should re-run each arm at least twice to bound the
residual spread.

What survives from Session 5, still valid:
- The knob stack PLACES a C=2 in-phase flash-decode graph:
  `Phase color_8 {CU: 13, PMU: 30, MMU: 2, IO: 6}` within
  `{CU: 16, PMU: 36, MMU: 16, IO: 12}`. The CU 17 > 16 wall is genuinely gone
  (mask bypass), with the fabric unchanged. This is a static property of the
  emitted config, not a timing measurement, so annealing does not affect it.
- The port-safety-after-splice ordering bug (`pnr.rs`) is real and independent.
- C=2 still does only 4 invocations of real work, with the loop-close discard
  failing (`commit_discard` 18 of 5093 `AwaitingDiscard`).

### Unrelated bug spotted: `UnaryMap.opc` is never emitted

`UnaryMapConfig` in `elasticy/src/SCU/Configs.bsv:639` has fields
`{opc, input_idx, output_idx, constant}`, but generated BSV emits only
`UnaryMapConfig { input_idx: 0, output_idx: 0 }` (34 instances in the layer) --
no opcode, no constant. Every `UnaryMap` (including the merge's `Exp` and the
softmax `Exp`) is therefore emitted WITHOUT its operation. Bluesim hides this
because `mkALU::compute_unary` is a stub that returns its input, but it means
the emitted config cannot be correct for real hardware. Worth a separate fix;
it also invalidates using UnaryMap opcode presence to identify ops.

## Session 6: C=2 places with the mask KEPT; prime suspect is `visit_accum`'s hardcoded rank

### The capacity fix that does NOT require deleting the mask

`HWSIM_SPILL_EW_TO_MMU=1` (extended in `packed_packing.rs`) retypes a CU group
holding exactly ONE ElementWise node plus Metas onto an idle MMU tile
(`MATMUL_0PRE_0POST`, whose Matmul slot is legitimately left `tagged Invalid` --
codegen fills slots BY NODE TYPE, and the BSV group tolerates an unconfigured
primary slot). The displaced Metas are parked as meta-only groups, which
`merge_meta_only_groups` (running later in `run_packing`) folds into spare Meta
slots. Net: one CU tile freed, no new tile consumed.

    Spill EW->MMU: retyped 1 singleton-ElementWise group(s) onto idle MMU tiles
    Phase 'color_8' (attention+merge): {CU: 16, IO: 6, PMU: 28, MMU: 3}

**C=2 with the merge IN-PHASE now PLACES with the mask intact** -- so the mask
bypass (`ELASTICY_NO_MASK`) is no longer needed for capacity, which matters
because removing the mask exposes a reconvergence that breaks C=1. The mask is
still wasted compute worth deleting on its own merits, but it is now a separate
task, not a prerequisite.

### But C=2 still deadlocks at EXACTLY 4 invocations, invariantly

| C=2 configuration | deadlock | invocations of real work |
|---|---|---|
| merge own phase, rank=1 | 10,457 | 4 |
| mask removed, merge in-phase | 10,098 | 3 |
| spill, mask kept, merge in-phase, no splice | 10,306 | 4 |
| spill, mask kept, merge in-phase, splice ON | 10,575 | 4 |

The invariance across capacity, phase placement, mask and splice says ONE fixed
structural cause. Signature: all 16 CU tiles busy with `readyNE=0`, the next
phase's ~14 configs never activated, Selects stalling mid-invocation on ring
feedback, and `commit_discard` firing only 17-18 times against 79+
`AwaitingDiscard`.

### Prime suspect: `visit_accum` discards the frontend's rank

`downtiler.rs:2534 visit_accum` hardcodes the Bufferize rank to `2` and then:

    partial_sum.accum_rank = Some(partial_sum.rank as u8 + 2);   // == 4, always

The frontend's `Accum.rank` -- proto field 7, carried correctly through the
parser into `nodes::Accum::rank` -- is **discarded**. The merge asks to reduce
at rank 1 (the chunk axis) and gets 4.

`accum_rank` is the t_st level at which the PMU flushes its partial sum. Too
DEEP and the Accum never reaches a boundary, so it never flushes: the
downstream `RepeatStatic` never fires, the merge zips never fire, and the ring
wedges once the finals fill the FIFO/credit depth. 4 invocations x C=2 = 8
finals ~ that depth. This is the same class as the `TakeLast` rank bug (whose
hardcoded 2 must become 1 when chunking is on) and the SIXTH instance of a
frontend field not reaching hardware.

`HWSIM_ACCUM_RANK` added as an override while the right derivation is pinned
down; sweeping 3 / 2 / 5 on the C=2 layer. `-p` + replay is sufficient per
value (accum_rank is applied in the downtiler and the `.pb` does not change).

### Method notes from this session

- `${=IDS}` is a ZSH-ism; in a `#!/usr/bin/env bash` script it fails with
  "bad substitution" and the loop silently does nothing. That silently skipped
  a hex sync. Use plain `$IDS` in bash.
- `HWSIM_ANNEAL_SECS` is now pinned (30) alongside `HWSIM_PLACER_SEED` in
  `layer_v2.sh`. Pinning the seed alone is NOT enough -- annealing is
  wall-clock bounded, so iteration count and placement vary with machine load.
- Baseline framing: `BASELINE_STATS.md`'s 136,224 is flash ATTENTION, i.e. the
  C=1 case (at C=1 the `if chunk_factor > 1:` guard builds no merge at all).
  It must be re-recorded on the CURRENT fabric binary with seed AND anneal
  pinned before any C=2/C=4 speedup claim.

## Session 6b: TWO gates found, both hardcoded-assumption compiler bugs

### Gate 1 (CONFIRMED, fixed by override): `visit_accum` discards `Accum.rank`

`downtiler.rs:2534` hardcodes the Bufferize rank to 2 and sets
`accum_rank = rank + 2` = 4 always, discarding the frontend's `Accum.rank`
(proto field 7, carried correctly into `nodes::Accum::rank`). `accum_rank` is
the t_st level at which the PMU flushes its partial sum; too deep and it never
reaches a boundary, so it never flushes and the merge never drains.

C=2 layer, `HWSIM_ACCUM_RANK` sweep (all else fixed, seed+anneal pinned):

| accum_rank | deadlock | invocations of real work | requests reached |
|---|---|---|---|
| 5 | 10,262 | 3 | 1 (`mx=6`) |
| 4 (hardcoded default) | 10,306 | 4 | 1 (`mx=6`) |
| 3 | 11,144 | ~10 | 2 (`mx=6,7`) |
| 2 | 11,319 | ~10 | 2 |
| 1 | 10,990 | ~9 | 2 |

Monotonic in the predicted direction and saturating at <=3. The override hits
exactly 3 of 11 Accums -- the merge's `m_glob`/`l_glob`/`o_glob`; the other 8
come from matmul/retile sites with their own ranks. **This is the first change
all session that moved the C=2 needle measurably.**

### `repeat_rank` is NOT a gate (theory refuted)

Hypothesised that chunking shifts EVERY hardcoded rank, so `repeat_cfg.rank`
would need to move with `accum_rank`. It does not -- `HWSIM_REPEAT_RANK` has no
effect whatsoever:

| accum_rank : repeat_rank | deadlock | invocations |
|---|---|---|
| 3 : 1 | 11,117 | ~10 |
| 3 : 3 | 11,346 | ~10 |
| 2 : 1 | 11,400 | ~10 |

### Gate 2 (IDENTIFIED): `ForwardBuffered` crossings are never capacity-checked

With gate 1 fixed, C=2 caps at ~10 invocations -- about ONE request's worth of
merge output (8 heads). Traced exactly, in the emitted C=2 config:

    merge Div -> PMU sid=76  slot=2  storage_limit=10  (Bufferize from write_back_mu)
                 -> PMU sid=39  slot=2  storage_limit=5   NO BARRIER

`PMU 39` is in the o_proj phase and never activates, so the Div can only push
into its own 10-tile buffer plus a couple of FIFO slots: ~10-12 tiles, then
wedge. That IS the ~10-invocation plateau.

Root cause: because the Div's group already owns a Bufferize, `phased_pnr`
classifies the crossing `ForwardBuffered` and issues a RESERVATION instead of
splicing a barrier. The `[T1]` capacity check (`phased_pnr.rs:1418`) validates
**only spliced barriers**, so nothing ever verifies that the producer's existing
buffer can hold the crossing volume (~256 tiles here against 10). The warning
never fired precisely because this crossing is not a splice.

Principled fix: in the crossing classifier, force `NeedsPmu` (a real spliced
barrier) whenever the producer's buffer cannot hold the crossing volume, rather
than trusting it silently. Being tested first via `HWSIM_MIN_STORAGE_LIMIT`
(raise Bufferize storage_limit to barrier size; PMU capacity is
`SETS_C x FRPS_C` ~ 1024 against a ~256-tile crossing, so it should fit).

### Overrides added this session (all default to previous behaviour)

    HWSIM_TAKELAST_RANK       parser: TakeLast selection depth (was hardcoded 2)
    HWSIM_ACCUM_RANK          downtiler: Accum flush level (was hardcoded rank+2)
    HWSIM_REPEAT_RANK         codegen: self-loop replay level (no effect; kept for completeness)
    HWSIM_MIN_STORAGE_LIMIT   codegen: floor on Bufferize storage_limit
    HWSIM_SPILL_EW_TO_MMU     packing: spill singleton-EW groups (+Meta split) to idle MMU tiles
    HWSIM_PACK_TRACE_EW       packing: report why an EW node is refused an EW slot

### Gate 2 REFUTED: storage capacity is not the ~10-invocation plateau

`HWSIM_MIN_STORAGE_LIMIT=65535` (all 54 Bufferizes raised to barrier size,
verified in the emitted BSV) with `accum_rank=3`:

    DEADLOCK 11,461   invocations ~10   mx=6,7   spin at step i=3

Identical to `storage_limit` 5/8/10. So the plateau is NOT a
ForwardBuffered-capacity problem, and the "10-tile buffer must hold 256 tiles"
story -- though the arithmetic was right -- is NOT the cause.

It did have one effect: **PMU 39 now activates** (it drops off the
never-activated list, 14 -> 13 configs). So raising the buffer let exactly one
more o_proj unit start, and the phase still never completes.

Remaining state at the plateau, invariant across every fix tried:

    CU busy = 1111111111111111   readyNE = 0000000000000000
    13 configs never activated (the o_proj phase: CU 29/30/33, IO 10/13,
    MMU 6, PMU 40-44, 77, 78)
    Selects spinning at step i=3 (5,088 fires) -- output not accepted

All 16 CU tiles are held by residents that never finish, and nothing is ready,
so the o_proj phase can only ever start a unit when a tile frees. This is the
same slot/dataflow serialization shape as Session 4b, one phase later.

### Honest status: C=2 does NOT drain

Progress is real but partial: 4 -> ~10 invocations of 256 (~4%). Two gates were
found; one is fixed (accum_rank), one is refuted (storage). A third remains
unidentified, and I have been GUESSING at it rather than measuring. The next
step should be a measurement, not another hypothesis: instrument which specific
channel the spinning Select's output cannot be accepted into, and which unit
owns the tile that the first never-activated o_proj config is waiting for.

## Session 7: ROOT CAUSE FOUND -- the merge evicts o_proj from attention's phase

### Why C=1 drains and C=2 cannot

Phase plans, same build, same knobs, only `ELASTICY_FLASH_DECODE_CHUNKS` differs:

    C=1:  Phase 'color_8_color_9' (ctxs {8, 9})  52 native  {IO:6, PMU:29, MMU:3, CU:14}
    C=2:  Phase 'color_8'         (ctxs {8})     53 native  {IO:6, PMU:28, MMU:3, CU:16}

At C=1 `phase_concat` MERGES attention (color 8) with o_proj (color 9) into one
phase, so that crossing is INTRA-PHASE and needs no barrier. **That is why C=1
drains.** At C=2 the merge epilogue pushes color_8 alone to CU 16, so color_9's
3 CU tiles no longer fit (19 > 16), which FORCES a phase boundary -- and that
boundary cannot drain because the consumer phase never starts.

This finally explains the earlier dead ends:
- `HWSIM_MIN_STORAGE_LIMIT=65535` (all 54 buffers at barrier size) changed
  NOTHING: the consumer phase never starts, so no buffer size can help.
- The ~10-invocation plateau was invariant across mask, splice, storage and
  rank changes because they all left the boundary in place.
- `accum_rank` helped and then saturated because it is a genuinely SEPARATE
  gate (4 -> 10 invocations), not this one.

**Required: attention + merge + o_proj must ALL be in one phase.** Any split in
that chain deadlocks.

### The remaining gap is 2 PMU tiles

`HWSIM_SPILL_EW_TARGET` (new) spills EW groups onto other tile types down to a
CU target instead of merely to 16, leaving headroom for color_9 to merge back
in. Measured per stage for ctx 8, via `HWSIM_PACK_STAGE_COUNTS=1` (new):

| stage | target 16 | target 13 |
|---|---|---|
| after meta-merge | CU 16, PMU 25 | CU 13, PMU 28 |
| after `ensure_port_safe` | CU 16, PMU 28 | CU 13, **PMU 34** |
| phase planner, splices ON | -- | PMU 41 |
| phase planner, `HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1` | -- | **PMU 38** |

So **CU is SOLVED** (13, leaving room for o_proj's 3 = 16) and PMU is over by
exactly 2 (38 vs 36).

Cost breakdown: the spill itself is +3 PMU; `ensure_port_safe` adds +6; splices
add +4..7. The `ensure_port_safe` cost is the biggest lever and is a known
waste -- `make_singleton` evicts nodes using a **PMU-starting fallback
template**, so every evicted Meta node burns a whole PMU tile. The codebase
already records this exact situation in `merge_meta_only_groups`' doc comment:
"that layer's attention phase is over the 36-PMU budget by exactly one, with
9 of 12 IO tiles idle (3 Meta slots each)".

### Next lever (specific)

Make evicted/parked Meta nodes land in **idle IO tiles' Meta slots** rather
than fresh PMU tiles -- either by teaching `make_singleton` to prefer an
IO-starting template for Meta nodes, or by running `merge_meta_only_groups`
AFTER `ensure_port_safe` as well as before. Freeing 2 PMU tiles is enough to
put attention+merge+o_proj in one phase, which by the C=1 evidence should
drain.

Do NOT pursue: storage limits (refuted), `repeat_rank` (no effect), mask
removal for capacity (unnecessary now, and it breaks C=1), fabric CU bump
(fabric is fixed).

## Session 7b: phase merge achieved -- C=2 now does ~20 invocations

### The fix chain that removes the boundary

The constraint is: **attention + merge + o_proj must share ONE phase** (any
split in that chain deadlocks; C=1 drains only because `phase_concat` merges
`color_8_color_9`). Getting there needed four capacity moves, because each one
shifted the bottleneck to a different pool:

1. `HWSIM_SPILL_EW_TARGET=13` -- spill EW groups off CU down to a TARGET, not
   merely to 16, leaving headroom for color_9 to merge in. CU 16 -> 13.
2. `HWSIM_SPILL_PREFER_MMU=1` -- route those spills to idle MMU tiles (2/16
   used) instead of PMU tiles. PMU is the blocking pool; MMU is empty.
3. `HWSIM_META_REFOLD=1` -- re-run `merge_meta_only_groups` AFTER
   `ensure_port_safe`, folding its evicted Meta singletons into other groups'
   spare Meta slots at ZERO tile cost. PMU 34 -> 31, converges in one round.
   (`ensure_port_safe` evicts each Meta into its own tile: +6 measured.)
4. `HWSIM_META_EVICT_TO_IO=1` + `HWSIM_META_EVICT_IO_MAX=3..4` -- send SOME
   evicted Metas to idle IO tiles (`IO_3META` also has 3 Meta slots).
   A CAP is essential: sending them ALL to IO merely moves the overflow from
   PMU to IO. Both budgets are satisfiable only when split, since
   `color_8_PMU + 7 <= 36` AND `color_8_IO + 2 <= 12`.

Resulting phase plans (both place, `exit=0`):

    IO_MAX=3: Phase 'color_8_color_9'          {IO:10, CU:13, PMU:32, MMU:7}
    IO_MAX=4: Phase 'color_8_color_9_color_10' {IO:11, CU:13, PMU:32, MMU:7}

`IO_MAX=3` reproduces C=1's known-good `color_8_color_9` structure exactly.

### Result: 4 -> 10 -> 20 invocations, and the spin is GONE

    IO_MAX=3 replay: DEADLOCK 15,063  mx seen: 6, 7, 14
      step fires: i=1:120 i=2:120 i=3:120 i=4:118 i=5:116 i=6:68

A BROAD step distribution -- no single index dominating with ~5,000 fires, so
the Selects are doing real work rather than spinning. ~20 invocations (120/6)
and THREE distinct requests reached. Compare the plateau history:

| configuration | deadlock | invocations | profile |
|---|---|---|---|
| baseline C=2 | 10,306 | 4 | spin at i=5 |
| + accum_rank=3 | 11,144 | ~10 | spin at i=3 |
| + phase merge (this) | 15,063 | ~20 | healthy spread |

Still deadlocks, so at least one more gate remains -- but the failure mode has
changed character for the first time all session.

### Storage limit refuted a SECOND time, now under the correct phase structure

The first refutation was made when the consumer phase never started, so it
could not discriminate. Re-run with `color_8_color_9_color_10` merged:

| config | deadlock | invocations | profile |
|---|---|---|---|
| phase-merged | 15,439 | ~20 | i=1:120 i=2:120 i=3:120 i=4:118 i=5:116 i=6:68 |
| phase-merged + `HWSIM_MIN_STORAGE_LIMIT=65535` | 14,516 | ~20 | identical |

No improvement (slightly worse, within noise). Storage capacity is NOT a gate
at any point in this failure. Do not retry.

Also: co-phasing an EXTRA color (`color_8_color_9_color_10` via `IO_MAX=4`)
gives the same ~20 invocations as `color_8_color_9` (`IO_MAX=3`): 15,439 vs
15,063. So the residual stall is INSIDE the merged phase, not at a further
phase boundary. "Merge more colors" is exhausted as a direction.

### Test build was broken by the passthrough field and is now fixed

Adding `passthrough` to the proto `Bufferize` broke a struct literal in
`simple_step_perf_parser.rs:6004` (E0063). `cargo build` succeeded while
`cargo test` did not -- easy to miss. Fixed (`passthrough: None`); the targeted
suite passes 26/26.

## Session 10: the fixture DRAINS; the layer's failure moved to teardown at BATCH=1

### The handoff's stated blocker was an artifact of a graph the layer does not have

Sessions 8-9 chased "the zip receives 8 tiles per side where 4 are expected".
That was measured with `FD_BUFFER_FASTPATH=1`. **The layer's merge fast path is
UNBUFFERED**: `flashattn.py` feeds `w_sub` straight from `(m_final_bc, 1)`, and
pnr.rs's `[T1] buffer_reconvergent_fast_paths` is OPT-IN behind
`HWSIM_RECONV_BUFFER`, which no layer run sets. With the fixture matched to the
layer (`FD_BUFFER_FASTPATH=0`, full merge):

| fixture arm | result |
|---|---|
| dfsim B=2 / B=4 | cardinalities exact (tap 4/8, accum 2/4, replay 4/8), `channels_MISSING_End=0` |
| Bluesim B=2 | **Test complete at cycle 2,189**, 21/21 configs activated, 0 errors |
| Bluesim B=16 | **Test complete at cycle 3,087**, 21/21 activated |

Plan section 4b's fixture milestone is therefore MET. The doubling in "run 2"
was the buffered fast path plus the rank clobbering, not the merge.

### The per-final-release pass is INERT on the layer

`derive_chunked_finals_bufferize_ranks` finds all 3 chunked taps on the layer
(the parser prints derived rank 1 for ops 161/162/163) but emits **zero**
`chunked-finals Bufferize` lines: its forward walk stops at compute nodes, and
the layer has no plain Bufferize directly downstream of a tap (the taps fan into
an Accum and a BinaryMap). So the C=2 layer runs in this session reproduce the
session-7b/8 state exactly, with the pass changing nothing:

    baseline           DEADLOCK 15,169  136/146 activated  mx 6,7,14
    no-op control      DEADLOCK 15,057  136/146            mx 6,7,14
    (run-to-run spread ~0.7%, so these comparisons are sound)

### BATCH=1 does the WHOLE workload -- the bug is now teardown, not capacity

`ELASTICY_BATCH=1` gives 8 invocations, BELOW the ~20-invocation credit
plateau. Result:

    DEADLOCK 11,287   ERRORs=0   136/140 activated   wr_grants=0
    step fires: i=1..i=5 = 48 EACH (uniform)  -> 48/(3 Selects x 2 ctx) = 8/8 invocations
    sched_io.is_finished: 1      <- the IO scheduler FINISHED
    NO AW_STUCK of any kind, no AW_STUCK_HEAD
    only FOUR configs never activated: CU 27, CU 28, IO 13, PMU 39

So the chunked datapath computes the entire workload and then fails to write
out / terminate. The four dead configs are the output tail
`CU26(Accum+RepeatStatic) -> CU27 -> CU28 -> IO13(AW_Linear)` (plus PMU 39,
mutually wired with IO 13), and **all four sit at `order_index` 2-3, the
deepest slots** -- i.e. phase `color_10_color_11` never starts. Same class as
section 3's rule (any split in attention -> merge -> o_proj deadlocks), now
isolated with no capacity confound.

### Measured and REFUTED this session (do not re-derive)

- **Replay-Bufferize rank 1.** `visit_repeat_static` hardcodes the replay unit
  to rank 2; deriving 1 for chunked-finals RepeatStatics looked well-founded
  (O(invocations) storage, wrong interleave) and is WRONG: the fixture goes
  from draining 2,189 to **DEADLOCK 6,170** (B=2) and 7,060 (B=16). Reverted to
  default 2; `HWSIM_CHUNKED_REPEAT_RANK` kept for sweeping. NOTE this is a
  DIFFERENT field from the previously-refuted `HWSIM_REPEAT_RANK`, which moved
  `repeat_cfg.rank`; this is the Bufferize's own `rank`.
- **Global `accum_rank` cap.** `HWSIM_ACCUM_RANK_CAP=3` (new, at the single
  codegen choke point `codegen_config.rs`, covering all 11 Accums instead of
  the 3 `HWSIM_ACCUM_RANK` reaches) makes the layer far WORSE: 15,169 ->
  **7,382**, 136 -> 63 activated, and the Selects never see a trip count at
  all. Those 8 extra Accums are the attention rings' matmul partial sums and
  legitimately need depth 4. C=1 drains with ALL accums at 4.

### `HWSIM_ACCUM_RANK=3` is DERIVED, not fitted (upgrade from Tier 3)

`visit_accum` hardcodes its partial-sum Bufferize to rank 2 and sets
`accum_rank = rank + 2 = 4`, discarding `nodes::Accum::rank` (proto field 7,
verified carried at `simple_step_perf_parser.rs:1375`). The layer's merge
Accums all declare `accum_rank=1`; honouring that under the same `+2`
convention gives **exactly 3** -- the sweep optimum. Implemented as OPT-IN
`HWSIM_CHUNKED_ACCUM_BUF_RANK`, scoped to Accums on a chunked-finals path, so
unchunked graphs (the C=1 reference) are untouched by construction. Default OFF
because the analogous RepeatStatic derivation was refuted.

### Cost model correction

A layer run's cost tracks CYCLES SIMULATED, not compile: a **deadlocking** C=2
run (~15k cycles) is **~5 minutes** end to end; a **draining** run (~150-165k
cycles) is ~30 minutes. The plan's "~1h per layer run" -- and the fixture-first
mandate resting on it -- only applies to draining runs. Iterate on the layer
directly while it is broken.

### The fixture CANNOT reproduce the layer's blocker

Recorded in session 4b and forgotten: ~21 configs on 64 tiles cannot
oversubscribe a tile, so the fixture can never show `order_index` stacking or
demand starvation. It drains at B=2 and B=16 while the layer deadlocks. Diff
the emitted configs (`pc_groups.py`), do not assume similar graphs behave alike.

### Tooling added (`scripts/flash_decode_drivers/`)

    fd_dfsim.sh     regenerate fixture pb -> prepack dfsim -> per-operator tile counts (~10 s)
    fd_bluesim.sh   fixture pb -> BSV -> encode -> replay on the fabric (~2 min), with
                    freshness guards. NOTE the handoff's recipe was running
                    mkPackedConfigsSmoke (the ENCODER) as if it were the fabric; the
                    fabric is the prebuilt mkModernHeteroSystemTest_b_sim.
    pc_groups.py    dump a group's slots/Bufferize fields/placement/order by sid
    frontier.py     MATCHED (log, PackedConfigs) pair: which groups activated and then
                    produced NOTHING (received no data) vs never activated at all
    sweep_layer.sh  run several layer arms, print one comparison table

**SIDS ARE REASSIGNED EVERY PnR RUN.** A log and a PackedConfigs.bsv from
different runs silently mislabel every node -- this invalidated one analysis
mid-session before it was caught. Always use a matched pair.

`layer_v2.sh` fixes: its log dir pointed at a garbage-collected agent
scratchpad (silently discarding every run's logs), and it reported the raw
`is_last=1` count that section 10 explicitly warns against; it now prints the
per-index step-fire histogram.

### Session 10: group-level dependency CYCLES -- a real C=1/C=2 differential, but REFUTED as the cause

**RETRACTED (same session).** The differential below is real and reproducible,
but the deadlock mechanism proposed for it is WRONG, and acting on it did not
help. Enabling a guard that refuses cycle-creating merges took the C=2 count
from 2 to **4** and left the deadlock unchanged (b1_nocyc: DEADLOCK 11,349,
139/143 activated). The new pair it exposed shows why the reasoning fails:
`CU11{UnaryMap} <-> PMU53{StepParallelize,StepDeparallelize,TiledReshape}` is a
legitimate `Parallelize -> CU -> Deparallelize` feed-forward path that merely
leaves and re-enters one group. A group's slots are DISTINCT units with
independent channels, and the two configs sit on different tiles, so both can
activate: **a group-level 2-cycle is not inherently a deadlock.**
Keep `group_cycles.py` as a cheap differential signal; do NOT treat a nonzero
count as a proven bug. Guard is opt-in behind `HWSIM_NO_BREAKERLESS_CYCLE_MERGE`.

The differential itself, for the record:

A tile group activates only when a producer REQUESTS it, so a cycle in the
GROUP graph is a deadlock by construction -- each member waits on the other.
Two cycle shapes are legitimate: a member holding a `Select` (a scan ring's fold
feedback) or a `Bufferize` (data forward, token credit back). Excluding those:

    C=1 pristine (DRAINS 163,452):  0 illegitimate group cycles
    C=2            (DEADLOCKS):     2

        IO11 {io1=KVRead, mu1=Partition, mu2=FilterLastTile}
         <-> PMU72 {mu1=Broadcast}

        IO13 {io1=AW_Linear, mu1=Flatten, mu2=RepeatStatic, mu3=RepeatStatic}
         <-> PMU39 {mu1=Promote, mu2=Promote, cu1=BinaryMap}   <- the merge Div

The second is the OUTPUT WRITER co-packed with Meta nodes that feed the merge
Div. At `ELASTICY_BATCH=1` -- where the capacity plateau is absent and the
fabric computes all 8/8 invocations -- **IO13 and PMU39 are 2 of the only 4
configs that never activate**, and `wr_grants=0`.

Both cycles pair an **IO group with evicted Meta nodes**, which is exactly what
`HWSIM_META_EVICT_TO_IO=1` / `HWSIM_META_EVICT_IO_MAX=N` do (park evicted Metas
in idle IO tiles' Meta slots), and `HWSIM_META_REFOLD=1` folds Meta singletons
into other groups' spare Meta slots after `ensure_port_safe`. The plan already
flagged META_REFOLD as the weakest Tier-2 change ("that pass was designed to run
BEFORE port safety"). Session 4d also flagged the class: "`deps_ok` is
load-bearing -- admitting a node whose other input is still unpacked can create
a group-level dependency cycle."

`ensure_port_safe` checks port degree, NOT group-graph acyclicity. Nothing in
the pipeline does.

**Check it in milliseconds:**

    scripts/flash_decode_drivers/group_cycles.py <PackedConfigs.bsv> [<reference.bsv>]

exits non-zero if any illegitimate cycle exists. Run this after every PnR
BEFORE spending a Bluesim replay.

**Fix directions, in order:**
1. Cheapest: find a `HWSIM_META_EVICT_IO_MAX` / `HWSIM_META_REFOLD` setting that
   yields 0 cycles and still fits the phase. Pure knob search, no code.
2. Durable: add a group-graph acyclicity check to `run_packing` alongside
   `ensure_port_safe`, and break a detected cycle by evicting the Meta node
   whose edge closes it (reuse `make_singleton`). This is also the check that
   should gate the packer rewrite the user authorized.
3. Do NOT co-phase color_10 to dodge it: `HWSIM_META_EVICT_IO_MAX=4` yields
   `color_8_color_9_color_10` and dies with a FATAL
   "BinaryMap received inputs with different stop tokens" (st=15 vs st=0,t_st=2)
   -- a barrier-passed stream (STOP_TOKEN_MAX) zipped against a normal one --
   with NO deadlock and NO completion marker. Both `layer_v2.sh` and
   `sweep_layer.sh` now classify that case explicitly instead of reporting it as
   a clean run.
