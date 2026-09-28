# Mamba unchanged-graph experiments and remaining limits

This is the historical unchanged-graph comparison. The later two-shard program
passed at 12,773 cycles and is the current selection; see
`../mamba/early-replay-shards.md`. References below to the selected Meta version
mean the winner within this earlier comparison, not the final selection.

All runs use the same selected graph, original hardware caches, and shared read2/write1 limits. Hardware tensors are mocked: these are measured transport/scheduling timings, with native numerics and strict graph semantics verified separately. Placement can change spill/control grants; counts are recorded per result and are not asserted identical.

| Candidate | Execution cycles | Recurrence maximum traced link tiles |
|---|---:|---:|
| Original |14061|3088|
| One manual swap |13348|1936|
| Eight greedy swaps |13365|1920|
| Compiler exact-volume placement |13223|1632|
| Exact-volume plus separate heavy Meta lanes |**12975**|1920|
| Exact-volume plus fixed carried traffic |13546|1936|

The selected Meta version saves1086cycles, or7.72%. It reaches59.64% of the mapped source-read roof (15477/(2×12975)) and8.01% of the useful GEMM peak (16624/(16×12975)). These quantities do not claim measured DRAM bytes or utilization of every non-GEMM arithmetic unit.

The fixed-carried-traffic compiler option is correct and tested: all reserved coordinates remain fixed, emitted-route maxima match compiler accounting, and hardware completes. It is not selected for this workload:13546cycles is323 slower than volume-only and571 slower than Meta. There is no evidence from this A/B to justify further blind combinations.

## Why idle memory bandwidth remains

* In absolute simulator cycles8192–10240, the selected Meta run grants only132reads while producing7594RMU data-output events. At2reads/cycle the window could service4096reads. The model is actively moving/processing resident recurrence streams while requesting little external memory. These windows are not exact phase boundaries; RMU events are transport outputs, not GEMM issue counts. The47read-denial events in the window are request counts, not47lost cycles.
* Exact trace counts show1536tiles on each heavy recurrence stream and destination input. A single physical lane/port at one tile/cycle needs at least1536cycles regardless of the number of other idle MMUs. The largest per-MMU GEMM work in recurrence is384tile operations, so adding MMUs alone does not remove this lane floor. Additional non-GEMM operations, reductions, buffering and token dependencies are omitted from that lower bound.
* The original all-Meta PMU group co-located two1536tile Flatten streams and one16tile stream. Separating the heavy streams into two spare CU Meta slots preserved their operations and improved measured runtime despite a worse static busiest-link load. This demonstrates that aggregate whole-trace load alone does not rank end-to-end timing; it does not isolate a unique scheduler fault.
* The existing optimistic serial-phase bound is9314.5cycles, including memory, endpoint and local GEMM floors but omitting non-GEMM throughput, pipeline latency, token dependencies and reconfiguration. The80% memory-roof target is9673.125cycles, leaving only358.625cycles above that optimistic bound. Thus80% is not established as attainable by placement. The bound is a floor, not a prediction or a demonstrated performance ceiling.

The evidence points to recurrence endpoint/operator/dependency timing as the next place to inspect, rather than increasing memory bandwidth or adding another unmeasured placement combination. A stronger diagnosis would measure per-operator issue/backpressure and critical-path completion; existing traces cannot uniquely apportion the remaining gap.

Sources: `mamba-meta-result.json`, `mamba-anchor-result.json`, `mamba-meta-timeline-comparison.json`, `endpoint-floors.json`, and the parent `counterfactual-bounds.json` / `mamba-local-compute.json` reports. The floor data applies to the unchanged graph and packing of its arithmetic operations; Meta regrouping changes only where two Flatten lanes execute.
