# `t_st` — the logical-tile stop-token hierarchy

Every flit on every channel in `rustsim/df` (`hwsim-df`) carries two stop-token fields:

```rust
pub struct TaggedTile {
    pub tile: Tile,
    pub st:   StopToken,  // physical
    pub t_st: StopToken,  // logical
}

pub struct Ref {
    pub id:   usize,
    pub st:   u8,         // physical
    pub t_st: u8,         // logical
    pub stop: bool,
    pub dealloc: bool,
}
```

`st` and `t_st` live side-by-side. They share a value space (`u8`), they're
both interpreted by `reconstruct_shape` in exactly the same way, and they're
both manipulated by operators — but they have different *jobs*.

This doc explains what `t_st` is, why it has to exist alongside `st`, and the
contract every operator must follow when it constructs an output flit.

---

## 1. Why two hierarchies

`st` is the **physical-tile** stop-token hierarchy. The downtiler manipulates
it at every level: physical-tile bursts inside a logical sub-piece, scatter
heads, K-fold drains, retile boundaries, PMU sub-piece / drain triggers,
Deparallelize / Serialize lane merges, etc. By the time data flows through
several stages, `st` is dominated by these physical artifacts.

If you only had `st`, you could no longer answer two simple questions about
any flit:

1. *Which logical tile of the original tensor does this physical tile belong
   to?*
2. *Which logical boundaries close at this physical tile?*

`t_st` exists to carry exactly that information through the pipeline,
**unaffected by physical churn**, so that the visualizer (and any downstream
consumer) can recover the original logical shape and verify that a stage
preserves it.

---

## 2. The convention

There are two equivalent ways to think about `t_st`:

### a) Per-flit interpretation

> `t_st = 0` means *"this physical tile closes no logical boundary"*.
> `t_st = L > 0` means *"this physical tile is the last one inside an L-deep
> nest of logical tiles — it closes levels `0..L-1` of the logical
> hierarchy"*.

So a typical stream looks like this for `[M_log=2, N_log=2]` with 16
physical tiles per logical tile (64 total):

```
phys-tile 0…14:  st=…  t_st=0       (inside (M=0,N=0))
phys-tile   15:  st=…  t_st=1       (last of (M=0,N=0) → closes N_log)
phys-tile 16…30: st=…  t_st=0
phys-tile   31:  st=…  t_st=2       (last of (M=0,N=1) → closes N + M)
phys-tile 32…46: st=…  t_st=0
phys-tile   47:  st=…  t_st=1
phys-tile 48…62: st=…  t_st=0
phys-tile   63:  st=…  t_st=4       (last overall → closes everything)
```

### b) Shape-inference interpretation

The visualizer (`tools/visualize_df_sim.py`) computes the logical-shape from
`t_st` by:

1. Filtering data flits down to those with `st >= 2` (the flits that sit on
   logical-tile boundaries).
2. Running `reconstruct_shape` on the `t_st` values of those filtered flits.

So given any channel, `t_st-shape` tells you *the logical-tile shape of the
stream*. For a matmul output of size `[M_log=2, N_log=2]` with K_log reduced
to 1, the expected logical shape is `[1, 1, 2, 2]` (batch=1, K_log=1, M_log=2,
N_log=2), recovered from the filtered `t_st` sequence `[0, 1, 0, 4]`.

The two interpretations agree: `t_st = 0` on most flits, and `t_st > 0`
exactly at logical-tile boundaries.

---

## 3. Where `t_st` comes from

`t_st` is **born at the address readers** (`address_readers.rs`). They walk
the logical-tile iteration space and stamp each physical tile with the
correct `t_st` (`AddressReader` uses `lt_stop` from `logical_tile_stop`;
`DynamicAddressReader` likewise propagates `input_t_st` into `lt_out_st`).

From there `t_st` is supposed to *travel unchanged through every operator*,
unless one of two things happens:

1. The operator **reduces a logical dim** (e.g. the K_log accumulator inside
   `visit_accum`). The reduced level must disappear from `t_st`.
2. The operator **adds a logical dim** (e.g. an outer-loop replay that
   represents a new logical iteration). The added level must appear in
   `t_st`.

For purely physical operators (everything that only re-shapes, re-times, or
re-routes bytes) `t_st` should be a passthrough on the data flits.

---

## 4. The operator contract

Every operator that constructs a new `TaggedTile { tile, st, t_st }` must
choose `t_st` according to one of three rules:

| Operator role               | Rule for `t_st`                                                                                                                                                              |
| --------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Passthrough on data**     | `t_st = input_tile.t_st` (the most common case)                                                                                                                              |
| **Reduces a logical dim**   | `t_st = if input.t_st > eff { input.t_st } else { input.t_st.saturating_sub(1) }` where `eff = drain_threshold - 1` (see Bufferize accum below)                              |
| **Synthesizes a flit**      | `t_st = 0` if the flit is purely synthetic (e.g. a padding tile, an index pulse from EagerMerge, a Ref token from finalize_chunk). It must NOT replace data-bearing `t_st`. |

Multi-input operators inherit `t_st` from a designated "primary" input:

- `BinaryMap`, `AccumLogicalTile`, `LogicalTileAccumRetile` → use `ta.t_st` (the `in0`
  side). It's a (debug-)invariant that the two inputs are aligned, so
  `tb.t_st` would be equivalent.
- `ParallelSync` → each lane forwards its own `t_st`.
- `Serialize` (deparallelize) → `t_st` is forwarded unchanged on **every**
  lane's flit (only the physical `st` is zeroed on non-last lanes). This
  follows from rule (a): every physical tile, regardless of which lane it
  arrived on, carries the same logical-tile identity.

`Ref` messages carry `t_st` too. Operators that operate on `Ref` (`RepeatRef`,
`ExpandRef`, RepeatStatic in its `Ref` arm, Bufferize's token round-trip)
must follow the same rules.

---

## 5. The Bufferize accum drain (`accum_reduces_t_st_level`)

This is the one case where the rule is subtle. `BufferNode::accum_ingest`
folds many input tiles into one drained chunk. If the dim being collapsed is
a *logical* dim — i.e. it lives in the `t_st` hierarchy — the drained chunk
must "lift" that level out of `t_st`:

```rust
// in accum_ingest, when t.st >= drain_at:
last.st = t.st - 1;
last.t_st = if self.accum_reduces_t_st_level {
    if t.t_st > eff {
        t.t_st                       // higher-dim boundary (e.g. batch) — keep
    } else {
        t.t_st.saturating_sub(1)     // strip the accum'd level out of t_st
    }
} else {
    t.t_st                           // physical-only reduction — pass through
};
```

`eff = ar - 1` is the same effective drain threshold used for `st`.

How to set the flag:

- **Yes** → the Bufferize was lowered from a *logical* reducer (`Accum` IR
  node) by `Downtiler::visit_accum`. This is the K_log reducer at the end of
  the matmul lowering.
- **No** → the Bufferize collapses a purely physical dim (e.g. hardware-K
  inside the matmul partial-sum loop in `visit_matmul`, or the partial-sum
  loop inside `visit_accum_retile`).

The flag exists because, at the buffer level, there's no other reliable way
to tell apart a logical reducer from a physical one — both have the same
shape signature (`accum_rank`, `self_loop_repeat`, etc.). The downtiler is
the only place that knows.

---

## 6. The intuition behind the transform

Given a stream where `t_st` is `{K_log, N_log, M_log, batch}` (`K_log` is the
innermost t_st level), an accumulator that reduces `K_log` must produce a
stream whose `t_st` is now `{N_log, M_log, K_outer=1, batch}` (K_log becomes
a singleton **outer** dim, not innermost).

For each input drain tile:

| Input `t_st`         | Meaning                          | Output `t_st` | Why                                                                              |
| -------------------- | -------------------------------- | ------------- | -------------------------------------------------------------------------------- |
| `0`                  | no boundary                      | `0`           | nothing changes                                                                  |
| `1`                  | close K_log only                 | `0`           | K_log is gone; nothing to close                                                  |
| `2`                  | close K + N                      | `1`           | strip K, keep N                                                                  |
| `3`                  | close K + N + M                  | `2`           | strip K, keep N + M                                                              |
| `4` (end of stream)  | close K + N + M + batch          | `4`           | batch closure also closes the K_outer=1 singleton; output `t_st` stays at max    |

The "`> eff` ⇒ preserve" branch is what makes the `4 → 4` case work: at
end-of-stream, the K_outer=1 singleton coincides with the batch boundary, so
the drained flit's `t_st` stays at the maximum value.

---

## 7. Operator catalog (status)

Audited as of this writing — see `T_ST_OPERATOR_AUDIT.md` for the per-operator
breakdown of what's correct, what's potentially wrong, and what's
out-of-scope-but-suspicious.
