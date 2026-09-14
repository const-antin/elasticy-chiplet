# Multi-Chip Simulation Example

This document describes how to run a cross-chip simulation on the `elasticy` fabric and
how the multi-chip system is put together, including the **credit-less cross-chip
streaming** path (egress/ingress edge tiles + passthrough bufferize).

## Overview

`mkModernHeteroSystem` is an **offset-aware chip tile**. A top module, `mkMultiChipSystem`,
instantiates a `CHIPS_X x CHIPS_Y` grid of these tiles, lays them out into one shared
absolute coordinate space, and wires neighboring chips together with cross-chip FIFOs.

**Only the DATA router edges are bridged between chips.** The credit router edges are
deliberately left unbridged, so **no credit flit ever crosses a chip boundary**. This is
safe because the interconnect exempts any flit whose target/source is off-chip from credit
flow control (see `mkVCInputUnit` / `mkVCOutputUnit` in `src/Interconnect/VCInterconnect.bsv`):
the injecting source spends no credit and the receiving side emits none. Cross-chip data
still gets ordinary hop-by-hop FIFO backpressure; unbounded absorption is provided by the
ingress passthrough bufferize on the receiving chip.

Requests are not hardcoded to scheduler `(0,0)`. Each `HandshakeFabricBridge` computes the
*owning chip's* scheduler corner from the request's absolute `target_location`, so a unit on
one chip can target a unit on another, and each chip's own scheduler maps/schedules it.

### Per-chip fabric: border ring

Each chip's fabric has a **1-tile border ring** on all four sides that holds the edge
ingress/egress tiles. The interior grid is shifted by `(+1, +1)`:

- Per-chip size: `HETERO_IC_WIDTH = 2N+3`, `HETERO_IC_HEIGHT = 2N+4`.
- Interior units occupy `x in [1 .. 2N+1]`, `y in [1 .. 2N+2]`.
- Border ring occupies `x in {0, 2N+2}` and `y in {0, 2N+3}`.
- Scheduler corner stays at local `(0, 0)`.

### Edge tiles (ingress + egress)

The PMU scheduler pool is `NUM_PMU = NUM_PMU_GRID + 8`. The 8 extra tiles are one **ingress**
and one **egress** per side (N, S, W, E), placed on the border ring. They are ordinary PMU
pool slots (so a source targets them via the normal handshake); they differ only by config
and by the module that implements them:

- **ingress** — a full PMU configured as a *passthrough bufferize* (`passthrough = True`,
  meta/compute stages Invalid). It absorbs the credit-less cross-chip stream into its
  unbounded spill hierarchy (off-chip spill only; `nflags = 0`) and forwards into the local
  fabric. Border inner coordinate = `N+1` on each side.
- **egress** — a lean single-meta-node forwarder (`mkReconfigurableEgressForwarder`,
  `src/SCU/Groups/Reconfigurable_EGRESS.bsv`) that implements the same interface as a PMU but
  has no storage/neighbor/off-chip machinery. It forwards received data straight to its
  target (the neighbor chip's ingress), i.e. onto the credit-less link. Border inner
  coordinate = `N+2` on each side.

### Current configuration (`src/Parameters.bsv`)

| Parameter | Value | Meaning |
|-----------|-------|---------|
| `GRID_N`  | 2     | Per-chip grid size |
| `CHIPS_X` | 2     | Chips across (columns) |
| `CHIPS_Y` | 1     | Chips down (rows) |

With `GRID_N = 2`, each chip is `7` wide (`2N+3`) and `8` tall (`2N+4`). The `2x1` layout
covers absolute coordinates:

```
chip 0: x in [0,6]      chip 1: x in [7,13]
        y in [0,7]              y in [0,7]
```

A unit's chip index is derived from its absolute placement:

```
cx = abs_x / HETERO_IC_WIDTH      (per-chip width  = 7)
cy = abs_y / HETERO_IC_HEIGHT     (per-chip height = 8)
chip = cy * CHIPS_X + cx
```

## Two-step workflow

This mirrors the single-chip `Overlap.bsv` -> `mkModernHeteroSystemTest` flow. A program
generator serializes the configs into `instructions.hex`; a separate system runner loads
that file and dispatches each config to the chip that owns its placement.

Run both commands from the `elasticy/` directory, in order.

### Step 1 - generate the program

Builds, validates (`res/validate_program.py`), and runs the program generator, which writes
`instructions.hex` into the current directory.

```bash
make lightning TOPFILE=test/Programs/OverlapMultiChip.bsv TOPMODULE=mkOverlapMultiChipSmoke
```

### Step 2 - build and run the multi-chip system

Loads `instructions.hex` and simulates the `CHIPS_X x CHIPS_Y` system.

```bash
make lightning TOPFILE=src/System/MultiChipSystem.bsv TOPMODULE=mkMultiChipSystemTest
```

Once `mkMultiChipSystemTest` has been built once, re-run just the simulation (after
regenerating `instructions.hex` in step 1) with:

```bash
make b_sim TOPFILE=src/System/MultiChipSystem.bsv TOPMODULE=mkMultiChipSystemTest
```

## The example program

`test/Programs/OverlapMultiChip.bsv` (`mkOverlapMultiChipSmoke`) emits four configs that
demonstrate the full credit-less chain:

```
IO(chip0) --local--> EGRESS(chip0 east) ==credit-less link==> INGRESS(chip1 west, passthrough) --local--> printer(chip1)
```

| Config | Role | Placement (abs) | Chip | Local | Target |
|--------|------|-----------------|------|-------|--------|
| `config_0`       | IO `AR_Linear` producer | `(2, 1)`  | 0 | `(2,1)` IO tile 0 | egress `(6,4)` |
| `config_egress`  | egress forwarder (all Invalid) | `(6, 4)` | 0 | east-border egress | ingress `(7,3)` |
| `config_ingress` | ingress passthrough bufferize (`ready:True`) | `(7, 3)` | 1 | `(0,3)` west-border ingress | printer `(10,2)` |
| `config_1`       | PMU `Printer` consumer | `(10, 2)` | 1 | `(3,2)` grid PMU 0 | (none) |

Because the source targets the LOCAL egress (always-ready), its readiness handshake resolves
immediately with no cross-chip round trip. The egress drains onto the credit-less link; the
ingress (`ready:True`) absorbs the stream and forwards to the printer as fast as it accepts.

## How the system runner dispatches configs

`mkMultiChipSystemTest` (in `src/System/MultiChipSystem.bsv`) reads the whole program from one
chip's decoder, then for each config computes the owning chip from the absolute placement and
writes it into that chip's scheduler:

```
chip = chip_of(cfg.placement)
sys.sched_<type>[chip].write_config(cfg, cfg.ready)
```

After all configs are loaded it starts every chip's schedulers and waits for them all to
finish.

## Changing the topology

To grow the grid (e.g. `2x2`), set `CHIPS_X` / `CHIPS_Y` in `src/Parameters.bsv` and keep
`IC_MAX_WIDTH` / `IC_MAX_HEIGHT` large enough to cover the total absolute extent.
`res/validate_program.py` reads the same `GRID_N` / `CHIPS_X` / `CHIPS_Y` constants and
expands the valid placement coordinates (interior + border ring) across every chip, so
program validation stays in sync with the fabric.
