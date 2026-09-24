# Parallel semantics debugging checkpoint

Branch `fix/pmu-parallel-semantics`, worktree `/private/tmp/elasticy-pmu-parallel`,
based on the step4 hardware checkpoint efcbf33c. Step4 is qualified and published at 387899b1. This branch contains the
independent cursor-rewind fix; virtual parallel traversal is next.

Reference regression `parallel_accumulation_input_contract` in buffer.rs passes
all eight combinations: 1..4 contributions, whole-matrix ar6 and per-sub-block
ar4. Both yield the same 16 reduced blocked-order tiles and stop tokens before
retile. Whole-matrix subpieces close at st4 and drain at st5; block subpieces
close at st2 and drain at st>=3, preserving outer stop levels. Reference repeat
must be 0 to avoid adding a replay dimension; the BSV fixture uses one internal
read with promotes=False for equivalent no-extra-axis behavior.

The new BSV fixture `PMUAccumParallelSemanticsTest` uses the same input streams,
then checks existing B2L row-major output and stops. Options: +copies1,
(default two), +copies3, +copies4, each with/without +subblocks. Baseline hardware
build is running (session40829), log `/private/tmp/pmu-step5-semantics-before-build.log`.
Run and preserve all eight baseline results, then correct thresholds and rewind.
Expected changes: use the shared ar-1 drain/ar-2 subpiece contract in parallel
fill/RMW/drain, and rewind the physical allocation cursor after intermediate
copies. Check singleton groups carefully: they must publish a completed matrix
without waiting for a nonexistent second contribution. Current per-matrix token
suppression may require a dedicated singleton publication path.

Reference commands (from hwsim directory):
```
HWSIM_STEP_PERF_IR=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy/hwsim/step_perf_ir CARGO_TARGET_DIR=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy/hwsim/target cargo test --offline --lib parallel_accumulation_input_contract -- --nocapture
```
Passing log: `/private/tmp/pmu-step5-reference-contract-v2.log`. Existing
`fused_pmu_then_scatter_matches_two_node` also passes. The first scratch contract
attempt used repeat1 and correctly exposed its additional stop level; changing
the fixture to no repeat fixed the test setup, not the reference implementation.

The worktree's bsc-contrib path is a local symlink for building; never include
it in commits. Cargo.lock was copied from the initialized checkout as an ignored
build dependency. No cross-tier parallel storage or request pipelining changes
have been made.

## User correction: audit downtiling before changing thresholds

The user recalls the rank offset being intentional. Do NOT assume matching
numeric ranks on manually constructed streams establishes equivalence across
backends. The new Rust tests establish only BufferNode's local convention;
the eight BSV cases using that convention all fail, but this is not yet proof
that compiler-generated parallel configurations are wrong.

Historical codegen commit c7b457b71 explicitly reverted ar-1 compensation after
it broke a downtiled layernorm (node44 output128 ->64 vs expected128). That work
was on the compiled Rust-simulator path, so audit its applicability to BSV.
Rust hardware-model commit ebc3a6587 separately replaced BSV-derived parallel
expectations with BufferNode-derived expectations; its smu.rs tests at2217ff
and2344ff show the distinction. Current prepack_df_sim passes Bufferize ar
unchanged to BufferNode; codegen also forwards ar unchanged. Need a real
post-downtiling trace and encoded configuration, not just a rank-number argument.

Only the independent rewind repair is now applied in this branch: at the existing
parallel ar-1 piece boundary, reset set/frame cursors instead of advancing past
the partial. No rank thresholds changed. Build and test the new
PMUAccumParallelRewindTest with 2/3/4 copies; prior baseline evidence is at
/private/tmp/pmu-parallel-step3-copies{3,4}.log. Reference-convention fixture
baseline results are /private/tmp/pmu-step5-semantics-before/results.json (0/8).

## Verified rewind checkpoint

The resident rewind fixture passes 2, 3, and 4 contributions on the narrow
fix, with unchanged rank thresholds. Logs: /private/tmp/pmu-step5-rewind-fix-build.log
and /private/tmp/pmu-step5-rewind-fixed-copies{3,4}.log.

The attempted compiler DF trace is not a valid arithmetic oracle: the
LargeGemmNode implementation is explicitly a passthrough stub and panics
on Closed after forwarding End. Do not treat this run as an end-to-end
proof, or alter production thresholds based on it. Diagnostic remains
uncommitted. Historical system BSV fixtures also need modernization from
the removed per-tile end-token representation.

Implementation sequence: replace physical-set accumulation traversal with
virtual chain traversal plus existing layout-head indices, preserving resident
BRAM execution. Then use owner execution for nonresident addresses while
preserving parallel stored stop metadata. Qualify local OC, neighbor, owner OC,
forced/singleton completion, repeat and reuse separately. Parallel layout
head-table bounds remain explicit; no per-page table bounded by local SRAM.

## Virtual traversal and local OC milestone

Virtual resident traversal passed 2/3/4 copies. Owner execution now handles
parallel nonresident updates with dedicated retile drain/force operations that
retain blocked stop metadata. Resident/page-crossing/spill tests pass all12
cases (1040-tile partial for spill, 2/3/4 contributions, throttled OC credits).
Evidence and frozen hashes: test/results/parallel-virtual-accum/local-storage-v1.json.
No thresholds changed. Forced End, singleton, per-block, repeat/reuse, bounds,
neighbor and owner-offchip qualification remain; this is not a release.

## Completion-mode checkpoint

All53 local-storage mode tests pass after adding singleton publication and
parallel forced-End completion. Includes whole-matrix/per-block reduction,
1..4 contributions, repeats, three successive matrices, m3, delayed output,
page crossings, off-chip partials, and throttled credits. Three negative
controls (singleton, forced End, singleton+forced End) timed out with zero
output on the preceding hardware. Logs and provenance are recorded in
test/results/parallel-virtual-accum/local-modes-v2.json.

The neighbor fixture is still building (log /private/tmp/pmu-step5-neighbor-build.log).
It picked up the completion fix on make's final dependency pass; do not treat
it as a pre-fix binary. Its production source and tests remain frozen until
build/run finishes. Next: qualify neighbors, strengthen location encoding in
input values (current scalar patterns repeat every16), then metadata, owner
eviction/off-chip, and table bounds. Refactor local fixture into shared harness
once the comparisons against its pre-fix binary are archived (53/53 now).

## Strengthened local milestone

The prior neighbor fixture passed all53 mode cases. The shared harness now
encodes indices across eight scalar lanes; its golden reduction computes lane
products independently of add_tile. All74 local cases pass, including metadata
(3 on fill, 7 on updates, logical-level reduction), outer stops, and 128 heads.
The 160-head configuration is rejected. The head count is now eight bits so
128 is representable instead of wrapping to zero; virtual cursor indices
still address the existing 128-entry table. Validator m<=2 was stale: m3/m4
are supported by matrix-trigger/self-advance. It now checks total table bounds;
four validator unit tests pass.

Current builds (hardware frozen):
- strengthened neighbor/owner-OC: /private/tmp/pmu-step5-strengthened-neighbor-build.log
- archived compiler-stream replay: /private/tmp/pmu-step5-system-replay-build.log
- reciprocal parallel: /private/tmp/pmu-step5-parallel-reciprocal-build.log
Run the neighbor suite with test/run_pmu_parallel_accum.py after build (79 cases).
Run reciprocal default, +hold, +hold +credits (expect PASS tiles=...).
Archived replay uses historical tiny_linear ar3 physical config/stream with an
external token loop and n1/m4; it does not settle current codegen equivalence.
The failed LargeGemm stub diagnostic was removed from source and retained at
/private/tmp/pmu-parallel-compiler-trace-diagnostic.rs.

## Owner off-chip and full qualification

All79 strengthened neighbor cases pass, including five owner-offchip cases
with metadata, four contributions, forced End, replay/held outputs and issuer
credit throttling. Example: spill-owner_oc-metadata-copies4-credits reports1040
correct outputs, 84 remote updates, and168 peer offchip read-credit grants.
The archived system replay also passes. Reciprocal parallel build remains
running; see /private/tmp/pmu-step5-parallel-reciprocal-build.log.

Full throughput and shuffle now running against this frozen hardware:
/private/tmp/pmu-step5-throughput{,.log,-work}
/private/tmp/pmu-step5-shuffle{,.log,-work}
Hardware hashes: /private/tmp/pmu-step5-source-hashes.json.
Do not change this worktree's production source during qualification.
Prepare step6 separately; step5 is not yet published or declared qualified.

## Frozen candidate qualification completed

All 279 prior focused cases pass. Full throughput120 and shuffle57 pass and
match step4 counts and timings exactly. Evidence: pre-empty-fix-qualification.json
in test/results/parallel-virtual-accum. Reciprocal parallel passes default,
held output, and held output with credits; archived system replay passes.

An additional empty parallel stream test timed out without emitting End. The
small fix allows empty input to arm End in parallel mode too, while preserving
the existing nonempty retirement condition. Its isolated test passes; integration
and final verification remain. The above sweep evidence predates this fix.

## Empty-stream integration checkpoint

Fix 7e8fb2fc is integrated. The cleaned regression passes on identical hardware
in the isolated worktree: zero payloads, exactly one End, 16 further quiet cycles.
Baseline timed out. Evidence: empty-stream.json. Final local74 and neighbor79
runners are active under /private/tmp/pmu-step5-final-{storage,neighbor}; the
33-case End-retirement sweep is /private/tmp/pmu-step5-final-end-retirement.
Step5 publication still awaits final verification.

Final integrated hardware is frozen for full throughput120 and shuffle57:
/private/tmp/pmu-step5-final-{throughput,shuffle}, with .log and -work siblings.
Source hashes: /private/tmp/pmu-step5-final-source-hashes.json. These supersede
pre-empty-fix evidence only when complete and compared. Do not modify production
source while the model builds use this worktree.

## Final step 5 qualification

The integrated empty-stream candidate passes local74, neighbor79, and33
End-retirement cases. Final shuffle57 and throughput120 are complete with no
failures; all measured fields match step4 exactly. Evidence is final-targeted.json,
final-shuffle.json and final-throughput.json in test/results/parallel-virtual-accum.
All143 frozen production hashes still match. Earlier279 focused checks and
reciprocal/replay tests are recorded separately with their exact source versions;
the subsequent empty-stream correction was isolated and qualified as documented.
The serial timing scratch fixtures are removed and the worktree is clean apart
from this evidence/docs update. Step5 is ready to publish; step6 remains separate.
