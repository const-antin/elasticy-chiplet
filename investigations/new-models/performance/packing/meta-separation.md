# Opt-in independent Meta stream separation

`HWSIM_SEPARATE_META_CONTEXT=5` selects one all-Flatten PMU group in context5 using exact traced output counts from `HWSIM_PLACER_TRACE_VOLUMES`. It moves the two heaviest independent lanes to singleton `COMPUTE_DIRECT` groups. The original group keeps at least one lane. Candidate groups are ranked by the smaller extracted volume, then the largest volume, then stable packed group index. Shared co-location hints and internally connected lanes are excluded. Actual port assignment validates each new group and the remainder before any mutation.

All graph nodes, operation ranks, stop-marker behavior, IDs, edges and metadata are retained byte-for-byte. The normal phase planner checks the increased CU count and all carried reservations before placement. No memory capacity or hardware bandwidth is added. Default packing is unchanged.

A focused regression first failed with an unchanged packing (no separated nodes), then passed with two1536-tile lanes separated and a16-tile lane retained. It checks node identity, physical CU classification, actual port feasibility, and rejection without mutation when a placement-group constraint is shared. Logs: `/tmp/meta-separation-red.log`, `/tmp/meta-separation-green.log`. Full Mamba fit/codegen PASSED with the same200k seed2 packing budget. Existing group206 keeps Flatten#310(rank5); new CU groups300/301 contain Flatten#278/#292(rank4), each with one data input/output and invalid compute slots. Recurrence uses16CU,36PMU including carry,7MMU including carry. Exact emitted-route audit remaps17barriers by stable input channel, since added groups shift their IDs; maximum recurrence load1920 versus1632 for volume-only placement. Hardware A/B PASSED12975 execution cycles /13303 global done, versus13223 volume-only and14061 baseline:1086cycles (7.72%) below baseline. Read/write grants15541/464 versus15540/459 baseline are not identical. Start328 versus326 reflects two extra configurations; official execution cycles exclude that startup. The larger static maximum link load still yielded lower measured runtime, showing that this load objective alone does not capture all scheduling and injection effects. See `mamba-meta-result.json` for exact provenance; this is the current selected Mamba candidate.

## Remaining low-read interval

The completed Meta run was reconstructed with `../timeline/analyze.py`.
`mamba-meta-timeline-comparison.json` records absolute-cycle windows versus
baseline. Through cycle6,144, reads are almost unchanged (10,025 versus10,021).
During cycles8,192–10,240, reads increase from0 to132 out of a4,096-credit
ceiling, while RMU output events increase from5,052 to7,594. During the following
3,072 cycles, reads rise from3,001 to4,418 as the improved run finishes earlier.
These coarse samples support an improvement in the low-read portion of the
execution; they do not identify a specific critical operator or isolate VC
arbitration from dependencies. RMU events count transport, not GEMM issues.

The selected run reaches8.01% of scheduled production GEMM peak and59.64% of
source-read peak. Production output writes use0.37% of the independent write
ceiling. Actual granted credits give59.89% read and3.58% write utilization over
the execution window, including diagnostic/spill traffic whose full difference
from source counts is not classified. These denominators must not be mixed.

Reaching80% of the unchanged production source roof requires9,673.125cycles,
another3,301.875cycles below12,975. Even eliminating this entire2,048-cycle
window while keeping all other work unchanged would be insufficient. That is
an arithmetic sensitivity calculation, not a physically achievable proposal.
