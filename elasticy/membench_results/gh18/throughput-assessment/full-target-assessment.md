# Full-fabric throughput target assessment

Every listed case passed the runner payload oracle. The throughput criterion remains strictly greater than 0.9 on each required port, using the full first-to-last output window. Correctness pass does not imply throughput pass.

The complete sweep predates the final internal-token correction. The representative corrected full sweep is reported separately; it is not a 108-case sweep of the final integrated source. The additional metadata stop-level fix was exercised by the completed layer and focused metadata tests.

## Earlier root: complete sweep

| Mode | Limit | Required port | Passing / tested | Passing tiles per chunk |
|---|---:|---|---:|---|
| accum_chunk | 2 | save | 5/11 | 64, 128, 256, 512, 1024 |
| accum_chunk | 20 | save | 5/11 | 64, 128, 256, 512, 1024 |
| accum_group | 2 | save | 6/11 | 32, 64, 128, 256, 512, 1024 |
| accum_group | 20 | save | 6/11 | 32, 64, 128, 256, 512, 1024 |
| repeat | 2 | read | 5/11 | 8, 16, 32, 64, 128 |
| repeat | 20 | read | 5/11 | 8, 16, 32, 64, 128 |
| retile_b2l | 20 | save | 6/10 | 2, 4, 8, 16, 32, 64 |
| retile_b2l | 20 | read | 0/10 | None |
| retile_l2b | 20 | save | 0/10 | None |
| retile_l2b | 20 | read | 0/10 | None |
| baseline | 2 | save | 6/11 | 16, 32, 64, 128, 256, 512 |
| baseline | 2 | read | 7/11 | 8, 16, 32, 64, 128, 256, 512 |
| baseline | 20 | save | 6/11 | 16, 32, 64, 128, 256, 512 |
| baseline | 20 | read | 7/11 | 8, 16, 32, 64, 128, 256, 512 |

## Corrected candidate: representative full cases

| Mode | Limit | Required port | Passing / tested | Passing tiles per chunk |
|---|---:|---|---:|---|
| accum_chunk | 2 | save | 1/1 | 128 |
| accum_chunk | 20 | save | 1/1 | 128 |
| accum_group | 2 | save | 1/1 | 128 |
| accum_group | 20 | save | 1/1 | 128 |
| repeat | 2 | read | 1/1 | 128 |
| repeat | 20 | read | 1/1 | 128 |
| retile_b2l | 20 | save | 0/3 | None |
| retile_b2l | 20 | read | 0/3 | None |
| retile_l2b | 20 | save | 0/3 | None |
| retile_l2b | 20 | read | 0/3 | None |
| baseline | 2 | save | 1/1 | 128 |
| baseline | 2 | read | 1/1 | 128 |
| baseline | 20 | save | 1/1 | 128 |
| baseline | 20 | read | 1/1 | 128 |

## Interpretation

Long resident baseline, accumulation stores, and repeat reads approach one tile per cycle. Short cases expose fixed control costs; larger spilling cases lose throughput. The user has indicated that short-chunk and off-chip penalties may be acceptable, but the strict issue target is not met on every case.

Resident L2B is close to its practical fill/read limit: the corrected N32 small-fabric trace reaches 0.99225 within each group, while group refill reduces its full-window rate to 0.89667. Resident B2L has measurable control headroom: its N32 trace contains 148 idle cycles at subblock transitions. Large B2L cases spend most idle cycles elsewhere, so removing those transitions alone would offer little improvement. These observations do not establish a physical lower bound for distributed cases.

The newer naive scale-1 layer completes at 38,577 cycles, versus 34,825 in the archived same-program run. Different tile parameters prevent attributing this gap to the PMU changes. The requested sub-34k outcome has not been demonstrated.

Recommendation: retain these improvements as the validated candidate; prioritize a small resident B2L transition experiment if further optimization is pursued. Do not claim universal >0.9 throughput or that distributed retile is proven optimal.
