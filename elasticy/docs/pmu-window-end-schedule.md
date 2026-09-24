# Step 6 external-token-loop scheduling regression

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
