# DAM/Bluesim performance experiments

The supported simulator is [`elasticy/sim/dam`](../elasticy/sim/dam/README.md).
Use `scripts/run_flow.py --elasticy-backend dam` for compilation, cached model
selection, distributed simulation and the usual analysis outputs. This directory
preserves the profiling tools, benchmark scripts, measurements and reports that
led to the integrated implementation; it is not a second simulator installation.

Start with:

- [Shared-meta results and full CPU decomposition](docs/lagos-shared-meta.md)
- [Single-lane results](docs/lagos-single-lane.md)
- [Scalar narrowing](docs/lagos-scalar-narrowing.md)
- [Amdahl analysis](docs/lagos-amdahl-n2.md)
- [Large-fabric validation](docs/large-fabric-validation.md)
- [Worker profiling findings](docs/lagos-worker-cpu-findings.md)

The `lagos_*.py` scripts retain the paths, snapshots and compiler choices of the
original experiments. Their `results/...` inputs refer to retained Lagos runs;
they are historical reproduction recipes, not portable CLI entry points. Raw
models, object files, DAM checkouts, build logs and profiler binaries are excluded.
JSON summaries include their artifact hashes and run provenance. Old patches are
archived evidence; do not apply them on top of the integrated source.

`worker_cpu_sampler.c` and its analysis helpers are Linux/x86-specific profiling
tools. Before collecting caller samples for another compiler/runtime, use
`verify_profile_abi.py` and inspect the ABI assumptions documented in the reports.
The supported portable scaling runner is `elasticy/sim/dam/benchmarks/scaling.py`.

Historical throughput results describe their recorded hardware/compiler commits,
not a fresh benchmark of the final integration branch. The one-bit runs test
simulation speed and can change numerical results relative to four-bit scalars.
The tiny-linear workload does not represent a fully occupied compute fabric.
