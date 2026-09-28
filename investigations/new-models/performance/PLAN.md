# Performance diagnosis after correctness recovery

Baseline: published `0d3ce979`; exact selected model snapshots are in
`../selected-models`. Hardware execution: Mamba 14,061 cycles, DFlash 390,310.
Original cached hardware source snapshot: `fc2d79c6`. Preserve that substrate
for paired program/compiler comparisons, scalar width 1, tile 16x16, neighbors.

The user requests a substantial measured improvement or a defensible explanation
of the limit, including both compute and memory ceilings. The prior >80% target
is a hypothesis, not a measured result.

1. Audit baseline traffic, phase timelines and physical VC link overlap.
2. Quantify compute and separate read/write floors, useful versus mapped work.
3. Run a memory-bandwidth sensitivity probe on unchanged Mamba mapping; changing
   external credits is diagnostic only, not a production speedup or a no-network
   counterfactual. No-congestion bounds must retain original memory/compute caps.
4. Identify packing-induced unavoidable link contention and placement objective
   blind spots; test narrowly justified changes with focused regression cases.
5. Re-run selected hardware and numerical/capacity gates for candidate mappings.
   Keep graph, config, source/binary hashes, settings, and command provenance.
6. Report measured improvements, residual bottlenecks, and assumptions separately.

Avoid full hardware rebuilds until evidence requires them. No simultaneous
Symbolica packing jobs. Limit large compilation to two workers. Do not overwrite
successful baselines or publish diagnostic bandwidth changes as optimizations.
