# Single-lane worker CPU attribution, 2026-09-09

The largest identified cost is meta-unit simulation, not the PMU memory engine.
This profiles the unchanged 1-bit, single-lane, GRID_N=2 Clang-O2 model on Lagos:
64 workers arranged as 8×8 chiplets, pinned to the 72 physical cores. The workload
is the same short tiny-linear run used in the lane comparison, including startup,
programming, and 1024 simulated cycles. Most chiplets are idle. These results are
not a prediction for a fully occupied, memory-intensive kernel.

## Measured costs

Four CPU-sampled runs (two timer intervals, two repetitions) yielded 399,653
samples. Two uninstrumented controls bracketed them. All six passed the existing
output, progress, initialization, channel-transfer and quiescence checks, with
unchanged model/driver hashes. Expected output SHA256:
`4c8db3d0d3cae3bde7d4d8111e62e01fab522e91ffc7ceb14c7cde34a8db08f0`.

The flat profile is 38.51% WideData assignment, 26.88% generated schedule,
6.49% wide extraction, and 3.64% WideData constructors. These are implementation
costs, not hardware subsystems. Assignment sampling additionally captured the
return address and destination word count, allowing copies to be assigned to
callers instead of treating them as an independent hardware category.

| Identified subsystem | Share of all worker CPU samples |
|---|---:|
| Meta units and their operators | 40.97% |
| VC interconnect | 16.15% |
| PMU memory engine | 4.42% |
| Unit-group FIFOs | 3.70% |
| Compute engines | 2.91% |
| Endpoint bridges | 1.87% |
| Schedulers | 1.32% |
| Neighbor interconnect | 0.48% |
| Shared helpers, other, or unassigned | 28.20% |

These categories do not overlap. They include direct method execution, schedule
statements, and assignment calls from those locations. They are partial
attribution, not complete inclusive call trees: shared extraction/constructors,
register-file methods, some handshakes, unresolved/line-zero samples, etc. remain
unassigned. In particular, 4.42% is not an upper bound on all memory-related work.
The label PMU_3META_COMPUTE contains meta, compute, and handshake logic as well as
memory; counting the whole module as memory would be misleading.

Of the total CPU samples, 31.45% were assignment of ten 32-bit words, and 4.89%
were eleven words. Ten-word assignments represent 81.65% of assignment samples.
Forty-word assignments (the 1271-bit config width) were only 0.004% of total CPU.
This does not include config extraction or constructors, but does rule out
full-width configuration assignment as the principal copy cost in this run.

## Why meta units cost so much

`elasticy/src/SCU/elements/ReconfigurableMetaUnit.bsv` instantiates a large bank of
operators per meta unit. `findOutput` checks a long chain of their dataout methods;
`enqueue_outputs` evaluates output candidates whenever not reconfiguring. The
synthesized PMU and IO group `RL_mu[123]_enqueue_outputs` methods are prominent
copy callers. All three PMU meta output rules combined alone account for about
2.4% of total CPU in assignment, before their own code and nested methods.

Source attribution finds another 11.45% of total CPU in schedule execution for
meta instances and 4.84% in copies called from those schedule statements. For
comparison, PMU memory engine schedule self plus copies is 3.29%, and VC
interconnect is 10.40%.

The schedule does repeated wire validity, register clock, FIFO, and payload
bookkeeping across instantiated hardware. Example hot primitive source lines are
`written = isValid` in wire clocking and `read_val[0] = value_rec` in register
clocking. Examples of copied values include meta operator input-message wires,
unit-group FIFO read values, and bridge buffers. The cost is distributed across
many instances rather than one expensive GEMM or memory operation.

The next experiment should reduce inactive meta-operator evaluation and payload
movement while preserving configuration, valid/ready, reset and state semantics.
Possibilities include selecting only configured operators, splitting validity
checks from payload materialization, or safely suppressing work for inactive
operators. A BSV rule guard alone may not eliminate unconditional generated
schedule work; inspect/profile the generated result. Do not remove operators or
change model behavior merely based on this profile.

## Amdahl interpretation

Halving the identified 40.97% meta slice implies a worker-CPU speedup of
`1 / (1 - 0.4097/2) = 1.258`, if everything else stays constant. Eliminating that
entire identified slice would imply 1.694×, which is not a realistic proposal.
Halving the identified 4.42% PMU memory slice implies only 1.023×; removing it
entirely implies 1.046×. Neither is an upper bound on savings from additional
currently unassigned work. Aggregate CPU savings need to reach the limiting
workers to produce proportional fabric cycles/s improvements. These are estimates,
not measured optimization results.

Removing the second VC lane reduced worker CPU by 11.47%; that does not imply the
remaining 88.53% is outside the interconnect. Shared logic and the surviving lane
remain, consistent with the current 16.15% attributable VC cost.

## Method and validation

Linux x86-64 per-thread CPU-clock timers sampled actual Bluesim worker threads,
not sleeping Tcl threads. The preloaded sampler does not allocate, symbolize,
lock, or perform IO in its signal handler. The leaf assignment ABI was checked
by disassembly at ELF offset 0x18a4dd0, length 0x2a; its unchanged stack pointer
permits direct return-address capture. No general stack-unwinding claim is made.
The offset is specific to this exact model; recheck before using another binary.

135 separate schedule objects were compiled in parallel with Clang O2 and
`-gline-tables-only`. Every object's disassembled instructions and relocations
matched its original object. LLVM14 addr2line resolved their inline call chains;
the debug objects were never linked into or substituted for the measured model.
Source/function names were conservatively grouped by the checked-in scripts.
Optimized line attribution and timer sampling are approximate, so report rounded
percentages. This measures executing worker CPU, not DAM waiting or kernel stacks.

Mean uninstrumented wall/aggregate worker CPU: 10.191s / 498.865s.
Requested 1000us sampling: 10.756s / 506.118s (+1.45% CPU).
Requested 7000us sampling: 10.609s / 503.390s (+0.91% CPU).
Wall overhead/noise was about 4–6%; hardware CPU shares were stable across runs.
The 1000us request is effectively about 4ms on this kernel.

Remote evidence: `/home/hossfeld/dam-bench-20260909/results/worker-cpu-1sspoctc`.
It retains raw PCs/maps/copy records, output reports, debug objects, instruction
comparison log, source-level samples, and all summaries. Local companion files:
`lagos-single-lane-cpu-runs.json`, `lagos-single-lane-cpu-symbols.json`,
`lagos-single-lane-copy-callers.json`, `lagos-single-lane-schedule-groups.json`,
`lagos-single-lane-cpu-subsystems.json`. No hardware optimization was made here.

## Follow-up: resolving the original 28% remainder

A second six-run control/sample experiment on the same unchanged model is retained
at `results/worker-cpu-6sscirfb`. All six runs passed. It collected 400,541 samples
and used verified `.eh_frame` CFA rules to capture direct callers of
`wop_extractWide` and the copy constructor. The rules handle prologues, epilogues,
and the multiple constructor return paths; general unwinding is still not used.
Three early helper samples lacked caller data and remain explicitly unassigned.

This moves attributable meta CPU from approximately 41% to **48.05%**, VC CPU to
**16.92%**, PMU memory-engine CPU to **4.51%**, and compute-engine CPU to **3.35%**.
These are fresh samples, not exact subtraction from the earlier sampling run.
Most of the newly attributed shared-helper work belongs to meta operators.
The remaining broad bucket is 19.75%, broken down below (percentages of *all*
worker CPU, not percentages of the remainder):

| Operation family within the remaining bucket | CPU |
|---|---:|
| Handshake logic and response state | 4.38% |
| Group/system forwarding and control | 4.00% |
| Still unresolved symbol/source location | 2.06% |
| Other small methods/statements | 1.57% |
| Additional FIFO adapters/state | 1.52% |
| Register-file/BRAM primitives | 1.45% |
| IO readers/writers and wrapper | 1.32% |
| Host libraries and Tcl startup/IO | 1.26% |
| Model linkage stubs (PLT) | 1.17% |
| Bluesim runtime/timing/bridge/startup | 0.61% |
| Remaining wide-value/allocation helpers | 0.42% |

Examples are `OutputHandshake::RL_forward_output`, group `RL_forward` and
`RL_accept_deq`, system egress detection, `FIFOFToRecvCommit...::METH_fifof_first`,
and RegFile `METH_sub`. The biggest formerly unresolved model addresses are PLT
stubs for WideData assignment and `bk_is_same_time`; `.plt` and `.plt.got` address
ranges were verified with readelf/objdump. Most remaining source ambiguity is
optimized line-zero attribution. The classification script deliberately keeps
small unclassified methods separate rather than guessing their hardware owner.

The result supports targeting meta evaluation first, not simplifying the PMU
memory controller first for this workload. Halving the now identified 48.05% meta
CPU slice implies an ideal worker-CPU speedup of 1.316×, subject to critical-worker
balance and the earlier workload limitations. The requested shared-meta PR
experiment is separate and will provide an actual whole-fabric measurement.

Local evidence: `lagos-single-lane-helper-runs.json`,
`lagos-single-lane-helper-callers.json`, `lagos-single-lane-refined-subsystems.json`,
`lagos-single-lane-remainder.json`.
