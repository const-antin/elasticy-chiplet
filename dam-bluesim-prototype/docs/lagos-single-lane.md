# Lagos single-lane fabric experiment

Status: complete. The single-lane prototype is 1.1248x faster in median fabric cycles/s on the tested workload.

Remote experiment: `/home/hossfeld/dam-bench-20260909/results/single-lane-n2-1l3xfyrm`.
Baseline: the measured one-bit, two-lane snapshot `results/scalar1-n2-pzrgahc9`.

The change removes lane 1's FIFO banks, arbiters, output handshakes, and mesh connections from data and credit routers. All source ports enter the surviving lane; flowLane and the source-parity restriction are removed. Four virtual channels, existing VC arbitration, control-response handling, and end-to-end credit logic remain. The unused aggregate WideVCFlit type is removed. Existing lane-0/a interface names are retained for the surviving lane.

Each router has 20 input FIFOs (4 directions x 4 VCs + 4 external ports), down from 36. Generated C++ headers confirm the second bank is absent. GRID_N=2 boundary channels fall from 88 to 44; the 8x8 DAM mesh has 2464 directed channels instead of 4928, including data and credits. All DAM channels remain depth 20. The bridge, model metadata, node wrapper, and Rust geometry/side-port mapping agree on the reduced count.

Validation: all 13 Rust release tests pass, including unique bidirectional channel mapping, the new 44-channel geometry/side-port test, and existing bandwidth tests. The final standalone test uses the exact synthesized router, matching the fabric's -aggressive-conditions setting. The old router fails the single-lane odd-source requirement (`lane-test-9yyl57tt`); the new router delivers eight flits in order under intermittent backpressure (`lane-test-t60r0dz7`). Earlier harness runs had missing compiler settings and a watchdog-induced scheduling conflict; those were corrected and are not treated as design failures or validation evidence.

The generated schedule fell below the old 500000-line splitting threshold. Its serial compilation was stopped, and completed hardware objects were retained. The incremental finish script explicitly requests 144 schedule parts, like the baseline setting; the splitter finds 135 safe parts for this model. Replay now forces splitting in both build helpers. All generated C++ uses Clang O2. The incremental link uses the same prebuilt BSC runtime libraries. No simulation timing is taken during compilation.

The completed speed comparison uses three alternating pairs of 8x8 GRID_N=2 fabrics on CPUs 0–71 (72 physical cores, no SMT). Both use one-bit scalars, identical encoded instructions and input files, and bandwidth credits/period 1/1. The baseline driver and model are preserved. The comparison checks complete workload execution, numerical output equality between lane counts, initialization of every worker, output presence, channel count, and stable artifact hashes. It reports wall time, fabric cycles/s, logical completion cycles, transfers, and worker CPU time.

Files: `lagos-single-lane.patch`, `single_lane_transform.py`, `lagos_single_lane.py`, `lagos_finish_single_lane.py`, `SingleLaneTest.bsv`, `lagos_lane_test.py`, and `lagos_lane_benchmark.py`. The scripts run from the retained Lagos snapshot root. The source changes are isolated from the active local hardware tree and earlier cached binaries.

## Results

Medians of three alternating runs per mode, both with one-bit scalars and Clang O2 on 72 physical cores:

| Physical lanes per direction | Fabric cycles/s | Wall seconds | Sum worker CPU seconds | Maximum worker CPU seconds |
| --- | ---: | ---: | ---: | ---: |
| 2 | 89.197 | 11.480 | 562.373 | 9.408 |
| 1 | 100.329 | 10.206 | 497.854 | 8.388 |

Throughput improves 12.48%; wall time falls 11.10%; summed worker CPU falls 11.47%. All three pairs improve (8.2%, 12.5%, 19.0%). Three pairs do not establish a formal confidence interval.

All six runs advance 1024 fabric cycles, start at 513, finish the workload at 872, and record 42 boundary transfers. All produce the same one-bit output SHA-256: `4c8db3d0d3cae3bde7d4d8111e62e01fab522e91ffc7ceb14c7cde34a8db08f0`. Completion, per-node initialization and instruction loading, distinct worker PIDs, 20 quiet cycles, and artifact hash stability pass. Generated data and credit router headers both contain exactly 20 input FIFOs and no second mesh output or FIFO bank. No simulation/build processes remain.

A first launch failed before simulation because the copied shell launcher carried the old model creation timestamp. The finish script now reads the generated model's timestamp and writes the matching launcher check; this does not bypass the check. Both the failed launch and its preceding baseline run are excluded from the reported comparison. Successful runs are under `benchmark/`; full measurements and artifact hashes are in `lagos-single-lane.json`.

These results use the same short tiny-linear workload as earlier measurements, with most chiplets idle. Removing the second lane halves peak per-direction mesh-link bandwidth as well as reducing buffering. This workload's completion cycle did not change; that does not establish unchanged hardware performance for other traffic patterns. Numerical behavior was held constant between the two lane configurations.
