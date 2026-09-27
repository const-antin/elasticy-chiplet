# DFlash phase-boundary volume audit

Exact graph SHA256: 56419ae66f00d4e52a35c2aa3d7635b2104886252549eadb7a4a484d081af7e2. Strict lowered DFSIM completed at 161152 cycles, exit0, zero traced errors, 2,998,514 traced sends. `channel-counts.json` records command, binary/input hashes and all count/stop histograms; `df-graph.json` maps graph edges to DAM channel ids.

The 17 inserted barriers in `dflash-closure-normalized2/pnr-boundary-probe` receive:

| Barrier groups | Tiles each | Physical sets each |
|---|---:|---:|
|205,206,207,210,214,215,216,217|160|20|
|208,209,211,212|320|40|
|213|256|32|
|218–221|152|19|

Every channel sends exactly one End. All incoming stops are below rank15, so each barrier contains one whole-stream chunk; the required physical storage is ceil(tiles/8), at most40 of128 on-chip sets. No repeated-output volume is omitted from these measured channel counts.

Cross-run stability: source labels for the first13 barrier inputs match the placement DOT exactly. The final4 symmetric MLP shard Bufferize nodes permute only their IR operator id (279–282); input/output channel ids, modes and shapes are identical and all4 measured volumes equal152. Thus this permutation cannot change the capacity verdict. Full DOT identity is not claimed.

The compiler's general inserted-barrier inference remains a lower bound and accepts unknown volumes by default. This audit proves the selected DFlash barriers, not arbitrary graphs or all future placements.

Hardware audit: all six adopted runtime classes from `/tmp/dflash-boundary-replay/runtime-config.json` retain integration source identities for the PMU tail/core, SynthPMU, RMU, neighbor interconnect, Parameters, routing types, System, topology and emitter. Experimental BSV_PMU/PMUTypes differ only in pure-function noinline sharing/routing mux optimization. Runtime copies contain generated-C++ diagnostic instrumentation, so their executable/library hashes are recorded rather than asserted equal to pristine production. `hardware-source-audit.json` records the comparison.

## Reproduction

From the experimental worktree, run `python3.11 investigations/new-models/tools/count_df_channel_traffic.py artifacts/parallelize-flattening/dflash-closure-normalized2/layer.pb /tmp/dflash-count-audit`. The helper streams trace records into per-channel counts without retaining a huge raw trace. Run sequentially with other Symbolica users. Check exit status and absence of trace errors, then resolve `graph_edge` through `df-graph.json` to `dam_ch`.

`phase-boundary-volume-audit.json` contains all17 measured barrier inputs, exact PB/compiler hashes, the6 runtime classes and required source hashes. It also records the6 original production binaries planned for Mamba; all required source hashes match the same integration correctness sources. These are provenance checks, not a claim of full-model hardware completion.

The #80 fix is commit `143b3525d1854527d73b1768c806a6792b75cd59`, an ancestor of this checkout. The cached PMU source matches the integration source containing the `rg_pt_tail_sent` preview/resolve protocol, so the tail payload can be emitted before its next link is known. Experimental changes to that source only share a pure priority encoder; routing differences only share the existing deterministic function.

Mamba final placement `closure-normalized/pnr-boundary-direct-200k` now passes full placement/codegen. All17 emitted rank15 configurations297–313 match the17 strict traced cuts exactly: four48-tile streams, eleven96-tile streams, two1-tile streams, each with oneEnd and all stops below15. Every barrier is non-passthrough with identity count1/promotesFalse. They need respectively6,12,1 physicalsets, at most12/128. This establishes boundary capacity and cache provenance; hardware end-to-end completion remains a separate gate.
