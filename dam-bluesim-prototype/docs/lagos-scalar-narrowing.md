# Lagos scalar narrowing speed experiment

Status: build and all six benchmark runs completed successfully. Scalar narrowing improves median fabric throughput by 1.5505x on this workload.

Remote experiment: `/home/hossfeld/dam-bench-20260909/results/scalar1-n2-pzrgahc9`.

The experiment copies the retained snapshot sources, sets SCALAR_C=1, and derives SCALAR_W from SizeOf(Scalar). It uses Clang O2 and the existing schedule splitting, with parallel BSV synthesis and at most 72 concurrent split-part compiles. No production scalar parameter or cached baseline binary is changed.

The small compiled instruction encoder reports: scalar 1 bit, tile 256 bits, VC data flit 324 bits, AnyGroupConfig 1271 bits. The DAM transport still pads messages to 1086 bits and configurations to 1438 bits, allowing the identical driver and native bridge to be reused. The narrowing is inside Bluesim; network payload reduction is excluded from this experiment.

The comparison uses an 8x8 fabric of GRID_N=2 chiplets, the same instruction source and input files, and affinity 0–71 (72 physical cores). Instructions are re-encoded for the narrower configuration layout. Three alternating pairs compare the retained Clang-O2 4-bit model with the isolated 1-bit build. Completion, initialization, output presence, cycle count, and transfers are checked. Numerical output equality is intentionally not required, per the user: the goal is simulation speed.

Scripts: lagos_scalar_narrow.py prepares/builds the isolated model; lagos_scalar_benchmark.py encodes and measures it. The latter accepts --encode-only to inspect widths before the full model is ready.

## Configuration-width investigation

The existing Types.bsv tagged message carries ReconfigFragment (256-bit payload plus 8-bit index and 8-bit total), not AnyGroupConfig. Full configuration width therefore does not set mesh width. ModernHeteroSystem.write_config is a separate programming method and dispatches each typed configuration to the matching schedulers. Changing instruction decoding alone cannot shrink the mesh from 1271 bits to 324 bits: it is already 324 bits.

At one-bit scalars, Tag_Data has 256 tile bits, a two-bit Data tag, and two four-bit stop fields: 266 bits. ReconfigFragment is 272 bits. Thus fragment metadata adds six bits to the tagged union maximum. A follow-up that fits the entire fragment into 266 bits can reduce VCDataFlit from 324 to 318 bits (11 to 10 host words), but does not remove wide scheduler configuration storage. Keep a programming-path change only if measurements show a substantial speedup, as explicitly requested by the user.

## Measured results

Medians of three alternating runs per mode; same 8x8 GRID_N=2 fabric, Clang O2, 72 physical cores, unchanged DAM driver and padded transport:

| Scalar bits | Wall seconds | Fabric cycles/s | Sum worker CPU seconds | Maximum worker CPU seconds |
| --- | ---: | ---: | ---: | ---: |
| 4 | 18.083 | 56.628 | 914.746 | 15.657 |
| 1 | 11.663 | 87.802 | 566.008 | 9.892 |

Median throughput increases 55.05% (1.5505x), wall time falls 35.50%, and summed worker CPU time falls 38.12%. Every paired run improves (1.43x–1.60x); no claim of a formal confidence interval is made from three pairs.

All six runs advance 1024 fabric cycles, start at cycle 513, finish the workload at cycle 872, and record 42 boundary transfers. Initialization, all 23 instruction writes on every node, unique worker PIDs, quiet completion, output presence, and artifact hash stability pass. Numerical output intentionally differs between widths and is repeatable within each width. A final process check found no remaining simulation or build processes. Full measurements and hashes are in lagos-scalar-narrowing.json.

This is the same short tiny-linear workload as previous measurements; most chiplets are idle. These numbers include startup and programming and do not establish steady-state throughput for a fully occupied fabric. Fabric cycles/s means 1024 divided by wall time, not the sum of cycles across chiplets.

No programming-path rewrite was retained. The mesh already transports configuration fragments. Generated baseline code also guards RL_write_config with WILL_FIRE_RL_write_config; its full-width node_config call is not unconditional per-cycle work. A decoder rewrite would not address a full-configuration-width mesh, because that mesh does not exist in this snapshot. The six-bit fragment-header overhead remains a separate possible small experiment, not a measured gain. The 1-bit source changes remain isolated in the remote experiment and replay scripts; production defaults and existing caches are unchanged.
