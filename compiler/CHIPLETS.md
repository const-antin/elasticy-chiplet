# Chiplet placement

`HWSIM_CHIPLET_MODE=1 cargo run --manifest-path compiler/Cargo.toml --bin pnr -- --pb input.pb --out-dir output`
enables chiplet placement through the normal PnR pipeline. The same configuration
applies to the parser's `run_placement` entry point and `default_fabric()`.

| Variable | Default in chiplet mode | Meaning |
| --- | --- | --- |
| `HWSIM_CHIPLET_GRID_X` | 2 | Physical chiplet columns |
| `HWSIM_CHIPLET_GRID_Y` | 2 | Physical chiplet rows |
| `HWSIM_CHIPLET_GRID_N` | 1 | Local hardware `GRID_N` |
| `HWSIM_INTERCHIP_TRAFFIC_COST` | 5 | Extra cost per estimated data tile per chiplet boundary |
| `HWSIM_ANNEAL_SECS` | Entry point default | Wall-clock annealing budget |
| `HWSIM_ANNEAL_ITERS` | Unset | Deterministic proposal count, overrides seconds |
| `HWSIM_PLACER_SEED` | Random | Reproducible placement seed |

Setting any chiplet grid variable also enables chiplet mode. Dimensions must be
positive and traffic cost finite and nonnegative. With no chiplet settings, the
existing fabric and placer are preserved. `HWSIM_FABRIC` cannot be combined with
chiplet mode; programmatic callers may construct `chiplet_fabric(x,y,n,cost)` and
pass it through `run_placement_with_fabric`.

Use matching hardware `CHIPLET_GRID_X`, `CHIPLET_GRID_Y`, and `GRID_N` settings.
Every chiplet has `(2N+1)` columns and `(2N+2)` rows, with the resource coordinates
in `ModernHeteroSystemImports.bsv`. For N=1 this means 3 IO, 3 PMU, 1 CU and 1 MMU
tiles per chiplet. Placement positions use `(row,column)` order. Chiplet coordinates
are `(row/local_height,column/local_width)`.

The packer permits untagged helpers alongside one logical owner, and refuses to
combine distinct `(domain,shard)` pairs. The placer colocates each owner on one
chiplet, separates sibling shards, permits independent domains to reuse chiplets,
and checks type, occupancy, contexts and ownership in initialization, proposals,
and final validation. Annealing can exchange whole chiplets or shard bundles as
well as local tile positions; the hardware tile layout remains fixed. Earlier
phases retain their owner-to-chiplet bindings in subsequent phases.

The traffic estimate is the product of the producer's static output stream
dimensions, summed over edges; dynamic or absent shapes fall back to one tile.
It is separate from the existing edge-count wirelength/congestion objective.
This cost guides placement and does not throttle compiler links or runtime links.

Insufficient resources produce an explicit diagnostic. Initial assignment uses
bounded backtracking (one million search states); exhausting that bound is reported
separately from a proven per-owner/type or sibling-count shortage. No constraint
is relaxed and tiles are never oversubscribed. Phased placement keeps prior mapping
decisions, so a late reservation conflict may require a different seed or layout.
