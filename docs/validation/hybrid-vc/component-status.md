# Hybrid VC validation — implementation in progress

This is component evidence, **not a completed system integration or a measured application speedup**. The implementation is isolated on `codex/interconnect-optimization`. Compiler configuration and `ChannelMessage` encodings have not changed.

## Executed RTL evidence

| Test | Observed result |
|---|---|
| Legacy compatible NSEW streams and four local injections | Each32 tokens, span31 cycles |
| Legacy non-corner E2E window4 example | 32 tokens, span45; explicitly window-limited |
| Hybrid router,4VC/8slots,2VC/8slots,3VC/6slots | Four independent injections/ejections each32/span31; invalid ownership/epoch/class/live release rejected |
| Single staged boundary | Private32/span31; fallback progresses past blocked private flow; bandwidth gate mutation detected; held reservation prevents unbind |
| Three separate control planes | Four endpoint ports32/span31; stalled allocator does not suppress separate classes; source/destination ports differ |
| Local setup controller | Acknowledged mappings, prefix rollback, arm/release race, oldest eligible waiter, retry movement, delayed cancel/stale controls, no leaked banks |
| Congested destination setup | Original reverse-loop deadlock reproduced; corrected direct acknowledged installation returns all5 completions |
| Source adapter | Private33/span32; concurrent grant/admission32/span31; no admission before original endpoint readiness; ordered promotion/end/cleanup/reuse |
| Three connected real nodes with an XY turn | Setup traverses actual control routers; private33/span32 through data routers; acknowledged route cleanup completes |
| Destination adapter | 24-slot queue, reservation accounting, early/reordered control, cumulative grants, fence/close/retirement and identity rejection tested; consecutive70 arrivals/retirements |
| Four complete local transports | Simultaneous33 tokens per port, each span32; rotated source/eject ports and completed close/retirement |
| Routed4-contender promotion | Three private banks force fourth stream to fallback;50 E2E +207 private tokens, one original request, ordered257/end, final32/span31 |
| Original output-handshake bridge | One original request, two raw termination messages before/after stream, exact33/span32; active-generation termination review fix pending |
| Group lifecycle | All four group types compile; real COMPUTE_DIRECT scheduler/Counter delays reuse until cleanup; control bypasses stalled data; representative chiplet-parameter tests pass |

The connected-node test reports `payload=1058`, `legacy_flit=1088`, `hybrid_flit=1364`, and `control=472` bits under the tested scalar-width configuration. Unchanged token capacity does **not** mean unchanged wire width, area, or control-state storage.

## Payload capacity contract

| Resource | Legacy/default hybrid budget |
|---|---:|
| Each directional ingress | 8 tokens (default4VC ×2) |
| Four directions per router | 32 tokens |
| Each of four local injection ports | 2 tokens |
| Each source NIC | 1 token |
| Each bridge's data staging | 1 token |
| Each destination input | 24 tokens; default E2E window14 |
| Each existing directed boundary stage | 1 token |

Boundary reservations add metadata, not payload storage, and conservatively charge receiving-bank capacity before a boundary token arrives. Router/source/destination/bridge/boundary components have been exercised; complete system inventories still require integrated verification. Capacity-one local feedback was explicitly tested and is **not** a full-rate configuration; the supported default depth2 sustains one token/cycle after restart.

Control is additional storage, not hidden payload capacity. The three router control planes have54 default queue slots ×472bits. Each destination adapter has a327bit entry per supported physical source port, plus4452bits of metadata queues and fixed counters/state. Each transport composition adds512bits of delivery statistics. Setup/pending tables scale with the supported topology's physical source ports; their full inventory and large-topology compilation remain open. The bridge's registered occupancy bit tracks its existing bypass stage and adds no payload slot.

## Outstanding acceptance work

- Active-generation raw termination review fix and explicit endpoint-lifetime versus fabric-quiescence API documentation.
- Complete network and both chiplet wrappers, with unchanged payload capacity and no off-chip exemption.
- Full topology metadata-capacity scaling and sustained contention/fairness checks.
- Actual numbered producer/consumer program: identical encoded configuration, placement, capacities and link budgets for baseline and hybrid; measure order and throughput before claiming a speedup.
- Whole-branch review and final regression/inventory report.

## Reproduce component checks

Use the installed BSC and pass `--bsc-contrib` when the worktree's submodule is uninitialized. Runners retain commands, compiler schedules and simulation logs under `--build-dir`. Keep distinct directories for negative tests and different tops.

Also use separate directories for different preprocessor definitions: BSC's dependency cache does not reliably invalidate packages solely because `-D` changed.

```text
python3 -m unittest tests.test_hybrid_vc_model -v
python3 tests/run_vc_transport_probe.py --help
python3 tests/run_hybrid_vc_router_probe.py --help
python3 tests/run_hybrid_vc_protocol_probe.py --source-endpoint --help
python3 tests/run_hybrid_vc_protocol_probe.py --node --help
python3 tests/run_hybrid_vc_setup_probe.py --help
```

The Python model has21 test methods (including25 deterministic randomized seeds); it is an atomic-control model, not cycle-level RTL or a physical timing proof. RTL results prove cycle throughput under the tested eligibility and consumer conditions, not unchanged synthesis frequency.
