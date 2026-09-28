# Mamba non-GEMM service-demand audit

**Finding:** accounting for observed non-GEMM arithmetic and PMU accumulation input service does not raise the existing9314.5-cycle optimistic serial-phase bound or1536-cycle recurrence endpoint floor. This is not evidence that non-GEMM latency is negligible.

| Phase | Maximum non-GEMM input tiles on one physical slot | Existing combined floor |
|---|---:|---:|
| Input |1152|4656|
| Causal convolution |48|241.5|
| Convolution activation |12|96|
| Delta projection |288|480.5|
| Selective recurrence |384|1536|
| Output |576|2304.5|

## Method and exact counts

Used completed strict trace `reconvergence-fifo/strict-volume-audit/{df-graph.json,channel-counts.json}` and selected Meta placement `/tmp/model-performance/mamba-meta-placement`. Trace channel IDs map to graph edges, then packed nodes through `graph_packing.dot`, groups through `graph_packing.txt`, and physical locations/phases through placement JSON. Physical `cuN`/`pmuN` slot assignment follows the node-order queues in `packed_codegen.rs:719–758`. The COMPUTE_DIRECT group instantiates separate CU stages (`Reconfigurable_COMPUTE_DIRECT.bsv:113–115`), so their workloads must not be added as if sharing one arithmetic slot.

All214 selected operators map successfully:166 non-GEMM Maps,44 standalone Accums and4 accumulating PMUs. Map operands have equal traced input Tile counts; each pair is one tile operation, not two. Accum demand uses consumed input tiles. PMU accumulation uses the configured data-input channel, excluding its reference stream.

Input tile-service totals are Mul7728, Add6002, Div1920, Rsqrt1, RowWiseSum1538, standalone Accum18400 and PMUAccum1536. These are service counts, **not scalar FLOPs**. The44 Accums drain4103output tiles; substituting output count would miss14297consumed tiles. Four recurrence PMU accumulators (groups248,249,264,265, each `pmu1`) each consume384tiles and drain24data tiles: output-only accounting undercounts service by16×. Their input demands remain parallel384-tile lower bounds, not one shared1536-tile accumulation unit.

`Accum.bsv:51–96` handles one incoming message in its run rule and can bypass arithmetic for the first tile of a group, then drain state on a boundary or End. Consequently even an input tile count is not automatically an addition count. Ordinary PMU replay traffic remains covered by the existing1536-tile endpoint bound; this audit does not count Broadcast or shape/transport nodes as FLOPs.

## What this cannot establish

One-tile-per-cycle is an optimistic service assumption. The trace does not measure the real issue interval, dependency stalls, useful versus padded scalar lanes, reduction latency, or PMU accumulation read/modify/write conflicts. Counted inputs alone cannot produce a defensible combined scalar-FLOP utilization percentage. The reported8.01% compute fraction remains explicitly the useful GEMM peak fraction. Actual non-GEMM timing could raise the bound, but this trace supplies no justified multiplier or additive stall estimate.

The compact evidence is in `mamba-nongemm-service.json`. No simulation, compiler build or production source change was performed for this audit.
