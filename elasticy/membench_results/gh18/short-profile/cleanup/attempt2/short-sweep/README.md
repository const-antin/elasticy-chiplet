# Full-fabric short sweep

58 fresh cases passed ordered payload and completion checks in 204.6 seconds, with up to 14 concurrent simulations and no timeouts. N=1/2/4/8/16/32 for ordinary, repeat, chunk accumulation and group accumulation at storage limits 2/20; both retile directions at N=2/4/8/16/32, limit20. The simulator was already built. No hardware changes were made during this sweep.

Before means the accepted hardware immediately before the reclamation/handoff change, using full-fabric measurements. It is distinct from the older issue-opening dotted curves on the PDF. All 58 points now feed the existing current solid curves, preserving the original historical comparison and per-point source labels for larger points.

Of 80 target throughput measurements: 14 improve, 62 are unchanged and 4 regress. Accumulation compares stores only; repeat compares reads. The largest regression in this sweep is 1.64% (linear-to-blocked retile N8 reads). The prior internal-loop diagnostic regressions are outside this 58-case sweep.

| Mode | N | Limit | Port | Before | Current | Change |
|---|---:|---:|---|---:|---:|---:|
| accum_chunk | 1 | 2 | save | 0.313725 | 0.410256 | +30.77% |
| accum_chunk | 1 | 20 | save | 0.313725 | 0.410256 | +30.77% |
| accum_chunk | 2 | 2 | save | 0.520325 | 0.520325 | +0.00% |
| accum_chunk | 2 | 20 | save | 0.520325 | 0.520325 | +0.00% |
| accum_chunk | 4 | 2 | save | 0.612440 | 0.612440 | +0.00% |
| accum_chunk | 4 | 20 | save | 0.612440 | 0.612440 | +0.00% |
| accum_chunk | 8 | 2 | save | 0.768769 | 0.768769 | +0.00% |
| accum_chunk | 8 | 20 | save | 0.768769 | 0.768769 | +0.00% |
| accum_chunk | 16 | 2 | save | 0.843493 | 0.843493 | +0.00% |
| accum_chunk | 16 | 20 | save | 0.843493 | 0.843493 | +0.00% |
| accum_chunk | 32 | 2 | save | 0.914286 | 0.914286 | +0.00% |
| accum_chunk | 32 | 20 | save | 0.914286 | 0.914286 | +0.00% |
| accum_group | 1 | 2 | save | 0.761905 | 0.761905 | +0.00% |
| accum_group | 1 | 20 | save | 0.761905 | 0.761905 | +0.00% |
| accum_group | 2 | 2 | save | 0.744186 | 0.744186 | +0.00% |
| accum_group | 2 | 20 | save | 0.744186 | 0.744186 | +0.00% |
| accum_group | 4 | 2 | save | 0.748538 | 0.748538 | +0.00% |
| accum_group | 4 | 20 | save | 0.748538 | 0.748538 | +0.00% |
| accum_group | 8 | 2 | save | 0.778116 | 0.778116 | +0.00% |
| accum_group | 8 | 20 | save | 0.778116 | 0.778116 | +0.00% |
| accum_group | 16 | 2 | save | 0.837971 | 0.837971 | +0.00% |
| accum_group | 16 | 20 | save | 0.837971 | 0.837971 | +0.00% |
| accum_group | 32 | 2 | save | 0.906195 | 0.906195 | +0.00% |
| accum_group | 32 | 20 | save | 0.906195 | 0.906195 | +0.00% |
| baseline | 1 | 2 | save | 0.238806 | 0.248062 | +3.88% |
| baseline | 1 | 2 | read | 0.237037 | 0.253968 | +7.14% |
| baseline | 1 | 20 | save | 0.313725 | 0.376471 | +20.00% |
| baseline | 1 | 20 | read | 0.262295 | 0.390244 | +48.78% |
| baseline | 2 | 2 | save | 0.441379 | 0.441379 | +0.00% |
| baseline | 2 | 2 | read | 0.467153 | 0.481203 | +3.01% |
| baseline | 2 | 20 | save | 0.571429 | 0.711111 | +24.44% |
| baseline | 2 | 20 | read | 0.533333 | 0.761905 | +42.86% |
| baseline | 4 | 2 | save | 0.752941 | 0.748538 | -0.58% |
| baseline | 4 | 2 | read | 0.805031 | 0.805031 | +0.00% |
| baseline | 4 | 20 | save | 0.955224 | 0.977099 | +2.29% |
| baseline | 4 | 20 | read | 1.000000 | 1.000000 | +0.00% |
| baseline | 8 | 2 | save | 0.962406 | 0.962406 | +0.00% |
| baseline | 8 | 2 | read | 1.000000 | 1.000000 | +0.00% |
| baseline | 8 | 20 | save | 0.988417 | 0.988417 | +0.00% |
| baseline | 8 | 20 | read | 1.000000 | 1.000000 | +0.00% |
| baseline | 16 | 2 | save | 0.994175 | 0.994175 | +0.00% |
| baseline | 16 | 2 | read | 1.000000 | 1.000000 | +0.00% |
| baseline | 16 | 20 | save | 0.994175 | 0.994175 | +0.00% |
| baseline | 16 | 20 | read | 1.000000 | 1.000000 | +0.00% |
| baseline | 32 | 2 | save | 0.997079 | 0.997079 | +0.00% |
| baseline | 32 | 2 | read | 1.000000 | 1.000000 | +0.00% |
| baseline | 32 | 20 | save | 0.997079 | 0.997079 | +0.00% |
| baseline | 32 | 20 | read | 1.000000 | 1.000000 | +0.00% |
| repeat | 1 | 2 | read | 0.576577 | 0.576577 | +0.00% |
| repeat | 1 | 20 | read | 0.576577 | 0.576577 | +0.00% |
| repeat | 2 | 2 | read | 0.731429 | 0.731429 | +0.00% |
| repeat | 2 | 20 | read | 0.731429 | 0.731429 | +0.00% |
| repeat | 4 | 2 | read | 0.843493 | 0.843493 | +0.00% |
| repeat | 4 | 20 | read | 0.843493 | 0.843493 | +0.00% |
| repeat | 8 | 2 | read | 0.915103 | 0.915103 | +0.00% |
| repeat | 8 | 20 | read | 0.915103 | 0.915103 | +0.00% |
| repeat | 16 | 2 | read | 0.955670 | 0.955670 | +0.00% |
| repeat | 16 | 20 | read | 0.955670 | 0.955670 | +0.00% |
| repeat | 32 | 2 | read | 0.977332 | 0.977332 | +0.00% |
| repeat | 32 | 20 | read | 0.977332 | 0.977332 | +0.00% |
| retile_b2l | 2 | 20 | save | 0.914286 | 0.914286 | +0.00% |
| retile_b2l | 2 | 20 | read | 0.340426 | 0.340426 | +0.00% |
| retile_b2l | 4 | 20 | save | 0.955224 | 0.948148 | -0.74% |
| retile_b2l | 4 | 20 | read | 0.507937 | 0.507937 | +0.00% |
| retile_b2l | 8 | 20 | save | 0.969697 | 0.969697 | +0.00% |
| retile_b2l | 8 | 20 | read | 0.675462 | 0.675462 | +0.00% |
| retile_b2l | 16 | 20 | save | 0.984615 | 0.984615 | +0.00% |
| retile_b2l | 16 | 20 | read | 0.806299 | 0.806299 | +0.00% |
| retile_b2l | 32 | 20 | save | 0.992248 | 0.992248 | +0.00% |
| retile_b2l | 32 | 20 | read | 0.891986 | 0.891986 | +0.00% |
| retile_l2b | 2 | 20 | save | 0.488550 | 0.627451 | +28.43% |
| retile_l2b | 2 | 20 | read | 0.496124 | 0.598131 | +20.56% |
| retile_l2b | 4 | 20 | save | 0.707182 | 0.739884 | +4.62% |
| retile_l2b | 4 | 20 | read | 0.766467 | 0.805031 | +5.03% |
| retile_l2b | 8 | 20 | save | 0.812698 | 0.800000 | -1.56% |
| retile_l2b | 8 | 20 | read | 0.853333 | 0.839344 | -1.64% |
| retile_l2b | 16 | 20 | save | 0.860504 | 0.860504 | +0.00% |
| retile_l2b | 16 | 20 | read | 0.882759 | 0.882759 | +0.00% |
| retile_l2b | 32 | 20 | save | 0.886580 | 0.886580 | +0.00% |
| retile_l2b | 32 | 20 | read | 0.898246 | 0.898246 | +0.00% |
