# GH #17 — PMU II far from 1 on small inner-loop shapes

**Status: II 2.5 -> 2.0 is on main. II=1 blocked on the eviction-list data
structure — analysis below.**

> Provenance, because the commit this document originally credited is not the
> one that shipped: `abeeb3f`'s PMU half was reverted (`0d2e8063`), relanded
> (`7eb5b4a0`), then re-reverted (`4c7ee2fd`, 2026-08-21) for breaking
> `dynamic_combined_elasticy`. The work returned on 2026-08-24 as `74bc04e8`
> ("PMU: 32-way parallel heads, II 2.5 -> 2.0"), which is in main and has not
> been reverted since — `MAX_PARALLEL_HEADS = 32` in `src/Parameters.bsv` is
> its surviving marker. Cite `74bc04e8`, not `abeeb3f`.
>
> The `wip_*.patch` and `ii1503_*.patch` files this document cites lived
> alongside it in `debug_issue17/` and were removed with it. They are diffs
> against the pre-reland tree, so they no longer apply cleanly; recover them
> from git history if an attempt is resumed.

Repro harness: `elasticy/test/PMUIssue17IITest.bsv` (~30 s, single RMU, token looped
straight back so no interconnect or meta node is involved). Its header carries the
per-cycle analysis. `make lightning TOPFILE=test/PMUIssue17IITest.bsv TOPMODULE=mkPMUIssue17IITest`

## The law

n = tiles per closed set (product of dims at rank <= bufferize rank). The issue's
shape `[32,8,12,1,2]` at rank=1 has innermost dims 1,2 so **n=2** — worst case.

| n | before | after `abeeb3f` |
|---|--------|-----------------|
| 2 | 2.496  | 1.997 |
| 4 | 1.738  | 1.492 |
| 8 | 1.368  | 1.245 |

`II = 1 + 3/n` before, `1 + 2/n` after. Within a set the read path already does a
true II=1; the whole cost is a fixed per-set boundary bubble.

## What landed

1. Deleted `(* preempts = "drain_pending_ack_dealloc, phase8_issue_load_req" *)`.
   bsc `-show-rule-rel` reports that pair has **no resource conflict** — the
   attribute was the only thing making them exclusive. It cost one load issue per
   freed set. Removing a preempt never reduces the preempting rule's own ability to
   fire, so the GH#2 dealloc-starvation concern is untouched.
2. `rg_token_lookahead_{loc,st,dealloc}` -> `CReg(2)`; port 0 captures, port 1
   consumes. Lets `do_ack` fold in a token captured the SAME cycle, installing the
   next stream's head in the cycle the current stream's last tile is acked.

## Why II=1 needs more: the per-set resource budget at n=2

II=1 means **2 cycles per set**. Measured/derived demand per set:

| resource | writes/set | store-free cycles needed | II floor at n=2 |
|---|---|---|---|
| `mem_bram` portA / portB | n | 0 (that IS the store) | 1.0 |
| `mem_np` | 1 | 0 | 0.5 |
| v2p (single `w_v2p_write_req` wire) | 2 | ~1 | ~1.0 |
| `mem_nk` (RegFile, ONE write port) | n + 2 | 2 | **2.0** |
| eviction list `ec_A` (ONE `w_ec_write_req` wire) | 2.99 measured | **2** | **2.0** |

The two extra `mem_nk` writes are the `NEXT_NONE` tail terminator (deferred via
`rg_pending_nk_none_on`, the documented reason `rg_emit_cooldown` exists) and the
`NEXT_PENDING` scrub on free.

Of the 2.99 ec writes/set, **one rides along inside `phase7_store` for free** (its
own list insert); the other two — `apply_evict_remove` and `apply_ec_patch` — need
cycles in which the store does NOT fire, because `phase7_store` preempts both and
they contend on `w_ec_write_req` and `evict_head`. Steady state at II=2.0:

```
9000  STORE(emit) + ecwrite        <- store's own ec insert, free
9010  ISSUE + EC remove + ecwrite  <- store-free cycle REQUIRED
9020  ISSUE + EC patch  + ecwrite  <- store-free cycle REQUIRED
9030  STORE
9040  STORE(emit) + ecwrite        <- period = 4 cycles / 2 tiles
```

**So 1.997 is already sitting exactly on the eviction-bookkeeping floor**, which is
why fixing `mem_nk` alone buys nothing — those cycles were already shared.

## The `mem_nk` fix is written and proven, but insufficient

`wip_setlen_metadata.patch` (vs `abeeb3f`) replaces the two per-set `mem_nk` writes
with per-set metadata written only by `phase7_store` (wires + one committing rule,
the `v2p_write` idiom):

- `set_len[s]` — frames stored so far. Frame 0's store sets it to 1, so **no reset is
  needed on alloc or free**: an unopened set is unreachable (readers arrive only via a
  token, which names a stored head). Subsumes `NEXT_PENDING` (`idx >= len`) and
  `NEXT_FRAME` (`idx+1 < len`).
- `set_has_next[s]` — set when s's SUCCESSOR stores its frame 0 (the same store that
  writes s's `NEXT_SET` link), cleared when s is opened. So `mem_np[s]` is only read
  when it was written by that event; a stale `NEXT_SET` from a previous owner can no
  longer be followed — which is what the scrub defended against. Subsumes
  `NEXT_SET` vs `NEXT_NONE`.

~640 flops, and lets the on-chip `mem_nk` (1024 x 2b) go away -> **area-negative**.

Step A of that patch (add the metadata, switch all four on-chip `mem_nk` readers to
`nkOf()`, keep every existing write) measured **II unchanged at 1.997 with all 384
tiles correct** — i.e. the derivation is exactly equivalent to the old `mem_nk`
contents, only timelier. That is the equivalence proof.

Step B (delete the terminator + scrub, stop arming `rg_emit_cooldown` for on-chip)
**deadlocks at 14/384 tiles**, because `rg_emit_cooldown` was doing an undocumented
second job: donating the one idle store cycle per set that the whole eviction
housekeeping chain relies on. `phase7_store` preempts `apply_evict_remove`,
`apply_nbr_evict_insert`, `apply_ec_patch`, `drain_ec_patch_overflow` and
`apply_pending_nk_none`. Once the store saturates, all of them starve:

```
fifo_evict_remove full -> drain_pending_ack_dealloc blocks on its enq
  -> fifo_pending_ack_dealloc full -> do_ack blocks
  -> read path stops dead while the write path runs on until storage is exhausted
```

Observed exactly: `evrm_nf=0 ackdl_nf=0`, `apply_evict_remove` fires 2x then never
again, reader frozen, writer still consuming sets. Guarding the store on
`fifo_ec_patch.notFull` does NOT fix it (wrong queue — the store preempts
`apply_evict_remove` directly). `evict_priority: tagged Invalid` does not disable the
list maintenance either.

## What II=1 actually requires

1. `mem_nk` per-set writes -> `set_len`/`set_has_next`. **Written, proven equivalent.**
2. **Eviction bookkeeping must need ZERO store-free cycles per set.** Either give
   `ec_A` a second write port (register-vector/EHR: 128 x sizeof(EvictListEntry)
   ~= 3.8k flops — worse than the `mem_nk` saving), or replace the doubly-linked LRU
   with a structure needing no patching, e.g. a per-rank FIFO of set ids plus a
   `Vector#(SETS, Reg#(Bool)) set_live`: 1 enq on insert, 1 bit clear on free, both
   on resources independent of the store, eviction popping until it finds a live set.
   ~128 bits + FIFO storage. **Policy change: FIFO/oldest-first instead of exact LRU**
   (for a streaming buffer PMU allocation order ~= reference order, so arguably fine).
3. Read-cursor split (load-issue cursor separate from `rg_next_to_dequeue`) — NOT
   needed for the next step: at II=2.0 the read side idles, doing its 2 issues in 2
   consecutive cycles. It becomes the binding constraint only below ~1.5.

**Risk note for (2): there is no working eviction test.** `test/EvictTest.bsv` is one
of the ~91 stale test files (they build `Tag_Data` with `tuple4`; it is `Tuple3` now),
so it does not compile. Changing the eviction data structure would be validated by
nothing. Fixing/porting `EvictTest.bsv` should come first.

## Method notes

- `bsc -show-rule-rel RL_<mod>_<ruleA> RL_<mod>_<ruleB>` prints exactly why two rules
  are exclusive ("no resource conflict / attribute conflict: preempt attribute at
  <file>:<line>"). This is far faster than reading the `_conflict.dot`, and it is what
  turned "some resource conflict" into "one stray attribute". Needs the `RL_` prefix.
- `make b_compile` alone regenerates the schedule/conflict dumps in ~27 s (no link),
  which makes scheduling questions cheap to iterate on.
- Beware: several rule guards differ only in indentation, so naive string replacement
  matches the wrong line (a 23-space guard is a substring of a 29-space one). Edit by
  line number, descending.

---

# Round 2 — write side reaches II=1, read side is the sole remaining wall

## What is now built and working (uncommitted; see `wip_*` patches)

Store side measured at **1 store/cycle** in the fill phase (deltas `1,1,1,1,1,1,1`),
up from 1.5. Four changes, each verified by a per-cycle reason trace:

1. **Eviction list -> per-set tags.** `ec_A` node shrank from {vp,rank,next,prev}
   (34b) to just the owning VP (10b, still LUTRAM); `rank` -> 384 FFs of registers;
   plus 128 residency bits. Deleted: `evict_head`, `fifo_ec_patch`,
   `fifo_evict_remove`, `rg_ec_patch_overflow`, `EcPatch`, `EvictListEntry`, and the
   rules `apply_ec_patch`, `drain_ec_patch_overflow`, `apply_evict_remove`.
   Removal is now one bit driven from the rule that frees the set -> **zero
   store-free cycles per freed set** (was two). EvictTest: PASSES, 128 evictions,
   eviction phase 4,128 vs 4,106 cycles (+0.5%).
   - A 128-wide combinational search over the tags **timed out bsc at 10 minutes**
     and would have sat in start_eviction's guard (which preempts phase7_store).
     Replaced by: the store PROPOSES the set it just completed (reproducing
     insert-at-head/pick-at-head exactly, so the common-case victim is bit-identical)
     plus a 1-set-per-cycle sweep as backstop.
   - The sweep must propose CONTINUOUSLY. Accumulating a best-of-revolution and
     publishing at the wrap made eviction 4x slower (16,311 vs 4,106 cycles).
2. **`set_len`/`set_has_next` metadata** (the mem_nk work) stacked on top -- and it
   **no longer deadlocks**, confirming the eviction-chain starvation was the cause.
3. **Token slot `CReg(2)` -> `CReg(3)`**: port 0 dataout, port 1 the RMU's clear,
   port 2 the emitting store (tests AND writes), so a set can close in the cycle the
   previous token leaves. Scope it to `phase7_store` only -- moving the accum path to
   port 2 as well closes an ordering cycle through the RMU (G0041).
4. **Dropped `preempts drain_pending_ack_dealloc, phase7_store`** -- justified only by
   the frame-0 mem_nk scrub, which set_len removed.

II is still 1.997 because the READ side is now the sole limiter, at 4 cycles per
2-tile set, and it throttles the store through the token loop. Confirmed: the harness
token loop is NOT the cause (a zero-latency bypass gives an identical span).

## The read-cursor split: two attempts, both instructive

`rg_next_to_dequeue` serves two masters -- the issue side's st/dealloc stamping, and
the hand-out cursor that stays Valid for the whole set. Fusing them stops loads for
set k+1 issuing while set k drains, so the ISSUE -> LOAD RSP -> DATA_OUT pipeline
refills from empty at every boundary: 2 issues + 2 pipeline cycles = 4.

**Attempt A (`rg_issue_ctx` added, start rules still write the old cursor): 198/384
tiles.** Two writers disagreed about which stream was current -- the early stream
start said k+1, do_ack's per-tile advance said "still finishing k" -- bsc resolved the
double write by rule priority, so each set's second tile never retired.

**Attempt B (`wip_cursor_split_382of384.patch`): 382/384, then stalls.** Made do_ack
the sole writer of the hand-out cursor and moved lookahead ownership entirely to
`phase8_consume_lookahead` (which carries the same `rg_internal_repeat_max > 1`
repeat-base handling). Leaving both consuming the lookahead makes them conflict on
`rg_token_lookahead_loc` / `rg_next_pending_load`, and do_ack fires on every retired
tile, so the early start never gets a cycle.

**Attempt B is strong evidence the ceiling is real:** at the end of the run, sets
vp=8,14,1,9,15 drain back-to-back at **one tile per cycle** (t=14060..14130). Sets
genuinely overlap. Two defects remain:
  * one stream strands at the end (382/384) -- a token left in the lookahead slot that
    `phase8_consume_lookahead` never consumes. Suspects, in order: `rg_issue_ctx` never
    cleared because the final chain ended via a path other than the local-on-chip
    branch of phase8_issue_load_req (that is the only place it clears); or
    `phase8_end_token_forward`'s widened guard never opening.
  * steady-state deltas are still 2 even though the tail drains at 1/cycle -- so
    something still serialises the steady state that the backlog drain does not hit.
    Instrument `phase8_issue_load_req`'s guard terms per cycle the way GH17_WHY did
    for the store.

## Useful bsc facts learned (cost real time)

* **A rule may touch only ONE port of a CReg.** So a rule cannot both test and write a
  context and also observe another rule's clear (G0004). Making the start rules read
  the later port instead pulls them after phase8_issue_load_req and closes an ordering
  cycle through the RMU (G0041). The way out of both is the wire + single-committing-
  rule idiom (as `v2p_write`, `commit_ec_tags`, `commit_issue_ctx`) -- N requesters,
  one writer, no conflicts, clear visible the following cycle (which is soon enough).
* Two writes to one register in one rule firing = G0004. Fold into a local first, then
  write once (bit me in `ec_sweep`).
* `-show-rule-rel RL_<mod>_<ruleA> RL_<mod>_<ruleB>` (needs the `RL_` prefix) states
  outright whether a pair has a resource conflict or merely an attribute conflict.
* `make b_compile` alone regenerates the schedule dumps in ~27s (no link).
* Guards differing only in indentation make naive string replacement match the wrong
  line (a 20-space guard is a substring of a 24-space one). Edit by line number,
  descending, or assert on occurrence counts before writing anything.

---

# Round 3 — II=1 reached for n>=4; n=2 down to 1.485

| inner dim n | original | commit abeeb3f | round 3 |
|---|---|---|---|
| 2 (the issue's shape) | 2.497 | 1.997 | **1.485** |
| 4 | 1.738 | 1.492 | **1.000** |
| 8 | 1.368 | 1.245 | **1.000** |

All tile counts exact. EvictTest passes with 128 real evictions throughout.

## The one thing that mattered most

**Every remaining wall was the same bug shape: two rules writing one plain `Reg`
(or one DWire, or one BRAM port), which makes bsc mark them mutually exclusive
STATICALLY -- even when the paths involved are never both taken at runtime.**

The read side was capped at one ISSUE plus one retire per two cycles -- exactly
II=2 -- because `do_ack` and `phase8_issue_load_req` were mutually exclusive. Not
by a preempt, and not by anything on the on-chip data path, but because both
write `rg_parallel_heads` (a *reblock* bookkeeping register). A workload that
never uses parallel reads still paid for it, on every single set.

`bsc -show-rule-rel RL_<mod>_<ruleA> RL_<mod>_<ruleB>` names the exact method
pairs. That one command is worth more than any amount of reading the source; it
turned each of these from a guess into a one-line answer. Note the `RL_` prefix
is required, and read the output carefully: the pairs listed under `<>` are the
conflict-free violations, and a following `no < conflict` means the rules ARE
sequentially composable (so a CReg port split will work).

## The fixes, in the order they mattered

1. `rg_parallel_heads` -> `CReg(3)` (start rules / issue / do_ack). **This is the
   one that broke II=2.** DATA_OUT deltas went from {1:8, 2:366} to {1:191,2:190}.
2. Read-cursor split: `rg_issue_ctx` (wire + one committing rule) carries the
   issue side's st/dealloc, retired when a chain has been ISSUED rather than
   handed out, so loads for set k+1 overlap set k's drain. `rg_next_to_dequeue`
   keeps only hand-out bookkeeping, and -- critically -- `do_ack` must be its ONLY
   writer (see the 198/384 failure below).
3. `rg_next_pending_load` -> `CReg(4)`: start rules port 0, `phase8_issue_load_req`
   port 1 (so a stream armed this cycle can be issued this cycle), `do_ack`'s
   GH #2 baton port 2, monitors port 3. The monitor port matters: on one port bsc
   puts reads before writes, which forced `snapshot_oc_credit_wanted` ahead of
   `phase9_offchip_local` and closed an ordering cycle (G0041).
4. `rg_loads_initiated`, `rg_pr_row_in_mgroup`, `rg_pr_tile_in_chunk`,
   `rg_repeat_base` -> `CReg(2)`, same port discipline. All parallel/repeat
   bookkeeping, all double-written, all serialising the read side regardless.
5. Off-chip frame-0 scrub deferred out of `drain_pending_ack_dealloc` into a
   2-deep queue drained by `apply_oc_scrub`, because that rule and `phase7_store`
   both wrote `oc_nk_bram.portA`. Neither takes its off-chip branch in an on-chip
   workload; the exclusion is static, and it cost one store per freed set.
6. Removed `&&& !isValid(w_token_in_msg)` from `phase8_consume_lookahead`. It
   deadlocked the stream's end: the standalone EndToken parks at the head of
   token_in and asserts `w_token_in_msg` forever, `phase8_accept_token` cannot take
   it (matches `Tag_Ref` only), so the lookahead never drained -- and
   `phase8_end_token_forward` requires an EMPTY lookahead, so the marker never went
   out either. Circular wait, previously masked by do_ack's fold-in. Symptom was
   382/384 tiles and a hang.
7. Token slot `CReg(2)`->`CReg(3)`, scoped to `phase7_store` (moving the accum path
   to the late port closes an ordering cycle through the RMU).

## Dead ends worth not repeating

* **198/384 tiles.** Adding `rg_issue_ctx` while the stream-start rules still wrote
  `rg_next_to_dequeue`: two writers with incompatible notions of "current stream"
  (early start says k+1, do_ack's per-tile advance says still finishing k), bsc
  picks by rule priority, and each set's second tile never retired.
* **A 128-wide combinational search over the eviction tags timed bsc out at 10
  minutes** and would have sat in `start_eviction`'s guard, which preempts
  `phase7_store`. Publish-a-candidate + a one-set-per-cycle sweep instead.
* **Folding the lookahead consume into `phase8_issue_load_req`** made it a second
  driver of `w_ictx_set` alongside `phase8_accept_token` -- so those two became
  exclusive, which costs far more than the turnaround it saved. It also only fired
  3 times, because tokens usually arrive exactly when the context frees.
* **A rule may touch only ONE port of a CReg.** A rule cannot both test and write a
  context and observe another rule's clear (G0004); making the start rules read the
  later port pulls them after the issue rule and closes an ordering cycle (G0041).
  When both are needed, use wire + one committing rule.
* Harness ruled out repeatedly: replacing the token loop with a zero-latency bypass
  and deepening `fifos_in` changes the delta histogram but not the mean.
* Not the cause, each disproved by measurement: `storage_limit` gating, `load_buf`
  depth (8, not 2), the harness token-loop latency, `mem_nk` write bandwidth.

## What is left for n=2

n=2 sits at 1.485: the store does 2 stores then idles 1 cycle per set, and the
emit is `token_blocked` on that cycle. `TOKEN_OUT` is same-cycle with `EMITTING`
(slot latency 0), so `rg_pending_token_out` drains promptly; the residual is that
a single-entry slot cannot sustain one emit per 2 cycles once every other stage is
at 1/cycle. n>=4 never hits it because emits are 4+ cycles apart. The fix would be
to make the token output 2-deep (a FIFO rather than one `Maybe#(TokenOut)`), which
touches ~12 sites including the accum paths -- deliberately not attempted here.

## Round 3 outcome: II=1 measured, but NOT shippable — and why

`wip_ii1_UNSAFE_parallel_races.patch` reaches **II=1.000 for n>=4 and 1.485 for n=2**
with exact tile counts on the plain harness, and EvictTest passing with 128
evictions. It **fails 7 of the PMUAccumB2L* tests**, so it is not committed.

**Root cause, and it is the flip side of the very trick that produced the win.**
Every fix in round 3 replaced a single-port register with a multi-port CReg so two
rules could run in the same cycle. But a single port did not merely *order* those
writers -- it made them **mutually exclusive**, and that exclusion was load-bearing
for correctness. With ports split, a later-port write silently overwrites an
earlier-port write instead of being prevented.

Caught in the act, in the accum trace:

```
[7380] TOKEN_IN: head vp=2 ... st=0 dealloc=1     <- token names a HEAD (idx 0)
[7380] ISSUE:    vp=2 idx=3                        <- issued the OLD chain's next frame
```

`phase8_accept_token` armed `rg_next_pending_load` (port 0) with the new stream's
head while `phase8_issue_load_req` (port 1) advanced the old chain in the same
cycle; the port-1 write won and the arm vanished. Two tiles of that set were never
read and the test stalled. The same hazard applies to `rg_parallel_heads`,
`rg_pr_row_in_mgroup`, `rg_pr_tile_in_chunk` and `rg_loads_initiated` -- all of
which the reblock path has both rules writing.

`ictx_fast` scopes the *predicate-based* parts of the change (which registers get
retired early) to plain streams, and that is sound. It cannot help here: **you
cannot choose a CReg port conditionally**, so the port splits apply to every mode
whether or not the mode is safe for them.

### What making this shippable actually requires

Give each of those registers a **single owning rule** in the parallel/reblock path,
with the other rule submitting requests through wires plus one committing rule (the
`v2p_write` / `commit_ec_tags` idiom used elsewhere in round 2/3). Then no write is
ever lost and no exclusion is needed. That is a real refactor of the reblock read
cursor -- the least-tested subsystem in the file -- and is larger than everything in
rounds 1-3 combined. It should be done with the parallel suite green at every step,
not stacked on afterwards.

### Also preserved

`wip_writeside_ii1_accum_ok.patch` = eviction-tag swap + `set_len` metadata + token
slot + dealloc preempt. **Passes the accum test.** Gets the WRITE side to a measured
1 store/cycle (fill-phase deltas all 1) but leaves II at 1.997, because the read
side is still boundary-drained without the cursor split. Worth having as the base
for the refactor above; not committed on its own, since it carries change without a
user-visible II gain.

### Shipped state

`abeeb3f` — II 2.497 -> 1.997 on the issue's shape, `1 + 3/n` -> `1 + 2/n`,
27 PMU modules green with every non-pass byte-identical to pristine.

---

# Round 4 — three more attempts; the structural conclusion is confirmed, not refuted

## The decisive experiment

Starting from the II=1 stack (which fails accum) and reverting **only**
`rg_next_pending_load` to a single-port `Reg`, leaving every other change in place:

* `PMUAccumB2LTest` **PASSES**
* II goes to **2.496** (worse than the committed 1.997)

So `rg_next_pending_load` is exactly the unsafe split, and it is also load-bearing for
the speed. Everything else in the stack (cursor split, `rg_parallel_heads`, the four
bookkeeping CRegs, off-chip scrub defer, the `consume_lookahead` guard fix) is fine for
accum.

## A genuinely useful principle discovered on the way

**Port order must be CONSISTENT across every register shared by the same pair of
rules.** `rg_loads_initiated` had `do_ack` on port 0 and `phase8_issue_load_req` on
port 1 (ordering do_ack -> issue) while `rg_next_pending_load` ordered issue -> do_ack.
Contradictory constraints, so bsc gave up and made the two rules **mutually
exclusive** -- reintroducing exactly the II=2 serialisation the ports were meant to
remove. Same thing again via `rg_repeat_base`. Establishing one global order
(stream-start rules < `phase8_issue_load_req` < `do_ack`) and widening
`rg_parallel_heads`, `rg_loads_initiated` and `rg_repeat_base` to 3 ports took II from
2.485 to **1.506**.

Symptom to recognise: the ports look right, bsc reports the pairs only under `<>`, and
yet the `.sched` "Blocking rules" list still names the other rule.

## Attempt: stream-start staging slot (`wip_ii1506_staging_accum_fails.patch`)

The clean idea, and it is still the right shape: `accept_token`'s write means "a new
stream starts", `phase8_issue_load_req`'s means "next frame of the current chain".
They are not in conflict -- they only collide because they shared one register. So
stream starts stage into their own `rg_stream_start[2]` (port 0 = start rules, port 1 =
the issue rule, which reads it and clears it ONLY when it actually adopts, so a start
can never be discarded).

Result: **II 1.506, 384/384 tiles, EvictTest green with 128 evictions** -- but
`PMUAccumB2LTest` still fails at 12 tiles and `PMUParallelL2BTest` times out.

Two further constraints found while getting there, both worth knowing:

* `do_ack` must stay DOWNSTREAM of `phase8_issue_load_req`. Staging from `do_ack`
  instead put it upstream and closed an urgency cycle through the RMU (G0030).
* Same-cycle accept -> issue puts the issue rule downstream of the RMU's token input,
  and the RMU is downstream of the store, which is downstream of the issue rule. That
  loop is only schedulable through the CReg port trick; there is no plumbing around it.
* Only `snapshot_oc_credit_wanted` may sit on the monitor port. Putting the other
  probes there orders them after `do_ack` and closes a cycle with
  `do_ack_data_out`'s `fire_when_enabled` (G0005).

## Why this is now a refactor and not more port juggling

Three independent attempts (round 3's port plan, round 4's single-port revert, round
4's staging slot) each reached II ~1.0-1.5 and each broke a different pair in the
accum/reblock read path. Every time, the fix for one pair surfaced another. The reason
is structural: in that path several registers have **two writers that genuinely both
fire in the same cycle**, and the original code's correctness depends on bsc's mutual
exclusion deferring one of them. A port split converts "defer" into "discard", and a
guard only helps where the losing writer can safely skip -- which is not true for all
of them (the guarded `do_ack` baton split still breaks accum).

**The fix is to give each shared register a single owning rule**, with the other
requesters submitting through wires plus one committing rule that merges (the
`v2p_write` / `commit_ec_tags` / `commit_issue_ctx` idiom, used three times already in
this work). Then nothing is discarded and no exclusion is needed. Registers needing it,
with site counts measured:

| register | refs | writes | writers |
|---|---|---|---|
| `rg_next_pending_load` | 40 | 21 | issue, do_ack, 4 start rules, offchip_local, 2 methods |
| `rg_loads_initiated` | 14 | 8 | issue, do_ack, 3 start rules, offchip_local, method |
| `rg_parallel_heads` | 11 | 4 | issue, do_ack, accept_token, consume_lookahead |
| `rg_pr_row_in_mgroup` | 9 | 5 | issue, 2 start rules, method |
| `rg_pr_tile_in_chunk` | 7 | 4 | issue, 2 start rules, method |

`phase8_issue_load_req` is 153 lines of which 18 touch the reblock cursor; `do_ack` is
251 lines of which 22 do. The line count is small; the cost is reasoning about reblock
semantics when two updates land in one cycle (today one is deferred; afterwards both
must be expressed). That should be done with the parallel suite green at each step.

## Invasiveness, measured

| change | BSV_PMU code lines | state |
|---|---|---|
| `abeeb3f` (shipped, 2.497 -> 1.997) | ~15 real lines | 27/30 green, rest byte-identical to pristine |
| `7db831e` (EvictTest port) | 0 (test only) | shipped |
| `wip_writeside_ii1_accum_ok` | +163 / -141 | accum PASSES, write side 1 store/cycle, II 1.997 |
| `wip_ii1506_staging_accum_fails` | +~200 / -~170 | II 1.506, accum + parallel FAIL |
| `wip_ii1_UNSAFE_parallel_races` | +317 / -264 | II 1.000 (n>=4) / 1.485 (n=2), accum FAILS |

---

# Round 5 — the invariant that blocks II<2, stated precisely

Measured, same stack otherwise, only the cursor's arbitration changed:

| arbitration for `rg_next_pending_load` | same-cycle arm? | lossless? | II |
|---|---|---|---|
| single plain `Reg` (rules exclusive) | no | yes (defers) | 2.496 |
| wires + committing rule with a hold slot | no | yes (defers) | 2.496 |
| CReg ports | **yes** | **no (discards)** | **1.485 / 1.000** |
| acceptance-folding: issue rule sole owner, others park in CReg slots | partial | yes | 2.485 |

**The II win requires `phase8_issue_load_req` to observe a stream arm in the SAME cycle
it is made.** Everything else is secondary: without that the cursor split costs more
than it saves (moving stream start off do_ack's fold-in adds a turnaround the shipped
version does not pay), which is why all three safe variants land at ~2.5, worse than
the shipped 1.997.

Three properties are needed together, and no mechanism provides all three:

1. **same-cycle visibility** -- only CReg port ordering gives this without adding an
   urgency edge. A wire read drags the issue rule downstream of the RMU's token input
   and closes a cycle (G0030), because the RMU is downstream of the store which is
   downstream of the issue rule.
2. **lossless deferral** -- a CReg's later port DISCARDS the loser; only a conditional
   write ("clear the slot only if I took it") or an explicit merge can defer. A
   conditional write needs the taker to read the slot, i.e. property 1.
3. **consistent pairwise ordering** -- every register shared by the same rule pair must
   order them the same way, or bsc either re-serialises them (silently losing the win)
   or reports an urgency cycle. This pins which port each rule may use, and that
   pinning conflicts with 1 for do_ack-sourced starts: `rg_ack_req` wants do_ack before
   the issue rule, while `rg_parallel_heads` / `rg_loads_initiated` / `rg_repeat_base`
   all want it after.

Acceptance-folding (round 5) satisfies 2 and 3 and gets 1 only for start-rule-sourced
requests, not do_ack-sourced ones -- hence 2.485.

## What is actually left

Not another arbitration scheme. The read path's rules form an ordering-constraint graph
with no assignment satisfying all three properties, so the fix is to change **which rule
does what**: fold token acceptance and load issue into a SINGLE rule, so there is no
second writer and no ordering to satisfy. Parking-and-adopting is not enough -- that is
still two rules that must be ordered. The rule would, in one body: walk the chain if it
can, else consume a token from token_in / the lookahead directly and issue its head.

That is a redesign of phase8's read engine (153 lines in the issue rule, 251 in do_ack,
~40 of which touch the reblock cursor), and it must be developed with the parallel and
accum suites green at each step rather than layered onto this stack.
