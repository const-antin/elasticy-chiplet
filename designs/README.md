# Fabric designs

A **design** is the single source of truth for one simulated fabric: the whole
chip as a tile map, plus how that chip is cut into DAM node processes.

```
designs/
  design.py                  loader, validator, partition + mesh-link derivation
  generate.py                emits a design from the standard elasticy motif
  monolithic-n4-4x4.json     DEFAULT: one chip, 4x4 DAM nodes, local motif n=1
  chiplet-4x4-n1.json        4x4 genuinely separate chiplets (historical layout)
  chiplet-2x2-n4-dam2x2.json 2x2 GRID_N=4 chiplets, each partitioned into 2x2 DAM contexts
```

## Format

```json
{
  "name": "monolithic-n4-4x4",
  "description": "...",
  "mode": "non-chiplet",
  "grid": [["Rsv", "IO", "Rsv", ...], ...],
  "partition": {"col_widths": [3, 2, 2, 2], "row_heights": [3, 2, 2, 3]}
}
```

`grid` uses the same tile codes as `compiler/fabrics/*.json` (`IO`, `MMU`, `PMU`,
`CU`, `MU`, `COMM`, `Rsv`), so the compiler (`compiler/`) loads a design directly and the placer and the
compiled nodes can never disagree about the fabric. `Rsv` is switch-only: the
router exists and forwards traffic, but no unit is attached.

`partition` is a **rectangular block grid**: `col_widths` per node column and
`row_heights` per node row, each summing to the grid's extent. Full-length cuts
are required, not a stylistic choice -- they are what guarantees that
horizontally adjacent nodes share a height and vertically adjacent ones share a
width, so the DAM mesh links pair lane-for-lane even though the nodes differ
in size.

## The two modes

`mode` does not change geometry; it changes what a seam *means*.

| | `non-chiplet` (default) | `chiplet` |
| --- | --- | --- |
| A seam is | an arbitrary cut through on-chip wiring | a package boundary |
| Off-chip credits | one chip-wide pool | one pool per chiplet |
| Boundary bandwidth | unthrottled (on-chip wires) | throttled per side/direction |
| PMU neighbor mesh | one chip-wide grid; spill lanes join node slices | stops at the chiplet edge |
| Placement | flat fabric | chiplet-aware annealing |

In non-chiplet mode the composite is exactly the monolithic fabric: a 4x4 mesh
of `n=1` nodes reproduces `compiler/fabrics/default.json` tile for tile (12 IO,
16 MMU, 36 PMU, 16 CU, 10 Rsv), because the IO row and column belong to the
*chip*, not to every node. Interior nodes are the bare `2n x 2n` motif with no
IO and no blanks; only nodes on a chip edge carry IO units.

```
      0  1  2|  3  4|  5  6|  7  8        6 node classes:
  0  .. IO ..| IO ..| IO ..| IO ..          3x3 corner  (0,0)
  1  IO MM PM| MM PM| MM PM| MM PM          2x3 top     (1..3,0)
  2  .. PM CU| PM CU| PM CU| PM CU          3x2 left    (0,1..2)
     ------------------------------         2x2 interior(1..3,1..2)
  3  IO MM PM| MM PM| MM PM| MM PM          3x3 corner  (0,3)
  ...                                       2x3 bottom  (1..3,3)
  9  .. IO PM| IO PM| IO PM| IO PM
```

Nodes with identical local tile maps compile to the same model, so a 4x4
non-chiplet mesh builds 6 models rather than 1. Absolute position is applied at
runtime by `set_location` and deliberately does not fork the build.

### Spill lanes

A non-chiplet node owns a `Wn x Hn` slice of the chip-wide PMU neighbor grid
(`neighbor_topology.py`; 3x2, or 3x3 in the bottom row). After its transport
lanes (data and credit, or the hybrid fabric's five planes) come six spill
planes -- the PMU NoC mesh edge, then the `req_space`, `rsp_space`, `dealloc`,
`upd` and `req_data` BFS channels -- each `2*(Wn+Hn)` lanes in the same
left/right/top/bottom order, paired with the facing node's ports exactly like
the data plane. `links()` numbers them after the two legacy planes; the DAM
backend shifts them past the hybrid planes. `set_location` also hands the
node its slice origin and which neighbours exist, so PMU coordinates are
chip-wide. The generated `NodeLayout.bsv` marks the few values that depend on
the whole design (chip grid size, the seam-facing `cross_flags`) between
`BEGIN`/`END chip-wide` comments; the rest is shared by every node of a class.

## Using it

```sh
# Regenerate the checked-in defaults (a test asserts they match).
python3 designs/generate.py --mode non-chiplet --grid-n 1 --chips 4x4 --render \
    -o designs/monolithic-n4-4x4.json
python3 designs/generate.py --mode chiplet --grid-n 1 --chips 4x4 \
    -o designs/chiplet-4x4-n1.json
# Partitioned chiplet system: 2x2 GRID_N=4 chiplets, each simulated by 2x2 DAM contexts.
python3 designs/generate.py --mode chiplet --grid-n 4 --chips 2x2 --dam-grid 2x2 \
    -o designs/chiplet-2x2-n4-dam2x2.json

python3 -m pytest designs/test_design.py
```

### Partitioned chiplets (`chiplets` + `partition`)

A `chiplet` design can optionally declare `"chiplets": {"col_widths": [...], "row_heights": [...]}`
alongside `"partition"`. Each `chiplets` block is a physical chiplet (package boundary: throttled
bandwidth, independent off-chip credit pool, no PMU spill across the edge, chiplet-aware placement
in `compiler/`); `partition` cuts each chiplet further into DAM contexts whose internal seams act as
unthrottled on-chip wires with intra-chiplet PMU spill lanes and a shared per-chiplet off-chip
credit pool.

### Off-chip memory (`offchip_memory`) and fabric clock (`clock_ghz`)

- **`clock_ghz`** *(optional top-level field, default `1.0`)*: Fabric clock frequency in GHz (e.g. `1.0` = `1_000_000` fs, `2.0` = `500_000` fs). Passed to Ramulator2 as `RAMULATOR_FABRIC_PERIOD_FS` so DRAM timing stays fixed in real time regardless of fabric clock.
- **`offchip_memory`** *(optional)*:
  - **Credit-limited (default when omitted or `"backend": "credits"`):**
    `{"backend": "credits", "read_refill": 2, "write_refill": 1, "refill_period": 1}`
  - **Ramulator2 HBM/DRAM timing (`"backend": "ramulator"`):**
    `{"backend": "ramulator", "preset": "hbm3", "channels": 16, "org": "HBM3_16Gb_8hi", "rate": "HBM3_6400Mbps", "refresh": "per-bank", "address_order": "bank-column-sid"}`
    (`channels` is a power of two in `1..64` per chiplet, e.g. `16` = 1 HBM3 stack, `32` = 2 stacks).

A run that asks for a `(grid_n, chips)` combination with no checked-in design
gets one generated on demand into a gitignored cache; the design's fingerprint
is hashed into the DAM node-cache key, so a changed fabric can never reuse a
stale model.

Hand-editing a checked-in design is allowed -- the format is explicit precisely
so unusual fabrics are expressible -- but `test_checked_in_designs_match_the
_generator` will then fail for the two defaults, which are meant to stay
generator-equivalent.
