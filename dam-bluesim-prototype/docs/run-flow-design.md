# Cached DAM backend for run_flow

User decisions (2026-09-09): add an explicit backend option, preserve the current
default, automatically build/cache compatible chiplet models, support local
GRID_N variants with GRID_N=1 validated first, take mesh dimensions from existing
--chiplet-grid-x/y options, preserve bandwidth controls, and retain the small
program-specific instruction-encoder compilation.

The first end-to-end acceptance workload is a small tiny_linear chiplet program.
Validate the same cached GRID_N=1 binary at 2x2 and 4x4 placements. Validate the
generalized transport with a GRID_N=2 model or equivalent focused hardware test;
do not claim all possible large configurations were compiled.

## Interfaces and ownership

The existing toy and fixed-budget chiplet demos remain usable. Add a separate
`fabric CONFIG.json` command for production-flow execution, so old binaries and
benchmark artifacts are preserved.

`chiplets/build_node.py --grid-n N --build-dir DIR --opt-level O --jobs J` builds
DIR/node, DIR/node.so, DIR/stackfix.dylib (or .so), and DIR/model.json. Isolate all
BSV and C++ caches by hardware configuration. `model.json` records grid_n,
width, height, lanes, data_words, config_words and protocol_version=2. The fixed
hardware coordinate capacity is 64 in each axis; reject impossible geometry.

`src/node_worker.rs` provides NodeWorker with the same lifecycle as ChipletWorker:
spawn(executable, data_dir, log), pid(), set_location(x,y),
step(opcode, config:&[u32], inputs:&[(u32,Vec<u32>)], ready:&[bool]), finish().
Its public hello has lanes/data_words/config_words/width/height u32 fields;
NodeReply has cycle:u64, status:u32, received:Vec<bool>, outputs:Vec<(u32,Vec<u32>)>.
The received/ready vectors have exactly hello.lanes entries. Protocol v2 must
support more than 64 lanes; n=2 already has 88. Use checked wide BDPI declarations
and packed word masks (maximum 1024 lanes covers all geometries fitting 64x64).
Preserve one-time hardware location acknowledgment before loading/start.

`src/fabric.rs` exports run(&Path)->Result<()> reading a JSON config with:
grid_x, grid_y, grid_n, model (absolute executable path), instructions (absolute),
data_dir, run_dir, credits, period, bypass, max_cycles, epoch_cycles, quiet_cycles.
Defaults: credits=1, period=1, bypass=false, max_cycles=1000000,
epoch_cycles=256, quiet_cycles=20. Bounds and coordinate/ABI compatibility are
checked before starting workers. One source model is reused by every instance.

`scripts/dam_backend.py` owns model selection/cache, runtime config creation,
driver build caching, launch, report checks and merged analysis-compatible logs.
`run_flow.py` adds --elasticy-backend {bluesim,dam}, default bluesim, and optional
--dam-max-cycles/--dam-timeout-secs. DAM requires chiplet mode and rejects FPGA.
Existing Phase A stays intact. Programs run with step/ as data_dir, preserving
instructions and tensor/metadata files. Reports/logs live below hwsim/dam/ and
the merged log remains hwsim/elasticy_bluesim.log, preserving AW_TRACE lines,
ERROR lines and CHIPLET_EXECUTION_CYCLES completion information.

## Cache contract

The key includes GRID_N, BSV sources/dependencies, adapter sources, protocol,
compiler identity, architecture and compile optimization. It excludes mesh,
coordinates, instructions, tensors and bandwidth settings. Verify model/helper
hashes on cache hits, build into a temporary directory then publish atomically,
and avoid duplicate builds through a per-key lock. Never reuse a partial or
incompatible artifact. Keep artifacts in a repository-local ignored cache.
Warm runs may rebuild the small instruction encoder, but must not rebuild the
hardware model or invoke its builder when the key and hashes match.

## Transport and bandwidth

Keep depth-20 data and credit channels with minimum one-cycle transport latency.
Geometry determines lane wiring; credits use the second half of the lane space.
The wire map remains left/right/top/bottom, two sublanes per edge router.

Port bandwidth faithfully mirrors ChipletBandwidth.bsv: persistent held bit per
port, periodic C refill opportunities, round-robin allocation, consumption only
on actual transfer, same-cycle replacement available next cycle, and bypass.
Keep both paired source-egress and target-ingress budgets in the receiver
context: every directional physical side has exactly one peer, so this owns all
traffic charged to either budget. Request from every nonempty data lane before
grant filtering; pass only doubly-granted lanes to the hardware; update both
budgets from received bits after stepping. Credit lanes remain unthrottled.
Pad north/south budget ports to 2*max(width,height), like the production arbiter.
The source-side queue is depth20 rather than the production pipeline FIFO;
do not claim identical end-to-end cycles to that different transport model.

Use a deterministic startup: location cycle0, config broadcast from9, start at
max(9+instruction_count,8*node_count+1). Budgets are disabled until cycle
8*node_count, matching production bandwidth-settings readiness, then tick at
every logical cycle regardless of traffic. Mesh and rate changes need no build.

## Completion and failure

Run in epochs, preserving parallelism within each epoch. Every node publishes
DAM time E after finishing [previous_E,E) before waiting at the epoch boundary;
this permits peers to complete without demanding future simulation. Combine
per-cycle finished/idle flags and send/receive counts to detect a globally quiet
suffix with no outstanding boundary messages after start. Stop all nodes at the
same epoch boundary once the suffix lasts quiet_cycles. Report the beginning of
the suffix as completion, and the actual executed budget separately. Avoid
unbounded per-cycle/event history for long programs.

Coordination must be abortable on worker errors; do not leave peers stuck in an
ordinary barrier after one participant fails. A top-level wall timeout must kill
the complete driver/worker process group. Hitting max_cycles without completion
is failure, not a passing run. Inspect hardware error markers even on exit0.
As with the demo, hardware finished/idle plus boundary quiescence is the completion
contract; acceptance additionally verifies complete output streams/end markers.

## Validation

Test geometry/ABI beyond64 lanes, malformed frames and cleanup; cross-check Rust
bandwidth traces against the existing BSV arbiter including held grants, blocked
receivers, zero credits, bypass and period phase. Test epoch stopping and failures.
Test CLI defaults, invalid combinations, cache hit/invalidation/incomplete build,
asset staging and log preservation. Run real tiny_linear through PnR/encoding/DAM
and existing analysis. Run changed mesh/rates with identical model hashes.
