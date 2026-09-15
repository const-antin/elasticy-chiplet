# Candidate review before integration

The measured candidate remains isolated in build/gh18-selfloop-bypass-experiment.
Do not edit its source while the104-point small sweep runs.

## Established changes

- Internal token capture is independent of forwarding FIFO methods.
- CReg port0 captures; port1 presents and retires the captured token.
- External token FIFO reads are classified into a DWire so internal token
  presentation and output forwarding can cofire without a conflict-free assertion.
- Forwarding eligibility requires an action, avoiding empty-rule starvation.
- PMU head snapshots forward the current row-head write; a focused internal-loop
  regression failed before and passed after this change.

## Review items before production integration

- Clean capture-rule indentation and stale comments referring to attach_inputs.
- Document CReg port ordering beside the declarations.
- Review coincident data/token input indices: data presentation sees early state,
  token presentation sees late state. Existing measured tests use distinct inputs.
  The old implementation gave token presentation priority on a shared port;
  do not silently claim all configuration semantics have been preserved.
- Keep internal End synthesis, reference-credit refund, and repeat-final deallocation
  coupled to acceptance. Current focused tests cover backpressure and repeats.
- Retile store/read tokens still share a prioritized output. Broader tests must
  cover their overlap; passing a small shape alone was insufficient previously.
- Add a reproducible permanent version of the row-head regression when integrating;
  the current private test and its before/after logs are retained separately.
- DEBUG_PMU_L1=1 in this measured candidate. Production should use its normal flag;
  preserve exact provenance for any later validation build.

## Preliminary sweep comparison

First16 retile points (both directions,N2..256) pass. All read windows are no
longer than the corrected small control. B2L N16 store window is one cycle longer
(.986513 to.984615). This is a measured small regression, not a correctness failure.
Full-fabric and layer validation of this candidate have not been performed.
