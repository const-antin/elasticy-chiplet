# Ten-kernel overlap in elasticy / RTL

This version compiles `elasticy/test/SCU/Groups/ChipletOverlapTest.bsv` with BSC
and executes the generated Verilog in Icarus. It does not run dfsim or the Rust native simulator.

From the worktree root, with BSC and Icarus Verilog installed:

```sh
python3 scripts/run_chiplet_overlap_hardware.py --bsc /path/to/bsc
```

Plotting requires `matplotlib`; `--no-plots` generates logs, checked results and
JSON without Python packages. Validated with BSC 2026.07.1 and Icarus 13.0. The runner builds into its own directory so its
regular-PMU and external-memory defines do not reuse other build variants.
It sets `LC_ALL=C`, supplies the compiler's elaboration stack/step budget, builds
and links the hardware model, runs all three scheduling modes, and verifies the
results. Use `--skip-build` only when the source and build configuration have
not changed. `--report-only` revalidates existing logs and regenerates plots
without compiling or simulating again.

Open `examples/chiplet_overlap/out/hardware_regular/index.html` for the comparison and
trace. Raw compiler/link logs and each hardware execution log are alongside
`report.json` and `timeline.png`.

## Hardware and fixture boundaries

The DUT is the actual `mkReconfigurableIO_3META_PMU` group:

- Its scheduler applies a real `AddressStream` IO configuration for ten vectors
  of 64 scalar weight beats. The IO stage issues 640 external memory reads.
  The fixture checks every address and supplies deterministic weight data.
- Data traverses IO and three bypassed metadata stages before the PMU. Bufferize
  is enabled with `passthrough=False`, rank 1 and storage limit 2. This runs the
  regular linked-storage PMU's actual allocation, storage and reference replay.
  The live workload is bounded to two vectors.
- Reference replay uses the group's real input/output handshakes. A reference
  waits until its kernel's full activation vector has arrived. Replayed data
  drives the fixture's BSV integer multiply-accumulate rule. Every weight is
  checked, and all ten computed results are checked independently in Python.
- The fixture supplies external memory and activation/result-link timing.
  Memory beats and MACs are spaced by 64 cycles. Each activation vector incurs
  256 cycles of link latency followed by 64 beats spaced by four cycles; result
  transmission takes 256 cycles. There is no final delay added to hit a target
  runtime. Backpressure, PMU service, handshake and scheduling overheads add
  their actual RTL simulation cycles.
- Each activation vector is derived from the previous computed result and
  cannot start until that result has finished transmission. Weights have known
  addresses, so the next vector may be fetched during current compute. The
  two-slot admission limit includes in-progress fills and current replay.

The test is a BSV hardware fixture with a simple paced MAC, not a compiler-mapped
matmul workload or the full multi-chip interconnect. It leaves all physical-link
connection tables unchanged. The IO group remains configured as a persistent
prefetch service across the ten logical kernels; automatic production scheduling
and safe transitions between configuration images remain separate work.

The default overlapped run completes ten dependent kernels in **52,040 cycles**,
with **30,134 cycles** of weight-prefetch/compute overlap and at most two
reserved weight slots. All ten numerical results and all 40 resource intervals
are checked against their readiness and dependency constraints.

| Mode | Cycles | Weight/compute overlap cycles |
| --- | ---: | ---: |
| Serialized | 88,936 | 0 |
| Two slots | 52,040 | 30,134 |
| One slot | 81,542 | 0 |

Two-slot overlap is **1.71× faster** than serialized execution and **1.57× faster**
than the one-slot control. All modes produce the same ten numerical results and
report hardware completion.

## Controls and completion

The executable supports `+serial` and `+one-slot`. The default permits two-slot
prefetch. All three runs use identical input data and timing parameters.

- Serialized: finish weight fetch, activation receive, compute and result
  transmission before starting the next kernel.
- Two slots: prefetch the successor while current compute drains PMU replay.
- One slot: permit local IO/activation overlap, but prohibit successor weight
  prefetch until current compute has completed.

The fixture asserts slot bounds, weight values, readiness, and counts. It must
observe both output End streams, return the reference End through the handshake,
and wait for `dut.is_finished` before printing `OVERLAP_PASS`. A 200,000-cycle
watchdog fails incomplete runs. The runner checks ten exact numerical results,
all dependencies, no weight/compute overlap in either control, positive overlap
in the two-slot run, and a default overlapped duration between 45k and 60k cycles.

This runner uses regular `BSV_PMU` without `USE_CACHE_MEMORY` or an L2 fixture.
The PMU source and the reconfiguration scheduling fix are documented in
[the double-buffer Bluesim proof](DOUBLE_BUFFER.md). Full application execution
and a complete multi-chip system are outside this directed test.

The IO-group fixtures use generated Verilog and Icarus. The separate two-PMU
proof executes in Bluesim; it does not substitute a behavioral memory backend.
