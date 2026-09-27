# Explicit Mamba closure normalization

The data Parallelize parser emits Flatten + split directly, with no automatic PromoteOuter. Reference splits and explicitly authored PromoteOuter remain supported. Strict BinaryMap stop checks stay enabled.

The model explicitly clips the implicit global closure on independent operands that join flattened lanes: causal convolution shifts, shared delta activation, repeated state A coefficient, and shared token B/C. Tensor shapes, payloads, inner tags and tile stop tags are preserved. The helper creates an identity frontend Flatten and extends its serialized control rank by one; the parser already supports that IR range. No blanket compiler operand normalization is added.

The ineffective singleton-reshape trial is preserved separately under `../causal-reshape`; singleton reshape preserves the global closure gap and is removed from the selected graph.

## Evidence

- Parser regression: old code fails no-PromoteOuter assertion; reverted parser passes, explicit PromoteOuter and reference split checked.
- Production Flatten/split/End-flushing Accum stream tests: 3/3 release pass, bounded queues, exact payload/st/t_st/End checks.
- Python helper regression: 1/1 pass, shape/dtype/phase preserved and exactly one implicit rank serialized.
- Strict actual Mamba graph: PASS, 5050 simulated cycles. Trials advance first failures 145 → 232 → 350 → 311 → PASS.
- Final graph SHA and source hashes are in result.json. Strict invocation: `HWSIM_DF_SIM_TIMEOUT_SECS=40 hwsim/target/release/pnr --pb artifacts/parallelize-flattening/closure-normalized/mamba_layer.pb --dfsim-only --out-dir /tmp/mamba-closure-validation`.

Native numerical validation passes all five checkpoints/output for the selected graph (7020 native heuristic cycles), and all seven checkpoints/output/states/priorstates for a nontrivial random-D diagnostic variant. The isolated local extension was rebuilt against the current schema; its SHA is in result.json. All six phases passed full packing, placement and code generation on the unchanged expanded4×4 design. Hardware execution remains pending. No BSV source or production integration source was changed.

## Native simulator recovery

The existing build script compiled dependencies, but Mac final linking required `cargo rustc --release --offline --manifest-path step_tl/step-perf/Cargo.toml --target-dir step_tl/step-perf/target --config 'profile.release.package.symbolica.opt-level=0' --lib -- -C link-arg=-undefined -C link-arg=dynamic_lookup` with PYO3_PYTHON pointing at python3.11. Sources are read-only integration links; artifacts remain isolated.

Nontrivial-D full-state command: `PYTHONPATH=artifacts/step-perf-softplus/python:<integration>/step_tl/src:<integration>/step_tl/src/proto:<integration>/step_tl MODEL_COMPUTE_TIMING=tile python3.11 investigations/mamba-dit-semantics/validate_mamba_flattened_closure.py --out artifacts/parallelize-flattening/closure-normalized/generic-d --states`.

Lowered operator count comparison with frozen norm2: PromoteOuter71→17, Rotate71→17, Flatten162→172, StepParallelize18 unchanged. Removes54 automatic lookahead pairs and adds10 explicit model-local closure clips. Remaining17 pairs belong to preserved explicit/StaticReassemble lowering.

## Placement

Same fabric and seeds as prior norm2: packseed2, placerseed42, 1,000,000 packing proposals,10,000 placement iterations; no upstream-barrier override. Generated `pnr-seed2/graph/PackedConfigs.bsv`, exit0. Resource counts are recorded in result.json/candidate.json. Standalone PMU native+carry by phase:20,18,25,16,31,19 (capacity36). All CU/MMU/IO totals also fit.

Hardware runner package: candidate.json, `step` link to numerically validated graph/data, and selected_placement=pnr-seed2. Hardware execution is pending; this package must be tested against coordinated runtime fixes. The pnr binary was built before the later simulator-only SMU compatibility edit; compiler lowering/emission source was unchanged by that edit.

Evidence artifact root: `.worktrees/pmu-compile-experiments/artifacts/parallelize-flattening/closure-normalized`. This placement result is historical pending subsequent absorption-boundary predicates; revalidate placement against the final compiler.
