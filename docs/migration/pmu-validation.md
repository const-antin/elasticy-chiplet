# Focused PMU validation

All four focused Bluesim tests passed on 2026-09-14 in the consolidated `elasticy` tree. Each `make lightning` exited 0 and emitted the expected PASS/PASSED marker; full logs were checked for FAIL/FAILED/FATAL/TIMEOUT and compiler error markers, with none found. Compilation emitted scheduling warnings. No toolchain blockers occurred.

| Top module | Runtime evidence | Wall time |
| --- | --- | --- |
| `mkPMURemoteChainTerminationTest` | `PASS: remote chain terminals, outputs=4 reuse/backpressure=0` | 330.2 s |
| `mkPMURemoteChainReuseTest` | `PASS: remote chain terminals, outputs=6 reuse/backpressure=1` | 237.4 s |
| `mkPMUReadIssueIntervalTest` | `PASSED: 511 back-to-back beats; read II reaches 1.`; 512/512 tiles, cycles 776–1287, gap=2 and gap>=3 counts both 0 | 294.2 s |
| `mkPMUInternalLoopSharedDataPortTest` | `PASS: token retirement repeats=4 backpressure=1 outputs=512 and end, internal_port=0`; sent=128, output=512, mismatches=0 | 234.4 s |

The other three tests do not print a cycle summary. Wall times include compilation, linking, and simulation.

## Commands and logs

Run from `elasticy/`:

```sh
make lightning TOPFILE=test/PMUShortChunkTest.bsv TOPMODULE=mkPMUInternalLoopSharedDataPortTest BUILD_ROOT=/private/tmp/pmu-validation-20260914/mkPMUInternalLoopSharedDataPortTest NPROC=4
make lightning TOPFILE=test/PMUReadIssueIntervalTest.bsv TOPMODULE=mkPMUReadIssueIntervalTest BUILD_ROOT=/private/tmp/pmu-validation-20260914/mkPMUReadIssueIntervalTest NPROC=4
make lightning TOPFILE=test/SMU/PMURemoteChainTerminationTest.bsv TOPMODULE=mkPMURemoteChainReuseTest BUILD_ROOT=/private/tmp/pmu-validation-20260914/mkPMURemoteChainReuseTest NPROC=4
make lightning TOPFILE=test/SMU/PMURemoteChainTerminationTest.bsv TOPMODULE=mkPMURemoteChainTerminationTest BUILD_ROOT=/private/tmp/pmu-validation-20260914/mkPMURemoteChainTerminationTest NPROC=4
```

Full local logs (temporary artifacts, not committed):

- `/private/tmp/pmu-validation-20260914/mkPMUInternalLoopSharedDataPortTest.log`
- `/private/tmp/pmu-validation-20260914/mkPMUReadIssueIntervalTest.log`
- `/private/tmp/pmu-validation-20260914/mkPMURemoteChainReuseTest.log`
- `/private/tmp/pmu-validation-20260914/mkPMURemoteChainTerminationTest.log`

Builds ran sequentially with NPROC=4, private build roots, and separate module binaries. The latter three Bluesim build directories were symlinked to the first build directory to reuse dependency artifacts; no other agent shared that directory. The installed `bsc` was `/Users/konstantinhossfeld/bluespec_compiler/bin/bsc`, with initialized bsc-contrib.

This validates only these focused PMU behaviors. It does not establish full regression, complete-system correctness, synthesis, timing closure, or FlashAttention numerical correctness. No RTL or test source was modified by this validation task.
