# Mamba reconvergent-branch hardware stall

## Cause

The corrected graph completed native numerics and strict lowered DFSIM but its original hardware run stopped producing data at BSV time70700, approximately7070cycles. It later timed out. All17 inter-phase buffers independently fit; this was a separate, intra-phase4 dependency.

`Broadcast#474` sends the96-tile activation both into the delta projection and directly into `Mul#262`. The projection path includes `Bufferize#708`, rank1, size_hint96, repeat3. It cannot emit the first projected result until its96-tile chunk has arrived. The direct multiply input must therefore retain a whole96-tile prefix. Its finite transport/operator queues filled first, backpressuring the broadcast and preventing the projection from receiving the remaining input.

A12000-cycle replay with isolated generated-C++ observations confirmed this state: group188's direct outputport3 remains backed up (pipeline occupancy mask0x8aaa33); projection group112's input reader stops at67 issued reads with internal repeat58/96; Buffer708 has issued zero reads. The exact lowered-node dependency from broadcast to the other multiply operand goes through Promote704, Matmul215, Accum705, Buffer708 and the delta projection/activation/reassembly. No production BSV or cached executable was modified. Diagnostic copies are under `/tmp/mamba-rmu-diagnostics`; reusable observational helpers accompany this report.

DFSIM did not expose the deadlock because `PrepackDfSimConfig::default()` assigns4096 messages to each graph edge. That capacity can absorb the bypass independently of the real fabric. A functional DFSIM pass remains valuable for arithmetic/framing, but does not establish finite-buffer hardware liveness.

## Fix

Only the direct `u_t` operand of `precompute_update` now calls the existing `PhasedStep.materialize` helper before multiplying by delta. On this singleton outer stream that introduces a passthrough FIFO PMU plus its Streamify, with no additional reshape. It preserves tags and values, uses no reference stream, and can absorb the96-tile bypass. It relies on the existing #80 tail preview/resolve fix and existing compiler omission of inactive passthrough self-reference targets. No compute geometry, scalar width, model equation, or hardware semantics changes.

## Focused evidence

- Production-core BSV fixture: a32-entry bypass deadlocks at32/96 input tiles when its other operand requires the complete input. Replacing it with the actual passthrough PMU completes all96 tiles and End, checking every payload and physical/logical stop marker. The cached core source hashes are recorded.
- DFSIM shallow-queue regression: depth2 without FIFO deadlocks after a partial prefix; a96-entry passthrough FIFO completes, and4096-entry graph edges hide the same missing-buffer defect. Expected deadlock runs in a bounded child process, so it cannot hang the test suite. Two tests passed.
- Selected full model native numerical validation passed every checkpoint after the FIFO change. Exact graph and source hashes are recorded in the compact evidence directory.

Commands: `python3.11 investigations/new-models/tools/check_pmu_identity_feedback.py --cache /tmp/pmu-whole-node-profile/combined --output <fresh-dir> --reconvergence`; `HWSIM_STEP_PERF_IR=<integration>/hwsim/step_perf_ir cargo test --offline --release --manifest-path hwsim/Cargo.toml --test reconvergence_fifo`.

Full-model updated placement and hardware completion are separate ongoing gates owned by the model run agent; this focused evidence does not claim their completion.
