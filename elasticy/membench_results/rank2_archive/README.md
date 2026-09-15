# Superseded rank-2 runs

These logs preserve the original PMUMaxPerformance program before the requested
change to Bufferize rank 1. With rank 2, the full 32×N tensor was buffered as one
chunk, and reads began after the last write. The different port-local time
windows explain the different save/read throughputs.

`storage_limit_2/results.json` and `.csv` contain seven completed points (1–64).
The 128–1024 directories retain interrupted logs and instruction snapshots;
they are not counted as completed measurements. No rank-2 storage-limit-20 sweep
was run. The active benchmark results are in the parent directory's
`storage_limit_2/` and `storage_limit_20/`, both using rank 1.
