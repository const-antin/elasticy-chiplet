# tiny_linear reproduction case

Archived copy of the compiled `tiny_linear` graph used to reproduce the
**PMU s2 rank-3 accumulation** bug (ragged output shape + stall).

These files were copied from `../example/out/tiny_linear/hwsim/graph/` so the
repro survives regeneration/wiping of the `example/out` scratch directory.

- `PackedConfigs.bsv` — packed group configs, top module `mkPackedConfigsSmoke`.
- `PackedConfigs_shifted.bsv` — placement-shifted variant.
- `bluesim_channel_map.json` — edge/channel map for the graph.

The offending unit is **PMU s2** (`config_5`): a `Tag_Bufferize` with
`accum_rank = Valid 3`, fed input shape `[4, 4, 4, 1, 1]`. Accumulating at
rank 3 should collapse to `[4, 4, 1, 1]`, but the output comes out ragged and
the PMU stalls.

## Reproduce

Run from the repo root (`elasticy/`). This uses the live graph in
`../example/out/`; point `TOPFILE` at `test/tiny_linear/PackedConfigs.bsv`
instead if that scratch dir is gone.

```sh
make lightning TOPFILE=../example/out/tiny_linear/hwsim/graph/PackedConfigs.bsv TOPMODULE=mkPackedConfigsSmoke
make b_sim TOPFILE=src/System/ModernHeteroSystem.bsv TOPMODULE=mkModernHeteroSystemTest &> tmp.txt
```

Inspect `tmp.txt` for the PMU s2 output stream: the observed sequence is
`s0, s0, s0, s1, s0, s0, s0, s1, s0, s0, s0, s1, s0, s0, s0, s2, s0, s0, s0`,
implying a `[?, 4, 4]` shape, and the PMU stalls before completing.
