# Elasticy chiplets — design for review

## Objective and staging

Evaluate four-way row-parallel and 2x2 spatial linear mappings on a 2x2
chiplet mesh, initially with GRID_N=1 inside each chiplet. Implement in three
stages: compiler placement/identity, independently compiled hardware and
bandwidth shaping, then numerical verification and Bluesim sweeps.
Target completion of the practical sweep by September 8, 2026, 04:00 Pacific.
No runtime or compilation-duration guarantee is implied before the pilot.

## Placement contract

Use separate optional placement metadata, not the existing execution group_id.
Represent a parallel operation's placement domain plus its shard ID. Operators
in the same domain/shard must occupy the same chiplet, not the same tile.
Distinct shards in that domain must occupy distinct chiplets. Separate domains
may reuse chiplets. Untagged operators retain unconstrained placement.

Carry metadata from Python through step_perf_ir, simple_step_perf_parser, all
lowering/downtiling descendants, and packing. Reject incompatible packing and
infeasible placements with explicit diagnostics. Simulated annealing chooses
physical chiplets and local tiles: no Python pinning to coordinates. Enforce
constraints in initial placement and every move, with a final legality check.
Add a configurable modest cross-chiplet traffic-volume penalty to placement
cost. Fix placement and routing throughout each bandwidth sweep.

Spatial ownership: each cell owns its weight reader/address-generation and
GEMM; the first cell in each logical row owns that row's activation reader;
local partial-result cells own their downward adders. One bottom-row shard
owns final reassembly/store. Broadcast helpers belong to their emitting cell.
Row TP assigns shard-local loads and GEMMs to their respective shards, with
reduction helpers assigned explicitly to participating shards.

## Location-local stream IDs

After physical placement, allocate dense ascending IDs starting at zero per
global physical location, consistently across execution contexts. Update all
configuration, routing, credit, scheduling, table, and trace references.
Audit cache/off-chip addressing and any maps currently keyed only by StreamID:
IDs reused at different locations must not alias globally identified objects.
Keep graph/operator identities separate from scheduler-local identities.

Make scheduler capacity configurable, targeting 10 local streams. Reject
overflow before emitting instructions; do not silently truncate IDs. A
non-power-of-two capacity requires explicit bounds checks. Existing IO, CU,
GEMM, and PMU groups instantiate local schedulers; audit META's distinct
configuration path rather than assuming identical scheduler structure.

## Hardware composition

Add a chiplet-system BSV top using independently synthesized
ModernHeteroSystem modules with chiplet_grid_x, chiplet_grid_y, and GRID_N
hardware parameters. Reuse the existing global-coordinate offsets and
boundary data/credit interfaces. Derive chiplet offsets from actual local
fabric width/height, not GRID_N alone. Audit coordinate bit widths, routing,
instruction addressing, termination, and shared simulation backing stores.
The top programs instructions into their owning chiplets and accounts for
whole-system completion. Preserve reusable compilation boundaries.

Each chiplet has its normal local resources and its own off-chip credit hub,
configured for one physical read and one physical write credit each cycle.
User refinement: all traditional off-chip read/write refill rates, bucket
caps, and per-transfer credit costs are one, including non-chiplet defaults.
Keep existing off-chip accounting semantics unless verification exposes a
necessary mismatch with this configuration.

## Inter-chiplet bandwidth

Eight independent budgets per chiplet: ingress and egress for each of north,
south, east, and west. Each budget is shared across all physical data ports
on that side, not across other sides or chiplets. A transfer requires both
source-side egress and destination-side ingress eligibility, plus normal
flow-control readiness. Only physical data-channel transfers are charged;
credit-return channels remain unthrottled.

Each budget supplies C grants every P cycles. Demand-driven round-robin
arbitration allocates grants only to ports with waiting data. Each port may
retain at most one bandwidth credit; excess grants are discarded. There is
no accumulating shared token pool. Held credits can permit a bounded burst;
the implementation and tests must not claim a strict per-cycle transfer cap
in the presence of such held credits. Multiple distinct ports can receive
grants in one cycle. Never consume a physical transfer or lose flow-control
credits when bandwidth or the downstream link is unavailable.

Read all C/P settings from chiplet_bandwidth.hex at simulation startup, with
explicit unthrottled baseline mode and validation of invalid periods/rates.
Support independent directional values; initial sweeps use uniform values.
One Bluesim executable per hardware configuration serves all sweep points.
Changing the hex file must not invoke BSV compilation, hwsim, or PnR.

## Workloads and measurement

Both programs expose build_graph in example/programs and compute identical
seeded X @ W.T with X=[16,K], W=[N,K]. Compare four-way K/row TP and a 2x2
K-by-N spatial grid with independent activation reads per logical grid row
and private weight readers per cell. All shards use parallel_factor=1.

Start with K=N=1024. The aspirational real-model workload is Qwen3-32B's MLP
down-projection, K=25600 and N=5120; use synthetic values without downloading
weights. Source: https://huggingface.co/Qwen/Qwen3-32B/blob/main/config.json
Label reduced workloads explicitly; do not present them as full model sizes.

Measure pilot baseline and throttled Bluesim wall times before selecting the
largest practical common dimensions and roughly 8–10 sweep points. Account
for compile time, validation, slow low-bandwidth runs, and plotting. Run
simulations sequentially. Use timeouts and label incomplete points instead
of treating them as completed executions. Sweep independently for each fixed
mapping, using its own unthrottled baseline. Report raw execution cycles,
wall time, bandwidth configuration, correctness, and normalized cycles.
Significant degradation means cycles >= 1.2 times that mapping's baseline.
Provide CSV and plots; retain commands, seeds, executable/config hashes,
placement, and logs so measurements are reproducible.

User refinement after the spatial sweep: time-box investigation of the
spatial C=1/P=4 PMU stall. If it is not a straightforward fix, retain that
run's timeout/logs and explicitly exclude it as PMU-buggy; proceed to decode
without requiring a PMU repair. Do not present the excluded point as a valid
measurement or the sweep as entirely passing.

## Verification gates

1. Metadata serialization, lowering inheritance, packing compatibility,
   legal annealing moves, independent domains, and impossible placements.
2. Location-local ID reuse across locations without reference or memory
   aliasing; capacity overflow and mixed-context checks.
3. Small BSV arbiter/link tests: asymmetric sides, shared multi-port budgets,
   fractional/multiple grants, one-credit caps, fairness, backpressure,
   unthrottled credit channels, and runtime reload across executable runs.
4. Small end-to-end graphs checked against torch and step-perf, followed by
   compiled chiplet Bluesim numerical checks and whole-system termination.
5. Verify executable reuse and immutable mapping across every sweep point;
   distinguish compilation cost, instruction loading, and execution cycles.

## Approach trade-offs

Recommended: explicit shard metadata, constrained annealing, and separately
synthesized chiplets with external link shapers. This preserves compiler
freedom and isolates runtime bandwidth settings from expensive builds.
Hard-coded physical shard coordinates are simpler but violate the requested
placer ownership. A monolithic expanded fabric with throttled boundary links
could approximate traffic but would not provide the requested independent
chiplet compilation boundaries.

## Workspace safety

## Follow-on: decode attention

After the two GEMM mappings and sweeps, inspect the step_tl branch
feature/combined-sequence-kv-tp and its matching parent example. Adapt the
combined sequence/KV tensor-parallel decode attention to the same placement
domain/shard annotations and chiplet system. Work only on new isolated
branches; do not alter the source branch. Preserve sequence-block reduction,
global normalization, and late V-shard reassembly. Start with its small
configuration, check numerical equivalence, lowering inheritance, legal
placement, and Bluesim termination. Report this separately from the GEMM
sweeps, and do not imply full-size attention or a sweep was verified unless
it actually ran.

User refinement: first try the current 2x2 chiplets with GRID_N=1. If decode
does not fit, increasing to 4x4 chiplets (four per direction) or increasing
GRID_N is authorized. Measure compilation feasibility before committing to a
long larger-topology build. Keep the completed GEMM sweep hardware unchanged;
a larger decode topology needs a separate build configuration and executable.

## Workspace safety (continued)

Use feature/elasticy-chiplets in isolated parent and step_tl/hwsim/elasticy
worktrees, based on the currently checked-out submodule revisions. Carry
only the existing spatial_activation_reads implementation and its tests as
an explicit prerequisite; preserve unrelated normal-checkout changes.
No pushes or pull requests are part of this request.
