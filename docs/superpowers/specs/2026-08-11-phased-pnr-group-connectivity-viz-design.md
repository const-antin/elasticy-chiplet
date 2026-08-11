# Compact group-connectivity visualization, colored by phase

## Motivation

`run_phased_placement` (`hwsim/src/phased_pnr.rs`) drives PnR whenever a program has
phases — either declared in the protobuf or derived by the auto-split fallback in
`pnr.rs` (`derive_phases_from_color_dag` / `phase_concat`, triggered when the graph
doesn't fit `default_fabric()` as a single phase). Right before per-phase placement
begins, it already computes and logs the post-port-safe-split packed groups (e.g.
`Groups after port-safe splitting: 130 (was 130)` for `dynamic_combined_elasticy`,
which auto-splits into 4 phases: `color_1`, `color_2`, `color_3`,
`color_0_color_4_color_5_color_6_color_7`) and, via `placer::extract_problem`, the
`Connection`s between those groups. There's currently no visualization of this
specific artifact: the existing `graph_packing.dot` shows every individual *op* node
(not groups) colored by pack-group identity (not phase), and the per-phase
`graph_phase_color_N_placement_{initial,final}.dot` files only show one phase's
groups placed on the fabric grid, after placement. There is no single picture of all
groups across all phases, with their inter-group connections, before placement.

This spec adds exactly that: one compact DOT file, groups as nodes, `Connection`s as
edges, colored by phase, written whenever `run_phased_placement` runs.

## Design

### Hook point

In `run_phased_placement`, immediately after the existing block:

```rust
let (groups, connections) = placer::extract_problem(&all_nodes, &safe_packed);

let group_ctxs: Vec<usize> = safe_packed...
let group_context_map: HashMap<usize, usize> = ...
let cross_blocked = placer::detect_cross_context_blocking(...);

let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
for (phase_idx, ph) in phases.iter().enumerate() {
    for &g in &ph.group_ids {
        ctx_to_phase.insert(g as usize, phase_idx);
    }
}
```

(`hwsim/src/phased_pnr.rs` ~L1253-1276), add:

```rust
let group_phase: Vec<usize> = group_ctxs.iter()
    .map(|ctx| ctx_to_phase.get(ctx).copied().unwrap_or(usize::MAX))
    .collect();
let phase_names: Vec<String> = phases.iter().map(|p| p.name.clone()).collect();
placer::write_group_phase_dot(
    &format!("{output_name}_groups_by_phase.dot"),
    &groups,
    &connections,
    &group_phase,
    &phase_names,
);
```

This runs for every call to `run_phased_placement` — both declared-phase programs
and the auto-split fallback — so no changes are needed in the monolithic
(single-phase) path in `pnr.rs`.

### New function: `placer::write_group_phase_dot`

Added to `hwsim/src/hwsim/passes/placer.rs`, alongside the existing
`PlacementResult` DOT-writing code (`generate_dot`, `tile_type_color`), as a free
function (it runs pre-placement, so it isn't a `PlacementResult` method):

```rust
pub fn write_group_phase_dot(
    out_path: &str,
    groups: &[GroupInfo],
    connections: &[Connection],
    group_phase: &[usize],   // indexed by group id; usize::MAX = no phase
    phase_names: &[String],  // indexed by phase id
)
```

**Nodes**: one box per group, id `g{id}`, label `"g{id}\n{tile_type_short_name}"`
(matches the two-line label convention already used in `generate_dot`), `style=filled`
with `fillcolor` = that group's phase color, small size (`width=0.35`, `fontsize=8`)
to keep ~130 nodes compact.

**Edges**: one directed edge per `Connection` (`src -> dst`), deduplicated the same
way `generate_dot` dedups (`(min,max)` key isn't right here since direction matters
and multiple connections can share an endpoint pair with different weights — dedup by
exact `(src, dst)` pair, summing weights of duplicates). Same-phase edges: thin
(`penwidth=0.6`), gray (`#c3c2b7`, the palette's muted/gridline tone). Cross-phase
edges (`group_phase[src] != group_phase[dst]`): bold (`penwidth=2.0`), dark
(`#0b0b0b`, the palette's primary ink) — this is what makes phase boundaries pop out
of ~130 nodes.

**Layout**: `digraph`, `rankdir=LR`, `nodesep`/`ranksep` small (`0.25`/`0.4`). Each
phase's groups go in their own `subgraph cluster_{phase_idx}`, `label="{phase_name}"`,
`style=dashed`, `color` = that phase's palette color (so the cluster border echoes the
node fill), which visually partitions the ~130 nodes into phase-sized chunks instead
of one flat hairball.

**Color**: the dataviz skill's validated 8-slot categorical palette, fixed order,
assigned to phases by index (phase 0 → slot 1, phase 1 → slot 2, …), cycling with
`% 8` past 8 phases (phase counts observed in this codebase are single digits, so
this is a documented edge case, not expected to trigger):

| slot | hex |
|---|---|
| 1 blue | `#2a78d6` |
| 2 orange | `#eb6834` |
| 3 aqua | `#1baf7a` |
| 4 yellow | `#eda100` |
| 5 magenta | `#e87ba4` |
| 6 green | `#008300` |
| 7 violet | `#4a3aa7` |
| 8 red | `#e34948` |

A group with `group_phase == usize::MAX` (shouldn't happen given every packed group's
context is assigned to exactly one phase by `phase_concat`, but defensively handled)
falls back to `#CCCCCC` (the existing `tile_type_color` "Reserved" gray).

**Legend**: a small `subgraph cluster_legend` with one filled box per phase (color +
`label="{phase_name}"`), connected by invisible (`style=invis`) edges to force a
vertical stack, so the color→phase-name mapping is readable without cross-referencing
code.

### Output

DOT file only, no rendering step (matches `graph_packing.dot` / `graph_downtiled.dot`,
which are also DOT-only today — only the per-phase placement diagrams get rendered to
PDF). Written to `{out_dir}/graph_groups_by_phase.dot`, i.e. for
`dynamic_combined_elasticy`: `example/out/dynamic_combined_elasticy/hwsim/graph_groups_by_phase.dot`.
The user renders it on demand (`dot -Tpdf graph_groups_by_phase.dot -o graph_groups_by_phase.pdf`
or `-Tsvg`).

## Non-goals

- No automatic PDF/PNG/SVG rendering (explicit user choice: DOT only).
- No change to the monolithic (`pnr.rs`, non-phased) path — it never has more than one
  implicit phase, so phase coloring doesn't apply there.
- No encoding of tile-type via color (tile type is in the node label text only) —
  color is reserved for phase, per the "categorical hue = one identity axis" rule.
- No interactivity (tooltips, hover) — this is a static DOT artifact like its
  siblings, not an HTML viz.

## Testing

- Run `python3.11 scripts/run_flow.py -p dynamic_combined_elasticy -x` (as in the
  original request) and confirm `example/out/dynamic_combined_elasticy/hwsim/graph_groups_by_phase.dot`
  is written, contains all `safe_packed.len()` group nodes (130 in the current run),
  4 phase clusters (`color_1`, `color_2`, `color_3`,
  `color_0_color_4_color_5_color_6_color_7`), and renders cleanly with
  `dot -Tsvg` / `-Tpdf` (sanity-check there's no DOT syntax error — e.g. group names
  with underscores/dots need no escaping, but verify).
- Existing `hwsim` unit/integration tests must still pass (`cargo test`), since this
  only adds a new write path with no change to placement behavior or return values.
