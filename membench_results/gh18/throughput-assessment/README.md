# Issue-opening versus current PMU throughput

`throughput.pdf` and `throughput.png` now put the issue-opening measurements directly on the main overview. The original read ceiling near 0.5 is visible. A later checkpoint is explicitly labeled and is not used as the original baseline.

Issue-opening provenance: GitHub issue 18 names revision `8431eacc`. Applying its recorded reproduction-baseline.patch reconstructs source fingerprint `927709d57c580ea85f45dc3ebaae2e6959ebc2a95ac196c08313e4a07957ada1` exactly. The two committed 11-point baseline result files are byte-identical to that revision. See ../issue-open/provenance.json and issue.json.

The issue originally measured only 22 baseline cases. The historical accumulation/repeat/retile reconstruction has completed over the same 104-case full-fabric matrix used for current hardware; failures and timeouts remain explicit. Missing historical points are labeled pending, never replaced with later checkpoint timings. Only passing newly simulated cases produce throughput points. Original archived timings have no saved payload oracle.

The accepted store-overlap fix has been measured across the same matrix. The largest unfinished cases hit the configured wall-clock timeout. Each port has exactly one solid current curve, taking the newest passing measurement at each N (store-overlap fix, then accumulation fix, then checkpoint). The dotted curve is the issue-opening measurement. Tables identify the source revision for every current point; points not yet rerun on the newest hardware remain explicitly labeled there.

The local automatic watcher finished when the scheduled runs ended. The committed PDF is a snapshot; run plot.py to regenerate it. Reopen/reload the PDF after replacement; an already-open viewer may cache the previous file. `graph-inputs.json` records hashes of the plotted evidence.

The metric remains count / (last data cycle - first data cycle), including gaps between chunks. Accumulation shows stores only, the 0.9 line is retained, and only full-fabric results appear. Retile sizes 512 and above remain excluded. Additional internal-loop diagnostics are outside the 104-case matched sweep.

Run manually with:

```sh
/Users/nathansobotka/opt/anaconda3/bin/python membench_results/gh18/throughput-assessment/plot.py
```
