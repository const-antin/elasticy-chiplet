# Small-fabric comparison (104/104 cases)

| Mode | Cases | Read faster / same / slower | Store faster / same / slower |
|---|---:|---:|---:|
| accum_chunk | 22 | 4 / 16 / 2 | 6 / 12 / 4 |
| accum_group | 22 | 0 / 2 / 20 | 0 / 4 / 18 |
| baseline | 22 | 1 / 7 / 14 | 5 / 1 / 16 |
| repeat | 22 | 0 / 16 / 6 | 0 / 0 / 22 |
| retile_b2l | 8 | 8 / 0 / 0 | 5 / 2 / 1 |
| retile_l2b | 8 | 8 / 0 / 0 | 8 / 0 / 0 |

Comparison uses first-to-last data windows and matched payload counts.
Candidate versions differ; this is not evidence for unmeasured full-fabric or layer behavior.
