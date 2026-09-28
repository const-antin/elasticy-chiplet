# Embedded MMU PMU neighbor grid

> **Superseded (2026-09-28).** The spill mesh now uses one 3x2 cell per MMU,
> `A B P0 / C P1 .`, mirroring the tiles; see `designs/neighbor_topology.py`.
> The layout below is the original embedded-PMU design this report measured.

## Topology

The standalone PMU mesh remains a vertical backbone. Each old coordinate `(x,y)` becomes `(4*x+1,y)`. On a row with an MMU immediately west of that standalone PMU, its operand A, operand B and output PMUs occupy `(4*x,y)`, `(4*x+2,y)` and `(4*x+3,y)`:

```
A S B C -- A S B C
  |         |
  S         S
  |         |
A S B C -- A S B C
```

`S` is standalone; A/B/C are existing embedded storage. Only orthogonally adjacent occupied slots exchange BFS requests. Empty slots have routing but no storage. Each embedded PMU is within two hops of its local standalone PMU. Existing BFS depth is unchanged at two.

A complete GRID_N=4 fabric has 84 memory endpoints (36 standalone + 48 embedded), in 16 x 9 routing slots. This adds connectivity, not memory capacity. Main-fabric placement coordinates and compiler PMU slot counts are unchanged.

## Control routing

BFS discovery walks occupied adjacent endpoints. Subsequent read, update and deallocation messages must also stay on that occupied graph. Plain Y-first routing is invalid in this sparse mesh: for example `(0,0)` to `(1,1)` would enter the empty `(0,1)` slot. Generated DAM layouts use occupancy-derived routes; the regular monolithic layout uses its backbone and populated connector rows. Route validation checks all endpoint pairs for legal hops and termination.

## Hierarchy and bandwidth

The neighbor-aware MMU constructor remains synthesized. Each of its three existing synthesized PMU cores exports a spill endpoint: neighbor data, allocation responses and requests, deallocation, updates, remote reads, and NoC control.

The three buffers share one off-chip arbitration client per MMU with independent read/write round-robin selection. They do not receive independent bandwidth pools. The chip-wide DAM pool retains two read credits and one write credit per cycle. This also keeps the existing eight-client-per-DAM-node protocol valid for the standard partition.

The local spill network uses distinct coordinates for every memory, including embedded buffers. Sparse router coordinates must not be used as off-chip stream IDs: dense endpoint IDs keep the 84-endpoint monolithic layout within the existing seven-bit VPN field.

## Simulator partition scope

Existing DAM nodes do not transport neighbor data, BFS, or PMU NoC across their boundaries. This implementation expands each node's local memory mesh and enables shared off-chip fallback. In the 4 x 4 partition, all 84 PMUs participate in 16 local networks, not one cross-node neighbor mesh. A single monolithic GRID_N=4 instance instead wires the whole 84-endpoint grid locally.

Cross-node neighbor borrowing requires a separate transport extension covering neighbor router edges, five BFS message types, PMU NoC forwarding, global addresses and termination detection. Main-fabric links must not be mistaken for these spill links.

## Validation status

Topology and routing generation: 46 Python tests pass. Actual BSV routing simulations pass for all six DAM node classes, GRID_N=1 (36 ordered endpoint pairs), and GRID_N=4 (7,056 pairs), checking that every hop is occupied and every destination is reached. Evidence: `artifacts/hierarchical-models/hardware-debug/neighbor-routing/validation.json` and `bsv.log`.

The first embedded-MMU endpoint test allocated and returned a page through each of the three interfaces; a rerun against final routing sources is pending. Full substrate compilation, >1024-tile spill/replay behavior, shared-bandwidth fallback and complete Mamba/DFlash hardware runs remain validation gates. These focused tests do not establish model-level hardware completion.
