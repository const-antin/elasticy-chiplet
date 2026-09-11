# Nested multihot expert-group boundaries

This regression instantiates `mkReconfigurableMetaUnit`, the production wrapper around `UnifiedMeta` used by the shared simulator. It mirrors the DFSIM tests in `hwsim/src/hwsim/hwsim-df/operators/reassemble.rs`, particularly `multihot_tree_preserves_experts_and_one_group_boundary` and `nested_reassembly_does_not_accumulate_stop_rank_bias`.

Three distinct experts, selected by bits 0, 1, and 59, are merged through two levels. Bits 0 and 1 share a subtree. The first expert includes a non-boundary flit. Only the last expert closes the selector group; child stop ranks must be capped before the parent applies its boundary. A second one-hot selector exercises a zero stop increment. The test also includes foreign bits at both leaves, terminal End, and an optional throttled output consumer.

Before the fix, the first expert boundary emerges at rank 7 instead of rank 2. The fix matches DFSIM: cap boundaries at `hold_rank` and add the selector increment only for the last local selected expert.

```sh
make b_compile b_link TOPFILE=test/ReassembleGroupBoundaryTest.bsv TOPMODULE=mkReassembleGroupBoundaryTest \
  'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=1' \
  B_SIM_BUILD_DIR=build/unified-gather-group BIN_DIR=build/unified-gather-group/bin
build/unified-gather-group/bin/mkReassembleGroupBoundaryTest_b_sim
build/unified-gather-group/bin/mkReassembleGroupBoundaryTest_b_sim +backpressure
```

Both runs must print PASS and no FAIL. Check output text because Bluesim can exit zero after `$finish(1)`.

