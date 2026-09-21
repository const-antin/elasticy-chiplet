# GH18 measurement evidence

`small/` contains the complete clean 104-point sweep of the production PMU/RMU
on the small fabric fixture:

| Mode | Validated points |
|---|---:|
| Baseline store/read | 22 |
| Chunk accumulation | 22 |
| Group accumulation | 22 |
| Repeat | 22 |
| Linear-to-blocked retile | 8 |
| Blocked-to-linear retile | 8 |

Every point passed exact input/output count and mode-specific payload checks.
The independent log scan in `small-audit.json` found no runtime errors.
Throughput uses the unchanged first-to-last-data-flit window, including gaps.
A correctness pass does not imply that the point exceeds 0.9 tiles/cycle.

Each result JSON records source, simulator, and harness SHA256 fingerprints.
Per-point encoded instructions (`instructions.hex`) are retained so a point can
be replayed without a rebuild. Generated BSV programs, encoding and simulation
logs, runtime directories, and machine-specific binaries are omitted -- a run
regenerates them, and the fingerprints above are what tie a result to its
source.

`provenance.json` identifies the base commit. `measured-hardware.patch` records
the PMU/RMU source changes used for these measurements, before the separately
tested MetaDataGen termination fix. Older results whose logs contain R0002
are not included here.

The small fixture has no neighbor PMUs. It covers local memory and off-chip
spill, but does not establish full-grid correctness or performance. Full-grid
results and integration status are reported in `../../GH18_STATUS.md` and will
be retained separately when their sweep finishes.

See `../../membench.md` for mode definitions, payload oracles, geometry, and
reproduction commands. Recreate plots from retained measurements with:

```sh
python3 membench.py --system small --output membench_results/gh18 --plot-only
```

Add `--mode accum_chunk`, `accum_group`, `repeat`, `retile_l2b`, or `retile_b2l`
to plot the other modes.
