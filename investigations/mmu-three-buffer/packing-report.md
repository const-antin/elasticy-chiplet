# GEMM-first packing and lowering

The par=1 GEMM downtiler now encodes fully static operand token replays (counts 1 through 255) in each operand Bufferize controller, with a same-channel internal token loop. Dynamic or oversized repeat graphs retain the existing explicit operators. Existing codegen emits physical stop-level promotion for count one as well as larger repeats.

Packing discovers each Matmul's two immediate Bufferize producers, its Accum successor, and that Accum's output Bufferize. It seeds complete cores atomically only when the existing template layout, context, ownership, convexity, and live-lane checks accept them. Annealing preserves those cores while optimizing surrounding operators. Incomplete or illegal cores continue through ordinary packing. Whole-graph assignment and port validation remain enabled.

Validation:

- Release pnr build passed with CARGO_NET_OFFLINE=true.
- New actual-lowering regression passes for 16, 32, and 64 logical tiles, with both zero and 1000 search proposals. It checks all five slots, three PMU configs, one CU config, one MMU config, and operand repeat counts 1/2/4 with disabled physical token ports and physical stop-level promotion.
- Entire hwsim::passes::packed_packing test suite passed; see /tmp/mmu-packing-tests.log.
- Pilot PNR completed successfully with the monolithic-n4-4x4 design; /tmp/mmu-packing-pilot/graph_packing.txt contains 16 full [PMU, PMU, Matmul, ElementWise, PMU] groups. Generated operand repeat counts are 2. Outputs and log are in /tmp/mmu-packing-pilot and /tmp/mmu-packing-pilot.log.

No additional Meta/CU slots were necessary. Runtime numeric correctness and full 1024 workload verification belong to the integration run; these compiler checks do not establish them. The output accumulation PMU retains its existing explicit token routing (repeat_count=0), unlike operand replay PMUs.

## Sweep provenance follow-up

`sweep.py` no longer reuses completed results by tiling-directory name. Each execution invalidates the old manifest first, records its compiler/design/source hashes and effective HWSIM/DAM/MMU settings before compiling, and hashes its protobuf and generated configuration before launching hardware. After a successful launch it requires exactly one newly created DAM run directory and binds that run's report, runtime configuration, completion log, instruction artifact and merged hardware log by SHA256. Interrupted launches leave an unfinished manifest and cannot collect an earlier report.

Collection checks requested size/tiles, completed state, every bound artifact hash, the runtime instruction path, and current design consistency. It uses the recorded producer identity and actual runtime node model paths/cache keys. Historical runs without a production manifest are intentionally rejected.

Validation: Python syntax compilation passed. Temporary fixture checks accepted a valid bound manifest and rejected (1) requested size 1024 against a size128 manifest, (2) changed packed configs, (3) an overwritten merged hardware log, and (4) a hardware-pending interrupted invocation. No hardware was launched for this follow-up.
