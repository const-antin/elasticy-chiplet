# RMU production pipeline FIFO conflict

## Reproduction

The old RMU source (`5b4a485cf8b4a270ee0c96410d525c5fe5c1f4cee4db700205ac69378bb1d99d`) passes data correctness checks in the new aliased-port fixture but emits the exact integration failure:

```
Conflict-free rules RL_unit_dequeue_and_pass and RL_unit_dequeue_data_tile
called conflicting methods port0__read and port0__write of inputs_0_rv.
```

Red evidence is bound to its full source manifest:
`artifacts/hierarchical-models/pmu-counter-boundary/regressions/runs/dfac811ec2e34f5ec3e0845afc4cc79e44315e8bbe2d7547fb67590c99aaf66e/internal0/`.
The runner rejects R0002 even when the simulator continues and prints PASS. An exact old fixture snapshot (`4497e5ae0e29b4db83edebd8a0eaa468551a6c5ebf4d0e7f4f75ad2a8d737b19`) is also preserved as `old-RMUPipelineConflictTest.bsv`. An exact old-source snapshot is in `artifacts/hierarchical-models/rmu-pipeline-conflict/old-ReconfigurableMemoryUnit.bsv`.

The fixture uses the actual mkSynthBSV_PMU boundary and production mkPipelineFIFOF inputs/outputs. It streams128 ranked payloads plus End, while forwarding128 unrelated messages, checking payload order, stop/t_st metadata, IDs, no duplicate tile, no premature/duplicate End, and absence of leaked internal references. Both data input indices are tested; self-loop mode aliases the data output index to its input, reproducing DFlash's FIFO observation conflict.

An initial different-port fixture passed on old code and was not accepted as a failing reproduction. Initial external-reference fixture wiring formed an unrelated same-cycle scheduling cycle; alternating reference capture/return cycles now model a routed clock boundary without modifying the RMU.

## Fix

New adapter SHA256:
`855b9caff9bf52ee905462d09c26a4e1690ddbf2b531c9c4ce0cb4265db0293c`.

Add one dedicated input-head observation rule per port, writing a same-cycle DWire. Bypass classification, forwarding work checks and ordinary forwarding read those wires instead of observing input FIFO first/notEmpty inside dequeue_and_pass. FIFO dequeue remains in the actual consumer rule. All existing conflict_free assertions remain intact. No PMU, synthesis boundary, capacity, tile width, scalar width or fabric changes.

Reading a pipeline FIFO head before its dequeue is a legal within-cycle ordering. Reading it from a second rule annotated conflict_free with that dequeue violates the asserted schedule even if only one rule consumes the beat. The old test's correct payload counts alongside R0002 distinguish this from demonstrated double consumption; the focused fix does not address independent BinaryMap stop mismatch or MMU capacity failures.

## Verification

Run from the integration worktree:

```sh
python3.11 investigations/mmu-three-buffer/run_rmu_pipeline_tests.py \
  --build-dir artifacts/hierarchical-models/pmu-counter-boundary
```

The runner fingerprints all production/contrib BSV, selected fixtures, its own wrapper and the shared runner/compiler. It uses scalar1, O0 Bluesim and the preserved synthesized PMU boundary. Do not run another BSC writer in this build directory concurrently. Production assertion failures are rejected independently of the simulation exit status or success marker.

Cases include both aliased data ports under self-loop, both external-token port mappings, accumulator input-End retirement across reconfiguration, and both passthrough ports with backpressure forcing the cut-through and PMU spill paths. Final per-case results are in source-bound `regressions/runs/<digest>/<case>/result.json`.

**All seven focused cases pass** under one exact source digest:
`a606f8bd4b390f4b59e2b53ebd9396e47bc3ba781004ebadfc1a5d0c5742df6c`.

Each passthrough run demonstrates2 cut-through beats followed by127 PMU output beats, exactly128 data tiles plus End; both paths are exercised without duplicate consumption. Runtime logs contain no conflict-free assertion failures. Static unused-rule warnings for inactive fixture modes remain expected.

Evidence index: `artifacts/hierarchical-models/rmu-pipeline-conflict/evidence.json`.

Status: focused validation complete. No full substrate rebuild or integrated performance claim yet. No commits made.
