# Physical-route audit of completed mappings

Baseline: published experiment `0d3ce979`; original hardware memory credits remain
2 reads/1 write per cycle. Graphs and operator semantics are unchanged.

## Concrete blind spots

`placer.rs:1018` routes `conn.weight`, the number of logical channels, into its
monolithic directed-link cost. The objective is1000×maximum excess channel count
+10×total excess +5×channel-hop distance. The separately computed `traffic_volume`
only affects `chiplet_placer::traffic_cost` when a chiplet fabric is configured;
the selected placements have `chiplets:null`. Its metadata volume also defaults
to1 when shape is unknown and cannot be treated as exact after replay/expansion.

The packer score (`packing_annealer.rs:330`) orders resource overflow, group
count, external channel count and unused slots. It has no byte/tile volume or
first-hop capacity term. Two meta streams packed in one group can therefore
share an injection location even if each carries thousands of tiles.

The hardware `hybridRoute` is X-then-Y for forward data, matching this audit.
`HybridVCRouter` arbitrates one output per direction. Five data VCs (four private,
one fallback under defaults) isolate queues; they do **not** provide five
physical lanes. Separate logical channels, destination ports and private VCs
can still serialize on the same directional link. This audit does not infer
runtime private/fallback assignments or simultaneous occupancy from topology.

## Exact-trace whole-phase link loads

Tile counts come from completed strict DFSIM traces, matched by graph channel;
inserted barriers use independently audited input counts. No unknown channels
remain in either report. Cross-phase traffic is attributed to the latest first
active phase of its endpoints: producer→barrier during producer phase,
barrier→consumer during consumer phase. Retained groups must keep their physical
position; the script checks that invariant. Counts exclude End/control flits.
They are whole-phase data-service lower bounds, **not measured congestion rates**.

| Model/phase | Maximum tiles on one directed link | Link (x,y)→(x,y) |
|---|---:|---|
| Mamba input |1248|(3,0)→(3,1)|
| Mamba convolution |192|(3,9)→(4,9)|
| Mamba conv activation |132|(2,6)→(2,7)|
| Mamba delta |480|(1,1)→(1,2)|
| Mamba recurrence |3088|(7,6)→(6,6)|
| Mamba output |768|(7,0)→(7,1)|
| DFlash input norm |320|(5,0)→(4,0)|
| DFlash KV |20480|(0,3)→(1,3)|
| DFlash Q |41280|(1,6)→(1,5)|
| DFlash attention |41120|(6,6)→(6,5)|
| DFlash post norm |160|(7,9)→(8,9)|
| DFlash MLP gate/up |48792|(7,8)→(7,7)|
| DFlash MLP down |24472|(3,1)→(3,2)|

DFlash Q has a single40960-tile reader channel g12→g39; attention has another
g17→g52. A shorter placement alone cannot make these single physical channels
carry two tiles/cycle. Splitting these weight streams across independent reader
ports/physical injection directions is a mapping experiment, distinct from
placement. KV g6 fans out two10240-tile channels to g54/g70 that share its east
first hop. Repositioning that IO source can potentially separate directions.
The dynamic timeline agent independently reports low read utilization in these
early phases and full read saturation in late MLP; optimizing the latter links
may consequently have little end-to-end benefit.

## Minimal Mamba placement-only A/B

Recurrence group206 sends1536 tiles to each of g231/g232 plus16 to g213.
All initially share the west link out of(7,6). A same-type, single-phase swap of
standalone PMU groups44 and231, at(7,4) and(5,6), separates the first two large
streams north versus west.

| Metric | Original | Proposed |
|---|---:|---:|
| Maximum directed-link tiles |3088|1936|
| Total tile-hops |125748|129588|
| Maximum logical-channel overlap |4|5|

This is a37.3% lower link service bound with3.1% more traffic-distance. The
existing channel-count objective dislikes the change (4→5), furnishing a
focused regression case for a future opt-in volume objective. It does not prove
runtime speedup: other links, dependency stalls and memory credits remain.

`swap_configs.py` preserves the graph and all operator configuration fields.
It swaps complete identities `(PMU,SID0,7,4)` and `(PMU,SID4,5,6)`, including
local configuration order2/3, then rewrites three target identities globally
while preserving destination port IDs. It checks same-type/same-phase eligibility,
excludes multi-phase retained groups, and checks unique physical identities and
that every target resolves. Coordinates alone must never be blindly exchanged:
other phases have live configuration slots at both positions.

Baseline config SHA256: `afc152c557818e02415548a90e43daedb89d409c4f1d908d742f1711432c5c53`.
Proposed config SHA256: `acee9fa8235bd160af611032a588a565536168916d524ae7cad4fd84ce35229c`.
Hardware A/B **passed**, execution13,348cycles versus14,061 baseline (713cycles,
5.07% reduction). Global completion13,674; start326 unchanged. Read grants15,540
and write grants459 exactly match baseline. Original2read/1write limits, same
cached nodes and driver SHA7b6b3b50... were retained. Numerical semantics are
unchanged by the independently checked address bijection; this hardware run
uses mocked tensors like baseline. `mamba-swap-result.json` preserves hashes and
counters. No production compiler objective has been changed.

## Reproduction

From the experimental checkout:

```sh
python3.11 investigations/new-models/performance/packing/audit_routes.py artifacts/parallelize-flattening/reconvergence-fifo/pnr-boundary-mmu-v2-200k artifacts/parallelize-flattening/reconvergence-fifo/strict-volume-audit
python3.11 investigations/new-models/performance/packing/propose_swap.py artifacts/parallelize-flattening/reconvergence-fifo/pnr-boundary-mmu-v2-200k artifacts/parallelize-flattening/reconvergence-fifo/strict-volume-audit --phase selective_recurrence
python3.11 investigations/new-models/performance/packing/swap_configs.py artifacts/parallelize-flattening/reconvergence-fifo/pnr-boundary-mmu-v2-200k 44 231 --output /tmp/model-performance/mamba-placement-swap/PackedConfigs.bsv
```

For DFlash add `--barrier-audit investigations/new-models/reports/phase-boundary-volume-audit.json` to the route audit and use its selected placement and trace directories recorded in the baseline report. JSON companions list contributing channels and repeated physical endpoint pairs per phase.

## Optimistic endpoint floor (not a complete fixed-mapping bound)

`endpoint-floors.json` takes per-phase max of global16-MMU compute,2read/1write
bandwidth, largest exact mesh channel and largest summed destination-port input.
The sum is9,314.5cycles Mamba and238,821 DFlash. This omits **local compute
concentration**: GEMMs assigned to one MMU cannot borrow unused units elsewhere.
It also omits internal operator streams, startup and dependencies. It must not
be interpreted as an achievable target or a complete no-congestion floor.
The root agent is separately adding exact per-physical-MMU work; in particular,
DFlash K/V projection assigns substantial work to only two MMUs.

## Eight-swap follow-up

The root agent's offline greedy sequence lowers predicted max link volume to
1,920 and total tile-hops to119,032. All eight same-type/single-phase relocations
passed the independent operator/identity/target audit and complete hardware run.
Measured execution is13,365cycles:17cycles slower than the first swap's13,348,
with identical15,540read and459write grants. Keep the single-swap candidate.
The result demonstrates that aggregate whole-phase load is a heuristic: it omits
dependency timing and scheduling interactions. `mamba-greedy-result.json` records
the non-selected run; `swap_configs.py --config` chains isolated swaps while
checking original phase lifetimes and current full identities at each step.

## Co-packed channels with identical endpoints

`same-endpoint-packing.json` extracts the largest repeated physical endpoint
pair in each phase from the exact route audits. This directly checks the
user's same-source/same-target packing concern. Baseline DFlash Q groups
62→43 carry two10,240-tile channels to distinct input ports: they require at
least20,480 shared-link service cycles under deterministic XY routing. Moving
these two groups cannot separate the paths; separating operators or changing
the mapping is required. Distinct private VCs do not add physical lanes.

Mamba recurrence has several paired384-tile channels (768 shared-link cycles),
including43→230. The maximum same-endpoint pair remains768 in the measured
Meta-separated winner. Meta separation instead disperses heavy outputs to
different targets. Thus the measured gain does not claim to eliminate all
co-packing-induced serialization.

Neither figure proves two simultaneous tx=1 requests: exact dynamic demand
is not measured. Also neither independently dominates its baseline phase's
known bound: Mamba already has a1,536-tile single channel, and DFlash Q has
a40,960-tile single reader channel. These floors cannot be added together
without proving serial execution; they may overlap. The findings justify
tracking both traffic volume and endpoint sharing, not a blanket ban on
co-packing two channels or an unsupported claim of measured VC saturation.
