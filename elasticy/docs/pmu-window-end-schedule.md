# Step 6 external-token-loop scheduling regression

## Current status

The scheduling regression below is fixed by deriving occupancy from the four
pending entries. Corrected-source qualification has passed End33, storage74,
neighbor79, reordered10, pipeline10 and both full performance sweeps. All120
throughput cases match the step4/step5 baseline in save/read counts and timing,
payload/boundary correctness, and execution cycles. All57 shuffle cases match
in every result field. The full prior regression runner also passes all279 cases, with no changed
result rows: host14, remote54, wide25, mixed17, reciprocal4, resident_neighbor1,
owner1, small94 and retention69. Step6 qualification is complete.
Production source remains frozen in the manifest below. Earlier sections retain
the investigation history and do not describe the current candidate's status.

The five extra checks are also complete: empty parallel stream, archived
compiler-stream replay, and reciprocal parallel traffic with ordinary replies,
held replies, and held replies plus throttled off-chip credits. All pass on the
unchanged corrected source; evidence is `extras-slots.json`. Current-compiler
equivalence is not claimed by the archived replay.

Final regression evidence: `focused-slots.json`. The small/retention legacy
runners do not emit provenance themselves; their source, fixture, binary and log
hashes were recorded immediately after successful completion on the frozen source.

Final performance evidence: `throughput-slots.json` and `shuffle-slots.json`.
The throughput runner completed successfully (120/120, no failures), and the
comparison verified all143 production source hashes against the frozen manifest.

## Investigation history

The frozen combined candidate's PMUAccumEndRetirementTest fails elaboration with
G0041. This is a confirmed compile regression against step5, not a failing data
simulation. Original log: /private/tmp/pmu-step6-window-end-retirement/build.log.

The cycle is accum_complete -> phase7_accept_data_end_token -> phase7_store ->
phase8_accept_token -> retire_ref -> capture_ref -> phase7_accum_drain_req ->
accum_complete. The new count CReg introduces the completion-to-End urgency;
the resident drain reads its early port before completion writes that port.

Resident drain requires an empty pending window, while completion necessarily
retires a valid live entry. The isolated candidate makes this invariant explicit
in accum_complete's guard (`rg_accum_waiting`), allowing the scheduler to establish
mutual exclusion without changing resident admission or adding a pipeline stage.
This is an unverified candidate until the compile and all33 close timings pass.
Build: /private/tmp/pmu-step6-window-end-guard.log; artifacts under the same stem
without .log. Worktree: /private/tmp/elasticy-pmu-window-end.

Production source in the original window worktree remains frozen; its ongoing
full sweeps and remaining regressions qualify only that older source. Any merge
of the correction requires updated provenance and affected qualification. Do not
publish step6 until the scheduling regression and final performance gates pass.

## Counter-free candidate

The explicit guard alone still failed G0041; the shorter cycle goes directly
from capture_ref to accum_complete. The late count read in End admission remains
the source of the completion-to-End combinational dependency.

The next isolated candidate removes the redundant CReg occupancy counter.
Waiting is the OR of the four pending-entry valid bits; admission checks that the
next issue slot is invalid. Ordered retirement already invalidates that entry,
and forced End requires every entry empty. Thus the ring itself enforces the
four-request bound without separate count state. Availability is observed from
registered entries; a full window reuses a retired slot on the following cycle.
Ordinary resident operation still sees an empty window continuously.

Current build: /private/tmp/pmu-step6-window-end-slots.log, artifacts under the
same stem without .log. No passing result or performance claim yet. Original
frozen-candidate sweeps continue separately and cannot qualify these source bytes.

## Correction verified and qualification restarted

The counter-free candidate compiles and passes all33 End-close timings (0..32).
Evidence: test/results/issuer-window/end-slots.json, including exact source,
fixture and log hashes. The ring entries now supply occupancy; no new state or
pipeline stage is added to ordinary resident operation.

The older frozen candidate's runners were stopped deliberately after preserving
completed results: host14, remote54, wide25, mixed17, reciprocal parallel3 and
empty/replay checks passed; throughput73/120 and shuffle3/57 had no failures.
These are partial results for superseded hardware, not final qualification.
Stop metadata: /private/tmp/pmu-step6-window-superseded.json.

Corrected hardware is frozen in /private/tmp/pmu-step6-slots-source-hashes.json.
Current worktree is /private/tmp/elasticy-pmu-window-end. Do not modify production
source during these runs:

- /private/tmp/pmu-step6-slots-throughput{,.log,-work}: full120.
- /private/tmp/pmu-step6-slots-shuffle{,.log,-work}: full57.
- /private/tmp/pmu-step6-slots-focused.log: all279 prior cases via
  /private/tmp/pmu-run-step6-slots-focused.py.
- /private/tmp/pmu-step6-slots-targeted.log: storage74, neighbor79, reordered10,
  followed by empty/replay/reciprocal extras via pmu-step6-slots-targeted.py.
- /private/tmp/pmu-step6-slots-micro.log: full-window4, issuer timing4, same-address
  contention and owner timing, via pmu-step6-slots-micro.py. End gate has passed.

The original window worktree remains unchanged. Merge the correction only after
reviewing these results; preserve the pre-correction evidence as historical.

The corrected candidate now passes storage74, neighbor79, reordered10 and all10
pipeline microchecks. Full-window reverse completion passes all4 variants.
Issuer timing remains27/44 cycles (forced41/58), versus serial93/141 (105/153).
Owner timing remains65 cycles versus serial213; same-address contention forwards
26 updates correctly with replies withheld. The prior runner has passed host14
and remote54; remaining prior suites, extras and full sweeps are still pending.
Evidence: storage-slots.json, neighbor-slots.json, reordered-slots.json,
full-window-slots.json, timing-slots.json and micro-slots.json.

Final corrected-source shuffle qualification is complete: all57 cases pass and
match step4/step5 in every result field, including counts, boundaries and cycles.
Evidence: shuffle-slots.json. Throughput120 and remaining prior/extra suites are
still pending; do not treat this shuffle milestone as full step6 qualification.

A maintained test/run_pmu_accum_pipeline.py now reproduces all10 microchecks.
Its --no-build run against the already-qualified binaries passes all10:
/private/tmp/pmu-step6-slots-pipeline-runner. Production source is unchanged.
