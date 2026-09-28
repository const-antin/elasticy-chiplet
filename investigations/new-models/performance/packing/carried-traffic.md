# Carried traffic in phased placement

The original phased placer reserves tiles occupied by groups from earlier
phases, then constructs connections only when both endpoints belong to the
current movable/early group set. This omits carried-source, carried-destination,
and carried-to-carried traffic from its objective.

The first trace-volume Mamba candidate demonstrates the discrepancy. Its
recurrence objective reports a maximum load of 1,552 tiles; the emitted-route
audit finds 1,632 on `(3,3) -> (4,3)`: four 384-tile streams from carried group
43 plus a 96-tile stream from boundary group 314. Both values describe cumulative
traffic, not simultaneous rates or measured VC occupancy.

`AnnealConfig.fixed_positions` adds reserved traffic endpoints to routing state
without making them movable resources. The caller supplies their connections
and cluster memberships. This API is limited to fixed, monolithic fabrics;
unsupported modes reject it. Empty configuration preserves previous behavior.
The phased caller must include these endpoints in its local/global ID mapping.

A focused regression reproduced the omission (zero routing cost and absent
anchor state), then passed with the new API. On a four-site line, two endpoints
remain fixed at reserved sites; a movable group chooses the adjacent free site.
The independently calculated wirelength is 310 and maximum directional load is
110 (reported excess congestion 109), including fixed-to-fixed traffic.

Validation logs: `/tmp/placer-anchor-red.log` and
`/tmp/placer-anchor-green.log`. The latter passed one focused release test.
Full phased integration now passes for Mamba: phases contain 0/3/3/3/7/4
fixed endpoints, all retaining their earlier coordinates. Every serialized
connection resolves both endpoints; the independent emitted-route audit has
zero missing edges. Its phase peaks of 1,200/192/108/288/1,936/672 tiles
match the compiler objective (reported excess congestion plus one).
Evidence: `/tmp/model-performance/mamba-anchor-placement/` and
`/tmp/model-performance/mamba-anchor-routes.json`. Hardware replay is pending;
correct accounting alone does not establish a performance improvement.
