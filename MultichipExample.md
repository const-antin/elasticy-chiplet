# Multi-Chip Simulation Example

This document describes how to run a cross-chip simulation on the `elasticy` fabric and
how the multi-chip system is put together.

## Overview

`mkModernHeteroSystem` is now an **offset-aware chip tile**. A new top module,
`mkMultiChipSystem`, instantiates a `CHIPS_X x CHIPS_Y` grid of these tiles, lays them
out into one shared absolute coordinate space, and wires neighboring chips together with
credit-based cross-chip FIFOs (data + credit networks, both VC sublanes, both
directions) on all four edges.

Requests are no longer hardcoded to scheduler `(0,0)`. Each `HandshakeFabricBridge`
computes the *owning chip's* scheduler corner from the request's absolute
`target_location`, so a unit on one chip can target a unit on another.

### Current configuration (`src/Parameters.bsv`)

| Parameter | Value | Meaning |
|-----------|-------|---------|
| `GRID_N`  | 2     | Per-chip grid size |
| `CHIPS_X` | 2     | Chips across (columns) |
| `CHIPS_Y` | 1     | Chips down (rows) |

With `GRID_N = 2`, each chip is `5` wide (`2*GRID_N + 1`) and `6` tall
(`2*GRID_N + 2`). The `2x1` layout therefore covers absolute coordinates:

```
chip 0: x in [0,4]      chip 1: x in [5,9]
        y in [0,5]              y in [0,5]
```

A unit's chip index is derived from its absolute placement:

```
cx = abs_x / HETERO_IC_WIDTH      (per-chip width  = 5)
cy = abs_y / HETERO_IC_HEIGHT     (per-chip height = 6)
chip = cy * CHIPS_X + cx
```

## Two-step workflow

This mirrors the single-chip `Overlap.bsv` -> `mkModernHeteroSystemTest` flow. A
program generator serializes the configs into `instructions.hex`; a separate system
runner loads that file and dispatches each config to the chip that owns its placement.

Run both commands from the `elasticy/` directory, in order.

### Step 1 - generate the program

Builds, validates (`res/validate_program.py`), and runs the program generator, which
writes `instructions.hex` into the current directory.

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

`test/Programs/OverlapMultiChip.bsv` (`mkOverlapMultiChipSmoke`) emits two configs:

- **Producer**: an IO `AR_Linear` placed at absolute `(1, 5)` -> **chip 0** (local
  `(1, 5)`), targeting the PMU at absolute `(7, 1)`.
- **Consumer**: a PMU `Printer` placed at absolute `(7, 1)` -> **chip 1** (local
  `(2, 1)`).

Because producer and consumer live on different chips, the IO's request is routed to
chip 1's scheduler corner `(5, 0)`, and the reconfig/data traffic crosses the chip
boundary through the cross-chip FIFOs.

## How the system runner dispatches configs

`mkMultiChipSystemTest` (in `src/System/MultiChipSystem.bsv`) reads the whole program
from one chip's decoder, then for each config computes the owning chip from the
absolute placement and writes it into that chip's scheduler:

```
chip = chip_of(cfg.placement)
sys.sched_<type>[chip].write_config(cfg, cfg.ready)
```

After all configs are loaded it starts every chip's schedulers and waits for them all
to finish.

## Changing the topology

To grow the grid (e.g. `2x2`), set `CHIPS_X` / `CHIPS_Y` in `src/Parameters.bsv` and
keep `IC_MAX_WIDTH` / `IC_MAX_HEIGHT` large enough to cover the total absolute extent.
`res/validate_program.py` reads the same `GRID_N` / `CHIPS_X` / `CHIPS_Y` constants and
expands the valid placement coordinates across every chip, so program validation stays
in sync with the fabric.
