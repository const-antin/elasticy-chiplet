# What the compile flow must produce

The .9375 result is an experimentally optimized **BSV program plus five-VC hardware configuration**, not a demonstrated output of today's default end-to-end compiler. This branch preserves an exact reproducible target and the transformations leading to it; it does not claim to have implemented a general automatic optimizer.

## Reproduction entry points

- `reproduce.py --out <fresh-directory>` runs the saved program on retained local binaries and requires the exact .9378/.9372 window counts.
- `rebuild_program.py --out <fresh-directory>` applies the six ordered, hashed historical deltas to the frozen compiler-generated BSV. Its output must match `PackedConfigs.bsv` byte for byte. This reconstruction was executed successfully.
- `rebuild.py --out <fresh-directory> --run` archives hardware source commit3533ff1a, applies the saved two-line VC/depth patch and passive reader logging patch, builds the model and runtime, re-encodes the BSV and requires identical instructions, then runs the same measurement. BSC, a C++ compiler, Rust/Cargo, Python3.12+, make and patch must be installed. Cargo dependencies must already be cached for its offline build. Initialize bsc-contrib at3df92cf1 and run `elasticy/sim/dam/setup_dam.py` to obtain DAM73e2b107 if missing. Neither script silently resets a dependency.
- `rebuild.py --out <fresh-directory> --prepare-only` prepares and checks sources without the long build. Continue with the same path using `--resume --run`.

`program-history/input.pb` preserves the original graph input. It is useful for future compiler integration, but running the current PNR on it is **not guaranteed** to reproduce the historical packing or placement. The byte-exact starting point is `program-history/compiler-PackedConfigs.bsv`.

## Exact retained program changes

### Packing and replay lowering

Keep the frozen compiler output's153 groups, operator assignment, SIDs, phase aliases and order. The net compiler→mobile32 change is proven to be a coordinate-only rewrite. Subsequent retained changes add operators into unused PMU slots; they do not split/merge groups or migrate existing operators.

The historical lowering removed redundant replay-once PMUs on K/V/P paths, replacing storage/reference loops with metadata promotion where semantically safe. These transformations are already represented in the frozen program. A general compiler needs to recognize the actual exclusive one-replay pattern after downtiling and preserve stop-token rank, grouping, reconfiguration cohorts and lifetime. Do not remove accumulation, reordered/retiled, passthrough or phase-storage buffers indiscriminately. The narrow single-tile optimization alone does not explain all historical replay-removal gains.

The tighter addend/score-chain repacking trials are **not retained**. In particular, g125's RepeatStatic/UnaryMap remain in g125; they are not packed into g122/g131. Their individual packed candidates regressed.

### Two inserted FIFO-PMUs

| Inserted operator | Placement | Wiring | Purpose |
|---|---|---|---|
| `g113.pmu1` passthrough Bufferize | (6,4), existing group | Data input/output1; unused token indices3; existing ch601 g107→g113 remains the same route | Absorb the early operand before its join with the slower alternate branch, returning upstream credits independently of join consumption. |
| `g25.pmu1` passthrough Bufferize | (7,7), existing group | Data input/output3; unused token indices2; retarget g105's ch591 to g25 port3, add g25→g107 input0 as ch10001 | Relay/decouple the score operand while preserving g25's existing selector/control work on its other ports. |

Both use rank1, `passthrough=True`, `size_hint=0`, `storage_limit=65535`, repeat count0/rank1, no accumulation, parallel/reordering transform or eviction priority, and no stop-level promotion. They are **not fixed-depth eight-tile FIFOs**. Passthrough suppresses reference/token generation; storage is managed through existing PMU storage/recycling/spill behavior. The high historical storage_limit literal is retained in the encoded program; fixed passthrough admission is exempt from the reference-based limit.

Automatic insertion therefore needs operator-slot, data-port, token-port, target-slot, routing, phase-lifetime and End/drain checks. Choosing an early branch requires measured or modeled whole fork/join timing, not simply a long edge. Inserting a relay on an unblocked late branch can regress performance.

### Buffers and packing changes not included

| Candidate | Status in saved solution |
|---|---|
| Selector buffers at g69 and g101 | Absent; frozen-model benefit did not reproduce on pipeline main. |
| Proposed g79 selector/operand buffer | Absent. |
| ch727 relay through g97 at (2,5) | Absent; extra latency regressed the earlier experiment. |
| ch609 detour/relay | Absent; the invalid combined trial was rejected and no validated winner retained. |
| Early g118→g119 fork through g122 PMU | Absent; regressed. |
| g116→g129 multiplier through g125 PMU | Absent; neutral busy window but final-phase retirement failed. |
| Addend buffering/repacking and alternate placements | Absent; g122/g125/g131 retain the winning baseline assignment. |
| Extra group-stage storage / two-entry bypass stages | Absent; internal stages remain one-entry PipelineFIFOF. |
| Reader reservation depth32 | Absent; it gave no speedup. |

### Placement

Use the saved typed whole-site mapping, preserving colocated phases. The earlier global refinement moves146 of153 groups relative to the frozen fresh GRID_N=2 compiler output. `placement-history.json` lists every old/new coordinate; `program-history/01-mobile32.patch` is the exact edit.

Then swap IO sites(3,0) and(1,5), moving g4/g8/g49/g128 together with their existing SIDs/order and rewriting all target locations. This reduces g128↔g129 Manhattan distance from5 to2 hops. It is the final retained placement change. The C16 and five-VC experiments do not change it.

To generate similarly good placements automatically, optimize measured directional load, full alternate operand paths, recurrence latency, credit round trips, and finite-buffer phase overlap jointly. Preserve typed sites and phase aliases. Validate actual simulation; a lower placement objective alone repeatedly failed to predict application improvement. Hybrid private-VC allocation must also be checked, since a long flow left on fallback retains its E2E window limit.

### Contexts and workload metadata

For16 contexts, change all three Selects in g110/g126/g128 from8→16 contexts and their Counter maxima2048→4096. Change two RepeatStatic counts in g17 and one in g25 from8→16. Partial changes are not valid context lowering.

For this saved benchmark, data91 contains32 sequence lengths, all128; data99 contains32 trip counts, all8 (`128/16`). The program and other data are unchanged from the saved .859 run. Expected full work is65536 tiles per reader, but measurement stops at18000cycles.

The original short-sequence mix regresses with16contexts because one-iteration Select contexts serialize behind discard. That controller limitation is not repaired here. A general compiler/runtime must use compatible context/trip-count policy or address that behavior separately; it cannot promise .9375 for arbitrary short sequences.

## Hardware/runtime selection

Compile hybrid transport with **5 total VCs =4 private +1 fallback**,10 directional slots (depth2 perVC), unchanged14fallback credits,24destination slots and internal PipelineFIFOFs. Boundary skid capacity is derived from VC count and becomes5. Flit widths become1365data/473control bits. Use a freshly built matching protocol5 model; do not relabel the four-VC binary.

Use GRID_N2,2×2chiplets, scalar simulation width4, and the recorded runtime. The benchmark bypasses aggregate chiplet-side throttling while each physical directed mesh link remains one flit/cycle. Runtime `credits=1` controls that bandwidth bucket and is **not** the compiled14-credit fallback window. Memory/tensor reads and writes are mocked.

The hardware patch is saved explicitly rather than silently changing the repository's global defaults. The compiler should select/record this model configuration alongside its program. PMU fixes and hybrid transport already exist in the pinned source; the experimental delta is the VC configuration.

## Required validation and remaining limit

Current evidence: exact frozen-BSV reconstruction; full successful model build; continuous-II1 five-VC router tests; identical program/data/runtime across four/five-VC runs; matching ordered request prefixes; and exact equality of69659reader events with and without native endpoint tracing. The measured rate is.9375 versus.8587 (+9.18%).

This does not provide full-job completion or numerical attention validation for length128. Before promoting an automatic compiler transformation, validate full drain, all logical streams/reference lifetimes, numerical results without mocked arithmetic, short/irregular sequences, and legal phase reuse.

The remaining measured bottleneck is physical link sharing: (1,4)→(1,5) is100%occupied, with several others at99.6–99.7%. Further automatic optimization must reduce or reroute shared traffic, especially g112→g115 versus g129→g128 feedback and the two g25 branches. Another VC alone cannot raise a physical link above one flit/cycle.

## Optional bottleneck tracing

`profile_model.py MODEL_DIRECTORY FRESH_PROFILE_DIRECTORY` instruments the generated native model without changing the hardware schedule. It is the same three-module instrumentation used for this result, with the five-VC field widths. The linker command is for the measured macOS toolchain; set `BLUESIM_LIB` if Bluesim is installed elsewhere.

Run `reproduce.py --out <fresh-run> --model <profile-directory> --allow-rebuilt-model`, then `analyze_profile.py <fresh-run> 16 <absolute-output-prefix>`. Use an output prefix outside this snapshot to preserve its SHA inventory. Time-zero pre-reset calls are excluded; post-startup event identities and prefix order are checked. The saved `hybrid-five-vc-c16-length128-profile-analysis.json` contains the original full derived evidence.
