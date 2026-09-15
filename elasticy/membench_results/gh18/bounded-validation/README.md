# Bounded validation, 2026-09-10

Candidate10 hardware remains frozen and isolated. The 104-case earlier small sweep
is retained separately. This run adds focused checks and one controlled token-route
comparison; no performance tuning.

## Completed

- Single tile, count1 with periodic backpressure: 32 outputs, no payload mismatches, End PASS.
- Single tile, count4 with periodic backpressure: 128 outputs, no payload mismatches, End PASS.
- Same data/token input port, count1 with periodic backpressure: 32 correct outputs,
  but no output End (FAIL). The previous corrected root also fails with the same32correct outputs and missing End; this predates candidate10.
- Four internal-loop baseline fabric points (N2 and N8, limits2 and20): payload PASS.
  Only repeat count changes0→1, rank remains2. See internal-loop-comparison.json.

Baseline in the main throughput graphs uses an external fabric token loop (count0).
Internal looping improves N2 limit2 store .410256→.520325 and read .426667→.503937.
N8 read instead falls .895105→.859060. This does not support replacing every
baseline with internal looping, or attributing all short-chunk loss to transit.
The N2 external-loop trace has one-cycle spacing within every two-tile chunk,
with most inter-chunk intervals four cycles. Metric includes all such gaps.

- Remaining four standard-port checks also PASS: row-head retile, ordinary retirement128,
  backpressured retirement128, repeated/backpressured retirement512. All six standard-port
  focused tests pass. Shared count4 test was not run after shared count1 failed.

## Pending

The shared-input-port support question is awaiting the user's answer. No source fix
was attempted. Hold the expensive full build until that correctness scope is resolved.
The prepared full plan is one frozen-source build,19 representative PMU cases,
and the pinned newer naive scale1 layer. Full build has not started.
No processes remain running at this checkpoint.

No claim of full-fabric correctness for candidate10. Layer validation is dataflow
completion; arithmetic in this simulator is a placeholder.
