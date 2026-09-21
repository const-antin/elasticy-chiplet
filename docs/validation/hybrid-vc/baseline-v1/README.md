# Hybrid interconnect baseline v1 — September 20, 2026

Branch: `codex/hybrid-vc-baseline-v1`. This is the requested experimental
implementation/evaluation checkpoint, not a merge-ready or physical-timing
signoff. No slowdown fixes are included in this snapshot.

## Measured results

| Evaluation | Legacy | Hybrid |
|---|---:|---:|
|dynamic_combined_elasticy execution cycles|53,173|54,413|
|Eight-hop Counter/Printer steady tokens/cycle|0.6995305164|1.0|
|Eight-hop Counter/Printer total cycles|1,417|1,358|
|Two-hop Counter/Printer total cycles|1,183|1,227|

The dynamic workload is2.33%slower on hybrid. The long-wire workload sustains
1.43×the streaming rate and takes4.16%fewer total cycles. These are different
workloads; neither result should be extrapolated to all applications. Both
short-distance variants sustain1token/cycle, but hybrid takes3.72%more total
cycles because this finite job does not benefit from removing a window stall.

Dynamic evaluation uses actual Bluesim/DAM workers, local GRID_N=2 and a2×2
chiplet mesh. Tensor reads/writes are mocked; metadata is real. All three sinks
have matching ordered structural events and one outer end each. It is not a
numerical correctness test. The retained reports document the differing legacy
and hybrid host-channel timing configurations. See
[the detailed comparison](../dam-dynamic-combined.md) and
[long-wire evaluation](../long-wire-program.md).

## Implemented and checked

Original scheduler handshake integration, local queued E2E-to-private promotion,
ordered fences and acknowledged close; independent port/VC identity; registered
Bluesim/DAM boundary with local credits; full-source-bound banked pending storage.
Both complete N2 model builds succeeded. Focused real-worker boundary128/span127,
router parallel-port throughput, routed ordered promotion, destination lifecycle,
protocol-model21tests, cache/backend42tests and Rust runtime19tests have passed.
The latest destination regression logs were preserved per case. Task reviews
approved the scalar-width ABI fix, cache validation fix and destination cap.

Payload capacities remain eight directional slots and24destination slots/input;
the approved registered-boundary exception adds four shared skid slots. The
interim `HYBRID_DESTINATION_CONNECTIONS=20` cap counts tracked physical sources
per destination input, including private mode and retained generation history.
It fails explicitly on overflow, not transparently waits. Pending storage still
covers the full topology. See [storage accounting](../storage-and-throughput.md).

## Explicit unfinished work at snapshot

- New `DamLifecycleHarness.bsv` / `tests/run_dam_lifecycle.py` are WIP test code,
  included as requested with all source work. No successful compile or simulation
  is claimed: a cold compile reached the300-second cap in `mkHybridControlPlane`;
  its cached retry was interrupted for this snapshot before link/simulation.
- Whole-branch final review and full cross-chip lifecycle validation remain open.
- No place-and-route clock-frequency/area result or numerical tensor validation.
- The dynamic workload slowdown has been measured, not yet causally attributed.

## Retained measurement inputs

This directory preserves the exact129instructions plus count header, real
metadata files90/91/92, bandwidth configuration, model descriptors and runtime
reports. Instruction SHA256:
`e63b7086986cfa0450d563dd08ac082624dc8a594daedc7197a00fefd43c4060`.
Only mocked-tensor runs may use this reduced input set; it is not a complete
real-tensor memory image. Compiled binaries, huge logs, temporary caches and
machine-local dependency links are deliberately not committed.

Rebuild each backend with `elasticy/sim/dam/build/build_node.py`, using
`--grid-n 2 --grid-x 2 --grid-y 2 --scalar-bits 4 --opt-level 0 --jobs 4`
and `--transport-mode legacy` or `hybrid`, with distinct `--build-dir` paths.
Build the runtime with `cargo build --locked --manifest-path
elasticy/sim/dam/runtime/Cargo.toml`. Run its `fabric CONFIG.json` command with
`DAM_MOCK_TENSOR_READS=1 DAM_MOCK_TENSOR_WRITES=1` and a config specifying these
inputs, the corresponding model executable, distinct run directories,
`credits:1`, `period:1`, `bypass:false`, `max_cycles:1000000`,
`epoch_cycles:256`, `quiet_cycles:20`, and the grid parameters above.
Local Unix sockets are required. Keep measured hardware cycles distinct from
wall-clock execution time or DAM host subphases.
