# Embedded MMU spill endpoint implementation

## Interface and boundaries

`PMUSpillPort.bsv` defines `PMUSpillEndpoint`, shared by standalone and embedded PMUs. It exposes neighbor commit send/receive, directional BFS request/response/deallocation/update/data-request channels, routed BFS NoC input/output, shared off-chip read/write credit wants and grants, statistics, remote-output state and sampled completion status.

The MMU exports `Vector#(3, PMUSpillEndpoint) spill_ports` in A/B/C order. Standalone PMU groups export `spill_port` and retain their original individual methods for compatibility. Wire one view of each grant/receive method; the alias does not create a second physical memory unit.

The new synthesized constructor is:

```bsv
mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(
    Location location,
    Vector#(3, Location) neighbor_locations,
    Vector#(3, Bit#(4)) neighbor_flags_bits)
```

Both this constructor and the legacy constructor retain the MMU synthesis boundary. Both use the existing synthesized PMU storage boundary for each of the three buffers. The shared implementation is elaborated inside the selected MMU constructor; it does not inline PMU storage. The legacy constructor disables spill and preserves its capacity/remote-traffic rejection monitors. Enabled spill is independent of neighbor flags: an endpoint without neighbors may use shared HBM fallback. No storage or bandwidth is added by these interfaces.

Grant wires default to false. Parent system arbitration supplies grants through the endpoint; buffer-local rules forward them to the PMUs. Static neighbor locations supply unique memory-address identity. The system owns routing and quiescence across endpoint channels.

## Scheduling regression found during elaboration

Directly exporting the raw `all_outputs_end_token_dequeued()` method initially caused a G0021 warning: `group_apply_scheduler_config` could never fire. The completion read accessed CRegs and the synthesized PMU's streams-empty method in an ordering cycle with configuration. Completion is now a registered sample collected by a rule explicitly preempted by `apply_scheduler_config`. Existing internal `detect_done` uses its original live status; the exported completion value is delayed by one cycle and must be combined with group/system completion and transport quiescence.

Both enabled and legacy constructors elaborate after this change without the configuration never-fire warning. Disabled reject monitors compile away in the enabled constructor. Existing GEMM/compute priority/shadowing warnings remain; the endpoint grant wiring introduces no new configuration starvation warning.

## Focused regression

`MMUSpillEndpointTest.bsv` configures an idle MMU, checks that the configuration pulse actually occurs, then requests and returns one physical page through each exported embedded BFS endpoint. It checks lender coordinates, prints PMU statistics and has a finite watchdog. The independent runner checks the MMU synthesized boundary and all three synthesized PMU boundaries in generated headers.

```sh
python3.11 investigations/mmu-three-buffer/run_mmu_spill_endpoint_test.py \
  --build-dir /tmp/mmu-spill-interface
```

The initial loan/return-only binary passed before the routing update. It emitted nine empty-FIFO dequeue warnings before protocol activity, matching startup warnings in earlier synthesized PMU boundary regressions. Its source-manifest validation deliberately rejected the run because the fixture was extended with a configuration-pulse check while linking. This initial result is supporting protocol evidence, not the final source-bound gate. The final configured fixture also rejects empty-dequeue warnings after configuration.

Final-source loan/configuration regression: PASS. Evidence is `artifacts/hierarchical-models/embedded-mmu-spill/loan`. All three lender coordinates match, the configuration pulse occurs, all synthesis boundary checks pass and the full BSV source manifest remains unchanged. All nine FIFO warnings occur before `ENDPOINT_FIRST_CYCLE`; none occur after configuration. These are the existing reset/startup warnings, not live protocol violations.

## Large embedded replay and fallback regression

`MMUEmbeddedLargeSpillTest.bsv` configures the first embedded PMU to buffer a complete 2304-tile unit and read it back once. The second embedded PMU hosts neighbor pages; the third stage bypasses. Clock-separated production scheduler/handshake interfaces supply and consume the stream. Direct BFS/NoC links form an isolated borrower/lender pair. This is a focused memory correctness fixture, not the complete expanded system interconnect or its shared-credit arbiter.

Final-source result: **PASS**. Every tile, stop token and End matches. The measured traffic is:

| Storage path | Stores | Reads |
|---|---:|---:|
| Neighbor data |1024|1024|
| Off-chip fallback |256|256|

The remaining 1024 tiles fit in the borrower's local memory. Eviction writes are zero. The test requires actual `NocData` stores/read responses rather than arbitrary control packets, and requires positive off-chip stores and reads. All three synthesized PMU storage boundaries and the MMU group boundary remain in generated headers. The manifest matches all BSV sources at completion; no production edits occurred during this final run. All nine empty-FIFO warnings are before configuration; no post-configuration warnings or R0002 assertions occur.

Evidence: `artifacts/hierarchical-models/embedded-mmu-spill/large/spill-result.json`, with compile/link/runtime logs and source manifest alongside it.

```sh
python3.11 investigations/mmu-three-buffer/run_mmu_spill_endpoint_test.py \
  --large --build-dir /tmp/mmu-spill-interface
```

The fixture grants the existing memory interfaces directly and does not measure physical bandwidth, credit fairness, full-system routing latency or model performance. Those remain full DFlash/Mamba integration gates. The first large-fixture attempt omitted `cfg.placement`; the scheduler correctly ignored it and the test watchdog reported zero sent/received tiles. This fixture setup error is fixed and its log remains under `large-invalid-placement`. An intermediate payload run passed before explicit neighbor-data counters were added; its provenance was correctly rejected because the fixture changed during linking. Only the final manifest-verified result above is the selected gate.

Production source SHA256:

- `PMUSpillPort.bsv`: `d6b7e71bb6632566879a86354cc7966b7ed6eb3510204f70750fba6b5f91a1e0`
- `Reconfigurable_MATMUL_2BUF_1BUF.bsv`: `aed06441403841669e2d88588012b65858168004c55924a4a73862b841eba633`
- `Reconfigurable_PMU_3META_COMPUTE.bsv`: `cc0fa2de6166144379a3f5d2714bc06566f665ba5761384a44be743eacb328c8`

## Rejected small GEMM probe

`embedded_spill_probe.py` generated a correct 32×256 times 1280×256-transposed GEMM and completed compiler placement. Although the source weights occupy 1280 physical tiles, lowering streams them directly; emitted embedded buffer size hints are only 16 and 80. It is explicitly rejected as a large-buffer spill fixture. Artifact report: `artifacts/hierarchical-models/embedded-spill-probe/results.json`.

## Optional grant alias integration fix

The shared endpoint grant methods now use `always_ready` without `always_enabled`. Standalone legacy grant methods retain both annotations. Both aliases still write the same default-false DWire, so System drives only the legacy entry point for standalone PMUs. Package SHA256: `ade58ff07127c6d2c7aa3ec76b13ef767f5a02d90edb92b9bc4760d99a5704ec`.

`elasticy/test/PMUSpillGrantAliasTest.bsv` reproduces G0066 when compiled with `-D REQUIRED_ALIAS`; without that define it elaborates and runs successfully, including false/true/false credit checks driven exclusively through the legacy method. Evidence: `artifacts/hierarchical-models/embedded-mmu-spill/grant-alias/`. This is a focused scheduling reproduction; production System elaboration remains the parent integration gate. The earlier full loan/2304-tile runtime gate retains its original source provenance and has not been rerun after this annotation-only change.

Reproduce with separate build directories using `bsc -sim -u -g mkPMUSpillGrantAliasTest -bdir BUILD -simdir BUILD -info-dir BUILD elasticy/test/PMUSpillGrantAliasTest.bsv`, adding `-D REQUIRED_ALIAS` for the failing variant. Link passing variant with `bsc -sim -e mkPMUSpillGrantAliasTest -bdir BUILD -simdir BUILD -o BUILD/test`, then run `BUILD/test`.
