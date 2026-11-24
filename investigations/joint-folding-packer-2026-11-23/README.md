# Joint folding packer checkpoint

This directory preserves the exact experimental compiler sources used by the
Lagos `folding-fullgraph-n5-v4` run on 2026-11-23. It is an opt-in **packing
probe**, not an accepted production placement/encoding path or a DAM result.
The production default has not been changed by this checkpoint.

The implementation grows a folding window over compiler-annotated phases,
materializes boundary PMUs before packing, and retains complete occupied hosts
for values that survive later reconfiguration. Each extension starts from the
last committed graph, so temporary boundaries disappear when internalized.
It checks measured stream bounds against the 1024-tile PMU limit and prefers
ordinary PMUs for new boundaries, with an MMU fallback.

Two integration corrections are included:

- Recognize IO FIFO producer replacement only when recorded by the insertion
  pass, with a single data input/output, no explicit replay, and the exact
  original upstream producer from the measured trace. Preserve the counts on
  both sides; unrelated stale trace producers still fail.
- Pin IO-template groups only when they contain an actual IO operator. Preserve
  the reader/FIFO host, but allow metadata/memory-only groups that previously
  occupied spare IO sites to be repacked.

## Validation at checkpoint

The earlier joint-folding candidate passed 14 targeted tests. The current
IO-host regression test also passed. Both prior full-graph cases passed native
packing and FIFO provenance but failed the joint attention window with resource
overflow 4. After the IO-host correction, BS1 `attention_scan` (window `4..5`)
passed with the ordinary-PMU policy. The complete BS1/BS8 v4 run was still in
progress when this checkpoint was made. See `validation.json` and `evidence/`.

No full N5 fit, physical placement, routing, numerical correctness or measured
DAM performance is claimed. Physical placement/encoding must still preserve
the accepted host lifetimes; this probe stops before those stages.

## Restore and run

`overlay/` contains the exact seven source files, including the PNR entry hook.
`joint-folding.patch` contains their delta against the development source tree.
The tree also had other pre-existing compiler changes: **a clean checkout of the
recorded HEAD alone is not the complete tested baseline**. `manifest.json`
records each touched file's exact pre/post hashes. The application helper rejects
a mismatching baseline before writing anything and accepts an already-applied
overlay. It does not reconstruct unrelated compiler dependencies.

```sh
python3 apply_overlay.py /path/to/matching/source-tree
python3 apply_overlay.py /path/to/matching/source-tree --apply
```

Build `hwsim` using the existing development environment. The Lagos compiler
used `--release --no-default-features --features dot,dfsim-coroutines`.
Run the `folding_search::tests`, `folding_graph::tests`, `folding_backend::tests`,
`folding_probe::tests`, and annealer `folding_window_` tests. Exact dataflow
traffic and the required FIFO-reader manifest are inputs to the full-graph run.
Set `HWSIM_JOINT_PACKING_PROBE=1` to select the probe; it writes
`joint-packing-result.json` and exits before physical placement.

Keep all export paths local to the execution host. Remove manual capacity
reservation overrides for the joint search; concrete live hosts supply the
reservations. Do not reuse this checkpoint's partial evidence as a final result.
