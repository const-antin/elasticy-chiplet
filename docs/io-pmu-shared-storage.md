# IO PMU double buffering in the existing SRAM

The previous prefetch-bank prototype has been removed from the IO group.
Its 1 MiB and II=1 measurements belong to that superseded architecture.

## IO stage order (2026-11-27 work in progress)

The physical and compiler template now use **IO -> PMU -> Meta1 -> Meta2 ->
Meta3**. The PMU stores the original reader stream before metadata changes its
rank, shape, lanes or fanout. Metadata configuration and completion belong to
the output context. Queued output contexts retain their metadata configuration,
so later input reconfiguration cannot change an older output's operators.
Regenerate packed instructions for this topology; the old stage order is not
interchangeable even though the configuration struct fields keep their encoding.

## Independent load and execution schedulers (2026-11-27)

`QueuedIOPrefetch.bsv` and `IOPrefetchIssue.bsv` now own static,
self-starting reads in the IO group. They select descriptors by unique local
configuration order; original graph phase is a separate credit-priority field.
Address issue advances after the final request, independently of old responses,
PMU stores, output readiness and Meta1/2/3 completion. Per-request metadata keeps
the SID, output port, width, transpose and Stop/End ownership until delivery.
The previous `IOPrefetchScheduler` load-side instance is no longer instantiated.

Memory responses enter the existing raw-Tile frontend window. End tokens are
inserted only on its PMU-facing output, so an old End cannot block acceptance of
the next response. This replaces the existing frontend; it does not add another
large data FIFO. The window remains 256 tiles for RAMULATOR_IO and eight for the
file path. The PMU SRAM remains 1,024 frames. Store context and read/output
context advance separately; writes cannot overwrite frames still owned by an
older output. Legacy ragged metadata files are resolved while programming.

The candidate and the fresh integrated-main build passed five full-group tests: FIFO, linked, writer, short
same-phase, and short cross-phase. In the short cases B64 and C64 are both stored
before A becomes ready. Same-phase issue is 128 consecutive requests (II=1),
including the configuration boundary; cross-phase handoff waits three clocks
for a matching grant. These are bounded component results, not a full-layer
four-state proof. The integrated-main report is `phase-results.json` from the
runner below; it also verifies the unchanged physical SRAM and source hashes.

The IO group also retains a compact execution IO path for writes, literals and
data-dependent IO. Its window is eight transfers, not another large prefetch bank.
Static reads use the replacement issue/response-decoupled frontend. A request-owner queue routes ordered
external responses to the correct engine. FIFO reads drain the shared ring into
Meta1; linked/replay reads feed the existing linked PMU engine. The cache backend
is excluded from this shared-ring path. Data-dependent addresses still require
their trigger; this change does not invent addresses before they are known.

The preceding response-coupled revision had the following qualification (these
results are historical, not a substitute for rechecking the new frontend):

Native-width Bluesim qualification: nine bounded/overlap cases, three delayed
input-End/transport-close cases, and three full-future payload cases pass. In the
last cases B fills 1,024 PMU frames before A is made ready; A's 64 data tiles (or
64 writes), B's 1,024 tiles, and C's one tile are checked with exact values, tags,
context order and End counts. Three 64-tile static descriptors also load before
any output. The 1,024/2,048/1,024-tile FIFO test sustains output II=1 within each
configuration, with nine empty output clocks between configurations.

Reproduce with `python3 scripts/run_io_pmu_async.py`. These are component proofs.
The local file adapter is separately checked by `python3 scripts/run_io_pmu_async_file.py`
(with its own build cache). FIFO and linked-A cases both fill B's 1,024 frames
before A is ready and check A64/B1024/C1 payloads and Ends. The file adapter
exclusively consumes its engine requests; the external request interface is
disabled in this mode so the group mux cannot steal local reads. The external
memory/Ramulator branches retain their request interfaces. Mocked 64-bit
address payloads are checked after the normal useful-width zero mask.

The newly packed physical Llama run and exhaustive per-cycle gap classification
remain pending; do not report eliminated layer gaps or an end-to-end MBU yet.

The stricter audit of the preceding implementation exposed two barriers:
configuration issue waited for response/output End to reach PMU storage, and
End insertion temporarily blocked the response input. The new separate request
ownership and output-side End insertion remove both in the rectangular native
fixtures. The earlier 14-clock configuration gaps and the later one-clock End
bubble are preserved as failing witnesses. Do not infer that all ragged metadata,
empty-subtree, PMU allocation or whole-layer gaps are solved from these tests.
The frozen v2 physical build remains a diagnostic baseline; the v3 main-source
build is the candidate for the requested new Llama measurement.


Ring read requests now reserve one of four shallow response slots before issue.
Without that bound, a full BRAM response adapter blocked legacy writes on the
same port, deadlocking ring-to-linked replay. Compared with the preceding
implementation this adds two tagged pipeline registers (8,210 bits), while the
payload SRAM remains 1,024 words of 4,105 bits with two ports. Existing address
frontend queues and the compact execution path are additional shallow pipeline
state; the SRAM assertion is not a whole-group area claim.

## Historical coupled-scheduler measurements

The storage description and performance results below refer to the preceding
coupled scheduler unless explicitly superseded above. They must not be used as
measurements of the new asynchronous group. In particular, historical pipeline
counts and the serial-reconfiguration override do not describe the new group.

## Storage and ownership

`BSV_PMU.mem_bram` is the existing on-chip payload SRAM. Both IO contexts
now use that one instance, with its unchanged dimensions: `PMU_SETS *
FRAMES_PER_SET`, normally 128 * 8 = 1024 frames. At 16-bit scalar width,
one tile is 512 bytes and the payload capacity is 512 KiB. No per-lane
payload SRAM is added. The existing backing-store model is not used by
the shared path.

The shared FIFO discipline uses write, read-issue, response-capture and
release cursors, with a wrap bit. A bounded end-boundary descriptor queue, sized to the configuration-slot
capacity, separates streams. A frame remains owned until its SRAM response has been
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

Each dispatched passthrough Bufferize input selects the shared FIFO path. For
`0x8000_NNNN`, NNNN specifies the live tile limit for this input context.
A ready reader may start after its predecessor closes its input, including
when the predecessor uses the linked engine or bypasses the PMU. Output
retirement includes transport close. A subsequent linked context installs
its PMU configuration only after older output retires.

Logical FIFO pages acquire physical sets through the existing PMU freelist.
A page remains leased while any frame in its circular interval is live.
Linked and remote storage use other leased sets. Ring reads use SRAM port A
and ring writes use port B, opposite the linked engine, so read responses
return to the issuing engine. Accesses to the same SRAM port arbitrate.
The cache backend retains its serial path.

## Earlier FIFO-only hardware measurements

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

### Observer-only asynchronous IO diagnostics

`python3 scripts/run_io_pmu_async.py --diagnostics` uses a separate build cache and
enables `IO_ASYNC_DIAGNOSTICS`. Logs contain `ASYNC_READER`, `ASYNC_CREDIT`,
`ASYNC_SRAM`, and `ASYNC_GROUP` state transitions. The reader probe samples
beginning-of-cycle state; `pre_request_ready` excludes dynamic write-input
availability and reconfiguration, and is **not** a request-issued event. Use
`AR_TRACE` for actual memory requests.

On 2026-11-27 the diagnostic variant passed all 15 native component cases. All
timed store/output/End/state records matched the non-diagnostic reference,
including delayed input End/transport retirement, linked PMU and writer cases.
The full-future tests filled B's 1,024 SRAM frames before A became ready and
checked A/B/C payloads and Ends. This is component evidence, not a completed
Llama run or a proof that every fabric idle cycle is caused by capacity.

Do not infer full SRAM solely from ring occupancy: linked contexts and remote
page leases share the allocator. Join group coordinates, reader file IDs and
PMU allocation state; preserve unclassified cycles until their cause is proven.

### Phase-ranked asynchronous loading and capacity contention (2026-11-27)

The phased hardware variant passed FIFO, linked and writer full-future tests:
B loaded 1,024 tiles before the older A was ready, while output context ownership
remained with A through input End and transport close. Read grants carry their
original graph phase; a stale earlier-phase grant cannot authorize a later
reader. A separate two-reader regression verified 64 consecutive requests at
II=1 in each phase and rejection of stale grants between them.

The combined phased IO + full PMU fixture is now available in the main tree:

```sh
python3 scripts/run_io_pmu_async_phased.py
```

Use the fixed BSC on `PATH`. This builds five cases: FIFO, linked, writer,
short same-phase and short cross-phase, with phase-tagged grants and diagnostics. It
writes `elasticy/build/io-pmu-async-phased/phase-results.json`. The report checks
1,024 B stores before A readiness, exact payloads and End events in the BSV
fixture, writer acceptance traces, and explicit spill/reload counters. It also
checks the physical 1,024-frame SRAM and four-entry response pipeline, both
short successors stored before A readiness, and unexplained request gaps. The
same-phase short case must issue all 128 reads consecutively. A
`--skip-build` rerun requires matching source/definition and shared-library hashes.
The rebuilt main-tree result is separate from the earlier isolated qualification;
check its result file before claiming that particular rebuild passed.

The RAMULATOR_IO writer path uses the local file adapter. Its corrected test
checks 64 accepted writes, the final Stop and one End with mock tensor writes;
it must not expect writes on the external read-only request interface. Exact
external writer payload/address validation belongs to the separately passed
non-RAMULATOR component test.

Full prefetch can compete with older linked storage in the same SRAM. An explicit
stress test filled all 1,024 frames with future B before network-fed A started.
A's linked 64-tile context then spilled 64 tiles and reloaded 64 with repeat=1,
or 128 with repeat=2. Both completed with correct payloads and Ends. FIFO A and
writer A produced zero PMU spill/reload in their corresponding tests. These are
measured component cases, not a claim about Llama's final traffic or performance.
Do not report the successful replay test as zero off-chip amplification.

The layer audit must count spill/reload separately from useful tensor reads.
An allocation with zero free pages does not alone prove every payload frame is
full: reservations and delayed reclamation can also consume pages. Preserve
unexplained no-read intervals as failed coverage of the four-state requirement.

### Composed physical fabric and phase regression

The DAM physical backend can couple multiple lower Bluespec models, one upper
router/COMM model and one memory adapter per chiplet. These are partitions of
the physical fabric, not additional chiplets or detached operator models.
`composition.rs` checks unique link ownership, internal versus package latency,
and one shared off-chip credit domain per chiplet. Each read grant carries the
original graph phase; equal-phase requests use round-robin arbitration.

`build_node.py --composed-lower <layout.json>` builds a checked lower partition;
`--composed-service upper` and `--composed-service memory` build its services.
Keep `DAM_PSG_TILES=1` and `DAM_PHASED_READS=1` for the phased composed run.
Set `DAM_IO_ASYNC_DIAGNOSTICS=1` explicitly to build the state probes; the build
manifest records this choice. Diagnostics do not add a large payload buffer.
The current composed memory adapter supports mock tensor IO/file data, not
measured Ramulator DRAM-bus occupancy. Report read-admission utilization.

The phase/stale-credit regression is reproducible from the main source tree:

```sh
python3 elasticy/sim/dam/tests/io_credit/run.py --test IOReadPhase --build-dir /tmp/io-read-phase
cargo test --offline --manifest-path elasticy/sim/dam/runtime/Cargo.toml --bin elasticy-dam --test node_v4
```

The complete R4 Llama16 execution is now audited; see the checkpoint below.
The strict four-state per-cycle invariant remains unproven. Native component passes and a successful build do not prove that full
layer idle gaps have disappeared. Preserve unknown intervals as unknown.

### Five future read configurations (2026-11-27)

A separate full-group regression matches the maximum number of read descriptors
assigned to one IO unit in the current Llama16 placement. Five 64-tile static
contexts issue all 320 requests in consecutive clocks 13 through 332 at the
engine trace, with matching phase grants. All five are stored in the existing
PMU before the older network-fed A becomes ready at clock 2000. A then receives
64 tiles and its End; output data, Stops, all six context Ends and transport
retirement are checked. The test reports zero spill/reload and the same
1,024-frame, two-port PMU SRAM. This is a component result, not a whole-layer
utilization measurement or a proof for arbitrary ragged shapes.

Reproduce using the fixed BSC on `PATH`:

```sh
python3 scripts/run_io_pmu_five_ahead.py
```

The runner rejects any request bubble between the 320 reads, verifies 64 PMU
stores per future context before A readiness, checks request-gap diagnostics,
and records source/fixture/binary/log hashes. Its default build directory is
separate from the five-case asynchronous group suite.

### Per-request identity at the composed memory endpoint

The composed memory service multiplexes requests from different IO units.
`mkAddressStreamFileImpl(True, ...)` therefore selects file ID and metadata width
from each `AddressRequest`; it does not require a service reconfiguration between
requests. The explicit-identity `mkAddressStreamFileWithIdentity` interface used
inside IO units retains its existing behavior. Both wrappers use the same adapter
implementation and add no payload queues or SRAM.

The native regression changes request file identity without reconfiguration,
delays response consumption to exercise backpressure, checks six ordered read
payloads and two writes, and checks that metadata remains real in mock tensor
mode. Run with the qualified BSC wrapper on `PATH`, or pass `--compiler-bin`:

```sh
python3 scripts/run_address_stream_file_request_identity.py --build-dir /tmp/memory-request-identity
```

The output directory must be new. The runner records source, fixture, binary and
log hashes. This component check does not establish full-layer completion or MBU.

### Registered-ACK memory lanes in the composed DAM fabric (2026-11-28)

The native memory endpoint accepts and returns an ordered stream at II=1.
The former one-slot, non-credit-backed DAM memory lane nevertheless imposed
II=2: output capacity is queried before the receiving worker clocks, whereas
its guarded acknowledgement releases the slot only afterward. The returned
channel credit cannot be used in the same host tick.

`LinkKind::host_channel_depth` now assigns Memory links `latency + 1` slots.
This preserves their requested latency and supplies one elastic slot for the
registered acknowledgement. PMU spill lanes remain one slot; other link kinds
retain their existing policy. The 16-chiplet Llama composition has 480 directed
memory lanes: each changes from one to two transport slots at latency one.
These are explicitly additional small transport slots, not an increase in the
1,024-frame PMU or another large IO prefetch FIFO. Completion reports record
all memory-lane depths under `memory_transport`.

`cargo test --offline --manifest-path elasticy/sim/dam/runtime/Cargo.toml
--test memory_lane_clock` checks the actual bidirectional DAM channel ordering:
the old depth-one control yields arrivals 1,3,...,127; the corrected policy
yields 1,...,64. Receiver stalls preserve order and II=1 recovery, and latencies
2,4,8,16 retain their exact first-arrival latency. Seven transport/ownership
tests and all 35 runtime binary tests passed locally and on Lagos. The native
`MemoryEndpointIITest.bsv` separately checked 64 ordered responses at II=1.

Two concurrent full-layer runs use identical 4,209 instructions and native
models, with only this host transport policy differing. Their immutable first
512 execution cycles contain 8,020 versus 8,076 reads (97.9004% versus 98.5840%
of 16 reads/cycle). All 56 observed cases of a ready reader with a matching
credit but no admission disappear in that window. The start cycle still lacks
issue-state diagnostics for 186 units and is conservatively unexplained.
This prefix comparison proves neither full-layer completion nor the requested
four-state invariant. The start cycle remains in the end-to-end denominator;
final output End, address/ownership/capacity audits and later gaps are still
required. Evidence is preserved in the paper output tree under
`reader-rank-repair/memory-lane-investigation/transport-repair`.

### Audited Llama16 checkpoint R4 (2026-11-28)

The full layer reached final output End in 62,263 cycles after start, with
922,528 primary read tiles and 92.6039541943048% read-admission MBU. Exact address
and completion checks passed; PMU spill/reload traffic was zero. Twenty IO
units still have unexplained request-window gaps, so this is not a claim that
the four-state invariant is complete. The later R6 allocator is in the working
tree and has passed the full-layer four-state audit (see the following section). See [the measured checkpoint](results/llama16-async-io-r4/README.md)
for endpoint definitions, hashes, known limits and the phase/gap figure.


### Qualified R6 allocator and tile-credit implementation (2026-11-28)

The IO group retains one IO request interface, the existing PMU and three Meta
units. Load-side descriptors advance independently of output/Meta ownership.
Under FIFO pressure, the linked allocator now returns empty local append and
speculative pages instead of keeping them reserved. It allocates again on
actual linked input demand. Live, hosted and in-flight pages remain protected.
IO-group PMUs use this general allocator rather than fixed warm-up pools;
ordinary and MMU-group PMUs retain their pool policy.

Every physical off-chip PMU tile, including continuation frames and neighbor
replies, now consumes its own read admission. Parking before a physical read
preserves the paid admission; continuing after that read requires a new one.

Native tests cover five future configurations in the same existing 1,024-frame
PMU. The 320-tile case fits before old A starts. In the 1,280-tile case, four
256-tile contexts fill the PMU before A is ready; the fifth cannot store until
space is released. Both matching and differing phase cases preserve payloads,
Stops and all six Ends, with zero spill/reload. The existing IO response window
is retained; this does not claim that total frontend-plus-PMU storage is only
1,024 tiles. No new large payload FIFO was added.

```sh
python3 scripts/run_io_pmu_demand_policy.py
python3 scripts/run_io_pmu_five_ahead_capacity.py
```

The first runner covers fourteen prefetch/credit cases. The second checks the
over-capacity case with matching and differing phase IDs. Build manifests guard
against source drift when reusing binaries. Archive-audit modes deliberately do
not claim that an archive matches the current repository.

The complete placed R6 Llama16 run passed address, output/End, global idle,
quiet-fabric and per-PMU credit-balance checks. All 240 IO units satisfy the
four-state invariant over all 62,882 start-to-final-output-End cycles:
15,091,680 unit-cycles, zero unexplained. The run issues 922,528 primary read
tiles at 91.6923761967% read-admission MBU, with zero payload spill/reload and
at most one primary read per chiplet/cycle. This is 619 cycles (0.9942%) slower
than R4; no speedup is claimed. Read-admission MBU is not DRAM occupancy.

The remaining 83,584 unused chiplet read slots comprise 43,123 proven-full,
39,444 no-further-read and 1,017 no-usable-credit slots. Removing empty page
reservations resolves the original 1,008-of-1,024-frame blocker; it does not
eliminate consumer backpressure or the end-of-layer drain. Native tests cover
18 cases including five-ahead and over-capacity contexts. The 328-file native
source manifest matches the integrated working tree.

The combined audit verifies pool totals and per-PMU balances, not general
cycle-by-cycle shared admission when reloads coexist. This measured run has
zero PMU physical reads. PMU-only reloads retain phase255 fallback; original
phase ordering is established for static IO readers, not that unexercised
reload path. See [R6 results](results/llama16-async-io-r6/README.md) for artifacts,
reproduction and the explicit comparison against R4.


## Unified IO reader and ordinary-port contexts (R11)

Self, Pulse, IndexedPulse, Address and KV readers share one asynchronous issue
engine. A dynamic index starts an entire block, not one tile. Responses use the
ordinary PMU write path with independent input/output contexts, frame ownership
and reservation-based backpressure. The existing 1024-frame SRAM is unchanged;
the two response pipeline stages hold two payload beats each.

Retirement now waits for the configured auxiliary input Ends as well as input
transport close. An idle queue alone cannot prove that a delayed stream has
ended. Output ownership also survives until auxiliary Ends, including pure
passthrough lanes, and transport completion. Trigger ports are owned separately
by the issue engine. The new lifetime bookkeeping adds twelve bits, no payload
storage.

`python3 scripts/run_io_pmu_unified.py --build-dir <directory>` and
`python3 scripts/run_io_pmu_async_phased.py` exercise real Bluesim. The qualified
source passed 33 native and five phased cases: dynamic starts, bounded capacity,
replay, concurrent ingress, ACK ownership, context/meta transitions and late,
remapped or passthrough auxiliary inputs. Long steady streams reach II=1;
isolated context-transition bubbles remain explicitly checked. SRAM: 1024
frames, 4105 tagged bits/frame, two ports.

Placed GPT-OSS-120B BS1/BS8 passed end-to-end on 16 chiplets, native and HBM3:
exact read-address multiset, 244 outputs, 48 unique output Ends, all 96 DAM nodes
idle and at least 256 quiet-fabric cycles. Execution cycles (setup excluded):
native 40322/64865, HBM3 42357/74624. These are control/timing results with
synthetic payloads, not full numerical validation. R6 comparisons include the
complete unified IO change, not only the final retirement repair. Source hashes
and result evidence are in `results/gptoss-unified-io-r11/verification.json`.
