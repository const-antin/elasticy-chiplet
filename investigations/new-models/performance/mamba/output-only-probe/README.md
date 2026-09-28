# Output-only Mamba: rejected mapping

The early2 generator's existing `--output-only` flag prunes intermediate diagnostic stores by final-output ancestry. Native final-output verification passed (max absolute error 1.4019799707276626e-07), strict lowered DFSIM passed in 4,286 cycles, all six phases fit, and the hardware replay completed.

| Mapping | Hardware execution cycles |
|---|---:|
| Selected early2 with diagnostics | 12,773 |
| Output-only, repacked and placed | 13,247 |

This candidate is 3.71% slower. Keep the selected early2 configuration. It is not an isolated measurement of diagnostic overhead: pruning also changes packing and placement.

Required work is unchanged: 15,477 source read tiles, 16,624 GEMM tiles, and 48 final output tiles. Total graph work drops from 16,816 to 16,624 GEMM tiles and from 432 to 48 writes. The useful read roof fraction is 58.42%, and scheduled GEMM peak fraction is 7.84%, both below the selected mapping.

The original cached Mamba hardware and driver match the baseline before and after this run. Hardware uses mock tensor payloads and real stream/control logic; native numerical checks are separate. Neighbor spilling is local to each DAM context, not connected across contexts.

## Reproduction and evidence

`candidate.json` uses the same schema as `performance/selection.json` but is deliberately not selected. Its graph, compressed configuration/instructions, packing snapshot, hashes, native results and channel-count comparison are retained here. Replacing the Mamba entry in an isolated copy of the selection manifest permits the existing reproduction wrapper to replay this candidate. Add `--output-only` after `--early-replay-shards 2`; all other generator parameters remain the selected Mamba parameters.

Initial seed2 packing overflowed recurrence IO by two. Two existing bounded packing repairs evacuated metadata groups [572,574,576] and then [571,573,575], producing the retained legal snapshot. The saved snapshot was replayed through normal placement with seed42 and 10,000 placement iterations, reproducing configuration SHA `66fed42c598029028e4f22d299c7fe663ca0c381d2c787e462264bdefa30163a` exactly. No compiler or hardware source was changed for this experiment.

Full local logs are in `/tmp/mamba-output-only-probe`: `generate.log`, `strict.log`, `repair2.log`, `reproduce-placement.log`, `encode.log`, and `repro/mamba/hardware/run/`. `outcome.json` retains the complete hardware report and binary identity proof. `traffic-comparison.json` calls its second entry `early2` because it uses the existing comparison helper; that entry is this output-only candidate.
