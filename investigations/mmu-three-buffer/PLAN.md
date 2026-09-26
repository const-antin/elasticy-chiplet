# Three-buffer MMU experiment

Requested layout: input Bufferize → weight Bufferize → MMU → Accum → output Bufferize.
The two operand buffers operate on separate lanes of the same staged group.

- [x] Create isolated worktree from df4294ef and initialize pinned dependencies.
- [x] Add a packing regression covering all five operators and their emitted slots.
- [x] Implement the five-stage compiler template and corresponding Bluespec group.
- [x] Compile the existing shared-reader 4×4 K-by-N spatial STeP GEMM.
- [x] Check all three buffers share each MMU's group and placement.
- [x] Isolate the PMU behind a synthesis boundary; verify steady II=1, backpressure,
  retirement and reconfiguration. User accepts six extra chunk-transition cycles
  in the strict512-tile fixture (0.990 tiles/cycle).
- [x] Measure generated code reduction and use lightning-equivalent host O0
  compilation for the next hardware validation run.
- [ ] Measure completed runs over at least three logical tile configurations per mode.
- [ ] Record configuration, numerical/completion checks, raw results, and limitations.

Use the existing Linear_Spatial with share_weight_readers=True and seeded
1024×1024×1024 tensors, four K shards × four N shards, on
monolithic-n4-4x4 (4×4 DAM contexts, local GRID_N=1, a single chip).
Each MMU receives three independent existing-capacity PMUs; no baseline sweep.
Choose logical tilings and report completed hardware cycles, compute/off-chip
rooflines, plus evidence for whether the on-chip interconnect causes trouble.
Physical tiles remain 16×16. Small pilots may validate before full sweeps.
