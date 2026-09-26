# Hierarchical PMU boundary verification

The hierarchical wrapper now carries the 16-bit repeat fields used by the model completion fixes. Capacity retirement events cross the synthesis boundary through a registered status snapshot. Configuration rules explicitly require the active configuration transaction, making them exclusive with normal status sampling and preventing a scheduling conflict that blocked acknowledgement retirement.

Both MMU-group and PMU-core synthesis boundaries remain enabled. Verification used scalar width 1 and 16x16 tiles, with BFS depth 2 in Parameters.

| Case | Result |
|---|---|
| retirement_backpressure | passed |
| replay_order | passed |
| accum_end | passed |
| retirement | passed |
| input_completion | passed |
| retirement_repeat | passed |

Source manifest: `artifacts/hierarchical-models/pmu-counter-boundary/regressions/runs/626bf85b3c2dce31e0966ff8b6920814d9a7954b535780bdcb2c4ec448f82648/`. Each case records source hashes, compile/link logs, generated synthesized-PMU instance evidence, and simulation output. Normal/backpressure retirement produced 128 correct tiles, repeated retirement 512, and replay ordering 768. All six cases passed.

Integrated model completion and performance are verified separately; these focused tests establish boundary behavior only.
