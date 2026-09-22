# Synthesized PMU context results

All30 selected cases completed, with payload/count and boundary checks passing.
Each produced exactly one output End. These scalar4,4×4 chiplet/GRID_N=1
diagnostics use mocked zero payloads; varied nonzero focused tests separately
validate ordering and accumulation. The monolithic scalar1 GEMM sweep is separate.

Rates below use the existing script's inclusive window: count/(last−first+1).
They include gaps between chunks. Archived reference rates used an exclusive
window and have incomplete provenance, so these are not controlled A/B deltas.

| Mode | Storage limit | Tiles/chunk | Save tiles/cycle | Read tiles/cycle | Execution cycles |
|---|---:|---:|---:|---:|---:|
| accum_chunk | 2 | 2 | 0.111693 | 0.347826 | 624 |
| accum_chunk | 2 | 16 | 0.471889 | 0.054237 | 1132 |
| accum_chunk | 2 | 64 | 0.781381 | 0.015399 | 2668 |
| accum_chunk | 20 | 2 | 0.113677 | 0.500000 | 612 |
| accum_chunk | 20 | 16 | 0.471889 | 0.054237 | 1132 |
| accum_chunk | 20 | 64 | 0.781381 | 0.015399 | 2668 |
| accum_group | 2 | 2 | 0.111888 | 0.202532 | 622 |
| accum_group | 2 | 16 | 0.498539 | 0.256513 | 1089 |
| accum_group | 2 | 64 | 0.799064 | 0.270756 | 2673 |
| accum_group | 20 | 2 | 0.109966 | 0.202532 | 632 |
| accum_group | 20 | 16 | 0.498539 | 0.256513 | 1089 |
| accum_group | 20 | 64 | 0.799064 | 0.270756 | 2673 |
| repeat | 2 | 2 | 0.095097 | 1.000000 | 792 |
| repeat | 2 | 16 | 0.233470 | 0.956562 | 2682 |
| repeat | 2 | 64 | 0.288898 | 0.988775 | 8874 |
| repeat | 20 | 2 | 0.093704 | 1.000000 | 802 |
| repeat | 20 | 16 | 0.248423 | 0.956562 | 2682 |
| repeat | 20 | 64 | 0.311578 | 0.988775 | 8874 |
| retile_b2l | 20 | 2 | 0.117002 | 0.283186 | 784 |
| retile_b2l | 20 | 16 | 0.513541 | 0.744186 | 1470 |
| retile_b2l | 20 | 64 | 0.795340 | 0.864865 | 3918 |
| retile_l2b | 20 | 2 | 0.109589 | 0.571429 | 686 |
| retile_l2b | 20 | 16 | 0.475836 | 0.872232 | 1383 |
| retile_l2b | 20 | 64 | 0.743106 | 0.890822 | 3863 |
| baseline | 2 | 2 | 0.115732 | 1.000000 | 600 |
| baseline | 2 | 16 | 0.516129 | 1.000000 | 1053 |
| baseline | 2 | 64 | 0.810127 | 1.000000 | 2637 |
| baseline | 20 | 2 | 0.113677 | 1.000000 | 610 |
| baseline | 20 | 16 | 0.516129 | 1.000000 | 1053 |
| baseline | 20 | 64 | 0.810127 | 1.000000 | 2637 |

Exact endpoints, counts, source/model hashes and raw result paths:
`pmu-context-results.json`. Hardware host compilation used O0 and two native jobs.
The script measures ports across the surrounding fabric; lower save rates also
include producer/startup stalls, not just PMU core initiation interval.
