# Ragged-padding mask (GH #3) — parked work, 2026-08-25

Rolled back to the inert-mask layer. Everything here is preserved because the
*plumbing* is done and correct; only the synchronization is unsolved.

## Files
- `flashattn_partition_mask.py`  — final attempt: control-flow split
  (FilterLastTile -> FlatPartition -> MaskCol on the ragged branch -> FlatReassemble).
  Graph builds, places, got furthest of any variant (activity to CC 5118).
  DEADLOCK at 10120.
- `flashattn_maskcol_counter.py`  — MaskCol + FlatmapCounter index arithmetic.
  DEADLOCK ~9000.
- `static_parallel_with_mask_groups.py`, `dynamic_combined_with_mask_colors.py`
  — the group_id_mask / group_id_meta threading and BUILD_STATIC_META colors.

## THE BLOCKER, stated precisely
A mask needs one value per KV tile that DIFFERS on the last tile of each request
(only that tile is part padding). Getting a per-tile-varying value that also
advances in lockstep with `qkt` is the unsolved part:

| mechanism                        | varies per tile | coupled to qkt | result |
|----------------------------------|-----------------|----------------|--------|
| RepeatRef(x, ref=qkt)            | NO (constant)   | YES            | runs, but over-masks every earlier tile |
| FlatmapCounter                   | YES             | NO             | deadlock ~9000 (x5 variants) |
| FilterLastTile + FlatPartition   | YES             | NO             | deadlock 10120 |
| Scan over qkt's axis             | YES             | YES            | NOT TRIED - see cost below |

`BinaryMap` does not couple its inputs, and neither does `FlatPartition`'s
control: matching tile counts is NOT enough to keep two independently-generated
ragged streams advancing together.

## Why the Scan was not taken
It is the only operator that is both stateful and driven by its input stream, so
it would work. But its state is a scalar, so S = 1 context, which we measured at
27% utilization vs 100% at S>=4 -- and because the mask gates `qkt` through the
multiply, that throttles the whole cascade ~3.7x. Scalar state cannot be folded
into more contexts, so this is not fixable by interleaving.

## The real fix (hardware)
Tiles carrying their own valid extent, honored by the reductions
(RowWiseMax / RowWiseSum / P@V). Masking is needed ONLY because those three
reductions mix lanes; element-wise ops never contaminate real positions.
`SetOffset` already attaches an offset to the K and V tiles -- it just does not
propagate through the matmul or get honored by the reductions. A lane-index
compare opcode does NOT help: mask generation was never the bottleneck.

## Cost of shipping without it
~510 junk slots of 27,104 KV positions (1.9%) in aggregate, concentrated in the
last tile of each request: ~3% denominator error at 1000 tokens, ~28% at 100,
~2x at 33. Timing-wise the layer omits ~8 nodes and one stream.

## Kept in the tree (all correct, all tested, none of them the blocker)
- `MaskCol` end-to-end: proto x2 (field 31), map_fn, emitter, hwsim parser arm
- U64 `Sub`/`Mul`/`AddConstant` lowering arms
- `HwSimCounter.bsv`: `&&&` operand order fix (pattern must precede the Bool
  guard, or the dynamic-max decode silently never runs -> max=0 -> emits nothing)
- `ReconfigurableMetaUnit.bsv`: `counter.recv` datain + accept wiring (the
  counter's input port did not exist; Tag_Counter is a pure source)
- `Configs.bsv`: `Tag_FlatMapCounter` routing case
- Tests: `test/SCU/Operators/FlatMapCounterTest.bsv`,
  `test/SCU/elements/ReconfigurableMetaUnitFlatMapCounterTest.bsv` (both pass;
  the pre-existing `mkCounterTest` does not even compile)
