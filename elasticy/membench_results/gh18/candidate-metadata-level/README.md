# Current hardware candidate — integration pending

`hardware.patch` combines the current PMU work with the private configured-length
metadata End fix, internal RMU token retirement fix, and corrected metadata stop
levels. Applied to the base commit in verification.json, it exactly reproduces all
four changed files in the frozen metadata-level source. This is source-package
verification, not a claim of full-system correctness or issue completion.

The 104-point small benchmark sweep and in-progress full benchmark sweep cover
the preceding variant. The newest marker correction has focused generator and
IO/Flatten/Broadcast evidence under `../metadata-level/`. Its separate full build
and pinned-layer replay passed: the layer completed at 38,577 cycles with no
reported runtime errors. Independent arithmetic validation remains unproven;
see `../naive-scale1-metadata-level/`. Root production source still lacks the
private fixes while its original benchmark sweep runs.

The three older metadata tests now use the corrected reference-model oracle and
all pass on the private candidate. Evidence and updated test snapshots are in
../metadata-level/reconciled-tests/. Superseded sources remain archived separately.
Root production integration is still pending while the earlier full sweep runs.
