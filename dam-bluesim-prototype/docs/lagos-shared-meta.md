# Shared-meta full-fabric experiment on Lagos, 2026-09-09

The shared-meta PR makes this 8×8 GRID_N=2 DAM fabric **2.056× faster**:
median 97.76 → 201.04 regular fabric cycles/s,
with 50.22% less aggregate worker CPU.
This is not chiplet-cycles/s. Both models use the same ordinary shared-library
link mode. An initial comparison included `-Bsymbolic` on the new model only;
that build difference was identified through profiling, corrected, and all six
runs repeated. Initial evidence is retained in `lagos-shared-meta-symbolic.json`.

## Revisions and controlled setup

Hardware PR [elasticy #25](https://github.com/const-antin/elasticy/pull/25), pinned
at `b57d857df70df0d73d340edd332f24adb5126054`, applied to the previously measured
1-bit/single-lane source snapshot. The baseline hardware base is `7c9e364`, with
the already measured runtime-location, scalar-narrowing and single-lane prototype
changes. No unrelated IO address-stream PR is included.

Compiler companion [hwsim #6](https://github.com/stanford-ppl/hwsim/pull/6) is pinned
at `d0baf5c71833e916ec69b87f6008d4a07d59d135`. Its patch is retained and its migration
was checked against the workload. This tiny-linear workload contains none of the
operators moved from MU to CU (retile/append/extraction), so it needs no placement
change or full Rust compiler rerun. Its existing high-level `PackedConfigs.bsv`
was recompiled against the new hardware configuration unions; old instruction
hex was not reused for the new model. A general program using migrated operators
must use the compiler companion and be re-placed/re-encoded.

72 physical cores, no SMT (`taskset -c 0-71`); 64 independent worker processes;
8×8 chiplets, GRID_N=2; Clang14 O2, BSC2025.01.1; single physical mesh lane;
2464 directed DAM channels at depth20; bandwidth credits/period1/1; epoch256;
quiet20. Same input hex and short tiny-linear workload as the baseline. Most
chiplets are idle, so this is not a fully occupied steady-state kernel benchmark.

The new native MetaInstruction variant enlarges AnyGroupConfig from1271 to2003
bits. The isolated configuration-loading envelope was expanded1438→2048 bits
(45→64 host words). Internal VC data flits remain324 bits; the existing padded
data transport remains1086 bits/34 words. Generated `node_begin(...34u,64u,5u,6u)`
and encoder width reporting verified this separation. The same updated DAM driver
was used on both sides; it accepts the model-advertised configuration word count.

## Results

Three alternating pairs, six validated runs:

| Metric (median) | Legacy meta bank | Shared meta core |
|---|---:|---:|
| Fabric cycles/s | 97.7611 | 201.0362 |
| Wall time for1024 cycles | 10.4745s | 5.0936s |
| Aggregate worker CPU | 502.9525s | 250.3597s |
| Maximum worker CPU | 8.7126s | 4.1467s |

Legacy wall samples: 10.474516427, 10.77088376, 10.398232495s.
Shared wall samples: 5.234197905, 5.093610668, 5.080563791s.
Median wall reduction51.37%; aggregate CPU reduction50.22%.

All six: simulated1024, start513, global done872,42 boundary transfers,2464 DAM
channels,23 configurations per worker,64 unique initialized worker PIDs, quiet
termination, no merged-log errors, unchanged model/driver hashes. All output SHA:
`4c8db3d0d3cae3bde7d4d8111e62e01fab522e91ffc7ceb14c7cde34a8db08f0`.

The complete fabric elaborated and linked. The PR's shared-core storage audit
passed. The updated driver passed all13 Rust tests. Compilation used72 jobs and
133 safe schedule parts. The final serial compile was the large VC-interconnect
C++ translation unit. Separate debug objects used later for profiling do not
replace or relink the measured binary.

This result includes CU additions/migrations and configuration changes in the
whole hardware PR; it is not a standalone-MU-only speedup. The50% CPU reduction
can exceed the earlier48% *identified* meta share because that attribution was
partial, and the PR also changes other code and the model's working set. Do not
interpret the earlier partial attribution as a complete Amdahl upper bound.

## Evidence and replay

Remote experiment:
`/home/hossfeld/dam-bench-20260909/results/shared-meta-n2-6eimcomr`.
New node.so SHA:
`4f2d1d43aec55d133927690feaede22cf0290208e40d33d228aa3f3ea74bbb78`.
Local six-run evidence: `lagos-shared-meta.json`.

Build scripts: `lagos_shared_meta.py`, `lagos_shared_meta_protocol.py`.
Encode using `lagos_scalar_benchmark.py <experiment> --encode-only`.
Run `lagos_shared_meta_link.py <experiment>` to match legacy link flags before
comparing with `lagos_shared_meta_benchmark.py <experiment>`.
Pinned patches: `lagos-shared-meta-pr25.patch`, `lagos-shared-meta-hwsim-pr6.patch`.
These scripts operate from the retained Lagos snapshot root and preserve the old
model. Active local production hardware/defaults were not changed.

The detailed investigation of the former28% CPU remainder is in
`lagos-single-lane-cpu-findings.md`, with raw/aggregated companion JSON files.

## Matched-link CPU attribution

The final new-model profile is `results/worker-cpu-8m_mw_0y`, with197,592 samples
across four sampled runs and two uninstrumented controls. All six passed.
The baseline refined profile is `results/worker-cpu-6sscirfb`, with400,541 samples.
Assignment, extraction and copy-constructor callers were captured with verified
ABI/CFA rules. The133 debug schedule objects matched the function instruction
bytes in the retained combined object; these objects were never linked into the
measured binary. A few valid tail-call return sites have no retained ELF symbol
and remain unresolved rather than being attributed to a neighboring function.

CPU seconds below are estimates: sampled shares multiplied by median
uninstrumented worker CPU for the1024-cycle workload. They are summed across
workers, not elapsed/critical-path durations.

| Subsystem | Before CPU share | After CPU share | Before estimated CPU s | After estimated CPU s |
|---|---:|---:|---:|---:|
| Meta units | 48.05% | 8.50% | 241.7 | 21.3 |
| Other/unattributed | 19.75% | 34.08% | 99.3 | 85.3 |
| VC interconnect | 16.92% | 28.39% | 85.1 | 71.1 |
| PMU memory engine | 4.51% | 7.44% | 22.7 | 18.6 |
| Unit group FIFOs | 3.76% | 6.13% | 18.9 | 15.3 |
| Compute engines | 3.35% | 9.51% | 16.9 | 23.8 |
| Endpoint bridges | 1.88% | 2.75% | 9.4 | 6.9 |
| Schedulers | 1.32% | 2.44% | 6.6 | 6.1 |
| Neighbor interconnect | 0.46% | 0.75% | 2.3 | 1.9 |

Meta-attributed CPU falls about91%; the attribution also reflects operators
moved to CU. CU cost increases accordingly. The surviving interconnect becomes
the largest identified subsystem even though its estimated absolute CPU cost
also falls. We did not collect hardware cache counters, so cache/locality effects
remain an explanation to test, not a measured finding.

The new34.08% broad remainder is itself broken down; it is not34% unknown:

| Operation family in remainder | Share of all new worker CPU |
|---|---:|
| Handshake logic and response state | 7.05% |
| Group/system forwarding and control | 6.75% |
| Other small methods/statements | 3.78% |
| Unresolved symbol or source location | 3.65% |
| FIFO adapters and other FIFO state | 2.79% |
| IO readers/writers and wrapper | 2.51% |
| Register-file/BRAM primitives | 2.46% |
| Host libraries and Tcl startup/IO | 2.20% |
| Model linkage stubs (PLT) | 1.27% |
| Bluesim runtime, timing, bridge and startup | 1.02% |
| Remaining wide-value/allocation helpers | 0.59% |

Only3.65% lacks a resolved symbol/source location;3.78% is an additional
assortment of known small methods/statements not assigned to a larger family.
The big identifiable remainder costs are handshake response state and generic
forwarding/control. See the JSON's example method names for each category.

For this workload, halving the now8.50% identified meta slice would imply only
1.044× worker-CPU speedup; halving the28.39% VC slice would imply1.165×, if other
work stays constant. These estimates are not measured future speedups, and require
savings on critical workers to translate into fabric cycles/s.

Local evidence: `lagos-shared-meta-profile-*.json`,
`lagos-shared-meta-cpu-comparison.json`. The earlier symbolic-link profile is
`results/worker-cpu-431y8zcw`; its binary is archived at
`results/shared-meta-n2-6eimcomr/bsc-symbolic-link/node.so`. That profile's raw maps
retain the original path; `artifact-relocation.json` records the archive path.
The final matched-link model remains at `<experiment>/model/node.so`.
