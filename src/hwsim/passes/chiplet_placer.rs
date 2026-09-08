use super::*;
use crate::hwsim::graph::nodes::ChipletPlacement;
use rand::seq::SliceRandom;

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
fn legal(problem: &PlacementProblem, state: &PlacementState, complete: bool) -> bool {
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
        let capacity = if owner.is_some() {
            let mut per_chip = HashMap::new();
            for pos in available {
                *per_chip.entry(problem.fabric.chiplet_at(pos)).or_insert(0) += 1;
            }
            per_chip.values().copied().max().unwrap_or(0)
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
fn swap_positions(state: &mut PlacementState, a: (usize, usize), b: (usize, usize)) {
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

pub(super) fn anneal(problem: &PlacementProblem, config: &AnnealConfig) -> PlacementResult {
    let mut rng = placer_rng();
    let mut state = initial(problem, &mut *rng);
    assert!(legal(problem, &state, true));
    let initial_state = state.clone();
    let initial_cost = compute_cost(problem, &state).0;
    let mut current_cost = initial_cost;
    let mut best_state = state.clone();
    let mut best_cost = current_cost;
    let mut history = vec![(0, current_cost)];
    let start = std::time::Instant::now();
    let iterations = std::env::var("HWSIM_ANNEAL_ITERS").ok().map(|v| {
        v.parse::<usize>()
            .expect("HWSIM_ANNEAL_ITERS must be an integer")
    });
    let mut iter = 0;
    while !problem.groups.is_empty()
        && iterations.map_or_else(
            || start.elapsed().as_secs_f64() < config.max_seconds,
            |n| iter < n,
        )
    {
        let fraction = iterations.map_or_else(
            || start.elapsed().as_secs_f64() / config.max_seconds,
            |n| iter as f64 / n as f64,
        );
        let temperature = (initial_cost * 0.1).max(10.0)
            * (config.t_min / (initial_cost * 0.1).max(10.0)).powf(fraction);
        let mut candidate = state.clone();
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
        iter += 1;
        if !legal(problem, &candidate, true) {
            continue;
        }
        let cost = compute_cost(problem, &candidate).0;
        let delta = cost - current_cost;
        if delta <= 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
            state = candidate;
            current_cost = cost;
            if cost < best_cost {
                best_cost = cost;
                best_state = state.clone();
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
    let (cost, breakdown) = compute_cost(problem, &best_state);
    history.push((iter, cost));
    println!("Chiplet constrained annealing: {iter} proposals, initial cost {initial_cost:.1}, final {cost:.1}");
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
    use crate::hwsim::graph::nodes::ChipletPlacement;

    fn problem(shards: u32) -> PlacementProblem {
        let groups: Vec<_> = (0..shards)
            .flat_map(|shard| {
                [TileType::IO, TileType::MMU]
                    .into_iter()
                    .enumerate()
                    .map(move |(i, ty)| GroupInfo {
                        id: shard as usize * 2 + i,
                        tile_type: ty,
                        chiplet_placement: Some(ChipletPlacement { domain: 0, shard }),
                    })
            })
            .collect();
        PlacementProblem {
            fabric: crate::hwsim::passes::fabric::chiplet_fabric(2, 2, 1, 5.0),
            cluster_membership: single_cluster(&groups),
            groups,
            connections: vec![],
            co_location_sets: vec![],
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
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
                shard: 0,
            }),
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
                shard: 0,
            },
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
        use crate::hwsim::graph::{nodes::Flatten, tile::SymTileDim};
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
