# The Good, the Bad, and the Ugly

## The Good: 
- The decode layer with Flash Decode works (yes, flash decode, slightly different than flash attention).
- The working code is in **`flash_decode`**

## The Bad: 
- I could not get the masking working. I spent most of my week on it. See below. 
- The broken code is in **`buggy_mask`**
- The code I pushed is actually not 100% working to the degree the results show. I'll explain below. It's really close.

## The Ugly: 
- There is a lot of AI slop in here. I'm sorry. I really need this break, and want to heavily cut down on my usage when I get back. 

## Flash Decode: 
Flash decode worked on the fabric for SmallerQwen1_5b at C=1, 2, 4, 8, 16 across the regular sequence length, and two scaled versions (1x, 2x, and 4x). The results are below. TLDR: this demonstrates that C is actually a tunable metric that improves cycles (it overlaps computation). However, fundamentally, this program is simply not large enough for this to be beneficial yet over naive attention. 

Flash decode is explained in FLASH_DECODE_EXPLAINED.md. It does a good job, but the long story short is to fill the scan loops in flash attention, we could have needed an enormous number of heads per kv, to the point where not even the biggest multy query models would come close (this was because of tiling, we needed 16 heads for one tile). Instead, we can use flash decode to parallelize over context length, which could be far more effective.

### Results

`cyc/tile` and `reads/tile` normalise by KV tiles actually walked, which is what
makes rows comparable. **Padding applies only at C>1** (`seq_len_tiled` is rounded
up to a multiple of C so the per-chunk trip count is exact); naive and C=1 walk
the raw tile count, so for those rows "tiles walked" IS the real count.

## Scale 1 -- tokens 91 / 388 / 4,085 (min/median/max), 847 real KV tiles

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| **naive** | **34,010** | 847 | **40.2** | 42.9 | 53.4% | 24.5% |
| FA C=1 | 183,432 | 847 | 216.6 | 139.6 | 32.2% | 9.5% |
| FA C=2 | 73,457 | 864 | 85.0 | 84.3 | 49.6% | 11.2% |
| FA C=4 | 66,933 | 892 | 75.0 | 69.6 | 46.4% | 16.4% |

## Scale 2 -- tokens 182 / 776 / 8,170, 1,679 real KV tiles

| config | cycles | tiles walked | cyc/tile | reads/tile | read util | stall % |
|---|---|---|---|---|---|---|
| **naive** | **72,827** | 1,679 | **43.4** | 58.4 | **67.3%** | 21.2% |
| FA C=1 | 302,725 | 1,679 | 180.3 | 110.4 | 30.6% | 12.5% |
| FA C=2 | 136,370 | 1,694 | 80.5 | 72.5 | 45.0% | 15.3% |
| **FA C=4** | **111,977** | 1,728 | 64.8 | **52.6** | 40.6% | 18.0% |
| FA C=8 | 114,122 | 1,784 | **64.0** | 58.5 | 45.7% | 18.0% |
| FA C=16 | 134,512 | 1,888 | 71.2 | 54.0 | 37.9% | 21.4% |

## Scale 4 -- tokens 364 / 1,552 / 16,340, 3,342 real KV tiles

| config | cycles | tiles walked | cyc/tile | vs naive |
|---|---|---|---|---|
| **naive** | **113,624** | 3,342 | **34.0** | 1.00x |
| FA C=1 | 515,434 | 3,342 | 154.2 | 4.54x |
| FA C=2 | 316,748 | 3,358 | 94.3 | 2.77x |
| **FA C=4** | **176,635** | 3,388 | **52.1** | **1.53x** |
| FA C=8 | 185,878 | 3,456 | 53.8 | 1.58x |
| FA C=16 | 202,997 | 3,568 | 56.9 | 1.67x |

Placement: scale-4 C=8/C=16 are PINNED (seed 42, anneal 30s).

Some weird and important information about this: This data is OLD. The actual data is in whatever updated version of SWEEP_RESULTS.md you get. I'll try to push that again, but some might still be running when I commit. 

The graph that ran these results had an inert mask loop, but these results came from an old version of the fabric. I'm rerunning everything right now (sweep results file). It'll likely finish while you're flying back. Unfortunately the newer version, whether it's compiler or fabric reasons I'm not sure, can't run the entire sweep, it deadlocks in some cases. But this isn't deterministic, it's based on placement, so rerunning them with a different seed often causes it to finish. So this probably needs to be fixed at some point, it's quite annoying. And sometimes they deadlock at the very very end of the run (not impacting cycles, but not finishing cleanly - also can be fixed by re-seeding them). But more importantly demonstrates the point I wanted: flash decode, and the parallelization, works and has enormous benefits.

## Masking: 
Masking is very simple mathematically, and there are numerous ways to do it. Unfortunately, it's proven extremely difficult in hardware. TLDR: Any time a variant applies any predicate to the attention cascade, it deadlocks. MASK_HANDOFF_3.md has the
full record.

I'm not sure what the best approach is here, I'm too frustrated to really think about it now. If you could solve it, verify it numerically on the higher level, and rerun the sweep above, it would be amazing. Otherwise it's something I can try to tackle again fresh.

## Large programs: 
Most new programs still don't work out of the box (exception, upping sequence length actually pretty much just worked on the working fabric!). 
There are likely lots of reasons for this, but one pattern I saw was this: 

func() = x * f(x): 
In the cases I've seen, such as RMSNorm, x is bounded and relatively small (<=1024 maybe). 
These deadlock. 

In theory we can insert a passthrough buffer along the fast path, and this should just work. However, in practice, this pattern hasn't worked. Unfortunately I ran out of time to really test these, but since it failed to work, I've found bugs in the passthrough mode, which might mean this solution would generally work?

## Misc: 
So many other details. Here we go:
- Performance: 
    - I dropped the PMU ii to 2. Unfortunately this only helps the naive baseline because the scan loop is far more integral at the moment. This could be dropped further, but at the moment isn't high priority. 
    - Scan loops: this is the whole point of flash decode. In theory the scan loops can be saturated. However, we run into bugs running programs that large so we can't see how much performance engineering is necessary. Probably a fair amount.
- Placer is non-deterministic. This has repeatability implications obviously
    - More importantly, sometimes a program works and sometimes it doesn't (it deadlocks). I haven't followed this line of debugging at all. Very annoying though.
    - AI added a fix for this by pinning a seed and iter count but I haven't really tried it.
- Added a variety of passes to do lots of random things
    - The packing pass is often rather poor. Problems like: meta nodes are too distributed and leave too many slots unused, compute units don't get spread into all available compute slots, etc. Most of the fixes are sort of "spot fixes" and I think the whole thing could be written to be more efficient. 


## Branches / how to recreate

Both branches share ONE fabric, so their numbers are directly comparable.

| branch | what it is |
|---|---|
| `flash_decode` | working decode layer + all sweep results + tooling |
| `buggy_mask` | branches off `flash_decode`; adds the mask investigation record |

**The two branches differ only in DOCUMENTATION, not code.** `buggy_mask` adds
five markdown files (MASK_HANDOFF{,_2,_3}.md, MASK_GRAPH.md, BRANCH_PLAN.md)
and nothing else -- `git diff flash_decode buggy_mask` is 1,098 lines, all
prose.

The mask CODE lives in `step_tl`, which both branches pin to the same commit,
so `flash_decode` carries it too. That is deliberate:

  * every mask knob defaults OFF, so with no `ELASTICY_*` variables set the
    frontend builds exactly the working layer -- the mask paths are unreachable;
  * the sweep numbers on `flash_decode` were produced by a tree that CONTAINED
    that code (inert). Stripping it would give `flash_decode` a frontend that
    never generated its own numbers, which is the precise failure mode that
    wasted a day of this project (results attributed to source that did not
    produce them).

So: read `flash_decode` as "the state that produced the numbers", and
`buggy_mask` as "the same state, plus the write-up of what was tried on the
mask and why it does not work". If you want the mask code gone entirely,
delete the `_prescan` branch of `_online_softmax_tail` -- but re-run the sweep
afterwards, do not carry these numbers across.

Submodule pins (identical on both):

    elasticy  76c291d   fabric: BinaryMap strict t_st, Select sid traces,
                        plus the GH#3 index port / Tag_FlatMapCounter / PMU
                        work that the measured fabric already had but that had
                        never been committed
    hwsim     035e45a   HWSIM_PIN_COLORS, HWSIM_ANNEAL_ITERS,
                        HWSIM_RECONV_REPEATREF, sweep tooling
    step_tl   18e4acc   mask knobs, ALL default OFF

To recreate:

    git clone <repo> && cd <repo>
    git checkout flash_decode && git submodule update --init --recursive
    cd elasticy && make lightning TOPFILE=src/System/ModernHeteroSystem.bsv \
                                  TOPMODULE=mkModernHeteroSystemTest
    # then one cell, e.g. scale 2 / C=4:
    bash scripts/flash_decode_drivers/sweep_par2.sh \
      "c:HWSIM_NO_UPSTREAM_BARRIER_SPLICE=1 ELASTICY_BATCH=32 \
         ELASTICY_SCALE_SEQ=2 ELASTICY_FLASH_DECODE_CHUNKS=4 \
         ELASTICY_FLASH_DECODE_MERGE_OWN_PHASE=0"

With NO ELASTICY_* mask variables set, the frontend builds exactly the layer
that produced these numbers. Every mask knob defaults to the old behaviour.

**Results live in `SWEEP_RESULTS.md`**, regenerated from
`example/out/fa_runs_logs/results.json` by `live_table.py` + `full_tables.py`.
Raw bsim logs are trimmed to a 2MB tail after extraction (they are 300-900MB
each); the tail keeps the terminator and the [OC_CREDIT] counters, so
`hbm_util.py` still works.

**Two caveats on the numbers.** (1) Some cells DEADLOCK. That is a placement
artifact, not a broken configuration -- the same config compiles to a
different program on every run because annealing is wall-clock bounded, and
BASELINE_STATS records one config giving 1 deadlock and 2 completions across
three compiles. `HWSIM_ANNEAL_ITERS=N` now makes a placement reproducible once
you find a good one. (2) The joint fabric is NOT uniformly faster: scale-1 C=1
improved 26% and C=4 20%, while scale-2 C=1/C=2 are unchanged to within 0.1%
and scale-4 C=4 is slower.

## Todos: 
1. Fix current code to actually run deadlocking cases. Hopefully this isn't difficult. I have no idea though.
2. Masking. This is important for correctness. Unfortunately it's proven to be very difficult.
3. Bigger programs. Only the SmallerQwen1_5b runs so far, and some modified version with longer sequence lengths. It's been a couple days since I've tried larger layers, so maybe they'd work (likely not).
4. Cache baselines. The code is all there, it's a matter of plugging it in and hoping it works. Who knows how much work it'll be, but I'd like to think it'll be relatively simple. Sorry that I didn't get here. You can probably leave this for me unless you're uber productive and need comparisons
5. Write the paper
6. Probably lots of other things I'm not thinking of

## Tooling (largely for AI) (scripts/flash_decode_drivers/)

Everything below is in the repo. The ones marked NEW are from the last few days.

### Running arms
- **sweep_par2.sh** (NEW) `"<label>:<env>" ...` — the one to use. Compiles serially
  (Symbolica allows ONE PnR at a time), replays in parallel from private stage
  dirs. Guards that sweep_par.sh lacked:
    * hard-fails if any .bsv is newer than the fabric binary (stale-fabric trap)
    * requires run_flow exit 0 AND a regenerated PackedConfigs.bsv, so a late PnR
      failure can't silently replay the PREVIOUS arm's program
    * cross-arm duplicate-program detection
  `FD_FLOW_FLAGS="-c -x -p"` drops dfsim (needed for FlatMapCounter graphs).
- sweep_par.sh — the original. Has the phantom-arm bug; kept only for old logs.
- layer_v2.sh / run_queue.sh / replay_outdir.sh — single-arm and replay-only paths.
- longctx.sh, sweep_layer.sh — older multi-arm drivers.
- **mask_sweep15.sh** (NEW) `[C_list] [S_list]` — the 15-cell sweep,
  `MASK_MODE=predicate|lmask`.

### Reading results
- **live_table.sh** (NEW) — regenerates SWEEP_RESULTS.md from whatever logs exist.
  Safe to run mid-sweep; marks cells running / PnR-failed / stale.
- **arm_summary.sh** (NEW) `<label>...` — per-arm verdict + the two compile-time
  screens. Refuses to report a bsim log older than its own compile log (a
  SKIPped arm's stale log once got reported as a fresh result).
- **phase_verdict.sh** (NEW) `<label>...` — compile-time triage, NO replay needed.
  Says whether colour_9 shares attention's phase and whether colour_13 exists.
  Over 129 historical arms, all 22 completions satisfied both and nothing
  violating either ever completed. Screen here before spending 40 min on a replay.
- provenance.sh `<label>` — stamps submodule SHAs + instructions.hex md5 +
  fabric .so md5/mtime. Use it on anything you intend to quote.

### Deadlock forensics
- **flit_autopsy.py** `<bsim.log> <channel_map.json>` — per-port delivery counts
  sorted by last activity; the frontier is the tail. MUST use the arm's OWN
  stashed channel map (sids are reassigned every PnR run).
- **st_timeline.py** `<bsim.log> <CU|PMU> <sid> [--sends]` — per-tile st/t_st
  timeline for one unit. This is how the apply-zip token structure was cleared.
- analyze_deadlock.py, frontier.py, who_holds.py, dead_edges.py, group_cycles.py
- compare_outputs.py `ref.npy cand.npy` — flash decoding is partition-invariant,
  so any C must match C=1.

### Env knobs worth knowing
- `HWSIM_PIN_COLORS=8,9` (NEW) — force colours into one phase. Turns a capacity
  problem into a COMPILE ERROR instead of a cycle-10k deadlock.
- `HWSIM_ANNEAL_ITERS=N` (NEW) — deterministic placement. placer.rs gated both
  termination and the cooling curve on wall clock, so PLACER_SEED alone never
  pinned a placement. (seed, iters) now does.
- `HWSIM_SID_MAP=1` — authoritative sid -> node map at compile time.
- `HWSIM_DEBUG_SPLICES=1` — per boundary barrier: does it cross a real final
  phase boundary, and what volume does it hold.
- `HWSIM_STRICT_BARRIER_CAPACITY=1` — make an over-capacity barrier a hard error.
- `ELASTICY_NO_MASK=1` — drop the inert mask chain (needs PIN_COLORS, see above).
- Spill set for capacity: `HWSIM_SPILL_EW_TARGET=13 HWSIM_SPILL_EW_TO_MMU=1
  HWSIM_SPILL_PREFER_MMU=1 HWSIM_META_REFOLD=1 HWSIM_META_EVICT_TO_IO=1
  HWSIM_META_EVICT_IO_MAX=3`. C=2-tuned; C=1 historically wanted none of it.

### Gotchas that cost real time
1. `make lightning TOPMODULE=mkPackedConfigsSmoke` only re-encodes
   instructions.hex — it does NOT rebuild the fabric. Rebuild with
   `make lightning TOPFILE=src/System/ModernHeteroSystem.bsv
   TOPMODULE=mkModernHeteroSystemTest`, and note that target also RUNS the sim
   afterwards, which will hold the directory.
2. Check staleness every session:
   `find elasticy/src -name '*.bsv' -newer elasticy/build/bin/mkModernHeteroSystemTest_b_sim`
3. Never run two drivers that compile at once — two run_flow = Symbolica SIGABRT
   (exit -6), which looks exactly like a PnR capacity failure.
4. `pgrep -f "run_flow.py"` inside a script matches the script itself. Use `[r]un_flow`.
5. Bluesim log line prefix `[N]` is $time, which is 10x the cycle number.
