# Bounded synthesized PMU assessment

The existing `elasticy/test/run_throughput_sweep.py` is appropriate for checking whether introducing the `mkSynthBSV_PMU` compilation boundary changes PMU behavior or cycle throughput. It exercises production IO/PMU groups, storage limits, self loops, repeat, accumulation and retile rather than an isolated mock implementation. Its public CLI supports repeatable `--mode`, but no point/limit selector. The aggregate `run_throughput_assessment.py` launches all existing modes and shuffle cases; that is unnecessarily large for this first gate. Historical `membench.py --system small --point ...` is cheaper but uses a different fixture and its ordinary run path omits the newer boundary validator.

The task-local adapter `pmu_synth_assessment.py` preserves the existing sweep and its oracles, selects 30 cases, and makes only runtime Python adaptations:

- baseline, repeat, accum_chunk, accum_group at sizes 2/16/64 and limits 2/20: 24 cases;
- retile_l2b and retile_b2l at sizes 2/16/64 and limit20: six cases. Limit2 retile is unsupported by the existing benchmark.
- explicit host optimization O0 for one four-bit scalar model; the encoder retains `make lightning`, whose `BSC_LINK_FLAGS_FASTEST` already includes `-Xc++ "-O0"` (`res/Include_Makefile.mk:76`). It does not rebuild the model for each point.
- explicit model geometry4×4, local GRID_N=1; original ensure_model call passes O2 and omits global geometry.
- model and encoder both build from the same fresh copied hardware tree. The original sweep snapshots only the encoder and builds its hardware from the live source tree. The adapter verifies presence of SynthBSV_PMU, the MemoryUnit call to it, and Tag_MATMUL_2BUF_1BUF, records snapshot hashes, and rejects a changed live tree before upstream provenance is written.

This is **scalar4, 4×4 chiplet DAM with legacy transport**, a diagnostic separate from the scalar1 monolithic GEMM benchmark. Keep the original scalar width to preserve the lane-wise modular integer oracle. A host C++ optimization flag changes build/simulation wall time, not intended hardware cycle behavior. The test does not exercise local MMU buffer placement just by compiling the new group tag: it primarily checks the synthesized PMU boundary in its existing external-PMU contexts.

From the task worktree, first inspect the plan (no writes, encoding, builds or simulation):

```sh
python3 investigations/mmu-three-buffer/pmu_synth_assessment.py \
  --work /tmp/pmu-synth-boundary-v1/hardware \
  --output /tmp/pmu-synth-boundary-v1/results
```

Once root has cleared the wrapper and focused tests, run the exact same command with `--execute`. Use fresh paths for every comparison and `--jobs 1` initially. To begin with just the ten short six-mode cases, append `--sizes 2`; to select one mode append `--mode baseline`. For a complete 30-case comparison, use defaults. The model uses the existing source-fingerprinted DAM cache within the isolated snapshot; root must allow one scalar4 O0 build before execution. No hardware build was launched during preparation.

Each point retains exact save/read counts, the existing captured-input payload oracle with scalar_width=4, physical/logical boundary checks, exactly one Printer end token, and no payload after it. Throughput is the historical `data_flits/(last_cycle-first_cycle+1)` per port, with an inclusive cycle window, all inter-chunk gaps included and no clamping. Compare cycle endpoints/counts/rates against a matching baseline snapshot with the same geometry, scalar width, instructions, limits and mock settings; historical differently configured results are not a controlled before/after measurement.

**Correctness limit:** the existing DAM sweep deliberately mocks tensor reads to zero. It can detect count/control failures, but zero outputs cannot establish arithmetic correctness or distinguish payload permutations. The focused tests with varied nonzero payloads remain the primary correctness evidence for the synthesis boundary; label sweep payload results accordingly. Do not turn off mocking without supplying the fully address-indexed tensor image required by this strided fixture.

Validation performed: the adapter dry run returned exactly30 cases, the six requested modes, sizes2/16/64, retile only at limit20 and host opt_level0. This was plan validation only, not a model build or measured performance result.

Native model compilation is capped at two jobs by default (`--build-jobs 2`), overriding the upstream runner's assignment of eight inside the model-build hook. Backend forwards this to BSC `-parallel-sim-link 2`. Encoder already uses NPROC=2; `--jobs` separately controls concurrent simulations. `test_pmu_synth_assessment.py` verifies the override and O0/4×4 builder arguments using a mocked builder; no hardware build is involved.
