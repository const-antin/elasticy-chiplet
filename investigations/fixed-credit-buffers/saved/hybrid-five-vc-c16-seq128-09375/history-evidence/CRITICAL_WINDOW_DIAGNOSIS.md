# Critical-window diagnosis: unchanged best validated placement

Program: `upstream-fifo-score-feedback-near`; upstream hardware 70e7237,
14 VC credits, one-entry internal PipelineFIFOFs, eight contexts.
No further placement candidate was run for this diagnosis. The passive profile completed
in 36515 execution cycles, matching the main model, with 15104 tiles and one
End per reader. Window reader rates also match: .5928 and .5930.

## Finding

The strongest evidence is latency and reconvergent-branch imbalance, with
credit backpressure on early branches. There is also real local arbitration
pressure. The trace does not establish a single independent global bottleneck
or a percentage attribution of lost throughput to each cause.

At g129, the addend from g125 arrives after the feedback operand on 65.72%
of matched tiles, versus 1.82% for the multiplier from g116. Mean relative
arrival times are +2.61 and -5.12 cycles respectively. Every output is injected
exactly six cycles after the last input is accepted; the feedback and other
output inject in the same cycle. Acceptance is at group ingress, not an
operator-fire timestamp. This supports operand timing, rather than an
intrinsically slow compute pipeline, as the immediate constraint here.

## Credit accounting (cycles 10000–15000)

Percentages below are fractions of all 5000 cycles, not fractions of offers.
Latencies are means for window injections, with FIFO-ordered event matching.

| Flow | Injection/cycle | Offered but no credit | Offered with credit but not injected | Forward / destination wait / credit return cycles |
|---|---:|---:|---:|---:|
| g122 → g125, late addend path | .2964 | 0% | 0% | 13.15 / 0 / 13.08 |
| g125 → g129, addend | .2964 | 0% | 0% | 3 / .06 / 3 |
| g116 → g129, early multiplier | .2966 | 54.58% | 0% | 9 / 22.46 / 9.68 |
| g128 → g129, feedback operand | .2964 | 0% | .04% | 4.91 / 1.05 / 4.18 |
| g129 → g128, feedback return | .2966 | 0% | 0% | 4.41 / .03 / 4.85 |
| g118 → g119, direct arm of upstream fork | .5928 | 14.64% | .04% | 6.02 / 8.51 / 6.02 |
| g118 → g117, indirect arm | .5928 | 0% | .60% | 8.04 / .004 / 8.03 |
| g117 → g119, indirect arm continuation | .5930 | 0% | 0% | 4 / 0 / 4 |

The late addend links transmit every offered tile. Their delay is chiefly
ordinary path latency and upstream production timing, not VC exhaustion.
The multiplier's large no-credit count accompanies data already waiting at
g129. Increasing credits would primarily permit more early data to queue;
that counter alone is not evidence that credits cause the late operand.

The g118 fork has a concrete mismatch: direct g118→g119 versus
 g118→g117→g119 with extra transport and an operator. The direct arm waits
8.51 cycles at the join and experiences credit backpressure. The sum of
mean forward, destination and return delays is 20.54 cycles: 14 / 20.54 ≈
.682 tiles/cycle as a diagnostic credit-window ratio at this operating point.
It is not a fixed hardware ceiling, since join waiting changes with scheduling.
This is a candidate for branch balancing or an existing FIFO-PMU that consumes
and returns network credits before the join. It has not yet been experimentally
isolated as the unique rate limiter.

## Links and arbitration

Data-link counter window: 9984–14848 (4864 cycles), close to but not identical
to the reader/ledger window. Maximum mean directed-link utilization is .69449,
on the down link at (1,4). Maximum utilization of any measured link in any
256-cycle bucket is .87891. This rules out sustained near-one utilization in
these measured buckets; it does not rule out shorter bursts or arbitration.

There is measurable arbitration/injection pressure upstream: both g110→g112
and g111→g112 offer without injection despite available credits on about 20.9%
of cycles. Their mean forward latencies are 7.60 and 6.40 cycles. Router
multi-candidate contention reaches 40.5% of cycles at (5,1) rightward and
40.1% at (6,2) leftward. These are not isolated-component II measurements;
they identify a second locality/packing target, not proof of broken hardware.

At .9 reader throughput, uniform scaling of today's busiest link would require
.69449 × (.9/.5929) ≈ 1.054 flits/cycle. Therefore the same traffic proportions
and routing cannot simply scale to .9. This is a conditional capacity projection,
not a measured ceiling; packing, routing changes, and different phase timing
can change the proportions. Link load must be reduced alongside latency.

## Hardware and next action

Fresh component probes: g129 compute and the g125 producer each sustain II=1;
the Select probe sustains II=1 with supplied feedback. PMU passthrough recovery
is fixed: after a single refused cycle, 192 tiles take 196 cycles (.9796), with
ordering and boundary checks passing. No isolated deficient component was found.

Before another broad placement sweep, target the identified fork/join:
shorten or pack the late addend path, and evaluate a FIFO-PMU on the early arm
where it can return credits independently of the join. Also remove the observed
upstream shared-route arbitration pressure. Do not add buffering blindly to the
already-unblocked g125 ingress or raise contexts alone: neither diagnosis
supports that as the first lever. Hardware configs and VC credits remain fixed.

## Evidence and limits

- `near-critical-events.json`: ordered g129 operand/output timings, complete validated main run.
- `near-complete-ledger.json`: full passive profile, complete event histories.
  All physical channel rows have zero accounting/history errors. The 95 usable
  initial-prefix rows reproduce exactly under complete-history accounting.
- `near-ic-counters.json` and `near-link-bursts.json`: sampled counters.
- `critical-component-results.json`: isolated component results.

Tensor arithmetic is mocked in these performance runs. These observations are
not a new numerical attention-correctness claim, nor a proven .9 solution.
