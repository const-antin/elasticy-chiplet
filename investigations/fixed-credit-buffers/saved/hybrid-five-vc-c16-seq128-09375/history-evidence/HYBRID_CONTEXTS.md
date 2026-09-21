# Context increase: short-sequence regression and Select limitation

The matched alignment-16 experiment **rejects blindly increasing contexts** on
the original short-sequence mix. Both runs use the identical hybrid model,
unchanged placement, and the same padded sequence lengths. Only context-related
instructions and matching trip-count metadata differ.

| Contexts | Reader104, cycles10000–15000 | Reader120 |
|---|---:|---:|
|8|.6400|.6400|
|16|.2004|.2004|

The 16-context rate is68.69%lower. Both trials were deliberately stopped after
the complete critical window and component diagnosis; neither is a completed
application/correctness run. Ordered reader request prefixes match exactly:
3893 requests for104 and3621 for120. The first512requests contain no added
padding in either case (the first two original sequences already have length16).
Reader120 takes5724cycles for those512outputs with16contexts, versus2076with8.
Thus the regression is not merely padding or comparing different clock windows.

## Isolated root cause

`mkUnifiedMeta` implements the production Select. In
`elasticy/src/SCU/MetaComplexControl.bsv:278–289`, a pending final-feedback discard
blocks a new emission unless that discard can execute immediately. This test
uses the feedback context, not only the context that would emit next. When trip
count is1, context0's first emission is also its last; the controller therefore
waits for its returning feedback before emitting context1's independent initial
value. Extra contexts do not hide this wait.

A fresh isolated probe uses16contexts, continuously available trigger/trip-count
inputs, an always-ready output and a fixed16-cycle feedback delay. No fabric is
present. It checks all input/output/End counts and drains the feedback.

| Trip count | Data outputs | First–last inclusive span | Largest output gap |
|---|---:|---:|---:|
|2|32|32cycles|1cycle|
|1|16|241cycles|16cycles|

The application trace corroborates the mechanism: 126 consecutive g128 emissions, cycles9123–12373, are each exactly26cycles apart. These are different context outputs, not a25-cycle round across16 concurrently circulating contexts.

This is a demonstrated component throughput deficiency for one-iteration
contexts. It is a controller readiness restriction, not proof of an interconnect
or internal PipelineFIFOF defect. The source files used by the probe are byte
identical to hybrid main; the limitation also predates the hybrid merge.

The previous isolated II=1 test used trip count32 with supplied feedback, so it
did not cover this case. The earlier arithmetic `2*16/25 = 1.28` is a concurrency
sizing estimate conditional on maintaining that recurrence behavior; it was
not a guarantee. Increasing contexts changes many length16 invocations from
trip count2 to1, exposing the missing case.

Per the user's instruction to flag deficient isolated components, no production
hardware/controller change was made. A32-context simulation was never started;
the user canceled that extension. Preparation artifacts are marked NOT_RUN.

## Follow-up authorized by user

The user requested longer sequences to avoid the one-iteration case. Matched
8/16-context runs now use all32sequence lengths128, which fits the existing
128sequence-length bound. Trip counts are16and8respectively. Instructions and
placement are otherwise reused. These are new longer-workload measurements,
not equivalent-work speedups on the original sequence mix.

Runs are explicitly capped at18000hardware cycles to measure the10000–15000
busy window. A cycle-cap exit is expected and is not application completion.
Final measurements are recorded in `hybrid-long-sequence-results.json`.

## Evidence

- `hybrid-context-test-results.json`: measured windows, matched prefixes,
  completed component probe, source hashes and stopped-run scope.
- `SelectShortTripProbe.bsv`: isolated production UnifiedMeta test harness.
- `example/out/issue52-study/component-probe-mkSelectShortTripProbe/run.log`.
- `hybrid-c{8,16}-a16-profile-analysis.json`: partial application endpoint data;
  ordinal context-round gaps may cross invocation boundaries and must not be
  interpreted as a pure carried-feedback latency for short invocations.
- `run_hybrid_long_sequences.py`: reproducible longer-workload bounded runs.

All application simulations use mocked tensor arithmetic. No numerical
attention-equivalence claim is made.
