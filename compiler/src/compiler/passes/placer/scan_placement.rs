//! Placement of loop-carried scan dependencies.
use super::*;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ScanRecurrence {
    pub select_node: usize,
    pub contexts: usize,
    /// Measured feedback data tiles per decode (terminal End excluded).
    pub feedback_tiles: Option<u64>,
    pub edges: Vec<(usize, usize)>,
    /// Topological operator dependencies: (predecessor, route edge index).
    /// usize::MAX denotes an internal packed edge. Last entry is feedback return.
    pub dag: Vec<Vec<(usize, usize)>>,
}

impl ScanRecurrence {
    fn target_round_cycles(&self, step_cycles: f64) -> f64 {
        self.feedback_tiles.filter(|&n| n > 0)
            .map(|n| self.contexts.max(1) as f64 * step_cycles / n as f64)
            .unwrap_or(self.contexts.max(1) as f64)
    }

    fn critical_latency(&self, edge_latency: &[f64]) -> f64 {
        let mut longest = Vec::new();
        self.critical_latency_into(edge_latency, &mut longest)
    }

    fn critical_latency_into(&self, edge_latency: &[f64], longest: &mut Vec<f64>) -> f64 {
        longest.clear();
        longest.resize(self.dag.len(), 0.0_f64);
        for (i, incoming) in self.dag.iter().enumerate() {
            for &(predecessor, route) in incoming {
                assert!(
                    predecessor < i,
                    "recurrence dependencies must be topological"
                );
                let latency = if route == usize::MAX {
                    0.0
                } else {
                    edge_latency[route]
                };
                longest[i] = longest[i].max(longest[predecessor] + latency);
            }
        }
        longest.last().copied().unwrap_or(0.0)
    }

    /// Include every represented vertex, including fixed handoff anchors.
    /// Movability is controlled separately by fixed_positions.
    pub fn remap(&self, groups: &HashMap<usize, usize>) -> Option<Self> {
        let edges = self
            .edges
            .iter()
            .map(|(a, b)| Some((*groups.get(a)?, *groups.get(b)?)))
            .collect::<Option<Vec<_>>>()?;
        Some(Self {
            select_node: self.select_node,
            contexts: self.contexts,
            feedback_tiles: self.feedback_tiles,
            edges,
            dag: self.dag.clone(),
        })
    }
}

pub fn apply_scan_refinement(
    problem: &PlacementProblem,
    recurrences: &[ScanRecurrence],
    result: &mut PlacementResult,
    config: &AnnealConfig,
) {
    let budget = std::env::var("HWSIM_SCAN_PLACEMENT_ITERS")
        .map(|v| v.parse::<usize>().expect("HWSIM_SCAN_PLACEMENT_ITERS must be an integer"))
        .unwrap_or_else(|_| iteration_budget(config)).min(60_000);
    // An ablation switch for reproducing old placement on exactly the same IR.
    if budget == 0
        || recurrences.is_empty()
        || std::env::var("HWSIM_SCAN_PLACEMENT").as_deref() == Ok("0")
    {
        return;
    }
    let mut actual = problem.clone();
    if let Some(fabric) = &result.final_fabric {
        actual.fabric = fabric.clone();
    }
    let trace_weighted = std::env::var_os("HWSIM_PLACER_TRACE_VOLUMES").is_some();
    if trace_weighted {
        actual = volume_weighted_problem(&actual).expect("invalid trace-volume objective");
    }
    // Fixed/carry sites remain anchors, including native groups held for later phases.
    let frozen: HashSet<_> = config.fixed_positions.keys().copied().collect();
    let before = result.state.clone();
    let mut by_chip = std::collections::BTreeMap::<_, Vec<ScanRecurrence>>::new();
    for r in recurrences {
        let chip = actual.fabric.chiplet_at(before.pos[&r.edges[0].0]);
        if r.edges.iter().flat_map(|&(a,b)| [a,b]).all(|g|
            actual.fabric.chiplet_at(before.pos[&g]) == chip) {
            by_chip.entry(chip).or_default().push(r.clone());
        }
    }
    if actual.fabric.chiplets.is_none() {
        let scale=if trace_weighted { actual.connections.iter().map(|e|e.weight).max().unwrap_or(1).max(1) as f64 } else {1.0};
        let peak=if trace_weighted {Some(compute_cost(&actual,&before).1.max_congestion)} else {None};
        let mut movable = actual.clone();
        movable.groups.retain(|g| !frozen.contains(&g.id));
        for &id in &frozen { let (r,c)=before.pos[&id]; movable.fabric.grid[r][c]=TileType::Reserved; }
        result.state=refine_scan_placement_scaled(&movable,recurrences,&before,budget,scale,peak);
        by_chip.clear();
    }
    let measured_env = std::env::var_os("HWSIM_SCAN_TRAFFIC").is_some();
    if measured_env && !trace_weighted && by_chip.len() > 1 {
        use rayon::prelude::*;
        let chip_entries: Vec<_> = by_chip.into_iter().collect();
        let outcomes: Vec<_> = chip_entries
            .into_par_iter()
            .map(|(chip, scans)| {
                let mut fabric = actual.fabric.clone();
                for &id in &frozen {
                    if let Some(&(r, c)) = before.pos.get(&id) {
                        fabric.grid[r][c] = TileType::Reserved;
                    }
                }
                let groups: Vec<GroupInfo> = actual
                    .groups
                    .iter()
                    .filter(|g| {
                        actual.fabric.chiplet_at(before.pos[&g.id]) == chip
                            && !frozen.contains(&g.id)
                    })
                    .cloned()
                    .collect();
                let ids: HashSet<_> = groups.iter().map(|g| g.id).collect();
                let connections: Vec<Connection> = actual
                    .connections
                    .iter()
                    .filter(|e| {
                        actual.fabric.chiplet_at(before.pos[&e.src]) == chip
                            || actual.fabric.chiplet_at(before.pos[&e.dst]) == chip
                    })
                    .cloned()
                    .collect();
                let mut needed = ids.clone();
                for scan in &scans {
                    for &(a, b) in &scan.edges {
                        needed.insert(a);
                        needed.insert(b);
                    }
                }
                for e in &connections {
                    needed.insert(e.src);
                    needed.insert(e.dst);
                }
                let local = PlacementProblem {
                    fabric,
                    groups,
                    connections,
                    cluster_membership: actual.cluster_membership.clone(),
                    co_location_sets: actual.co_location_sets.clone(),
                    group_context: actual.group_context.clone(),
                    blocked_contexts: actual.blocked_contexts.clone(),
                };
                let mut state = PlacementState::new();
                for id in needed {
                    let p = before.pos[&id];
                    state.place(id, p.0, p.1);
                }
                let refined = refine_scan_placement_scaled(&local, &scans, &state, budget, 1.0, None);
                (chip, scans.len(), ids, refined)
            })
            .collect();
        let mut next = PlacementState::new();
        let mut merged_pos = result.state.pos.clone();
        for (chip, scan_count, ids, refined) in outcomes {
            for id in ids {
                merged_pos.insert(id, refined.pos[&id]);
            }
            eprintln!("Scan placement: chiplet {:?}, {} recurrences, {} proposals", chip, scan_count, budget);
        }
        for (id, p) in merged_pos {
            next.place(id, p.0, p.1);
        }
        result.state = next;
    } else {
        for (chip, scans) in by_chip {
            let mut fabric = actual.fabric.clone();
            for &id in &frozen { if let Some(&(r,c))=before.pos.get(&id) { fabric.grid[r][c]=TileType::Reserved; } }
            let groups: Vec<GroupInfo> = actual.groups.iter()
                .filter(|g| actual.fabric.chiplet_at(before.pos[&g.id]) == chip && !frozen.contains(&g.id))
                .cloned().collect();
            let ids: HashSet<_> = groups.iter().map(|g|g.id).collect();
            // Include fixed-to-fixed traffic too: it still occupies directed links.
            let connections: Vec<Connection> = actual.connections.iter()
                .filter(|e| actual.fabric.chiplet_at(before.pos[&e.src]) == chip
                    || actual.fabric.chiplet_at(before.pos[&e.dst]) == chip)
                .cloned().collect();
            let mut needed = ids.clone();
            for scan in &scans { for &(a,b) in &scan.edges { needed.insert(a); needed.insert(b); } }
            for e in &connections { needed.insert(e.src); needed.insert(e.dst); }
            let local = PlacementProblem {
                fabric,
                groups,
                connections,
                cluster_membership: actual.cluster_membership.clone(),
                co_location_sets: actual.co_location_sets.clone(),
                group_context: actual.group_context.clone(),
                blocked_contexts: actual.blocked_contexts.clone(),
            };
            // External endpoints are anchors, never proposal targets.
            let mut state = PlacementState::new();
            for id in needed { let p=result.state.pos[&id]; state.place(id,p.0,p.1); }
            let scale = if trace_weighted { local.connections.iter().map(|e|e.weight).max().unwrap_or(1).max(1) as f64 } else { 1.0 };
            let peak = if trace_weighted { Some(compute_cost(&local,&state).1.max_congestion) } else { None };
            let refined = refine_scan_placement_scaled(&local,&scans,&state,budget,scale,peak);
            // Rebuild occupancy atomically after the local permutation.
            let mut next = PlacementState::new();
            for (&id,&p) in &result.state.pos {
                let p=if ids.contains(&id) { refined.pos[&id] } else { p };
                next.place(id,p.0,p.1);
            }
            result.state=next;
            eprintln!("Scan placement: chiplet {:?}, {} recurrences, {} proposals",chip,scans.len(),budget);
        }
    }
    let (cost, metrics) = compute_cost(&actual, &result.state);
    result.cost = cost;
    result.total_wirelength = metrics.total_wirelength;
    result.total_congestion = metrics.total_congestion;
    result.max_congestion = metrics.max_congestion;
    result.congested_links = metrics.congested_links;
    for r in recurrences {
        let hops = |s: &PlacementState| {
            r.edges
                .iter()
                .map(|(a, b)| {
                    let (a, b) = (s.pos[a], s.pos[b]);
                    a.0.abs_diff(b.0) + a.1.abs_diff(b.1)
                })
                .sum::<usize>()
        };
        println!(
            "Scan placement: node {} contexts {} route hops {} -> {}",
            r.select_node,
            r.contexts,
            hops(&before),
            hops(&result.state)
        );
    }
}

pub fn extract_scan_recurrences(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
) -> Vec<ScanRecurrence> {
    use crate::compiler::graph::nodes::Select;
    let feedback_volumes = scan_traffic::volumes(nodes, false);
    let owners: HashMap<_, _> = groups
        .iter()
        .enumerate()
        .flat_map(|(g, (_, ids, _))| ids.iter().map(move |&n| (n, g)))
        .collect();
    let producers: HashMap<_, _> = nodes
        .iter()
        .enumerate()
        .flat_map(|(n, node)| node.get_outputs().into_iter().map(move |c| (c, n)))
        .collect();
    let selects: Vec<_> = nodes
        .iter()
        .enumerate()
        .filter_map(|(n, node)| node.as_any().downcast_ref::<Select>().map(|s| (n, s)))
        .collect();
    let feedback: HashSet<_> = selects.iter().map(|(_, s)| s.feedback_input).collect();
    let mut ch_unique_consumer: HashMap<ChannelID, Option<usize>> = HashMap::new();
    for (idx, node) in nodes.iter().enumerate() {
        for ch in node.get_inputs() {
            ch_unique_consumer
                .entry(ch)
                .and_modify(|slot| {
                    if *slot != Some(idx) {
                        *slot = None;
                    }
                })
                .or_insert(Some(idx));
        }
    }
    let mut forward = vec![Vec::new(); nodes.len()];
    let mut reverse = vec![Vec::new(); nodes.len()];
    for (dst, node) in nodes.iter().enumerate() {
        for ch in node.get_inputs() {
            if !feedback.contains(&ch) {
                if let Some(&src) = producers.get(&ch) {
                    // A passthrough PMU is a data-only, self-draining FIFO.
                    // Its closed reference return is absent from physical
                    // codegen, not an additional loop-carried dependency.
                    // Match codegen's unobserved direct-loop contract; retain
                    // other cycles rather than silently linearizing them.
                    if src == dst && node.as_any()
                        .downcast_ref::<crate::compiler::graph::nodes::Bufferize>()
                        .is_some_and(|b| b.passthrough
                            && b.token_outputs == vec![ch]
                            && b.token_requests == b.token_outputs
                            && ch_unique_consumer.get(&ch).copied().flatten() == Some(dst)) {
                        continue;
                    }
                    forward[src].push(dst);
                    reverse[dst].push(src);
                }
            }
        }
    }
    fn reachable(start: usize, graph: &[Vec<usize>]) -> HashSet<usize> {
        let mut seen = HashSet::new();
        let mut pending = vec![start];
        while let Some(n) = pending.pop() {
            if seen.insert(n) {
                pending.extend(&graph[n]);
            }
        }
        seen
    }
    let mut result = Vec::new();
    for (select_node, select) in selects {
        let Some(&tail) = producers.get(&select.feedback_input) else {
            continue;
        };
        let from_select = reachable(select_node, &forward);
        if !from_select.contains(&tail) {
            continue;
        }
        let to_feedback = reachable(tail, &reverse);
        let mut edges = Vec::new();
        for &src in &from_select {
            for &dst in &forward[src] {
                if to_feedback.contains(&dst) {
                    if let (Some(&a), Some(&b)) = (owners.get(&src), owners.get(&dst)) {
                        if a != b {
                            edges.push((a, b));
                        }
                    }
                }
            }
        }
        if let (Some(&a), Some(&b)) = (owners.get(&tail), owners.get(&select_node)) {
            if a != b {
                edges.push((a, b));
            }
        }
        edges.sort_unstable();
        edges.dedup();
        if !edges.is_empty() {
            // Preserve operator dependencies: contracting to packed groups can
            // create false cycles through unrelated stages on the same tile.
            let body: HashSet<_> = from_select.intersection(&to_feedback).copied().collect();
            let mut indeg: HashMap<usize, usize> = HashMap::with_capacity(body.len());
            let mut ready: std::collections::BTreeSet<usize> = std::collections::BTreeSet::new();
            for &n in &body {
                let d = reverse[n].iter().filter(|p| body.contains(p)).count();
                indeg.insert(n, d);
                if d == 0 {
                    ready.insert(n);
                }
            }
            let mut indices = HashMap::with_capacity(body.len());
            let mut dag = Vec::with_capacity(body.len() + 1);
            while let Some(n) = ready.pop_first() {
                let incoming = reverse[n]
                    .iter()
                    .filter(|p| body.contains(p))
                    .map(|&p| {
                        let pair = (owners[&p], owners[&n]);
                        let route = if pair.0 == pair.1 {
                            usize::MAX
                        } else {
                            edges.binary_search(&pair).expect("recurrence route")
                        };
                        (indices[&p], route)
                    })
                    .collect();
                indices.insert(n, dag.len());
                dag.push(incoming);
                for &succ in &forward[n] {
                    if let Some(d) = indeg.get_mut(&succ) {
                        *d -= 1;
                        if *d == 0 {
                            ready.insert(succ);
                        }
                    }
                }
            }
            if indices.len() != body.len() {
                println!("Scan placement: node {select_node} contains another cyclic dependency; keeping its placement");
                continue;
            }
            let pair = (owners[&tail], owners[&select_node]);
            let feedback_route = if pair.0 == pair.1 {
                usize::MAX
            } else {
                edges.binary_search(&pair).expect("feedback route")
            };
            dag.push(vec![(indices[&tail], feedback_route)]);
            result.push(ScanRecurrence {
                select_node,
                contexts: select.num_contexts.max(1),
                feedback_tiles: feedback_volumes.as_ref().and_then(|v| v.get(&select.feedback_input).copied()),
                edges,
                dag,
            });
        }
    }
    result
}

/// Placement estimate, configurable for the synthesized endpoint pipeline.
/// Keep the historical defaults unless a trace-calibrated model is supplied.
/// These constants affect placement only; they do not alter hardware latency.
#[derive(Clone, Copy, Debug)]
struct ScanLatencyModel {
    edge_cycles: f64,
    loop_cycles: f64,
}

impl ScanLatencyModel {
    fn from_env() -> Self {
        fn read(name: &str, default: f64) -> f64 {
            let value = std::env::var(name).map(|s| s.parse::<f64>()
                .unwrap_or_else(|_| panic!("{name} must be a number"))).unwrap_or(default);
            assert!(value.is_finite() && value >= 0.0, "{name} must be finite and nonnegative");
            value
        }
        Self {
            edge_cycles: read("HWSIM_SCAN_EDGE_CYCLES", 2.0),
            loop_cycles: read("HWSIM_SCAN_LOOP_CYCLES", 8.0),
        }
    }

    fn latency(&self, recurrence: &ScanRecurrence, distances: &[f64]) -> f64 {
        let edges: Vec<_> = distances.iter().map(|d| self.edge_cycles + d).collect();
        self.loop_cycles + recurrence.critical_latency(&edges)
    }

    fn latency_with_bufs(
        &self,
        recurrence: &ScanRecurrence,
        distances: &[f64],
        edges_buf: &mut Vec<f64>,
        longest_buf: &mut Vec<f64>,
    ) -> f64 {
        edges_buf.clear();
        edges_buf.extend(distances.iter().map(|d| self.edge_cycles + d));
        self.loop_cycles + recurrence.critical_latency_into(edges_buf, longest_buf)
    }

    fn service_cycles(&self, recurrence: &ScanRecurrence, distances: &[f64], target_step_cycles: f64) -> f64 {
        // Convert a feedback round trip into the time to serve the measured
        // number of state updates. This is comparable to directed-link flits
        // at one flit/cycle, unlike an unscaled hop count.
        self.latency(recurrence, distances) / recurrence.target_round_cycles(target_step_cycles)
            * target_step_cycles
    }
}

fn reject_scan_candidate(old_peak: u64, new_peak: u64, old_bound: f64, new_bound: f64, service_guard: bool) -> bool {
    if !service_guard { return new_peak > old_peak; }
    new_bound > old_bound + 1e-9
        || ((new_bound - old_bound).abs() <= 1e-9 && new_peak > old_peak)
}

fn collateral_cost_from_cache(
    cache: &chiplet_placer::IncrementalCost,
    routing_scale: f64,
    volume_scale: f64,
) -> f64 {
    let (total_congestion, max_congestion) = if routing_scale == 1.0 {
        let tc = cache
            .maps
            .iter()
            .map(|m| m.total_congestion() as u64)
            .sum::<u64>() as f64;
        let mc = cache
            .maps
            .iter()
            .map(|m| m.max_congestion() as u64)
            .max()
            .unwrap_or(0) as f64;
        (tc, mc)
    } else {
        let mut tc = 0.0;
        let mut mc = 0.0_f64;
        for load in cache.maps.iter().flat_map(|m| m.usage.values()) {
            let congestion = (*load as f64 / routing_scale - 1.0).max(0.0);
            tc += congestion;
            mc = mc.max(congestion);
        }
        (tc, mc)
    };
    let total_wl = cache.wl.iter().map(|&w| w as u64).sum::<u64>() as f64;
    total_wl / routing_scale
        + 4.0 * total_congestion
        + 16.0 * max_congestion.powi(2)
        + cache.traffic / volume_scale
}

pub fn refine_scan_placement(
    problem: &PlacementProblem,
    recurrences: &[ScanRecurrence],
    initial: &PlacementState,
    budget: usize,
) -> PlacementState {
    refine_scan_placement_scaled(problem, recurrences, initial, budget, 1.0, None)
}

fn refine_scan_placement_scaled(
    problem: &PlacementProblem,
    recurrences: &[ScanRecurrence],
    initial: &PlacementState,
    budget: usize,
    routing_scale: f64,
    peak_limit: Option<u32>,
) -> PlacementState {
    if recurrences.is_empty() || budget == 0 {
        return initial.clone();
    }
    assert!(chiplet_placer::legal(problem, initial, true));
    let mut targets: Vec<_> = recurrences
        .iter()
        .flat_map(|r| r.edges.iter().flat_map(|&(a, b)| [a, b]))
        .collect();
    let measured=std::env::var_os("HWSIM_SCAN_TRAFFIC").is_some();
    if measured { targets.extend(problem.connections.iter().filter(|e|e.traffic_volume>=1024).flat_map(|e|[e.src,e.dst])); }
    targets.retain(|id| problem.groups.iter().any(|g| g.id == *id));
    targets.sort_unstable();
    targets.dedup();
    if targets.is_empty() {
        return initial.clone();
    }
    assert!(targets.iter().all(|g| initial.pos.contains_key(g)));
    let destinations: HashMap<_, _> = problem
        .groups
        .iter()
        .map(|g| (g.id, problem.fabric.tiles_of_type(g.tile_type).into_iter()
            .filter(|&p| problem.fabric.chiplets.is_none()
                || problem.fabric.chiplet_at(p) == problem.fabric.chiplet_at(initial.pos[&g.id]))
            .collect::<Vec<_>>()))
        .collect();
    let target_step_cycles = std::env::var("HWSIM_SCAN_TARGET_CYCLES")
        .map(|s| s.parse::<f64>().expect("scan target cycles")).unwrap_or(4096.0);
    assert!(target_step_cycles > 0.0 && target_step_cycles.is_finite());
    let distance =
        |a: (usize, usize), b: (usize, usize)| (a.0.abs_diff(b.0) + a.1.abs_diff(b.1)) as f64;
    let latency_model = ScanLatencyModel::from_env();
    let target_rounds: Vec<f64> = recurrences
        .iter()
        .map(|r| r.target_round_cycles(target_step_cycles))
        .collect();
    let volume_scale = problem
        .connections
        .iter()
        .map(|e| e.traffic_volume)
        .max()
        .unwrap_or(1)
        .max(1) as f64;
    let has_chiplets = problem.fabric.chiplets.is_some();
    let mut dist_buf: Vec<f64> = Vec::new();
    let mut edge_buf: Vec<f64> = Vec::new();
    let mut longest_buf: Vec<f64> = Vec::new();
    let eval_phase1 = |s: &PlacementState,
                       tcache: Option<&scan_traffic::ScanTrafficCache>,
                       rcache: Option<&chiplet_placer::IncrementalCost>,
                       dist_buf: &mut Vec<f64>,
                       edge_buf: &mut Vec<f64>,
                       longest_buf: &mut Vec<f64>| {
        let mut sum = 0.0;
        let mut worst: f64 = 0.0;
        for (ri, r) in recurrences.iter().enumerate() {
            // Fixed endpoint overhead plus route length. The boundary penalty
            // models additional registered chiplet crossings, not traffic volume.
            dist_buf.clear();
            for &(a, b) in &r.edges {
                let (a, b) = (s.pos[&a], s.pos[&b]);
                let boundary = if has_chiplets {
                    distance(problem.fabric.chiplet_at(a), problem.fabric.chiplet_at(b))
                } else {
                    0.0
                };
                dist_buf.push(distance(a, b) + 3.0 * boundary);
            }
            let latency = latency_model.latency_with_bufs(r, dist_buf, edge_buf, longest_buf);
            let interval = latency / target_rounds[ri];
            worst = worst.max(interval);
            sum += interval;
        }
        if measured {
            let (peak, scan, energy) = tcache.unwrap().score();
            // Demand is measured tiles per decode, not observed rate after
            // throttling. Dominant term minimizes service time at one tile/CC.
            peak as f64 / 4096.0 * 1_000_000.0
                + scan as f64 / 4096.0 * 100_000.0
                + energy as f64 / (4096.0 * 4096.0) * 100.0
                + 10.0 * worst
                + sum
        } else {
            1000.0 * worst
                + 100.0 * sum
                + collateral_cost_from_cache(rcache.unwrap(), routing_scale, volume_scale)
        }
    };
    let mut rng = placer_rng();
    let mut best = initial.clone();
    let init_tcache = measured.then(|| scan_traffic::ScanTrafficCache::new(problem, &best, recurrences));
    let init_rcache = (!measured || peak_limit.is_some())
        .then(|| chiplet_placer::IncrementalCost::new(problem, &best));
    let mut best_score = eval_phase1(
        &best,
        init_tcache.as_ref(),
        init_rcache.as_ref(),
        &mut dist_buf,
        &mut edge_buf,
        &mut longest_buf,
    );
    drop(init_tcache);
    let mut rcache = init_rcache;
    for round in 0..3 {
        let round_budget = budget / 3 + usize::from(round < budget % 3);
        let mut current = best.clone();
        let mut current_score = best_score;
        let mut tcache =
            measured.then(|| scan_traffic::ScanTrafficCache::new(problem, &current, recurrences));
        if round > 0 {
            if let Some(rc) = rcache.as_mut() {
                rc.reset_state(problem, &current);
            }
        }
        for step in 0..round_budget {
            let g = targets[rng.gen_range(0..targets.len())];
            let slots = &destinations[&g];
            let dest = slots[rng.gen_range(0..slots.len())];
            let src = current.pos[&g];
            if src == dest {
                continue;
            }
            // Same-chiplet, same-tile-type occupancy swap on a legal state is always legal.
            if let Some(tc) = tcache.as_mut() {
                if let Some(rc) = rcache.as_mut() {
                    let moved: Vec<usize> = current
                        .groups_at(src.0, src.1)
                        .iter()
                        .chain(current.groups_at(dest.0, dest.1))
                        .copied()
                        .collect();
                    let old_state = current.clone();
                    tc.apply_swap(problem, &mut current, src, dest);
                    rc.transition_moved(problem, &old_state, &current, &moved);
                } else {
                    tc.apply_swap(problem, &mut current, src, dest);
                }
            } else if let Some(rc) = rcache.as_mut() {
                rc.apply_same_chiplet_swap(problem, &mut current, src, dest);
            }
            if let Some(limit) = peak_limit {
                let mc = rcache
                    .as_ref()
                    .unwrap()
                    .maps
                    .iter()
                    .map(|m| m.max_congestion())
                    .max()
                    .unwrap_or(0);
                if mc > limit {
                    if let Some(tc) = tcache.as_mut() {
                        let cur_copy = current.clone();
                        tc.undo_last_swap(problem, &mut current, src, dest);
                        rcache.as_mut().unwrap().transition(problem, &cur_copy, &current);
                    } else if let Some(rc) = rcache.as_mut() {
                        rc.undo_last_same_chiplet_swap(problem, &mut current, src, dest);
                    }
                    continue;
                }
            }
            let cost = eval_phase1(
                &current,
                tcache.as_ref(),
                rcache.as_ref(),
                &mut dist_buf,
                &mut edge_buf,
                &mut longest_buf,
            );
            let temperature = (if measured { 250_000.0 } else { 1000.0 })
                * 0.0001_f64.powf(step as f64 / round_budget as f64);
            if cost <= current_score
                || rng.gen::<f64>() < ((current_score - cost) / temperature).exp()
            {
                current_score = cost;
                if cost < best_score {
                    best = current.clone();
                    best_score = cost;
                }
            } else if let Some(tc) = tcache.as_mut() {
                if let Some(rc) = rcache.as_mut() {
                    let cur_copy = current.clone();
                    tc.undo_last_swap(problem, &mut current, src, dest);
                    rc.transition(problem, &cur_copy, &current);
                } else {
                    tc.undo_last_swap(problem, &mut current, src, dest);
                }
            } else if let Some(rc) = rcache.as_mut() {
                rc.undo_last_same_chiplet_swap(problem, &mut current, src, dest);
            }
        }
    }
    if measured {
        let mut current = best.clone();
        let mut tcache = scan_traffic::ScanTrafficCache::new(problem, &current, recurrences);
        if let Some(rc) = rcache.as_mut() {
            rc.reset_state(problem, &current);
        }
        let (ceiling, init_scan, init_energy) = tcache.score();
        let eval_phase2 = |s: &PlacementState,
                           scan: u64,
                           energy: u128,
                           dist_buf: &mut Vec<f64>,
                           edge_buf: &mut Vec<f64>,
                           longest_buf: &mut Vec<f64>| {
            let mut worst = 0.0_f64;
            let mut excess = 0.0_f64;
            let mut total = 0.0_f64;
            for (ri, r) in recurrences.iter().enumerate() {
                dist_buf.clear();
                for &(a, b) in &r.edges {
                    dist_buf.push(distance(s.pos[&a], s.pos[&b]));
                }
                let interval = latency_model.latency_with_bufs(r, dist_buf, edge_buf, longest_buf)
                    / target_rounds[ri];
                worst = worst.max(interval);
                excess += (interval - 1.0).max(0.0).powi(2);
                total += interval;
            }
            10000.0 * worst
                + 1000.0 * excess
                + 100.0 * total
                + scan as f64 / 4096.0
                + energy as f64 / (4096.0 * 4096.0) * 0.01
        };
        let before_latency = eval_phase2(
            &best,
            init_scan,
            init_energy,
            &mut dist_buf,
            &mut edge_buf,
            &mut longest_buf,
        );
        let mut best_latency = before_latency;
        let mut current_latency = best_latency;
        // A strict congestion ceiling can disconnect otherwise good layouts:
        // moving just one endpoint temporarily overlays two full-rate routes.
        // Propose a pair of legal swaps atomically, testing the *final* routes
        // against the same ceiling. Pinned endpoints remain unavailable.
        let paired_moves = std::env::var("HWSIM_SCAN_PAIRED_MOVES").as_deref() == Ok("1");
        let scan_targets: Vec<Vec<usize>> = recurrences
            .iter()
            .map(|r| {
                let mut ids: Vec<_> = r
                    .edges
                    .iter()
                    .flat_map(|&(a, b)| [a, b])
                    .filter(|id| destinations.contains_key(id))
                    .collect();
                ids.sort_unstable();
                ids.dedup();
                ids
            })
            .collect();
        for step in 0..budget {
            let pair = if paired_moves && step % 3 == 0 {
                let ids = &scan_targets[rng.gen_range(0..scan_targets.len())];
                if ids.len() >= 2 {
                    let a = rng.gen_range(0..ids.len());
                    let mut b = rng.gen_range(0..ids.len() - 1);
                    if b >= a {
                        b += 1;
                    }
                    Some((ids[a], ids[b]))
                } else {
                    None
                }
            } else {
                None
            };
            let g = pair
                .map(|p| p.0)
                .unwrap_or_else(|| targets[rng.gen_range(0..targets.len())]);
            let slots = &destinations[&g];
            let dest = slots[rng.gen_range(0..slots.len())];
            let src = current.pos[&g];
            if src == dest {
                continue;
            }
            let saved_for_rc = peak_limit.is_some().then(|| current.clone());
            tcache.apply_swap(problem, &mut current, src, dest);
            let second_swap = if let Some((_, second)) = pair {
                let slots = &destinations[&second];
                let destination = slots[rng.gen_range(0..slots.len())];
                let source = current.pos[&second];
                if source != destination {
                    tcache.apply_swap(problem, &mut current, source, destination);
                    Some((source, destination))
                } else {
                    None
                }
            } else {
                None
            };
            let (peak, scan, energy) = tcache.score();
            let mut rejected = peak > ceiling;
            if !rejected {
                if let Some(limit) = peak_limit {
                    let rc = rcache.as_mut().unwrap();
                    rc.transition(problem, saved_for_rc.as_ref().unwrap(), &current);
                    let mc = rc
                        .maps
                        .iter()
                        .map(|m| m.max_congestion())
                        .max()
                        .unwrap_or(0);
                    if mc > limit {
                        rc.transition(problem, &current, saved_for_rc.as_ref().unwrap());
                        rejected = true;
                    }
                }
            }
            if rejected {
                if let Some((source, destination)) = second_swap {
                    tcache.apply_swap(problem, &mut current, destination, source);
                    tcache.apply_swap(problem, &mut current, dest, src);
                } else {
                    tcache.undo_last_swap(problem, &mut current, src, dest);
                }
                continue;
            }
            let value = eval_phase2(
                &current,
                scan,
                energy,
                &mut dist_buf,
                &mut edge_buf,
                &mut longest_buf,
            );
            let temperature = 2000.0 * 0.0001_f64.powf(step as f64 / budget as f64);
            if value <= current_latency
                || rng.gen::<f64>() < ((current_latency - value) / temperature).exp()
            {
                current_latency = value;
                if value < best_latency {
                    best = current.clone();
                    best_latency = value;
                }
            } else {
                if let Some(ref old_s) = saved_for_rc {
                    rcache.as_mut().unwrap().transition(problem, &current, old_s);
                }
                if let Some((source, destination)) = second_swap {
                    tcache.apply_swap(problem, &mut current, destination, source);
                    tcache.apply_swap(problem, &mut current, dest, src);
                } else {
                    tcache.undo_last_swap(problem, &mut current, src, dest);
                }
            }
        }
        eprintln!(
            "SCAN_ANCHORED_LATENCY {}",
            serde_json::json!({
                "chiplet":problem.fabric.chiplet_at(best.pos[&targets[0]]),
                "recurrences":recurrences.len(), "peak_flit_ceiling":ceiling,
                "edge_cycles":latency_model.edge_cycles,"loop_cycles":latency_model.loop_cycles,
                "paired_moves":paired_moves,
                "before_latency_score":before_latency,"after_latency_score":best_latency})
        );
    }
    assert!(chiplet_placer::legal(problem, &best, true));
    if measured {
        let old=scan_traffic::congestion_score(problem,initial,recurrences);
        let candidate=scan_traffic::congestion_score(problem,&best,recurrences);
        let service_bound = |s: &PlacementState, peak: u64| {
            recurrences.iter().fold(peak as f64, |bound,r| {
                let distances: Vec<_> = r.edges.iter().map(|&(a,b)|
                    distance(s.pos[&a],s.pos[&b])).collect();
                bound.max(latency_model.service_cycles(r,&distances,target_step_cycles))
            })
        };
        let before_bound=service_bound(initial,old.0);
        let candidate_bound=service_bound(&best,candidate.0);
        let service_guard=std::env::var("HWSIM_SCAN_SERVICE_GUARD").as_deref()!=Ok("0");
        let reject=reject_scan_candidate(old.0,candidate.0,before_bound,candidate_bound,service_guard);
        // Preserve a known fast seed when reducing a few metadata flits would
        // lengthen a recurrence enough to worsen its execution-time bound.
        // Link service is part of the bound; tied candidates may not raise
        // peak demand. A tiny demand increase can be accepted when it buys a
        // lower combined service bound. Pinned positions remain enforced.
        // Setting the switch to zero reproduces the old peak-only rule.
        if reject {best=initial.clone();}
        let new=scan_traffic::congestion_score(problem,&best,recurrences);
        eprintln!("SCAN_SERVICE_GUARD {}",serde_json::json!({
            "chiplet":problem.fabric.chiplet_at(best.pos[&targets[0]]),
            "enabled":service_guard,"kept_initial":reject,
            "initial_service_bound":before_bound,"candidate_service_bound":candidate_bound,
            "initial_peak_flits":old.0,"candidate_peak_flits":candidate.0}));
        eprintln!("SCAN_DIRECTED_TRAFFIC {}",serde_json::json!({"chiplet":problem.fabric.chiplet_at(best.pos[&targets[0]]),"before_peak_flits":old.0,"after_peak_flits":new.0,"before_scan_peak_flits":old.1,"after_scan_peak_flits":new.1,"before_energy":old.2.to_string(),"after_energy":new.2.to_string()}));
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::{Flatten, Select};

    #[test]
    fn calibrated_scan_latency_counts_every_physical_group_boundary() {
        // Chiplet 54: five observed constant-delay segments, 24 total hops.
        let r = ScanRecurrence { select_node: 0, contexts: 32,
            feedback_tiles: Some(4096), edges: vec![(0,1),(1,2),(2,3),(3,4),(4,0)],
            dag: vec![vec![],vec![(0,0)],vec![(1,1)],vec![(2,2)],vec![(3,3)],vec![(4,4)]] };
        let hops = [2.0,3.0,7.0,3.0,9.0];
        assert_eq!(ScanLatencyModel { edge_cycles: 2.0, loop_cycles: 8.0 }.latency(&r,&hops),42.0);
        assert_eq!(ScanLatencyModel { edge_cycles: 11.0, loop_cycles: 0.0 }.latency(&r,&hops),79.0);
        // Internal packed edges add no endpoint penalty. Branches use their
        // critical path, not the sum of every branch's transport cost.
        let branched = ScanRecurrence { dag: vec![vec![],vec![(0,usize::MAX)],
            vec![(1,0)],vec![(1,1)],vec![(2,2),(3,3)]], ..r };
        assert_eq!(ScanLatencyModel { edge_cycles: 11.0, loop_cycles: 0.0 }
            .latency(&branched,&[1.0,3.0,1.0,3.0]),28.0);
    }

    #[test]
    fn metadata_congestion_savings_do_not_hide_feedback_service_regression() {
        // Observed chiplet58 case: 15 fewer peak flits bought ten extra hops.
        let r=ScanRecurrence {select_node:0,contexts:32,feedback_tiles:Some(4096),
            edges:vec![(0,1),(1,2),(2,3),(3,4),(4,0)],
            dag:vec![vec![],vec![(0,0)],vec![(1,1)],vec![(2,2)],vec![(3,3)],vec![(4,4)]]};
        let model=ScanLatencyModel {edge_cycles:11.0,loop_cycles:0.0};
        let old=model.service_cycles(&r,&[2.0,2.0,1.0,1.0,2.0],4096.0).max(4130.0);
        let new=model.service_cycles(&r,&[4.0,4.0,4.0,4.0,2.0],4096.0).max(4115.0);
        assert_eq!(old,8064.0);assert_eq!(new,9344.0);assert!(new>old);
        assert!(reject_scan_candidate(4130,4115,old,new,true));
        // Genuine removal of three-stream congestion remains an improvement.
        assert!(!reject_scan_candidate(12300,4115,12300.0,new,true));
        // Chiplet11: two extra metadata flits must not discard four saved
        // feedback cycles (512 cycles across 128 state rounds).
        assert!(!reject_scan_candidate(4130,4132,9216.0,8704.0,true));
        assert!(reject_scan_candidate(4130,4132,9216.0,9216.0,true));
        assert!(reject_scan_candidate(4130,4132,9216.0,8704.0,false));
        let scalar=ScanRecurrence {contexts:8,feedback_tiles:Some(1024),..r};
        assert_eq!(model.service_cycles(&scalar,&[2.0,2.0,1.0,1.0,2.0],4096.0),old);
    }

    #[test]
    fn feedback_round_target_accounts_for_scalar_and_vector_volume() {
        let mut r = ScanRecurrence { select_node: 0, contexts: 32,
            feedback_tiles: Some(4096), edges: vec![], dag: vec![] };
        assert_eq!(r.target_round_cycles(4096.0), 32.0);
        r.contexts=8;r.feedback_tiles=Some(1024);
        assert_eq!(r.target_round_cycles(4096.0), 32.0);
    }

    #[test]
    fn anchored_feedback_is_optimized_on_every_chiplet() {
        const CHILD: &str = "HWSIM_ANCHORED_SCAN_TEST_CHILD";
        if std::env::var_os(CHILD).is_none() {
            let output = std::process::Command::new(std::env::current_exe().unwrap())
                .args(["anchored_feedback_is_optimized_on_every_chiplet", "--nocapture", "--test-threads=1"])
                .env(CHILD,"1").env("HWSIM_SCAN_TRAFFIC","already-bound-test-volumes")
                .env_remove("HWSIM_PLACER_TRACE_VOLUMES")
                .env("HWSIM_SCAN_PLACEMENT","1").env("HWSIM_SCAN_PLACEMENT_ITERS","4000")
                .env("HWSIM_PLACER_SEED","42").output().unwrap();
            assert!(output.status.success(),"{}\n{}",String::from_utf8_lossy(&output.stdout),String::from_utf8_lossy(&output.stderr));
            return;
        }
        let fabric=crate::compiler::fabric::chiplet_fabric(2,2,2,5.0);
        let mut groups=Vec::new();let mut connections=Vec::new();let mut scans=Vec::new();
        let mut initial=PlacementState::new();let mut fixed=HashMap::new();
        for row in 0..2 {for col in 0..2 {
            let id=2*(row*2+col);
            let sites:Vec<_>=fabric.tiles_of_type(TileType::CU).into_iter()
                .filter(|&p|fabric.chiplet_at(p)==(row,col)).collect();
            assert!(sites.len()>=3);
            let a=sites[0];let b=*sites.iter().max_by_key(|&&p|a.0.abs_diff(p.0)+a.1.abs_diff(p.1)).unwrap();
            for g in [id,id+1] {groups.push(GroupInfo{id:g,tile_type:TileType::CU,chiplet_placement:None});}
            initial.place(id,a.0,a.1);initial.place(id+1,b.0,b.1);fixed.insert(id,a);
            connections.push(Connection{src:id,dst:id+1,weight:1,traffic_volume:4097});
            connections.push(Connection{src:id+1,dst:id,weight:1,traffic_volume:4097});
            scans.push(ScanRecurrence{select_node:id,contexts:32,feedback_tiles:Some(4096),
                edges:vec![(id,id+1),(id+1,id)],dag:vec![vec![],vec![(0,0)],vec![(1,1)]]});
        }}
        let problem=PlacementProblem{fabric,cluster_membership:single_cluster(&groups),groups,connections,
            co_location_sets:vec![],group_context:HashMap::new(),blocked_contexts:HashMap::new()};
        let mut result=PlacementResult{initial_state:initial.clone(),state:initial.clone(),initial_cost:0.0,
            cost:0.0,total_wirelength:0,total_congestion:0,max_congestion:0,congested_links:0,cost_history:vec![],final_fabric:None};
        let config=AnnealConfig{fixed_positions:fixed.clone(),..Default::default()};
        apply_scan_refinement(&problem,&scans,&mut result,&config);
        for (&id,&a) in &fixed {
            assert_eq!(result.state.pos[&id],a,"handoff anchor moved");
            let old=initial.pos[&(id+1)];let new=result.state.pos[&(id+1)];
            assert!(a.0.abs_diff(new.0)+a.1.abs_diff(new.1)<a.0.abs_diff(old.0)+a.1.abs_diff(old.1),"anchored recurrence was not refined on chiplet {:?}",problem.fabric.chiplet_at(a));
            assert_eq!(problem.fabric.chiplet_at(new),problem.fabric.chiplet_at(a));
        }
        assert_eq!(scan_traffic::congestion_score(&problem,&result.state,&scans).0,4097);
        assert!(chiplet_placer::legal(&problem,&result.state,true));
    }

    #[test]
    fn refinement_keeps_carried_traffic_endpoints_fixed() {
        let groups: Vec<_> = (0..2).map(|id| GroupInfo {
            id, tile_type: TileType::CU, chiplet_placement: None,
        }).collect();
        let problem = PlacementProblem {
            fabric: CgraFabric::new(vec![vec![TileType::Reserved, TileType::CU,
                TileType::CU, TileType::CU, TileType::CU]]),
            groups,
            connections: vec![Connection { src: 10, dst: 0, weight: 1, traffic_volume: 1 }],
            cluster_membership: HashMap::from([(0,vec![0]), (1,vec![0]), (10,vec![0])]),
            co_location_sets: vec![], group_context: HashMap::new(), blocked_contexts: HashMap::new(),
        };
        let mut initial = PlacementState::new();
        initial.place(10, 0, 0);
        initial.place(0, 0, 1);
        initial.place(1, 0, 4);
        let recurrence = ScanRecurrence {
            select_node: 0, contexts: 1, feedback_tiles: None, edges: vec![(0,1), (1,0)],
            dag: vec![vec![], vec![(0,0)], vec![(1,1)]],
        };
        let result = refine_scan_placement(&problem, &[recurrence], &initial, 1000);
        assert_eq!(result.pos[&10], (0,0));
        assert_eq!(result.groups_at(0,0), &[10]);
        assert_eq!(result.pos.len(), 3);
        assert_eq!(result.pos[&0].1.abs_diff(result.pos[&1].1), 1);
    }

    #[test]
    fn trace_weighted_refinement_remains_effective_when_trace_repeats() {
        // Exercise the public entry point in an isolated process: changing the
        // environment here would race other placement tests in the same binary.
        const CHILD: &str = "HWSIM_SCAN_TRACE_REGRESSION_CHILD";
        if std::env::var_os(CHILD).is_none() {
            let output = std::process::Command::new(std::env::current_exe().unwrap())
                .args(["trace_weighted_refinement_remains_effective_when_trace_repeats",
                    "--nocapture", "--test-threads=1"])
                .env(CHILD, "1")
                .env("HWSIM_PLACER_TRACE_VOLUMES", "already-bound-volumes")
                .env("HWSIM_SCAN_PLACEMENT", "1")
                .env("HWSIM_SCAN_PLACEMENT_ITERS", "6000")
                .env("HWSIM_PLACER_SEED", "42")
                .output().unwrap();
            assert!(output.status.success(), "{}\n{}",
                String::from_utf8_lossy(&output.stdout),
                String::from_utf8_lossy(&output.stderr));
            return;
        }
        for repeats in [1_u64, 1000] {
            let groups = (0..2).map(|id| GroupInfo {
                id, tile_type: TileType::CU, chiplet_placement: None,
            }).collect();
            let problem = PlacementProblem {
                fabric: CgraFabric::new(vec![vec![TileType::Reserved,
                    TileType::CU, TileType::CU, TileType::CU, TileType::CU,
                    TileType::CU, TileType::Reserved]]),
                groups,
                connections: vec![
                    Connection { src: 10, dst: 0, weight: 1, traffic_volume: 100 * repeats },
                    Connection { src: 11, dst: 1, weight: 1, traffic_volume: 100 * repeats },
                    Connection { src: 0, dst: 1, weight: 1, traffic_volume: repeats },
                    Connection { src: 1, dst: 0, weight: 1, traffic_volume: repeats },
                ],
                cluster_membership: HashMap::from([(0,vec![0]), (1,vec![0]),
                    (10,vec![0]), (11,vec![0])]),
                co_location_sets: vec![], group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };
            let mut initial = PlacementState::new();
            for (group, col) in [(10,0), (0,1), (1,5), (11,6)] {
                initial.place(group, 0, col);
            }
            let mut result = PlacementResult {
                initial_state: initial.clone(), state: initial, initial_cost: 0.0,
                cost: 0.0, total_wirelength: 0, total_congestion: 0,
                max_congestion: 0, congested_links: 0, cost_history: vec![],
                final_fabric: None,
            };
            let recurrence = ScanRecurrence {
                select_node: 0, contexts: 1, feedback_tiles: None, edges: vec![(0,1), (1,0)],
                dag: vec![vec![], vec![(0,0)], vec![(1,1)]],
            };
            apply_scan_refinement(&problem, &[recurrence], &mut result, &AnnealConfig::default());
            // A repeated trace changes total work, not the best one-iteration
            // feedback route. Adjacent sites are feasible at the original peak
            // load (100 messages per repetition), with both carry sites fixed.
            assert_eq!(result.state.pos[&0].1.abs_diff(result.state.pos[&1].1), 1,
                "trace repetition {repeats} suppressed feedback refinement");
            assert!(result.max_congestion as u64 + 1 <= 100 * repeats);
            assert_eq!(result.state.pos[&10], (0,0));
            assert_eq!(result.state.pos[&11], (0,6));
            assert!(chiplet_placer::legal(&problem, &result.state, true));
        }
    }

    #[test]
    fn trace_feedback_refinement_preserves_the_existing_peak_link_bound() {
        const CHILD: &str = "HWSIM_SCAN_TRACE_PEAK_CHILD";
        if std::env::var_os(CHILD).is_none() {
            let output = std::process::Command::new(std::env::current_exe().unwrap())
                .args(["trace_feedback_refinement_preserves_the_existing_peak_link_bound",
                    "--nocapture", "--test-threads=1"])
                .env(CHILD, "1")
                .env("HWSIM_PLACER_TRACE_VOLUMES", "already-bound-volumes")
                .env("HWSIM_SCAN_PLACEMENT", "1")
                .env("HWSIM_SCAN_PLACEMENT_ITERS", "6000")
                .env("HWSIM_PLACER_SEED", "42")
                .output().unwrap();
            assert!(output.status.success(), "{}\n{}",
                String::from_utf8_lossy(&output.stdout),
                String::from_utf8_lossy(&output.stderr));
            return;
        }
        let problem = PlacementProblem {
            fabric: CgraFabric::new(vec![vec![TileType::Reserved, TileType::CU,
                TileType::Reserved, TileType::Reserved, TileType::CU, TileType::Reserved]]),
            groups: vec![GroupInfo { id: 0, tile_type: TileType::CU, chiplet_placement: None }],
            connections: vec![
                Connection { src: 10, dst: 11, weight: 1, traffic_volume: 100_000 },
                Connection { src: 0, dst: 11, weight: 1, traffic_volume: 100_000 },
                Connection { src: 0, dst: 1, weight: 1, traffic_volume: 1000 },
                Connection { src: 1, dst: 0, weight: 1, traffic_volume: 1000 },
            ],
            cluster_membership: HashMap::from([(0,vec![0]), (1,vec![0]),
                (10,vec![0]), (11,vec![0])]),
            co_location_sets: vec![], group_context: HashMap::new(), blocked_contexts: HashMap::new(),
        };
        let mut initial = PlacementState::new();
        for (group, col) in [(0,1), (1,5), (10,3), (11,2)] { initial.place(group,0,col); }
        let mut result = PlacementResult {
            initial_state: initial.clone(), state: initial.clone(), initial_cost: 0.0,
            cost: 0.0, total_wirelength: 0, total_congestion: 0, max_congestion: 0,
            congested_links: 0, cost_history: vec![], final_fabric: None,
        };
        let recurrence = ScanRecurrence { select_node: 0, contexts: 1, feedback_tiles: None,
            edges: vec![(0,1), (1,0)], dag: vec![vec![], vec![(0,0)], vec![(1,1)]] };
        apply_scan_refinement(&problem, &[recurrence], &mut result, &AnnealConfig::default());
        // The only shorter loop moves group0 to column4, increasing link3->2
        // from101,000 to200,000 messages. Preserve the initial bandwidth bound.
        assert_eq!(result.state.pos, initial.pos);
        assert_eq!(result.max_congestion + 1, 101_000);
    }

    #[test]
    fn collateral_traffic_penalty_is_independent_of_volume_units() {
        let groups: Vec<_> = (0..2)
            .map(|id| GroupInfo {
                id,
                tile_type: TileType::IO,
                chiplet_placement: None,
            })
            .collect();
        let mut problem = PlacementProblem {
            fabric: crate::compiler::fabric::chiplet_fabric(2, 1, 1, 5.0),
            cluster_membership: single_cluster(&groups),
            groups,
            connections: vec![Connection {
                src: 0,
                dst: 1,
                weight: 1,
                traffic_volume: 100,
            }],
            co_location_sets: vec![],
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };
        let mut local = PlacementState::new();
        local.place(0, 0, 1);
        local.place(1, 3, 1);
        let mut crossing = local.clone();
        crossing.place(1, 0, 4);
        assert!(chiplet_placer::legal(&problem, &local, true));
        assert!(chiplet_placer::legal(&problem, &crossing, true));
        assert_eq!(
            compute_cost(&problem, &local).1.total_wirelength,
            compute_cost(&problem, &crossing).1.total_wirelength
        );
        let cost = collateral_cost(&problem, &crossing, 1.0);
        assert!(cost > collateral_cost(&problem, &local, 1.0));
        problem.connections[0].traffic_volume *= 1000;
        assert_eq!(cost, collateral_cost(&problem, &crossing, 1.0));
    }

    #[test]
    fn collateral_cost_penalizes_overlap_even_at_equal_wirelength() {
        let groups: Vec<_> = (0..4)
            .map(|id| GroupInfo {
                id,
                tile_type: TileType::CU,
                chiplet_placement: None,
            })
            .collect();
        let problem = PlacementProblem {
            fabric: CgraFabric::new(vec![vec![TileType::CU; 4]; 2]),
            cluster_membership: single_cluster(&groups),
            groups,
            connections: vec![
                Connection {
                    src: 0,
                    dst: 1,
                    weight: 1,
                    traffic_volume: 1,
                },
                Connection {
                    src: 2,
                    dst: 3,
                    weight: 1,
                    traffic_volume: 1,
                },
            ],
            co_location_sets: vec![],
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };
        let mut separate = PlacementState::new();
        for (g, (r, c)) in [(0, 0), (0, 3), (1, 0), (1, 3)].into_iter().enumerate() {
            separate.place(g, r, c);
        }
        let mut overlapping = separate.clone();
        overlapping.place(2, 0, 1);
        assert_eq!(
            compute_cost(&problem, &separate).1.total_wirelength,
            compute_cost(&problem, &overlapping).1.total_wirelength
        );
        assert!(collateral_cost(&problem, &overlapping, 1.0) > collateral_cost(&problem, &separate, 1.0));
    }

    #[test]
    fn branched_recurrence_uses_longest_dependency_path() {
        let r = ScanRecurrence {
            select_node: 0,
            contexts: 1, feedback_tiles: None,
            edges: vec![(0, 1), (0, 2), (1, 3), (2, 3), (3, 0)],
            dag: vec![
                vec![],
                vec![(0, 0)],
                vec![(0, 1)],
                vec![(1, 2), (2, 3)],
                vec![(3, 4)],
            ],
        };
        assert_eq!(r.critical_latency(&[5.0, 5.0, 5.0, 5.0, 2.0]), 12.0);
        assert_eq!(r.critical_latency(&[7.0, 0.5, 8.0, 0.5, 2.0]), 17.0);
    }

    #[test]
    fn recurrence_excludes_unrelated_stages_sharing_its_tiles() {
        let ch: Vec<_> = (0..8).map(|_| ChannelID::new()).collect();
        let mut select = Select::new(None, ch[0], ch[3], ch[1], ch[4]);
        select.num_contexts = 4;
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(select),
            Box::new(Flatten::new(ch[1], ch[2], vec![0])),
            Box::new(Flatten::new(ch[2], ch[3], vec![0])),
            Box::new(Flatten::new(ch[5], ch[6], vec![0])),
            Box::new(Flatten::new(ch[6], ch[7], vec![0])),
        ];
        // The unrelated 3 -> 4 edge makes a false 0 -> 2 packed edge.
        let groups = vec![
            ("a".into(), vec![0, 3], vec![NodeType::Meta]),
            ("b".into(), vec![1], vec![NodeType::Meta]),
            ("c".into(), vec![2, 4], vec![NodeType::Meta]),
        ];
        assert_eq!(
            extract_scan_recurrences(&nodes, &groups),
            vec![ScanRecurrence {
                select_node: 0,
                contexts: 4, feedback_tiles: None,
                edges: vec![(0, 1), (1, 2), (2, 0)],
                dag: vec![vec![], vec![(0, 0)], vec![(1, 1)], vec![(2, 2)]],
            }]
        );
    }

    #[test]
    fn scan_through_passthrough_pmu_ignores_internal_reference_loop() {
        use crate::compiler::graph::{nodes::Bufferize, tile::SymTileDim};
        let ch: Vec<_> = (0..6).map(|_| ChannelID::new()).collect();
        let mut select = Select::new(None, ch[0], ch[3], ch[1], ch[4]);
        select.num_contexts = 8;
        let mut buffer = Bufferize::new_inlined_streamify_with_tile_size(
            vec![ch[2]], vec![ch[5]], vec![ch[5]], vec![ch[3]],
            1, vec![], false, None, crate::compiler::graph::nodes::next_id(),
            [SymTileDim::Static(16), SymTileDim::Static(16)]);
        buffer.passthrough = true;
        let mut nodes: Vec<Box<dyn Node>> = vec![Box::new(select),
            Box::new(Flatten::new(ch[1], ch[2], vec![0])), Box::new(buffer)];
        let mut groups = vec![("s".into(),vec![0],vec![NodeType::Meta]),
            ("op".into(),vec![1],vec![NodeType::Meta]),
            ("fifo".into(),vec![2],vec![NodeType::PMU])];
        let loops = extract_scan_recurrences(&nodes, &groups);
        assert_eq!(loops.len(), 1);
        assert_eq!(loops[0].contexts, 8);
        assert_eq!(loops[0].edges, vec![(0,1),(1,2),(2,0)]);
        assert_eq!(loops[0].critical_latency(&[1.0;3]), 3.0);
        // An observed reference is not an internal edge, and arbitrary cycles
        // must still prevent us from claiming an acyclic dependency model.
        nodes.push(Box::new(Flatten::new(ch[5], ChannelID::new(), vec![0])));
        groups.push(("observer".into(),vec![3],vec![NodeType::Meta]));
        assert!(extract_scan_recurrences(&nodes, &groups).is_empty());
    }

    #[test]
    fn acyclic_graph_has_no_scan_recurrence() {
        let nodes: Vec<Box<dyn Node>> = vec![Box::new(Flatten::new(
            ChannelID::new(),
            ChannelID::new(),
            vec![0],
        ))];
        assert!(
            extract_scan_recurrences(&nodes, &[("a".into(), vec![0], vec![NodeType::Meta])])
                .is_empty()
        );
    }

    #[test]
    fn refinement_shortens_feedback_without_losing_other_groups() {
        let groups: Vec<_> = (0..4)
            .map(|id| GroupInfo {
                id,
                tile_type: TileType::CU,
                chiplet_placement: None,
            })
            .collect();
        let problem = PlacementProblem {
            fabric: CgraFabric::new(vec![vec![TileType::CU; 8]]),
            cluster_membership: single_cluster(&groups),
            groups,
            connections: vec![],
            co_location_sets: vec![],
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };
        let mut initial = PlacementState::new();
        for (g, col) in [0, 4, 7, 2].into_iter().enumerate() {
            initial.place(g, 0, col);
        }
        let recurrence = ScanRecurrence {
            select_node: 0,
            contexts: 4, feedback_tiles: None,
            edges: vec![(0, 1), (1, 2), (2, 0)],
            dag: vec![vec![], vec![(0, 0)], vec![(1, 1)], vec![(2, 2)]],
        };
        let result = refine_scan_placement(&problem, &[recurrence.clone()], &initial, 6000);
        assert_eq!(
            refine_scan_placement(&problem, &[recurrence], &initial, 0).pos,
            initial.pos
        );
        let cols: Vec<_> = (0..3).map(|g| result.pos[&g].1).collect();
        assert_eq!(cols.iter().max().unwrap() - cols.iter().min().unwrap(), 2);
        assert_eq!(result.pos.len(), 4);
        assert_eq!(result.pos.values().collect::<HashSet<_>>().len(), 4);
        assert_eq!(
            refine_scan_placement(&problem, &[], &initial, 6000).pos,
            initial.pos
        );
    }

    #[test]
    fn phase_remapping_requires_the_whole_recurrence() {
        let r = ScanRecurrence {
            select_node: 19,
            contexts: 2, feedback_tiles: None,
            edges: vec![(5, 8), (8, 5)],
            dag: vec![vec![], vec![(0, 0)], vec![(1, 1)]],
        };
        assert!(r.remap(&HashMap::from([(5, 0)])).is_none());
        assert_eq!(
            r.remap(&HashMap::from([(5, 0), (8, 1)])).unwrap().edges,
            vec![(0, 1), (1, 0)]
        );
    }

    #[test]
    fn refinement_preserves_colocation_contexts_and_reserved_tiles() {
        let groups: Vec<_> = (0..4)
            .map(|id| GroupInfo {
                id,
                tile_type: TileType::CU,
                chiplet_placement: None,
            })
            .collect();
        let problem = PlacementProblem {
            fabric: CgraFabric::new(vec![vec![
                TileType::CU,
                TileType::Reserved,
                TileType::CU,
                TileType::CU,
                TileType::IO,
                TileType::CU,
                TileType::CU,
                TileType::CU,
            ]]),
            cluster_membership: single_cluster(&groups),
            groups,
            connections: vec![],
            co_location_sets: vec![vec![0, 1]],
            group_context: HashMap::from([(0, 0), (1, 1), (2, 0), (3, 1)]),
            blocked_contexts: HashMap::from([(2, HashSet::from([1]))]),
        };
        let mut initial = PlacementState::new();
        for (g, col) in [0, 0, 7, 5].into_iter().enumerate() {
            initial.place(g, 0, col);
        }
        let r = ScanRecurrence {
            select_node: 0,
            contexts: 1, feedback_tiles: None,
            edges: vec![(0, 2), (2, 0)],
            dag: vec![vec![], vec![(0, 0)], vec![(1, 1)]],
        };
        let result = refine_scan_placement(&problem, &[r], &initial, 6000);
        assert_eq!(result.pos[&0], result.pos[&1]);
        assert_eq!(result.pos.len(), 4);
        assert!(chiplet_placer::legal(&problem, &result, true));
        assert!(result.pos.values().all(|&p| p != (0, 1) && p != (0, 4)));
        assert!(result.pos[&0].1.abs_diff(result.pos[&2].1) < 7);
    }

    #[test]
    fn refinement_respects_bound_chiplet_owners_and_sibling_separation() {
        use crate::compiler::graph::nodes::ChipletPlacement;
        let groups: Vec<_> = (0..4)
            .map(|id| GroupInfo {
                id,
                tile_type: TileType::PMU,
                chiplet_placement: Some(ChipletPlacement {
                    domain: 0,
                    shard: (id / 2) as u32, grid_rows: 1, grid_cols: 2,
                }),
            })
            .collect();
        let mut fabric = crate::compiler::fabric::chiplet_fabric(2, 1, 1, 5.0);
        for shard in 0..2 {
            fabric
                .chiplets
                .as_mut()
                .unwrap()
                .bindings
                .insert(ChipletPlacement { domain: 0, shard, grid_rows: 1, grid_cols: 2 }, (0, shard as usize));
        }
        let problem = PlacementProblem {
            fabric,
            cluster_membership: single_cluster(&groups),
            groups,
            connections: vec![],
            co_location_sets: vec![],
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };
        let mut initial = PlacementState::new();
        for shard in 0..2 {
            let slots: Vec<_> = problem
                .fabric
                .tiles_of_type(TileType::PMU)
                .into_iter()
                .filter(|&p| problem.fabric.chiplet_at(p) == (0, shard))
                .collect();
            initial.place(2 * shard, slots[0].0, slots[0].1);
            initial.place(2 * shard + 1, slots[2].0, slots[2].1);
        }
        let r = ScanRecurrence {
            select_node: 0,
            contexts: 1, feedback_tiles: None,
            edges: vec![(0, 2), (2, 0)],
            dag: vec![vec![], vec![(0, 0)], vec![(1, 1)]],
        };
        let result = refine_scan_placement(&problem, &[r], &initial, 6000);
        assert!(chiplet_placer::legal(&problem, &result, true));
        for g in 0..4 {
            assert_eq!(problem.fabric.chiplet_at(result.pos[&g]), (0, g / 2));
        }
    }
}
