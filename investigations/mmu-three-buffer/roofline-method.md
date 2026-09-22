# Roofline methodology and model limitations

Read-only source investigation, 2026-09-21. Scope: 1024³ GEMM, Linear_Spatial 4×4, `share_weight_readers=True` (this is the actual parameter spelling), design `designs/monolithic-n4-4x4.json`. This report does not claim measured performance.

## Useful compute ceiling

The design JSON contains **16 physical MMUs**, not 16 copies of a GRID_N=4 chip. `Parameters.bsv:1,66` sets hardware tile edge to 16. `SCU/Operators/BinaryMap.bsv:47-84` produces one tile product per successful firing, with no multicycle compute latency or initiation counter. `SCU/elements/ReconfigurableMatmulUnit.bsv:28-40` actually supplies an abstract `compute_binary` returning `?`, so this is a performance model of one full tile matmul/cycle, not a numerically implemented systolic array. The group instantiates one MMU and one CU (`Reconfigurable_MATMUL_0PRE_0POST.bsv:136-137`).

Using standard useful GEMM work **F=2MNK=2,147,483,648 FLOPs**, the useful MMU peak is **16 × 2 × 16³ = 131,072 FLOPs/cycle**, and the pure compute lower bound is **16,384 cycles**. Buffer insertion does not add arithmetic throughput. Do not add all chip CUs or PMU arithmetic lanes to a useful-GEMM ceiling. Tile accumulation/down-column reduction contributes to the implementation of the GEMM sum; adding it to `2MNK` would double count useful work. Finite stops, accumulation dependencies and operand delivery can lower attained throughput.

`scripts/visualize_cross_sim.py:951-1054` is unsuitable unmodified: it hardcodes GRID_N=4, adds all CU/PMU elementwise capacities to the MMU peak (152,576 F/cycle at tile16), credits graph implementation operations rather than exactly useful `2MNK`, uses DFSIM traffic as hardware bytes, and uses maximum traced CC as duration.

## Off-chip roof: intended versus implemented

One monolithic `ModernHeteroSystem` shares read/write token pools across its IO and external PMUs. `System/ModernHeteroSystemImports.bsv:26-33` sets 2 read credits/cycle, 1 write credit/cycle, bucket caps 2/1 and costs 1. For ordinary tile IO, each request spends one credit (`SCU/elements/ReconfigurableIOUnit.bsv:326-341`). A BF16-equivalent hardware tile is **16²×2=512 bytes**, yielding intended single-chip roofs **1024 B/cycle read, 512 B/cycle write**, nominal sum **1536 B/cycle**. This is a BF16-equivalent reporting convention: default SIM_SCALAR_BITS=4 makes the actual simulation payload 128 bytes/tile. RAMULATOR_BITS_PER_REQUEST=4096 agrees with BF16 tile size but Ramulator is not instantiated; do not describe this as measured HBM timing.

**Confirmed partitioning limitation:** the DAM 4×4 monolithic design currently instantiates **16 independent off-chip pools**, one per `mkModernHeteroSystem`. `ModernHeteroSystem.bsv:139-173` unconditionally creates `mkOffChipCreditMultiArbiter`; `OffChipCredit.bsv:67-85` instantiates local pool registers and refills every cycle. `sim/dam/build/build_node.py:170-189` adds NODE_LAYOUT and geometry macros without overriding credit parameters. `designs/emit_bsv.py` changes geometry, not pools. DAM runtime has no off-chip arbitration messages or configuration knob; its `credits/period/bypass` control **boundary links**, not DRAM. The `sim/dam/tests/io_credit` tests are single-DUT request accounting/prefetch tests and do not establish cross-node sharing.

Thus the implemented aggregate pool supply is at most **32 read and 16 write credits/cycle** (16,384 and 8,192 BF16-equivalent B/cycle), constrained further by which partitions contain active requestors. Five readers spread across nodes cannot consume 32 credits/cycle. Report per-node placement/traffic and distinguish this model from the intended single-chip roof. Merely relabeling the design monolithic does not enforce the single-chip off-chip bandwidth.

An exact correction requires exporting IO+PMU wants and grants through the node protocol, arbitrating once per simulated chip cycle in the runtime with the same registered timing, and disabling the node-local arbiters in that mode. Alternative: connect a physical centralized arbiter over explicit control channels. Fractional/time-divided per-node refills can cap aggregate traffic but strand bandwidth and do not reproduce a shared work-conserving pool. No existing runtime flag provides the correction.

For separately limited read/write streams, use **T_mem=max(R/1024,W/512)** for the intended chip, and attainable useful rate `min(131072,F/T_mem)`. The sum-bandwidth line `min(131072,1536*F/(R+W))` is an optimistic envelope, reached only with a suitable read/write mix. PMU read credits are charged at **burst starts**, while counters count returned tiles (`SMU/BSV_PMU.bsv:2583,3105,3125`); arbitrary PMU spill traffic is not automatically one 512-byte tile per read credit. Include that distinction if spills occur.

## Traffic accounting

Ideal compulsory traffic is 2×(MK+KN+MN)=6,291,456 B, OI=341.333 F/B, but this frontend repeats addresses: sharing readers shares reader resources, not persistent weight residency. `step_tl/src/step_py/kernels/linear.py:49-88,153-190` documents and constructs this behavior. For logical tile edges (Lm,Lk,Ln), with exact divisibility, the graph's activation bytes are `2MK × N/(4Ln)`, weights `2KN × M/Lm`, and output `2MN`. For logical tile16 these are **33,554,432 read A bytes +134,217,728 read W bytes +2,097,152 write bytes =169,869,312 B**, OI **12.641975 F/B**, and intended separate-pool lower bound **163,840 cycles** (reads dominate). Larger logical tiles change frontend address repetition: use actual program metadata, not an assumed logical tile16. Physical downtiling changes event counts and bytes/event, not element totals.

For completed runs, count Tile messages once at every actual reader output and writer input, times 512 B per physical tile; do not count broadcast copies, references, end tokens, or multiple compute inputs. The existing `_dfsim_offchip_reader_out_channels` and `_canonical_compute_input_ch` in `visualize_cross_sim.py` provide useful selection logic, but DFSIM totals omit hardware PMU spills/reloads. Hardware IO request acceptance in `AddressStreamFile.bsv:90` is the cleanest actual transaction counting point; count requests by read/write and bits, converting tensor payload to BF16 equivalent. Grant counts alone overcount prepaid but unspent credits (IO retains credits across reconfiguration).

For PMU spill/reload bytes, use final `cnt_offchip_tiles_written/read`, plus separately exposed eviction counters as appropriate to their event definitions; counters are UInt16 and can wrap (`SMU/BSV_PMU.bsv:684-704`). Periodic `PMU_SNAP` prints are gated by DEBUG_PMU_STATS and are not guaranteed to capture a final exact total. The existing `elasticy/analyze_offchip_util.py` reads historical PMU_SNAP/PMU_OC_STORE forms, diagnoses capacity at spill times, and must not be treated as a complete byte profiler. Count actual accepted transfers or unwrap snapshots only with adequate sampling. Report a missing hardware byte count as unknown, not zero.

Three new independent buffer PMUs add local storage instances: defaults are 128 sets ×8 frames =1024 hardware tiles each, **512 KiB BF16 equivalent each** (128 KiB at four simulated bits), before reserved entries/metadata. Three per MMU across16 MMUs implies 48 instances /24 MiB BF16-equivalent nominal capacity. They do not automatically become off-chip clients: OFFCHIP_CREDIT_CLIENTS currently equals external NUM_IO+NUM_PMU, and only these groups are sampled/granted. New local buffer instances require explicit credit wiring if they may spill. Otherwise enforce residency/capacity or document bypass; silent unthrottled spills invalidate the memory roof. Final implementation may choose a different storage configuration; inspect it before reporting capacity.

## Cycles and interconnect diagnosis

Use `report.json.execution_cycles = global_done_cycle - start_cycle` and the identical `CHIPLET_EXECUTION_CYCLES=` completion marker (`sim/dam/runtime/src/fabric.rs:914-936`). Completion requires all hardware finished/idle, no boundary traffic or outstanding flits and a quiet suffix. `simulated_cycles` includes initialization and the suffix; max CC of debug traces need not represent completion. Never subtract wall time or DAM host ticks. Achieved useful rate is F/execution_cycles. Require successful completion and output checking before presenting a GEMM result.

`python3 scripts/analyze_dam_stall.py RUN_DIR --cycles` reads per-node interconnect events and reports undelivered send/delivery counts and dependency cycles. Its design lookup is hardcoded to another developer's absolute directory, so seam annotations may fail; manually map endpoints with the checked-in design. It is a wedge diagnostic, not proof that every backlog is a router bug: a blocked consumer or dependency cycle can produce the same symptom.

Existing VC interconnect instrumentation (`src/Interconnect/VCInterconnect.bsv:1424-1452`) provides LINK utilization, OUTPUT STARVED/DELIVERED/CONS_STALL/CRED_STALL, INPUT BLOCKED, and router DEMAND/CONTENTION with DEBUG_IC_STATS enabled locally. Distinguish consumer stalls from credit stalls and contention; compare sustained rates per port and MMU starvation against memory roofs. These fields pertain to VC transport; do not assume they exist for hybrid transport. DAM report `boundary_transfers`, node sent/received, full_port_cycles and pending_polls (`fabric.rs:136-173`) give supplementary seam pressure only: totals include control/credit lanes, full_port_cycles counts port-cycles (can exceed execution_cycles), and boundary traffic excludes interior links.

Useful commands, from repository root:

```sh
python3 scripts/analyze_dam_stall.py RUN_DIR --cycles
python3 elasticy/analyze_offchip_util.py RUN_DIR/chip_0.log --summary
rg 'CHIPLET_EXECUTION_CYCLES|CHIPLET_GLOBAL_DONE|Chiplet test complete' RUN_DIR/completion.log
rg 'IC_STATS|PMU_SNAP|PMU_OC_STORE|ERROR|FATAL' RUN_DIR/chip_*.log
rg 'execution_cycles|global_done_cycle|start_cycle|boundary_transfers|full_port_cycles|pending_polls' RUN_DIR/report.json
```

A healthy completed trace with low MMU utilization and high router contention/credit stalls supports an interconnect bottleneck; widespread starved outputs without contention suggests missing upstream supply. Report correlations and observed counters rather than inferring causation solely from a roofline gap.

### Task-local helper

`python3 investigations/mmu-three-buffer/interconnect_report.py RUN_DIR --design designs/monolithic-n4-4x4.json --output RUN_DIR/interconnect-report.json` reads existing telemetry without a hardware rebuild. Synthetic checks: `python3 -m unittest discover -s investigations/mmu-three-buffer -p test_interconnect_report.py -v` (three checks passed).

Its seam denominator is `(node.simulated_cycles-1) × connected outgoing lanes`: runtime skips output readiness queries at cycle zero, then checks every connected output on every step. **full_port_cycles counts unavailable port capacity even when no traffic is offered**, so this ratio does not establish actual congestion. It combines all transport planes; report.json cannot split their contribution or isolate the execution interval. Missing runtime links produce a null denominator instead of a guessed utilization.

Endpoint matching uses complete normalized flit print signatures and source/destination coordinates, FIFO for repeated identical messages. Source output and destination input port numbers can differ and intentionally are not equated. It reports tile payload/end token/other/unknown separately, per-stream minimum/mean/maximum matched latency and unmatched counts, with design-local seam ownership. Matching assumes complete single-line traces and unchanged signatures; missing or truncated prints are explicitly unknown. The parser currently loads endpoint events in memory to sort logs by cycle; run it with sufficient memory for large DEBUG_INTERCONNECT dumps. IC OUTPUT snapshots retain separate starved, consumer-stall and credit-stall counters when already enabled. They are cumulative snapshots, not final exact execution-window statistics.
