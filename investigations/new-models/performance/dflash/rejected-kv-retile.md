# Rejected K/V projection output retile trial

The opt-in trial replaced each K/V lane's two selector GEMMs with an ordered
merge of separate context and draft GEMM results, followed by column retile.
It kept the selected Q4/KV4/OW2 model and published defaults unchanged. The
trial was removed from source after it failed strict lowered simulation.

## Evidence

- Exact generated graph: `/tmp/dflash-q4kv4-ow2-retile/layer.pb`, SHA-256
  `6d1eb6e353362f460ec85d5601d370a8b1f3aa0debe0ccd3f5b4f0cd0f75b333`.
- Native numerical run: `/tmp/dflash-q4kv4-ow2-retile/results.json`, all
  checkpoints passed, including every Q/K/V head and final output. Its native
  timing heuristic was 165,266 cycles, compared with 164,743 for the selected
  OW2 mapping. These are not hardware measurements.
- Strict real-reader lowered simulation:
  `/tmp/dflash-q4kv4-ow2-retile-strict.log`. It repeatedly reported
  `TiledReshape: invalid grid (4, 15, 0) for 5x8` starting at line 868 and
  reached the 120-second deadline without completing.

The context projection produces a 128×64 tile and the draft projection a
128×16 tile. The trial sent both through `StaticReassemble`, `Reshape`, and
`Accum(RetileCol)` to form a 128×80 tile. The native model accepts these
different widths; the current physical lowering expects a uniform grid along
this stream path and rejects the resulting reshape. No packing or hardware
replay was attempted for this invalid graph. The selected OW2 mapping still
uses the validated selector path.
