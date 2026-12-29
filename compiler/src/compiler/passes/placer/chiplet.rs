#[path = "chiplet_parallel.rs"]
mod parallel_local;
use super::*;
use crate::compiler::graph::nodes::ChipletPlacement;
use rand::seq::SliceRandom;

const DEFAULT_ANNEAL_MODE: &str = "two_stage";

pub(super) fn traffic_cost(problem: &PlacementProblem, state: &PlacementState) -> f64 {
    let Some(topology) = &problem.fabric.chiplets else {
        return 0.0;
    };
    problem
        .connections
        .iter()
        .filter_map(|edge| {
            let a = problem.fabric.chiplet_at(*state.pos.get(&edge.src)?);
            let b = problem.fabric.chiplet_at(*state.pos.get(&edge.dst)?);
            // Charge every physical chiplet boundary crossed by dimension-order routing.
            Some(
                (a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as f64
                    * edge.traffic_volume as f64
                    * topology.traffic_cost,
            )
        })
        .sum()
}

/// Used for partial initialization and every proposal; complete validation additionally
/// requires all groups to be present. Chiplet ownership is independent of contexts.
pub(super) fn legal(problem: &PlacementProblem, state: &PlacementState, complete: bool) -> bool {
    let mut owners = problem
        .fabric
        .chiplets
        .as_ref()
        .map(|t| t.bindings.clone())
        .unwrap_or_default();
    let mut domain_chip = HashMap::new();
    for (&owner, &chip) in &owners {
        if domain_chip
            .insert((owner.domain, chip), owner.shard)
            .is_some_and(|s| s != owner.shard)
        {
            return false;
        }
    }
    for group in &problem.groups {
        let Some(&pos) = state.pos.get(&group.id) else {
            if complete {
                return false;
            } else {
                continue;
            }
        };
        if pos.0 >= problem.fabric.rows()
            || pos.1 >= problem.fabric.cols()
            || problem.fabric.tile_type_at(pos.0, pos.1) != group.tile_type
        {
            return false;
        }
        if let Some(owner) = group.chiplet_placement {
            let chip = problem.fabric.chiplet_at(pos);
            if owners.insert(owner, chip).is_some_and(|old| old != chip) {
                return false;
            }
            if domain_chip
                .insert((owner.domain, chip), owner.shard)
                .is_some_and(|s| s != owner.shard)
            {
                return false;
            }
        }
        let at_pos = state.groups_at(pos.0, pos.1);
        if problem.group_context.is_empty() {
            if at_pos.iter().any(|&g| g != group.id) {
                return false;
            }
        } else {
            let ctx = problem.group_context.get(&group.id).copied().unwrap_or(0);
            let blocked_g = problem.blocked_contexts.get(&group.id);
            if at_pos.iter().any(|&other| {
                if other == group.id {
                    return false;
                }
                let other_ctx = problem.group_context.get(&other).copied().unwrap_or(0);
                if other_ctx == ctx || blocked_g.is_some_and(|b| b.contains(&other_ctx)) {
                    return true;
                }
                problem.blocked_contexts.get(&other).is_some_and(|ob| {
                    ob.contains(&ctx) || blocked_g.is_some_and(|b| !b.is_disjoint(ob))
                })
            }) {
                return false;
            }
        }
    }
    for set in &problem.co_location_sets {
        let mut positions = set.iter().filter_map(|g| state.pos.get(g));
        if let Some(first) = positions.next() {
            if positions.any(|pos| pos != first) {
                return false;
            }
        }
    }
    true
}

// Try a linear sequence of legal placements before the exhaustive MRV search.
// The latter rescans every remaining group and every chiplet at every depth,
// which is prohibitive for full layers. Failure here still uses that search;
// neither ownership nor context/co-location constraints are relaxed.
fn greedy_initial(
    problem: &PlacementProblem,
    units: &[Vec<usize>],
    rng: &mut dyn rand::RngCore,
) -> Option<PlacementState> {
    let info: HashMap<_, _> = problem.groups.iter().map(|g| (g.id, g)).collect();
    // Earlier phases remove their still-live sites from phase_fabric. Binding
    // an owner's first CU to a chiplet is unsafe if that chiplet lacks enough
    // IO/PMU sites for the REST of the engine. Screen the whole owner's lower
    // bound before committing its first group, and place constrained owners first.
    let mut capacity = HashMap::new();
    for r in 0..problem.fabric.rows() { for c in 0..problem.fabric.cols() {
        *capacity.entry((problem.fabric.chiplet_at((r,c)),problem.fabric.tile_type_at(r,c)))
            .or_insert(0usize)+=1;
    }}
    let mut demand: HashMap<ChipletPlacement,HashMap<(usize,TileType),usize>>=HashMap::new();
    for group in &problem.groups {
        if let Some(owner)=group.chiplet_placement {
            let ctx=problem.group_context.get(&group.id).copied().unwrap_or(0);
            *demand.entry(owner).or_default().entry((ctx,group.tile_type)).or_default()+=1;
        }
    }
    let chips: HashSet<_>=capacity.keys().map(|(chip,_)|*chip).collect();
    let feasible: HashMap<_,HashSet<_>>=demand.iter().map(|(&owner,need)| {
        let allowed=chips.iter().copied().filter(|chip| need.iter().all(|((_,ty),n)|
            *n<=capacity.get(&(*chip,*ty)).copied().unwrap_or(0))).collect();
        (owner,allowed)
    }).collect();
    let mut ordered = units.to_vec();
    ordered.sort_by_key(|unit| {
        let owner = unit.iter().filter_map(|id| info[id].chiplet_placement)
            .map(|o| (o.domain, o.shard)).min();
        let options=unit.iter().filter_map(|id|info[id].chiplet_placement)
            .map(|o|feasible[&o].len()).min().unwrap_or(usize::MAX);
        (owner.is_none(), options, owner, std::cmp::Reverse(unit.len()))
    });
    let mut bindings = problem.fabric.chiplets.as_ref()
        .map(|t| t.bindings.clone()).unwrap_or_default();
    let mut domain_chip: HashMap<(u32, (usize, usize)), u32> = HashMap::new();
    for (&owner, &chip) in &bindings {
        if domain_chip.insert((owner.domain, chip), owner.shard).is_some_and(|s| s != owner.shard) {
            return None;
        }
    }
    let mut tiles_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
    let fabric_cols = problem.fabric.cols();
    let mut occupied_grid = vec![false; problem.fabric.rows() * fabric_cols];
    let mut candidates_buf: Vec<(usize, usize)> = Vec::new();
    let mut state = PlacementState::new();
    let contexts_conflict = |a: usize, b: usize| -> bool {
        if problem.group_context.is_empty() {
            return true;
        }
        let ctx_a = problem.group_context.get(&a).copied().unwrap_or(0);
        let ctx_b = problem.group_context.get(&b).copied().unwrap_or(0);
        if ctx_a == ctx_b {
            return true;
        }
        let blocked_a = problem.blocked_contexts.get(&a);
        let blocked_b = problem.blocked_contexts.get(&b);
        blocked_a.is_some_and(|ba| ba.contains(&ctx_b))
            || blocked_b.is_some_and(|bb| bb.contains(&ctx_a))
            || blocked_a.is_some_and(|ba| blocked_b.is_some_and(|bb| !ba.is_disjoint(bb)))
    };
    for unit in ordered {
        let tile_ty = info[&unit[0]].tile_type;
        if unit.iter().any(|id| info[id].tile_type != tile_ty) {
            return None;
        }
        let owners: Vec<_> = unit.iter().filter_map(|id| info[id].chiplet_placement).collect();
        if owners.iter().enumerate().any(|(i, a)| {
            owners[i + 1..].iter().any(|b| a.domain == b.domain && a.shard != b.shard)
        }) {
            return None;
        }
        if unit.len() > 1 && unit.iter().enumerate().any(|(i, &a)| {
            unit[i + 1..].iter().any(|&b| contexts_conflict(a, b))
        }) {
            return None;
        }
        let base = tiles_by_type
            .entry(tile_ty)
            .or_insert_with(|| problem.fabric.tiles_of_type(tile_ty));
        candidates_buf.clear();
        candidates_buf.extend_from_slice(base);
        candidates_buf.shuffle(rng);
        // Prefer empty sites, then permit legal context reuse when necessary
        // (exact same visit order as stable `sort_by_key(|&(r,c)| !is_empty)`).
        let mut placed = false;
        let max_pass = if problem.group_context.is_empty() { 1 } else { 2 };
        'passes: for pass in 0..max_pass {
            let want_occ = pass == 1;
            for &(r, c) in &candidates_buf {
                if occupied_grid[r * fabric_cols + c] != want_occ {
                    continue;
                }
                let chip = problem.fabric.chiplet_at((r, c));
                if owners.iter().any(|owner| {
                    !feasible[owner].contains(&chip)
                        || bindings.get(owner).is_some_and(|bound| *bound != chip)
                        || domain_chip.get(&(owner.domain, chip)).is_some_and(|&s| s != owner.shard)
                }) {
                    continue;
                }
                if want_occ {
                    let existing = state.groups_at(r, c);
                    if unit.iter().any(|&id| existing.iter().any(|&ex| contexts_conflict(id, ex))) {
                        continue;
                    }
                }
                for &id in &unit {
                    state.place(id, r, c);
                }
                occupied_grid[r * fabric_cols + c] = true;
                for owner in &owners {
                    bindings.insert(*owner, chip);
                    domain_chip.insert((owner.domain, chip), owner.shard);
                }
                placed = true;
                break 'passes;
            }
        }
        if !placed { return None; }
    }
    legal(problem,&state,true).then_some(state)
}

/// Geometry is explicit metadata, never inferred from operation IDs or contexts.
/// Rows/columns are a soft seed; ownership and pinned locations remain hard constraints.
#[derive(Clone, Copy, Debug)]
struct RegularGrid {
    domain: u32,
    rows: usize,
    cols: usize,
}
impl RegularGrid {
    // Transpose, then independently mirror the two physical axes (all eight symmetries).
    fn shape(self, orientation: usize) -> (usize, usize) {
        if orientation & 4 != 0 { (self.cols, self.rows) } else { (self.rows, self.cols) }
    }
    fn coordinate(self, shard: u32, orientation: usize) -> (usize, usize) {
        let (mut r, mut c) = (shard as usize / self.cols, shard as usize % self.cols);
        if orientation & 4 != 0 { std::mem::swap(&mut r, &mut c); }
        let (rows, cols) = self.shape(orientation);
        if orientation & 1 != 0 { r = rows - 1 - r; }
        if orientation & 2 != 0 { c = cols - 1 - c; }
        (r, c)
    }
    fn owners(self, p: &PlacementProblem) -> Vec<ChipletPlacement> {
        let mut owners: Vec<_> = p.groups.iter().filter_map(|g| g.chiplet_placement)
            .chain(p.fabric.chiplets.iter().flat_map(|t| t.bindings.keys().copied()))
            .filter(|o| o.domain == self.domain).collect();
        owners.sort_by_key(|o| o.shard);
        owners.dedup();
        owners
    }
    fn fits(self, p: &PlacementProblem, orientation: usize, origin: (usize, usize)) -> bool {
        let Some(t) = &p.fabric.chiplets else { return false; };
        let shape = self.shape(orientation);
        origin.0 + shape.0 <= t.grid_y && origin.1 + shape.1 <= t.grid_x
    }
}

fn regular_grids(p: &PlacementProblem) -> Vec<RegularGrid> {
    let mut shapes = std::collections::BTreeMap::new();
    for owner in p.groups.iter().filter_map(|g| g.chiplet_placement)
        .chain(p.fabric.chiplets.iter().flat_map(|t| t.bindings.keys().copied())) {
        assert_eq!(owner.grid_rows == 0, owner.grid_cols == 0, "partial chiplet grid shape");
        if owner.grid_rows != 0 {
            let shape = (owner.grid_rows as usize, owner.grid_cols as usize);
            assert!(shapes.insert(owner.domain, shape).is_none_or(|old| old == shape),
                "conflicting chiplet grid shapes in domain {}", owner.domain);
        }
    }
    let grids: Vec<_> = shapes.into_iter().map(|(domain, (rows, cols))|
        RegularGrid { domain, rows, cols }).collect();
    for grid in &grids {
        assert!(grid.owners(p).iter().all(|o| (o.shard as u64) < grid.rows as u64 * grid.cols as u64),
            "chiplet grid does not contain every shard in domain {}", grid.domain);
    }
    grids
}

fn grid_initial(p: &PlacementProblem, units: &[Vec<usize>], rng: &mut dyn rand::RngCore)
    -> Option<PlacementState> {
    let grids = regular_grids(p);
    if grids.is_empty() || p.fabric.chiplets.is_none() { return None; }
    let mut seeded = p.clone();
    let mut accepted_state = None;
    let mut seeded_domains = 0;
    for grid in grids {
        let owners = grid.owners(p);
        let t = seeded.fabric.chiplets.as_ref().unwrap();
        let (height, width) = (t.grid_y, t.grid_x);
        let mut attempts = 0;
        let mut footprints = HashSet::new();
        'orientations: for orientation in 0..8 {
            let (rows, cols) = grid.shape(orientation);
            if rows > height || cols > width { continue; }
            for r in 0..=height - rows {
                for c in 0..=width - cols {
                    let placements: Vec<_> = owners.iter().map(|o| {
                        let (rr, cc) = grid.coordinate(o.shard, orientation);
                        (*o, (r + rr, c + cc))
                    }).collect();
                    let bindings = &seeded.fabric.chiplets.as_ref().unwrap().bindings;
                    if placements.iter().any(|(o, pos)| bindings.get(o).is_some_and(|old| old != pos)) {
                        continue;
                    }
                    // Bound retries and avoid degenerate orientations of 1D/singleton grids.
                    if !footprints.insert(placements.iter().map(|(_, pos)| *pos).collect::<Vec<_>>()) {
                        continue;
                    }
                    attempts += 1;
                    if attempts > 64 { break 'orientations; }
                    let prev_bindings = seeded.fabric.chiplets.as_ref().unwrap().bindings.clone();
                    seeded.fabric.chiplets.as_mut().unwrap().bindings.extend(placements);
                    // Validate placement of ALL domains, not just the newly pinned domain.
                    // Keep earlier successful grids if a later grid cannot be accommodated.
                    if let Some(state) = greedy_initial(&seeded, units, rng) {
                        accepted_state = Some(state);
                        seeded_domains += 1;
                        break 'orientations;
                    } else {
                        seeded.fabric.chiplets.as_mut().unwrap().bindings = prev_bindings;
                    }
                }
            }
        }
    }
    if accepted_state.is_some() {
        eprintln!("Chiplet initial placement: {seeded_domains} regular domain grids");
    }
    accepted_state
}

/// Re-form one domain into a transformed grid without splitting an owner or
/// rotating the heterogeneous tile layout inside each chiplet. Different domains
/// remain independent; full legality checks reject resource/pin/co-location conflicts.
fn transform_grid(p: &PlacementProblem, s: &mut PlacementState, grid: RegularGrid,
                  orientation: usize, origin: (usize, usize)) -> bool {
    if !grid.fits(p, orientation, origin) { return false; }
    let t = p.fabric.chiplets.as_ref().unwrap();
    let updates: Vec<_> = p.groups.iter().filter_map(|g| {
        let owner = g.chiplet_placement?;
        if owner.domain != grid.domain { return None; }
        let old = s.pos[&g.id];
        let chip = grid.coordinate(owner.shard, orientation);
        Some((g.id, ((origin.0 + chip.0) * t.local_height + old.0 % t.local_height,
                     (origin.1 + chip.1) * t.local_width + old.1 % t.local_width)))
    }).collect();
    let changed = updates.iter().any(|(id, pos)| s.pos[id] != *pos);
    for (id, _) in &updates { s.remove(*id); }
    for (id, pos) in updates { s.place(id, pos.0, pos.1); }
    changed
}

fn initial(problem: &PlacementProblem, rng: &mut dyn rand::RngCore) -> PlacementState {
    let nchips = problem
        .fabric
        .chiplets
        .as_ref()
        .map_or(1, |t| t.grid_x * t.grid_y);
    let mut shards: HashMap<u32, HashSet<u32>> = HashMap::new();
    for owner in problem
        .groups
        .iter()
        .filter_map(|g| g.chiplet_placement)
        .chain(
            problem
                .fabric
                .chiplets
                .iter()
                .flat_map(|t| t.bindings.keys().copied()),
        )
    {
        shards.entry(owner.domain).or_default().insert(owner.shard);
    }
    for (domain, siblings) in shards {
        assert!(siblings.len() <= nchips, "chiplet placement infeasible: domain {domain} has {} shards but only {nchips} chiplets", siblings.len());
    }
    // Catch the common hardware resource bottleneck before searching tile permutations.
    let mut demand: HashMap<(Option<ChipletPlacement>, usize, TileType), usize> = HashMap::new();
    for g in &problem.groups {
        *demand
            .entry((
                g.chiplet_placement,
                problem.group_context.get(&g.id).copied().unwrap_or(0),
                g.tile_type,
            ))
            .or_default() += 1;
    }
    let mut per_chip_cap: HashMap<(TileType, (usize, usize)), usize> = HashMap::new();
    let mut total_cap: HashMap<TileType, usize> = HashMap::new();
    let mut max_chip_cap: HashMap<TileType, usize> = HashMap::new();
    for r in 0..problem.fabric.rows() {
        for c in 0..problem.fabric.cols() {
            let ty = problem.fabric.tile_type_at(r, c);
            let chip = problem.fabric.chiplet_at((r, c));
            *total_cap.entry(ty).or_insert(0) += 1;
            let cnt = per_chip_cap.entry((ty, chip)).or_insert(0);
            *cnt += 1;
            let m = max_chip_cap.entry(ty).or_insert(0);
            if *cnt > *m {
                *m = *cnt;
            }
        }
    }
    for ((owner, ctx, ty), need) in demand {
        let capacity = if let Some(owner) = owner {
            // Earlier phases may pin this owner to a chiplet whose live
            // buffers occupy sites. A free site on another chiplet cannot
            // satisfy that bound owner's demand; reject before MRV search.
            if let Some(bound) = problem.fabric.chiplets.as_ref().and_then(|t| t.bindings.get(&owner)) {
                per_chip_cap.get(&(ty, *bound)).copied().unwrap_or(0)
            } else {
                max_chip_cap.get(&ty).copied().unwrap_or(0)
            }
        } else {
            total_cap.get(&ty).copied().unwrap_or(0)
        };
        assert!(need <= capacity, "chiplet placement infeasible: owner {owner:?} context {ctx} needs {need} {ty:?} tiles, maximum available {capacity}");
    }

    let mut units = problem.co_location_sets.clone();
    let colocated: HashSet<_> = units.iter().flatten().copied().collect();
    for group in &problem.groups {
        if !colocated.contains(&group.id) {
            units.push(vec![group.id]);
        }
    }
    if let Some(state) = super::seeding::try_seeded_initial(problem) {
        if legal(problem, &state, true) {
            return state;
        }
        eprintln!("[seeding] chiplet legality check failed; falling back to legacy");
    }
    if let Some(state) = grid_initial(problem, &units, rng) {
        return state;
    }
    if let Some(state) = greedy_initial(problem, &units, rng) {
        eprintln!("Chiplet initial placement: legal greedy assignment of {} groups", problem.groups.len());
        return state;
    }
    let group_types: HashMap<_, _> = problem.groups.iter().map(|g| (g.id, g.tile_type)).collect();
    let mut budget = 1_000_000usize;
    fn search(
        problem: &PlacementProblem,
        units: &[Vec<usize>],
        types: &HashMap<usize, TileType>,
        state: &mut PlacementState,
        budget: &mut usize,
        rng: &mut dyn rand::RngCore,
    ) -> bool {
        if units.is_empty() {
            return legal(problem, state, true);
        }
        if *budget == 0 {
            return false;
        }
        *budget -= 1;
        let mut best: Option<(usize, Vec<(usize, usize)>)> = None;
        for (i, unit) in units.iter().enumerate() {
            let mut candidates = vec![];
            let mut seen = HashSet::new();
            for pos in problem.fabric.tiles_of_type(types[&unit[0]]) {
                // Within one chiplet, equal-type tiles with identical occupants are
                // interchangeable for feasibility (wire cost is optimized later).
                let mut occupancy = state.groups_at(pos.0, pos.1).to_vec();
                occupancy.sort_unstable();
                if !seen.insert((problem.fabric.chiplet_at(pos), occupancy)) {
                    continue;
                }
                for &g in unit {
                    state.place(g, pos.0, pos.1);
                }
                let ok = legal(problem, state, false);
                for &g in unit {
                    state.remove(g);
                }
                if ok {
                    candidates.push(pos);
                }
            }
            if candidates.is_empty() {
                return false;
            }
            if best
                .as_ref()
                .is_none_or(|(_, old)| candidates.len() < old.len())
            {
                best = Some((i, candidates));
            }
        }
        let (i, mut candidates) = best.unwrap();
        candidates.shuffle(rng);
        let remaining: Vec<_> = units
            .iter()
            .enumerate()
            .filter(|(j, _)| *j != i)
            .map(|(_, u)| u.clone())
            .collect();
        for pos in candidates {
            for &g in &units[i] {
                state.place(g, pos.0, pos.1);
            }
            if search(problem, &remaining, types, state, budget, rng) {
                return true;
            }
            for &g in &units[i] {
                state.remove(g);
            }
        }
        false
    }
    let mut state = PlacementState::new();
    let found = search(problem, &units, &group_types, &mut state, &mut budget, rng);
    if !found {
        assert!(budget > 0, "chiplet placement search budget exhausted: feasibility is unresolved after one million states; demand {:?}", problem.groups);
        panic!("chiplet placement infeasible: no assignment satisfies tile capacity, ownership, co-location and context reservations; demand {:?}", problem.groups);
    }
    state
}

/// Swap complete position occupancies, preserving context co-location partners.
pub(super) fn swap_positions(state: &mut PlacementState, a: (usize, usize), b: (usize, usize)) {
    if a == b {
        return;
    }
    let ga = state.groups_at(a.0, a.1);
    let gb = state.groups_at(b.0, b.1);
    match (ga.len(), gb.len()) {
        (0, 0) => return,
        (1, 1) => {
            let g1 = ga[0];
            let g2 = gb[0];
            state.swap(g1, g2);
            return;
        }
        (1, 0) => {
            let g = ga[0];
            state.place(g, b.0, b.1);
            return;
        }
        (0, 1) => {
            let g = gb[0];
            state.place(g, a.0, a.1);
            return;
        }
        _ => {}
    }
    let aa = ga.to_vec();
    let bb = gb.to_vec();
    for &g in aa.iter().chain(&bb) {
        state.remove(g);
    }
    for g in aa {
        state.place(g, b.0, b.1);
    }
    for g in bb {
        state.place(g, a.0, a.1);
    }
}

/// Cache compatible destinations; never spend a local proposal trying to split
/// a chiplet owner. Whole-chiplet permutations move every context together.
struct MoveSpace {
    local: HashMap<(usize, usize, TileType), Vec<(usize, usize)>>,
    sets_by_chip: HashMap<(usize, usize), Vec<Vec<(usize, usize)>>>,
    global_by_type: HashMap<TileType, Vec<(usize, usize)>>,
    unowned: HashSet<usize>,
    movable: Vec<usize>,
    chips: Vec<(usize, usize)>,
    grids: Vec<RegularGrid>,
    grid_orientations: Vec<Vec<usize>>,
}

/// Matches `rand::seq::SliceRandom::choose` (`gen_index`) bit-for-bit:
/// draws a 32-bit `u32` range when `n <= u32::MAX as usize`.
#[inline]
fn gen_slice_index(rng: &mut dyn rand::RngCore, n: usize) -> usize {
    if n <= u32::MAX as usize {
        rng.gen_range(0..n as u32) as usize
    } else {
        rng.gen_range(0..n)
    }
}

fn choose_other(
    sites: &[(usize, usize)],
    a: (usize, usize),
    rng: &mut dyn rand::RngCore,
) -> Option<(usize, usize)> {
    let pos_a = sites.iter().position(|&b| b == a);
    let n = if pos_a.is_some() {
        sites.len() - 1
    } else {
        sites.len()
    };
    if n == 0 {
        return None;
    }
    let mut idx = gen_slice_index(rng, n);
    if let Some(pa) = pos_a {
        if idx >= pa {
            idx += 1;
        }
    }
    Some(sites[idx])
}

fn swap_two_chiplets(
    s: &mut PlacementState,
    t: &crate::compiler::fabric::ChipletTopology,
    c0: (usize, usize),
    c1: (usize, usize),
) {
    if c0 == c1 {
        return;
    }
    let chip_area = t.local_height * t.local_width;
    if s.pos.len() * 2 < chip_area {
        let mut updates: Vec<(usize, (usize, usize))> = Vec::new();
        for (&g, &(r, c)) in &s.pos {
            let ch = (r / t.local_height, c / t.local_width);
            if ch == c0 {
                updates.push((g, (c1.0 * t.local_height + r % t.local_height, c1.1 * t.local_width + c % t.local_width)));
            } else if ch == c1 {
                updates.push((g, (c0.0 * t.local_height + r % t.local_height, c0.1 * t.local_width + c % t.local_width)));
            }
        }
        for &(g, _) in &updates {
            s.remove(g);
        }
        for (g, (nr, nc)) in updates {
            s.place(g, nr, nc);
        }
        return;
    }
    for r in 0..t.local_height {
        for c in 0..t.local_width {
            swap_positions(
                s,
                (c0.0 * t.local_height + r, c0.1 * t.local_width + c),
                (c1.0 * t.local_height + r, c1.1 * t.local_width + c),
            );
        }
    }
}

fn collect_chiplet_groups(
    s: &PlacementState,
    t: &crate::compiler::fabric::ChipletTopology,
    chips: &[(usize, usize)],
    out: &mut Vec<usize>,
) {
    out.clear();
    if s.pos.len() * 2 < chips.len() * t.local_height * t.local_width {
        for (&g, &(r, c)) in &s.pos {
            let ch = (r / t.local_height, c / t.local_width);
            if chips.contains(&ch) {
                out.push(g);
            }
        }
        return;
    }
    for &chip in chips {
        let r0 = chip.0 * t.local_height;
        let c0 = chip.1 * t.local_width;
        for r in r0..r0 + t.local_height {
            for c in c0..c0 + t.local_width {
                out.extend_from_slice(s.groups_at(r, c));
            }
        }
    }
}

enum ProposedMove {
    None,
    LocalSwap((usize, usize), (usize, usize)),
    ChipSwap { chips: [(usize, usize); 3], count: usize },
    Grid,
}

impl MoveSpace {
    fn grid_propose(&self, p: &PlacementProblem, s: &mut PlacementState,
                    rng: &mut dyn rand::RngCore) -> bool {
        if self.grids.is_empty() { return false; }
        let idx = gen_slice_index(rng, self.grids.len());
        let grid = self.grids[idx];
        let Some(t) = &p.fabric.chiplets else { return false; };
        let Some(&orientation) = self.grid_orientations[idx].choose(rng) else { return false; };
        let (rows, cols) = grid.shape(orientation);
        let origin = (rng.gen_range(0..=t.grid_y - rows), rng.gen_range(0..=t.grid_x - cols));
        transform_grid(p, s, grid, orientation, origin)
    }

    fn stage_propose(
        &self,
        p: &PlacementProblem,
        s: &mut PlacementState,
        rng: &mut dyn rand::RngCore,
        coarse: bool,
    ) {
        if coarse {
            if !self.grids.is_empty() && rng.gen_bool(0.25) && self.grid_propose(p, s, rng) {
                return;
            }
            if self.chips.len() < 2 {
                return;
            }
            let mut chips = self.chips.clone();
            chips.shuffle(rng);
            let t = p.fabric.chiplets.as_ref().unwrap();
            swap_two_chiplets(s, t, chips[0], chips[1]);
        } else if let Some(&g) = self.movable.choose(rng) {
            let a = s.pos[&g];
            let ty = p.fabric.tile_type_at(a.0, a.1);
            let sites = if self.unowned.contains(&g) {
                &self.global_by_type[&ty]
            } else {
                let chip = p.fabric.chiplet_at(a);
                &self.local[&(chip.0, chip.1, ty)]
            };
            if let Some(b) = choose_other(sites, a, rng) {
                swap_positions(s, a, b);
            }
        }
    }

    /// Move one endpoint's complete chiplet toward a communicating chiplet.
    /// Only connectivity is consulted: shard numbers and traffic volumes have
    /// no geometric meaning. Ordinary random proposals remain in the mix.
    fn guided(
        &self,
        p: &PlacementProblem,
        s: &mut PlacementState,
        rng: &mut dyn rand::RngCore,
    ) -> bool {
        let mut edges = Vec::new();
        let mut targets = Vec::new();
        self.guided_into(p, s, rng, &mut edges, &mut targets)
    }

    fn guided_into(
        &self,
        p: &PlacementProblem,
        s: &mut PlacementState,
        rng: &mut dyn rand::RngCore,
        edges: &mut Vec<usize>,
        targets: &mut Vec<(usize, usize)>,
    ) -> bool {
        let Some(t) = p.fabric.chiplets.as_ref() else {
            return false;
        };
        edges.clear();
        for (i, e) in p.connections.iter().enumerate() {
            if p.fabric.chiplet_at(s.pos[&e.src]) != p.fabric.chiplet_at(s.pos[&e.dst]) {
                edges.push(i);
            }
        }
        let Some(&ei) = edges.choose(rng) else {
            return false;
        };
        let e = &p.connections[ei];
        let (src, dst) = if rng.gen_bool(0.5) {
            (e.src, e.dst)
        } else {
            (e.dst, e.src)
        };
        let a = p.fabric.chiplet_at(s.pos[&src]);
        let b = p.fabric.chiplet_at(s.pos[&dst]);
        let da = a.0.abs_diff(b.0) + a.1.abs_diff(b.1);
        targets.clear();
        for &c in &self.chips {
            if c != b && (c.0.abs_diff(b.0) + c.1.abs_diff(b.1)) < da {
                targets.push(c);
            }
        }
        let Some(&target) = targets.choose(rng) else {
            return false;
        };
        swap_two_chiplets(s, t, a, target);
        true
    }

    /// Bounded local descent makes a macro move and its internal rearrangement
    /// one proposal. Check the full legality rules for every internal swap.
    /// This is heuristic optimization, not a detailed-balance sampler.
    fn polish(&self, p: &PlacementProblem, s: &mut PlacementState, chips: &[(usize, usize)]) {
        let objective = PhysicalObjective::new(p);
        let mut cache = IncrementalCost::new(p, s);
        let mut moved = Vec::new();
        self.polish_with_cache(p, s, chips, &objective, &mut cache, &mut moved);
    }

    fn polish_with_cache(
        &self,
        p: &PlacementProblem,
        s: &mut PlacementState,
        chips: &[(usize, usize)],
        objective: &PhysicalObjective,
        cache: &mut IncrementalCost,
        extra_moved: &mut Vec<usize>,
    ) {
        let mut score = objective.evaluate(cache);
        let mut sets: Vec<&[(usize, usize)]> = Vec::new();
        for &chip in chips {
            if let Some(chip_sets) = self.sets_by_chip.get(&chip) {
                for v in chip_sets {
                    sets.push(v.as_slice());
                }
            }
        }
        sets.sort_by_key(|v| v[0]);
        for _ in 0..2 {
            let mut improved = false;
            for &locs in &sets {
                let len = locs.len();
                if len <= 128 {
                    let mut occ_mask: u128 = 0;
                    for (k, &(r, c)) in locs.iter().enumerate() {
                        if s.groups_at(r, c).iter().any(|&g| cache.has_incident(g)) {
                            occ_mask |= 1u128 << k;
                        }
                    }
                    if occ_mask == 0 {
                        continue;
                    }
                    for i in 0..len {
                        let a = locs[i];
                        let i_occ = ((occ_mask >> i) & 1) != 0;
                        if i_occ {
                            for j in i + 1..len {
                                let b = locs[j];
                                cache.apply_same_chiplet_swap(p, s, a, b);
                                let candidate_score = objective.evaluate(cache);
                                if candidate_score < score {
                                    score = candidate_score;
                                    improved = true;
                                    extra_moved.extend_from_slice(s.groups_at(a.0, a.1));
                                    extra_moved.extend_from_slice(s.groups_at(b.0, b.1));
                                    let j_occ = ((occ_mask >> j) & 1) != 0;
                                    if !j_occ {
                                        occ_mask ^= (1u128 << i) | (1u128 << j);
                                        // i is now empty; break to handle remaining j > cur via bitmask!
                                        let mut rem = if j + 1 < 128 {
                                            occ_mask & !((1u128 << (j + 1)) - 1)
                                        } else {
                                            0
                                        };
                                        while rem != 0 {
                                            let j2 = rem.trailing_zeros() as usize;
                                            rem &= rem - 1;
                                            let b2 = locs[j2];
                                            cache.apply_same_chiplet_swap(p, s, a, b2);
                                            let cs2 = objective.evaluate(cache);
                                            if cs2 < score {
                                                score = cs2;
                                                extra_moved.extend_from_slice(s.groups_at(a.0, a.1));
                                                extra_moved.extend_from_slice(s.groups_at(b2.0, b2.1));
                                                occ_mask ^= (1u128 << i) | (1u128 << j2);
                                                // i is occupied again; finish remaining j2+1..len linearly
                                                for j3 in j2 + 1..len {
                                                    let b3 = locs[j3];
                                                    if ((occ_mask >> i) & 1) == 0 && ((occ_mask >> j3) & 1) == 0 {
                                                        continue;
                                                    }
                                                    cache.apply_same_chiplet_swap(p, s, a, b3);
                                                    let cs3 = objective.evaluate(cache);
                                                    if cs3 < score {
                                                        score = cs3;
                                                        extra_moved.extend_from_slice(s.groups_at(a.0, a.1));
                                                        extra_moved.extend_from_slice(s.groups_at(b3.0, b3.1));
                                                        let b_i = ((occ_mask >> i) & 1) != 0;
                                                        let b_j3 = ((occ_mask >> j3) & 1) != 0;
                                                        if b_i != b_j3 {
                                                            occ_mask ^= (1u128 << i) | (1u128 << j3);
                                                        }
                                                    } else {
                                                        cache.undo_last_same_chiplet_swap(p, s, a, b3);
                                                    }
                                                }
                                                break;
                                            } else {
                                                cache.undo_last_same_chiplet_swap(p, s, a, b2);
                                            }
                                        }
                                        break;
                                    }
                                } else {
                                    cache.undo_last_same_chiplet_swap(p, s, a, b);
                                }
                            }
                        } else {
                            let mut rem = if i + 1 < 128 {
                                occ_mask & !((1u128 << (i + 1)) - 1)
                            } else {
                                0
                            };
                            while rem != 0 {
                                let j = rem.trailing_zeros() as usize;
                                rem &= rem - 1;
                                let b = locs[j];
                                cache.apply_same_chiplet_swap(p, s, a, b);
                                let candidate_score = objective.evaluate(cache);
                                if candidate_score < score {
                                    score = candidate_score;
                                    improved = true;
                                    extra_moved.extend_from_slice(s.groups_at(a.0, a.1));
                                    extra_moved.extend_from_slice(s.groups_at(b.0, b.1));
                                    occ_mask ^= (1u128 << i) | (1u128 << j);
                                    // i is now occupied; finish remaining j+1..len
                                    for j2 in j + 1..len {
                                        let b2 = locs[j2];
                                        if ((occ_mask >> i) & 1) == 0 && ((occ_mask >> j2) & 1) == 0 {
                                            continue;
                                        }
                                        cache.apply_same_chiplet_swap(p, s, a, b2);
                                        let cs2 = objective.evaluate(cache);
                                        if cs2 < score {
                                            score = cs2;
                                            extra_moved.extend_from_slice(s.groups_at(a.0, a.1));
                                            extra_moved.extend_from_slice(s.groups_at(b2.0, b2.1));
                                            let b_i = ((occ_mask >> i) & 1) != 0;
                                            let b_j2 = ((occ_mask >> j2) & 1) != 0;
                                            if b_i != b_j2 {
                                                occ_mask ^= (1u128 << i) | (1u128 << j2);
                                            }
                                        } else {
                                            cache.undo_last_same_chiplet_swap(p, s, a, b2);
                                        }
                                    }
                                    break;
                                } else {
                                    cache.undo_last_same_chiplet_swap(p, s, a, b);
                                }
                            }
                        }
                    }
                } else {
                    for i in 0..len {
                        let a = locs[i];
                        for j in i + 1..len {
                            let b = locs[j];
                            if s.groups_at(a.0, a.1).is_empty() && s.groups_at(b.0, b.1).is_empty() {
                                continue;
                            }
                            cache.apply_same_chiplet_swap(p, s, a, b);
                            let candidate_score = objective.evaluate(cache);
                            if candidate_score < score {
                                score = candidate_score;
                                improved = true;
                                extra_moved.extend_from_slice(s.groups_at(a.0, a.1));
                                extra_moved.extend_from_slice(s.groups_at(b.0, b.1));
                            } else {
                                cache.undo_last_same_chiplet_swap(p, s, a, b);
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

    fn new(p: &PlacementProblem) -> Self {
        let mut local: HashMap<_, Vec<_>> = HashMap::new();
        let mut global_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
        for r in 0..p.fabric.rows() {
            for c in 0..p.fabric.cols() {
                let chip = p.fabric.chiplet_at((r, c));
                let ty = p.fabric.tile_type_at(r, c);
                local.entry((chip.0, chip.1, ty)).or_default().push((r, c));
                global_by_type.entry(ty).or_default().push((r, c));
            }
        }
        let mut multi_local_types: HashSet<TileType> = HashSet::new();
        let mut sets_by_chip: HashMap<(usize, usize), Vec<Vec<(usize, usize)>>> = HashMap::new();
        for (&(cr, cc, ty), v) in &local {
            if v.len() > 1 {
                multi_local_types.insert(ty);
                sets_by_chip.entry((cr, cc)).or_default().push(v.clone());
            }
        }
        let unowned: HashSet<usize> = p
            .groups
            .iter()
            .filter(|g| g.chiplet_placement.is_none())
            .map(|g| g.id)
            .collect();
        let movable = p
            .groups
            .iter()
            .filter(|g| {
                g.chiplet_placement.is_none() || multi_local_types.contains(&g.tile_type)
            })
            .map(|g| g.id)
            .collect();
        let mut chips: Vec<_> = local.keys().map(|k| (k.0, k.1)).collect();
        chips.sort_unstable();
        chips.dedup();
        let grids = regular_grids(p);
        let grid_orientations = grids
            .iter()
            .map(|&grid| (0..8).filter(|&o| grid.fits(p, o, (0, 0))).collect())
            .collect();
        Self {
            local,
            sets_by_chip,
            global_by_type,
            unowned,
            movable,
            chips,
            grids,
            grid_orientations,
        }
    }

    fn propose_classified(
        &self,
        p: &PlacementProblem,
        s: &PlacementState,
        rng: &mut dyn rand::RngCore,
        chips_scratch: &mut Vec<(usize, usize)>,
    ) -> ProposedMove {
        if !self.grids.is_empty() && rng.gen_bool(0.25) {
            return ProposedMove::Grid;
        }
        if self.chips.len() > 1 && (self.movable.is_empty() || rng.gen_range(0..100) < 35) {
            chips_scratch.clear();
            chips_scratch.extend_from_slice(&self.chips);
            chips_scratch.shuffle(rng);
            let count = if chips_scratch.len() > 2 && rng.gen_bool(0.25) {
                3
            } else {
                2
            };
            let mut out = [(0, 0); 3];
            for i in 0..count {
                out[i] = chips_scratch[i];
            }
            ProposedMove::ChipSwap { chips: out, count }
        } else if let Some(&g) = self.movable.choose(rng) {
            let a = s.pos[&g];
            let chip = p.fabric.chiplet_at(a);
            let locs = &self.local[&(chip.0, chip.1, p.fabric.tile_type_at(a.0, a.1))];
            if let Some(b) = choose_other(locs, a, rng) {
                ProposedMove::LocalSwap(a, b)
            } else {
                ProposedMove::None
            }
        } else {
            ProposedMove::None
        }
    }

    fn propose(
        &self,
        p: &PlacementProblem,
        s: &mut PlacementState,
        rng: &mut dyn rand::RngCore,
    ) -> bool {
        if !self.grids.is_empty() && rng.gen_bool(0.25) && self.grid_propose(p, s, rng) {
            return true;
        }
        if self.chips.len() > 1 && (self.movable.is_empty() || rng.gen_range(0..100) < 35) {
            let mut chips = self.chips.clone();
            chips.shuffle(rng);
            let t = p.fabric.chiplets.as_ref().unwrap();
            let count = if chips.len() > 2 && rng.gen_bool(0.25) {
                3
            } else {
                2
            };
            for i in 1..count {
                swap_two_chiplets(s, t, chips[0], chips[i]);
            }
            true
        } else if let Some(&g) = self.movable.choose(rng) {
            let a = s.pos[&g];
            let chip = p.fabric.chiplet_at(a);
            let locs = &self.local[&(chip.0, chip.1, p.fabric.tile_type_at(a.0, a.1))];
            if let Some(b) = choose_other(locs, a, rng) {
                swap_positions(s, a, b);
                true
            } else {
                false
            }
        } else {
            false
        }
    }
}

/// Incremental version of the existing objective, retaining the exact routing
/// and cluster semantics. Rejected candidates are rolled back with transition.
pub(super) struct IncrementalCost {
    pub(super) maps: Vec<CongestionMap>,
    pub(super) wl: Vec<u32>,
    clusters: Vec<Vec<usize>>,
    incident_dense: Vec<Vec<usize>>,
    incident_sparse: HashMap<usize, Vec<usize>>,
    affected_buf: Vec<usize>,
    last_single_group: Option<usize>,
    old_hops_buf: Vec<f64>,
    pub(super) traffic: f64,
}
impl IncrementalCost {
    pub(super) fn new(p: &PlacementProblem, s: &PlacementState) -> Self {
        let clusters = p
            .connections
            .iter()
            .map(|e| {
                p.cluster_membership
                    .get(&e.src)
                    .into_iter()
                    .flatten()
                    .copied()
                    .filter(|c| {
                        p.cluster_membership
                            .get(&e.dst)
                            .is_some_and(|v| v.contains(c))
                    })
                    .collect()
            })
            .collect::<Vec<Vec<usize>>>();
        let max_id = p
            .connections
            .iter()
            .flat_map(|e| [e.src, e.dst])
            .filter(|&id| id < 131_072)
            .max()
            .map_or(0, |m| m + 1);
        let mut incident_dense: Vec<Vec<usize>> = vec![Vec::new(); max_id];
        let mut incident_sparse: HashMap<usize, Vec<usize>> = HashMap::new();
        for (i, e) in p.connections.iter().enumerate() {
            for id in [e.src, e.dst] {
                if id < incident_dense.len() {
                    if incident_dense[id].last() != Some(&i) {
                        incident_dense[id].push(i);
                    }
                } else {
                    let v = incident_sparse.entry(id).or_default();
                    if v.last() != Some(&i) {
                        v.push(i);
                    }
                }
            }
        }
        let mut result = Self {
            maps: vec![CongestionMap::for_fabric(&p.fabric); p.num_clusters().max(1)],
            wl: vec![0; p.num_clusters().max(1)],
            clusters,
            incident_dense,
            incident_sparse,
            affected_buf: Vec::new(),
            last_single_group: None,
            old_hops_buf: Vec::new(),
            traffic: traffic_cost(p, s),
        };
        let all_edges: Vec<usize> = (0..p.connections.len()).collect();
        route_conns_clustered(
            &mut result.maps,
            &mut result.wl,
            &all_edges,
            &result.clusters,
            &p.connections,
            s,
        );
        result
    }

    #[inline]
    fn has_incident(&self, g: usize) -> bool {
        if let Some(edges) = self.incident_dense.get(g) {
            !edges.is_empty()
        } else {
            self.incident_sparse.get(&g).is_some_and(|e| !e.is_empty())
        }
    }

    pub(super) fn reset_state(&mut self, p: &PlacementProblem, s: &PlacementState) {
        let nc = p.num_clusters().max(1);
        self.maps = vec![CongestionMap::for_fabric(&p.fabric); nc];
        self.wl.fill(0);
        self.traffic = traffic_cost(p, s);
        let all_edges: Vec<usize> = (0..p.connections.len()).collect();
        route_conns_clustered(
            &mut self.maps,
            &mut self.wl,
            &all_edges,
            &self.clusters,
            &p.connections,
            s,
        );
    }

    fn push_incident(&mut self, g: usize) {
        if let Some(edges) = self.incident_dense.get(g) {
            self.affected_buf.extend_from_slice(edges);
        } else if let Some(edges) = self.incident_sparse.get(&g) {
            self.affected_buf.extend_from_slice(edges);
        }
    }

    fn collect_affected_from_moved(&mut self, moved: &[usize]) {
        self.affected_buf.clear();
        for &g in moved {
            if let Some(edges) = self.incident_dense.get(g) {
                self.affected_buf.extend_from_slice(edges);
            } else if let Some(edges) = self.incident_sparse.get(&g) {
                self.affected_buf.extend_from_slice(edges);
            }
        }
        self.affected_buf.sort_unstable();
        self.affected_buf.dedup();
    }

    pub(super) fn transition_moved(
        &mut self,
        p: &PlacementProblem,
        old: &PlacementState,
        new: &PlacementState,
        moved: &[usize],
    ) {
        self.collect_affected_from_moved(moved);
        self.apply_affected_transition(p, old, new);
    }

    fn apply_affected_transition(
        &mut self,
        p: &PlacementProblem,
        old: &PlacementState,
        new: &PlacementState,
    ) {
        if self.affected_buf.is_empty() {
            return;
        }
        unroute_conns_clustered(
            &mut self.maps,
            &mut self.wl,
            &self.affected_buf,
            &self.clusters,
            &p.connections,
            old,
        );
        route_conns_clustered(
            &mut self.maps,
            &mut self.wl,
            &self.affected_buf,
            &self.clusters,
            &p.connections,
            new,
        );
        if let Some(t) = &p.fabric.chiplets {
            for &i in &self.affected_buf {
                let e = &p.connections[i];
                let hops = |s: &PlacementState| {
                    let a = p.fabric.chiplet_at(s.pos[&e.src]);
                    let b = p.fabric.chiplet_at(s.pos[&e.dst]);
                    (a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as f64
                };
                self.traffic += (hops(new) - hops(old)) * e.traffic_volume as f64 * t.traffic_cost;
            }
        }
    }

    pub(super) fn apply_same_chiplet_swap(
        &mut self,
        p: &PlacementProblem,
        state: &mut PlacementState,
        a: (usize, usize),
        b: (usize, usize),
    ) {
        let ga = state.groups_at(a.0, a.1);
        let gb = state.groups_at(b.0, b.1);
        let single = match (ga.len(), gb.len()) {
            (1, 0) => Some(ga[0]),
            (0, 1) => Some(gb[0]),
            _ => None,
        };
        if let Some(g) = single {
            self.last_single_group = Some(g);
            let edges = if let Some(v) = self.incident_dense.get(g) {
                v.as_slice()
            } else if let Some(v) = self.incident_sparse.get(&g) {
                v.as_slice()
            } else {
                &[]
            };
            if !edges.is_empty() {
                unroute_conns_clustered(
                    &mut self.maps,
                    &mut self.wl,
                    edges,
                    &self.clusters,
                    &p.connections,
                    state,
                );
            }
            swap_positions(state, a, b);
            if !edges.is_empty() {
                route_conns_clustered(
                    &mut self.maps,
                    &mut self.wl,
                    edges,
                    &self.clusters,
                    &p.connections,
                    state,
                );
            }
            return;
        }
        self.last_single_group = None;
        self.affected_buf.clear();
        for &g in ga.iter().chain(gb.iter()) {
            if let Some(edges) = self.incident_dense.get(g) {
                self.affected_buf.extend_from_slice(edges);
            } else if let Some(edges) = self.incident_sparse.get(&g) {
                self.affected_buf.extend_from_slice(edges);
            }
        }
        self.affected_buf.sort_unstable();
        self.affected_buf.dedup();
        if !self.affected_buf.is_empty() {
            unroute_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
        }
        swap_positions(state, a, b);
        if !self.affected_buf.is_empty() {
            route_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
        }
    }

    pub(super) fn undo_last_same_chiplet_swap(
        &mut self,
        p: &PlacementProblem,
        state: &mut PlacementState,
        a: (usize, usize),
        b: (usize, usize),
    ) {
        if let Some(g) = self.last_single_group {
            let edges = if let Some(v) = self.incident_dense.get(g) {
                v.as_slice()
            } else if let Some(v) = self.incident_sparse.get(&g) {
                v.as_slice()
            } else {
                &[]
            };
            if !edges.is_empty() {
                unroute_conns_clustered(
                    &mut self.maps,
                    &mut self.wl,
                    edges,
                    &self.clusters,
                    &p.connections,
                    state,
                );
            }
            swap_positions(state, a, b);
            if !edges.is_empty() {
                route_conns_clustered(
                    &mut self.maps,
                    &mut self.wl,
                    edges,
                    &self.clusters,
                    &p.connections,
                    state,
                );
            }
            return;
        }
        if !self.affected_buf.is_empty() {
            unroute_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
        }
        swap_positions(state, a, b);
        if !self.affected_buf.is_empty() {
            route_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
        }
    }

    pub(super) fn apply_in_place_move<F: FnOnce(&mut PlacementState)>(
        &mut self,
        p: &PlacementProblem,
        state: &mut PlacementState,
        moved: &[usize],
        mutate: F,
    ) {
        self.collect_affected_from_moved(moved);
        if !self.affected_buf.is_empty() {
            unroute_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
            if p.fabric.chiplets.is_some() {
                self.old_hops_buf.clear();
                self.old_hops_buf.reserve(self.affected_buf.len());
                for &i in &self.affected_buf {
                    let e = &p.connections[i];
                    let a = p.fabric.chiplet_at(state.pos[&e.src]);
                    let b = p.fabric.chiplet_at(state.pos[&e.dst]);
                    self.old_hops_buf.push((a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as f64);
                }
            }
        }
        mutate(state);
        if !self.affected_buf.is_empty() {
            route_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
            if let Some(t) = &p.fabric.chiplets {
                for (k, &i) in self.affected_buf.iter().enumerate() {
                    let e = &p.connections[i];
                    let a = p.fabric.chiplet_at(state.pos[&e.src]);
                    let b = p.fabric.chiplet_at(state.pos[&e.dst]);
                    let new_hops = (a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as f64;
                    self.traffic +=
                        (new_hops - self.old_hops_buf[k]) * e.traffic_volume as f64 * t.traffic_cost;
                }
            }
        }
    }

    pub(super) fn undo_last_in_place_move<F: FnOnce(&mut PlacementState)>(
        &mut self,
        p: &PlacementProblem,
        state: &mut PlacementState,
        unmutate: F,
    ) {
        if !self.affected_buf.is_empty() {
            unroute_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
            if let Some(t) = &p.fabric.chiplets {
                for (k, &i) in self.affected_buf.iter().enumerate() {
                    let e = &p.connections[i];
                    let a = p.fabric.chiplet_at(state.pos[&e.src]);
                    let b = p.fabric.chiplet_at(state.pos[&e.dst]);
                    let cur_hops = (a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as f64;
                    self.traffic +=
                        (self.old_hops_buf[k] - cur_hops) * e.traffic_volume as f64 * t.traffic_cost;
                }
            }
        }
        unmutate(state);
        if !self.affected_buf.is_empty() {
            route_conns_clustered(
                &mut self.maps,
                &mut self.wl,
                &self.affected_buf,
                &self.clusters,
                &p.connections,
                state,
            );
        }
    }

    pub(super) fn transition(
        &mut self,
        p: &PlacementProblem,
        old: &PlacementState,
        new: &PlacementState,
    ) {
        self.affected_buf.clear();
        for (&g, &pos) in &new.pos {
            if old.pos.get(&g) != Some(&pos) {
                self.push_incident(g);
            }
        }
        self.affected_buf.sort_unstable();
        self.affected_buf.dedup();
        self.apply_affected_transition(p, old, new);
    }
    fn cost(&self) -> f64 {
        1000.0
            * self
                .maps
                .iter()
                .map(|m| m.max_congestion())
                .max()
                .unwrap_or(0) as f64
            + 10.0
                * self
                    .maps
                    .iter()
                    .map(|m| m.total_congestion() as u64)
                    .sum::<u64>() as f64
            + 5.0 * self.wl.iter().map(|&w| w as u64).sum::<u64>() as f64
            + self.traffic
    }
}

/// Static tile-volume proxy for the busiest directed chiplet-side egress.
/// Each inter-chiplet transfer also consumes the matching neighbor ingress;
/// with equal budgets their loads are identical. No runtime rates are inferred.
fn peak_side_volume(p: &PlacementProblem, s: &PlacementState) -> f64 {
    let mut sides: HashMap<(usize, usize, usize), f64> = HashMap::new();
    for e in &p.connections {
        let (mut r, mut c) = p.fabric.chiplet_at(s.pos[&e.src]);
        let (rr, cc) = p.fabric.chiplet_at(s.pos[&e.dst]);
        while c != cc {
            let dir = if cc > c { 1 } else { 3 };
            *sides.entry((r, c, dir)).or_default() += e.traffic_volume as f64;
            c = if cc > c { c + 1 } else { c - 1 };
        }
        while r != rr {
            let dir = if rr > r { 2 } else { 0 };
            *sides.entry((r, c, dir)).or_default() += e.traffic_volume as f64;
            r = if rr > r { r + 1 } else { r - 1 };
        }
    }
    sides.values().copied().fold(0.0, f64::max)
}

/// Physical directed-link channel overlap only. Bound both lower-priority
/// terms by all channels traversing the full fabric diameter in every context.
/// Mixed-radix energy follows (peak excess, total excess, wirelength).
/// Keep the integer tuple for exact best-state comparisons even on huge graphs
/// where the floating-point annealing energy can lose low-order precision.
struct PhysicalObjective {
    bound: u64,
}
impl PhysicalObjective {
    fn new(p: &PlacementProblem) -> Self {
        let mut diameter = (p.fabric.rows() - 1 + p.fabric.cols() - 1) as u64;
        if let Some(t)=&p.fabric.chiplets { if t.comm_offset.is_some() { diameter=diameter.max((2*(t.local_height+t.local_width-2)+t.grid_x+t.grid_y) as u64); } }
        let channels = p.connections.iter().map(|e| e.weight as u64).sum::<u64>();
        Self {
            bound: channels * diameter * p.num_clusters().max(1) as u64,
        }
    }

    fn evaluate(&self, cache: &IncrementalCost) -> (u64, u64, u64) {
        (
            cache
                .maps
                .iter()
                .map(|m| m.max_congestion() as u64)
                .max()
                .unwrap_or(0),
            cache.maps.iter().map(|m| m.total_congestion() as u64).sum(),
            cache.wl.iter().map(|&w| w as u64).sum(),
        )
    }

    fn score(&self, (peak, overlap, wirelength): (u64, u64, u64)) -> f64 {
        let radix = self.bound as f64 + 1.0;
        (peak as f64 * radix + overlap as f64) * radix + wirelength as f64
    }
}

fn balanced_adjustment(p: &PlacementProblem, s: &PlacementState, volume_scale: f64) -> f64 {
    let traffic = traffic_cost(p, s);
    let side = peak_side_volume(p, s) / volume_scale;
    // Replace raw-volume distance with normalized distance; penalize a hot
    // shared side quadratically. Uniformly scaling workload volume no longer
    // drowns the wirelength/link-congestion terms.
    -traffic + traffic / volume_scale + 100.0 * side * side
}

/// Three cooling epochs; restart from the incumbent at each reheat. The final
/// epoch reaches t_min rather than reheating at the time-budget boundary.
fn reheat_schedule(fraction: f64, initial: f64, minimum: f64) -> (usize, f64) {
    let progress = fraction.clamp(0.0, 1.0) * 3.0;
    let epoch = (progress.floor() as usize).min(2);
    let local = progress - epoch as f64;
    let hot = (initial * 0.5f64.powi(epoch as i32)).max(minimum);
    (epoch, hot * (minimum / hot).powf(local))
}

/// Incremental flat-array equivalent of `coarse_score`, avoiding per-proposal
/// `HashMap` allocations and full-graph re-routing in `two_stage` Stage 0.
struct CoarseCost {
    grid_y: usize,
    grid_x: usize,
    edges: Vec<(usize, usize, u32)>,
    edge_clusters: Vec<Vec<usize>>,
    incident: HashMap<usize, Vec<usize>>,
    usage: Vec<Vec<u32>>,
    total_cong: Vec<u64>,
    wire: u64,
    affected_buf: Vec<usize>,
}

impl CoarseCost {
    fn new(p: &PlacementProblem, s: &PlacementState) -> Self {
        let (grid_y, grid_x) = p
            .fabric
            .chiplets
            .as_ref()
            .map_or((1, 1), |t| (t.grid_y, t.grid_x));
        let require_owned = p
            .fabric
            .chiplets
            .as_ref()
            .is_none_or(|t| t.comm_offset.is_none());
        let owned: HashSet<usize> = if require_owned {
            p.groups
                .iter()
                .filter(|g| g.chiplet_placement.is_some())
                .map(|g| g.id)
                .collect()
        } else {
            HashSet::new()
        };
        let nc = p.num_clusters();
        let mut edges = Vec::new();
        let mut edge_clusters = Vec::new();
        let mut incident: HashMap<usize, Vec<usize>> = HashMap::new();
        for e in &p.connections {
            if require_owned && (!owned.contains(&e.src) || !owned.contains(&e.dst)) {
                continue;
            }
            let clusters: Vec<usize> = p
                .cluster_membership
                .get(&e.src)
                .into_iter()
                .flatten()
                .copied()
                .filter(|c| {
                    p.cluster_membership
                        .get(&e.dst)
                        .is_some_and(|v| v.contains(c))
                })
                .collect();
            if clusters.is_empty() {
                continue;
            }
            let idx = edges.len();
            edges.push((e.src, e.dst, e.weight));
            edge_clusters.push(clusters);
            incident.entry(e.src).or_default().push(idx);
            if e.dst != e.src {
                incident.entry(e.dst).or_default().push(idx);
            }
        }
        let mut result = Self {
            grid_y,
            grid_x,
            edges,
            edge_clusters,
            incident,
            usage: vec![vec![0u32; grid_y * grid_x * 4]; nc],
            total_cong: vec![0u64; nc],
            wire: 0,
            affected_buf: Vec::new(),
        };
        for i in 0..result.edges.len() {
            result.route_edge(p, s, i, true);
        }
        result
    }

    fn reset_state(&mut self, p: &PlacementProblem, s: &PlacementState) {
        for u in &mut self.usage {
            u.fill(0);
        }
        self.total_cong.fill(0);
        self.wire = 0;
        for i in 0..self.edges.len() {
            self.route_edge(p, s, i, true);
        }
    }

    #[inline]
    fn route_edge(&mut self, p: &PlacementProblem, s: &PlacementState, idx: usize, add: bool) {
        let (src, dst, weight) = self.edges[idx];
        let a = p.fabric.chiplet_at(s.pos[&src]);
        let b = p.fabric.chiplet_at(s.pos[&dst]);
        if a == b {
            return;
        }
        let dist = (a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as u64 * weight as u64;
        let clusters = &self.edge_clusters[idx];
        if add {
            self.wire += dist * clusters.len() as u64;
        } else {
            self.wire -= dist * clusters.len() as u64;
        }
        let gx = self.grid_x;
        for &cl in clusters {
            let usage = &mut self.usage[cl];
            let cong = &mut self.total_cong[cl];
            let (mut r, mut c) = a;
            while c != b.1 {
                let (dir, nc) = if b.1 > c { (0, c + 1) } else { (1, c - 1) };
                let slot = (r * gx + c) * 4 + dir;
                let old = usage[slot];
                let new = if add { old + weight } else { old - weight };
                usage[slot] = new;
                *cong = *cong + new.saturating_sub(1) as u64 - old.saturating_sub(1) as u64;
                c = nc;
            }
            while r != b.0 {
                let (dir, nr) = if b.0 > r { (2, r + 1) } else { (3, r - 1) };
                let slot = (r * gx + c) * 4 + dir;
                let old = usage[slot];
                let new = if add { old + weight } else { old - weight };
                usage[slot] = new;
                *cong = *cong + new.saturating_sub(1) as u64 - old.saturating_sub(1) as u64;
                r = nr;
            }
        }
    }

    fn transition(&mut self, p: &PlacementProblem, old: &PlacementState, new: &PlacementState) {
        self.affected_buf.clear();
        for (&g, &pos) in &new.pos {
            if old.pos.get(&g) != Some(&pos) {
                if let Some(edges) = self.incident.get(&g) {
                    self.affected_buf.extend_from_slice(edges);
                }
            }
        }
        self.affected_buf.sort_unstable();
        self.affected_buf.dedup();
        for k in 0..self.affected_buf.len() {
            let idx = self.affected_buf[k];
            self.route_edge(p, old, idx, false);
        }
        for k in 0..self.affected_buf.len() {
            let idx = self.affected_buf[k];
            self.route_edge(p, new, idx, true);
        }
    }

    fn score(&self) -> (u64, u64, u64) {
        let mut peak = 0u64;
        for u in &self.usage {
            let m = u.iter().copied().max().unwrap_or(0).saturating_sub(1) as u64;
            if m > peak {
                peak = m;
            }
        }
        let overlap: u64 = self.total_cong.iter().sum();
        (peak, overlap, self.wire)
    }
}

/// Abstract chiplet-link overlap, independent of internal tile offsets. This
/// is a coarse placement proxy, not a shared-bandwidth or runtime rate model.
fn coarse_score(p: &PlacementProblem, s: &PlacementState) -> (u64, u64, u64) {
    CoarseCost::new(p, s).score()
}

/// Chiplet assignment followed by local macro placement with a configurable budget split.
/// Reset best-state tracking at the boundary: the two objectives are different.
/// No joint moves follow, so stage-two results retain stage-one assignments.
fn stage_energy(score: (u64, u64, u64), coarse: bool, physical_energy: f64) -> f64 {
    // Use a smooth exploration energy on the coarse grid. Incumbent selection
    // still uses the exact congestion-first tuple, not this surrogate.
    if coarse {
        score.2 as f64
    } else {
        physical_energy
    }
}

/// Integer allocation conserves the requested proposal budget, including small
/// budgets and usize::MAX. The local stage receives the rounding remainder.
fn split_stage_budget(iterations: usize, coarse_percent: usize) -> [usize; 2] {
    assert!(coarse_percent <= 100, "HWSIM_CHIPLET_COARSE_PERCENT must be in 0..=100");
    let coarse = (iterations / 100) * coarse_percent
        + ((iterations % 100) * coarse_percent) / 100;
    [coarse, iterations - coarse]
}

fn anchors_unchanged(config: &AnnealConfig, s: &PlacementState)->bool {
    config.fixed_positions.iter().all(|(g,p)|s.pos.get(g)==Some(p))
}

fn two_stage(
    p: &PlacementProblem,
    config: &AnnealConfig,
    initial_state: PlacementState,
    rng: &mut dyn rand::RngCore,
) -> PlacementResult {
    let start = std::time::Instant::now();
    let iterations = super::iteration_budget(config);
    let coarse_percent = std::env::var("HWSIM_CHIPLET_COARSE_PERCENT")
        .map(|v| v.parse::<usize>().expect("HWSIM_CHIPLET_COARSE_PERCENT must be an integer in 0..=100"))
        .unwrap_or(5);
    let stage_budgets = split_stage_budget(iterations, coarse_percent);
    println!("CHIPLET_BUDGET {}", serde_json::json!({
        "total":iterations,"coarse_percent":coarse_percent,
        "coarse":stage_budgets[0],"internal":stage_budgets[1],"internal_budget_scope":"per_chiplet for hierarchical parallel stage"}));
    let trace_progress = std::env::var("HWSIM_PLACER_TRACE_PROGRESS").as_deref() == Ok("1");
    let moves = MoveSpace::new(p);
    let objective = PhysicalObjective::new(p);
    let physical_score = |s: &PlacementState| objective.evaluate(&IncrementalCost::new(p, s));
    let initial_cost = objective.score(physical_score(&initial_state));
    let mut state = initial_state.clone();
    let mut iter = 0;
    let mut history = vec![(0, initial_cost)];
    for stage in 0..2 {
        if stage==1 && p.fabric.chiplets.as_ref().is_some_and(|t|t.comm_offset.is_some()) {
            let workers=std::env::var("HWSIM_CHIPLET_LOCAL_WORKERS").map(|v|v.parse::<usize>().expect("invalid local worker count"))
                .unwrap_or_else(|_|std::thread::available_parallelism().map_or(1,|n|n.get()));
            state=parallel_local::run(p,&state,stage_budgets[1],rng,config,start,workers,trace_progress);
            iter+=stage_budgets[1];let final_score=physical_score(&state);history.push((iter,objective.score(final_score)));
            println!("CHIPLET_STAGE {}",serde_json::json!({"stage":"internal","objective":final_score,"proposals":stage_budgets[1],"elapsed_seconds":start.elapsed().as_secs_f64(),"parallel":true,"budget_scope":"per_chiplet"}));
            continue;
        }
        let coarse = stage == 0;
        let mut coarse_cache = coarse.then(|| CoarseCost::new(p, &state));
        let mut cache = (!coarse).then(|| IncrementalCost::new(p, &state));
        let mut current = if let Some(cc) = &coarse_cache {
            cc.score()
        } else {
            objective.evaluate(cache.as_ref().unwrap())
        };
        let mut best = current;
        let mut best_state = state.clone();
        let stage_start = iter;
        let stage_limit = stage_start + stage_budgets[stage];
        let frozen: HashMap<_, _> = state
            .pos
            .iter()
            .filter(|(g, _)| {
                p.groups
                    .iter()
                    .any(|v| v.id == **g && v.chiplet_placement.is_some())
            })
            .map(|(&g, &pos)| (g, p.fabric.chiplet_at(pos)))
            .collect();
        let fixed_tiles: HashSet<(usize, usize)> =
            config.fixed_positions.values().copied().collect();
        let mut deltas = Vec::new();
        if stage_budgets[stage] > 0 && !p.groups.is_empty() {
            for _ in 0..64 {
                let mut trial = state.clone();
                moves.stage_propose(p, &mut trial, rng, coarse);
                if legal(p, &trial, true) && anchors_unchanged(config, &trial) {
                    let trial_score = if let Some(cc) = coarse_cache.as_mut() {
                        cc.transition(p, &state, &trial);
                        let v = cc.score();
                        cc.transition(p, &trial, &state);
                        v
                    } else {
                        let c = cache.as_mut().unwrap();
                        c.transition(p, &state, &trial);
                        let v = objective.evaluate(c);
                        c.transition(p, &trial, &state);
                        v
                    };
                    let delta = stage_energy(trial_score, coarse, objective.score(trial_score))
                        - stage_energy(current, coarse, objective.score(current));
                    if delta > 0.0 {
                        deltas.push(delta);
                    }
                }
            }
        }
        let raw_hot = if deltas.is_empty() {
            10.0
        } else {
            deltas.iter().sum::<f64>() / deltas.len() as f64 / -0.8f64.ln()
        };
        let hot = (raw_hot * super::seeding::sa_temp_scale_for(true)).max(config.t_min);
        // Diagnostic only: no RNG draws, score recomputation or proposal changes.
        let trace = |event: &str, iteration: usize, epoch: usize, temperature: f64,
                     current: (u64,u64,u64), best: (u64,u64,u64)| {
            if trace_progress {
                println!("CHIPLET_PROGRESS {}", serde_json::json!({
                    "event":event,"stage":if coarse {"coarse"} else {"internal"},
                    "iteration":iteration,"stage_iteration":iteration-stage_start,
                    "stage_budget":stage_limit-stage_start,"epoch":epoch,
                    "temperature":temperature,"initial_temperature":hot,"minimum_temperature":config.t_min,
                    "elapsed_seconds":start.elapsed().as_secs_f64(),"current":current,"best":best,
                    "objective":"peak_excess_over_one,total_excess_over_one,channel_hops",
                    "scope":"all search edges including fixed anchors"}));
            }
        };
        let mut epoch = 0;
        let mut last_temperature = hot;
        trace("stage_start", iter, epoch, hot, current, best);
        while !p.groups.is_empty() && iter < stage_limit {
            let fraction = (iter - stage_start) as f64 / (stage_limit - stage_start) as f64;
            let (next_epoch, temperature) = reheat_schedule(fraction, hot, config.t_min);
            last_temperature = temperature;
            let reheated = next_epoch != epoch;
            if reheated {
                state = best_state.clone();
                current = best;
                if let Some(cc) = coarse_cache.as_mut() {
                    cc.reset_state(p, &state);
                } else {
                    cache.as_mut().unwrap().reset_state(p, &state);
                }
                epoch = next_epoch;
            }
            if reheated || (iter-stage_start) % 100 == 0 {
                trace(if reheated {"reheat"} else {"sample"}, iter, epoch, temperature, current, best);
            }
            if !coarse {
                // Fast in-place path for internal stage moves (identical RNG & semantics).
                iter += 1;
                let Some(&g) = moves.movable.choose(rng) else {
                    continue;
                };
                let a = state.pos[&g];
                let ty = p.fabric.tile_type_at(a.0, a.1);
                let is_unowned = moves.unowned.contains(&g);
                let sites = if is_unowned {
                    &moves.global_by_type[&ty]
                } else {
                    let chip = p.fabric.chiplet_at(a);
                    &moves.local[&(chip.0, chip.1, ty)]
                };
                let Some(b) = choose_other(sites, a, rng) else {
                    continue;
                };
                if state.groups_at(a.0, a.1).is_empty() && state.groups_at(b.0, b.1).is_empty() {
                    continue;
                }
                if fixed_tiles.contains(&a) || fixed_tiles.contains(&b) {
                    continue;
                }
                let same_chip = p.fabric.chiplet_at(a) == p.fabric.chiplet_at(b);
                if !same_chip {
                    // Reject if any owned (frozen) group at a or b would change chiplet.
                    let chip_a = p.fabric.chiplet_at(a);
                    let chip_b = p.fabric.chiplet_at(b);
                    let violates_frozen = state
                        .groups_at(a.0, a.1)
                        .iter()
                        .any(|id| frozen.get(id).is_some_and(|&c| c != chip_b))
                        || state
                            .groups_at(b.0, b.1)
                            .iter()
                            .any(|id| frozen.get(id).is_some_and(|&c| c != chip_a));
                    if violates_frozen {
                        continue;
                    }
                }
                let c = cache.as_mut().unwrap();
                if same_chip {
                    c.apply_same_chiplet_swap(p, &mut state, a, b);
                } else {
                    let moved: Vec<usize> = state
                        .groups_at(a.0, a.1)
                        .iter()
                        .chain(state.groups_at(b.0, b.1))
                        .copied()
                        .collect();
                    c.apply_in_place_move(p, &mut state, &moved, |s| swap_positions(s, a, b));
                }
                let trial = objective.evaluate(c);
                let delta = stage_energy(trial, false, objective.score(trial))
                    - stage_energy(current, false, objective.score(current));
                if trial <= current || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current = trial;
                    if trial < best {
                        best = trial;
                        best_state = state.clone();
                        trace("improvement", iter, epoch, temperature, current, best);
                    }
                } else if same_chip {
                    c.undo_last_same_chiplet_swap(p, &mut state, a, b);
                } else {
                    c.undo_last_in_place_move(p, &mut state, |s| swap_positions(s, a, b));
                }
                continue;
            }
            let mut candidate = state.clone();
            moves.stage_propose(p, &mut candidate, rng, true);
            iter += 1;
            if candidate.pos == state.pos || !legal(p, &candidate, true) || !anchors_unchanged(config, &candidate) {
                continue;
            }
            let cc = coarse_cache.as_mut().unwrap();
            cc.transition(p, &state, &candidate);
            let trial = cc.score();
            let delta = stage_energy(trial, true, objective.score(trial))
                - stage_energy(current, true, objective.score(current));
            if trial <= current || rng.gen::<f64>() < (-delta / temperature).exp() {
                state = candidate;
                current = trial;
                if trial < best {
                    best = trial;
                    best_state = state.clone();
                    trace("improvement", iter, epoch, temperature, current, best);
                }
            } else {
                cc.transition(p, &candidate, &state);
            }
        }
        trace("stage_end", iter, epoch, last_temperature, current, best);
        state = best_state;
        assert!(legal(p, &state, true));
        if !coarse {
            assert!(
                state.pos.iter().all(|(g, &pos)| frozen
                    .get(g)
                    .is_none_or(|&chip| chip == p.fabric.chiplet_at(pos))),
                "internal refinement changed chiplet assignments"
            );
        }
        history.push((iter, objective.score(physical_score(&state))));
        println!(
            "CHIPLET_STAGE {}",
            serde_json::json!({"stage":if coarse {"coarse"} else {"internal"},
            "objective":best,"proposals":iter-stage_start,"elapsed_seconds":start.elapsed().as_secs_f64()})
        );
    }
    let (_, breakdown) = compute_cost(p, &state);
    PlacementResult {
        initial_state,
        initial_cost,
        cost: objective.score(physical_score(&state)),
        state,
        total_wirelength: breakdown.total_wirelength,
        total_congestion: breakdown.total_congestion,
        max_congestion: breakdown.max_congestion,
        congested_links: breakdown.congested_links,
        cost_history: history,
        final_fabric: Some(p.fabric.clone()),
    }
}

pub(super) fn anneal(problem: &PlacementProblem, config: &AnnealConfig) -> PlacementResult {
    let mut rng = placer_rng();
    let mut state = initial(problem, &mut *rng);
    if problem.fabric.chiplets.as_ref().is_some_and(|t|t.comm_offset.is_some()) { place_fixed_endpoints(problem, config, &mut state); }
    assert!(legal(problem, &state, true));
    let mode = std::env::var("HWSIM_CHIPLET_ANNEAL_MODE").unwrap_or(DEFAULT_ANNEAL_MODE.into());
    if mode == "two_stage" {
        return two_stage(problem, config, state, &mut *rng);
    }
    let initial_state = state.clone();
    let mut best_state = state.clone();
    let start = std::time::Instant::now();
    assert!(
        [
            "baseline",
            "moves",
            "cooling",
            "incremental",
            "shared",
            "balanced",
            "physical",
            "physical_compound",
            "physical_reheat"
        ]
        .contains(&mode.as_str()),
        "unknown chiplet annealing mode"
    );
    let moves = MoveSpace::new(problem);
    let shared = mode == "shared";
    let mut volumes: Vec<_> = problem
        .connections
        .iter()
        .map(|e| e.traffic_volume)
        .filter(|&v| v > 0)
        .collect();
    volumes.sort_unstable();
    let volume_scale = volumes.get(volumes.len() / 2).copied().unwrap_or(1) as f64;
    let extra = |s: &PlacementState| {
        if mode == "balanced" {
            balanced_adjustment(problem, s, volume_scale)
        } else if shared {
            5.0 * peak_side_volume(problem, s)
        } else {
            0.0
        }
    };
    let compound = mode == "physical_compound" || mode == "physical_reheat";
    let physical = mode == "physical" || compound;
    let objective = PhysicalObjective::new(problem);
    let mut cache = IncrementalCost::new(problem, &state);
    let mut best_physical = objective.evaluate(&cache);
    let full_score = |s: &PlacementState| {
        if physical {
            objective.score(objective.evaluate(&IncrementalCost::new(problem, s)))
        } else {
            compute_cost(problem, s).0 + extra(s)
        }
    };
    let initial_cost = if physical {
        objective.score(best_physical)
    } else {
        cache.cost() + extra(&state)
    };
    let mut current_cost = initial_cost;
    let mut best_cost = current_cost;
    let mut history = vec![(0, current_cost)];
    let incremental = mode == "incremental" || shared || mode == "balanced" || physical;
    let fixed_tiles: HashSet<(usize, usize)> = config.fixed_positions.values().copied().collect();
    let fixed_chips: HashSet<(usize, usize)> = config
        .fixed_positions
        .values()
        .map(|&p| problem.fabric.chiplet_at(p))
        .collect();
    let has_bindings = problem
        .fabric
        .chiplets
        .as_ref()
        .is_some_and(|t| !t.bindings.is_empty());
    let mut moved_buf: Vec<usize> = Vec::new();
    let mut chips_scratch: Vec<(usize, usize)> = Vec::new();
    let mut guided_edges_buf: Vec<usize> = Vec::new();
    let mut guided_targets_buf: Vec<(usize, usize)> = Vec::new();
    let mut touched_buf: Vec<(usize, usize)> = Vec::new();
    let temp_scale = super::seeding::sa_temp_scale_for(true);
    let mut t_init = ((current_cost * 0.1).max(10.0) * temp_scale).max(config.t_min);
    if [
        "cooling",
        "incremental",
        "shared",
        "balanced",
        "physical",
        "physical_compound",
        "physical_reheat",
    ]
    .contains(&mode.as_str())
        && !problem.groups.is_empty()
        && config.max_seconds > 0.0
        && std::env::var("HWSIM_ANNEAL_ITERS").as_deref() != Ok("0")
    {
        let mut deltas = Vec::new();
        for _ in 0..128 {
            if physical && moves.grids.is_empty() {
                match moves.propose_classified(problem, &state, &mut *rng, &mut chips_scratch) {
                    ProposedMove::None => {}
                    ProposedMove::LocalSwap(a, b) => {
                        if !(state.groups_at(a.0, a.1).is_empty()
                            && state.groups_at(b.0, b.1).is_empty())
                        {
                            cache.apply_same_chiplet_swap(problem, &mut state, a, b);
                            let trial_cost = objective.score(objective.evaluate(&cache));
                            cache.undo_last_same_chiplet_swap(problem, &mut state, a, b);
                            let delta = trial_cost - current_cost;
                            if delta > 0.0 {
                                deltas.push(delta);
                            }
                        }
                    }
                    ProposedMove::ChipSwap { chips, count } => {
                        let t = problem.fabric.chiplets.as_ref().unwrap();
                        collect_chiplet_groups(&state, t, &chips[..count], &mut moved_buf);
                        if !moved_buf.is_empty() {
                            let ok = if has_bindings {
                                for i in 1..count {
                                    swap_two_chiplets(&mut state, t, chips[0], chips[i]);
                                }
                                let ok = legal(problem, &state, true);
                                for i in (1..count).rev() {
                                    swap_two_chiplets(&mut state, t, chips[0], chips[i]);
                                }
                                ok
                            } else {
                                true
                            };
                            if ok {
                                cache.apply_in_place_move(problem, &mut state, &moved_buf, |s| {
                                    for i in 1..count {
                                        swap_two_chiplets(s, t, chips[0], chips[i]);
                                    }
                                });
                                let trial_cost = objective.score(objective.evaluate(&cache));
                                cache.undo_last_in_place_move(problem, &mut state, |s| {
                                    for i in (1..count).rev() {
                                        swap_two_chiplets(s, t, chips[0], chips[i]);
                                    }
                                });
                                let delta = trial_cost - current_cost;
                                if delta > 0.0 {
                                    deltas.push(delta);
                                }
                            }
                        }
                    }
                    ProposedMove::Grid => unreachable!(),
                }
            } else {
                let mut trial = state.clone();
                moves.propose(problem, &mut trial, &mut *rng);
                if legal(problem, &trial, true) {
                    let trial_cost = if physical {
                        cache.transition(problem, &state, &trial);
                        let v = objective.score(objective.evaluate(&cache));
                        cache.transition(problem, &trial, &state);
                        v
                    } else {
                        full_score(&trial)
                    };
                    let delta = trial_cost - current_cost;
                    if delta > 0.0 {
                        deltas.push(delta);
                    }
                }
            }
        }
        if !deltas.is_empty() {
            t_init = (deltas.iter().sum::<f64>() / deltas.len() as f64 / -0.8f64.ln() * temp_scale)
                .max(config.t_min);
        }
    }
    let (mut valid, mut accepted, mut noops) = (0usize, 0usize, 0usize);
    let iterations = super::iteration_budget(config);
    let mut iter = 0;
    let mut epoch = 0;
    while !problem.groups.is_empty() && iter < iterations {
        let fraction = iter as f64 / iterations as f64;
        let temperature = if mode == "physical_reheat" {
            let (next_epoch, temperature) = reheat_schedule(fraction, t_init, config.t_min);
            if next_epoch != epoch {
                state = best_state.clone();
                cache.reset_state(problem, &state);
                current_cost = best_cost;
                epoch = next_epoch;
            }
            temperature
        } else {
            t_init * (config.t_min / t_init).powf(fraction)
        };
        let do_compound = compound && rng.gen_bool(0.2);
        if incremental && !do_compound && mode != "baseline" && moves.grids.is_empty() {
            let mv = moves.propose_classified(problem, &state, &mut *rng, &mut chips_scratch);
            iter += 1;
            match mv {
                ProposedMove::None => {
                    noops += 1;
                    valid += 1;
                    accepted += 1;
                }
                ProposedMove::LocalSwap(a, b) => {
                    if state.groups_at(a.0, a.1).is_empty() && state.groups_at(b.0, b.1).is_empty()
                    {
                        noops += 1;
                        valid += 1;
                        accepted += 1;
                    } else if fixed_tiles.contains(&a) || fixed_tiles.contains(&b) {
                        continue;
                    } else {
                        valid += 1;
                        cache.apply_same_chiplet_swap(problem, &mut state, a, b);
                        let trial_physical = if physical {
                            Some(objective.evaluate(&cache))
                        } else {
                            None
                        };
                        let cost = if let Some(tp) = trial_physical {
                            objective.score(tp)
                        } else {
                            cache.cost() + extra(&state)
                        };
                        let delta = cost - current_cost;
                        if delta <= 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                            accepted += 1;
                            current_cost = cost;
                            if if let Some(tp) = trial_physical {
                                tp < best_physical
                            } else {
                                cost < best_cost
                            } {
                                best_cost = cost;
                                best_physical =
                                    trial_physical.unwrap_or_else(|| objective.evaluate(&cache));
                                best_state = state.clone();
                            }
                        } else {
                            cache.undo_last_same_chiplet_swap(problem, &mut state, a, b);
                        }
                    }
                }
                ProposedMove::ChipSwap { chips, count } => {
                    let t = problem.fabric.chiplets.as_ref().unwrap();
                    collect_chiplet_groups(&state, t, &chips[..count], &mut moved_buf);
                    if moved_buf.is_empty() {
                        noops += 1;
                        valid += 1;
                        accepted += 1;
                    } else if chips[..count].iter().any(|c| fixed_chips.contains(c)) {
                        continue;
                    } else {
                        if has_bindings {
                            for i in 1..count {
                                swap_two_chiplets(&mut state, t, chips[0], chips[i]);
                            }
                            let ok = legal(problem, &state, true);
                            for i in (1..count).rev() {
                                swap_two_chiplets(&mut state, t, chips[0], chips[i]);
                            }
                            if !ok {
                                continue;
                            }
                        }
                        valid += 1;
                        cache.apply_in_place_move(problem, &mut state, &moved_buf, |s| {
                            for i in 1..count {
                                swap_two_chiplets(s, t, chips[0], chips[i]);
                            }
                        });
                        let trial_physical = if physical {
                            Some(objective.evaluate(&cache))
                        } else {
                            None
                        };
                        let cost = if let Some(tp) = trial_physical {
                            objective.score(tp)
                        } else {
                            cache.cost() + extra(&state)
                        };
                        let delta = cost - current_cost;
                        if delta <= 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                            accepted += 1;
                            current_cost = cost;
                            if if let Some(tp) = trial_physical {
                                tp < best_physical
                            } else {
                                cost < best_cost
                            } {
                                best_cost = cost;
                                best_physical =
                                    trial_physical.unwrap_or_else(|| objective.evaluate(&cache));
                                best_state = state.clone();
                            }
                        } else {
                            cache.undo_last_in_place_move(problem, &mut state, |s| {
                                for i in (1..count).rev() {
                                    swap_two_chiplets(s, t, chips[0], chips[i]);
                                }
                            });
                        }
                    }
                }
                ProposedMove::Grid => unreachable!(),
            }
            if iter % 1000 == 0 {
                history.push((iter, current_cost));
            }
            continue;
        }
        let mut candidate = state.clone();
        let mut cache_at_candidate = false;
        let mut already_checked_legal = false;
        if do_compound {
            if !moves.guided_into(
                problem,
                &mut candidate,
                &mut *rng,
                &mut guided_edges_buf,
                &mut guided_targets_buf,
            ) {
                moves.propose(problem, &mut candidate, &mut *rng);
            }
            let pre_legal = (!has_bindings && moves.grids.is_empty())
                || legal(problem, &candidate, true);
            if pre_legal && anchors_unchanged(config, &candidate) {
                already_checked_legal = true;
                moved_buf.clear();
                touched_buf.clear();
                for g in &problem.groups {
                    let old_p = state.pos[&g.id];
                    let new_p = candidate.pos[&g.id];
                    if old_p != new_p {
                        moved_buf.push(g.id);
                        touched_buf.push(problem.fabric.chiplet_at(old_p));
                        touched_buf.push(problem.fabric.chiplet_at(new_p));
                    }
                }
                touched_buf.sort_unstable();
                touched_buf.dedup();
                if incremental {
                    cache.transition_moved(problem, &state, &candidate, &moved_buf);
                    moves.polish_with_cache(
                        problem,
                        &mut candidate,
                        &touched_buf,
                        &objective,
                        &mut cache,
                        &mut moved_buf,
                    );
                    cache_at_candidate = true;
                } else {
                    moves.polish(problem, &mut candidate, &touched_buf);
                }
            } else {
                // Pre-polish proposal already failed legal or anchors_unchanged;
                // polish did not run, so candidate is still invalid.
                iter += 1;
                if candidate.pos == state.pos {
                    noops += 1;
                }
                continue;
            }
        } else if mode != "baseline" {
            moves.propose(problem, &mut candidate, &mut *rng);
        } else {
            let kind = rng.gen_range(0..100);
            if kind < 40 && problem.fabric.chiplets.is_some() {
                let topology = problem.fabric.chiplets.as_ref().unwrap();
                let a = (
                    rng.gen_range(0..topology.grid_y),
                    rng.gen_range(0..topology.grid_x),
                );
                let b = (
                    rng.gen_range(0..topology.grid_y),
                    rng.gen_range(0..topology.grid_x),
                );
                if a != b {
                    let owner =
                        problem.groups[rng.gen_range(0..problem.groups.len())].chiplet_placement;
                    let selected: HashSet<_> = problem
                        .groups
                        .iter()
                        .filter(|g| g.chiplet_placement == owner)
                        .map(|g| g.id)
                        .collect();
                    for r in 0..topology.local_height {
                        for c in 0..topology.local_width {
                            let pa = (
                                a.0 * topology.local_height + r,
                                a.1 * topology.local_width + c,
                            );
                            let pb = (
                                b.0 * topology.local_height + r,
                                b.1 * topology.local_width + c,
                            );
                            if kind < 20
                                || state
                                    .groups_at(pa.0, pa.1)
                                    .iter()
                                    .chain(state.groups_at(pb.0, pb.1))
                                    .any(|g| selected.contains(g))
                            {
                                swap_positions(&mut candidate, pa, pb);
                            }
                        }
                    }
                }
            } else {
                let group = &problem.groups[rng.gen_range(0..problem.groups.len())];
                let tiles = problem.fabric.tiles_of_type(group.tile_type);
                let destination = tiles[rng.gen_range(0..tiles.len())];
                swap_positions(&mut candidate, state.pos[&group.id], destination);
            }
        }
        iter += 1;
        if already_checked_legal {
            if moved_buf.iter().all(|g| candidate.pos[g] == state.pos[g]) {
                noops += 1;
            }
        } else if candidate.pos == state.pos {
            noops += 1;
        }
        if (!already_checked_legal && !legal(problem, &candidate, true))
            || !anchors_unchanged(config, &candidate)
        {
            if cache_at_candidate {
                cache.transition_moved(problem, &candidate, &state, &moved_buf);
            }
            continue;
        }
        valid += 1;
        let mut trial_physical = None;
        let cost = if incremental {
            if !cache_at_candidate {
                cache.transition(problem, &state, &candidate);
            }
            if physical {
                let tp = objective.evaluate(&cache);
                trial_physical = Some(tp);
                objective.score(tp)
            } else {
                cache.cost() + extra(&candidate)
            }
        } else {
            compute_cost(problem, &candidate).0 + extra(&candidate)
        };
        let delta = cost - current_cost;
        if delta <= 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
            accepted += 1;
            state = candidate;
            current_cost = cost;
            if if physical {
                trial_physical.unwrap() < best_physical
            } else {
                cost < best_cost
            } {
                best_cost = cost;
                best_physical = trial_physical.unwrap_or_else(|| objective.evaluate(&cache));
                best_state = state.clone();
            }
        } else if incremental {
            if cache_at_candidate {
                cache.transition_moved(problem, &candidate, &state, &moved_buf);
            } else {
                cache.transition(problem, &candidate, &state);
            }
        }
        if iter % 1000 == 0 {
            history.push((iter, current_cost));
        }
    }
    assert!(
        legal(problem, &best_state, true),
        "final chiplet placement violates constraints"
    );
    cache.reset_state(problem, &best_state);
    let total_wirelength: u32 = cache.wl.iter().copied().sum();
    let total_congestion: u32 = cache.maps.iter().map(|m| m.total_congestion()).sum();
    let max_congestion: u32 = cache.maps.iter().map(|m| m.max_congestion()).max().unwrap_or(0);
    let congested_links: usize = cache.maps.iter().map(|m| m.congested_link_count()).sum();
    let cost = if physical {
        objective.score(objective.evaluate(&cache))
    } else {
        cache.cost() + extra(&best_state)
    };
    history.push((iter, cost));
    println!("Chiplet constrained annealing: {iter} proposals, initial cost {initial_cost:.1}, final {cost:.1}");
    println!(
        "CHIPLET_SEARCH {}",
        serde_json::json!({"mode":mode,"proposals":iter,"legal":valid,
        "accepted":accepted,"noops":noops,"seconds":start.elapsed().as_secs_f64(),"initial_temperature":t_init,
        "peak_side_volume":peak_side_volume(problem,&best_state),"search_objective":best_cost})
    );
    PlacementResult {
        initial_state,
        initial_cost,
        state: best_state,
        cost,
        total_wirelength,
        total_congestion,
        max_congestion,
        congested_links,
        cost_history: history,
        final_fabric: Some(problem.fabric.clone()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::ChipletPlacement;

    /// Placement-only benchmark on a frozen, single-phase placement JSON.
    /// Run explicitly with --ignored --test-threads=1; never simulates hardware.
    #[test]
    #[ignore]
    fn benchmark_frozen_chiplet_placement() {
        let path = std::env::var("HWSIM_BENCH_FIXTURE").expect("HWSIM_BENCH_FIXTURE");
        let json: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        let t = &json["chiplets"];
        let n = (t["local_width"].as_u64().unwrap() as usize - 1) / 2;
        let fabric = crate::compiler::fabric::chiplet_fabric(
            t["grid_x"].as_u64().unwrap() as usize,
            t["grid_y"].as_u64().unwrap() as usize,
            n,
            5.0,
        );
        let groups: Vec<_> = json["initial"]["groups"]
            .as_array()
            .unwrap()
            .iter()
            .map(|g| GroupInfo {
                id: g["id"].as_u64().unwrap() as usize,
                tile_type: fabric.tile_type_at(
                    g["row"].as_u64().unwrap() as usize,
                    g["col"].as_u64().unwrap() as usize,
                ),
                chiplet_placement: g["owner"].as_object().map(|o| ChipletPlacement {
                    domain: o["domain"].as_u64().unwrap() as u32,
                    shard: o["shard"].as_u64().unwrap() as u32,
                    grid_rows: o.get("grid_rows").and_then(|v| v.as_u64()).unwrap_or(0) as u32,
                    grid_cols: o.get("grid_cols").and_then(|v| v.as_u64()).unwrap_or(0) as u32 }),
            })
            .collect();
        let connections = json["connections"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| Connection {
                src: e["src"].as_u64().unwrap() as usize,
                dst: e["dst"].as_u64().unwrap() as usize,
                weight: e["weight"].as_u64().unwrap() as u32,
                traffic_volume: e["traffic_volume"].as_u64().unwrap(),
            })
            .collect();
        let p = PlacementProblem {
            fabric,
            cluster_membership: single_cluster(&groups),
            groups,
            connections,
            co_location_sets: vec![],
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };
        let seconds = std::env::var("HWSIM_BENCH_SECS")
            .unwrap_or("30".into())
            .parse()
            .unwrap();
        let result = anneal(
            &p,
            &AnnealConfig {
                max_seconds: seconds,
                ..Default::default()
            },
        );
        assert!(legal(&p, &result.state, true));
        let mode = std::env::var("HWSIM_CHIPLET_ANNEAL_MODE").unwrap_or(DEFAULT_ANNEAL_MODE.into());
        let seed = std::env::var("HWSIM_PLACER_SEED").unwrap();
        let positions = |s: &PlacementState| {
            p.groups.iter().map(|g| {
            let pos = s.pos[&g.id];
            serde_json::json!({"id":g.id,"row":pos.0,"col":pos.1,"owner":g.chiplet_placement.map(|o|
                serde_json::json!({"domain":o.domain,"shard":o.shard,"grid_rows":o.grid_rows,"grid_cols":o.grid_cols}))})
        }).collect::<Vec<_>>()
        };
        let mut output = json.clone();
        output["initial"] = serde_json::json!({"groups":positions(&result.initial_state),"cost":result.initial_cost});
        output["final"] = serde_json::json!({"groups":positions(&result.state),"cost":result.cost});
        output["benchmark"] = serde_json::json!({"mode":mode,"seed":seed,"seconds":seconds,
            "wirelength":result.total_wirelength,"max_congestion":result.max_congestion,
            "total_congestion":result.total_congestion,"congested_links":result.congested_links,
            "proposals":result.cost_history.last().unwrap().0,
            "original_cost":compute_cost(&p,&result.state).0,
            "traffic_cost":traffic_cost(&p,&result.state)});
        let out = std::env::var("HWSIM_BENCH_OUTPUT").expect("HWSIM_BENCH_OUTPUT");
        std::fs::write(out, serde_json::to_string_pretty(&output).unwrap()).unwrap();
    }

    pub(super) fn problem(shards: u32) -> PlacementProblem {
        let groups: Vec<_> = (0..shards)
            .flat_map(|shard| {
                [TileType::IO, TileType::MMU]
                    .into_iter()
                    .enumerate()
                    .map(move |(i, ty)| GroupInfo {
                        id: shard as usize * 2 + i,
                        tile_type: ty,
                        chiplet_placement: Some(ChipletPlacement { domain: 0, shard, grid_rows: 0, grid_cols: 0 }),
                    })
            })
            .collect();
        PlacementProblem {
            fabric: crate::compiler::fabric::chiplet_fabric(2, 2, 1, 5.0),
            cluster_membership: single_cluster(&groups),
            groups,
            connections: vec![],
            co_location_sets: vec![],
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        }
    }

    #[test]
    #[ignore = "run from STeP test_spatial_grid_serialization_and_native_placement with HWSIM_GRID_TEST_BIN"]
    fn regular_grid_serialized_spatial_kernel() {
        let path = std::env::var("HWSIM_GRID_PROTO").expect("HWSIM_GRID_PROTO");
        let nodes = crate::step_perf_parser::prepare_graph_for_packing(&path);
        assert!(!nodes.is_empty());
        assert!(nodes.iter().all(|n| n.get_meta().chiplet_placement
            .is_some_and(|o| o.domain == 9 && (o.grid_rows, o.grid_cols) == (2, 3))));
        // The 4-way downtiler needs additional IO at the owned output reassembly.
        let fabric = crate::compiler::fabric::chiplet_fabric(3, 2, 6, 5.0);
        let packed = crate::compiler::passes::packing::annealer::pack(
            &nodes, &fabric, &[], &crate::compiler::passes::packing::annealer::PackingConfig {
                seed: 42, iterations: 0,
            }).unwrap();
        assert_eq!(packed.score.overflow, 0);
        let (groups, connections) = extract_problem(&nodes, &packed.groups);
        let p = PlacementProblem {
            fabric,
            cluster_membership: single_cluster(&groups), groups, connections,
            co_location_sets: vec![], group_context: HashMap::new(), blocked_contexts: HashMap::new(),
        };
        let state = initial(&p, &mut rand::rngs::StdRng::seed_from_u64(42));
        assert!(legal(&p, &state, true));
        assert_eq!(regular_grids(&p).len(), 1);
        for group in &p.groups {
            let shard = group.chiplet_placement.unwrap().shard as usize;
            assert_eq!(p.fabric.chiplet_at(state.pos[&group.id]), (shard / 3, shard % 3));
        }
        eprintln!("PASS serialized spatial 2x3 GEMM: {} lowered nodes, {} placed groups", nodes.len(), p.groups.len());
    }

    fn hint(p: &mut PlacementProblem, domain: u32, rows: u32, cols: u32) {
        for group in &mut p.groups {
            if let Some(owner) = group.chiplet_placement.as_mut() {
                if owner.domain == domain { owner.grid_rows = rows; owner.grid_cols = cols; }
            }
        }
    }

    #[test]
    fn regular_grid_seed_lowers_parallel_neighbor_wirelength() {
        let mut p = problem(64);
        p.fabric = crate::compiler::fabric::chiplet_fabric(8, 8, 1, 5.0);
        for r in 0..8 { for c in 0..8 {
            let src = (r * 8 + c) * 2 + 1;
            for dst in [if r < 7 { Some(src + 16) } else { None },
                        if c < 7 { Some(src + 2) } else { None }].into_iter().flatten() {
                p.connections.push(Connection { src, dst, weight: 1, traffic_volume: 1 });
            }
        }}
        let units: Vec<_> = p.groups.iter().map(|g| vec![g.id]).collect();
        let mut rng = rand::rngs::StdRng::seed_from_u64(42);
        let baseline = greedy_initial(&p, &units, &mut rng).unwrap();
        hint(&mut p, 0, 8, 8);
        let seeded = initial(&p, &mut rand::rngs::StdRng::seed_from_u64(42));
        assert!(legal(&p, &seeded, true));
        for g in &p.groups {
            let shard = g.chiplet_placement.unwrap().shard as usize;
            assert_eq!(p.fabric.chiplet_at(seeded.pos[&g.id]), (shard / 8, shard % 8));
        }
        let a = coarse_score(&p, &baseline);
        let b = coarse_score(&p, &seeded);
        eprintln!("REGULAR_GRID_BENCH seed=42 neighbor_channels=112 baseline={a:?} grid={b:?}");
        assert_eq!(b.2, 112);
        assert!(b.2 < a.2);
    }

    #[test]
    fn regular_grid_all_eight_rectangular_symmetries_preserve_owners_and_local_sites() {
        let mut p = problem(6);
        p.fabric = crate::compiler::fabric::chiplet_fabric(3, 3, 1, 5.0);
        hint(&mut p, 0, 2, 3);
        let state = initial(&p, &mut rand::rngs::StdRng::seed_from_u64(42));
        let grid = regular_grids(&p)[0];
        let t = p.fabric.chiplets.as_ref().unwrap();
        let mut results = HashSet::new();
        for orientation in 0..8 {
            let mut next = state.clone();
            transform_grid(&p, &mut next, grid, orientation, (0, 0));
            assert!(legal(&p, &next, true));
            let shape = grid.shape(orientation);
            let mut coords = Vec::new();
            for shard in 0..6 {
                let a = state.pos[&(shard * 2)];
                let b = next.pos[&(shard * 2)];
                assert_eq!((a.0 % t.local_height, a.1 % t.local_width),
                           (b.0 % t.local_height, b.1 % t.local_width));
                let chip = p.fabric.chiplet_at(b);
                assert!(chip.0 < shape.0 && chip.1 < shape.1);
                assert_eq!(chip, p.fabric.chiplet_at(next.pos[&(shard * 2 + 1)]));
                coords.push(chip);
            }
            results.insert(coords);
        }
        assert_eq!(results.len(), 8);
    }

    #[test]
    fn regular_grid_seed_respects_cross_phase_binding_and_transform_is_checked() {
        let mut p = problem(4);
        hint(&mut p, 0, 2, 2);
        let owner = p.groups[0].chiplet_placement.unwrap();
        p.fabric.chiplets.as_mut().unwrap().bindings.insert(owner, (1, 1));
        let state = initial(&p, &mut rand::rngs::StdRng::seed_from_u64(1));
        assert!(legal(&p, &state, true));
        assert_eq!(p.fabric.chiplet_at(state.pos[&0]), (1, 1));
        let mut moved = state.clone();
        transform_grid(&p, &mut moved, regular_grids(&p)[0], 0, (0, 0));
        assert!(!legal(&p, &moved, true));
    }

    #[test]
    fn regular_grid_oversized_soft_hint_falls_back_without_relaxing_ownership() {
        let mut p = problem(4);
        hint(&mut p, 0, 1, 4); // Neither orientation fits 2x2.
        let state = initial(&p, &mut rand::rngs::StdRng::seed_from_u64(1));
        assert!(legal(&p, &state, true));
        assert_eq!((0..4).map(|s| p.fabric.chiplet_at(state.pos[&(s * 2)]))
                   .collect::<HashSet<_>>().len(), 4);
    }

    #[test]
    fn regular_grid_multiple_domains_retry_origins_in_same_context() {
        let mut p = problem(4);
        p.fabric = crate::compiler::fabric::chiplet_fabric(4, 2, 1, 5.0);
        let mut extra = p.groups.clone();
        for g in &mut extra { g.id += 8; g.chiplet_placement.as_mut().unwrap().domain = 1; }
        p.groups.extend(extra);
        hint(&mut p, 0, 2, 2); hint(&mut p, 1, 2, 2);
        let units: Vec<_> = p.groups.iter().map(|g| vec![g.id]).collect();
        let state = grid_initial(&p, &units, &mut rand::rngs::StdRng::seed_from_u64(1)).unwrap();
        assert!(legal(&p, &state, true));
        let origins = [p.fabric.chiplet_at(state.pos[&0]), p.fabric.chiplet_at(state.pos[&8])];
        assert_eq!(origins.into_iter().collect::<HashSet<_>>(), HashSet::from([(0, 0), (0, 2)]));
        for domain in 0..2 { for shard in 0..4 {
            assert_eq!(p.fabric.chiplet_at(state.pos[&(domain * 8 + shard * 2)]),
                       (shard / 2, origins[domain].1 + shard % 2));
        }}
    }

    #[test]
    fn regular_grid_domains_transform_independently_across_contexts() {
        let mut p = problem(4);
        let mut extra = p.groups.clone();
        for g in &mut extra { g.id += 8; g.chiplet_placement.as_mut().unwrap().domain = 1; }
        p.groups.extend(extra);
        p.group_context = p.groups.iter().map(|g| (g.id, g.id / 8)).collect();
        hint(&mut p, 0, 2, 2); hint(&mut p, 1, 2, 2);
        let state = initial(&p, &mut rand::rngs::StdRng::seed_from_u64(1));
        let mut moved = state.clone();
        assert!(transform_grid(&p, &mut moved, regular_grids(&p)[0], 3, (0, 0)));
        assert!(legal(&p, &moved, true));
        for id in 8..16 { assert_eq!(state.pos[&id], moved.pos[&id]); }
    }

    #[test]
    #[should_panic(expected = "conflicting chiplet grid shapes")]
    fn regular_grid_conflicting_domain_hints_fail_explicitly() {
        let mut p = problem(4);
        hint(&mut p, 0, 2, 2);
        p.groups[1].chiplet_placement.as_mut().unwrap().grid_rows = 1;
        p.groups[1].chiplet_placement.as_mut().unwrap().grid_cols = 4;
        regular_grids(&p);
    }

    #[test]
    fn regular_grid_hint_is_not_part_of_owner_identity_and_survives_fusion() {
        use crate::compiler::graph::nodes::{NodeMeta, merged_chiplet_placement};
        let plain = ChipletPlacement { domain: 4, shard: 1, ..Default::default() };
        let grid = ChipletPlacement { grid_rows: 2, grid_cols: 2, ..plain };
        assert_eq!(plain, grid);
        assert_eq!(HashSet::from([plain, grid]).len(), 1);
        let a = NodeMeta { chiplet_placement: Some(plain), ..Default::default() };
        let b = NodeMeta { chiplet_placement: Some(grid), ..Default::default() };
        for metas in [[&a, &b], [&b, &a]] {
            let merged = merged_chiplet_placement(metas).unwrap().unwrap();
            assert_eq!((merged.grid_rows, merged.grid_cols), (2, 2));
        }
    }

    #[test]
    fn greedy_initial_places_full_grid_with_owned_and_floating_groups() {
        let mut p = problem(64);
        p.fabric = crate::compiler::fabric::chiplet_fabric(8,8,4,5.0);
        let types = [TileType::IO, TileType::MMU, TileType::CU, TileType::PMU];
        p.groups = (0..2048).map(|id| GroupInfo {
            id, tile_type: types[id % 4],
            chiplet_placement: (id < 1024).then_some(ChipletPlacement {
                domain: 0, shard: (id / 16) as u32, grid_rows: 0, grid_cols: 0 }),
        }).collect();
        p.fabric.chiplets.as_mut().unwrap().bindings.insert(
            ChipletPlacement {domain:0,shard:0, grid_rows: 0, grid_cols: 0 },(7,7));
        let units: Vec<_> = p.groups.iter().map(|g|vec![g.id]).collect();
        let mut rng = rand::rngs::StdRng::seed_from_u64(42);
        let state = greedy_initial(&p,&units,&mut rng).unwrap();
        assert!(legal(&p,&state,true));
        assert_eq!(p.fabric.chiplet_at(state.pos[&0]),(7,7));
        let chips: HashSet<_> = (0..64).map(|r|p.fabric.chiplet_at(state.pos[&(r*16)])).collect();
        assert_eq!(chips.len(),64);
    }

    #[test]
    #[should_panic(expected="maximum available 0")]
    fn bound_owner_rejects_reserved_sites_before_exhaustive_search() {
        let mut p=problem(1);
        p.fabric=crate::compiler::fabric::chiplet_fabric(2,1,1,5.0);
        let owner=ChipletPlacement {domain:0,shard:0,grid_rows:0,grid_cols:0};
        p.fabric.chiplets.as_mut().unwrap().bindings.insert(owner,(0,0));
        for pos in p.fabric.tiles_of_type(TileType::PMU) {
            if p.fabric.chiplet_at(pos)==(0,0) {p.fabric.grid[pos.0][pos.1]=TileType::Reserved;}
        }
        // Another chiplet has free PMUs, but ownership is already pinned.
        assert!(!p.fabric.tiles_of_type(TileType::PMU).is_empty());
        p.groups=vec![GroupInfo {id:0,tile_type:TileType::PMU,chiplet_placement:Some(owner)}];
        initial(&p,&mut rand::rngs::StdRng::seed_from_u64(42));
    }

    #[test]
    fn greedy_owner_binding_accounts_for_reserved_sites_of_other_tile_types() {
        let mut p=problem(2);
        p.fabric=crate::compiler::fabric::chiplet_fabric(2,1,2,5.0);
        let full_io=p.fabric.tiles_of_type(TileType::IO).iter()
            .filter(|&&pos|p.fabric.chiplet_at(pos)==(0,1)).count();
        let missing=p.fabric.tiles_of_type(TileType::IO).into_iter()
            .find(|&pos|p.fabric.chiplet_at(pos)==(0,0)).unwrap();
        p.fabric.grid[missing.0][missing.1]=TileType::Reserved;
        p.groups.clear();
        for shard in 0..2 {
            let owner=Some(ChipletPlacement {domain:0,shard,grid_rows:0,grid_cols:0});
            p.groups.push(GroupInfo {id:p.groups.len(),tile_type:TileType::CU,chiplet_placement:owner});
            for _ in 0..if shard==1 {full_io} else {full_io-1} {
                p.groups.push(GroupInfo {id:p.groups.len(),tile_type:TileType::IO,chiplet_placement:owner});
            }
        }
        let units:Vec<_>=p.groups.iter().map(|g|vec![g.id]).collect();
        for seed in 0..32 {
            let state=greedy_initial(&p,&units,&mut rand::rngs::StdRng::seed_from_u64(seed)).unwrap();
            assert!(legal(&p,&state,true));
            for group in &p.groups {
                assert_eq!(p.fabric.chiplet_at(state.pos[&group.id]),
                    (0,group.chiplet_placement.unwrap().shard as usize));
            }
        }
    }

    #[test]
    fn coarse_exploration_can_cross_overlap_barriers_for_shorter_routes() {
        assert!(stage_energy((2, 10, 24), true, 100.0) < stage_energy((1, 0, 40), true, 1.0));
        assert_eq!(stage_energy((2, 10, 24), false, 100.0), 100.0);
    }

    #[test]
    fn unowned_groups_can_move_between_chiplets_during_internal_stage() {
        let mut p = problem(2);
        p.groups[2].chiplet_placement = None;
        let mut rng = rand::rngs::StdRng::seed_from_u64(13);
        let s = initial(&p, &mut rng);
        let moves = MoveSpace::new(&p);
        let mut crossed = false;
        for _ in 0..1000 {
            let mut next = s.clone();
            moves.stage_propose(&p, &mut next, &mut rng, false);
            let owned_fixed = p
                .groups
                .iter()
                .filter(|g| g.chiplet_placement.is_some())
                .all(|g| p.fabric.chiplet_at(s.pos[&g.id]) == p.fabric.chiplet_at(next.pos[&g.id]));
            if legal(&p, &next, true)
                && owned_fixed
                && p.fabric.chiplet_at(s.pos[&2]) != p.fabric.chiplet_at(next.pos[&2])
            {
                crossed = true;
                break;
            }
        }
        assert!(
            crossed,
            "unowned IO stayed restricted to its starting chiplet"
        );
    }

    #[test]
    fn coarse_score_excludes_edges_to_unowned_output() {
        let mut p = problem(2);
        p.groups[2].chiplet_placement = None;
        p.connections = vec![Connection {
            src: 0,
            dst: 2,
            weight: 9,
            traffic_volume: 100,
        }];
        let mut s = PlacementState::new();
        s.place(0, 0, 1);
        s.place(2, 4, 4);
        assert_eq!(coarse_score(&p, &s), (0, 0, 0));
    }

    #[test]
    fn coarse_score_ignores_internal_positions_and_counts_chiplet_links() {
        let mut p = problem(4);
        p.connections = vec![Connection {
            src: 0,
            dst: 6,
            weight: 2,
            traffic_volume: 999,
        }];
        let mut s = PlacementState::new();
        s.place(0, 0, 1);
        s.place(6, 4, 4);
        assert_eq!(coarse_score(&p, &s), (1, 2, 4));
        s.remove(0);
        s.place(0, 3, 1);
        assert_eq!(coarse_score(&p, &s), (1, 2, 4));
        p.cluster_membership = p.groups.iter().map(|g| (g.id, vec![0, 1])).collect();
        assert_eq!(coarse_score(&p, &s), (1, 4, 8));
    }

    #[test]
    fn stage_moves_preserve_offsets_then_freeze_chiplet_assignments() {
        let p = problem(4);
        let mut rng = rand::rngs::StdRng::seed_from_u64(9);
        let mut s = initial(&p, &mut rng);
        let moves = MoveSpace::new(&p);
        let t = p.fabric.chiplets.as_ref().unwrap();
        for coarse in [true, false] {
            for _ in 0..100 {
                let old = s.clone();
                moves.stage_propose(&p, &mut s, &mut rng, coarse);
                assert!(legal(&p, &s, true));
                for g in &p.groups {
                    let a = old.pos[&g.id];
                    let b = s.pos[&g.id];
                    if coarse {
                        assert_eq!(
                            (a.0 % t.local_height, a.1 % t.local_width),
                            (b.0 % t.local_height, b.1 % t.local_width)
                        );
                    } else {
                        assert_eq!(p.fabric.chiplet_at(a), p.fabric.chiplet_at(b));
                    }
                }
            }
        }
    }

    #[test]
    fn compound_polish_improves_local_wires_without_moving_owners() {
        let mut p = problem(1);
        p.connections = vec![Connection {
            src: 0,
            dst: 1,
            weight: 1,
            traffic_volume: 1,
        }];
        let mut s = PlacementState::new();
        s.place(0, 3, 1);
        s.place(1, 1, 1);
        assert!(legal(&p, &s, true));
        let moves = MoveSpace::new(&p);
        moves.polish(&p, &mut s, &[(0, 0)]);
        assert!(legal(&p, &s, true));
        assert_eq!(
            PhysicalObjective::new(&p).evaluate(&IncrementalCost::new(&p, &s)),
            (0, 0, 1)
        );
        assert_eq!(p.fabric.chiplet_at(s.pos[&0]), (0, 0));
        assert_eq!(s.pos[&1], (1, 1));
    }

    #[test]
    fn guided_move_brings_connected_chiplets_closer_and_keeps_owners() {
        let mut p = problem(4);
        p.connections = vec![Connection {
            src: 0,
            dst: 6,
            weight: 1,
            traffic_volume: 1,
        }];
        let mut s = PlacementState::new();
        for shard in 0..4 {
            let (r, c) = (shard / 2 * 4, shard % 2 * 3);
            s.place(shard * 2, r, c + 1);
            s.place(shard * 2 + 1, r + 1, c + 1);
        }
        let mut rng = rand::rngs::StdRng::seed_from_u64(7);
        assert!(MoveSpace::new(&p).guided(&p, &mut s, &mut rng));
        assert!(legal(&p, &s, true));
        let a = p.fabric.chiplet_at(s.pos[&0]);
        let b = p.fabric.chiplet_at(s.pos[&6]);
        assert_eq!(a.0.abs_diff(b.0) + a.1.abs_diff(b.1), 1);
    }

    #[test]
    fn stage_budget_split_conserves_proposals_and_handles_boundaries() {
        assert_eq!(split_stage_budget(100_000, 10), [10_000, 90_000]);
        assert_eq!(split_stage_budget(100_000, 50), [50_000, 50_000]);
        assert_eq!(split_stage_budget(3, 10), [0, 3]);
        assert_eq!(split_stage_budget(3, 50), [1, 2]);
        for n in [0, 1, 99, 100, 100_001, usize::MAX] {
            assert_eq!(split_stage_budget(n, 0), [0, n]);
            assert_eq!(split_stage_budget(n, 100), [n, 0]);
            for percent in 0..=100 {
                let [a,b] = split_stage_budget(n, percent);
                assert_eq!(a.checked_add(b), Some(n));
            }
        }
    }

    #[test]
    #[should_panic(expected = "HWSIM_CHIPLET_COARSE_PERCENT must be in 0..=100")]
    fn stage_budget_split_rejects_out_of_range_percentage() {
        split_stage_budget(100_000, 101);
    }

    #[test]
    fn reheating_reopens_search_and_finishes_cold() {
        let (_, cold) = reheat_schedule(0.333 - 0.00001, 100.0, 0.01);
        let (epoch, hot) = reheat_schedule(1.0 / 3.0, 100.0, 0.01);
        assert_eq!(epoch, 1);
        assert!(hot > cold * 100.0);
        assert!((reheat_schedule(1.0, 100.0, 0.01).1 - 0.01).abs() < 1e-9);
    }

    #[test]
    fn physical_overlap_priority_dominates_wirelength_and_volume() {
        let mut p = problem(4);
        p.connections = vec![Connection {
            src: 0,
            dst: 1,
            weight: 2,
            traffic_volume: 1,
        }];
        let mut rng = rand::rngs::StdRng::seed_from_u64(17);
        let s = initial(&p, &mut rng);
        let objective = PhysicalObjective::new(&p);
        let b = objective.bound;
        assert!(objective.score((1, b, b)) < objective.score((2, 0, 0)));
        assert!(objective.score((1, 1, b)) < objective.score((1, 2, 0)));
        assert!(objective.score((1, 1, 2)) < objective.score((1, 1, 3)));
        let original = objective.evaluate(&IncrementalCost::new(&p, &s));
        p.connections[0].traffic_volume = 1_000_000;
        p.fabric.chiplets.as_mut().unwrap().traffic_cost = 1_000_000.0;
        assert_eq!(original, objective.evaluate(&IncrementalCost::new(&p, &s)));
    }

    #[test]
    fn directed_moves_preserve_ownership_and_actually_move() {
        let p = problem(4);
        let mut rng = rand::rngs::StdRng::seed_from_u64(7);
        let mut s = initial(&p, &mut rng);
        let moves = MoveSpace::new(&p);
        for _ in 0..100 {
            let old = s.clone();
            assert!(moves.propose(&p, &mut s, &mut rng));
            assert_ne!(s.pos, old.pos);
            assert!(legal(&p, &s, true));
        }
    }

    #[test]
    fn incremental_objective_matches_full_cost_and_rollback() {
        let mut p = problem(4);
        p.connections = (0..7)
            .map(|i| Connection {
                src: i,
                dst: i + 1,
                weight: 1,
                traffic_volume: 32,
            })
            .collect();
        p.cluster_membership = p.groups.iter().map(|g| (g.id, vec![0, 1])).collect();
        let mut rng = rand::rngs::StdRng::seed_from_u64(17);
        let mut s = initial(&p, &mut rng);
        let moves = MoveSpace::new(&p);
        let mut cache = IncrementalCost::new(&p, &s);
        for _ in 0..100 {
            let mut next = s.clone();
            moves.propose(&p, &mut next, &mut rng);
            cache.transition(&p, &s, &next);
            assert_eq!(cache.cost(), compute_cost(&p, &next).0);
            let objective = PhysicalObjective::new(&p);
            let (_, full) = compute_cost(&p, &next);
            assert_eq!(
                objective.evaluate(&cache),
                (
                    full.max_congestion as u64,
                    full.total_congestion as u64,
                    full.total_wirelength as u64,
                )
            );
            cache.transition(&p, &next, &s);
            assert_eq!(cache.cost(), compute_cost(&p, &s).0);
            assert_eq!(
                objective.evaluate(&cache),
                objective.evaluate(&IncrementalCost::new(&p, &s))
            );
            cache.transition(&p, &s, &next);
            s = next;
        }
    }

    #[test]
    fn chiplet_four_siblings_colocate_io_and_gemm_and_separate_shards() {
        let p = problem(4);
        let result = anneal_with_config(
            &p,
            &AnnealConfig {
                max_seconds: 0.02,
                max_outer: 10,
                ..Default::default()
            },
        );
        let mut chips = HashSet::new();
        for shard in 0..4 {
            let a = result.state.pos[&(shard * 2)];
            let b = result.state.pos[&(shard * 2 + 1)];
            assert_ne!(a, b);
            assert_eq!(p.fabric.chiplet_at(a), p.fabric.chiplet_at(b));
            chips.insert(p.fabric.chiplet_at(a));
        }
        assert_eq!(chips.len(), 4);
    }

    #[test]
    #[should_panic(expected = "chiplet placement infeasible")]
    fn chiplet_five_siblings_fail_explicitly() {
        anneal_with_config(
            &problem(5),
            &AnnealConfig {
                max_seconds: 0.0,
                ..Default::default()
            },
        );
    }

    #[test]
    fn chiplet_independent_domains_can_reuse() {
        let mut p = problem(4);
        p.groups.push(GroupInfo {
            id: 8,
            tile_type: TileType::IO,
            chiplet_placement: Some(ChipletPlacement {
                domain: 1,
                shard: 0, grid_rows: 0, grid_cols: 0 }),
        });
        p.cluster_membership = single_cluster(&p.groups);
        let result = anneal_with_config(
            &p,
            &AnnealConfig {
                max_seconds: 0.0,
                ..Default::default()
            },
        );
        assert_eq!(result.state.pos.len(), 9);
    }

    #[test]
    fn chiplet_crossing_traffic_cost_breaks_equal_wirelength_tie() {
        let mut p = problem(1);
        p.connections = vec![Connection {
            src: 0,
            dst: 1,
            weight: 7,
            traffic_volume: 7,
        }];
        let mut local = PlacementState::new();
        local.place(0, 1, 1);
        local.place(1, 1, 2);
        let mut crossing = PlacementState::new();
        crossing.place(0, 1, 2);
        crossing.place(1, 1, 3);
        assert_eq!(
            compute_cost(&p, &crossing).0 - compute_cost(&p, &local).0,
            35.0
        );
    }

    #[test]
    fn chiplet_local_layout_matches_hardware() {
        let p = problem(0);
        assert_eq!((p.fabric.rows(), p.fabric.cols()), (8, 6));
        assert_eq!(p.fabric.type_counts()[&TileType::IO], 12);
        assert_eq!(p.fabric.type_counts()[&TileType::PMU], 12);
        assert_eq!(p.fabric.type_counts()[&TileType::CU], 4);
        assert_eq!(p.fabric.type_counts()[&TileType::MMU], 4);
        assert_eq!(p.fabric.tile_type_at(3, 2), TileType::PMU);
    }

    #[test]
    fn chiplet_moves_cannot_split_owner_or_merge_siblings_and_respect_bindings() {
        let mut p = problem(2);
        let mut state = PlacementState::new();
        state.place(0, 0, 1);
        state.place(1, 1, 1);
        state.place(2, 0, 4);
        state.place(3, 1, 4);
        assert!(legal(&p, &state, true));
        let mut illegal = state.clone();
        illegal.place(0, 3, 4);
        assert!(!legal(&p, &illegal, true));
        illegal.place(1, 1, 4);
        assert!(!legal(&p, &illegal, true));
        p.fabric.chiplets.as_mut().unwrap().bindings.insert(
            ChipletPlacement {
                domain: 0,
                shard: 0, grid_rows: 0, grid_cols: 0 },
            (1, 0),
        );
        assert!(!legal(&p, &state, true));
        let result = anneal_with_config(
            &p,
            &AnnealConfig {
                max_seconds: 0.01,
                ..Default::default()
            },
        );
        assert_eq!(p.fabric.chiplet_at(result.state.pos[&0]), (1, 0));
    }

    #[test]
    #[should_panic(expected = "needs 2 MMU tiles, maximum available 1")]
    fn chiplet_resource_shortage_is_not_oversubscribed() {
        let mut p = problem(1);
        p.groups.push(GroupInfo {
            id: 2,
            tile_type: TileType::MMU,
            chiplet_placement: p.groups[0].chiplet_placement,
        });
        anneal_with_config(
            &p,
            &AnnealConfig {
                max_seconds: 0.0,
                ..Default::default()
            },
        );
    }

    #[test]
    fn chiplet_cost_uses_stream_volume_without_changing_edge_count() {
        use crate::compiler::graph::{nodes::Flatten, tile::SymTileDim};
        let input = ChannelID::new();
        let middle = ChannelID::new();
        let output = ChannelID::new();
        let mut a = Flatten::new(input, middle, vec![0]);
        a.meta.out_shape = Some(vec![SymTileDim::Static(4), SymTileDim::Static(8)]);
        let nodes: Vec<Box<dyn Node>> =
            vec![Box::new(a), Box::new(Flatten::new(middle, output, vec![0]))];
        let packed = vec![
            ("a".into(), vec![0], vec![NodeType::PMU]),
            ("b".into(), vec![1], vec![NodeType::PMU]),
        ];
        let (_, connections) = extract_problem(&nodes, &packed);
        assert_eq!(connections[0].weight, 1);
        assert_eq!(connections[0].traffic_volume, 32);
    }

    #[test]
    fn chiplet_cooptimization_entrypoints_preserve_fixed_hardware_and_ownership() {
        let p = problem(4);
        let config = AnnealConfig {
            max_seconds: 0.0,
            ..Default::default()
        };
        let result = anneal_co_optimize(&p, &config);
        assert!(legal(&p, &result.placement.state, true));
        assert_eq!(result.final_fabric.grid, p.fabric.grid);
        let multi = multi_program_co_optimize(&p.fabric, &[p.clone()], &config);
        assert!(legal(&p, &multi.states[0], true));
        assert_eq!(multi.final_fabric.grid, p.fabric.grid);
    }

    #[test]
    fn balanced_objective_is_invariant_to_uniform_volume_scaling() {
        let mut p = problem(2);
        p.connections = vec![Connection {
            src: 0,
            dst: 2,
            weight: 1,
            traffic_volume: 32,
        }];
        let mut s = PlacementState::new();
        s.place(0, 0, 1);
        s.place(1, 1, 1);
        s.place(2, 0, 4);
        s.place(3, 1, 4);
        assert!(legal(&p, &s, true));
        let score = compute_cost(&p, &s).0 + balanced_adjustment(&p, &s, 32.0);
        assert_eq!(score, 120.0); // 3 wire hops*5 + 1 chip hop*5 + side load^2*100.
        p.connections[0].traffic_volume = 320;
        assert_eq!(
            compute_cost(&p, &s).0 + balanced_adjustment(&p, &s, 320.0),
            score
        );
    }

    #[test]
    fn shared_side_sums_distinct_lanes_but_separates_directions() {
        let mut p = problem(2);
        let mut s = PlacementState::new();
        s.place(0, 0, 1);
        s.place(1, 1, 1);
        s.place(2, 0, 4);
        s.place(3, 1, 4);
        p.connections = vec![
            Connection {
                src: 0,
                dst: 2,
                weight: 1,
                traffic_volume: 3,
            },
            Connection {
                src: 1,
                dst: 3,
                weight: 1,
                traffic_volume: 5,
            },
            Connection {
                src: 2,
                dst: 0,
                weight: 1,
                traffic_volume: 7,
            },
        ];
        assert_eq!(peak_side_volume(&p, &s), 8.0);
    }

    #[test]
    fn chiplet_legality_respects_shared_blocked_contexts() {
        let mut p = problem(1);
        p.groups[1].tile_type = TileType::IO;
        p.group_context = HashMap::from([(0, 0), (1, 2)]);
        p.blocked_contexts = HashMap::from([(0, HashSet::from([1])), (1, HashSet::from([1]))]);
        let mut state = PlacementState::new();
        state.place(0, 0, 1);
        state.place(1, 0, 1);
        assert!(!legal(&p, &state, true));
    }
}
