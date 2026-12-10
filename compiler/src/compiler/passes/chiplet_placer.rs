#[path = "chiplet_placer/parallel_local.rs"]
mod parallel_local;
use super::*;
use crate::compiler::graph::nodes::ChipletPlacement;
use rand::seq::SliceRandom;

const DEFAULT_ANNEAL_MODE: &str = "physical_reheat";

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
        let others: Vec<_> = state
            .groups_at(pos.0, pos.1)
            .iter()
            .copied()
            .filter(|&g| g != group.id)
            .collect();
        if problem.group_context.is_empty() {
            if !others.is_empty() {
                return false;
            }
        } else {
            let ctx = problem.group_context.get(&group.id).copied().unwrap_or(0);
            let mut needed = problem
                .blocked_contexts
                .get(&group.id)
                .cloned()
                .unwrap_or_default();
            needed.insert(ctx);
            if others.iter().any(|other| {
                needed.contains(&problem.group_context.get(other).copied().unwrap_or(0))
                    || problem
                        .blocked_contexts
                        .get(other)
                        .is_some_and(|blocked| !needed.is_disjoint(blocked))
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
    let mut state = PlacementState::new();
    for unit in ordered {
        let owners: Vec<_> = unit.iter().filter_map(|id| info[id].chiplet_placement).collect();
        let mut candidates = problem.fabric.tiles_of_type(info[&unit[0]].tile_type);
        candidates.shuffle(rng);
        // Prefer empty sites, but permit legal context reuse when necessary.
        candidates.sort_by_key(|&(r,c)| !state.groups_at(r,c).is_empty());
        let mut placed = false;
        for (r,c) in candidates {
            let chip = problem.fabric.chiplet_at((r,c));
            if owners.iter().any(|owner| {
                !feasible[owner].contains(&chip)
                    || bindings.get(owner).is_some_and(|bound| *bound != chip)
                    || bindings.iter().any(|(other, bound)|
                        other.domain == owner.domain && other.shard != owner.shard && *bound == chip)
            }) { continue; }
            for &id in &unit { state.place(id,r,c); }
            if legal(problem,&state,false) {
                for owner in &owners { bindings.insert(*owner,chip); }
                placed = true;
                break;
            }
            for &id in &unit { state.remove(id); }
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
                    let mut candidate = seeded.clone();
                    candidate.fabric.chiplets.as_mut().unwrap().bindings.extend(placements);
                    // Validate placement of ALL domains, not just the newly pinned domain.
                    // Keep earlier successful grids if a later grid cannot be accommodated.
                    if let Some(state) = greedy_initial(&candidate, units, rng) {
                        seeded = candidate;
                        accepted_state = Some(state);
                        seeded_domains += 1;
                        break 'orientations;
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
    for ((owner, ctx, ty), need) in demand {
        let available = problem.fabric.tiles_of_type(ty);
        let capacity = if let Some(owner) = owner {
            let mut per_chip = HashMap::new();
            for pos in available {
                *per_chip.entry(problem.fabric.chiplet_at(pos)).or_insert(0) += 1;
            }
            // Earlier phases may pin this owner to a chiplet whose live
            // buffers occupy sites. A free site on another chiplet cannot
            // satisfy that bound owner's demand; reject before MRV search.
            if let Some(bound) = problem.fabric.chiplets.as_ref().and_then(|t|t.bindings.get(&owner)) {
                per_chip.get(bound).copied().unwrap_or(0)
            } else {
                per_chip.values().copied().max().unwrap_or(0)
            }
        } else {
            available.len()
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
    let aa = state.groups_at(a.0, a.1).to_vec();
    let bb = state.groups_at(b.0, b.1).to_vec();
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
    movable: Vec<usize>,
    chips: Vec<(usize, usize)>,
    grids: Vec<RegularGrid>,
}

impl MoveSpace {
    fn grid_propose(&self, p: &PlacementProblem, s: &mut PlacementState,
                    rng: &mut dyn rand::RngCore) -> bool {
        let Some(&grid) = self.grids.choose(rng) else { return false; };
        let Some(t) = &p.fabric.chiplets else { return false; };
        let orientations: Vec<_> = (0..8).filter(|&o| grid.fits(p, o, (0, 0))).collect();
        let Some(&orientation) = orientations.choose(rng) else { return false; };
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
            for r in 0..t.local_height {
                for c in 0..t.local_width {
                    swap_positions(
                        s,
                        (
                            chips[0].0 * t.local_height + r,
                            chips[0].1 * t.local_width + c,
                        ),
                        (
                            chips[1].0 * t.local_height + r,
                            chips[1].1 * t.local_width + c,
                        ),
                    );
                }
            }
        } else if let Some(&g) = self.movable.choose(rng) {
            let a = s.pos[&g];
            let chip = p.fabric.chiplet_at(a);
            let unowned = p
                .groups
                .iter()
                .find(|v| v.id == g)
                .unwrap()
                .chiplet_placement
                .is_none();
            let global = p.fabric.tiles_of_type(p.fabric.tile_type_at(a.0, a.1));
            let sites = if unowned {
                &global
            } else {
                &self.local[&(chip.0, chip.1, p.fabric.tile_type_at(a.0, a.1))]
            };
            let candidates: Vec<_> = sites.iter().copied().filter(|&b| b != a).collect();
            if let Some(&b) = candidates.choose(rng) {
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
        let Some(t) = p.fabric.chiplets.as_ref() else {
            return false;
        };
        let edges: Vec<_> = p
            .connections
            .iter()
            .filter(|e| p.fabric.chiplet_at(s.pos[&e.src]) != p.fabric.chiplet_at(s.pos[&e.dst]))
            .collect();
        let Some(e) = edges.choose(rng) else {
            return false;
        };
        let (src, dst) = if rng.gen_bool(0.5) {
            (e.src, e.dst)
        } else {
            (e.dst, e.src)
        };
        let a = p.fabric.chiplet_at(s.pos[&src]);
        let b = p.fabric.chiplet_at(s.pos[&dst]);
        let distance = |c: (usize, usize)| c.0.abs_diff(b.0) + c.1.abs_diff(b.1);
        let targets: Vec<_> = self
            .chips
            .iter()
            .copied()
            .filter(|&c| c != b && distance(c) < distance(a))
            .collect();
        let Some(&target) = targets.choose(rng) else {
            return false;
        };
        for r in 0..t.local_height {
            for c in 0..t.local_width {
                swap_positions(
                    s,
                    (a.0 * t.local_height + r, a.1 * t.local_width + c),
                    (target.0 * t.local_height + r, target.1 * t.local_width + c),
                );
            }
        }
        true
    }

    /// Bounded local descent makes a macro move and its internal rearrangement
    /// one proposal. Check the full legality rules for every internal swap.
    /// This is heuristic optimization, not a detailed-balance sampler.
    fn polish(&self, p: &PlacementProblem, s: &mut PlacementState, chips: &[(usize, usize)]) {
        let objective = PhysicalObjective::new(p);
        let mut cache = IncrementalCost::new(p, s);
        let mut score = objective.evaluate(&cache);
        let mut sets: Vec<_> = self
            .local
            .iter()
            .filter(|(k, _)| chips.contains(&(k.0, k.1)))
            .map(|(_, v)| v)
            .collect();
        sets.sort_by_key(|v| v[0]);
        for _ in 0..2 {
            let mut improved = false;
            for locs in &sets {
                for i in 0..locs.len() {
                    for j in i + 1..locs.len() {
                        let mut next = s.clone();
                        swap_positions(&mut next, locs[i], locs[j]);
                        if next.pos == s.pos || !legal(p, &next, true) {
                            continue;
                        }
                        cache.transition(p, s, &next);
                        let candidate_score = objective.evaluate(&cache);
                        if candidate_score < score {
                            *s = next;
                            score = candidate_score;
                            improved = true;
                        } else {
                            cache.transition(p, &next, s);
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
        for r in 0..p.fabric.rows() {
            for c in 0..p.fabric.cols() {
                let chip = p.fabric.chiplet_at((r, c));
                local
                    .entry((chip.0, chip.1, p.fabric.tile_type_at(r, c)))
                    .or_default()
                    .push((r, c));
            }
        }
        let movable = p
            .groups
            .iter()
            .filter(|g| {
                g.chiplet_placement.is_none()
                    || local.iter().any(|(k, v)| k.2 == g.tile_type && v.len() > 1)
            })
            .map(|g| g.id)
            .collect();
        let mut chips: Vec<_> = local.keys().map(|k| (k.0, k.1)).collect();
        chips.sort_unstable();
        chips.dedup();
        Self {
            local,
            movable,
            chips,
            grids: regular_grids(p),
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
                for r in 0..t.local_height {
                    for c in 0..t.local_width {
                        swap_positions(
                            s,
                            (
                                chips[0].0 * t.local_height + r,
                                chips[0].1 * t.local_width + c,
                            ),
                            (
                                chips[i].0 * t.local_height + r,
                                chips[i].1 * t.local_width + c,
                            ),
                        );
                    }
                }
            }
            true
        } else if let Some(&g) = self.movable.choose(rng) {
            let a = s.pos[&g];
            let chip = p.fabric.chiplet_at(a);
            let locs = &self.local[&(chip.0, chip.1, p.fabric.tile_type_at(a.0, a.1))];
            let candidates: Vec<_> = locs.iter().copied().filter(|&b| b != a).collect();
            if let Some(&b) = candidates.choose(rng) {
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
struct IncrementalCost {
    maps: Vec<CongestionMap>,
    wl: Vec<u32>,
    clusters: Vec<Vec<usize>>,
    incident: HashMap<usize, Vec<usize>>,
    traffic: f64,
}
impl IncrementalCost {
    fn new(p: &PlacementProblem, s: &PlacementState) -> Self {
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
        let mut incident: HashMap<usize, Vec<usize>> = HashMap::new();
        for (i, e) in p.connections.iter().enumerate() {
            incident.entry(e.src).or_default().push(i);
            incident.entry(e.dst).or_default().push(i);
        }
        let mut result = Self {
            maps: vec![CongestionMap::for_fabric(&p.fabric); p.num_clusters().max(1)],
            wl: vec![0; p.num_clusters().max(1)],
            clusters,
            incident,
            traffic: traffic_cost(p, s),
        };
        route_conns_clustered(
            &mut result.maps,
            &mut result.wl,
            &(0..p.connections.len()).collect::<Vec<_>>(),
            &result.clusters,
            &p.connections,
            s,
        );
        result
    }
    fn transition(&mut self, p: &PlacementProblem, old: &PlacementState, new: &PlacementState) {
        let mut affected = Vec::new();
        for (&g, &pos) in &new.pos {
            if old.pos.get(&g) != Some(&pos) {
                if let Some(edges) = self.incident.get(&g) {
                    affected.extend(edges);
                }
            }
        }
        affected.sort_unstable();
        affected.dedup();
        unroute_conns_clustered(
            &mut self.maps,
            &mut self.wl,
            &affected,
            &self.clusters,
            &p.connections,
            old,
        );
        route_conns_clustered(
            &mut self.maps,
            &mut self.wl,
            &affected,
            &self.clusters,
            &p.connections,
            new,
        );
        if let Some(t) = &p.fabric.chiplets {
            for i in affected {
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

/// Abstract chiplet-link overlap, independent of internal tile offsets. This
/// is a coarse placement proxy, not a shared-bandwidth or runtime rate model.
fn coarse_score(p: &PlacementProblem, s: &PlacementState) -> (u64, u64, u64) {
    let owned: HashSet<_> = p
        .groups
        .iter()
        .filter(|g| g.chiplet_placement.is_some())
        .map(|g| g.id)
        .collect();
    let mut peak = 0;
    let mut overlap = 0;
    let mut wire = 0;
    for edges in p.connections_per_cluster() {
        let mut map = CongestionMap::new();
        for e in edges {
            if p.fabric.chiplets.as_ref().is_none_or(|t|t.comm_offset.is_none()) && (!owned.contains(&e.src) || !owned.contains(&e.dst)) {
                continue;
            }
            let a = p.fabric.chiplet_at(s.pos[&e.src]);
            let b = p.fabric.chiplet_at(s.pos[&e.dst]);
            map.route(a.0, a.1, b.0, b.1, e.weight);
            wire += (a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as u64 * e.weight as u64;
        }
        peak = peak.max(map.max_congestion() as u64);
        overlap += map.total_congestion() as u64;
    }
    (peak, overlap, wire)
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
        .unwrap_or(50);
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
        let score = |s: &PlacementState| {
            if coarse {
                coarse_score(p, s)
            } else {
                physical_score(s)
            }
        };
        let mut cache = IncrementalCost::new(p, &state);
        let mut current = score(&state);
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
        let mut deltas = Vec::new();
        if stage_budgets[stage] > 0 && !p.groups.is_empty() {
            for _ in 0..64 {
                let mut trial = state.clone();
                moves.stage_propose(p, &mut trial, rng, coarse);
                if legal(p, &trial, true) && anchors_unchanged(config, &trial) {
                    let trial_score = score(&trial);
                    let delta = stage_energy(trial_score, coarse, objective.score(trial_score))
                        - stage_energy(current, coarse, objective.score(current));
                    if delta > 0.0 {
                        deltas.push(delta);
                    }
                }
            }
        }
        let hot = if deltas.is_empty() {
            10.0
        } else {
            deltas.iter().sum::<f64>() / deltas.len() as f64 / -0.8f64.ln()
        };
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
                cache = IncrementalCost::new(p, &state);
                epoch = next_epoch;
            }
            if reheated || (iter-stage_start) % 100 == 0 {
                trace(if reheated {"reheat"} else {"sample"}, iter, epoch, temperature, current, best);
            }
            let mut candidate = state.clone();
            moves.stage_propose(p, &mut candidate, rng, coarse);
            iter += 1;
            if !coarse
                && frozen
                    .iter()
                    .any(|(g, chip)| *chip != p.fabric.chiplet_at(candidate.pos[g]))
            {
                continue;
            }
            if candidate.pos == state.pos || !legal(p, &candidate, true) || !anchors_unchanged(config, &candidate) {
                continue;
            }
            let trial = if coarse {
                coarse_score(p, &candidate)
            } else {
                cache.transition(p, &state, &candidate);
                objective.evaluate(&cache)
            };
            let delta = stage_energy(trial, coarse, objective.score(trial))
                - stage_energy(current, coarse, objective.score(current));
            if trial <= current || rng.gen::<f64>() < (-delta / temperature).exp() {
                state = candidate;
                current = trial;
                if trial < best {
                    best = trial;
                    best_state = state.clone();
                    trace("improvement", iter, epoch, temperature, current, best);
                }
            } else if !coarse {
                cache.transition(p, &candidate, &state);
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
    if std::env::var("HWSIM_CHIPLET_ANNEAL_MODE").as_deref() == Ok("two_stage") {
        return two_stage(problem, config, state, &mut *rng);
    }
    let initial_state = state.clone();
    let initial_cost = compute_cost(problem, &state).0;
    let mut current_cost = initial_cost;
    let mut best_state = state.clone();
    let mut history = vec![(0, current_cost)];
    let start = std::time::Instant::now();
    let mode = std::env::var("HWSIM_CHIPLET_ANNEAL_MODE").unwrap_or(DEFAULT_ANNEAL_MODE.into());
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
    current_cost = full_score(&state);
    let mut best_cost = current_cost;
    history[0].1 = current_cost;
    let incremental = mode == "incremental" || shared || mode == "balanced" || physical;
    let mut t_init = (current_cost * 0.1).max(10.0);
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
            let mut trial = state.clone();
            moves.propose(problem, &mut trial, &mut *rng);
            if legal(problem, &trial, true) {
                let delta = full_score(&trial) - current_cost;
                if delta > 0.0 {
                    deltas.push(delta);
                }
            }
        }
        if !deltas.is_empty() {
            t_init =
                (deltas.iter().sum::<f64>() / deltas.len() as f64 / -0.8f64.ln()).max(config.t_min);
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
                cache = IncrementalCost::new(problem, &state);
                current_cost = best_cost;
                epoch = next_epoch;
            }
            temperature
        } else {
            t_init * (config.t_min / t_init).powf(fraction)
        };
        let mut candidate = state.clone();
        if compound && rng.gen_bool(0.2) {
            if !moves.guided(problem, &mut candidate, &mut *rng) {
                moves.propose(problem, &mut candidate, &mut *rng);
            }
            if legal(problem, &candidate, true) && anchors_unchanged(config,&candidate) {
                let mut touched: Vec<_> = problem
                    .groups
                    .iter()
                    .filter(|g| state.pos[&g.id] != candidate.pos[&g.id])
                    .flat_map(|g| {
                        [
                            problem.fabric.chiplet_at(state.pos[&g.id]),
                            problem.fabric.chiplet_at(candidate.pos[&g.id]),
                        ]
                    })
                    .collect();
                touched.sort_unstable();
                touched.dedup();
                moves.polish(problem, &mut candidate, &touched);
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
        if candidate.pos == state.pos {
            noops += 1;
        }
        if !legal(problem, &candidate, true) || !anchors_unchanged(config,&candidate) {
            continue;
        }
        valid += 1;
        let cost = if incremental {
            cache.transition(problem, &state, &candidate);
            if physical {
                objective.score(objective.evaluate(&cache))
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
                objective.evaluate(&cache) < best_physical
            } else {
                cost < best_cost
            } {
                best_cost = cost;
                best_physical = objective.evaluate(&cache);
                best_state = state.clone();
            }
        } else if incremental {
            cache.transition(problem, &candidate, &state);
        }
        if iter % 1000 == 0 {
            history.push((iter, current_cost));
        }
    }
    assert!(
        legal(problem, &best_state, true),
        "final chiplet placement violates constraints"
    );
    let (_, breakdown) = compute_cost(problem, &best_state);
    let cost = full_score(&best_state);
    let initial_cost = full_score(&initial_state);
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
        total_wirelength: breakdown.total_wirelength,
        total_congestion: breakdown.total_congestion,
        max_congestion: breakdown.max_congestion,
        congested_links: breakdown.congested_links,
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
        let fabric = crate::compiler::passes::fabric::chiplet_fabric(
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
            fabric: crate::compiler::passes::fabric::chiplet_fabric(2, 2, 1, 5.0),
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
        let nodes = crate::simple_step_perf_parser::prepare_graph_for_packing(&path);
        assert!(!nodes.is_empty());
        assert!(nodes.iter().all(|n| n.get_meta().chiplet_placement
            .is_some_and(|o| o.domain == 9 && (o.grid_rows, o.grid_cols) == (2, 3))));
        // The 4-way downtiler needs additional IO at the owned output reassembly.
        let fabric = crate::compiler::passes::fabric::chiplet_fabric(3, 2, 6, 5.0);
        let packed = crate::compiler::passes::packed_packing::annealer::pack(
            &nodes, &fabric, &[], &crate::compiler::passes::packed_packing::annealer::PackingConfig {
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
        p.fabric = crate::compiler::passes::fabric::chiplet_fabric(8, 8, 1, 5.0);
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
        p.fabric = crate::compiler::passes::fabric::chiplet_fabric(3, 3, 1, 5.0);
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
        p.fabric = crate::compiler::passes::fabric::chiplet_fabric(4, 2, 1, 5.0);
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
        p.fabric = crate::compiler::passes::fabric::chiplet_fabric(8,8,4,5.0);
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
        p.fabric=crate::compiler::passes::fabric::chiplet_fabric(2,1,1,5.0);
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
        p.fabric=crate::compiler::passes::fabric::chiplet_fabric(2,1,2,5.0);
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
