# Historical PMU reference and launch review

`pmu-historical-reference.json` extracts all30 planned points from `elasticy/membench_results/gh18/throughput-assessment/dam-2026-09-16-v2`: exact counts, first/last cycles, rates, execution cycles, payload status, source hashes and original provenance. No fresh simulations were run.

The archive matches documented scalar4, GRID_N=1, 4x4 chiplet DAM, mocked tensor reads/writes, IO(4,11) to PMU(5,11), modes, sizes and storage limits. Status records104/104 complete with no failures. Revision: fc268e3d099ead413d10fbbd2378f62897406432. Model SHA256: 235f5b222e5bfd1dd1a867639f3d3939b8539712550b238d7470dc9210e96b70. Driver SHA256: e9fdc7d7581617d12a4904ec7aeb36348fc1d77053edf9e9b8182dd55356077e.

This is reference-only, not a controlled synthesis-boundary baseline: transport-mode/host-optimization/token-loop settings are absent from archived provenance; none of the30 points has boundary_correctness. The saved runner hash is626763766a0174fbcd294439135869fac95b8d7806645814f97b7b159a55e24f, and the runner file is absent from the recorded revision tree, consistent with README-noted local source changes. Legacy transport is plausible but not independently established by these fields. Mocked identical zero tiles weaken payload checks. A new internal-loop sweep can differ for reasons beyond synthesis.

Archived save/read rates (flits/cycle) and execution cycles; exact endpoints for all30 points are in the JSON:

| Mode | Limit | N2 rate; cycles | N16 rate; cycles | N64 rate; cycles |
| --- | --- | --- | --- | --- |
| baseline | 2 | .441379/.481203;692 | 1.001957/1.000000;1085 | 1.000489/1.000000;2669 |
| baseline | 20 | .711111/.761905;643 | 1.001957/1.000000;1085 | 1.000489/1.000000;2669 |
| accum_chunk | 2 and20 | .520325/.258065;685 | .849088/.055459;1151 | .957009/.015496;2687 |
| accum_group | 2 and20 | .800000/.253968;629 | .843493/.233577;1170 | .949467/.261224;2774 |
| repeat | 2 and20 | .216216/.731429;887 | .277356/.955670;2694 | .287398/.988536;8886 |
| retile_l2b | 20 | .640000/.598131;692 | .866328/.882759;1387 | .901805/.892375;3870 |
| retile_b2l | 20 | .969697/.340426;757 | .992248/.806299;1428 | .982726/.906596;3820 |

Above-one rates retain count/(last-first); accumulation targets save throughput only. Keep varied nonzero focused tests as primary synthesis-boundary correctness evidence and use identical-source A/B timing to attribute regressions.

## Adapter launch

- UnixListener::bind in runtime/src/node_worker.rs:115-123 creates /tmp/dam-node-PID-ID.sock. Writable/tmp does not establish sandbox socket permission. If binding returns operation-not-permitted, rerun using standard reviewed require_escalated permission; do not bypass runtime validation. No socket probe or escalation was attempted here.
- Stop concurrent hardware edits before snapshotting. Recursive src copy includes SynthBSV_PMU, BSV_PMU and MemoryUnit changes and newtag. The copy is not atomic; required markers are only gross-staleness checks. The adapter verifies snapshot/live hash agreement after model build, but a small provenance race remains if files change immediately afterward. Preserve final model and snapshot hashes.
- The model and encoder use the same copied sources, O0 and explicit4x4 geometry. bsc-contrib is shared read-only. The Rust driver still builds from the live tree: avoid concurrent runtime edits and retain its hash. ensure_driver may require a pinned DAM dependency setup if uncached.
- Native compilation is limited to TWO jobs by default: adapter --build-jobs2 overrides upstream DAM_BUILD_JOBS=8 inside its ensure_model hook, after upstream assignment. backend.py:135 forwards it as build_node --jobs; build_node.py:206 sets BSC -parallel-sim-link accordingly. Encoder already has NPROC=2. --jobs only controls concurrent simulations. One mocked orchestration test passed, demonstrating upstream8 becomes2 alongside O0 and explicit4x4, without calling a compiler.
- Fresh snapshot uses its own model cache and cannot reuse the scalar1 GEMM binary. Diagnostic remains scalar4 chiplet, not scalar1 monolithic.

Read-only archive review complete; no model builds or simulations launched.
