# Committed experiment snapshot

This branch snapshots the three-buffer MMU implementation, compiler integration,
PR68 terminal-boundary repair, reproducible study scripts and completed M512/M1024
results. `saved-results/` preserves the winning PackedConfigs and result manifests.
The original generated paths in manifests describe provenance and need not exist
on a fresh checkout. Build products, large raw logs and the active M256 run are
not included. No parent checkout, staging area or running process was changed.

Snapshot checks: seven Python study tests passed; both saved runs passed strict
artifact-hash/completion validation (4096 output tiles, one End, all16 MMU groups).
The accepted strict PMU chunk-handoff throughput limitation remains documented.
