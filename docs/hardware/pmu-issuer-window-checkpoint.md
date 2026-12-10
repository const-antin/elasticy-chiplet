# Historical counter-based issuer-window checkpoint

This records the superseded counter-based candidate. It subsequently failed
End-retirement elaboration; its runners were deliberately stopped and their
partial results do not qualify the final implementation. The corrected design
uses the four pending entries as occupancy state. See [current qualification](pmu-window-end-schedule.md)
and [the pipeline design](pmu-accumulation-pipeline.md) for the current candidate.

Worktree /private/tmp/elasticy-pmu-window, branch feat/pmu-accum-window.
Includes the owner pipeline plus the integrated step5 empty-stream correction.

Four ring slots hold outstanding virtual addresses, publication metadata and
completed responses. Admission forbids duplicate live addresses. Response matching
uses the owner-qualified virtual address; slot retirement remains in issue order.
Owner request/completion capacity covers four requests per physical issuer.
Local result buffering also covers four. Existing resident execution waits for
slow requests to retire and retains its direct BRAM path.

Advance before acknowledgement only at known rewind or parallel head boundaries.
Unknown successors block admission until their completion retires. Final drain
blocks further admission and cannot publish until all earlier updates retire.
Off-chip memory execution remains serialized and credit controlled.

Builds:
- /private/tmp/pmu-step6-window-build.log: existing neighbor smoke test.
- /private/tmp/pmu-step6-window-reorder-build.log: spill/copies3 with deliberately
  held acknowledgement. Retry bounded holds at dependency-blocked positions;
  require a later acknowledgement to overtake one held reply, then verify all
  output values, metadata, and End. No claim of passing yet.

The shared harness now takes an explicit reorder-completions parameter; normal
storage/neighbor wrappers disable it. Source is not qualified. Need compilation,
all storage/neighbor modes, reordered/repeat/forced/reused cases, reciprocal
backpressure, prior regressions, and resident/full performance qualification.

Owner-only timing (same test on serial and owner-pipeline hardware): 35 same-address
updates completed in 213 versus 65 cycles with correct readback. 26 pipelined
admissions and forwards prove activity. This is a contention microbenchmark,
not evidence for every remote workload or this issuer-window revision.

First elaboration rejected mixed CReg ports inside forced-End admission: the
rule checked the early outstanding-count port and incremented the later port.
Its empty-window guard now uses the admission port consistently. Rebuild log:
/private/tmp/pmu-step6-window-v2-build.log. This is a compiler scheduling fix,
not a verified runtime result. Reorder build may need rerunning after its
first elaboration finishes; do not mistake the initial error log for a live
process. Keep the window candidate separate until tests pass.

## First runtime results

Corrected build passes the default neighbor smoke test and all 79 neighbor
mode cases, including owner off-chip updates. Evidence: test/results/issuer-window/neighbor-v1.json.
Local storage suite is building: /private/tmp/pmu-step6-window-storage.log.
Reorder fixture is linking: /private/tmp/pmu-step6-window-reorder-v2-build.log.

PMUAccumWindowFullTest additionally reserves all issuer SRAM, places four
one-tile heads on a real peer, withholds all four acknowledgements, then returns
them in reverse order. Three/four contributions exercise ring reuse and same-
address serialization; +force adds a final forced-End update. Test requires
all acknowledgements before output publication. Build: /private/tmp/pmu-step6-window-full-build.log.
No full-window result is claimed until it passes.

## Coverage correction

The initial reordered spill run produced correct values but failed its required
reordering assertion. It is not concurrency qualification. The fixture now
reserves issuer SRAM before configuration to force adjacent heads remote;
rebuild /private/tmp/pmu-step6-window-reorder-v3-build.log. The full-window fixture
needed explicit two-bit vector indexes; rebuild /private/tmp/pmu-step6-window-full-v2-build.log.

The local storage build was linking while the shared harness changed (normal
mode elaborates out the new reservation). Rebuild its final fixture before
recording final provenance; do not attribute its intermediate result to the
new harness bytes. The runner now rejects source changes during future builds.

Final-harness local storage rerun passes all 74 cases; evidence storage-v2.json.
The combined hardware's prior suites run via /private/tmp/pmu-run-step6-window-focused.py
(log pmu-step6-window-focused.log). The older owner-only runner is separate and
its results must not be attributed to the issuer-window hardware.

## Full window verified

All four full-window variants pass: default/copies4, each with ordinary or forced
End. Eight/twelve data updates and nine/thirteen including forced close complete
with reverse-order acknowledgements. Overlap counts are six/nine; all four
outputs and their stops pass, with no publication before required replies.
Evidence: test/results/issuer-window/full-window.json. This establishes actual
four-slot concurrency, ring reuse, same-address ordering across contributions,
and final-update/End correctness for this focused fixture.

## Combined performance freeze

Production source hashes: /private/tmp/pmu-step6-window-source-hashes.json.
Full throughput and shuffle are running in /private/tmp/pmu-step6-window-{throughput,shuffle},
with .log and -work siblings. Do not edit production hardware during these builds.
Additional empty-stream, archived replay, reciprocal held-output, and End-retirement
checks run via /private/tmp/pmu-step6-window-extras.py (log with .log suffix).
These complement the nine prior suites in pmu-step6-window-focused.log.

All ten reordered spill modes now pass with forced remote placement, including
owner off-chip storage, metadata, forced End, repeats, reused matrices, held
outputs and credit throttling. Each requires a later acknowledgement to overtake
a held reply and then checks all data and metadata. Evidence: reordered-modes.json.

## End-to-end issuer timing

The full-window fixture body is now shared as PMUAccumWindowHarness. The existing
full test selects reverse completion; PMUAccumWindowTimingTest accepts replies
continuously and reports cycles from first remote update to last reply. Identical
fixtures are building against final step5 and the combined candidate:
/private/tmp/pmu-step6-issuer-timing-{serial,window}.log. These complement the
35-issuer owner microbenchmark; no issuer speedup is claimed before measurement.
Rebuild/recheck the reverse-completion wrapper after this test-only refactor.
Production source remains frozen and unchanged.

## Qualification continuation

Both frozen production manifests still match all 143 recorded files. The
combined extra runner has passed empty parallel input and archived system replay;
reciprocal cases are next. The combined prior-suite runner passed host and is
building/running remote. Full throughput/shuffle models are still building.

The shared-harness reverse-completion wrapper is rebuilding in
/private/tmp/pmu-step6-window-full-v3-build.log. The serial and window timing
builds remain live. /private/tmp/pmu-step6-issuer-final-cases.py waits for each
build's success marker, then checks default, copies4, forced End and copies4 with
forced End. Results and exact fixture/source hashes go to
/private/tmp/pmu-step6-issuer-final-cases; the sibling .log records progress.
Review these results before updating checked-in performance evidence. The serial
checkout's two untracked timing fixture files must remain until this runner is
done, then be removed before step5 publication.

Secondary PR review is checkpointed separately in pmu-pr-review.md. PR70 was
closed at the user's request because main already contains its fix. No secondary
PR production changes were applied to either frozen candidate.

The superseded owner-only focused runner (/private/tmp/pmu-run-step6-focused.py,
old branch without the final issuer window) was stopped deliberately to free CPU
for final qualification. Its completed intermediate results remain available;
its partial run is not final-candidate evidence. The combined runner and both
full sweeps continue. Latest step5 sweep checkpoint: 103/120, no failures.

Shared-harness requalification is complete: all four reverse-completion cases
pass (full-window-v3.json), and all eight serial/window timing cases pass
(timing.json). The temporary serial timing fixture copies have been removed
after comparison. The combined prior runner has passed host14 and remote54
and moved to wide. Step5 full throughput remains at119/120 with no failures.
