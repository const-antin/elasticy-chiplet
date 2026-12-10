IO-only per-chiplet Ramulator HBM3 backend
========================================

This is an opt-in Bluesim timing/control backend. Each whole-chiplet DAM worker
owns one separate Ramulator frontend, memory system, 16 channel controllers,
refresh state, request queues, completion queues, and clock accumulator. No
memory controller or bandwidth bucket is shared across chiplets. In-process
microtests additionally verify independent clocks and completion ownership.

Scope: IO readers only. Regular-PMU storage/spill/reload and the legacy IO write
path retain their existing models. No interconnect table or link depth changes:
the local 20-connections-per-physical-link bound remains unchanged.

Path (repeated independently for each chiplet):

  IO AddressStream readers (256 outstanding slots each)
       | file ID + byte offset + width + metadata flag
       v
  BF16 physical allocation translation / two descriptor admissions per cycle
       v
  32 lane arbiters, demand-driven round robin among ready readers
       | split at 32-byte boundaries; keep requests until accepted
       v
  fair pseudochannel admission -> one isolated HBM3 stack
       | FR-FCFS / per-bank refresh / bank timing
       | out-of-order burst completion tags
       v
  bounded completion notifications -> release shared request slots early
       | mark the already-reserved per-reader return slot complete
       v
  per-reader ordered retirement (up to two readers/cycle)
       v
  functional payload image -> IO reserved output storage -> fabric consumers

Clocking and bandwidth
----------------------
Default fabric clock: 1 GHz (1,000,000 fs/cycle).
Default stack: HBM3_16Gb_8hi, HBM3_6400Mbps, 16 channels / 32 pseudochannels.
Pinned upstream get_tCK() already returns the HBM3 controller's half-CK tick.
For this preset it is rounded to 312,000 fs. An integer-femtosecond accumulator
issues every memory tick due in each fabric cycle; it never rounds to a fixed
number of memory ticks/cycle and never advances another chiplet's clock.

Default refresh: HBM34PerBankRefresh, with bank/column/SID address ordering.
Use --refresh all-bank and --address-order bank-sid-column for the old policies;
both options are accepted by hbm3_config.py and run_tests.py. Refresh stays
enabled in both production modes; NoRefresh is only a separate diagnostic.
The same logical/physical byte addresses are read exactly once; address-order
changes only their bijective mapping to DRAM hierarchy fields.

Use run_tests.py --rate and --period-fs to qualify another memory/fabric clock
pair. A gate is bound to the exact exported HBM config and fabric period. The
per-reader legacy ideal read credits are bypassed, avoiding double throttling.
There is no added fixed-latency or per-port bandwidth throttle. Multiple ready
readers share each lane fairly; an idle reader consumes no issue grants.

Physical addresses and payloads
-------------------------------
Each chiplet gets a disjoint set of file/tensor allocations in its own address
space. The same physical address on two chiplets refers to different memories.
Tensor offsets expand from compact simulation scalar bits to two bytes/BF16
scalar; scalar control metadata retains its actual width. Each required transfer
is split into 32-byte transactions. Padding is already present in generated
AddressStream shape/stride; partial-burst transfer overhead is additional and
reported separately by logical_bytes and physical_bytes.

emit_layout.py uses actual generated shape, stride, base and IndexedPulse
expert-stride expressions. It sizes the full declared expert range, not a
preselected expert wave, and rejects unknown dynamic walks. Regenerate the
manifest after recompiling/replacing a graph. Inspect its allocation hashes and
paths. Metadata must use real fixed-width LF-terminated hex images. Synthetic
zero tensor payload is explicit in the manifest and suitable only for timing /
control runs. The IO adapter tests use real tensor and metadata images.

The custom bijective mapping stripes channel, pseudochannel, bank group and
bank before a long column run. Mapping, access pattern, refresh, bank conflicts
and queue capacity all affect attainable throughput. Do not label direct
reference throughput or measured bandwidth as the stack's theoretical peak.

Bounded storage and backpressure
-------------------------------
- 256 globally outstanding tile descriptors, admitted two/cycle, with four
  slots reserved per reader (1..64 readers supported; tests cover up to 16).
- Per reader: 2 input descriptors, 4 issue descriptors, 256 ordering descriptors,
  2 retired descriptors. In-flight shared descriptors are limited to 256;
  completed descriptors may now occupy the separately reserved return slots.
  Actual IO readers reserve at most 256 returns each, including pending reads.
- Completed requests release their shared tag before ordered delivery. A slow
  earlier response cannot retain all shared tags with later completed reads.
  Each reader has a 256-entry completion-generation table; ordered delivery
  still validates its head and never exposes out-of-order data to the graph.
- One completion notification per tile, split by tag bank and first-needed
  lane: 64 queues x 128 x 8 bits (8 KiB), at most 256 occupied entries globally.
  Two collectors verify every required burst before releasing its tag.
  Same-reader collector conflicts advance the two selectors independently.
- Additional raw control storage relative to the ordered-release frontend is
  about 37.125 KiB at 16 readers: 8,000 B pending metadata, 1,280 B replicated
  first-lane lookup, 8,192 B notifications, 16,384 B completion-generation
  tables, and 4,160 B extra return-slot fields. This is a bit count, not ASIC
  area; ports, control logic, and implementation overhead are additional.
- 32 completion-tag tables, 256 entries x 32 bits each: 32 KiB/chiplet.
- Each lane reserves at most 256 backend completion entries before acceptance.
- Each reader reserves 256 output entries at issue; acknowledgement releases
  a reservation. SRAM-backed ordered occupancy ports preserve simultaneous
  drain/fill. Reconfiguration waits for all accepted responses, then may cancel
  buffered output without depending on consumer progress.
- At BF16 width, 256 output tiles are 128 KiB/reader plus message metadata.
  Sixteen readers therefore provision approximately 2 MiB of output data.
  A physical realization also needs assembly storage for at most 256 outstanding
  512-byte tiles (128 KiB), plus tags/descriptors/arbitration. This implementation
  models that finite completion reservation; functional bytes are fetched from
  the backing image on retirement. Early completion assumes data is deposited
  into the reader's already-reserved return slot, rather than retaining an
  assembly slot until ordered delivery. No additional BF16 capacity is added.
  It is NOT a synthesized BF16 data crossbar,
  PHY, or area result. Do not infer ASIC area from compact Bluesim payload bits.
- Buffers do not scale with context length. Stalled readers retain finite space;
  other readers keep progressing using their reserved slots.

Build and test, from repository root
-----------------------------------
  python3 hardware/sim/ramulator_io/build_ramulator.py \
    --root /absolute/path/ramulator --jobs 8
  python3 -B hardware/sim/ramulator_io/run_tests.py \
    --ramulator /absolute/path/ramulator --out /absolute/path/io-hbm-tests

Requires BSC, C++20, CMake and upstream build dependencies. The helper pins the
upstream commit in UPSTREAM_REVISION and records the Clang template/fmt
portability flags. Use the BSC fixes/recipe in
investigations/hierarchical-interconnect/FAST_BUILD_NOTES.txt for large nodes.

The test runner defaults to a 4 GiB GHC heap cap, compacting GC, and the BSC
stack allowance required for large elaborations. Set GHCRTS explicitly for a
larger machine. --reuse-bsv validates source/binary hashes before reuse; it
never treats an unverified old executable as a fresh build.

The test runner produces logs, measurements.json and, ONLY on success, gate.json.
It tests real Ramulator isolation/clock ratios/bounded completions; actual BSV
1/2/4/8/16-reader throughput with at least 8 MiB per case and exact burst
counts; stalled-reader progress beyond the return-window capacity;
real IO payloads, ordering, output backpressure, cancellation/reconfiguration;
and the complete IO wrapper without ideal read credits. It also checks
periodic-slot admission fairness with a separate deterministic mock, and
audits actual issued refresh commands over 64 MiB on every controller/bank.
Refresh auditing is real Ramulator; the admission mock is not an HBM model. Each throughput case
must attain at least 95% of the direct Ramulator injection reference with the
same request addresses and finite window. The independent schedulers can produce
different DRAM command histories, so the reference is a comparator, not an upper
bound. Both use FR-FCFS. Numerical BF16 layer correctness is a separate test.

Full-layer use (only after the gate passes)
------------------------------------------
  python3 hardware/sim/ramulator_io/emit_layout.py \
    --packed <hwsim/graph/PackedConfigs.bsv> \
    --routes <hwsim/spatial-attention-routes.json> \
    --manifest <step/gpt_oss_layer_manifest.json> \
    --data-dir <directory-of-flat-file-id.hex-images> \
    --scalar-bits 1 --chiplet-width 9 --chiplet-height 10 --grid 8 \
    --out <layout.json>

  python3 -B hardware/sim/ramulator_io/run_layer.py \
    --config <existing-DAM-config.json> --ramulator <ramulator-root> \
    --gate <io-hbm-tests/gate.json> --layout <layout.json> --out <new-run-dir>

The helper discards previous ideal-model selections and builds/selects the new
backend. It rejects a stale gate and mismatched prebuilt backend. Existing
chiplet-to-chiplet routes, regular PMUs and encoded programs are preserved.
Whole-chiplet uniform nodes are required; splitting one chiplet over multiple
DAM workers would require a centralized memory owner and is rejected for now.
The memory backend must remain available at its recorded runtime library path.

RAMIO_STATS prints accepted/completed physical bursts and active memory cycles.
RAMIO_CHIPLET prints owner, logical reads/bytes and physical bytes (burst*32).
RAMIO_TRACE_DIR=<existing-directory> optionally writes one CSV per chiplet with
logical file/address requests and accepted physical address/lane/tag transactions.
At 1 GHz, bytes/cycle numerically equals GB/s. Count only accepted transactions,
not retries; subtract/label initialization separately in short microbenchmarks.
