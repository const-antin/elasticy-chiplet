# DFlash phase boundary absorption correction

The stalled replay had a physical wait cycle MMU(7,5) SID0 → group102 →104 →107 →110 → MMU(7,5) SID1. Its logical graph can remain acyclic: SID1 cannot run until SID0 retires. Existing buffer102 was incorrectly certified as sufficient merely because the path entered a non-passthrough PMU.

## Exact original mapping

Original config102 / group102 contains nodes268,270,276,278. Bufferize id514 consumes channel765, rank2, size_hint40, repeat4, storage_limitNone (codegen5). Its output shape [1,1,8,4,5,8] represents1280 output tiles. Eight40-tile input chunks are repeated4 times. The upstream node263/id146 metadata reports only[1,1,5,8], demonstrating why metadata alone cannot certify full materialization.

Group85 is in kv_projection; group102 is reserved in q_projection; groups104/107/110/114 are in attention. The old backward predicate accepts every non-passthrough Bufferize; the old forward predicate checks topology only. The phase DAG validates phase dependencies, not that a finite replay window can absorb an entire crossing independently of its downstream phase.

## Fix and provenance

Restores the historical correction from commits30614233 and3eb7c664: shared whole-stream hold predicate, separate topology check, classification diagnostics, regression cases. This same bug was previously fixed in experiment/qwen16-flatten-fix. It was absent from the active integration snapshot.

Extends that conservative correction to reuse an ordinary PMU when actual executable reader loop extents prove it holds exactly one full-stream chunk. The proof traces AddressReader.out_shape_tiled through Broadcast only; never uses NodeMeta.out_shape or crossing_volume_tiles. It checks static nonragged framing, closed internal reference loop, ordinary mode, matching size_hint, positive storage, checked arithmetic, and strictly less than on-chip tile capacity (allocator slack matches existing phase guard). Unsupported framing requires a proper inserted boundary.

Multi-chunk windows remain conservatively uncertified even if storage_limit is large: internal reference queues impose another bound. The eight-chunk hardware fixture passes but is not generalized into an unbounded safety contract. Additional queue-envelope work is separate.

## Tests

Existing compiled scalarwidth1/tile16 PMU used for bounded fixtures, without rebuilding the PMU or mutating production caches. Test holds output consumption until all320 inputtiles plusEnd have entered the unit:

- rank2/storage5/40tiles per chunk: BLOCKED at202 inputtiles (200 stored +2 in test inputFIFO).
- rank2/storage8: PASS320inputtiles,1280outputtiles plusEnd,2265cycles.
- rank3/storage1/320tiles per chunk: PASS320inputtiles,1280outputtiles plusEnd,2252cycles.

Fixtures check payload/count and completion, not complete stop-token trace equivalence. Rust phase tests13PASS,1previouslyignored; integration tests3PASS cover ordinary reuse, stale metadata, insufficient storage, contradictory sizehint, dynamic framing, unknown bounds, allocator slack, bypass lanes and actual release-on-End reservations.

Run the scripts against the existing frozen baseline cache paths recorded in run.py. They compile only small test tops and link against the cached PMU. Test logs and results.json are retained here. Full original logs remain /tmp/dflash-fold-buffer.

## Model rerun

Corrected strict/numerically validated model input is artifacts/parallelize-flattening/dflash-closure-normalized2/layer.pb. New boundary-proof PnR is running in its pnr-boundary-proof directory with HWSIM_DEBUG_CROSSINGS=1, packing seed2 /1M iterations and placement seed42 /10k annealing iterations. Full hardware completion is not yet established by this report.

### Successful bounded placement probe

A20k-packing/1k-annealing probe completed all7phases and code generation. It reused the proven ordinary rank3 full-stream PMU on context1→2 and inserted17proper rank15 boundaries elsewhere. See placement-probe.json for source/config hashes, full crossing classifications and phase resource counts. The original1M-packing run remains separate. This proves compiler placement/codegen success; hardware replay is still required.

### Hardware replay started

Runtime config /tmp/dflash-boundary-replay/runtime-config.json; logs run/chip_*.log; live monitor progress.json. Uses existing6native diagnostic node copies, scalar1/tile16, original2read/1write refill and original tensor-read/write mock flags. Native numerical and strictDFSIM validation remain separate. There are31tensor readers and0metadata readers; no control data is mocked. All critical diagnostic and production cache hashes were checked before launch.

First startup omitted the prior mock flags and failed atcycle247 because serialized native f32 words are not256bit hardware address images. Failed logs preserved in run-startup-format-failure. Restart restored original flags, then showed thousands of successful DATA_OUT events. Hardware completion remains pending. See hardware-launch.json for hashes/settings and reproducible runtime command.
