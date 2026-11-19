# IO PMU double buffering in the existing SRAM

The previous prefetch-bank prototype has been removed from the IO group.
Its 1 MiB and II=1 measurements belong to that superseded architecture.

## Default behavior

This is the default for eligible FIFO/passthrough configurations in
`Reconfigurable_IO_3META_PMU`; no enable flag is required. Chiplet builds already
select this group with `CHIPLET_IO_PMU`, and ordinary IO tiles instantiate it
directly. Once A's input End and input transport close have arrived, a ready
successor B may start reading into free PMU frames while A continues output.
Readiness and scheduler order are still required; ready configurations are not
reordered. A full PMU backpressures B.

The existing explicit bounded FIFO marker and replay/accumulation/shuffle or
mixed programs retain their serial path. This change does not rewrite compiler
programs or discard their storage limits. `IO_PMU_SERIAL_RECONFIG` remains an
optional conservative/debug override; it is not set by default.

## Storage and ownership

`BSV_PMU.mem_bram` is the existing on-chip payload SRAM. Both IO contexts
now use that one instance, with its unchanged dimensions: `PMU_SETS *
FRAMES_PER_SET`, normally 128 * 8 = 1024 frames. At 16-bit scalar width,
one tile is 512 bytes and the payload capacity is 512 KiB. No per-lane
payload SRAM is added. The existing backing-store model is not used by
the shared path.

The shared FIFO discipline uses write, read-issue, response-capture and
release cursors, with a wrap bit. Two compact end-boundary descriptors
separate streams. A frame remains owned until its SRAM response has been
handed off; queued or stalled reads cannot be overwritten. A full SRAM
backpressures writes. End descriptors are allowed even when payload SRAM
is full. Two response pipeline registers decouple SRAM from output.

Relative to the original implementation, fixed payload pipelines can hold
at most eight extra tiles: four one-entry legacy input lanes, two shared
read-response entries and two address-request entries (which carry payload
only for writes). That is 4 KiB of payload registers, 0.78125% of the
512 KiB PMU SRAM capacity, plus tags and control. These are not deep prefetch
banks. The generated Bluesim SRAM constructor is identical to the archived
prototype's original PMU: 1024 words of 4105 bits, two ports. This checks
storage geometry, not synthesized ASIC area or Fmax.

The IO frontend owns the new SID and input lane. Output retains the old
SID, output lane, targets and handshake until its End and transport retire.
The pending configuration is metadata, not a tile store. Both contexts
can access different addresses of the same dual-port SRAM in one cycle.

## Supported configuration discipline

Preloaded programs consisting entirely of unbounded passthrough Bufferize
IO configurations select the shared FIFO discipline. The Meta stages may
change between contexts. Explicit bounded legacy passthrough limits,
reference/replay, accumulation, shuffle, mixed and unselected PMU programs
retain the original linked PMU and serialized configuration; they do not
receive speculative payload storage. Appending an incompatible configuration
after a shared instance starts is rejected. Reset is required to change
storage discipline after starting; outstanding linked references must
never alias the ring. The cache backend retains its original serial path.

A shared IO PMU cannot host other PMUs' spill allocations. Remote ingress
and linked configuration irrevocably select legacy mode until reset.
The 20-connections-per-link fabric bounds are unchanged.

## Measured results

Native-width Bluesim (`SIM_SCALAR_BITS=16`), preloaded configurations:

| Check | Result |
|---|---|
| Existing PMU payload capacity | 1024 × 512 B = 512 KiB, unchanged |
| SRAM including 9 tag bits per tile | 1024 × 4105 = 4,203,520 bits, unchanged |
| Extra large prefetch SRAM | 0 bits |
| Full-capacity test | A owns all 1024 frames; B accepts zero until A releases a frame |
| Stream larger than SRAM | B streams 2048 tiles / 1 MiB through the same 512 KiB SRAM |
| A input End → first B SRAM write, space available | 10 cycles |
| B input configuration applied → first B SRAM write | 8 cycles |
| A output End → first B output | 5 cycles |
| B output, ideal responder | 2048 consecutive tiles, II=1 |
| B output, responder blocked one cycle in five | 2048 consecutive tiles, II=1 after prefetch |
| B SRAM writes while A still outputs | 1024 tiles ideal; 827 with responder stalls |
| B input after forced output block is removed | Mean II=1.00244 ideal, including boundary gaps |

These are pipeline/context handoff costs with **already loaded** configuration
records. They do not include transporting a new configuration from a host.
The first B write also depends on a free frame and a memory response. A full
PMU applies backpressure for as long as necessary; there is no fixed bound
on that wait. A 1 MiB stream passes the test; **1 MiB cannot be prefetched
and kept resident** in this 512 KiB PMU.

The direct-core test exercises a full A, a 1 MiB B, an empty C and a short D,
wraparound and optional output stalls. It compares every native-width payload
and tag, requires exactly four End tokens and no leaked occupancy. The group
test changes input/output lanes, SIDs, targets and a Meta stage across A/B/C.
It checks every payload and End, holds output until cycle 10000, and verifies
that B backpressures before release.

Compatibility regressions passed: shared and legacy delayed input End/transport
close, the original IO→3 Meta→PMU path, and accumulator reference-End completion
before Shuffle reconfiguration. The hybrid handshake bridge probe also passes,
including independent input/output lifetimes and unchanged aggregate idle.
CachePMU passes its elaboration harness;
its shared-stream interface is disabled and its serial behavior is retained.

## Two temporally folded GEMVs

Results are recorded separately in `gemv-results.json`. The fixture reuses one
physical MMU for two 512×1024 GEMV schedules on a four-node 2×2 local hybrid
fabric (weights IO, vector IO, MMU, sink IO). Each matrix is 2048 16×16 tiles,
1 MiB at the native payload width. MMU PMU1 replays the 64 vector tiles for
32 rows. The IO PMUs retain their original 512 KiB capacity each.

The memory model supplies at most one shared 512-byte read beat per cycle;
a second run removes one available response cycle in five. Reported read
utilization is against this response-port limit, **not physical DRAM bus
occupancy**. The repository tensor ALU uses placeholder addition for the
BF16 operation codes: full payload checks validate that timing model, not
numerically correct BF16 GEMV. Schedulers, PMUs, flow control and mesh links
are actual Bluespec components.

Measured on the corrected architecture:

| Metric | Ideal responses | One response cycle in five unavailable |
|---|---:|---:|
| Total read beats | 4224 | 4224 |
| First / last read cycle | 16 / 4372 | 16 / 5304 |
| Read-phase utilization (first through last read) | 96.947% | 79.864% |
| Longest consecutive read burst, II=1 | 1209 beats | 4 beats |
| First weight response for B | 2215 | 2746 |
| Last A output write | 3283 | 3283 |
| Last B output write | 5457 | 5457 |
| First read through last output | 5442 cycles | 5442 cycles |
| Read utilization across that entire interval | 77.619% | 77.619% |
| Quiet completion (includes 128-cycle quiet check) | 5610 | 5610 |
| Storage spill / reload | 0 / 0 | 0 / 0 |

The shared memory response port is nearly saturated **during the read phase**.
It is not continuously saturated through the compute/output tail. B prefetch
begins 1068 cycles before the last A output in the ideal case, 537 cycles with
response stalls. Both runs finish at the same time: this fixture absorbs the
20% response unavailability with prefetch. This does not establish speedup over
a separately measured serial baseline, nor does it model physical DRAM timing.

## Reproduction

From the isolated worktree root, with `bsc`, a C++ compiler and Python available:

```sh
python3 scripts/run_io_pmu_shared_storage.py
python3 scripts/run_io_pmu_shared_regressions.py
python3 scripts/run_io_pmu_shared_gemv.py
python3 tests/run_hybrid_vc_protocol_probe.py --hybrid-bridge
python3 scripts/plot_io_pmu_shared_storage.py
python3 scripts/plot_io_pmu_shared_gemv.py
```

The runners build in `elasticy/build/io-pmu-shared`, preserve build/runtime logs,
and write machine-readable reports. Figures are in `elasticy/build/io-pmu-shared/plots`. Matplotlib is required only for plotting. The cache elaboration harness
additionally needs the repository's bsc-contrib packages on the BSV search path.

The corrected implementation and reproduction tests are part of the Chiplet
project. Existing frozen GPT-OSS campaign snapshots and artifacts are unchanged.
Archived measurements from the extra-storage prototype are superseded and are
not required to run these tests; the original SRAM geometry is recorded in
`tests/fixtures/io_pmu/pmu-sram-baseline.json`.
