# PMU throughput assessment — issue #33

The assessment topology is **4×4-chiplet DAM with `GRID_N=1`**, using four-bit
scalars. This is the only topology for new assessment sweeps, including shuffle.
The historical `gh18` directory name is retained; the current tracker is
https://github.com/const-antin/elasticy-integrated/issues/33.

Latest completed assessment (2026-09-16, hardware revision `fc268e3d`):
**144/144 cases passed** — 104 existing-mode cases in `dam-2026-09-16-v2/`
and 40 shuffle cases in `shuffle-dam-2026-09-16/`. All 142 existing-mode target
rates exactly reproduce the preceding DAM sweep. Compared with the older
full-fabric PDF: 57 faster, 57 unchanged, 28 slower; this changes both fabric
and revision. 72/142 rates exceed 0.9. See `dam-comparison.csv`,
`same-topology-comparison.json`, `throughput.pdf`, and `shuffle-throughput.png`.
The historical overview is preserved as `historical-throughput.pdf`.
Published results and charts:
https://github.com/const-antin/elasticy-integrated/issues/33#issuecomment-5706123892.
Only measurements and charts were published; source changes and detailed
reproduction evidence remain local.

The first shuffle launch used an invalid IO placement and was discarded.
The corrected launch completed all 40 cases. A stream-ID parser correction
was then applied to all saved captures, with 40/40 passing revalidation;
`shuffle-dam-2026-09-16/revalidation.json` preserves that audit. Final fixture
locations: data IO `(4,11)`, mask IO `(4,8)`, PMU `(5,11)`.

That archive predates the six `offset_*` fixtures added with
`ShuffleConfig.index_offset`, so it holds 40 cases and `--revalidate-only`
against it reports the new cases as missing. The index offset has been validated
on the golden model and on both Bluesim shuffle binaries (46/46 each); a fresh
assessment sweep is still needed to cover it on the full fabric.

Run the complete 104-case existing-mode matrix and every shuffle case from
the repository root (the Python environment must include matplotlib). The
shuffle count is taken from `run_shuffle_tests.cases()`, which is 46 since the
index-offset fixtures were added, so the combined assessment is 150 cases:

```sh
python3 elasticy/test/run_throughput_assessment.py \
  --work /tmp/pmu-assessment-FRESH --tag FRESH --jobs 3
```

Both work and result directories must be fresh. DAM needs local Unix sockets.
Existing-mode simulations and the shuffle build/run execute in parallel in
separate snapshots (`--jobs 3` and `--shuffle-jobs 2` by default). A shared
process lock caps the combined total at **three concurrent DAM simulations**.
The runner records model/driver/source fingerprints, per-case fixtures and
timing windows, compressed chiplet logs, and global fabric completion reports.
Results never substitute old measurements for missing or failed fresh cases.
`plot.py` uses `latest-dam.json` after a complete assessment has been plotted.
The original graph-input hashes remain available for historical comparisons.

Shuffle uses every independent golden-model fixture, each through two
configuration/run cycles. A private source snapshot replaces only the IO
literal source with file replay and adds stalls/observations to the Printer
sink. The production PMU, stage FIFOs, scheduler, interconnect, neighboring
PMUs and off-chip paths remain in the DAM model. `fixture.patch` records the
exact test-only substitutions. This is a fabric assessment, not the older
isolated wrapper/neighbor harness. The larger fabric has different spill
thresholds; isolated-test spill assertions and throughput floors do not apply.
Shuffle validates nonuniform payload order, physical and logical stop tokens,
both end tokens, and fabric completion. The shuffle chart now shows both runs
separately, using each port's `count / (last_data_cycle - first_data_cycle)`
within that run. Reconfiguration gaps are excluded; gaps within each run remain.
`shuffle-per-run.csv` and `shuffle-per-run.json` contain all 80 run measurements,
derived from the saved, validated windows without rerunning hardware. A single
flit has a zero-length window and its rate is undefined (blank CSV / JSON null).
The original whole-run measurements remain in the source `results.json`.

### Retile locality in this topology

The full chiplet grid does not pool PMU storage across chips. A retile operation
can traverse neighboring PMUs **within its chiplet**, and the PMU implementation
also has an off-chip storage path. Its dedicated allocation, link-update,
deallocation, read-request and PMU data-return networks are chiplet-local.
`src/System/ModernHeteroSystem.bsv` assigns local PMU coordinates and wires
these networks only among its own `pmu_units`. `src/System/ChipletSystem.bsv`
and `sim/dam/node/NodeWorker.bsv` connect ordinary data and credit edges across
chips, without exporting the PMU storage networks.

Thus retile input/output streams may cross chiplets, but one retile cannot
automatically borrow another chiplet's PMUs. Explicitly partitioned retile
operators on multiple chips are a different mapping. The two-PMU
`test/PMUNeighborRetileHarness.bsv` checks remote reads, distinct ordered payloads
and stop tokens in both directions; it is not a cross-chiplet test.
Retile N=512/1024 were explicitly excluded from the historical benchmark scope
and remain filtered by `test/run_throughput_sweep.py`; their omission is not
evidence of a local-only retile requirement or a measured size limit.

Existing-mode measurements retain the preceding DAM sweep's mocked tensor
reads/writes. Counts and payload values are checked, but identical zero-valued
tiles cannot establish ordering correctness. Historical topology/revision
differences must not be presented as isolated hardware regressions.

## Historical assessment notes

`throughput.pdf` and `throughput.png` now put the issue-opening measurements directly on the main overview. The original read ceiling near 0.5 is visible. A later checkpoint is explicitly labeled and is not used as the original baseline.

Issue-opening provenance: GitHub issue 18 names revision `8431eacc`. Applying its recorded reproduction-baseline.patch reconstructs source fingerprint `927709d57c580ea85f45dc3ebaae2e6959ebc2a95ac196c08313e4a07957ada1` exactly. The two committed 11-point baseline result files are byte-identical to that revision. See ../issue-open/provenance.json and issue.json.

The issue originally measured only 22 baseline cases. The historical accumulation/repeat/retile reconstruction has completed over the same 104-case full-fabric matrix used for current hardware; failures and timeouts remain explicit. Missing historical points are labeled pending, never replaced with later checkpoint timings. Only passing newly simulated cases produce throughput points. Original archived timings have no saved payload oracle.

The accepted store-overlap fix has been measured across the same matrix. The largest unfinished cases hit the configured wall-clock timeout. Each port has exactly one solid current curve, taking the newest passing measurement at each N (reclamation/handoff fix, then store-overlap fix, accumulation fix and checkpoint). The dotted curve is the issue-opening measurement. Tables identify the source revision for every current point; points not yet rerun on the newest hardware remain explicitly labeled there.

The local automatic watcher finished when the scheduled runs ended. The committed PDF is a snapshot; run plot.py to regenerate it. Reopen/reload the PDF after replacement; an already-open viewer may cache the previous file. `graph-inputs.json` records hashes of the plotted evidence.

The metric remains count / (last data cycle - first data cycle), including gaps between chunks. Accumulation shows stores only, the 0.9 line is retained, and only full-fabric results appear. Retile sizes 512 and above remain excluded. Additional internal-loop diagnostics are outside the 104-case matched sweep.

Run manually with:

```sh
/Users/nathansobotka/opt/anaconda3/bin/python membench_results/gh18/throughput-assessment/plot.py
```


Latest update: the reclamation/handoff candidate passed 26 focused full-fabric cases (22 points on the main matrix plus four internal-loop diagnostics). These points now override the previous passing measurements on the existing solid curves. The remaining points retain their earlier revision labels. All candidate timings match their small-fabric counterparts exactly; only full-fabric results feed this PDF. Evidence: `../short-profile/cleanup/attempt2/full-comparison.json`. The two N128 repeat controls passed after increasing the wall-clock timeout from 300 to 600 seconds; their timings were unchanged.


The subsequent short sweep is complete: 58/58 fresh full-fabric cases pass, spanning N1–32 across all main modes (retile N2–32), with up to14 simulations in parallel. These results take precedence over the previous 26-case gate at overlapping points; the combined candidate coverage is68 distinct cases, including four internal-loop diagnostics outside the graph matrix. The complete comparison against the preceding hardware is in `../short-profile/cleanup/attempt2/short-sweep/README.md`. The existing original dotted curves and single current solid curves are preserved.
