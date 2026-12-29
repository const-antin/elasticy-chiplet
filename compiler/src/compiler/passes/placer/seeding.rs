//! Connectivity-aware initial placement seeding strategies for both monolithic
//! and chiplet fabrics:
//!   - `auto` (default): `mincut` for chiplet fabrics, `multilevel` for monolithic
//!   - `legacy`    : original legality-only row-major / greedy assignment
//!   - `barycenter`: connectivity-ordered max-connected-first barycenter greedy
//!   - `mincut`    : capacity-constrained FM/KL min-cut partitioning + intra-region barycenter
//!   - `quadratic` : force-directed SOR Gauss-Seidel Laplacian solve + nearest-tile legalization
//!   - `multilevel`: conductance coarsening + 3-sided IO-aware multi-start layout + LAPJV
//!
//! Controlled via environment variables:
//!   - `HWSIM_PLACER_INIT`: "auto" | "legacy" | "barycenter" | "mincut" | "quadratic" | "multilevel"
//!   - `HWSIM_SA_TEMP_SCALE`: optional float in (0.0, 10.0]; defaults to 1.0 for
//!     `legacy`, 0.15 for chiplet seeded runs, and 0.05 for monolithic seeded runs.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};

use crate::compiler::graph::nodes::ChipletPlacement;

use super::{PlacementProblem, PlacementState, TileType};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum SeedMode {
    Auto,
    Legacy,
    Barycenter,
    MinCut,
    Quadratic,
    Multilevel,
}

impl SeedMode {
    pub(super) fn from_env() -> Self {
        match std::env::var("HWSIM_PLACER_INIT")
            .unwrap_or_else(|_| "auto".to_string())
            .to_ascii_lowercase()
            .as_str()
        {
            "" | "auto" => SeedMode::Auto,
            "legacy" => SeedMode::Legacy,
            "barycenter" => SeedMode::Barycenter,
            "mincut" | "min_cut" => SeedMode::MinCut,
            "quadratic" | "quad" => SeedMode::Quadratic,
            "multilevel" | "ml" => SeedMode::Multilevel,
            other => panic!(
                "Unknown HWSIM_PLACER_INIT={other:?}; expected auto|legacy|barycenter|mincut|quadratic|multilevel"
            ),
        }
    }

    pub(super) fn resolve(self, is_chiplet: bool) -> Self {
        match self {
            SeedMode::Auto => {
                if is_chiplet {
                    SeedMode::MinCut
                } else {
                    SeedMode::Multilevel
                }
            }
            other => other,
        }
    }

    pub(super) fn as_str(self) -> &'static str {
        match self {
            SeedMode::Auto => "auto",
            SeedMode::Legacy => "legacy",
            SeedMode::Barycenter => "barycenter",
            SeedMode::MinCut => "mincut",
            SeedMode::Quadratic => "quadratic",
            SeedMode::Multilevel => "multilevel",
        }
    }
}

/// Multiplier applied to initial SA temperature. Defaults to `1.0` for `legacy`,
/// `0.15` for chiplet seeded runs, and `0.05` for monolithic seeded runs so SA
/// refines instead of scrambling the seed. Override explicitly with `HWSIM_SA_TEMP_SCALE`.
pub(super) fn sa_temp_scale_for(is_chiplet: bool) -> f64 {
    if let Ok(v) = std::env::var("HWSIM_SA_TEMP_SCALE") {
        let parsed: f64 = v
            .parse()
            .expect("HWSIM_SA_TEMP_SCALE must be a positive float");
        assert!(
            parsed > 0.0 && parsed <= 10.0,
            "HWSIM_SA_TEMP_SCALE must be in (0, 10]"
        );
        return parsed;
    }
    match SeedMode::from_env() {
        SeedMode::Legacy => 1.0,
        _ if is_chiplet => 0.15,
        _ => 0.05,
    }
}

#[allow(dead_code)]
pub(super) fn sa_temp_scale() -> f64 {
    sa_temp_scale_for(false)
}

struct Unit {
    members: Vec<usize>,
    tile_type: TileType,
    type_idx: usize,
    ctxs: Vec<usize>,
    owner: Option<ChipletPlacement>,
    adj: Vec<(usize, f64)>,
    degree: f64,
    wl_adj: Vec<(usize, f64)>,
    wl_degree: f64,
}

struct UnitGraph {
    units: Vec<Unit>,
    multi_ctx: bool,
    rows: usize,
    cols: usize,
    is_chiplet: bool,
    grid_y: usize,
    grid_x: usize,
    tile_types_ordered: Vec<TileType>,
    tiles_by_type: HashMap<TileType, Vec<(usize, usize)>>,
    tiles_by_region_type: HashMap<((usize, usize), TileType), Vec<(usize, usize)>>,
    bindings: HashMap<ChipletPlacement, (usize, usize)>,
}

impl UnitGraph {
    fn build(problem: &PlacementProblem) -> Self {
        let rows = problem.fabric.rows();
        let cols = problem.fabric.cols();
        let multi_ctx = !problem.group_context.is_empty();
        let is_chiplet = problem.fabric.chiplets.is_some();
        let (grid_y, grid_x) = if let Some(t) = &problem.fabric.chiplets {
            (t.grid_y, t.grid_x)
        } else {
            let g_env = std::env::var("HWSIM_MINCUT_GRID")
                .ok()
                .and_then(|s| s.parse::<usize>().ok());
            let g = g_env.unwrap_or_else(|| if rows >= 16 && cols >= 16 { 4 } else { 2 });
            (g.min(rows.max(1)), g.min(cols.max(1)))
        };

        let mut tile_types_ordered: Vec<TileType> = Vec::new();
        let mut tile_type_idx: HashMap<TileType, usize> = HashMap::new();
        let mut tiles_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
        let mut tiles_by_region_type: HashMap<((usize, usize), TileType), Vec<(usize, usize)>> =
            HashMap::new();
        for r in 0..rows {
            for c in 0..cols {
                let ty = problem.fabric.tile_type_at(r, c);
                if ty == TileType::Reserved {
                    continue;
                }
                if !tile_type_idx.contains_key(&ty) {
                    let idx = tile_types_ordered.len();
                    tile_type_idx.insert(ty, idx);
                    tile_types_ordered.push(ty);
                }
                tiles_by_type.entry(ty).or_default().push((r, c));
                let reg = if is_chiplet {
                    problem.fabric.chiplet_at((r, c))
                } else {
                    (
                        (r * grid_y / rows.max(1)).min(grid_y - 1),
                        (c * grid_x / cols.max(1)).min(grid_x - 1),
                    )
                };
                tiles_by_region_type
                    .entry((reg, ty))
                    .or_default()
                    .push((r, c));
            }
        }

        let group_map: HashMap<usize, &_> =
            problem.groups.iter().map(|g| (g.id, g)).collect();
        let group_all_ctxs = |gid: usize| -> Vec<usize> {
            let mut v = Vec::new();
            if let Some(&c) = problem.group_context.get(&gid) {
                v.push(c);
            }
            if let Some(bc) = problem.blocked_contexts.get(&gid) {
                v.extend(bc.iter().copied());
            }
            v.sort_unstable();
            v.dedup();
            v
        };

        let mut raw_units: Vec<Vec<usize>> = Vec::new();
        let mut colocated = HashSet::new();
        for set in &problem.co_location_sets {
            let mut members: Vec<usize> = set
                .iter()
                .copied()
                .filter(|gid| group_map.contains_key(gid) && !colocated.contains(gid))
                .collect();
            members.sort_unstable();
            members.dedup();
            if !members.is_empty() {
                for &gid in &members {
                    colocated.insert(gid);
                }
                raw_units.push(members);
            }
        }
        for g in &problem.groups {
            if !colocated.contains(&g.id) {
                raw_units.push(vec![g.id]);
            }
        }
        // Canonicalize unit ordering by minimum member group ID for 100% determinism.
        raw_units.sort_by_key(|m| m[0]);

        let mut gid_to_unit: HashMap<usize, usize> = HashMap::new();
        let mut units: Vec<Unit> = Vec::with_capacity(raw_units.len());
        for (uid, members) in raw_units.into_iter().enumerate() {
            let first = group_map[&members[0]];
            let tile_type = first.tile_type;
            let type_idx = *tile_type_idx.entry(tile_type).or_insert_with(|| {
                let idx = tile_types_ordered.len();
                tile_types_ordered.push(tile_type);
                idx
            });
            let mut ctxs = Vec::new();
            let mut owner = None;
            for &gid in &members {
                gid_to_unit.insert(gid, uid);
                ctxs.extend(group_all_ctxs(gid));
                if owner.is_none() {
                    owner = group_map[&gid].chiplet_placement;
                }
            }
            ctxs.sort_unstable();
            ctxs.dedup();
            units.push(Unit {
                members,
                tile_type,
                type_idx,
                ctxs,
                owner,
                adj: Vec::new(),
                degree: 0.0,
                wl_adj: Vec::new(),
                wl_degree: 0.0,
            });
        }

        // Build deduplicated undirected weighted adjacency (traffic-weighted + exact WL weight).
        let mut adj_maps: Vec<BTreeMap<usize, f64>> = vec![BTreeMap::new(); units.len()];
        let mut wl_maps: Vec<BTreeMap<usize, f64>> = vec![BTreeMap::new(); units.len()];
        for conn in &problem.connections {
            let (Some(&u), Some(&v)) = (gid_to_unit.get(&conn.src), gid_to_unit.get(&conn.dst))
            else {
                continue;
            };
            if u == v {
                continue;
            }
            let w = (conn.traffic_volume.max(1) as f64).min(16.0);
            *adj_maps[u].entry(v).or_insert(0.0) += w;
            *adj_maps[v].entry(u).or_insert(0.0) += w;
            let ww = conn.weight.max(1) as f64;
            *wl_maps[u].entry(v).or_insert(0.0) += ww;
            *wl_maps[v].entry(u).or_insert(0.0) += ww;
        }
        for (u, (map, wmap)) in adj_maps.into_iter().zip(wl_maps.into_iter()).enumerate() {
            let edges: Vec<(usize, f64)> = map.into_iter().collect();
            let deg: f64 = edges.iter().map(|&(_, w)| w).sum();
            units[u].adj = edges;
            units[u].degree = deg;

            let wedges: Vec<(usize, f64)> = wmap.into_iter().collect();
            let wdeg: f64 = wedges.iter().map(|&(_, w)| w).sum();
            units[u].wl_adj = wedges;
            units[u].wl_degree = wdeg;
        }

        let bindings = problem
            .fabric
            .chiplets
            .as_ref()
            .map(|t| t.bindings.clone())
            .unwrap_or_default();

        UnitGraph {
            units,
            multi_ctx,
            rows,
            cols,
            is_chiplet,
            grid_y,
            grid_x,
            tile_types_ordered,
            tiles_by_type,
            tiles_by_region_type,
            bindings,
        }
    }

    fn region_of(&self, problem: &PlacementProblem, pos: (usize, usize)) -> (usize, usize) {
        if self.is_chiplet {
            problem.fabric.chiplet_at(pos)
        } else {
            (
                (pos.0 * self.grid_y / self.rows.max(1)).min(self.grid_y - 1),
                (pos.1 * self.grid_x / self.cols.max(1)).min(self.grid_x - 1),
            )
        }
    }

    fn region_center(&self, reg: (usize, usize)) -> (f64, f64) {
        let h = self.rows as f64 / self.grid_y.max(1) as f64;
        let w = self.cols as f64 / self.grid_x.max(1) as f64;
        ((reg.0 as f64 + 0.5) * h, (reg.1 as f64 + 0.5) * w)
    }
}

struct Occupancy {
    cols: usize,
    multi_ctx: bool,
    single: Vec<bool>,
    multi: HashMap<(usize, usize), HashSet<usize>>,
}

impl Occupancy {
    fn new(rows: usize, cols: usize, multi_ctx: bool) -> Self {
        Self {
            cols,
            multi_ctx,
            single: vec![false; rows * cols],
            multi: HashMap::new(),
        }
    }

    #[inline]
    fn is_free(&self, pos: (usize, usize), ctxs: &[usize]) -> bool {
        if !self.multi_ctx {
            !self.single[pos.0 * self.cols + pos.1]
        } else {
            let Some(taken) = self.multi.get(&pos) else {
                return true;
            };
            ctxs.iter().all(|c| !taken.contains(c))
        }
    }

    fn occupy(&mut self, pos: (usize, usize), ctxs: &[usize]) {
        if !self.multi_ctx {
            self.single[pos.0 * self.cols + pos.1] = true;
        } else {
            let entry = self.multi.entry(pos).or_default();
            for &c in ctxs {
                entry.insert(c);
            }
        }
    }
}

/// Order `IO` units by BFS over the unit graph so IOs that feed the same compute
/// subgraph are consecutive when laid around the perimeter ring.
fn bfs_io_order(ug: &UnitGraph) -> Vec<usize> {
    let io_units: Vec<usize> = (0..ug.units.len())
        .filter(|&u| ug.units[u].tile_type == TileType::IO)
        .collect();
    let mut visited = vec![false; ug.units.len()];
    let mut order = Vec::with_capacity(io_units.len());
    // Start from highest-degree IO in each connected component.
    let mut io_by_deg = io_units.clone();
    io_by_deg.sort_by(|&a, &b| {
        ug.units[b]
            .degree
            .partial_cmp(&ug.units[a].degree)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.cmp(&b))
    });
    for &start in &io_by_deg {
        if visited[start] {
            continue;
        }
        let mut q = VecDeque::new();
        visited[start] = true;
        q.push_back(start);
        while let Some(u) = q.pop_front() {
            if ug.units[u].tile_type == TileType::IO {
                order.push(u);
            }
            for &(v, _) in &ug.units[u].adj {
                if !visited[v] {
                    visited[v] = true;
                    q.push_back(v);
                }
            }
        }
    }
    order
}

/// Order perimeter IO coordinates clockwise around the fabric boundary so
/// consecutive indices in `bfs_io_order` land physically next to each other.
fn clockwise_perimeter_tiles(tiles: &[(usize, usize)], rows: usize, cols: usize) -> Vec<(usize, usize)> {
    let cy = rows as f64 * 0.5;
    let cx = cols as f64 * 0.5;
    let mut out = tiles.to_vec();
    out.sort_by(|&(r1, c1), &(r2, c2)| {
        let a1 = (r1 as f64 - cy).atan2(c1 as f64 - cx);
        let a2 = (r2 as f64 - cy).atan2(c2 as f64 - cx);
        a1.partial_cmp(&a2)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| (r1, c1).cmp(&(r2, c2)))
    });
    out
}

fn nearest_free_tile(
    candidates: &[(usize, usize)],
    occ: &Occupancy,
    ctxs: &[usize],
    tr: f64,
    tc: f64,
) -> Option<(usize, usize)> {
    let mut best: Option<(f64, (usize, usize))> = None;
    for &pos in candidates {
        if !occ.is_free(pos, ctxs) {
            continue;
        }
        let d = (pos.0 as f64 - tr).abs() + (pos.1 as f64 - tc).abs();
        if best.map_or(true, |(bd, _)| d < bd) {
            best = Some((d, pos));
        }
    }
    best.map(|(_, pos)| pos)
}

fn place_unit(
    ug: &UnitGraph,
    u: usize,
    pos: (usize, usize),
    occ: &mut Occupancy,
    unit_pos: &mut [Option<(usize, usize)>],
    state: &mut PlacementState,
) {
    occ.occupy(pos, &ug.units[u].ctxs);
    unit_pos[u] = Some(pos);
    for &gid in &ug.units[u].members {
        state.place(gid, pos.0, pos.1);
    }
}

/// Strategy 1: Connectivity-ordered max-connected-first barycenter greedy.
/// If `forced_region` is `Some`, each unit is placed inside its assigned region
/// (used by Strategy 2 `mincut` after partitioning).
fn seed_barycenter(
    problem: &PlacementProblem,
    ug: &UnitGraph,
    forced_region: Option<&[(usize, usize)]>,
) -> Option<PlacementState> {
    let n = ug.units.len();
    let mut occ = Occupancy::new(ug.rows, ug.cols, ug.multi_ctx);
    let mut unit_pos: Vec<Option<(usize, usize)>> = vec![None; n];
    let mut state = PlacementState::new();
    let mut conn_to_placed = vec![0.0f64; n];
    let mut placed_count = 0usize;

    let mark_placed = |u: usize,
                       pos: (usize, usize),
                       occ: &mut Occupancy,
                       unit_pos: &mut [Option<(usize, usize)>],
                       state: &mut PlacementState,
                       conn_to_placed: &mut [f64],
                       placed_count: &mut usize| {
        place_unit(ug, u, pos, occ, unit_pos, state);
        *placed_count += 1;
        for &(v, w) in &ug.units[u].adj {
            if unit_pos[v].is_none() {
                conn_to_placed[v] += w;
            }
        }
    };

    // 1) Seed IO units first in BFS connectivity order along the clockwise perimeter.
    let io_order = bfs_io_order(ug);
    if let Some(reg_of_u) = forced_region {
        // Place IOs inside their min-cut assigned region, spread clockwise.
        let mut by_reg: BTreeMap<(usize, usize), Vec<usize>> = BTreeMap::new();
        for &u in &io_order {
            by_reg.entry(reg_of_u[u]).or_default().push(u);
        }
        for (reg, us) in by_reg {
            let Some(raw_tiles) = ug.tiles_by_region_type.get(&(reg, TileType::IO)) else {
                return None;
            };
            let perim = clockwise_perimeter_tiles(raw_tiles, ug.rows, ug.cols);
            let k = us.len().max(1);
            for (i, &u) in us.iter().enumerate() {
                let target_idx = (i * perim.len()) / k;
                let (tr, tc) = perim[target_idx.min(perim.len() - 1)];
                let pos = nearest_free_tile(&perim, &occ, &ug.units[u].ctxs, tr as f64, tc as f64)?;
                mark_placed(
                    u,
                    pos,
                    &mut occ,
                    &mut unit_pos,
                    &mut state,
                    &mut conn_to_placed,
                    &mut placed_count,
                );
            }
        }
    } else if !io_order.is_empty() {
        let Some(raw_tiles) = ug.tiles_by_type.get(&TileType::IO) else {
            return None;
        };
        let perim = clockwise_perimeter_tiles(raw_tiles, ug.rows, ug.cols);
        let k = io_order.len().max(1);
        for (i, &u) in io_order.iter().enumerate() {
            let target_idx = (i * perim.len()) / k;
            let (tr, tc) = perim[target_idx.min(perim.len() - 1)];
            let candidates: &[(usize, usize)] = if let Some(owner) = ug.units[u].owner {
                if let Some(&bound) = ug.bindings.get(&owner) {
                    ug.tiles_by_region_type
                        .get(&(bound, TileType::IO))
                        .map(|v| v.as_slice())
                        .unwrap_or(&[])
                } else {
                    &perim
                }
            } else {
                &perim
            };
            let pos = nearest_free_tile(candidates, &occ, &ug.units[u].ctxs, tr as f64, tc as f64)?;
            mark_placed(
                u,
                pos,
                &mut occ,
                &mut unit_pos,
                &mut state,
                &mut conn_to_placed,
                &mut placed_count,
            );
        }
    }

    // 2) Greedily place remaining units in descending order of connectivity to placed units.
    while placed_count < n {
        let mut next_u = None;
        let mut best_key = (-1.0f64, -1.0f64);
        for u in 0..n {
            if unit_pos[u].is_some() {
                continue;
            }
            let key = (conn_to_placed[u], ug.units[u].degree);
            if next_u.is_none() || key > best_key {
                best_key = key;
                next_u = Some(u);
            }
        }
        let u = next_u?;

        // Weighted centroid of already-placed neighbors (or region/fabric center if none).
        let mut sum_r = 0.0;
        let mut sum_c = 0.0;
        let mut sum_w = 0.0;
        let mut reg_affinity: BTreeMap<(usize, usize), f64> = BTreeMap::new();
        for &(v, w) in &ug.units[u].adj {
            if let Some(vp) = unit_pos[v] {
                sum_r += vp.0 as f64 * w;
                sum_c += vp.1 as f64 * w;
                sum_w += w;
                let r = ug.region_of(problem, vp);
                *reg_affinity.entry(r).or_insert(0.0) += w;
            }
        }
        let (tr, tc) = if sum_w > 0.0 {
            (sum_r / sum_w, sum_c / sum_w)
        } else if let Some(reg_of_u) = forced_region {
            ug.region_center(reg_of_u[u])
        } else {
            (ug.rows as f64 * 0.5, ug.cols as f64 * 0.5)
        };

        let ty = ug.units[u].tile_type;
        let ctxs = &ug.units[u].ctxs;

        let pos = if let Some(reg_of_u) = forced_region {
            let reg = reg_of_u[u];
            let local = ug
                .tiles_by_region_type
                .get(&(reg, ty))
                .map(|v| v.as_slice())
                .unwrap_or(&[]);
            nearest_free_tile(local, &occ, ctxs, tr, tc).or_else(|| {
                let all = ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[]);
                nearest_free_tile(all, &occ, ctxs, tr, tc)
            })?
        } else if ug.is_chiplet {
            // Try pre-bound chiplet first, else chiplet with strongest neighbor affinity.
            let mut chosen = None;
            if let Some(owner) = ug.units[u].owner {
                if let Some(&bound) = ug.bindings.get(&owner) {
                    if let Some(local) = ug.tiles_by_region_type.get(&(bound, ty)) {
                        chosen = nearest_free_tile(local, &occ, ctxs, tr, tc);
                    }
                }
            }
            if chosen.is_none() && !reg_affinity.is_empty() {
                let mut ranked: Vec<((usize, usize), f64)> = reg_affinity.into_iter().collect();
                ranked.sort_by(|a, b| {
                    b.1.partial_cmp(&a.1)
                        .unwrap_or(std::cmp::Ordering::Equal)
                        .then_with(|| a.0.cmp(&b.0))
                });
                for (reg, _) in ranked {
                    if let Some(local) = ug.tiles_by_region_type.get(&(reg, ty)) {
                        if let Some(p) = nearest_free_tile(local, &occ, ctxs, tr, tc) {
                            chosen = Some(p);
                            break;
                        }
                    }
                }
            }
            chosen.or_else(|| {
                let all = ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[]);
                nearest_free_tile(all, &occ, ctxs, tr, tc)
            })?
        } else {
            let all = ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[]);
            nearest_free_tile(all, &occ, ctxs, tr, tc)?
        };

        mark_placed(
            u,
            pos,
            &mut occ,
            &mut unit_pos,
            &mut state,
            &mut conn_to_placed,
            &mut placed_count,
        );
    }

    Some(state)
}

/// Strategy 2: Recursive capacity-constrained FM/KL min-cut bisection with
/// terminal propagation into `grid_y x grid_x` regions (physical chiplets or
/// 4x4 monolithic bins), followed by intra-region barycenter placement.
fn seed_mincut(problem: &PlacementProblem, ug: &UnitGraph) -> Option<PlacementState> {
    let n = ug.units.len();
    if ug.grid_y <= 1 && ug.grid_x <= 1 {
        return seed_barycenter(problem, ug, None);
    }

    // Precompute exact per-leaf-region TileType capacities.
    let mut leaf_cap: Vec<Vec<HashMap<TileType, usize>>> =
        vec![vec![HashMap::new(); ug.grid_x]; ug.grid_y];
    for (&((ry, rx), ty), tiles) in &ug.tiles_by_region_type {
        if ry < ug.grid_y && rx < ug.grid_x {
            *leaf_cap[ry][rx].entry(ty).or_insert(0) += tiles.len();
        }
    }

    let sum_rect_cap = |r0: usize, r1: usize, c0: usize, c1: usize| -> HashMap<TileType, usize> {
        let mut cap = HashMap::new();
        for ry in r0..r1 {
            for rx in c0..c1 {
                for (&ty, &cnt) in &leaf_cap[ry][rx] {
                    *cap.entry(ty).or_insert(0) += cnt;
                }
            }
        }
        cap
    };

    // Track current bounding box (r0, r1, c0, c1) for every unit (starts at full grid).
    let mut unit_box: Vec<(usize, usize, usize, usize)> = vec![(0, ug.grid_y, 0, ug.grid_x); n];
    let mut unit_bound: Vec<Option<(usize, usize)>> = vec![None; n];
    for u in 0..n {
        if let Some(owner) = ug.units[u].owner {
            if let Some(&bound) = ug.bindings.get(&owner) {
                unit_bound[u] = Some(bound);
            }
        }
    }

    let mut queue: VecDeque<(usize, usize, usize, usize)> = VecDeque::new();
    queue.push_back((0, ug.grid_y, 0, ug.grid_x));

    while let Some((r0, r1, c0, c1)) = queue.pop_front() {
        let h = r1 - r0;
        let w = c1 - c0;
        if h <= 1 && w <= 1 {
            continue;
        }
        let split_horiz = h >= w;
        let (box_a, box_b) = if split_horiz {
            let mid = r0 + h / 2;
            ((r0, mid, c0, c1), (mid, r1, c0, c1))
        } else {
            let mid = c0 + w / 2;
            ((r0, r1, c0, mid), (r0, r1, mid, c1))
        };

        let members: Vec<usize> = (0..n)
            .filter(|&u| unit_box[u] == (r0, r1, c0, c1))
            .collect();
        if members.is_empty() {
            queue.push_back(box_a);
            queue.push_back(box_b);
            continue;
        }

        let mut cap_a = sum_rect_cap(box_a.0, box_a.1, box_a.2, box_a.3);
        let mut cap_b = sum_rect_cap(box_b.0, box_b.1, box_b.2, box_b.3);

        // Center of any box in region coordinates (for terminal propagation).
        let center_of = |b: (usize, usize, usize, usize)| -> (f64, f64) {
            ((b.0 + b.1) as f64 * 0.5, (b.2 + b.3) as f64 * 0.5)
        };
        let ca = center_of(box_a);
        let cb = center_of(box_b);

        // External terminal-propagation bias: positive means unit prefers side A over B.
        let mut in_box = vec![false; n];
        for &u in &members {
            in_box[u] = true;
        }
        let mut ext_bias_a = vec![0.0f64; n];
        for &u in &members {
            let mut bias = 0.0;
            for &(v, w_edge) in &ug.units[u].adj {
                if !in_box[v] {
                    let cv = center_of(unit_box[v]);
                    let da = (cv.0 - ca.0).abs() + (cv.1 - ca.1).abs();
                    let db = (cv.0 - cb.0).abs() + (cv.1 - cb.1).abs();
                    bias += w_edge * (db - da);
                }
            }
            ext_bias_a[u] = bias;
        }

        // Initial assignment to side 0 (A) or 1 (B).
        let mut side: HashMap<usize, u8> = HashMap::with_capacity(members.len());
        let mut locked: HashSet<usize> = HashSet::new();
        for &u in &members {
            if let Some((br, bc)) = unit_bound[u] {
                let s = if br >= box_a.0 && br < box_a.1 && bc >= box_a.2 && bc < box_a.3 {
                    0u8
                } else {
                    1u8
                };
                let c = if s == 0 { &mut cap_a } else { &mut cap_b };
                let avail = c.entry(ug.units[u].tile_type).or_insert(0);
                if *avail == 0 {
                    return None;
                }
                *avail -= 1;
                side.insert(u, s);
                locked.insert(u);
            }
        }

        // Grow connected halves from strongest terminal-propagated / highest-degree units.
        let mut aff_a: HashMap<usize, f64> = HashMap::with_capacity(members.len());
        let mut aff_b: HashMap<usize, f64> = HashMap::with_capacity(members.len());
        let mut load_a = side.values().filter(|&&s| s == 0).count();
        let mut load_b = side.values().filter(|&&s| s == 1).count();
        for &u in &members {
            let Some(&s) = side.get(&u) else { continue };
            for &(v, w_edge) in &ug.units[u].adj {
                if in_box[v] && !side.contains_key(&v) {
                    if s == 0 {
                        *aff_a.entry(v).or_insert(0.0) += w_edge;
                    } else {
                        *aff_b.entry(v).or_insert(0.0) += w_edge;
                    }
                }
            }
        }

        while side.len() < members.len() {
            let mut best_u = None;
            let mut best_s = 0u8;
            let mut best_key = (f64::NEG_INFINITY, 0isize, f64::NEG_INFINITY);
            for &u in &members {
                if side.contains_key(&u) {
                    continue;
                }
                let ty = ug.units[u].tile_type;
                let can_a = cap_a.get(&ty).copied().unwrap_or(0) > 0;
                let can_b = cap_b.get(&ty).copied().unwrap_or(0) > 0;
                if !can_a && !can_b {
                    return None;
                }
                let aa = aff_a.get(&u).copied().unwrap_or(0.0) + ext_bias_a[u].max(0.0);
                let ab = aff_b.get(&u).copied().unwrap_or(0.0) + (-ext_bias_a[u]).max(0.0);
                if can_a {
                    let key = (aa - ab, -(load_a as isize), ug.units[u].degree);
                    if best_u.is_none() || key > best_key {
                        best_key = key;
                        best_u = Some(u);
                        best_s = 0;
                    }
                }
                if can_b {
                    let key = (ab - aa, -(load_b as isize), ug.units[u].degree);
                    if best_u.is_none() || key > best_key {
                        best_key = key;
                        best_u = Some(u);
                        best_s = 1;
                    }
                }
            }
            let u = best_u?;
            side.insert(u, best_s);
            if best_s == 0 {
                *cap_a.get_mut(&ug.units[u].tile_type).unwrap() -= 1;
                load_a += 1;
            } else {
                *cap_b.get_mut(&ug.units[u].tile_type).unwrap() -= 1;
                load_b += 1;
            }
            for &(v, w_edge) in &ug.units[u].adj {
                if in_box[v] && !side.contains_key(&v) {
                    if best_s == 0 {
                        *aff_a.entry(v).or_insert(0.0) += w_edge;
                    } else {
                        *aff_b.entry(v).or_insert(0.0) += w_edge;
                    }
                }
            }
        }

        // FM/KL refinement: 1-way moves + same-TileType swaps minimizing cut + terminal bias.
        for _pass in 0..16 {
            let mut improved = false;
            for &u in &members {
                if locked.contains(&u) {
                    continue;
                }
                let su = side[&u];
                let other = 1 - su;
                let ty = ug.units[u].tile_type;
                let cap_other = if other == 0 { &cap_a } else { &cap_b };
                if cap_other.get(&ty).copied().unwrap_or(0) == 0 {
                    continue;
                }
                let mut gain = if su == 0 { -ext_bias_a[u] } else { ext_bias_a[u] };
                for &(v, w_edge) in &ug.units[u].adj {
                    if let Some(&sv) = side.get(&v) {
                        if sv == other {
                            gain += w_edge;
                        } else {
                            gain -= w_edge;
                        }
                    }
                }
                if gain > 1e-9 {
                    side.insert(u, other);
                    if other == 0 {
                        *cap_a.get_mut(&ty).unwrap() -= 1;
                        *cap_b.entry(ty).or_insert(0) += 1;
                    } else {
                        *cap_b.get_mut(&ty).unwrap() -= 1;
                        *cap_a.entry(ty).or_insert(0) += 1;
                    }
                    improved = true;
                }
            }
            for i in 0..members.len() {
                let u = members[i];
                if locked.contains(&u) {
                    continue;
                }
                let su = side[&u];
                let ty = ug.units[u].tile_type;
                for &v in &members[(i + 1)..] {
                    if locked.contains(&v) || ug.units[v].tile_type != ty || side[&v] == su {
                        continue;
                    }
                    let sv = side[&v];
                    let mut gain = if su == 0 {
                        -ext_bias_a[u] + ext_bias_a[v]
                    } else {
                        ext_bias_a[u] - ext_bias_a[v]
                    };
                    for &(nb, w_edge) in &ug.units[u].adj {
                        if nb == v {
                            continue;
                        }
                        if let Some(&sn) = side.get(&nb) {
                            gain += if sn == sv { w_edge } else { -w_edge };
                        }
                    }
                    for &(nb, w_edge) in &ug.units[v].adj {
                        if nb == u {
                            continue;
                        }
                        if let Some(&sn) = side.get(&nb) {
                            gain += if sn == su { w_edge } else { -w_edge };
                        }
                    }
                    if gain > 1e-9 {
                        side.insert(u, sv);
                        side.insert(v, su);
                        improved = true;
                        break;
                    }
                }
            }
            if !improved {
                break;
            }
        }

        for (&u, &s) in &side {
            unit_box[u] = if s == 0 { box_a } else { box_b };
        }
        queue.push_back(box_a);
        queue.push_back(box_b);
    }

    let forced_regions: Vec<(usize, usize)> = unit_box.into_iter().map(|b| (b.0, b.2)).collect();
    seed_barycenter(problem, ug, Some(&forced_regions))
}

/// Strategy 3: Force-directed SOR Gauss-Seidel quadratic Laplacian placement +
/// spread + degree-ordered nearest-legal-tile legalization.
fn seed_quadratic(problem: &PlacementProblem, ug: &UnitGraph) -> Option<PlacementState> {
    let n = ug.units.len();
    let mut x = vec![ug.cols as f64 * 0.5; n];
    let mut y = vec![ug.rows as f64 * 0.5; n];
    let mut fixed = vec![false; n];

    // 1) Anchor IO units around the clockwise perimeter in BFS connectivity order.
    let io_order = bfs_io_order(ug);
    if !io_order.is_empty() {
        let raw_io = ug.tiles_by_type.get(&TileType::IO)?;
        let perim = clockwise_perimeter_tiles(raw_io, ug.rows, ug.cols);
        let k = io_order.len().max(1);
        for (i, &u) in io_order.iter().enumerate() {
            let idx = (i * perim.len()) / k;
            let (r, c) = perim[idx.min(perim.len() - 1)];
            y[u] = r as f64;
            x[u] = c as f64;
            fixed[u] = true;
        }
    }

    // Also anchor any pre-bound chiplet units to their bound chiplet center lightly.
    let cx = ug.cols as f64 * 0.5;
    let cy = ug.rows as f64 * 0.5;
    let omega = 1.35;
    let eps = 1e-3;

    // 2) 80 iterations of SOR Gauss-Seidel on the sparse Laplacian.
    for _ in 0..80 {
        for u in 0..n {
            if fixed[u] || ug.units[u].adj.is_empty() {
                continue;
            }
            let (ax, ay, aw) = if let Some(owner) = ug.units[u].owner {
                if let Some(&bound) = ug.bindings.get(&owner) {
                    let (br, bc) = ug.region_center(bound);
                    (bc, br, 0.25)
                } else {
                    (cx, cy, eps)
                }
            } else {
                (cx, cy, eps)
            };
            let mut sx = ax * aw;
            let mut sy = ay * aw;
            let mut sw = aw;
            for &(v, w) in &ug.units[u].adj {
                sx += w * x[v];
                sy += w * y[v];
                sw += w;
            }
            let nx = sx / sw;
            let ny = sy / sw;
            x[u] += omega * (nx - x[u]);
            y[u] += omega * (ny - y[u]);
        }
    }

    // 3) Stretch non-IO coordinates gently to cover [10%, 90%] of the fabric so
    //    clusters don't pile up in the center before legalization.
    let mut min_x = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_y = f64::NEG_INFINITY;
    for u in 0..n {
        if !fixed[u] {
            min_x = min_x.min(x[u]);
            max_x = max_x.max(x[u]);
            min_y = min_y.min(y[u]);
            max_y = max_y.max(y[u]);
        }
    }
    let span_x = (max_x - min_x).max(1e-6);
    let span_y = (max_y - min_y).max(1e-6);
    for u in 0..n {
        if !fixed[u] {
            x[u] = (0.1 + 0.8 * ((x[u] - min_x) / span_x)) * (ug.cols.saturating_sub(1) as f64);
            y[u] = (0.1 + 0.8 * ((y[u] - min_y) / span_y)) * (ug.rows.saturating_sub(1) as f64);
        }
    }

    // 4) Legalize: snap units in descending degree order (IOs first, then hubs)
    //    to the nearest free legal tile of matching TileType.
    let mut order: Vec<usize> = (0..n).collect();
    order.sort_by(|&a, &b| {
        let a_io = ug.units[a].tile_type == TileType::IO;
        let b_io = ug.units[b].tile_type == TileType::IO;
        b_io.cmp(&a_io)
            .then_with(|| {
                ug.units[b]
                    .degree
                    .partial_cmp(&ug.units[a].degree)
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .then_with(|| a.cmp(&b))
    });

    let mut occ = Occupancy::new(ug.rows, ug.cols, ug.multi_ctx);
    let mut unit_pos: Vec<Option<(usize, usize)>> = vec![None; n];
    let mut state = PlacementState::new();

    for u in order {
        let ty = ug.units[u].tile_type;
        let ctxs = &ug.units[u].ctxs;
        let (tr, tc) = (y[u], x[u]);
        let candidates: &[(usize, usize)] = if let Some(owner) = ug.units[u].owner {
            if let Some(&bound) = ug.bindings.get(&owner) {
                ug.tiles_by_region_type
                    .get(&(bound, ty))
                    .map(|v| v.as_slice())
                    .unwrap_or(&[])
            } else {
                ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[])
            }
        } else {
            ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[])
        };
        let pos = nearest_free_tile(candidates, &occ, ctxs, tr, tc)?;
        place_unit(ug, u, pos, &mut occ, &mut unit_pos, &mut state);
    }

    let _ = problem;
    Some(state)
}

/// Exact warm-start Jonker-Volgenant / shortest-augmenting-path solver for
/// rectangular linear assignment (`m <= n`) with `i64` costs (row-major `m * n`).
fn solve_lap(cost: &[i64], m: usize, n: usize) -> Option<Vec<usize>> {
    if m == 0 {
        return Some(Vec::new());
    }
    if m > n || cost.len() != m * n {
        return None;
    }
    const INF: i64 = i64::MAX / 4;
    let mut u = vec![0i64; m + 1];
    let mut v = vec![0i64; n + 1];
    let mut p = vec![0usize; n + 1];
    let mut row_match = vec![0usize; m + 1];
    let mut way = vec![0usize; n + 1];
    let mut minv = vec![INF; n + 1];
    let mut used = vec![false; n + 1];

    // Dual warm-start: row reduction (keeps v[j] == 0 <= 0 for all unmatched cols,
    // preserving exact optimality for rectangular m <= n).
    for i in 1..=m {
        let row = &cost[(i - 1) * n..i * n];
        let mut rm = INF;
        for &c in row {
            if c < rm {
                rm = c;
            }
        }
        u[i] = rm;
    }
    // Greedy initial matching on zero-reduced-cost edges.
    for i in 1..=m {
        let row = &cost[(i - 1) * n..i * n];
        let ui = u[i];
        for j in 1..=n {
            if p[j] == 0 && row[j - 1] - ui == 0 {
                p[j] = i;
                row_match[i] = j;
                break;
            }
        }
    }

    // Shortest augmenting path for each remaining unmatched row.
    for i in 1..=m {
        if row_match[i] != 0 {
            continue;
        }
        p[0] = i;
        let mut j0 = 0usize;
        minv.fill(INF);
        used.fill(false);
        loop {
            used[j0] = true;
            let i0 = p[j0];
            let row = &cost[(i0 - 1) * n..i0 * n];
            let ui0 = u[i0];
            let mut delta = INF;
            let mut j1 = 0usize;
            for j in 1..=n {
                if !used[j] {
                    let cur = row[j - 1] - ui0 - v[j];
                    if cur < minv[j] {
                        minv[j] = cur;
                        way[j] = j0;
                    }
                    if minv[j] < delta {
                        delta = minv[j];
                        j1 = j;
                    }
                }
            }
            for j in 0..=n {
                if used[j] {
                    u[p[j]] += delta;
                    v[j] -= delta;
                } else {
                    minv[j] -= delta;
                }
            }
            j0 = j1;
            if p[j0] == 0 {
                break;
            }
        }
        loop {
            let j1 = way[j0];
            p[j0] = p[j1];
            j0 = j1;
            if j0 == 0 {
                break;
            }
        }
    }

    let mut res = vec![0usize; m];
    for j in 1..=n {
        if p[j] > 0 {
            res[p[j] - 1] = j - 1;
        }
    }
    Some(res)
}

#[inline]
fn l1_pos(a: (usize, usize), b: (usize, usize)) -> usize {
    a.0.abs_diff(b.0) + a.1.abs_diff(b.1)
}

fn compute_exact_wl(ug: &UnitGraph, unit_pos: &[Option<(usize, usize)>]) -> f64 {
    let mut wl = 0.0;
    for u in 0..ug.units.len() {
        let Some(pu) = unit_pos[u] else { continue };
        for &(v, w) in &ug.units[u].wl_adj {
            if v > u {
                if let Some(pv) = unit_pos[v] {
                    wl += w * (l1_pos(pu, pv) as f64);
                }
            }
        }
    }
    wl
}

fn weighted_median(vals: &mut [(usize, f64)]) -> usize {
    vals.sort_by_key(|&(coord, _)| coord);
    let total: f64 = vals.iter().map(|&(_, w)| w).sum();
    let half = 0.5 * total;
    let mut acc = 0.0;
    for &(coord, w) in vals.iter() {
        acc += w;
        if acc >= half {
            return coord;
        }
    }
    vals.last().map(|&(c, _)| c).unwrap_or(0)
}

/// Power-iteration approximate 2D Fiedler embedding of the non-IO subgraph on
/// the normalized adjacency `(I + D^-1/2 A D^-1/2) / 2`, deflated against `D^1/2 1`.
fn compute_spectral_2d(
    adj: &[Vec<(usize, f64)>],
    is_io: &[bool],
    w_f: f64,
    h_f: f64,
) -> (Vec<f64>, Vec<f64>) {
    let n = adj.len();
    let cx = w_f * 0.5;
    let cy = h_f * 0.5;
    let non_io: Vec<usize> = (0..n).filter(|&u| !is_io[u]).collect();
    let m = non_io.len();
    if m <= 2 {
        let mut x = vec![cx; n];
        let mut y = vec![cy; n];
        for (i, &u) in non_io.iter().enumerate() {
            x[u] = (0.25 + 0.5 * (i as f64)) * w_f;
            y[u] = cy;
        }
        return (x, y);
    }

    let mut inv_idx = vec![usize::MAX; n];
    for (i, &u) in non_io.iter().enumerate() {
        inv_idx[u] = i;
    }
    let mut deg = vec![0.0f64; m];
    for (i, &u) in non_io.iter().enumerate() {
        let mut d = 0.0;
        for &(v, w) in &adj[u] {
            if inv_idx[v] != usize::MAX {
                d += w;
            }
        }
        deg[i] = d.max(1e-6);
    }
    let sqrt_d: Vec<f64> = deg.iter().map(|&d| d.sqrt()).collect();
    let inv_sqrt_d: Vec<f64> = sqrt_d.iter().map(|&s| 1.0 / s).collect();
    let d_norm2: f64 = deg.iter().sum::<f64>().max(1e-9);

    let orthogonalize_and_norm = |vec: &mut [f64], basis: &[&[f64]]| {
        // Project out trivial eigenvector sqrt_d.
        let dot0: f64 = vec.iter().zip(sqrt_d.iter()).map(|(a, b)| a * b).sum();
        let coeff0 = dot0 / d_norm2;
        for i in 0..m {
            vec[i] -= coeff0 * sqrt_d[i];
        }
        for b in basis {
            let dot: f64 = vec.iter().zip(b.iter()).map(|(a, c)| a * c).sum();
            for i in 0..m {
                vec[i] -= dot * b[i];
            }
        }
        let norm = vec.iter().map(|a| a * a).sum::<f64>().sqrt();
        if norm > 1e-12 {
            for a in vec.iter_mut() {
                *a /= norm;
            }
        }
    };

    let apply_norm_adj = |src: &[f64], dst: &mut [f64]| {
        for (i, &u) in non_io.iter().enumerate() {
            let mut sum = 0.0;
            for &(v, w) in &adj[u] {
                let j = inv_idx[v];
                if j != usize::MAX {
                    sum += w * inv_sqrt_d[j] * src[j];
                }
            }
            dst[i] = 0.5 * src[i] + 0.5 * inv_sqrt_d[i] * sum;
        }
    };

    let mut v1: Vec<f64> = (0..m)
        .map(|i| (((i.wrapping_mul(2654435761) ^ 0x5bf03635) % 1000) as f64) / 1000.0 - 0.5)
        .collect();
    let mut v2: Vec<f64> = (0..m)
        .map(|i| (((i.wrapping_mul(2246822519) ^ 0x9e3779b9) % 1000) as f64) / 1000.0 - 0.5)
        .collect();
    let mut tmp = vec![0.0f64; m];

    orthogonalize_and_norm(&mut v1, &[]);
    for _ in 0..45 {
        apply_norm_adj(&v1, &mut tmp);
        v1.copy_from_slice(&tmp);
        orthogonalize_and_norm(&mut v1, &[]);
    }

    orthogonalize_and_norm(&mut v2, &[&v1]);
    for _ in 0..45 {
        apply_norm_adj(&v2, &mut tmp);
        v2.copy_from_slice(&tmp);
        orthogonalize_and_norm(&mut v2, &[&v1]);
    }

    let mut x = vec![cx; n];
    let mut y = vec![cy; n];
    let mut min_x = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_y = f64::NEG_INFINITY;
    for (i, &u) in non_io.iter().enumerate() {
        let px = v1[i] * inv_sqrt_d[i];
        let py = v2[i] * inv_sqrt_d[i];
        x[u] = px;
        y[u] = py;
        min_x = min_x.min(px);
        max_x = max_x.max(px);
        min_y = min_y.min(py);
        max_y = max_y.max(py);
    }
    let sx = (max_x - min_x).max(1e-9);
    let sy = (max_y - min_y).max(1e-9);
    for &u in &non_io {
        x[u] = (0.1 + 0.8 * ((x[u] - min_x) / sx)) * w_f;
        y[u] = (0.1 + 0.8 * ((y[u] - min_y) / sy)) * h_f;
    }
    for u in 0..n {
        if is_io[u] {
            let mut sx_i = 0.0;
            let mut sy_i = 0.0;
            let mut sw_i = 0.0;
            for &(v, w) in &adj[u] {
                if !is_io[v] {
                    sx_i += w * x[v];
                    sy_i += w * y[v];
                    sw_i += w;
                }
            }
            if sw_i > 0.0 {
                x[u] = (sx_i / sw_i).clamp(0.5, (w_f - 0.5).max(0.5));
                y[u] = (sy_i / sw_i).clamp(0.5, (h_f - 0.5).max(0.5));
            }
        }
    }
    (x, y)
}

/// Coarse-level Fruchterman-Reingold force-directed layout with true IO-tile
/// boundary attraction (respecting 3-sided / arbitrary IO perimeters).
fn run_coarse_fr(
    adj: &[Vec<(usize, f64)>],
    mass: &[f64],
    is_io: &[bool],
    io_tiles: &[(f64, f64)],
    w_f: f64,
    h_f: f64,
    fr_iters: usize,
    x: &mut [f64],
    y: &mut [f64],
) {
    let n = adj.len();
    if n <= 1 {
        return;
    }
    let cx = w_f * 0.5;
    let cy = h_f * 0.5;
    let total_mass: f64 = mass.iter().sum::<f64>().max(1.0);
    let k = ((w_f * h_f) / total_mass).sqrt().max(1.0);
    let mut dx = vec![0.0f64; n];
    let mut dy = vec![0.0f64; n];
    let x_hi = (w_f - 0.5).max(0.5);
    let y_hi = (h_f - 0.5).max(0.5);

    for iter in 0..fr_iters {
        dx.fill(0.0);
        dy.fill(0.0);

        // Pairwise mass-weighted repulsion.
        for u in 0..n {
            for v in (u + 1)..n {
                let vx = x[u] - x[v];
                let vy = y[u] - y[v];
                let dist = (vx * vx + vy * vy + 1e-4).sqrt();
                let m_prod = (mass[u] * mass[v]).sqrt();
                let f = (k * k * m_prod) / dist;
                let fx = (vx / dist) * f;
                let fy = (vy / dist) * f;
                dx[u] += fx;
                dy[u] += fy;
                dx[v] -= fx;
                dy[v] -= fy;
            }
        }

        // Weighted attractive springs along edges.
        for u in 0..n {
            for &(v, w) in &adj[u] {
                if v <= u {
                    continue;
                }
                let vx = x[v] - x[u];
                let vy = y[v] - y[u];
                let dist = (vx * vx + vy * vy + 1e-4).sqrt();
                let w_eff = w.powf(0.75);
                let f = (dist * dist * w_eff) / k;
                let fx = (vx / dist) * f;
                let fy = (vy / dist) * f;
                dx[u] += fx;
                dy[u] += fy;
                dx[v] -= fx;
                dy[v] -= fy;
            }
        }

        // Pull IO nodes toward their nearest actual IO tile (never toward an IO-free edge).
        for u in 0..n {
            if is_io[u] && !io_tiles.is_empty() {
                let mut best_d2 = f64::INFINITY;
                let mut tx = x[u];
                let mut ty = y[u];
                for &(ix, iy) in io_tiles {
                    let ex = ix - x[u];
                    let ey = iy - y[u];
                    let d2 = ex * ex + ey * ey;
                    if d2 < best_d2 {
                        best_d2 = d2;
                        tx = ix;
                        ty = iy;
                    }
                }
                let d = best_d2.sqrt().max(1e-4);
                let pull = (0.45 * k).min(d);
                dx[u] += ((tx - x[u]) / d) * pull;
                dy[u] += ((ty - y[u]) / d) * pull;
            } else if !is_io[u] {
                dx[u] += 0.02 * (cx - x[u]);
                dy[u] += 0.02 * (cy - y[u]);
            }
        }

        let frac = iter as f64 / fr_iters.max(1) as f64;
        let max_step = (w_f.max(h_f) * 0.12) * (1.0 - 0.92 * frac);
        for u in 0..n {
            let mag = (dx[u] * dx[u] + dy[u] * dy[u]).sqrt();
            if mag > 1e-9 {
                let step = mag.min(max_step);
                x[u] = (x[u] + (dx[u] / mag) * step).clamp(0.5, x_hi);
                y[u] = (y[u] + (dy[u] / mag) * step).clamp(0.5, y_hi);
            }
        }
    }
}

/// Evaluate all 8 dihedral symmetries (or identity-only for chiplet fabrics) of
/// a coarse embedding against the actual IO perimeter tiles via exact IO LAPJV,
/// returning `(best_score, oriented_x, oriented_y)`.
fn best_dihedral_orientation(
    adj: &[Vec<(usize, f64)>],
    is_io: &[bool],
    io_tiles: &[(f64, f64)],
    w_f: f64,
    h_f: f64,
    allow_dihedral: bool,
    base_x: &[f64],
    base_y: &[f64],
) -> (f64, Vec<f64>, Vec<f64>) {
    let n = adj.len();
    let mut min_x = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_y = f64::NEG_INFINITY;
    for u in 0..n {
        if !is_io[u] {
            min_x = min_x.min(base_x[u]);
            max_x = max_x.max(base_x[u]);
            min_y = min_y.min(base_y[u]);
            max_y = max_y.max(base_y[u]);
        }
    }
    let span_x = (max_x - min_x).max(1e-6);
    let span_y = (max_y - min_y).max(1e-6);
    let io_nodes: Vec<usize> = (0..n).filter(|&u| is_io[u]).collect();
    let n_orients = if allow_dihedral { 8 } else { 1 };

    let mut best_score = f64::INFINITY;
    let mut best_x = base_x.to_vec();
    let mut best_y = base_y.to_vec();
    let mut cand_x = vec![0.0f64; n];
    let mut cand_y = vec![0.0f64; n];

    for orient in 0..n_orients {
        let flip_x = (orient & 1) != 0;
        let flip_y = (orient & 2) != 0;
        let swap_xy = (orient & 4) != 0;

        for u in 0..n {
            if !is_io[u] {
                let mut nx = if min_x.is_finite() {
                    (base_x[u] - min_x) / span_x
                } else {
                    0.5
                };
                let mut ny = if min_y.is_finite() {
                    (base_y[u] - min_y) / span_y
                } else {
                    0.5
                };
                if flip_x {
                    nx = 1.0 - nx;
                }
                if flip_y {
                    ny = 1.0 - ny;
                }
                if swap_xy {
                    std::mem::swap(&mut nx, &mut ny);
                }
                cand_x[u] = (0.06 + 0.88 * nx) * w_f;
                cand_y[u] = (0.06 + 0.88 * ny) * h_f;
            }
        }

        // Compute interior coarse Manhattan WL.
        let mut score = 0.0;
        for u in 0..n {
            if is_io[u] {
                continue;
            }
            for &(v, w) in &adj[u] {
                if !is_io[v] && v > u {
                    score += w * ((cand_x[u] - cand_x[v]).abs() + (cand_y[u] - cand_y[v]).abs());
                }
            }
        }

        // Exact IO LAPJV against actual IO perimeter tiles.
        let m_io = io_nodes.len();
        let t_io = io_tiles.len();
        if m_io > 0 && m_io <= t_io {
            let mut cost = vec![0i64; m_io * t_io];
            for (i, &u) in io_nodes.iter().enumerate() {
                let row = &mut cost[i * t_io..(i + 1) * t_io];
                for (j, &(ix, iy)) in io_tiles.iter().enumerate() {
                    let mut c = 0.0;
                    for &(v, w) in &adj[u] {
                        if !is_io[v] {
                            c += w * ((ix - cand_x[v]).abs() + (iy - cand_y[v]).abs());
                        }
                    }
                    row[j] = (c * 64.0).round() as i64;
                }
            }
            if let Some(assign) = solve_lap(&cost, m_io, t_io) {
                let mut io_wl = 0.0;
                for (i, &u) in io_nodes.iter().enumerate() {
                    let (ix, iy) = io_tiles[assign[i]];
                    cand_x[u] = ix;
                    cand_y[u] = iy;
                    io_wl += cost[i * t_io + assign[i]] as f64 / 64.0;
                }
                score += io_wl;
            }
        } else {
            for &u in &io_nodes {
                let mut sx = 0.0;
                let mut sy = 0.0;
                let mut sw = 0.0;
                for &(v, w) in &adj[u] {
                    if !is_io[v] {
                        sx += w * cand_x[v];
                        sy += w * cand_y[v];
                        sw += w;
                    }
                }
                if sw > 0.0 {
                    cand_x[u] = sx / sw;
                    cand_y[u] = sy / sw;
                } else {
                    cand_x[u] = w_f * 0.5;
                    cand_y[u] = h_f * 0.5;
                }
            }
        }

        if score < best_score {
            best_score = score;
            best_x.copy_from_slice(&cand_x);
            best_y.copy_from_slice(&cand_y);
        }
    }

    (best_score, best_x, best_y)
}

/// Legalize continuous `(x, y)` coordinates onto legal fabric tiles via exact
/// per-TileType (and per-bound-chiplet) LAPJV, with `nearest_free_tile` fallback
/// for multi-context or corner cases.
fn legalize_lap(
    ug: &UnitGraph,
    x: &[f64],
    y: &[f64],
) -> Option<Vec<Option<(usize, usize)>>> {
    let n = ug.units.len();
    let mut occ = Occupancy::new(ug.rows, ug.cols, ug.multi_ctx);
    let mut unit_pos: Vec<Option<(usize, usize)>> = vec![None; n];

    let lap_assign_group = |units_grp: &[usize],
                            tiles: &[(usize, usize)],
                            is_io: bool,
                            occ: &mut Occupancy,
                            unit_pos: &mut [Option<(usize, usize)>]|
     -> bool {
        let m = units_grp.len();
        let t = tiles.len();
        if m == 0 {
            return true;
        }
        if m > t {
            return false;
        }
        let mut cost = vec![0i64; m * t];
        for (i, &u) in units_grp.iter().enumerate() {
            let row = &mut cost[i * t..(i + 1) * t];
            if is_io {
                for (j, &(r, c)) in tiles.iter().enumerate() {
                    let mut s = 0.0;
                    for &(v, w) in &ug.units[u].wl_adj {
                        if ug.units[v].tile_type != TileType::IO {
                            s += w * ((r as f64 - y[v]).abs() + (c as f64 - x[v]).abs());
                        }
                    }
                    if s == 0.0 {
                        s = (r as f64 - y[u]).abs() + (c as f64 - x[u]).abs();
                    }
                    row[j] = (s * 256.0).round() as i64;
                }
            } else {
                // Degree-weighted quadratic displacement ripples displacement locally
                // instead of expelling late units across the chip.
                let wt = 1.0 + ug.units[u].wl_degree.sqrt();
                let yu = y[u];
                let xu = x[u];
                for (j, &(r, c)) in tiles.iter().enumerate() {
                    let dr = r as f64 - yu;
                    let dc = c as f64 - xu;
                    let d2 = dr * dr + dc * dc;
                    row[j] = (wt * d2 * 16.0).round() as i64;
                }
            }
        }
        let Some(assign) = solve_lap(&cost, m, t) else {
            return false;
        };
        for (i, &u) in units_grp.iter().enumerate() {
            let pos = tiles[assign[i]];
            occ.occupy(pos, &ug.units[u].ctxs);
            unit_pos[u] = Some(pos);
        }
        true
    };

    if !ug.multi_ctx {
        // 1) Place pre-bound chiplet units first per (bound_chiplet, TileType).
        let mut bound_groups: BTreeMap<((usize, usize), usize), Vec<usize>> = BTreeMap::new();
        let mut unbound_by_type: Vec<Vec<usize>> = vec![Vec::new(); ug.tile_types_ordered.len()];
        for u in 0..n {
            if let Some(owner) = ug.units[u].owner {
                if let Some(&bound) = ug.bindings.get(&owner) {
                    bound_groups
                        .entry((bound, ug.units[u].type_idx))
                        .or_default()
                        .push(u);
                    continue;
                }
            }
            unbound_by_type[ug.units[u].type_idx].push(u);
        }

        let mut unplaced: Vec<usize> = Vec::new();
        for ((bound, tidx), us) in bound_groups {
            let ty = ug.tile_types_ordered[tidx];
            let free_tiles: Vec<(usize, usize)> = ug
                .tiles_by_region_type
                .get(&(bound, ty))
                .map(|v| {
                    v.iter()
                        .copied()
                        .filter(|&p| occ.is_free(p, &[]))
                        .collect()
                })
                .unwrap_or_default();
            if !lap_assign_group(&us, &free_tiles, ty == TileType::IO, &mut occ, &mut unit_pos) {
                unplaced.extend(us);
            }
        }

        // 2) Place unbound units per TileType on remaining free tiles (IO first).
        let mut type_order: Vec<usize> = (0..ug.tile_types_ordered.len()).collect();
        type_order.sort_by_key(|&tidx| if ug.tile_types_ordered[tidx] == TileType::IO { 0 } else { 1 });
        for tidx in type_order {
            let us = &unbound_by_type[tidx];
            if us.is_empty() {
                continue;
            }
            let ty = ug.tile_types_ordered[tidx];
            let free_tiles: Vec<(usize, usize)> = ug
                .tiles_by_type
                .get(&ty)
                .map(|v| {
                    v.iter()
                        .copied()
                        .filter(|&p| occ.is_free(p, &[]))
                        .collect()
                })
                .unwrap_or_default();
            if !lap_assign_group(us, &free_tiles, ty == TileType::IO, &mut occ, &mut unit_pos) {
                unplaced.extend(us.iter().copied());
            }
        }

        if unplaced.is_empty() {
            return Some(unit_pos);
        }
        // Fallback for any unplaced units.
        for u in unplaced {
            let ty = ug.units[u].tile_type;
            let candidates: &[(usize, usize)] = if let Some(owner) = ug.units[u].owner {
                if let Some(&bound) = ug.bindings.get(&owner) {
                    ug.tiles_by_region_type
                        .get(&(bound, ty))
                        .map(|v| v.as_slice())
                        .unwrap_or(&[])
                } else {
                    ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[])
                }
            } else {
                ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[])
            };
            let pos = nearest_free_tile(candidates, &occ, &ug.units[u].ctxs, y[u], x[u])?;
            occ.occupy(pos, &ug.units[u].ctxs);
            unit_pos[u] = Some(pos);
        }
        return Some(unit_pos);
    }

    // Multi-context fallback: degree-ordered nearest free tile.
    let mut order: Vec<usize> = (0..n).collect();
    order.sort_by(|&a, &b| {
        let a_io = ug.units[a].tile_type == TileType::IO;
        let b_io = ug.units[b].tile_type == TileType::IO;
        b_io.cmp(&a_io)
            .then_with(|| {
                ug.units[b]
                    .wl_degree
                    .partial_cmp(&ug.units[a].wl_degree)
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .then_with(|| a.cmp(&b))
    });
    for u in order {
        let ty = ug.units[u].tile_type;
        let ctxs = &ug.units[u].ctxs;
        let candidates: &[(usize, usize)] = if let Some(owner) = ug.units[u].owner {
            if let Some(&bound) = ug.bindings.get(&owner) {
                ug.tiles_by_region_type
                    .get(&(bound, ty))
                    .map(|v| v.as_slice())
                    .unwrap_or(&[])
            } else {
                ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[])
            }
        } else {
            ug.tiles_by_type.get(&ty).map(|v| v.as_slice()).unwrap_or(&[])
        };
        let pos = nearest_free_tile(candidates, &occ, ctxs, y[u], x[u])?;
        occ.occupy(pos, ctxs);
        unit_pos[u] = Some(pos);
    }
    Some(unit_pos)
}

/// Independent-Set Exact Global WL-Optimal LAP Polish (single-context monolithic).
/// Colors each TileType's induced same-type subgraph into independent sets and
/// solves exact LAP over `{occupied by set} U {empty tiles of type}`, performing
/// global multi-node cyclic permutations with guaranteed monotonic improvement.
fn polish_independent_set_lap(
    ug: &UnitGraph,
    unit_pos: &mut [Option<(usize, usize)>],
    grid_unit: &mut [Option<usize>],
    rounds: usize,
    only_io: bool,
) {
    let n = ug.units.len();
    let mut type_order: Vec<usize> = (0..ug.tile_types_ordered.len()).collect();
    type_order.sort_by_key(|&tidx| if ug.tile_types_ordered[tidx] == TileType::IO { 0 } else { 1 });

    // Precompute deterministic greedy graph coloring of each TileType's induced subgraph.
    let mut ind_sets_by_type: Vec<Vec<Vec<usize>>> = vec![Vec::new(); ug.tile_types_ordered.len()];
    let mut color = vec![usize::MAX; n];
    let mut used_colors: Vec<usize> = Vec::new();
    const MAX_CHUNK: usize = 350;

    for &tidx in &type_order {
        let ty = ug.tile_types_ordered[tidx];
        if only_io && ty != TileType::IO {
            continue;
        }
        let mut us: Vec<usize> = (0..n).filter(|&u| ug.units[u].type_idx == tidx).collect();
        if us.len() <= 1 {
            continue;
        }
        // Sort by descending same-type degree for fewer colors.
        us.sort_by(|&a, &b| {
            ug.units[b]
                .wl_degree
                .partial_cmp(&ug.units[a].wl_degree)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| a.cmp(&b))
        });
        let mut buckets: Vec<Vec<usize>> = Vec::new();
        for &u in &us {
            used_colors.clear();
            for &(v, _) in &ug.units[u].wl_adj {
                if ug.units[v].type_idx == tidx && color[v] != usize::MAX {
                    used_colors.push(color[v]);
                }
            }
            let mut c = 0usize;
            while used_colors.contains(&c) {
                c += 1;
            }
            color[u] = c;
            if c >= buckets.len() {
                buckets.resize(c + 1, Vec::new());
            }
            buckets[c].push(u);
        }
        for &u in &us {
            color[u] = usize::MAX;
        }
        // Chunk any large independent set so each LAP stays fast (<5ms).
        for mut b in buckets {
            b.sort_unstable();
            for chunk in b.chunks(MAX_CHUNK) {
                ind_sets_by_type[tidx].push(chunk.to_vec());
            }
        }
    }

    for round in 0..rounds {
        // Mild long-net tail penalty in early rounds to crush >=17-hop outliers;
        // pure exact Manhattan WL in the final round (and when only_io).
        let tail_pen = if only_io || round + 1 >= rounds {
            0.0
        } else {
            0.04
        };

        for &tidx in &type_order {
            let ty = ug.tile_types_ordered[tidx];
            if only_io && ty != TileType::IO {
                continue;
            }
            let Some(all_tiles) = ug.tiles_by_type.get(&ty) else {
                continue;
            };
            for set in &ind_sets_by_type[tidx] {
                let m = set.len();
                if m == 0 {
                    continue;
                }
                // Candidate tiles = {current tiles of set} U {all unoccupied tiles of ty}.
                let mut cand_tiles: Vec<(usize, usize)> = Vec::with_capacity(m + 64);
                for &u in set {
                    if let Some(p) = unit_pos[u] {
                        cand_tiles.push(p);
                    }
                }
                if cand_tiles.len() != m {
                    continue;
                }
                for &p in all_tiles {
                    if grid_unit[p.0 * ug.cols + p.1].is_none() {
                        cand_tiles.push(p);
                    }
                }
                let t = cand_tiles.len();
                if t < m {
                    continue;
                }

                let mut cost = vec![0i64; m * t];
                let mut old_total: i64 = 0;
                for (i, &u) in set.iter().enumerate() {
                    let row = &mut cost[i * t..(i + 1) * t];
                    for (j, &tp) in cand_tiles.iter().enumerate() {
                        let mut c = 0.0;
                        for &(v, w) in &ug.units[u].wl_adj {
                            if let Some(vp) = unit_pos[v] {
                                let d = l1_pos(tp, vp) as f64;
                                let extra = if tail_pen > 0.0 && d > 12.0 {
                                    tail_pen * (d - 12.0) * (d - 12.0)
                                } else {
                                    0.0
                                };
                                c += w * (d + extra);
                            }
                        }
                        row[j] = (c * 256.0).round() as i64;
                    }
                    // Diagonal entry (i, i) is u's current position.
                    old_total += row[i];
                }

                let Some(assign) = solve_lap(&cost, m, t) else {
                    continue;
                };
                let new_total: i64 = (0..m).map(|i| cost[i * t + assign[i]]).sum();
                if new_total >= old_total {
                    continue;
                }

                // Commit atomic permutation.
                for &u in set {
                    if let Some(old_p) = unit_pos[u] {
                        grid_unit[old_p.0 * ug.cols + old_p.1] = None;
                    }
                }
                for (i, &u) in set.iter().enumerate() {
                    let np = cand_tiles[assign[i]];
                    unit_pos[u] = Some(np);
                    grid_unit[np.0 * ug.cols + np.1] = Some(u);
                }
            }
        }
    }
}

/// Median-guided local WL polish with 2-hop eviction chains (single-context monolithic).
fn polish_median_local(
    problem: &PlacementProblem,
    ug: &UnitGraph,
    unit_pos: &mut [Option<(usize, usize)>],
    grid_unit: &mut [Option<usize>],
) {
    let n = ug.units.len();
    let unit_wl_at = |u: usize, pos_u: (usize, usize), upos: &[Option<(usize, usize)>], skip: usize| -> f64 {
        let mut s = 0.0;
        for &(v, w) in &ug.units[u].wl_adj {
            if v == skip {
                continue;
            }
            if let Some(vp) = upos[v] {
                s += w * (l1_pos(pos_u, vp) as f64);
            }
        }
        s
    };

    let edge_w = |u: usize, v: usize| -> f64 {
        ug.units[u]
            .wl_adj
            .binary_search_by_key(&v, |&(nb, _)| nb)
            .map(|idx| ug.units[u].wl_adj[idx].1)
            .unwrap_or(0.0)
    };

    let triple_wl = |upos: &[Option<(usize, usize)>], a: usize, b: usize, c: usize| -> f64 {
        let nodes = [a, b, c];
        let mut s = 0.0;
        for &u in &nodes {
            let Some(pu) = upos[u] else { continue };
            for &(v, w) in &ug.units[u].wl_adj {
                let v_in = v == a || v == b || v == c;
                if v_in && v <= u {
                    continue;
                }
                if let Some(pv) = upos[v] {
                    s += w * (l1_pos(pu, pv) as f64);
                }
            }
        }
        s
    };

    let mut r_buf: Vec<(usize, f64)> = Vec::with_capacity(16);
    let mut c_buf: Vec<(usize, f64)> = Vec::with_capacity(16);

    for pass in 0..15 {
        let mut improved = false;
        let win = if pass < 5 { 5usize } else { 3usize };

        for u in 0..n {
            let Some(pu) = unit_pos[u] else { continue };
            let ty = ug.units[u].tile_type;
            r_buf.clear();
            c_buf.clear();
            for &(v, w) in &ug.units[u].wl_adj {
                if let Some((vr, vc)) = unit_pos[v] {
                    r_buf.push((vr, w));
                    c_buf.push((vc, w));
                }
            }
            if r_buf.is_empty() {
                continue;
            }
            let mr = weighted_median(&mut r_buf);
            let mc = weighted_median(&mut c_buf);

            let r_lo = mr.saturating_sub(win);
            let r_hi = (mr + win).min(ug.rows - 1);
            let c_lo = mc.saturating_sub(win);
            let c_hi = (mc + win).min(ug.cols - 1);

            let mut best_gain = 1e-6;
            let mut best_cand: Option<((usize, usize), Option<usize>)> = None;

            for rr in r_lo..=r_hi {
                for cc in c_lo..=c_hi {
                    if (rr, cc) == pu || problem.fabric.tile_type_at(rr, cc) != ty {
                        continue;
                    }
                    if let Some(v) = grid_unit[rr * ug.cols + cc] {
                        let old_c = unit_wl_at(u, pu, unit_pos, v) + unit_wl_at(v, (rr, cc), unit_pos, u);
                        let new_c = unit_wl_at(u, (rr, cc), unit_pos, v) + unit_wl_at(v, pu, unit_pos, u);
                        let gain = old_c - new_c;
                        if gain > best_gain {
                            best_gain = gain;
                            best_cand = Some(((rr, cc), Some(v)));
                        }
                    } else {
                        let old_c = unit_wl_at(u, pu, unit_pos, usize::MAX);
                        let new_c = unit_wl_at(u, (rr, cc), unit_pos, usize::MAX);
                        let gain = old_c - new_c;
                        if gain > best_gain {
                            best_gain = gain;
                            best_cand = Some(((rr, cc), None));
                        }
                    }
                }
            }

            if let Some((np, opt_v)) = best_cand {
                if let Some(v) = opt_v {
                    unit_pos[u] = Some(np);
                    unit_pos[v] = Some(pu);
                    grid_unit[np.0 * ug.cols + np.1] = Some(u);
                    grid_unit[pu.0 * ug.cols + pu.1] = Some(v);
                } else {
                    unit_pos[u] = Some(np);
                    grid_unit[np.0 * ug.cols + np.1] = Some(u);
                    grid_unit[pu.0 * ug.cols + pu.1] = None;
                }
                improved = true;
                continue;
            }

            // 2-hop eviction chain when u is still far from its median (>= 4 hops).
            if l1_pos(pu, (mr, mc)) >= 4 {
                let mut best_v_cand: Option<((usize, usize), usize, f64)> = None;
                let er_lo = mr.saturating_sub(2);
                let er_hi = (mr + 2).min(ug.rows - 1);
                let ec_lo = mc.saturating_sub(2);
                let ec_hi = (mc + 2).min(ug.cols - 1);
                let u_old = unit_wl_at(u, pu, unit_pos, usize::MAX);
                for rr in er_lo..=er_hi {
                    for cc in ec_lo..=ec_hi {
                        if (rr, cc) == pu || problem.fabric.tile_type_at(rr, cc) != ty {
                            continue;
                        }
                        if let Some(v) = grid_unit[rr * ug.cols + cc] {
                            let u_gain = u_old - unit_wl_at(u, (rr, cc), unit_pos, usize::MAX);
                            if best_v_cand.map_or(true, |(_, _, bg)| u_gain > bg) {
                                best_v_cand = Some(((rr, cc), v, u_gain));
                            }
                        }
                    }
                }
                if let Some((p1, v, _)) = best_v_cand {
                    r_buf.clear();
                    c_buf.clear();
                    for &(nb, w) in &ug.units[v].wl_adj {
                        let p_nb = if nb == u { Some(p1) } else { unit_pos[nb] };
                        if let Some((vr, vc)) = p_nb {
                            r_buf.push((vr, w));
                            c_buf.push((vc, w));
                        }
                    }
                    if !r_buf.is_empty() {
                        let vmr = weighted_median(&mut r_buf);
                        let vmc = weighted_median(&mut c_buf);
                        let vr_lo = vmr.saturating_sub(3);
                        let vr_hi = (vmr + 3).min(ug.rows - 1);
                        let vc_lo = vmc.saturating_sub(3);
                        let vc_hi = (vmc + 3).min(ug.cols - 1);

                        let mut best_chain_gain = 1e-6;
                        let mut best_chain: Option<((usize, usize), Option<usize>)> = None;
                        let w_uv = edge_w(u, v);

                        for rr in vr_lo..=vr_hi {
                            for cc in vc_lo..=vc_hi {
                                let p2 = (rr, cc);
                                if p2 == pu || p2 == p1 || problem.fabric.tile_type_at(rr, cc) != ty {
                                    continue;
                                }
                                if let Some(w) = grid_unit[rr * ug.cols + cc] {
                                    if w == u || w == v {
                                        continue;
                                    }
                                    let old_c = triple_wl(unit_pos, u, v, w);
                                    unit_pos[u] = Some(p1);
                                    unit_pos[v] = Some(p2);
                                    unit_pos[w] = Some(pu);
                                    let new_c = triple_wl(unit_pos, u, v, w);
                                    unit_pos[u] = Some(pu);
                                    unit_pos[v] = Some(p1);
                                    unit_pos[w] = Some(p2);
                                    let gain = old_c - new_c;
                                    if gain > best_chain_gain {
                                        best_chain_gain = gain;
                                        best_chain = Some((p2, Some(w)));
                                    }
                                } else {
                                    let old_c = unit_wl_at(u, pu, unit_pos, v)
                                        + unit_wl_at(v, p1, unit_pos, u)
                                        + w_uv * (l1_pos(pu, p1) as f64);
                                    let new_c = unit_wl_at(u, p1, unit_pos, v)
                                        + unit_wl_at(v, p2, unit_pos, u)
                                        + w_uv * (l1_pos(p1, p2) as f64);
                                    let gain = old_c - new_c;
                                    if gain > best_chain_gain {
                                        best_chain_gain = gain;
                                        best_chain = Some((p2, None));
                                    }
                                }
                            }
                        }

                        if let Some((p2, opt_w)) = best_chain {
                            if let Some(w) = opt_w {
                                unit_pos[u] = Some(p1);
                                unit_pos[v] = Some(p2);
                                unit_pos[w] = Some(pu);
                                grid_unit[p1.0 * ug.cols + p1.1] = Some(u);
                                grid_unit[p2.0 * ug.cols + p2.1] = Some(v);
                                grid_unit[pu.0 * ug.cols + pu.1] = Some(w);
                            } else {
                                unit_pos[u] = Some(p1);
                                unit_pos[v] = Some(p2);
                                grid_unit[p1.0 * ug.cols + p1.1] = Some(u);
                                grid_unit[p2.0 * ug.cols + p2.1] = Some(v);
                                grid_unit[pu.0 * ug.cols + pu.1] = None;
                            }
                            improved = true;
                        }
                    }
                }
            }
        }
        if !improved {
            break;
        }
    }
}

/// Strategy 4: Multi-level conductance coarsening + 3-sided IO-aware multi-start
/// coarse layout with 8-way dihedral orientation matching + per-TileType density
/// diffusion uncoarsening + exact LAPJV legalization + independent-set global
/// WL-optimal LAP polish + median-guided local polish with 2-hop eviction chains.
///
/// Key design choice: `TileType::IO` units are NOT merged with interior compute/PMU
/// units during coarsening, so shared-IO broadcast hubs cannot glue independent
/// compute clusters together.
fn seed_multilevel(problem: &PlacementProblem, ug: &UnitGraph) -> Option<PlacementState> {
    let n = ug.units.len();
    if n == 0 {
        return Some(PlacementState::new());
    }
    let num_types = ug.tile_types_ordered.len().max(1);

    struct CoarseLevel {
        n: usize,
        adj: Vec<Vec<(usize, f64)>>,
        mass: Vec<f64>,
        /// Flattened `n * num_types` per-TileType mass counts.
        type_mass: Vec<f64>,
        is_io: Vec<bool>,
        /// Mapping from this level's nodes to the next coarser level's nodes.
        to_coarse: Vec<usize>,
    }

    // Level 0 = original unit graph.
    let mut levels: Vec<CoarseLevel> = Vec::new();
    let mut cur_adj: Vec<Vec<(usize, f64)>> = ug.units.iter().map(|u| u.adj.clone()).collect();
    let mut cur_mass: Vec<f64> = vec![1.0; n];
    let mut cur_type_mass: Vec<f64> = vec![0.0; n * num_types];
    for (u, unit) in ug.units.iter().enumerate() {
        cur_type_mass[u * num_types + unit.type_idx] = 1.0;
    }
    let mut cur_is_io: Vec<bool> = ug.units.iter().map(|u| u.tile_type == TileType::IO).collect();

    let total_non_io = cur_is_io.iter().filter(|&&b| !b).count().max(1);
    let target_non_io = 36usize;
    let max_mass = ((total_non_io as f64) / 18.0).max(4.0);

    loop {
        let cur_n = cur_adj.len();
        let non_io_cnt = cur_is_io.iter().filter(|&&b| !b).count();
        if non_io_cnt <= target_non_io || levels.len() >= 8 {
            levels.push(CoarseLevel {
                n: cur_n,
                adj: cur_adj,
                mass: cur_mass,
                type_mass: cur_type_mass,
                is_io: cur_is_io,
                to_coarse: Vec::new(),
            });
            break;
        }

        // Order non-IO nodes by ascending mass, then ascending degree (deterministic).
        let mut order: Vec<usize> = (0..cur_n).filter(|&u| !cur_is_io[u]).collect();
        let deg: Vec<f64> = cur_adj
            .iter()
            .map(|e| e.iter().map(|&(_, w)| w).sum::<f64>().max(1e-6))
            .collect();
        order.sort_by(|&a, &b| {
            cur_mass[a]
                .partial_cmp(&cur_mass[b])
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| {
                    deg[a]
                        .partial_cmp(&deg[b])
                        .unwrap_or(std::cmp::Ordering::Equal)
                })
                .then_with(|| a.cmp(&b))
        });

        let mut matched = vec![false; cur_n];
        let mut to_coarse = vec![usize::MAX; cur_n];
        let mut next_mass = Vec::new();
        let mut next_type_mass: Vec<f64> = Vec::new();
        let mut next_is_io = Vec::new();
        let mut merges = 0usize;

        // Conductance-based heavy-edge matching among non-IO nodes only.
        for &u in &order {
            if matched[u] {
                continue;
            }
            let mut best_v = None;
            let mut best_score = -1.0f64;
            for &(v, w) in &cur_adj[u] {
                if matched[v] || cur_is_io[v] || v == u {
                    continue;
                }
                if cur_mass[u] + cur_mass[v] > max_mass {
                    continue;
                }
                // Normalized-cut / conductance affinity with gentle size-balance damping.
                let score = (w / (deg[u] * deg[v]).sqrt())
                    / (1.0 + 0.15 * (cur_mass[u] + cur_mass[v]) / max_mass);
                if score > best_score {
                    best_score = score;
                    best_v = Some(v);
                }
            }
            let cid = next_mass.len();
            matched[u] = true;
            to_coarse[u] = cid;
            if let Some(v) = best_v {
                matched[v] = true;
                to_coarse[v] = cid;
                next_mass.push(cur_mass[u] + cur_mass[v]);
                for t in 0..num_types {
                    next_type_mass
                        .push(cur_type_mass[u * num_types + t] + cur_type_mass[v * num_types + t]);
                }
                next_is_io.push(false);
                merges += 1;
            } else {
                next_mass.push(cur_mass[u]);
                for t in 0..num_types {
                    next_type_mass.push(cur_type_mass[u * num_types + t]);
                }
                next_is_io.push(false);
            }
        }
        // Carry over IO nodes unmerged.
        for u in 0..cur_n {
            if cur_is_io[u] {
                let cid = next_mass.len();
                to_coarse[u] = cid;
                next_mass.push(cur_mass[u]);
                for t in 0..num_types {
                    next_type_mass.push(cur_type_mass[u * num_types + t]);
                }
                next_is_io.push(true);
            }
        }

        if merges * 20 < non_io_cnt.max(1) {
            levels.push(CoarseLevel {
                n: cur_n,
                adj: cur_adj,
                mass: cur_mass,
                type_mass: cur_type_mass,
                is_io: cur_is_io,
                to_coarse: Vec::new(),
            });
            break;
        }

        let next_n = next_mass.len();
        let mut adj_maps: Vec<BTreeMap<usize, f64>> = vec![BTreeMap::new(); next_n];
        for u in 0..cur_n {
            let cu = to_coarse[u];
            for &(v, w) in &cur_adj[u] {
                let cv = to_coarse[v];
                if cu != cv {
                    *adj_maps[cu].entry(cv).or_insert(0.0) += w;
                }
            }
        }
        let next_adj: Vec<Vec<(usize, f64)>> = adj_maps
            .into_iter()
            .map(|m| m.into_iter().collect())
            .collect();

        levels.push(CoarseLevel {
            n: cur_n,
            adj: cur_adj,
            mass: cur_mass,
            type_mass: cur_type_mass,
            is_io: cur_is_io,
            to_coarse,
        });
        cur_adj = next_adj;
        cur_mass = next_mass;
        cur_type_mass = next_type_mass;
        cur_is_io = next_is_io;
    }

    let w_f = (ug.cols.saturating_sub(1)).max(1) as f64;
    let h_f = (ug.rows.saturating_sub(1)).max(1) as f64;
    let cx = w_f * 0.5;
    let cy = h_f * 0.5;
    let io_tiles: Vec<(f64, f64)> = ug
        .tiles_by_type
        .get(&TileType::IO)
        .map(|v| v.iter().map(|&(r, c)| (c as f64, r as f64)).collect())
        .unwrap_or_default();

    // 2) Multi-start coarse layout (1 spectral/Fiedler + 9 diverse FR starts)
    //    with 8-way dihedral orientation matching against actual IO tiles.
    let top = levels.last().unwrap();
    let num_starts = if top.n <= 6 { 2 } else { 10 };
    let mut coarse_candidates: Vec<(f64, Vec<f64>, Vec<f64>)> = Vec::with_capacity(num_starts);

    // Collect non-IO nodes sorted by degree for diverse BFS seed origins.
    let mut top_seeds: Vec<usize> = (0..top.n).filter(|&u| !top.is_io[u]).collect();
    top_seeds.sort_by(|&a, &b| {
        let da: f64 = top.adj[a].iter().map(|&(_, w)| w).sum();
        let db: f64 = top.adj[b].iter().map(|&(_, w)| w).sum();
        db.partial_cmp(&da)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| a.cmp(&b))
    });

    for s_idx in 0..num_starts {
        let (mut x, mut y) = if s_idx == 0 {
            let (mut sx, mut sy) = compute_spectral_2d(&top.adj, &top.is_io, w_f, h_f);
            run_coarse_fr(
                &top.adj,
                &top.mass,
                &top.is_io,
                &io_tiles,
                w_f,
                h_f,
                140,
                &mut sx,
                &mut sy,
            );
            (sx, sy)
        } else {
            let mut sx = vec![cx; top.n];
            let mut sy = vec![cy; top.n];
            if s_idx <= 6 && !top_seeds.is_empty() {
                // BFS ring from distinct seed nodes across the coarsest graph.
                let seed_node = top_seeds[((s_idx - 1) * top_seeds.len()) / 6];
                let mut vis = vec![false; top.n];
                let mut bfs_ord = Vec::with_capacity(top.n);
                let mut starts = vec![seed_node];
                for u in 0..top.n {
                    if u != seed_node {
                        starts.push(u);
                    }
                }
                for s in starts {
                    if vis[s] {
                        continue;
                    }
                    let mut q = VecDeque::new();
                    vis[s] = true;
                    q.push_back(s);
                    while let Some(u) = q.pop_front() {
                        bfs_ord.push(u);
                        for &(v, _) in &top.adj[u] {
                            if !vis[v] {
                                vis[v] = true;
                                q.push_back(v);
                            }
                        }
                    }
                }
                let rx = w_f * 0.35;
                let ry = h_f * 0.35;
                let phase = (s_idx as f64) * 0.73;
                for (idx, &u) in bfs_ord.iter().enumerate() {
                    let ang = phase + 2.0 * std::f64::consts::PI * (idx as f64) / (top.n.max(1) as f64);
                    let scale = if top.is_io[u] { 1.25 } else { 0.85 };
                    sx[u] = (cx + rx * scale * ang.cos()).clamp(0.5, (w_f - 0.5).max(0.5));
                    sy[u] = (cy + ry * scale * ang.sin()).clamp(0.5, (h_f - 0.5).max(0.5));
                }
            } else {
                // Deterministic pseudo-random spread for broad basin exploration.
                let salt = (s_idx as usize).wrapping_mul(0x9e3779b9);
                for u in 0..top.n {
                    let h1 = (u.wrapping_mul(2654435761) ^ salt).wrapping_mul(2246822519);
                    let h2 = (u.wrapping_mul(3266489917) ^ salt.rotate_left(13)).wrapping_mul(668265263);
                    let fx = ((h1 >> 8) % 1000) as f64 / 1000.0;
                    let fy = ((h2 >> 8) % 1000) as f64 / 1000.0;
                    sx[u] = (0.1 + 0.8 * fx) * w_f;
                    sy[u] = (0.1 + 0.8 * fy) * h_f;
                }
            }
            run_coarse_fr(
                &top.adj,
                &top.mass,
                &top.is_io,
                &io_tiles,
                w_f,
                h_f,
                180,
                &mut sx,
                &mut sy,
            );
            (sx, sy)
        };

        let (score, ox, oy) = best_dihedral_orientation(
            &top.adj,
            &top.is_io,
            &io_tiles,
            w_f,
            h_f,
            !ug.is_chiplet,
            &x,
            &y,
        );
        x = ox;
        y = oy;
        coarse_candidates.push((score, x, y));
    }

    coarse_candidates.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal));
    let keep_k = if n > 1500 { 2 } else { 3 }.min(coarse_candidates.len());

    // 3) Carry top-K coarse candidates through per-TileType density diffusion
    //    uncoarsening + exact LAPJV legalization, keeping the lowest exact-WL seed.
    let mut best_wl = f64::INFINITY;
    let mut best_unit_pos: Option<Vec<Option<(usize, usize)>>> = None;

    for cand_idx in 0..keep_k {
        let mut x = coarse_candidates[cand_idx].1.clone();
        let mut y = coarse_candidates[cand_idx].2.clone();

        for lvl_idx in (0..(levels.len() - 1)).rev() {
            let lvl = &levels[lvl_idx];
            let mut nx = vec![cx; lvl.n];
            let mut ny = vec![cy; lvl.n];
            let x_hi = (w_f - 0.5).max(0.5);
            let y_hi = (h_f - 0.5).max(0.5);
            for u in 0..lvl.n {
                let p = lvl.to_coarse[u];
                let jx = ((u.wrapping_mul(2654435761) % 100) as f64 / 100.0 - 0.5) * 0.6;
                let jy = ((u.wrapping_mul(2246822519) % 100) as f64 / 100.0 - 0.5) * 0.6;
                nx[u] = (x[p] + jx).clamp(0.5, x_hi);
                ny[u] = (y[p] + jy).clamp(0.5, y_hi);
            }
            x = nx;
            y = ny;

            let gdim = ((lvl.n as f64).sqrt() * 0.5).clamp(6.0, 14.0) as usize;
            let cells = gdim * gdim;

            // Precompute per-TileType fabric supply on this density grid.
            let mut supply = vec![0.0f64; num_types * cells];
            for (tidx, &ty) in ug.tile_types_ordered.iter().enumerate() {
                if ty == TileType::IO {
                    continue;
                }
                if let Some(tiles) = ug.tiles_by_type.get(&ty) {
                    for &(r, c) in tiles {
                        let gx = ((c as f64 / w_f) * (gdim as f64))
                            .floor()
                            .clamp(0.0, (gdim - 1) as f64) as usize;
                        let gy = ((r as f64 / h_f) * (gdim as f64))
                            .floor()
                            .clamp(0.0, (gdim - 1) as f64) as usize;
                        supply[tidx * cells + gy * gdim + gx] += 1.0;
                    }
                }
            }
            let mut type_avg_ratio = vec![1.0f64; num_types];
            for tidx in 0..num_types {
                let mut tot_dem = 0.0;
                for u in 0..lvl.n {
                    if !lvl.is_io[u] {
                        tot_dem += lvl.type_mass[u * num_types + tidx];
                    }
                }
                let tot_sup: f64 = supply[tidx * cells..(tidx + 1) * cells].iter().sum();
                type_avg_ratio[tidx] = (tot_dem / tot_sup.max(1.0)).max(1e-3);
            }

            let mut demand = vec![0.0f64; num_types * cells];
            let refine_iters = 20usize;
            let mut tx = vec![0.0f64; lvl.n];
            let mut ty_pos = vec![0.0f64; lvl.n];

            for it in 0..refine_iters {
                demand.fill(0.0);
                for u in 0..lvl.n {
                    if lvl.is_io[u] {
                        continue;
                    }
                    let gx = ((x[u] / w_f) * (gdim as f64))
                        .floor()
                        .clamp(0.0, (gdim - 1) as f64) as usize;
                    let gy = ((y[u] / h_f) * (gdim as f64))
                        .floor()
                        .clamp(0.0, (gdim - 1) as f64) as usize;
                    let cell = gy * gdim + gx;
                    for tidx in 0..num_types {
                        let tm = lvl.type_mass[u * num_types + tidx];
                        if tm > 0.0 {
                            demand[tidx * cells + cell] += tm;
                        }
                    }
                }

                let rep_w = 0.48 * (1.0 - 0.5 * (it as f64 / refine_iters as f64));
                let cell_w = w_f / gdim as f64;
                let cell_h = h_f / gdim as f64;

                for u in 0..lvl.n {
                    let mut sx = 0.0;
                    let mut sy = 0.0;
                    let mut sw = 0.0;
                    for &(v, w) in &lvl.adj[u] {
                        sx += w * x[v];
                        sy += w * y[v];
                        sw += w;
                    }
                    let (bx, by) = if sw > 0.0 {
                        (sx / sw, sy / sw)
                    } else {
                        (x[u], y[u])
                    };

                    let mut rx_push = 0.0;
                    let mut ry_push = 0.0;
                    if !lvl.is_io[u] {
                        let gx = ((x[u] / w_f) * (gdim as f64))
                            .floor()
                            .clamp(0.0, (gdim - 1) as f64) as usize;
                        let gy = ((y[u] / h_f) * (gdim as f64))
                            .floor()
                            .clamp(0.0, (gdim - 1) as f64) as usize;
                        let mut grad_x = 0.0;
                        let mut grad_y = 0.0;
                        let mut m_sum = 0.0;
                        for tidx in 0..num_types {
                            let tm = lvl.type_mass[u * num_types + tidx];
                            if tm <= 0.0 {
                                continue;
                            }
                            let base = tidx * cells;
                            let norm = type_avg_ratio[tidx];
                            let fill_at = |cgx: usize, cgy: usize| -> f64 {
                                let idx = base + cgy * gdim + cgx;
                                demand[idx] / supply[idx].max(0.5)
                            };
                            let dl = if gx > 0 { fill_at(gx - 1, gy) } else { norm * 1.5 };
                            let dr = if gx + 1 < gdim { fill_at(gx + 1, gy) } else { norm * 1.5 };
                            let dt = if gy > 0 { fill_at(gx, gy - 1) } else { norm * 1.5 };
                            let db = if gy + 1 < gdim { fill_at(gx, gy + 1) } else { norm * 1.5 };
                            grad_x += tm * ((dr - dl) / norm).clamp(-2.0, 2.0);
                            grad_y += tm * ((db - dt) / norm).clamp(-2.0, 2.0);
                            m_sum += tm;
                        }
                        if m_sum > 0.0 {
                            rx_push = -rep_w * cell_w * (grad_x / m_sum);
                            ry_push = -rep_w * cell_h * (grad_y / m_sum);
                        }
                    }

                    let (mut fx, mut fy) = (bx + rx_push, by + ry_push);
                    if lvl_idx == 0 {
                        if let Some(owner) = ug.units[u].owner {
                            if let Some(&bound) = ug.bindings.get(&owner) {
                                let (br, bc) = ug.region_center(bound);
                                fx = 0.7 * fx + 0.3 * bc;
                                fy = 0.7 * fy + 0.3 * br;
                            }
                        }
                    }
                    tx[u] = (0.5 * x[u] + 0.5 * fx).clamp(0.5, x_hi);
                    ty_pos[u] = (0.5 * y[u] + 0.5 * fy).clamp(0.5, y_hi);
                }
                x.copy_from_slice(&tx);
                y.copy_from_slice(&ty_pos);
            }
        }

        // Stretch interior coordinates gently to [4%, 96%] before LAP legalization.
        let mut min_x = f64::INFINITY;
        let mut max_x = f64::NEG_INFINITY;
        let mut min_y = f64::INFINITY;
        let mut max_y = f64::NEG_INFINITY;
        for u in 0..n {
            if ug.units[u].tile_type != TileType::IO {
                min_x = min_x.min(x[u]);
                max_x = max_x.max(x[u]);
                min_y = min_y.min(y[u]);
                max_y = max_y.max(y[u]);
            }
        }
        if min_x.is_finite() && max_x > min_x + 1e-6 && max_y > min_y + 1e-6 {
            let sx = max_x - min_x;
            let sy = max_y - min_y;
            for u in 0..n {
                if ug.units[u].tile_type != TileType::IO {
                    x[u] = (0.04 + 0.92 * ((x[u] - min_x) / sx)) * w_f;
                    y[u] = (0.04 + 0.92 * ((y[u] - min_y) / sy)) * h_f;
                }
            }
        }
        for u in 0..n {
            if ug.units[u].tile_type == TileType::IO {
                let mut sx = 0.0;
                let mut sy = 0.0;
                let mut sw = 0.0;
                for &(v, w) in &ug.units[u].wl_adj {
                    if ug.units[v].tile_type != TileType::IO {
                        sx += w * x[v];
                        sy += w * y[v];
                        sw += w;
                    }
                }
                if sw > 0.0 {
                    x[u] = sx / sw;
                    y[u] = sy / sw;
                }
            }
        }

        if let Some(upos) = legalize_lap(ug, &x, &y) {
            let wl = compute_exact_wl(ug, &upos);
            if wl < best_wl {
                best_wl = wl;
                best_unit_pos = Some(upos);
            }
        }
    }

    let mut unit_pos = best_unit_pos?;

    // 4) Independent-Set Exact Global WL-Optimal LAP Polish + Median-Guided Local
    //    Polish with 2-Hop Eviction Chains (single-context monolithic).
    if !ug.multi_ctx && !ug.is_chiplet {
        let mut grid_unit: Vec<Option<usize>> = vec![None; ug.rows * ug.cols];
        for (u, p_opt) in unit_pos.iter().enumerate() {
            if let Some((r, c)) = *p_opt {
                grid_unit[r * ug.cols + c] = Some(u);
            }
        }
        let wl_leg = compute_exact_wl(ug, &unit_pos);
        polish_independent_set_lap(ug, &mut unit_pos, &mut grid_unit, 3, false);
        let wl_lap = compute_exact_wl(ug, &unit_pos);
        polish_median_local(problem, ug, &mut unit_pos, &mut grid_unit);
        // Final globally optimal IO LAP pass against polished interior.
        polish_independent_set_lap(ug, &mut unit_pos, &mut grid_unit, 1, true);
        let wl_final = compute_exact_wl(ug, &unit_pos);
        println!(
            "[seeding/ml] starts={} top_k={} wl_leg={:.0} wl_lap={:.0} wl_final={:.0}",
            num_starts, keep_k, wl_leg, wl_lap, wl_final
        );
    }

    let mut state = PlacementState::new();
    for (u, p_opt) in unit_pos.into_iter().enumerate() {
        let (r, c) = p_opt?;
        for &gid in &ug.units[u].members {
            state.place(gid, r, c);
        }
    }
    Some(state)
}

/// Entry point called by both monolithic `initial_placement` and chiplet `initial`.
/// Returns `None` for `SeedMode::Legacy` (or if a corner-case legality fallback is needed).
pub(super) fn try_seeded_initial(problem: &PlacementProblem) -> Option<PlacementState> {
    let raw_mode = SeedMode::from_env();
    let is_chiplet = problem.fabric.chiplets.is_some();
    let mode = raw_mode.resolve(is_chiplet);
    if mode == SeedMode::Legacy
        || problem.groups.is_empty()
        || problem.fabric.rows() == 0
        || problem.fabric.cols() == 0
    {
        return None;
    }
    let t0 = std::time::Instant::now();
    let ug = UnitGraph::build(problem);
    let state = match mode {
        SeedMode::Auto | SeedMode::Legacy => unreachable!(),
        SeedMode::Barycenter => seed_barycenter(problem, &ug, None),
        SeedMode::MinCut => seed_mincut(problem, &ug),
        SeedMode::Quadratic => seed_quadratic(problem, &ug),
        SeedMode::Multilevel => seed_multilevel(problem, &ug),
    };
    let ms = t0.elapsed().as_secs_f64() * 1e3;
    if state.is_some() {
        println!(
            "[seeding] mode={} groups={} units={} elapsed={:.2}ms temp_scale={:.3}",
            mode.as_str(),
            problem.groups.len(),
            ug.units.len(),
            ms,
            sa_temp_scale_for(ug.is_chiplet)
        );
    } else {
        eprintln!(
            "[seeding] mode={} fell back to legacy initial placement ({:.2}ms)",
            mode.as_str(),
            ms
        );
    }
    state
}
