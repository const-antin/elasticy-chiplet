# IO FIFO prefetch using existing neighbor PMU pages

The asynchronous IO loader now leases existing neighbor SRAM through the normal
PMU space-request/space-response protocol when its local SRAM is full. Self and
IndexedPulse keep their common IO load path. Input and output contexts remain
independent: B can prefetch while A still owns the output.

## Storage and ownership

Each PMU still has 1,024 physical 512-byte payload frames. Neither a second data
RAM nor a large pre-PMU FIFO is added. The existing four-entry payload response
pipeline is unchanged. Added state is page-owner/address metadata, allocation
state, and four expected-response addresses.

The logical FIFO page table is configurable with `PMU_FIFO_PAGE_SLOTS` (default
1,024 page slots, eight frames per page). Its default logical ceiling is 8,192
tiles / 4 MiB, **not** a new physical allocation. Slots must be a power of two and
cover local SRAM. Actual admission also requires an allocated physical page and
available logical capacity. Explicit IO prefetch quotas continue to apply.

Pages map either to an existing local SRAM set or to an existing neighbor
`VPReference`. A single direction is queried per allocation transaction, rotating
through enabled directions. An unsuccessful FIFO allocation does not fall back
to off-chip payload storage; it applies backpressure. The ordinary linked PMU
allocator retains its existing spill behavior. Borrowed FIFO pages use eviction
rank zero; the existing strict-greater-than eviction policy cannot evict them.

Writes use the existing NoC store path. Reads use bounded single-frame requests
and the existing four response slots. Outstanding reads stay within one physical
page, avoiding response reordering across different owners. A page cannot be
freed until all its reserved/live frames have been consumed. Fully consumed
pages are reclaimed directly at the release frontier; a background sweep
reclaims unused leases and partial tails. Deallocation uses the existing PMU
protocol. Reconfiguration does not reset the lease tables or old output context.

## Measurement definition

“Effective prefetch capacity accessible from one IO-unit” is the number of real
512-byte off-chip read tiles admitted with the external output blocked. This is
an IO-group measurement, including its existing shallow pipeline; it is not an
assertion that every admitted tile is simultaneously resident in SRAM.

The native Bluesim fixtures instantiate one real IO-PSG and zero, one, or two
enabled neighbor PMUs, with unchanged physical SRAM geometry. Neighbor channels
are directly connected at up to one message per cycle. This is not a routed
whole-chip or HBM timing measurement. Output is blocked through cycle 29,999;
capacity is checked at 29,000, after the fill plateau. The same run then drains
all three contexts and checks every payload word, address, stop tag, destination,
context order, and exactly one End per context. Spill/reload requests are fatal.

Page-granular ownership can leave a partially consumed page unavailable for a
new logical page. Therefore a blocked-output plateau need not include all four
extra output-pipeline positions seen in the old local circular-address test.
Report the measured plateau separately from physical SRAM size.

II is measured from actual accepted off-chip requests. Report local and neighbor
fill regions separately. Do not include the deliberately blocked capacity pause
in a claimed sustained-load II. The remote output response window and page
transitions can also limit drain throughput; successful capacity tests alone do
not imply II=1.

## Reproduction

Use a no-space symlink because the Bluesim final linker mishandles output paths
containing spaces. The build runner verifies source, test, and binary hashes
before reusing an existing executable.

```sh
ln -s "$PWD" /tmp/io-prefetch-neighbor-repro
export IO_PREFETCH_BUILD_ALIAS=/tmp/io-prefetch-neighbor-repro
python3 scripts/run_prefetch_neighbor_capacity.py --top IOPrefetchLocalCapacityTest --name local
python3 scripts/run_prefetch_neighbor_capacity.py --name one-neighbor
python3 scripts/run_prefetch_neighbor_capacity.py --top IOPrefetchTwoNeighborsTest --name two-neighbors
python3 scripts/run_prefetch_neighbor_capacity.py --top IOPrefetchNeighborWrapTest --name wrap
python3 scripts/run_prefetch_neighbor_capacity.py --top IOPrefetchNeighborIndexedTest --name indexed-neighbor
python3 scripts/run_prefetch_neighbor_capacity.py --skip-build --name stalled +meta +response-stalls +output-stalls
python3 scripts/run_prefetch_neighbor_capacity.py --top PMUFifoContextsTest --name fifo-contexts
python3 scripts/run_prefetch_neighbor_capacity.py --top PMUFifoReplayTest --name fifo-replay
python3 scripts/run_prefetch_neighbor_capacity.py --top PMUFifoSaturatedReplayTest --name saturated-replay
python3 scripts/run_prefetch_neighbor_capacity.py --top PMUNeighborTileCreditTest --name legacy-neighbor
python3 scripts/analyze_prefetch_neighbor_capacity.py --out outputs/io-prefetch-neighbor
```

The compile uses `SIM_SCALAR_BITS=16` (real 4,096-bit payloads),
`ADDRESS_STREAM_EXTERNAL_MEMORY`, `IO_PMU_TRACE`, and the current native
Bluespec hardware library. The wrap case transfers 9,235 tiles with partial
pages and crosses the 8,192-tile logical address window. The IndexedPulse case
uses two independently triggered blocks per context. Regression tests cover
local delayed responses, empty contexts, linked replay, saturation, and existing
neighbor spill/reload credit handling.

## grid_n=2 integration measurement

`IOPrefetchGrid2CapacityTest` instantiates the production memory subsystem:
10 standalone/scan-group PMUs, 12 MMU-buffer PMUs, and six IO-buffer PMUs (28 total,
14 MiB payload SRAM), including the full tested source IO PSG. Inactive compute
pipelines are omitted. The memory endpoints use the exact coordinate and
control-link blocks from `ModernHeteroSystem.bsv`, plus the production
`mkNeighborMesh_PMUGrid` (6 x 5 routers, including two forwarding-only holes).
The IO output ends at the testbench handshake/data sink. This measures neighbor
memory transport, not placed program execution or a model of DRAM timing.

The build sets `PMU_FIFO_PAGE_SLOTS=4096`, giving a 32,768-tile logical ceiling
above the installed 28,672-tile SRAM capacity. Filling continues until no new
read has been admitted for 8,192 cycles; the output remains blocked for another
1,024 cycles, then drains. A, B, and C contain 1,024 / 32,768 / 1,024 tiles,
respectively. Thus the complete test also crosses the logical address wrap.
Every off-chip storage-spill/reload request is an error.

```sh
python3 scripts/run_prefetch_neighbor_capacity.py --grid2 --top IOPrefetchGrid2CapacityTest --name grid2
python3 scripts/analyze_prefetch_grid2.py --out outputs/io-prefetch-neighbor
```

The runner uses a separate `build-grid2` cache and `-O1` native C++ compilation.
The two huge top-model/schedule files use the documented `-O0` GlobalISel-CSE
workaround; their source hashes and exact compiler flags are recorded. This
changes host execution cost, not simulated cycle semantics.
Existing unused borrowed append/prefetch spares are transferred into FIFO leases
under pressure; they are not counted as new SRAM and are never double-owned.

## Replay accounting regression

Replay capacity is booked from the accepted input offer (`fifo_replay_commit`),
not by looking at the response FIFO head again. This keeps bookkeeping independent
of concurrent SRAM response capture. Otherwise BSC can serialize the accounting
rule against a store while still retiring the payload, underflowing the logical
capacity counter. The saturated replay runner additionally checks the compiled
counter every cycle via Bluesim Tcl: live chunks must stay in [0, 1], all 2,048
tiles and the End must complete. The pre-fix negative control underflows at cycle
4,131; the corrected version completes with the invariant intact.

On macOS, the Grid2 runner launches Bluesim with a process-scoped pthread stack
shim (16 MiB per host worker). The native runtime's default approximately 544 KiB
worker stack overflows before cycle zero on this large generated schedule. This
is host simulator stack, not extra hardware payload memory. The shim source and
binary hash are recorded; other processes and global BSC installation are untouched.

## Measured Grid2 result (2026-12-01)

The cold-start blocked-output plateau was 8,392 tiles (4.09765625 MiB).
The allocator snapshot still had free PMUs; do not call this physical SRAM
exhaustion. During simultaneous refill/drain, outstanding payload reached
14,140 tiles (6.904296875 MiB), a different metric. Local initial input II was
1; neighbor-only initial fill II was 1.291570517; whole-run drain II was
3.899612236. All 34,816 tiles and three Ends passed, with zero spill/reload
or eviction. End-to-end neighbor II=1 is not yet achieved.
