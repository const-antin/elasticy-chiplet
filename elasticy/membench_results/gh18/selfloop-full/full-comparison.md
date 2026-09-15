# Matched full-fabric comparison

Matched completed full-fabric points: earlier root versus End/internal-token fixes. Both variants precede metadata stop-level correction.

All14 corrected cases pass the mode-specific payload oracle. Values below use the unchanged first-to-last data window; positive cycle deltas mean slower. These deltas describe the correctness fixes, not the entire PMU optimization against the issue baseline.

| Mode | Limit | N | Earlier store | Corrected store | Store cycle delta | Earlier read | Corrected read | Read cycle delta |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| accum_chunk | 2 | 128 | 0.969927 | 0.969927 | 0 | 0.007843 | 0.007843 | 0 |
| accum_chunk | 20 | 128 | 0.969927 | 0.969927 | 0 | 0.007843 | 0.007843 | 0 |
| accum_group | 2 | 128 | 0.976400 | 0.976400 | 0 | 0.269829 | 0.269829 | 0 |
| accum_group | 20 | 128 | 0.976400 | 0.976400 | 0 | 0.269829 | 0.269829 | 0 |
| repeat | 2 | 128 | 0.289082 | 0.289061 | 1 | 0.994356 | 0.994235 | 2 |
| repeat | 20 | 128 | 0.289082 | 0.289061 | 1 | 0.994356 | 0.994235 | 2 |
| retile_b2l | 20 | 128 | 0.687941 | 0.687941 | 0 | 0.473636 | 0.472815 | 15 |
| retile_b2l | 20 | 512 | 0.550279 | 0.550279 | 0 | 0.311199 | 0.311110 | 15 |
| retile_b2l | 20 | 1024 | 0.384899 | 0.384899 | 0 | 0.264585 | 0.264552 | 15 |
| retile_l2b | 20 | 128 | 0.579267 | 0.579267 | 0 | 0.488783 | 0.488724 | 1 |
| retile_l2b | 20 | 512 | 0.388541 | 0.388541 | 0 | 0.302500 | 0.302483 | 3 |
| retile_l2b | 20 | 1024 | 0.291951 | 0.291951 | 0 | 0.248289 | 0.248276 | 7 |
| baseline | 2 | 128 | 0.988417 | 0.988417 | 0 | 0.992008 | 0.992008 | 0 |
| baseline | 20 | 128 | 0.988417 | 0.988417 | 0 | 0.992008 | 0.992008 | 0 |
