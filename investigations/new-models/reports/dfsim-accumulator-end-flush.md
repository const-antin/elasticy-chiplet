# DFSIM accumulator End contract

## Scope and implementation

The active model path uses standalone arithmetic `Accum` and PMU `BufferNode` accumulation. End must finish pending arithmetic before downstream completion. No compiler framing, hardware source, memory capacity, or reference-loop configuration is changed here.

- Standalone `Accum`: take the pending sum, emit it with `(st=rank, t_st=0)`, then emit End. An empty accumulator emits only End. Blocking enqueue preserves ordering with a capacity-one output.
- PMU `BufferNode`: both direct data input and the fused GatherThenPmu bridge force-drain a pending arithmetic group before reference End emission. Empty and repeated force drains are no-ops.
- PMU forced terminator is `max(accum_rank-1,1)`, matching nonparallel BSV `npDrain(ar)`. The last output tile uses the latest accepted contribution's logical stop, transformed by the existing logical-reduction flag. Inner tile boundaries are preserved.

Hardware reference: `elasticy/src/SCU/Operators/Accum.bsv` holds End behind the pending arithmetic result, and excludes retile mode from this arithmetic flush. `elasticy/src/SMU/BSV_PMU.bsv` phase7_accept_data_end_token waits for in-flight updates and uses the latest store t_st. Its local BRAM path and remote/off-chip issueAccumSlow path share the forced-drain decision. `elasticy/test/PMUAccumForceDrainTest.bsv` is an existing numerical/terminator hardware oracle (accum_rank3 -> terminal st2); it was audited here, not rebuilt.

## Regressions

`hwsim/tests/accum_end_flush.rs` checks pending numeric sums at ranks1/3, empty End, normal drain without duplicate, partial tail after a completed reduction, and capacity-one delayed consumption. Its PMU integration case checks positional sums, inner boundaries, latest logical stop, exact End order, and repeat0/1/2 replay.

Four private BufferNode tests check latest t_st with/without logical reduction, rank1's minimum terminator, fused bridge flushing before reference retirement, and empty/idempotent flushing.

Before evidence:

- `/tmp/model-accum-end-before.log`: two standalone pending-sum cases fail in release (silent loss), two boundary/empty cases pass.
- `/tmp/model-pmu-accum-before.log`: rank1 and latest-t_st fail numerically. Its initial bridge fixture failed prematurely on an uninitialized token receiver; that is not semantic evidence.
- `/tmp/model-pmu-bridge-before-semantic.log`: corrected fixture, only bridge flush removed; fails exactly `node.accum_buf.is_empty()`. The production change was restored immediately after this baseline run.

Final results: debug integration 5/5, debug BufferNode suite 24/24, release integration 5/5, release focused PMU units 4/4 all PASS. Logs and source hashes are in `artifacts/hardware-debug/dfsim-accumulator-end/validation.json`. Debug BufferNode suite includes existing complete retile and arithmetic reductions; incomplete retile behavior was not changed.

## Boundaries and known limitations

DFSIM BufferNode abstracts physical storage tiers. These tests validate logical ordering shared by local/neighbor/off-chip storage; they do not simulate memory-tier transport latency, allocation, or an actual off-chip transaction. No hardware test run is claimed here.

The separate legacy two-input `AccumBigTile` operator has another unsupported partial-End pattern: in Accum state it consumes a PMU beat together with external End, asserts PMU End only in debug, and can drop data in release. BSV AccumBigTile mirrors that assumption and acknowledges both inputs. `BigAccumRetile` has the same lockstep termination pattern, but a partially filled retile is not an arithmetic sum and must not be flushed indiscriminately. These operators were not changed: exact inspected packed DFlash column-fixed and Mamba output8 graphs have zero AccumBigTile/BigAccumRetile configs, with two and five PMU accum configs respectively.

Legacy Rustsim ScalarUnit and SMU use tile-attached end flags rather than DFSIM's separate End. ScalarUnit only drains on rank threshold; AccumBigTile is explicitly TODO there. SMU accumulation likewise gates drain on stop threshold. Those backends were audited but not changed or validated as substitutes for the production BSV/DFSIM path.

This change is the simulator prerequisite for removing compiler-inserted per-lane PromoteOuter. Full transformed-model validation belongs to the parser task and is not claimed by this focused gate.

## Frozen source SHA-256

- `hwsim/src/hwsim/hwsim-df/operators/accum.rs`: `b388b529daf44b29370a7213d61e503dc8ddd1777fe802b90a1f6ae46d34528d`
- `hwsim/src/hwsim/hwsim-df/buffer.rs`: `a3184e6c484d5fe3d7f5c7796eab403479a08d41eef0efe0033e0819a3a88e7f`
- `hwsim/tests/accum_end_flush.rs`: `77102379eb7270cb3d0b221295b94a88a294764a5d5d537a6006ffbeb3357904`
