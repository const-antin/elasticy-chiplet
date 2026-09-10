# Verification — 2026-09-09

Environment: macOS arm64, Bluespec Compiler 2025.07. DAM base:
`8771934ce6074bea0d8d901cf787aae8983ae42e`.

- `cargo build --release --offline`: passed.
- `cargo fmt --check`: passed.
- `python3 -m unittest discover -s tests -v`: 4 tests passed.
- DAM OS-thread suite: 14 unit + 4 channel integration + 1 error-propagation
  + 1 documentation test passed (20 total). Upstream compiler warnings remain.
- Three compositions match all 128 sink values/cycles and 768 boundary
  enqueue/dequeue events each against monolithic BSV references.
- Both worker artifacts retain identical SHA-256 hashes and modification times
  across runtime recomposition, including two instances of the same model.
- Clean local clone + patch application + repeated setup: passed.
- Independent review's timing-test finding was addressed with boundary traces;
  scoped re-review passed.

## Measured execution

Two DAM contexts each run 20,000,000 actual Bluesim cycles:

- Combined worker CPU seconds / elapsed wall second: **1.994**.
- Worker execution overlap: **0.552 seconds**.
- Sequential execution time / concurrent execution time: **2.033×**.

These measurements exclude startup and concern independent workloads. They prove
concurrent CPU execution through DAM-controlled Bluesim processes. They do not
claim a coupled-pipeline speedup. The 1,600-cycle connected toy demos took about
0.14–0.16 seconds in this run and remain dominated by pipe communication.

Rerun `python3 run_demo.py` for current-machine reports in `results/`.

## Fork publication

The readiness change is published in `const-antin/DAM-RS`, branch
`enqueue-readiness`, commit `73e2b10793e45921829f959a700e73cc8118b03e`.
Before publication, the OS-thread suite passed all 20 tests, and the four
readiness tests also passed with `os-threads,unbounded-channels`.
The prototype now pins this commit instead of applying a local patch.
A fresh GitHub clone, repeated setup, clean checkout verification, and refusal
to reset a checkout at another revision all passed. The DAM checkout is clean;
the parent prototype's setup/documentation edits await its integration commit.
