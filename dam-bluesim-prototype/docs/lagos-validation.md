# Lagos DAM benchmark

For the subsequent controlled physical-core/SMT comparison and CPU accounting,
see the [16×16 bottleneck diagnosis](lagos-bottleneck.md).

All 15 runs passed on 2026-09-09. Lagos has four Intel Xeon E7-8890 v3 sockets,
72 physical cores, 144 SMT threads, and approximately 1 TiB RAM. All CPUs were
available to the unrestricted runs. No monolithic simulations were built or run.

The same small `tiny_linear_chiplet_row` workload (K=64, N=16) and prepared hex
inputs used on the Mac ran through the DAM `fabric` backend with `GRID_N=1`,
credits/period 1/1, depth-20 channels and 256-cycle completion epochs. The Linux
node was built once at `-O0` and reused unchanged across every mesh and affinity
setting. The DAM driver used a release build.

## Results

| Mesh | Workers | Simulated cycles | Mac wall time | Lagos median | Mac / Lagos |
| --- | ---: | ---: | ---: | ---: | ---: |
| 4×4 | 16 | 1,024 | 7.56 s | 4.97 s | 1.52× |
| 8×8 | 64 | 1,024 | 29.05 s | 7.56 s | 3.84× |
| 12×12 | 144 | 1,536 | 99.87 s | 19.80 s | 5.04× |
| 16×16 | 256 | 2,560 | 267.25 s | 45.27 s | 5.90× |

Lagos values are medians of three runs per configuration. Mac values are the
previous single-run measurements on the 10-core M1 Pro. Timing is the DAM report
interval including initialization and worker completion, excluding compilation,
placement and validation. These runs used identical simulated-cycle counts at
both hosts. Most chiplets are idle with this small workload, so these results
measure simulator capacity and throughput, not fully loaded application scaling.

## Controlled CPU-availability comparison

On Lagos, the same 8×8 model and workload took **29.93 s** with CPU affinity
`0-9` (ten distinct physical cores on socket 0), versus **7.56 s** with all 144
logical CPUs available: **3.96× faster**. Each result is a three-run median.
The three restricted runs took 29.934, 29.951 and 29.887 s; unrestricted runs took
7.419, 7.759 and 7.560 s. Average active-span Bluesim worker CPU occupancy was
about 9.5 logical CPUs restricted and 49 unrestricted.

This directly demonstrates a benefit from additional CPU availability on this
machine. The unrestricted configuration also changes NUMA placement and enables
SMT; it does not isolate the contribution of physical cores, SMT and topology.
Cross-machine speedups additionally include ISA, per-core speed, compiler and OS
differences. Lagos used BSC 2025.01.1 and GCC 10.5; the earlier Mac used BSC
2025.07 and Clang. Rust 1.88.0 was installed alongside the existing remote Rust
toolchain because the locked dependencies require at least 1.88. The default
Rust toolchain was not changed.

## Validation and retained artifacts

Every run generated a fresh `23.hex` after the runner omitted the existing output
from its input copy. Each output matched SHA-256
`c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96`, the locally
validated numeric result. Every worker had a distinct PID, acknowledged its
runtime location, received all 23 instructions, and reached the common completion
epoch. Repeated logical-cycle summaries matched, merged logs contained no failure
markers, and binary hashes were unchanged. The 12 existing Rust unit tests passed
on Linux. The benchmark workers had all exited at the final check.

Remote snapshot and cache: `/home/hossfeld/dam-bench-20260909/`.
Full per-run logs, data and reports:
`/home/hossfeld/dam-bench-20260909/results/lagos-tbgt3904/`.
The existing `~/elasticy-integrated` checkout was not modified.

Local evidence: [benchmark JSON](lagos-benchmark.json), including raw samples,
CPU topology, model metadata and artifact hashes. The reusable
[benchmark runner](lagos_benchmark.py) checks fresh outputs and process cleanup.

## Rerun on Lagos

After SSH authentication, from the isolated snapshot directory:

```sh
cd /home/hossfeld/dam-bench-20260909
export PATH=/home/hossfeld/bsc-2025.01.1-debian-12.9/bin:$PATH
python3 -u lagos_benchmark.py --repeats 3 --ten-core-check
```

This reuses the cached Linux model and creates a new results directory. The
Bluespec directory must remain on PATH because its generated launcher invokes
`bluetcl`. The prepared placement and hex inputs were transferred from the Mac;
these measurements run the remote simulator directly rather than rerunning the
compiler/placement stages on Lagos.
