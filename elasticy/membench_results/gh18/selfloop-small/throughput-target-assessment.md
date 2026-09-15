# Throughput target assessment

These measurements use the 104-point small sweep before the metadata marker correction. All points passed payload checks. The table evaluates the original strict >0.9 target; it does not grant exceptions or establish full-layer correctness.

| Mode | Storage limit | Phase | Tested N meeting >0.9 |
|---|---:|---|---|
| baseline | 2 | save | 16, 32, 64, 128, 256, 512 |
| baseline | 2 | read | 8, 16, 32, 64, 128, 256, 512 |
| baseline | 20 | save | 16, 32, 64, 128, 256, 512 |
| baseline | 20 | read | 8, 16, 32, 64, 128, 256, 512 |
| accum_chunk | 2 | save | 64, 128, 256, 512, 1024 |
| accum_chunk | 20 | save | 64, 128, 256, 512, 1024 |
| accum_group | 2 | save | 32, 64, 128, 256, 512, 1024 |
| accum_group | 20 | save | 32, 64, 128, 256, 512, 1024 |
| repeat | 2 | read | 8, 16, 32, 64, 128 |
| repeat | 20 | read | 8, 16, 32, 64, 128 |
| retile_l2b | 20 | save | None |
| retile_l2b | 20 | read | None |
| retile_b2l | 20 | save | 2, 4, 8, 16, 32, 64 |
| retile_b2l | 20 | read | None |

Retile misses the original target beyond just the shortest cases. Its measured windows include all fill/read gaps between groups. User allowances for short chunks and off-chip latency should be assessed separately from these measured facts. Large distributed retile is covered by the separate full-fabric sweep.

Exact per-point values and source hashes: throughput-target-assessment.json.
