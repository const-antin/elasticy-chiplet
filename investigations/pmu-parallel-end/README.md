# Parallel PMU standalone End after final matrix retirement

A delayed standalone End arrives after all 16 payload tiles have retired. The old implementation sends the reference End but never sends the data End. Reordering means the last physical store can retire before the final logical output; retirement must follow the final repeat of the whole matrix.

## Reproduce

Requirements: BSC and bluetcl on PATH, C/C++ compiler, make, Python 3.10+. Initialize `elasticy/bsc-contrib` if absent. Run on a Linux simulation host.

```sh
python3 elasticy/test/run_pmu_parallel_end_retirement.py --build-root /tmp/pmu-end-fixed
```

Expected: `PASS: 128 parallel End retirement cases`. The sweep covers both ordering directions, one/two matrices, one/two repeats, periodic output backpressure, and eight End delays including 512 cycles. It checks payload count and exactly one ordered data End and reference End. It does not check numerical arithmetic or every stop-token field.

To reproduce the old failure, use a disposable checkout of this PR, reverse only the fix, and rerun with a fresh build directory:

```sh
git apply -R investigations/pmu-parallel-end/fix.patch
python3 elasticy/test/run_pmu_parallel_end_retirement.py --build-root /tmp/pmu-end-original
```

Expected: the runner rejects `FAIL: End retirement timeout ... data_end=0 ref_end=1 ... out_count=16`. Bluesim may exit zero after a failing `$finish(1)`, so the runner checks printed verdicts as well as the exit code.

## Captured evidence and limits

`evidence/` includes the actual original failure, fixed 512-cycle-delay run, complete 128-case sweep summary, and checksums. These native measurements were taken on the integration source revision identified in provenance.json. The main-based patch applied cleanly; a fresh native rerun of this exact review branch is pending. No claim of a completed final performance suite or numerical hardware validation is made.

The analogous nonparallel simultaneous-End race was already fixed in PR #59. This report covers parallel matrix retirement and later standalone closure.
