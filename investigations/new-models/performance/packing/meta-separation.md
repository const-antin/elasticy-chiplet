# Opt-in independent Meta stream separation

`HWSIM_SEPARATE_META_CONTEXT=5` selects one all-Flatten PMU group in context5 using exact traced output counts from `HWSIM_PLACER_TRACE_VOLUMES`. It moves the two heaviest independent lanes to singleton `COMPUTE_DIRECT` groups. The original group keeps at least one lane. Candidate groups are ranked by the smaller extracted volume, then the largest volume, then stable packed group index. Shared co-location hints and internally connected lanes are excluded. Actual port assignment validates each new group and the remainder before any mutation.

All graph nodes, operation ranks, stop-marker behavior, IDs, edges and metadata are retained byte-for-byte. The normal phase planner checks the increased CU count and all carried reservations before placement. No memory capacity or hardware bandwidth is added. Default packing is unchanged.

A focused regression first failed with an unchanged packing (no separated nodes), then passed with two1536-tile lanes separated and a16-tile lane retained. It checks node identity, physical CU classification, actual port feasibility, and rejection without mutation when a placement-group constraint is shared. Logs: `/tmp/meta-separation-red.log`, `/tmp/meta-separation-green.log`. Full Mamba fit and hardware result are pending.
