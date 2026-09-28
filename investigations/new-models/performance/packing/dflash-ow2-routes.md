# DFlash two-reader candidate: complete physical route audit

This is the Q4/shared-K4/V4/separate-postprocess/two-attention-reader candidate.
Its original-fabric hardware run [passed in 254,620 execution cycles](../dflash/ow2-hardware-outcome.json),
or 77.69% of the original-work source roof (77.82% using the candidate's
665 extra source reads). It remains 7,338.75 cycles above the original-work
80% target of 247,281.25 cycles. `dflash-ow2-routes.json` covers every emitted
physical channel, including all24 verified phase barriers; no unknown channel
volumes remain. Graph/config hashes and per-phase floors are in
`dflash-ow2-route-floors.json`.

All mesh single-channel and destination-port floors are no larger than the
previously counted per-phase resource floors. Their ideal-transport serial
sum is **210,284 cycles**. Including this placement's busiest physical
directional link raises the analogous service floor to **211,084 cycles**.
The measured run is 44,336 cycles above the 210,284-cycle floor; this gap
includes PMU and elementwise service, dependencies, synchronization,
reconfiguration, and routing. It is not a measurement of pure network
congestion.
That800-cycle difference is **not an upper bound on actual network delay**:
whole-phase totals omit burst timing, dependencies, control flits, router
arbitration and queue occupancy. Both figures are optimistic conditional
floors, not runtime predictions.

The largest link carries10,640 tiles during V projection,20,560 during
attention,24,480 during MLP gate/up and24,320 during MLP down. Late MLP's
shared-memory floors (97,280 and48,640) exceed these link-service demands.
The two small normalization phases still send two160-tile channels between
the same endpoint groups, requiring320 shared-link service cycles each.
Their different destination ports/VCs do not create extra physical lanes.

Reproduce the full emitted-route counts from the saved placement and trace:

```sh
python3 investigations/new-models/performance/packing/audit_routes.py \
  /tmp/dflash-q4kv4-post-ow2-closure-pnr \
  /tmp/dflash-q4kv4-post-ow2-closure-trace \
  --barrier-audit investigations/new-models/performance/timeline/dflash-qkv-ow2-boundaries.json \
  --output /tmp/dflash-ow2-routes.json
```

For each matching phase, take the maximum of the source/local-compute floor
from `../timeline/dflash-qkv-ow2-bound.json`, `max_channel_tiles`, and
`max_input_port_tiles`; sum these for the ideal-transport floor. Include the
first `worst_directed_links` entry for the fixed-route service floor. These
calculations assume serial phases and the audit's first-active endpoint
attribution; they are not measured simultaneous rates.
