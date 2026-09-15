Ordinary-store improvement retained for full verification: a dedicated first-tile
store overlaps the prior ordinary chunk's metadata-only cooldown. Source is in
build/gh18-credit-admission (directory name reflects the rejected initial idea).
40/40 small cases pass, including N1/2/4/8/16, larger baseline512/1024, repeat512,
and retile128; 3/3 focused backpressure checks pass. No target-throughput
regressions in all 40 comparisons. Ordinary limit2 read: N2 .426667->.467153,
N4 .735632->.805031, N8 .895105->1.0, N16 .939450->1.0. N1 unchanged.
Credit bypass failed compiler scheduling; relaxing the general store guard had
zero overlap events. Both were rejected and archived. The dedicated rule
exercised 63 overlaps in the N2 backpressure test.
Full verification running: exec1020, build/gh18-credit-admission/verify_retained_full.py.
Status: membench_results/gh18/store-cooldown-first-tile/full-progress.json.
One build then 35 full cases. Frozen source; no further optimization during gate.

Accumulation-only increment has COMPLETED full verification: 26/26 pass, no
paired target-throughput regressions; full N2 store .351648->.520325 both limits.
Evidence: membench_results/gh18/incremental-drain-cooldown/FULL_STATUS.md.
Original 104-case checkpoint and PDF remain unchanged.


Increment patch: increment.patch. Combined patch including accumulation: combined.patch.
Small comparison: comparison.csv. Source snapshot: source.tar.gz.
