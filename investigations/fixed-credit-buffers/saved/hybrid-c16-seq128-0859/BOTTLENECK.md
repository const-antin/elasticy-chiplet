# What limits the saved .859 configuration

The immediate observed bottleneck is the14-credit E2E fallback on
**g129 output1 `(2,4)` → g123 input1 `(6,10)`**, a ten-hop route. This flow is
in fallback for the entire10000–15000window. Hybrid private paths remove the
end-to-end credit-window restriction only for connections that obtain them.

A second passive diagnostic samples actual source readiness, credit balance,
and the upstream bridge's registered occupancy once per hardware cycle. It
exactly reproduces the saved .8592/.8582 reader counts and every committed
endpoint/link event through cycle16999 on all four chiplets.

| Measured condition | Cycles /5000 | Fraction |
|---|---:|---:|
|Credit available|2149|42.98%|
|No credit|2851|57.02%|
|Registered payload already pending AND no credit|1134|22.68%|
|Credit-ready cycle not used for an admission|0|0%|
|Source stage full, endpoint not ready, or setup/network scheduling conflict|0|0%|

Credit balance is exactly0or1 throughout the sampled window. All2149available
admission opportunities are used. Thus this output admits .4298updates/cycle.
At two KV tiles per update, that predicts **.8596reader tiles/cycle**, matching
the measured mean **.8587** up to window-boundary pipeline occupancy.

The1134pending-payload stalls are a conservative count: registered bridge
occupancy omits payloads first offered through the bypass in the same cycle.
The2851no-credit cycles must not all be labeled pending-payload stalls.

Fourteen consecutive admission intervals take mean32.580cycles, consistent
with the observed14-token window cycling at .4297updates/cycle. This is an
admission-spacing measurement, not a separately timestamped per-token grant
round trip. Forward network flight averages13.080cycles; destination waiting
is exactly1cycle. There is no long queue at the destination of this flow.

Because g129 broadcasts to both the feedback and consumer branches, waiting
for this output also slows subsequent feedback updates. Mean final-input-to-
feedback-admission latency grows from6cycles in the8-context control to11.379
cycles in this16-context run. The feedback Select itself remains a constant
7cycles; the short-trip controller issue is avoided by length128.

## Link capacity is the next constraint

- `(1,4) → (1,5)`: .9172average utilization; max aligned256-cycle bucket .9297.
- `(2,5) → (2,4)`: .9138average utilization; max aligned256-cycle bucket .9258.

There is shared-link contention, but these links are not continuously full.
Uniformly scaling the current traffic mix to .9reader tiles/cycle would put the
busiest link at .9613, so average link capacity alone does not forbid .9.
Scaling to1.0would require1.0681, so the same traffic/routes cannot sustain1.0.
These are conditional load projections, not experimental speedup promises.

## Best program-only lever

Shorten g129→g123, or pack g123's `TakeLast(rank1)` near g129 before the long
route. g123 currently receives2149updates in the window but emits only272
reduced results on its result branch. For length128/context16, eight updates
produce each final context result. Moving the existing reduction earlier could
avoid sending most intermediate updates over the ten-hop fallback connection.
This requires a correct placement/packing and lifetime check; it has not been
implemented or measured. No credit increase or hardware change is required by
the proposed approach. Moving unrelated traffic off the two busy feedback links
would provide additional headroom.

The diagnostic changes only generated simulation logging. It introduces no
hardware, FIFO, credit, placement or program change. See
`hybrid-credit-diagnosis.json` for counts, distributions and exact event hashes.
This remains a bounded mocked-tensor performance measurement, not full-job or
numerical attention validation.
