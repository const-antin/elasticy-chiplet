# Final step-4 qualification

Baseline: step 3, `029895dc08547bf962340a46c965b23347ef462e`.
Hardware: `efcbf33c`; strengthened remote fixture: `877d26cb`.

All 279 focused correctness cases pass, including 54 remote cases, 25 wide,
14 host, 17 mixed, 4 reciprocal, 1 resident-neighbor, 1 contention, 94 small,
and 69 retention cases. Source and binary provenance is in `focused.json`.
The final remote suite uses the separately built strengthened fixture; the
other suites retain their original frozen-source provenance.

All 57 shuffle results match the baseline in every result field. All 120
throughput points match baseline save/read counts, cycles, and throughput.
The comparison files contain the complete case counts and empty change lists.

The fix replaces lease-tail initialization through the shared link RegFile
port with per-page pending bits. This restores the original lease-grant
scheduling without exposing stale successors on page reuse. Four delayed-link
tests each exercise three allocation epochs with normal/forced completion
and normal/throttled credits. Removing only invalidation fails in epoch 2
with `stale successor acknowledged before held link arrived`; the final
hardware passes all four. Negative-control log:
`/private/tmp/pmu-tail-reuse-negative.log`.

Ordinary neighbor/off-chip replay remains correct (4256 outputs), improving
final output from 13757 cycles in the slow candidate to 12800. Ordinary
neighbor retile remains correct (4096 outputs), improving 16363 to 15669.
These are comparisons against the earlier slow step-4 candidate, not step 3.

Scope: nonparallel accumulation across resident, local off-chip, and
neighbor-owned storage, including owner off-chip and reciprocal traffic.
Parallel accumulation and pipelining remain steps 5 and 6; issue #54 stays open.
