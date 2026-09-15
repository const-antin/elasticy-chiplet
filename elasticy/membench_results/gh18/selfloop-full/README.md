# Full-fabric checks with End and internal-token fixes

The completed sweep passes all14 points and its evidence is in retained/.
The independent final audit verifies counts, one End per case, and no recognized
runtime errors; the runner checked exact mode-specific payload order.

The sweep covers eight N128 ordinary-mode/limit combinations and six retile
points (both directions at N128, N512, N1024). It uses the variant before the
metadata stop-level correction; that separate correction has focused tests and
a completed linear-layer run under ../metadata-level/ and
../naive-scale1-metadata-level/.

completed-point-audit.json records the independently rescanned completed subset,
including source/binary/harness provenance and log hashes. It is a snapshot,
not a claim that every planned case has finished. Exact payload order was checked
by the recorded mode-specific runner; the independent audit checks output counts,
end tokens, and recognized runtime errors.

Run `python3 membench_results/gh18/selfloop-full/retain.py` from the repository
to reproduce retention from the completed build results (it refuses to overwrite
the already retained package). It refuses incomplete or mixed evidence and refuses to
overwrite an existing retained/ directory. On success, retained/ contains the
measured hardware patch against 623dde1d, harness, per-case programs/instructions,
results, compressed logs, provenance, independent audit, and hash manifest.

These correctness checks do not establish throughput above 0.9. Read throughput
includes every gap from first to last output tile. See ../throughput-assessment/
for the capacity and transition-gap analysis.
