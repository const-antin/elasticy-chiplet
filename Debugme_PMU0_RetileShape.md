# Debugme — PMU0's retiled output shape is ragged, not `[1, 4x4x4x2x2x2x2x1]`

Companion to `Debugme.md` (the system-level `PackedConfigs`/`tiny_linear` PMU
deadlock). This one is about PMU0 **in isolation**: it does not deadlock when
replayed on its own, but its retiled output is not the clean tensor the
pipeline expects.

## Symptom

Isolating PMU0 — the `ReconfigurableMemoryUnit`/`BSV_PMU` instance configured
with the group's real production `BufferizeConfig` (see `debug/PackedConfigs.bsv`,
first `Tag_Bufferize` block: `rank=3`, `storage_limit=55`, `evict_priority=Valid 5`,
`repeat_cfg={count:2, rank:3, promotes:True}`, `parallel=L2B n=2/m=2/rows_per_mgroup=2/cols_per_chunk=1`)
— and replaying the exact 512-tile input PMU0 receives in the real
`packed_configs` (`tiny_linear`) run, the unit drains to completion:

- 512 input tiles → **1024 output tiles** (exactly 2x, from `repeat_cfg.count=2`)
- exactly 1 end token
- **no deadlock** in this isolated replay

But the *shape* reconstructed from the output's stop tokens is ragged: it does
not form a clean rectangular tensor.

## Expected shape

```
[1, 1x4x4x4x2x2x2x2x1]
```

i.e. flattened, outermost → innermost: `[1, 4, 4, 4, 2, 2, 2, 2, 1]` (9 dims).

This is one dim deeper than the whole-pipeline's final Printer shape from
`Debugme.md` (`[1, 4, 4, 4, 2, 2, 2, 1]`, 8 dims) — PMU0's raw retiled output
still carries the `repeat_cfg.count=2` duplication as its own dimension,
before anything downstream folds/consumes it.

## Actual shape

Not a clean shape. Running `reconstruct_shape()` (the same algorithm
`elasticy/tools/visualize.py` and `elasticy-rust-sim`'s `pmu0_retile_repro.rs`
use) over the 1024 captured `(value, stop, end, t_st)` output tuples, and
looking only at the *first* section (what a naive shape-inference pass would
report), gives:

```
[2, 4, 5, 5, 3, 2, 2, 2, 1]
```

That number is misleading on its own — the middle dims aren't consistent
across the stream. Per position (outermost `pos0` → innermost `pos8`), full
segment-length distribution across the whole 1024-tile output:

| pos | expected | actual segments | lengths seen (length: count) | uniform? |
|-----|----------|------------------|-------------------------------|----------|
| 0 (outermost) | 1 | 1 | `{2: 1}` | uniform, but **2 instead of 1** |
| 1 | 4 | 2 | `{1: 1, 4: 1}` | **ragged** |
| 2 | 4 | 5 | `{1: 1, 4: 1, 5: 3}` | **ragged** |
| 3 | 4 | 20 | `{1: 4, 4: 4, 5: 12}` | **ragged** |
| 4 | 2 | 80 | `{1: 16, 2: 16, 3: 48}` | **ragged** |
| 5 | 2 | 192 | `{1: 128, 2: 64}` | **ragged** |
| 6 | 2 | 256 | `{2: 256}` | uniform, matches |
| 7 | 2 | 512 | `{2: 512}` | uniform, matches |
| 8 (innermost) | 1 | 1024 | `{1: 1024}` | uniform, matches |

So: the innermost 3 dims (positions 6–8) come out exactly as expected. The
outermost dim (position 0) is uniformly **2** where **1** is expected — that's
consistent with `repeat_cfg.count=2` (every section gets replayed twice), so
plausibly a dimension downstream logic is meant to consume/fold away, not a
defect in PMU0 itself. Positions 1–5 — the bulk of the "real" `4,4,4,2,2`
shape — are genuinely ragged: segment lengths vary section-to-section instead
of being constant, so no single number can describe them.

Stop-token histogram across the full 1024-tile output:

```
{1: 512, 2: 256, 3: 64, 4: 112, 5: 60, 6: 15, 7: 3, 8: 1, 9: 1}
```

For comparison, `elasticy-rust-sim`'s `elasticy/src/smu.rs` test doc comments
cite a previously-established "authoritative" target histogram for this exact
config + input (obtained from a full end-to-end BSV run, before it hits the
system-level deadlock):

```
{1: 512, 2: 256, 3: 128, 4: 48, 5: 60, 6: 15, 7: 3, 8: 1, 9: 1}
```

Identical at every level **except 3 and 4**: the combined total (176) matches,
but the split is different (64/112 here vs. 128/48 there). Something about
*which* sections get their stop token promoted from 3→4 differs between this
isolated single-PMU replay and whatever produced that target histogram — worth
reconciling; it may point at the same root cause as the raggedness above.

## How to reproduce

From this worktree (branch `pmu0-repro-test-local`, tracking
`origin/debug-pmu-deadlock-packedconfigs`), with `bsc` on `PATH`:

```sh
LC_ALL=C LANG=C make test_pmu0_retile_repro
```

This builds and runs `test/SMU/PMU0RetileReproTest.bsv` under Bluesim. It
prints every output tuple (`OUT[i] cc=... value=... stop=... end=... t_st=...`)
plus a final stop-token histogram. Full raw output from the run referenced
above is saved alongside it at `pmu0_retile_repro_output.log`.

To redo the shape/raggedness analysis from a fresh run's log:

```sh
python3 - <<'EOF'
import re
from collections import Counter

sts = []
with open("pmu0_retile_repro_output.log") as f:
    for line in f:
        m = re.match(r"OUT\[(\d+)\] cc=(\d+) value=(\d+) stop=(\d+) end=(\d+) t_st=(\d+)", line)
        if m:
            sts.append(int(m.group(4)))

mx = max(sts)
dims = [0] * (mx + 1)
seg_lengths = [[] for _ in range(mx)]
for st in sts:
    dims[0] += 1
    if st > 0:
        for lv in range(st):
            seg_lengths[lv].append(dims[lv])
            dims[lv + 1] += 1
            dims[lv] = 0

for outer_pos in range(mx):
    lv = mx - 1 - outer_pos
    c = Counter(seg_lengths[lv])
    print(f"pos {outer_pos}: {len(seg_lengths[lv])} segments -> {dict(sorted(c.items()))}")
EOF
```

(N.B.: `NUM_INPUT_TILES` and the transcribed 512-tile trace are hardcoded in
`test/SMU/PMU0RetileReproTest.bsv`, copied verbatim from `elasticy-rust-sim`'s
`elasticy/examples/pmu0_retile_repro.rs`, which in turn captured it from a real
`packed_configs` trace log. If the upstream trace or config ever changes,
regenerate the `pmu0_input` case table from that Rust source rather than
hand-editing it.)

## What needs to be done

1. **Find where the raggedness is introduced.** Positions 1–5 are exactly
   where PMU0's own section/m-group boundary detection lives — look at
   `src/SMU/BSV_PMU.bsv`'s parallel-read state machine (`PAR_READ: sub-block
   done`, `PAR_READ: section done (st=N), repeat k/2`, `PAR_READ: matrix
   complete` debug traces in the log) and how it decides when a section
   closes and what stop-token value it assigns on close. The fact that
   segment lengths at these levels take on 2–3 *different* values (e.g. `{1,
   4, 5}` at position 2) rather than one fixed value suggests the boundary
   condition is data-dependent in a way it shouldn't be for a config that's
   supposed to always retile the same fixed `4x4x4x2x2` block structure.
2. **Reconcile the st=3/st=4 histogram split** (64/112 vs. the 128/48 target)
   against whatever produced the target — likely the same boundary-detection
   bug, since promotion (3→4) is decided at the same code path as section
   closing.
3. **Connect (or rule out) this to the system-level deadlock in `Debugme.md`.**
   PMU0 alone does not hang here, so the deadlock most likely originates
   downstream (interconnect / next consumer) or from PMU0 interacting with
   *other* units rather than from its own retile logic in isolation. But it's
   worth checking whether the downstream consumer assumes uniform segment
   lengths at these positions — if it does, this raggedness could itself be
   what wedges it (e.g. a consumer waiting for a segment of length 4 that
   never arrives because this run gave it length 1).
4. Once a fix is attempted, rerun `make test_pmu0_retile_repro` and recheck:
   the histogram should read `{1:512, 2:256, 3:128, 4:48, 5:60, 6:15, 7:3,
   8:1, 9:1}` and positions 0–5 in the table above should all report a single
   uniform length (`1, 4, 4, 4, 2, 2` respectively — note position 0 staying
   at 2 rather than 1 is expected/by-design here, see above).
