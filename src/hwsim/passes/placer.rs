use std::collections::{HashMap, HashSet};
use std::fmt;

use dam::channel::ChannelID;
use rand::Rng;
use serde::{Deserialize, Serialize};

use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::nodetype::NodeType;

// ============================================================================
// TILE TYPES & FABRIC
// ============================================================================

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum TileType {
    IO,
    PMU,
    MU,
    CU,
    MMU,
    Reserved,
}

impl TileType {
    pub fn short_name(&self) -> &'static str {
        match self {
            TileType::IO => "IO",
            TileType::PMU => "PM",
            TileType::MU => "MU",
            TileType::CU => "CU",
            TileType::MMU => "MM",
            TileType::Reserved => "--",
        }
    }
}

impl fmt::Display for TileType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.short_name())
    }
}

/// Map from packing NodeType to placement TileType.
pub fn node_type_to_tile_type(nts: &[NodeType]) -> TileType {
    if nts.iter().any(|n| matches!(n, NodeType::IO)) {
        TileType::IO
    } else if nts.iter().any(|n| matches!(n, NodeType::Matmul)) {
        TileType::MMU
    } else if nts.iter().any(|n| matches!(n, NodeType::PMU)) {
        TileType::PMU
    } else if nts.iter().any(|n| matches!(n, NodeType::ElementWise)) {
        TileType::CU
    } else {
        TileType::MU
    }
}

/// A CGRA fabric: a 2D grid where each cell is independently typed.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CgraFabric {
    pub grid: Vec<Vec<TileType>>,
}

impl CgraFabric {
    pub fn new(grid: Vec<Vec<TileType>>) -> Self {
        assert!(!grid.is_empty(), "Fabric must have at least one row");
        let width = grid[0].len();
        assert!(width > 0, "Fabric must have at least one column");
        for (i, row) in grid.iter().enumerate() {
            assert_eq!(row.len(), width, "Row {} has width {} but expected {}", i, row.len(), width);
        }
        Self { grid }
    }

    /// Standard fabric with repeating column pattern across all rows.
    pub fn uniform(rows: usize, col_pattern: &[TileType]) -> Self {
        Self::new(vec![col_pattern.to_vec(); rows])
    }

    pub fn rows(&self) -> usize {
        self.grid.len()
    }

    pub fn cols(&self) -> usize {
        self.grid[0].len()
    }

    pub fn tile_type_at(&self, r: usize, c: usize) -> TileType {
        self.grid[r][c]
    }

    /// All (row, col) positions that match a given tile type.
    pub fn tiles_of_type(&self, ty: TileType) -> Vec<(usize, usize)> {
        let mut out = Vec::new();
        for (r, row) in self.grid.iter().enumerate() {
            for (c, &t) in row.iter().enumerate() {
                if t == ty {
                    out.push((r, c));
                }
            }
        }
        out
    }

    /// Count of tiles per type.
    pub fn type_counts(&self) -> HashMap<TileType, usize> {
        let mut counts = HashMap::new();
        for row in &self.grid {
            for &t in row {
                *counts.entry(t).or_insert(0) += 1;
            }
        }
        counts
    }
}

impl fmt::Display for CgraFabric {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for row in &self.grid {
            let cells: Vec<&str> = row.iter().map(|t| t.short_name()).collect();
            writeln!(f, "| {} |", cells.join(" | "))?;
        }
        Ok(())
    }
}

/// Standard 9×10 CGRA fabric matching the hardware VC interconnect mesh.
///
/// ```text
///   x=  0    1    2    3    4    5    6    7    8
/// y=0: Rsv  IO   Rsv  IO   Rsv  IO   Rsv  IO   Rsv    ← top IO edge
/// y=1: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=2: Rsv  MU   CU   MU   CU   MU   CU   MU   CU
/// y=3: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=4: Rsv  MU   CU   MU   CU   MU   CU   MU   CU     ← left IO edge
/// y=5: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=6: Rsv  MU   CU   MU   CU   MU   CU   MU   CU
/// y=7: IO   MMU  PMU  MMU  PMU  MMU  PMU  MMU  PMU
/// y=8: Rsv  MU   CU   MU   CU   MU   CU   MU   CU
/// y=9: Rsv  IO   PMU  IO   PMU  IO   PMU  IO   PMU     ← bottom IO edge
/// ```
///
/// Tile counts: 12 IO, 16 MMU, 20 PMU, 16 MU, 16 CU, 10 Reserved (switch-only).
pub fn default_fabric() -> CgraFabric {
    use TileType::*;
    let sw = Reserved;
    CgraFabric::new(vec![
        vec![sw, IO,  sw,  IO,  sw,  IO,  sw,  IO,  sw ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw, MU,  CU,  MU,  CU,  MU,  CU,  MU,  CU ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw, MU,  CU,  MU,  CU,  MU,  CU,  MU,  CU ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw, MU,  CU,  MU,  CU,  MU,  CU,  MU,  CU ],
        vec![IO, MMU, PMU, MMU, PMU, MMU, PMU, MMU, PMU],
        vec![sw, MU,  CU,  MU,  CU,  MU,  CU,  MU,  CU ],
        vec![sw, IO,  PMU, IO,  PMU, IO,  PMU, IO,  PMU],
    ])
}

pub fn mini_fabric() -> CgraFabric {
    use TileType::*;
    let sw = Reserved;
    CgraFabric::new(vec![
        vec![sw, IO,  sw,  IO,  sw],
        vec![IO, MMU, PMU, MMU, PMU],
        vec![sw, MU,  CU,  MU,  CU],
        vec![IO, MMU, PMU, MMU, PMU],
        vec![sw, MU,  CU,  MU,  CU],
        vec![sw, IO,  PMU, IO,  PMU],
    ])
}


// ============================================================================
// PLACEMENT PROBLEM
// ============================================================================

#[derive(Clone, Debug)]
pub struct GroupInfo {
    pub id: usize,
    pub tile_type: TileType,
}

#[derive(Clone, Debug)]
pub struct Connection {
    pub src: usize,
    pub dst: usize,
    pub weight: u32,
}

/// The placement problem: groups + connections + cluster membership on a fabric.
#[derive(Clone, Debug)]
pub struct PlacementProblem {
    pub fabric: CgraFabric,
    pub groups: Vec<GroupInfo>,
    pub connections: Vec<Connection>,
    /// group id -> list of cluster indices this group belongs to.
    /// Groups in >1 cluster are pinned to the same position across all.
    pub cluster_membership: HashMap<usize, Vec<usize>>,
}

impl PlacementProblem {
    pub fn num_clusters(&self) -> usize {
        self.cluster_membership.values().flatten().max().map_or(0, |m| m + 1)
    }

    /// Per-cluster connection lists (only connections where both endpoints are in that cluster).
    pub fn connections_per_cluster(&self) -> Vec<Vec<&Connection>> {
        let nc = self.num_clusters();
        let mut per_cluster = vec![Vec::new(); nc];
        for conn in &self.connections {
            let src_clusters = self.cluster_membership.get(&conn.src);
            let dst_clusters = self.cluster_membership.get(&conn.dst);
            if let (Some(sc), Some(dc)) = (src_clusters, dst_clusters) {
                for &cluster in sc {
                    if dc.contains(&cluster) {
                        per_cluster[cluster].push(conn);
                    }
                }
            }
        }
        per_cluster
    }
}

/// Build a single-cluster membership map: every group -> vec![0].
pub fn single_cluster(groups: &[GroupInfo]) -> HashMap<usize, Vec<usize>> {
    groups.iter().map(|g| (g.id, vec![0])).collect()
}

/// Build cluster membership from node context metadata.
///
/// Each distinct `context` value becomes a cluster index.
/// Groups whose nodes share a `placement_group` across different contexts
/// appear in multiple clusters so the placer pins them to the same tile.
///
/// Falls back to `single_cluster` when no node carries context metadata.
pub fn cluster_membership_from_contexts(
    nodes: &[Box<dyn Node>],
    packed_groups: &[(String, Vec<usize>, Vec<NodeType>)],
) -> HashMap<usize, Vec<usize>> {
    // Determine the context of each packed group (first node's context).
    let group_context: Vec<Option<usize>> = packed_groups.iter().map(|(_, node_ids, _)| {
        node_ids.iter()
            .filter_map(|&nid| nodes[nid].get_meta().context)
            .next()
    }).collect();

    // Collect distinct contexts.
    let mut context_set: Vec<usize> = group_context.iter().filter_map(|c| *c).collect();
    context_set.sort_unstable();
    context_set.dedup();

    if context_set.is_empty() {
        return packed_groups.iter().enumerate().map(|(gid, _)| (gid, vec![0])).collect();
    }

    let ctx_to_cluster: HashMap<usize, usize> = context_set.iter().enumerate()
        .map(|(i, &ctx)| (ctx, i))
        .collect();

    // Build placement_group -> list of (group_id, cluster_id) so we can
    // identify groups that must share a tile across clusters.
    let mut pg_map: HashMap<usize, Vec<(usize, usize)>> = HashMap::new();
    for (gid, (_, node_ids, _)) in packed_groups.iter().enumerate() {
        if let Some(ctx) = group_context[gid] {
            let cluster = ctx_to_cluster[&ctx];
            if let Some(pg) = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next() {
                pg_map.entry(pg).or_default().push((gid, cluster));
            }
        }
    }

    let mut membership: HashMap<usize, Vec<usize>> = HashMap::new();

    for (gid, _) in packed_groups.iter().enumerate() {
        let cluster = group_context[gid]
            .and_then(|ctx| ctx_to_cluster.get(&ctx).copied())
            .unwrap_or(0);
        membership.entry(gid).or_default().push(cluster);
    }

    // Groups sharing a placement_group across contexts must appear in ALL
    // those clusters (the placer will force them to the same tile).
    for (_pg, entries) in &pg_map {
        if entries.len() > 1 {
            let all_clusters: Vec<usize> = entries.iter().map(|&(_, c)| c).collect();
            for &(gid, _) in entries {
                membership.insert(gid, all_clusters.clone());
            }
        }
    }

    membership
}

// ============================================================================
// EXTRACT PROBLEM FROM PACKED GROUPS
// ============================================================================

/// Extract placement groups and connections from the existing packing output.
pub fn extract_problem(
    nodes: &Vec<Box<dyn Node>>,
    packed_groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
) -> (Vec<GroupInfo>, Vec<Connection>) {
    // Build node_id -> group_id map
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_name, node_ids, _nts)) in packed_groups.iter().enumerate() {
        for &nid in node_ids {
            node_to_group.insert(nid, gid);
        }
    }

    let groups: Vec<GroupInfo> = packed_groups
        .iter()
        .enumerate()
        .map(|(gid, (_name, _node_ids, nts))| GroupInfo {
            id: gid,
            tile_type: node_type_to_tile_type(nts),
        })
        .collect();

    // Build channel -> producer_node and channel -> consumer_node maps
    let mut channel_producer: HashMap<ChannelID, usize> = HashMap::new();
    let mut channel_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (nidx, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() {
            channel_producer.insert(ch, nidx);
        }
        for ch in node.get_inputs() {
            channel_consumer.insert(ch, nidx);
        }
    }

    // Count inter-group edges
    let mut edge_weights: HashMap<(usize, usize), u32> = HashMap::new();
    for (ch, &prod_node) in &channel_producer {
        if let Some(&cons_node) = channel_consumer.get(ch) {
            let prod_group = node_to_group.get(&prod_node);
            let cons_group = node_to_group.get(&cons_node);
            if let (Some(&pg), Some(&cg)) = (prod_group, cons_group) {
                if pg != cg {
                    *edge_weights.entry((pg, cg)).or_insert(0) += 1;
                }
            }
        }
    }

    let connections: Vec<Connection> = edge_weights
        .into_iter()
        .map(|((src, dst), weight)| Connection { src, dst, weight })
        .collect();

    (groups, connections)
}

// ============================================================================
// LINK MODEL & CONGESTION
// ============================================================================

/// A directional link between two adjacent tiles on the grid.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
struct Link {
    r1: usize,
    c1: usize,
    r2: usize,
    c2: usize,
}

/// Congestion tracker: counts usage per link.
#[derive(Clone)]
struct CongestionMap {
    usage: HashMap<Link, u32>,
}

impl CongestionMap {
    fn new() -> Self {
        Self { usage: HashMap::new() }
    }

    /// Route a connection using horizontal-first L-shaped Manhattan routing.
    fn route(&mut self, r1: usize, c1: usize, r2: usize, c2: usize, weight: u32) {
        if r1 == r2 && c1 == c2 {
            return;
        }
        let (mut r, mut c) = (r1, c1);
        while c != c2 {
            let nc = if c2 > c { c + 1 } else { c - 1 };
            let link = Link { r1: r, c1: c, r2: r, c2: nc };
            *self.usage.entry(link).or_insert(0) += weight;
            c = nc;
        }
        while r != r2 {
            let nr = if r2 > r { r + 1 } else { r - 1 };
            let link = Link { r1: r, c1: c, r2: nr, c2: c };
            *self.usage.entry(link).or_insert(0) += weight;
            r = nr;
        }
    }

    /// Reverse of route: subtract weight from links along the same Manhattan path.
    fn unroute(&mut self, r1: usize, c1: usize, r2: usize, c2: usize, weight: u32) {
        if r1 == r2 && c1 == c2 {
            return;
        }
        let (mut r, mut c) = (r1, c1);
        while c != c2 {
            let nc = if c2 > c { c + 1 } else { c - 1 };
            let link = Link { r1: r, c1: c, r2: r, c2: nc };
            if let Some(u) = self.usage.get_mut(&link) {
                *u = u.saturating_sub(weight);
                if *u == 0 { self.usage.remove(&link); }
            }
            c = nc;
        }
        while r != r2 {
            let nr = if r2 > r { r + 1 } else { r - 1 };
            let link = Link { r1: r, c1: c, r2: nr, c2: c };
            if let Some(u) = self.usage.get_mut(&link) {
                *u = u.saturating_sub(weight);
                if *u == 0 { self.usage.remove(&link); }
            }
            r = nr;
        }
    }

    /// Total congestion = sum of max(0, usage - 1) across all links.
    fn total_congestion(&self) -> u32 {
        self.usage.values().map(|&u| u.saturating_sub(1)).sum()
    }

    /// Max congestion on any single link.
    fn max_congestion(&self) -> u32 {
        self.usage.values().copied().max().unwrap_or(0).saturating_sub(1)
    }

    /// Number of links with congestion > 0.
    fn congested_link_count(&self) -> usize {
        self.usage.values().filter(|&&u| u > 1).count()
    }

}

// ============================================================================
// PLACEMENT STATE
// ============================================================================

#[derive(Clone, Debug)]
pub struct PlacementState {
    /// group_id -> (row, col)
    pub pos: HashMap<usize, (usize, usize)>,
    /// (row, col) -> group_id (for occupied tracking)
    occupied: HashMap<(usize, usize), usize>,
}

impl PlacementState {
    fn new() -> Self {
        Self {
            pos: HashMap::new(),
            occupied: HashMap::new(),
        }
    }

    fn place(&mut self, group_id: usize, r: usize, c: usize) {
        if let Some(old_pos) = self.pos.insert(group_id, (r, c)) {
            self.occupied.remove(&old_pos);
        }
        self.occupied.insert((r, c), group_id);
    }

    fn swap(&mut self, g1: usize, g2: usize) {
        let p1 = self.pos[&g1];
        let p2 = self.pos[&g2];
        self.pos.insert(g1, p2);
        self.pos.insert(g2, p1);
        self.occupied.insert(p1, g2);
        self.occupied.insert(p2, g1);
    }

    fn is_occupied(&self, r: usize, c: usize) -> bool {
        self.occupied.contains_key(&(r, c))
    }

    fn group_at(&self, r: usize, c: usize) -> Option<usize> {
        self.occupied.get(&(r, c)).copied()
    }
}

// ============================================================================
// COST COMPUTATION
// ============================================================================

/// Weighted cost: heavily penalize max congestion + total as tiebreaker.
fn compute_cost(problem: &PlacementProblem, state: &PlacementState) -> (f64, CostBreakdown) {
    let conns_per_cluster = problem.connections_per_cluster();
    let nc = conns_per_cluster.len().max(1);

    let mut total_congestion: u32 = 0;
    let mut total_wirelength: u32 = 0;
    let mut global_max_congestion: u32 = 0;
    let mut total_congested_links: usize = 0;
    let mut cluster_congestion_maps: Vec<CongestionMap> = Vec::with_capacity(nc);

    for cluster_conns in &conns_per_cluster {
        let mut cmap = CongestionMap::new();
        let mut wl: u32 = 0;
        for conn in cluster_conns {
            if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                (state.pos.get(&conn.src), state.pos.get(&conn.dst))
            {
                cmap.route(r1, c1, r2, c2, conn.weight);
                let dist = (r1 as i32 - r2 as i32).unsigned_abs()
                    + (c1 as i32 - c2 as i32).unsigned_abs();
                wl += dist * conn.weight;
            }
        }
        total_congestion += cmap.total_congestion();
        let mc = cmap.max_congestion();
        if mc > global_max_congestion {
            global_max_congestion = mc;
        }
        total_congested_links += cmap.congested_link_count();
        total_wirelength += wl;
        cluster_congestion_maps.push(cmap);
    }

    // Weighted combo: max_congestion dominates, total_congestion + wirelength as tiebreakers
    let cost = 1000.0 * global_max_congestion as f64
        + 10.0 * total_congestion as f64
        + 5.0 * total_wirelength as f64;

    let breakdown = CostBreakdown {
        total_wirelength,
        total_congestion,
        max_congestion: global_max_congestion,
        congested_links: total_congested_links,
        cluster_maps: cluster_congestion_maps,
    };

    (cost, breakdown)
}

struct CostBreakdown {
    total_wirelength: u32,
    total_congestion: u32,
    max_congestion: u32,
    congested_links: usize,
    #[allow(dead_code)]
    cluster_maps: Vec<CongestionMap>,
}

// ============================================================================
// SIMULATED ANNEALING
// ============================================================================

#[derive(Clone, Debug)]
pub struct PlacementResult {
    pub initial_state: PlacementState,
    pub initial_cost: f64,
    pub state: PlacementState,
    pub cost: f64,
    pub total_wirelength: u32,
    pub total_congestion: u32,
    pub max_congestion: u32,
    pub congested_links: usize,
    pub cost_history: Vec<(usize, f64)>,
    pub final_fabric: Option<CgraFabric>,
}

impl PlacementResult {
    pub fn total_cost(&self) -> f64 {
        self.cost
    }
}

/// Initial greedy placement: assign groups to first available tile of matching type.
fn initial_placement(problem: &PlacementProblem) -> PlacementState {
    let mut state = PlacementState::new();

    // Collect available tiles per type
    let mut available: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
    for ty in [TileType::IO, TileType::PMU, TileType::MU, TileType::CU, TileType::MMU] {
        let mut tiles = problem.fabric.tiles_of_type(ty);
        tiles.reverse(); // so pop() gives us top-left first
        available.insert(ty, tiles);
    }

    // Place shared groups first (only once, reuse position across clusters)
    let mut placed = std::collections::HashSet::new();
    for group in &problem.groups {
        if placed.contains(&group.id) {
            continue;
        }
        let slots = available.get_mut(&group.tile_type)
            .expect(&format!("No tiles of type {:?} available", group.tile_type));
        let pos = slots.pop()
            .expect(&format!("Ran out of {:?} tiles for group {}", group.tile_type, group.id));
        state.place(group.id, pos.0, pos.1);
        placed.insert(group.id);
    }

    state
}

/// SA configuration: tunable parameters.
pub struct AnnealConfig {
    pub cooling: f64,
    pub t_min: f64,
    pub max_seconds: f64,
    pub max_outer: usize,
    /// When true, disable full-swap moves that rearrange tile types in the grid.
    /// Use for a fixed fabric layout where only placement within columns changes.
    pub fixed_fabric: bool,
}

impl Default for AnnealConfig {
    fn default() -> Self {
        Self {
            cooling: 0.995,
            t_min: 0.01,
            max_seconds: 30.0,
            max_outer: 500,
            fixed_fabric: false,
        }
    }
}

/// Run simulated annealing to optimize placement.
pub fn anneal(problem: &PlacementProblem) -> PlacementResult {
    anneal_with_config(problem, &AnnealConfig::default())
}

/// Compute cost from a congestion map and wirelength.
fn cost_from_cmap(cmap: &CongestionMap, total_wl: u32) -> f64 {
    1000.0 * cmap.max_congestion() as f64
        + 10.0 * cmap.total_congestion() as f64
        + 5.0 * total_wl as f64
}

/// Manhattan distance between two grid positions.
fn manhattan(r1: usize, c1: usize, r2: usize, c2: usize) -> u32 {
    (r1 as i32 - r2 as i32).unsigned_abs() + (c1 as i32 - c2 as i32).unsigned_abs()
}

/// Collect the set of connection indices affected by moving a set of groups.
fn affected_conns(moved: &[usize], conns_for_group: &HashMap<usize, Vec<usize>>) -> Vec<usize> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for &g in moved {
        if let Some(idxs) = conns_for_group.get(&g) {
            for &ci in idxs {
                if seen.insert(ci) {
                    out.push(ci);
                }
            }
        }
    }
    out
}

/// Un-route a set of connections from the congestion map, returning their wirelength contribution.
fn unroute_conns(
    cmap: &mut CongestionMap,
    conn_indices: &[usize],
    connections: &[Connection],
    state: &PlacementState,
) -> u32 {
    let mut wl = 0u32;
    for &ci in conn_indices {
        let conn = &connections[ci];
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            cmap.unroute(r1, c1, r2, c2, conn.weight);
            wl += manhattan(r1, c1, r2, c2) * conn.weight;
        }
    }
    wl
}

/// Route a set of connections into the congestion map, returning their wirelength contribution.
fn route_conns(
    cmap: &mut CongestionMap,
    conn_indices: &[usize],
    connections: &[Connection],
    state: &PlacementState,
) -> u32 {
    let mut wl = 0u32;
    for &ci in conn_indices {
        let conn = &connections[ci];
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            cmap.route(r1, c1, r2, c2, conn.weight);
            wl += manhattan(r1, c1, r2, c2) * conn.weight;
        }
    }
    wl
}

/// Pick a group biased towards high-cost groups.
/// With 50% probability pick from the top 25% by cost, otherwise uniform.
fn biased_pick_group(
    group_wl: &HashMap<usize, u32>,
    group_ids: &[usize],
    rng: &mut impl rand::Rng,
) -> usize {
    if group_ids.len() <= 1 {
        return group_ids[0];
    }
    if rng.gen::<f64>() < 0.5 {
        let top_n = (group_ids.len() / 4).max(1);
        let mut sorted: Vec<usize> = group_ids.to_vec();
        sorted.sort_by(|a, b| {
            group_wl.get(b).unwrap_or(&0).cmp(&group_wl.get(a).unwrap_or(&0))
        });
        sorted[rng.gen_range(0..top_n)]
    } else {
        group_ids[rng.gen_range(0..group_ids.len())]
    }
}

/// Run simulated annealing with custom configuration.
/// Uses incremental cost evaluation and biased move selection.
/// Includes cross-type "full swap" moves that co-optimize fabric layout.
pub fn anneal_with_config(problem: &PlacementProblem, config: &AnnealConfig) -> PlacementResult {
    let start_time = std::time::Instant::now();
    let mut rng = rand::thread_rng();
    let mut fabric = problem.fabric.clone();
    let mut local_problem = problem.clone();
    let mut state = initial_placement(&local_problem);

    let initial_state = state.clone();

    // --- Pre-build adjacency index: group_id -> connection indices ---
    let mut conns_for_group: HashMap<usize, Vec<usize>> = HashMap::new();
    for (ci, conn) in problem.connections.iter().enumerate() {
        conns_for_group.entry(conn.src).or_default().push(ci);
        conns_for_group.entry(conn.dst).or_default().push(ci);
    }

    // --- Build initial congestion map + wirelength ---
    let mut cmap = CongestionMap::new();
    let mut total_wl: u32 = 0;
    for conn in &problem.connections {
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            cmap.route(r1, c1, r2, c2, conn.weight);
            total_wl += manhattan(r1, c1, r2, c2) * conn.weight;
        }
    }
    let mut current_cost = cost_from_cmap(&cmap, total_wl);
    let initial_cost = current_cost;

    let mut best_state = state.clone();
    let mut best_cost = current_cost;
    let mut best_fabric = fabric.clone();
    let mut best_cmap = cmap.clone();
    let mut best_wl = total_wl;

    // --- Per-group wirelength for biased selection ---
    let mut group_wl: HashMap<usize, u32> = HashMap::new();
    for conn in &problem.connections {
        if let (Some(&(r1, c1)), Some(&(r2, c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
            let d = manhattan(r1, c1, r2, c2) * conn.weight;
            *group_wl.entry(conn.src).or_insert(0) += d;
            *group_wl.entry(conn.dst).or_insert(0) += d;
        }
    }

    // --- Build per-type group lists ---
    let mut groups_by_type: HashMap<TileType, Vec<usize>> = HashMap::new();
    for g in &problem.groups {
        groups_by_type.entry(g.tile_type).or_default().push(g.id);
    }
    let empty_tiles_by_type = |state: &PlacementState, fabric: &CgraFabric| -> HashMap<TileType, Vec<(usize, usize)>> {
        let mut emp: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
        for (r, row) in fabric.grid.iter().enumerate() {
            for (c, &ty) in row.iter().enumerate() {
                if !state.is_occupied(r, c) {
                    emp.entry(ty).or_default().push((r, c));
                }
            }
        }
        emp
    };

    let mut_pos = if config.fixed_fabric { vec![] } else { mutable_positions(&fabric) };
    // SA parameters
    let n_groups = problem.groups.len();
    let t_init = (current_cost * 0.1).max(10.0);
    let inner_iters = (n_groups * 4).max(50);

    let mut temperature = t_init;
    let mut cost_history: Vec<(usize, f64)> = Vec::new();
    cost_history.push((0, current_cost));

    let mut total_iters: usize = 0;
    let mut accepted: usize = 0;
    let mut rejected: usize = 0;

    println!("=== Simulated Annealing Placer (incremental + biased) ===");
    println!("Groups: {}, Connections: {}, Clusters: {}",
        n_groups, problem.connections.len(), problem.num_clusters());
    println!("Fabric: {}x{}, mutable positions: {}",
        problem.fabric.rows(), problem.fabric.cols(), mut_pos.len());
    println!("Initial cost: {:.1} (WL={}, MaxCong={}, TotalCong={}, CongLinks={})",
        current_cost, total_wl, cmap.max_congestion(), cmap.total_congestion(), cmap.congested_link_count());
    println!("T_init={:.2}, T_min={:.4}, inner_iters={}, max_sec={:.0}",
        t_init, config.t_min, inner_iters, config.max_seconds);

    let mut outer = 0;
    loop {
        let elapsed = start_time.elapsed().as_secs_f64();
        if elapsed > config.max_seconds {
            println!("  Time limit reached at outer iteration {} ({:.1}s), {:.0} iter/s",
                outer, elapsed, total_iters as f64 / elapsed);
            break;
        }
        let frac = (elapsed / config.max_seconds).min(1.0);
        temperature = t_init * (config.t_min / t_init).powf(frac);

        let mut outer_accepted = 0;
        for _ in 0..inner_iters {
            total_iters += 1;

            let move_kind = rng.gen_range(0..100);

            if move_kind < 20 && !mut_pos.is_empty() {
                // FULL SWAP: swap tile types + occupants at two non-IO positions
                let ia = rng.gen_range(0..mut_pos.len());
                let ib = rng.gen_range(0..mut_pos.len());
                if ia == ib { continue; }
                let (ra, ca) = mut_pos[ia];
                let (rb, cb) = mut_pos[ib];

                let ty_a = fabric.grid[ra][ca];
                let ty_b = fabric.grid[rb][cb];
                if ty_a == ty_b { continue; }

                let g_a = state.group_at(ra, ca);
                let g_b = state.group_at(rb, cb);

                // Collect affected groups
                let mut moved: Vec<usize> = Vec::new();
                if let Some(ga) = g_a { moved.push(ga); }
                if let Some(gb) = g_b { moved.push(gb); }
                let aff = affected_conns(&moved, &conns_for_group);

                // Unroute affected connections
                let old_aff_wl = unroute_conns(&mut cmap, &aff, &problem.connections, &state);
                total_wl -= old_aff_wl;

                // Apply move
                fabric.grid[ra][ca] = ty_b;
                fabric.grid[rb][cb] = ty_a;
                if let Some(ga) = g_a { state.pos.remove(&ga); }
                if let Some(gb) = g_b { state.pos.remove(&gb); }
                state.occupied.remove(&(ra, ca));
                state.occupied.remove(&(rb, cb));
                if let Some(ga) = g_a { state.place(ga, rb, cb); }
                if let Some(gb) = g_b { state.place(gb, ra, ca); }

                // Re-route affected connections
                let new_aff_wl = route_conns(&mut cmap, &aff, &problem.connections, &state);
                total_wl += new_aff_wl;

                let new_cost = cost_from_cmap(&cmap, total_wl);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    // Update per-group wirelength for affected groups
                    for &g in &moved {
                        group_wl.insert(g, 0);
                    }
                    for &ci in &aff {
                        let conn = &problem.connections[ci];
                        if let (Some(&(r1,c1)), Some(&(r2,c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
                            let d = manhattan(r1,c1,r2,c2) * conn.weight;
                            *group_wl.entry(conn.src).or_insert(0) += d;
                            *group_wl.entry(conn.dst).or_insert(0) += d;
                        }
                    }
                    accepted += 1;
                    outer_accepted += 1;
                } else {
                    // Undo: unroute new, undo move, re-route old
                    let _new_wl = unroute_conns(&mut cmap, &aff, &problem.connections, &state);
                    total_wl -= new_aff_wl;

                    fabric.grid[ra][ca] = ty_a;
                    fabric.grid[rb][cb] = ty_b;
                    if let Some(ga) = g_a { state.pos.remove(&ga); }
                    if let Some(gb) = g_b { state.pos.remove(&gb); }
                    state.occupied.remove(&(ra, ca));
                    state.occupied.remove(&(rb, cb));
                    if let Some(ga) = g_a { state.place(ga, ra, ca); }
                    if let Some(gb) = g_b { state.place(gb, rb, cb); }

                    let _old_wl = route_conns(&mut cmap, &aff, &problem.connections, &state);
                    total_wl += old_aff_wl;

                    rejected += 1;
                }
            } else if move_kind < 70 {
                // PLACEMENT SWAP: biased selection of two groups of the same type
                let types_with_multiple: Vec<TileType> = groups_by_type.iter()
                    .filter(|(_, gs)| gs.len() >= 2)
                    .map(|(&ty, _)| ty)
                    .collect();
                if types_with_multiple.is_empty() { continue; }

                let ty = types_with_multiple[rng.gen_range(0..types_with_multiple.len())];
                let gs = &groups_by_type[&ty];
                let g1 = biased_pick_group(&group_wl, gs, &mut rng);
                let g2 = gs[rng.gen_range(0..gs.len())];
                if g1 == g2 { continue; }

                let moved = [g1, g2];
                let aff = affected_conns(&moved, &conns_for_group);

                let old_aff_wl = unroute_conns(&mut cmap, &aff, &problem.connections, &state);
                total_wl -= old_aff_wl;

                state.swap(g1, g2);

                let new_aff_wl = route_conns(&mut cmap, &aff, &problem.connections, &state);
                total_wl += new_aff_wl;

                let new_cost = cost_from_cmap(&cmap, total_wl);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    for &g in &moved {
                        group_wl.insert(g, 0);
                    }
                    for &ci in &aff {
                        let conn = &problem.connections[ci];
                        if let (Some(&(r1,c1)), Some(&(r2,c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
                            let d = manhattan(r1,c1,r2,c2) * conn.weight;
                            *group_wl.entry(conn.src).or_insert(0) += d;
                            *group_wl.entry(conn.dst).or_insert(0) += d;
                        }
                    }
                    accepted += 1;
                    outer_accepted += 1;
                } else {
                    let _new_wl = unroute_conns(&mut cmap, &aff, &problem.connections, &state);
                    total_wl -= new_aff_wl;
                    state.swap(g1, g2);
                    let _old_wl = route_conns(&mut cmap, &aff, &problem.connections, &state);
                    total_wl += old_aff_wl;
                    rejected += 1;
                }
            } else {
                // MOVE TO EMPTY: biased group selection, move to empty tile of same type
                let empties = empty_tiles_by_type(&state, &fabric);
                let types_with_empties: Vec<TileType> = groups_by_type.iter()
                    .filter(|(&ty, _)| empties.get(&ty).map_or(false, |e| !e.is_empty()))
                    .map(|(&ty, _)| ty)
                    .collect();

                if types_with_empties.is_empty() { continue; }

                let ty = types_with_empties[rng.gen_range(0..types_with_empties.len())];
                let gs = &groups_by_type[&ty];
                let g = biased_pick_group(&group_wl, gs, &mut rng);
                let empty_list = &empties[&ty];
                let new_pos = empty_list[rng.gen_range(0..empty_list.len())];
                let old_pos = state.pos[&g];

                let moved = [g];
                let aff = affected_conns(&moved, &conns_for_group);

                let old_aff_wl = unroute_conns(&mut cmap, &aff, &problem.connections, &state);
                total_wl -= old_aff_wl;

                state.occupied.remove(&old_pos);
                state.place(g, new_pos.0, new_pos.1);

                let new_aff_wl = route_conns(&mut cmap, &aff, &problem.connections, &state);
                total_wl += new_aff_wl;

                let new_cost = cost_from_cmap(&cmap, total_wl);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    for &g in &moved {
                        group_wl.insert(g, 0);
                    }
                    for &ci in &aff {
                        let conn = &problem.connections[ci];
                        if let (Some(&(r1,c1)), Some(&(r2,c2))) = (state.pos.get(&conn.src), state.pos.get(&conn.dst)) {
                            let d = manhattan(r1,c1,r2,c2) * conn.weight;
                            *group_wl.entry(conn.src).or_insert(0) += d;
                            *group_wl.entry(conn.dst).or_insert(0) += d;
                        }
                    }
                    accepted += 1;
                    outer_accepted += 1;
                } else {
                    let _new_wl = unroute_conns(&mut cmap, &aff, &problem.connections, &state);
                    total_wl -= new_aff_wl;
                    state.occupied.remove(&new_pos);
                    state.place(g, old_pos.0, old_pos.1);
                    let _old_wl = route_conns(&mut cmap, &aff, &problem.connections, &state);
                    total_wl += old_aff_wl;
                    rejected += 1;
                }
            }

            // Track best
            if current_cost < best_cost {
                best_state = state.clone();
                best_cost = current_cost;
                best_fabric = fabric.clone();
                best_cmap = cmap.clone();
                best_wl = total_wl;
            }

            // Periodic verification in debug builds
            #[cfg(debug_assertions)]
            if total_iters % 5000 == 0 {
                local_problem.fabric = fabric.clone();
                let (verify_cost, _) = compute_cost(&local_problem, &state);
                assert!(
                    (verify_cost - current_cost).abs() < 1.0,
                    "Incremental cost drift: incremental={:.1}, full={:.1}, iter={}",
                    current_cost, verify_cost, total_iters
                );
            }
        }

        cost_history.push((total_iters, current_cost));

        if outer % 100 == 0 {
            let rate = if accepted + rejected > 0 {
                accepted as f64 / (accepted + rejected) as f64
            } else {
                0.0
            };
            println!("  Outer {}: T={:.4}, cost={:.1}, best={:.1}, accept_rate={:.3}",
                outer, temperature, current_cost, best_cost, rate);
        }
        outer += 1;

        if outer > 200 && outer_accepted == 0 {
            println!("  Frozen at outer iteration {} (no accepts in inner loop)", outer);
            break;
        }
    }

    // Final verification with full cost computation
    local_problem.fabric = best_fabric.clone();
    let (verify_cost, final_breakdown) = compute_cost(&local_problem, &best_state);

    let elapsed = start_time.elapsed().as_secs_f64();
    println!("\n=== Placement Result ({:.2}s, {:.0} iter/s) ===", elapsed, total_iters as f64 / elapsed);
    println!("Total iterations: {}", total_iters);
    println!("Accepted: {}, Rejected: {}", accepted, rejected);
    println!("Final cost: {:.1} (verified: {:.1})", best_cost, verify_cost);
    println!("  Wirelength:      {}", final_breakdown.total_wirelength);
    println!("  Total congestion: {}", final_breakdown.total_congestion);
    println!("  Max congestion:   {}", final_breakdown.max_congestion);
    println!("  Congested links:  {}", final_breakdown.congested_links);

    PlacementResult {
        initial_state,
        initial_cost,
        state: best_state,
        cost: best_cost,
        total_wirelength: final_breakdown.total_wirelength,
        total_congestion: final_breakdown.total_congestion,
        max_congestion: final_breakdown.max_congestion,
        congested_links: final_breakdown.congested_links,
        cost_history,
        final_fabric: Some(best_fabric),
    }
}

// ============================================================================
// CO-OPTIMIZATION: JOINTLY OPTIMIZE FABRIC LAYOUT + PLACEMENT
// ============================================================================

/// Result of co-optimization: includes the optimized fabric.
#[derive(Clone, Debug)]
pub struct CoOptResult {
    pub initial_fabric: CgraFabric,
    pub final_fabric: CgraFabric,
    pub placement: PlacementResult,
}

/// Verify every placed group sits on a tile of matching type.
fn assert_placement_legal(fabric: &CgraFabric, state: &PlacementState, groups: &[GroupInfo]) {
    for g in groups {
        if let Some(&(r, c)) = state.pos.get(&g.id) {
            let tile_ty = fabric.tile_type_at(r, c);
            assert_eq!(
                g.tile_type, tile_ty,
                "Group {} (type {:?}) placed on tile ({},{}) of type {:?}",
                g.id, g.tile_type, r, c, tile_ty
            );
        }
    }
}

/// Returns non-IO positions that participate in full swaps.
fn mutable_positions(fabric: &CgraFabric) -> Vec<(usize, usize)> {
    let rows = fabric.rows();
    let cols = fabric.cols();
    (0..rows)
        .flat_map(|r| (0..cols).map(move |c| (r, c)))
        .filter(|&(r, c)| fabric.grid[r][c] != TileType::Reserved)
        .collect()
}

/// Co-optimize fabric layout and placement jointly via two move types:
///
/// 1. **Full swap**: pick two non-IO positions, swap their tile types AND
///    occupants together. Always legal -- the group travels with its type.
///    This changes the fabric layout.
///
/// 2. **Placement swap**: pick two groups of the same tile type, swap their
///    positions. Tile types unchanged. This optimizes placement within a
///    fixed layout.
pub fn anneal_co_optimize(
    problem: &PlacementProblem,
    config: &AnnealConfig,
) -> CoOptResult {
    let start_time = std::time::Instant::now();
    let mut rng = rand::thread_rng();

    let initial_fabric = problem.fabric.clone();
    let mut fabric = problem.fabric.clone();
    let mut problem = problem.clone();

    let mut state = initial_placement(&problem);
    let (mut current_cost, breakdown) = compute_cost(&problem, &state);

    let initial_state = state.clone();
    let initial_cost = current_cost;
    let mut best_state = state.clone();
    let mut best_fabric = fabric.clone();
    let mut best_cost = current_cost;

    let mut_pos = mutable_positions(&fabric);

    let n_groups = problem.groups.len();
    let t_init = (current_cost * 0.1).max(10.0);
    let inner_iters = (n_groups * 4).max(50);

    let mut temperature = t_init;
    let mut cost_history: Vec<(usize, f64)> = Vec::new();
    cost_history.push((0, current_cost));

    let mut total_iters: usize = 0;
    let mut accepted: usize = 0;
    let mut rejected: usize = 0;
    let mut full_swaps_accepted: usize = 0;
    let mut placement_swaps_accepted: usize = 0;

    println!("=== Co-Optimization: Fabric Layout + Placement ===");
    println!("Groups: {}, Connections: {}", n_groups, problem.connections.len());
    println!("Fabric: {}x{}, mutable positions: {}",
        fabric.rows(), fabric.cols(), mut_pos.len());
    println!("Initial cost: {:.1} (WL={}, Cong={}, MaxCong={})",
        current_cost, breakdown.total_wirelength, breakdown.total_congestion, breakdown.max_congestion);

    let groups_by_type: HashMap<TileType, Vec<usize>> = {
        let mut m: HashMap<TileType, Vec<usize>> = HashMap::new();
        for g in &problem.groups { m.entry(g.tile_type).or_default().push(g.id); }
        m
    };

    assert_placement_legal(&fabric, &state, &problem.groups);

    for outer in 0..config.max_outer {
        if temperature < config.t_min { break; }
        if start_time.elapsed().as_secs_f64() > config.max_seconds {
            println!("  Time limit at outer {} ({:.1}s)", outer, start_time.elapsed().as_secs_f64());
            break;
        }

        let mut outer_accepted = 0;
        for _ in 0..inner_iters {
            total_iters += 1;
            let move_kind = rng.gen_range(0..100);

            if move_kind < 40 {
                // FULL SWAP: swap tile type + occupant at two non-IO positions
                // Always legal: group travels with its tile type.
                let ia = rng.gen_range(0..mut_pos.len());
                let ib = rng.gen_range(0..mut_pos.len());
                if ia == ib { continue; }
                let (ra, ca) = mut_pos[ia];
                let (rb, cb) = mut_pos[ib];

                let ty_a = fabric.grid[ra][ca];
                let ty_b = fabric.grid[rb][cb];
                let g_a = state.group_at(ra, ca);
                let g_b = state.group_at(rb, cb);

                if ty_a == ty_b && g_a == g_b { continue; }

                // Apply: clear both cells, then set swapped values
                fabric.grid[ra][ca] = ty_b;
                fabric.grid[rb][cb] = ty_a;
                problem.fabric = fabric.clone();

                // Clear both positions from state completely
                if let Some(ga) = g_a { state.pos.remove(&ga); }
                if let Some(gb) = g_b { state.pos.remove(&gb); }
                state.occupied.remove(&(ra, ca));
                state.occupied.remove(&(rb, cb));

                // Re-place with swapped positions
                if let Some(ga) = g_a { state.place(ga, rb, cb); }
                if let Some(gb) = g_b { state.place(gb, ra, ca); }

                let (new_cost, _) = compute_cost(&problem, &state);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    accepted += 1;
                    outer_accepted += 1;
                    full_swaps_accepted += 1;
                } else {
                    // Undo: restore tile types
                    fabric.grid[ra][ca] = ty_a;
                    fabric.grid[rb][cb] = ty_b;
                    problem.fabric = fabric.clone();

                    // Clear both positions, restore original occupants
                    if let Some(ga) = g_a { state.pos.remove(&ga); }
                    if let Some(gb) = g_b { state.pos.remove(&gb); }
                    state.occupied.remove(&(ra, ca));
                    state.occupied.remove(&(rb, cb));

                    if let Some(ga) = g_a { state.place(ga, ra, ca); }
                    if let Some(gb) = g_b { state.place(gb, rb, cb); }

                    rejected += 1;
                }
            } else {
                // PLACEMENT SWAP: swap two groups of the same type (fabric unchanged)
                let types_with_multiple: Vec<TileType> = groups_by_type.iter()
                    .filter(|(_, gs)| gs.len() >= 2)
                    .map(|(&ty, _)| ty)
                    .collect();
                if types_with_multiple.is_empty() { continue; }

                let ty = types_with_multiple[rng.gen_range(0..types_with_multiple.len())];
                let gs = &groups_by_type[&ty];
                let i = rng.gen_range(0..gs.len());
                let j = rng.gen_range(0..gs.len());
                if i == j { continue; }

                state.swap(gs[i], gs[j]);
                let (new_cost, _) = compute_cost(&problem, &state);
                let delta = new_cost - current_cost;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_cost = new_cost;
                    accepted += 1;
                    outer_accepted += 1;
                    placement_swaps_accepted += 1;
                } else {
                    state.swap(gs[i], gs[j]);
                    rejected += 1;
                }
            }

            // Verify legality after every move (debug only)
            #[cfg(debug_assertions)]
            {
                for g in &problem.groups {
                    if let Some(&(r, c)) = state.pos.get(&g.id) {
                        let tile_ty = fabric.grid[r][c];
                        if g.tile_type != tile_ty {
                            // Check if pos and occupied are consistent
                            let occ = state.occupied.get(&(r, c));
                            panic!(
                                "ILLEGAL after iter {}, move_kind={}:\n  \
                                 group {} ({:?}) at ({},{}) on {:?} tile\n  \
                                 occupied({},{})={:?}\n  \
                                 pos entries: {:?}",
                                total_iters, move_kind, g.id, g.tile_type, r, c, tile_ty,
                                r, c, occ,
                                state.pos.iter().filter(|(_,&p)| p == (r,c)).collect::<Vec<_>>()
                            );
                        }
                    }
                }
            }

            if current_cost < best_cost {
                best_state = state.clone();
                best_fabric = fabric.clone();
                best_cost = current_cost;
            }
        }

        temperature *= config.cooling;
        cost_history.push((total_iters, current_cost));

        if outer % 100 == 0 {
            let rate = if accepted + rejected > 0 {
                accepted as f64 / (accepted + rejected) as f64
            } else { 0.0 };
            println!("  Outer {}: T={:.4}, cost={:.1}, best={:.1}, accept={:.3}, full_swaps={}, place_swaps={}",
                outer, temperature, current_cost, best_cost, rate,
                full_swaps_accepted, placement_swaps_accepted);
        }

        if outer > 200 && outer_accepted == 0 {
            println!("  Frozen at outer {}", outer);
            break;
        }
    }

    // Verify legality of best solution
    problem.fabric = best_fabric.clone();
    assert_placement_legal(&best_fabric, &best_state, &problem.groups);

    let (_, final_breakdown) = compute_cost(&problem, &best_state);

    let elapsed = start_time.elapsed().as_secs_f64();
    println!("\n=== Co-Optimization Result ({:.2}s) ===", elapsed);
    println!("Total iterations: {}", total_iters);
    println!("Full swaps accepted: {}, Placement swaps accepted: {}",
        full_swaps_accepted, placement_swaps_accepted);
    println!("Final cost: {:.1}", best_cost);
    println!("  Wirelength:      {}", final_breakdown.total_wirelength);
    println!("  Total congestion: {}", final_breakdown.total_congestion);
    println!("  Max congestion:   {}", final_breakdown.max_congestion);
    println!("  Congested links:  {}", final_breakdown.congested_links);

    println!("\nInitial fabric:");
    print!("{}", initial_fabric);
    println!("Optimized fabric:");
    print!("{}", best_fabric);

    CoOptResult {
        initial_fabric,
        final_fabric: best_fabric.clone(),
        placement: PlacementResult {
            initial_state,
            initial_cost,
            state: best_state,
            cost: best_cost,
            total_wirelength: final_breakdown.total_wirelength,
            total_congestion: final_breakdown.total_congestion,
            max_congestion: final_breakdown.max_congestion,
            congested_links: final_breakdown.congested_links,
            cost_history,
            final_fabric: Some(best_fabric),
        },
    }
}

// ============================================================================
// MULTI-PROGRAM CO-OPTIMIZATION
// ============================================================================

pub struct MultiCoOptResult {
    pub initial_fabric: CgraFabric,
    pub final_fabric: CgraFabric,
    pub per_program: Vec<(f64, f64)>,
    pub states: Vec<PlacementState>,
    pub cost_history: Vec<(usize, f64)>,
}

/// Co-optimize a shared fabric layout across multiple programs that
/// run independently on the same hardware.
///
/// Two move types:
/// - **Fabric swap**: swap tile types (and any occupant) at two positions.
///   Applied to ALL programs' placement states simultaneously.
/// - **Placement swap**: swap two groups of the same type within ONE program.
///   Only affects that program's cost.
///
/// Cost = sum of per-program placement costs.
pub fn multi_program_co_optimize(
    fabric: &CgraFabric,
    programs: &[PlacementProblem],
    config: &AnnealConfig,
) -> MultiCoOptResult {
    let start_time = std::time::Instant::now();
    let mut rng = rand::thread_rng();

    let initial_fabric = fabric.clone();
    let mut fabric = fabric.clone();
    let n_progs = programs.len();

    let mut problems: Vec<PlacementProblem> = programs.to_vec();
    for p in &mut problems { p.fabric = fabric.clone(); }

    let mut states: Vec<PlacementState> = problems.iter()
        .map(|p| initial_placement(p))
        .collect();

    let initial_costs: Vec<f64> = (0..n_progs)
        .map(|i| compute_cost(&problems[i], &states[i]).0)
        .collect();
    let mut current_costs = initial_costs.clone();
    let mut current_total: f64 = current_costs.iter().sum();
    let initial_total = current_total;

    let mut best_total = current_total;
    let mut best_fabric = fabric.clone();
    let mut best_states = states.clone();
    let mut best_costs = current_costs.clone();

    let mut_pos = mutable_positions(&fabric);

    let n_groups_total: usize = problems.iter().map(|p| p.groups.len()).sum();
    let inner_iters = (n_groups_total * 2).max(100);

    let groups_by_type: Vec<HashMap<TileType, Vec<usize>>> = problems.iter()
        .map(|p| {
            let mut m: HashMap<TileType, Vec<usize>> = HashMap::new();
            for g in &p.groups { m.entry(g.tile_type).or_default().push(g.id); }
            m
        })
        .collect();

    let mut cost_history: Vec<(usize, f64)> = vec![(0, current_total)];
    let mut total_iters: usize = 0;
    let mut fabric_swaps = 0usize;
    let mut place_swaps = 0usize;

    println!("=== Multi-Program Fabric Co-Optimization ===");
    println!("Programs: {}, Total groups: {}, Mutable positions: {}",
        n_progs, n_groups_total, mut_pos.len());
    for (i, c) in initial_costs.iter().enumerate() {
        println!("  Program {}: {} groups, {} connections, cost={:.0}",
            i, problems[i].groups.len(), problems[i].connections.len(), c);
    }
    println!("Initial combined cost: {:.0}", initial_total);

    let t_init = (current_total * 0.05).max(10.0);

    loop {
        let elapsed = start_time.elapsed().as_secs_f64();
        if elapsed > config.max_seconds { break; }
        let frac = (elapsed / config.max_seconds).min(1.0);
        let temperature = t_init * (0.01_f64 / t_init).powf(frac);

        for _ in 0..inner_iters {
            total_iters += 1;
            let move_kind = rng.gen_range(0..100);

            if move_kind < 40 && !mut_pos.is_empty() {
                // FABRIC SWAP: swap tile types + occupants at two positions
                // across ALL programs
                let ia = rng.gen_range(0..mut_pos.len());
                let ib = rng.gen_range(0..mut_pos.len());
                if ia == ib { continue; }
                let (ra, ca) = mut_pos[ia];
                let (rb, cb) = mut_pos[ib];
                let ty_a = fabric.grid[ra][ca];
                let ty_b = fabric.grid[rb][cb];
                if ty_a == ty_b { continue; }

                // Apply fabric swap
                fabric.grid[ra][ca] = ty_b;
                fabric.grid[rb][cb] = ty_a;

                // For each program, move occupants with their tile types
                let mut old_occupants: Vec<(Option<usize>, Option<usize>)> = Vec::with_capacity(n_progs);
                for i in 0..n_progs {
                    let g_a = states[i].group_at(ra, ca);
                    let g_b = states[i].group_at(rb, cb);
                    old_occupants.push((g_a, g_b));

                    if let Some(ga) = g_a { states[i].pos.remove(&ga); }
                    if let Some(gb) = g_b { states[i].pos.remove(&gb); }
                    states[i].occupied.remove(&(ra, ca));
                    states[i].occupied.remove(&(rb, cb));
                    if let Some(ga) = g_a { states[i].place(ga, rb, cb); }
                    if let Some(gb) = g_b { states[i].place(gb, ra, ca); }
                    problems[i].fabric = fabric.clone();
                }

                let new_costs: Vec<f64> = (0..n_progs)
                    .map(|i| compute_cost(&problems[i], &states[i]).0)
                    .collect();
                let new_total: f64 = new_costs.iter().sum();
                let delta = new_total - current_total;

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_costs = new_costs;
                    current_total = new_total;
                    fabric_swaps += 1;
                } else {
                    // Undo
                    fabric.grid[ra][ca] = ty_a;
                    fabric.grid[rb][cb] = ty_b;
                    for i in 0..n_progs {
                        let (g_a, g_b) = old_occupants[i];
                        if let Some(ga) = g_a { states[i].pos.remove(&ga); }
                        if let Some(gb) = g_b { states[i].pos.remove(&gb); }
                        states[i].occupied.remove(&(ra, ca));
                        states[i].occupied.remove(&(rb, cb));
                        if let Some(ga) = g_a { states[i].place(ga, ra, ca); }
                        if let Some(gb) = g_b { states[i].place(gb, rb, cb); }
                        problems[i].fabric = fabric.clone();
                    }
                }
            } else {
                // PLACEMENT SWAP: pick one program, swap two same-type groups
                let prog_idx = rng.gen_range(0..n_progs);
                let gbt = &groups_by_type[prog_idx];
                let types_multi: Vec<TileType> = gbt.iter()
                    .filter(|(_, gs)| gs.len() >= 2)
                    .map(|(&ty, _)| ty)
                    .collect();
                if types_multi.is_empty() { continue; }

                let ty = types_multi[rng.gen_range(0..types_multi.len())];
                let gs = &gbt[&ty];
                let i = rng.gen_range(0..gs.len());
                let j = rng.gen_range(0..gs.len());
                if i == j { continue; }

                states[prog_idx].swap(gs[i], gs[j]);
                let new_cost = compute_cost(&problems[prog_idx], &states[prog_idx]).0;
                let delta = new_cost - current_costs[prog_idx];

                if delta < 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
                    current_total += delta;
                    current_costs[prog_idx] = new_cost;
                    place_swaps += 1;
                } else {
                    states[prog_idx].swap(gs[i], gs[j]);
                }
            }

            if current_total < best_total {
                best_total = current_total;
                best_fabric = fabric.clone();
                best_states = states.clone();
                best_costs = current_costs.clone();
            }
        }

        cost_history.push((total_iters, current_total));

        if total_iters % 500_000 < inner_iters {
            let elapsed = start_time.elapsed().as_secs_f64();
            println!("  {:.0}s | iter {:>8} | best {:.0} | cur {:.0} | fab_swaps {} | place_swaps {}",
                elapsed, total_iters, best_total, current_total, fabric_swaps, place_swaps);
        }
    }

    let elapsed = start_time.elapsed().as_secs_f64();
    println!("\n=== Multi-Program Co-Opt Result ({:.1}s, {} iters) ===", elapsed, total_iters);
    println!("Improvement: {:.0} -> {:.0} ({:.1}% reduction)",
        initial_total, best_total, (1.0 - best_total / initial_total) * 100.0);
    for (i, (&ic, &fc)) in initial_costs.iter().zip(best_costs.iter()).enumerate() {
        println!("  Program {}: {:.0} -> {:.0}", i, ic, fc);
    }
    println!("Fabric swaps accepted: {}, Placement swaps accepted: {}", fabric_swaps, place_swaps);

    println!("\nOptimized fabric:");
    print!("{}", best_fabric);

    MultiCoOptResult {
        initial_fabric,
        final_fabric: best_fabric,
        per_program: initial_costs.into_iter().zip(best_costs.into_iter()).collect(),
        states: best_states,
        cost_history,
    }
}

// ============================================================================
// VISUALIZATION
// ============================================================================

impl PlacementResult {
    /// Print an ASCII grid showing group placement on the fabric.
    pub fn print_ascii(&self, fabric: &CgraFabric, _groups: &[GroupInfo]) {
        println!("\n=== Placement Grid ===");
        // Header
        print!("     ");
        for c in 0..fabric.cols() {
            print!("{:>6}", format!("c{}", c));
        }
        println!();

        for r in 0..fabric.rows() {
            print!("r{:<3} ", r);
            for c in 0..fabric.cols() {
                let tile_ty = fabric.tile_type_at(r, c);
                if let Some(gid) = self.state.group_at(r, c) {
                    print!("{:>3}{:<3}", tile_ty.short_name(), format!("g{}", gid));
                } else {
                    print!("{:>4}  ", format!("[{}]", tile_ty.short_name()));
                }
            }
            println!();
        }
    }

    /// Print the congestion heatmap for each cluster.
    pub fn print_congestion_heatmap(&self, problem: &PlacementProblem) {
        let conns_per_cluster = problem.connections_per_cluster();
        let nc = conns_per_cluster.len().max(1);

        for cluster_idx in 0..nc {
            println!("\n=== Congestion Heatmap (Cluster {}) ===", cluster_idx);
            let mut cmap = CongestionMap::new();
            for conn in &conns_per_cluster[cluster_idx] {
                if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                    (self.state.pos.get(&conn.src), self.state.pos.get(&conn.dst))
                {
                    cmap.route(r1, c1, r2, c2, conn.weight);
                }
            }

            // Build horizontal and vertical usage grids
            let rows = problem.fabric.rows();
            let cols = problem.fabric.cols();

            // Print with inline horizontal congestion
            print!("     ");
            for c in 0..cols {
                print!("{:>4}   ", format!("c{}", c));
            }
            println!();

            for r in 0..rows {
                // Tile row
                print!("r{:<3} ", r);
                for c in 0..cols {
                    let tile_ty = problem.fabric.tile_type_at(r, c);
                    if let Some(gid) = self.state.group_at(r, c) {
                        print!("[g{:<2}]", gid);
                    } else {
                        print!("[{:>2} ]", tile_ty.short_name());
                    }
                    // Horizontal link to the right
                    if c + 1 < cols {
                        let link = Link { r1: r, c1: c, r2: r, c2: c + 1 };
                        let rev = Link { r1: r, c1: c + 1, r2: r, c2: c };
                        let u = cmap.usage.get(&link).copied().unwrap_or(0)
                            + cmap.usage.get(&rev).copied().unwrap_or(0);
                        if u > 1 {
                            print!("-{}-", u);
                        } else if u == 1 {
                            print!("---");
                        } else {
                            print!("   ");
                        }
                    }
                }
                println!();

                // Vertical links below this row
                if r + 1 < rows {
                    print!("     ");
                    for c in 0..cols {
                        let link = Link { r1: r, c1: c, r2: r + 1, c2: c };
                        let rev = Link { r1: r + 1, c1: c, r2: r, c2: c };
                        let u = cmap.usage.get(&link).copied().unwrap_or(0)
                            + cmap.usage.get(&rev).copied().unwrap_or(0);
                        if u > 1 {
                            print!("  {}    ", u);
                        } else if u == 1 {
                            print!("  |    ", );
                        } else {
                            print!("       ");
                        }
                    }
                    println!();
                }
            }
        }
    }

    /// Print the cost history for plotting convergence.
    /// Shows the best-so-far cost (monotone decreasing) at sampled points.
    pub fn print_cost_history(&self) {
        println!("\n=== SA Convergence (iteration, best_cost, current_cost) ===");
        let n = self.cost_history.len();
        let step = (n / 30).max(1);
        let initial = self.cost_history[0].1;
        let final_best = self.cost;
        let mut best_so_far = initial;
        for (i, &(iter, cost)) in self.cost_history.iter().enumerate() {
            if cost < best_so_far {
                best_so_far = cost;
            }
            if i % step == 0 || i == n - 1 {
                let bar_len = ((best_so_far - final_best) / (initial - final_best).max(1.0) * 40.0) as usize;
                let bar_len = 40usize.saturating_sub(bar_len);
                let bar: String = std::iter::repeat('#').take(bar_len).collect();
                println!("  {:>6} | best {:>8.0} | cur {:>8.0} | {}", iter, best_so_far, cost, bar);
            }
        }
        println!("  Improvement: {:.1} -> {:.1} ({:.1}% reduction)",
            initial, final_best,
            (1.0 - final_best / initial) * 100.0);
    }

    /// Write DOT files for initial and final placement.
    /// Produces two files: `{prefix}_initial.dot` and `{prefix}_final.dot`.
    pub fn write_dot_files(&self, prefix: &str, problem: &PlacementProblem) {
        let initial_dot = Self::generate_dot(&self.initial_state, problem, self.initial_cost);
        let final_dot = Self::generate_dot(&self.state, problem, self.cost);

        let p1 = format!("{}_initial.dot", prefix);
        let p2 = format!("{}_final.dot", prefix);
        match std::fs::write(&p1, &initial_dot) {
            Ok(_) => println!("Initial placement DOT written to {}", p1),
            Err(e) => eprintln!("Failed to write {}: {}", p1, e),
        }
        match std::fs::write(&p2, &final_dot) {
            Ok(_) => println!("Final placement DOT written to {}", p2),
            Err(e) => eprintln!("Failed to write {}: {}", p2, e),
        }

        Self::render_dot_to_pdf(&p1);
        Self::render_dot_to_pdf(&p2);
    }

    fn render_dot_to_pdf(dot_path: &str) {
        let pdf_path = dot_path.replace(".dot", ".pdf");
        match std::process::Command::new("neato")
            .args(["-n", "-Tpdf", dot_path, "-o", &pdf_path])
            .output()
        {
            Ok(out) if out.status.success() => {
                println!("Rendered {} -> {}", dot_path, pdf_path);
            }
            Ok(out) => {
                eprintln!("neato failed for {}: {}", dot_path,
                    String::from_utf8_lossy(&out.stderr));
            }
            Err(e) => {
                eprintln!("Could not run neato (is graphviz installed?): {}", e);
            }
        }
    }

    fn tile_type_color(ty: TileType) -> &'static str {
        match ty {
            TileType::IO  => "#B3D9FF",
            TileType::PMU => "#FFFFB3",
            TileType::MU  => "#B3FFB3",
            TileType::CU  => "#FFB380",
            TileType::MMU => "#E0B3FF",
            TileType::Reserved => "#CCCCCC",
        }
    }

    fn congestion_color(usage: u32) -> &'static str {
        match usage {
            0 => "#CCCCCC",
            1 => "#888888",
            2 => "#FFD700",
            3 => "#FFA500",
            4..=5 => "#FF4500",
            _ => "#CC0000",
        }
    }

    fn generate_dot(state: &PlacementState, problem: &PlacementProblem, cost: f64) -> String {
        let fabric = &problem.fabric;
        let rows = fabric.rows();
        let cols = fabric.cols();

        let mut dot = String::new();
        dot.push_str("graph placement {\n");
        dot.push_str("  graph [pad=\"0.5\", nodesep=\"0.6\", ranksep=\"0.6\"];\n");
        dot.push_str("  node [shape=box, style=filled, fontname=\"Courier\", fontsize=10, width=0.8, height=0.5];\n");
        dot.push_str("  edge [fontname=\"Courier\", fontsize=8];\n");
        dot.push_str(&format!("  label=\"Cost: {:.0}\";\n", cost));
        dot.push_str("  labelloc=t; fontsize=14;\n\n");

        // Tile nodes with fixed positions (neato layout)
        for r in 0..rows {
            for c in 0..cols {
                let ty = fabric.tile_type_at(r, c);
                let node_id = format!("t_{}_{}", r, c);
                let color = Self::tile_type_color(ty);
                let (label, penwidth) = if let Some(gid) = state.group_at(r, c) {
                    (format!("g{}\\n{}", gid, ty.short_name()), "2.0")
                } else {
                    (format!("[{}]", ty.short_name()), "0.5")
                };
                let x = c as f64 * 100.0;
                let y = r as f64 * -85.0;
                dot.push_str(&format!(
                    "  {} [label=\"{}\", fillcolor=\"{}\", penwidth={}, pos=\"{:.1},{:.1}!\"];\n",
                    node_id, label, color, penwidth, x, y
                ));
            }
        }

        // Grid edges (faint structural links)
        dot.push_str("\n  // Grid structure\n");
        for r in 0..rows {
            for c in 0..cols {
                if c + 1 < cols {
                    dot.push_str(&format!(
                        "  t_{0}_{1} -- t_{0}_{2} [color=\"#EEEEEE\", style=dotted];\n",
                        r, c, c + 1
                    ));
                }
                if r + 1 < rows {
                    dot.push_str(&format!(
                        "  t_{0}_{2} -- t_{1}_{2} [color=\"#EEEEEE\", style=dotted];\n",
                        r, r + 1, c
                    ));
                }
            }
        }

        // Route connections and track link usage for coloring
        let conns_per_cluster = problem.connections_per_cluster();
        let mut link_usage: HashMap<Link, u32> = HashMap::new();
        for cluster_conns in &conns_per_cluster {
            for conn in cluster_conns {
                if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                    (state.pos.get(&conn.src), state.pos.get(&conn.dst))
                {
                    if r1 == r2 && c1 == c2 { continue; }
                    let (mut r, mut c) = (r1, c1);
                    while c != c2 {
                        let nc = if c2 > c { c + 1 } else { c - 1 };
                        *link_usage.entry(Link { r1: r, c1: c, r2: r, c2: nc }).or_insert(0) += conn.weight;
                        c = nc;
                    }
                    while r != r2 {
                        let nr = if r2 > r { r + 1 } else { r - 1 };
                        *link_usage.entry(Link { r1: r, c1: c, r2: nr, c2: c }).or_insert(0) += conn.weight;
                        r = nr;
                    }
                }
            }
        }

        // Draw connection edges (group-to-group)
        dot.push_str("\n  // Connections\n");
        let mut drawn: std::collections::HashSet<(usize, usize)> = std::collections::HashSet::new();
        for conn in &problem.connections {
            let key = (conn.src.min(conn.dst), conn.src.max(conn.dst));
            if !drawn.insert(key) { continue; }
            if let (Some(&(r1, c1)), Some(&(r2, c2))) =
                (state.pos.get(&conn.src), state.pos.get(&conn.dst))
            {
                if r1 == r2 && c1 == c2 { continue; }
                let dist = (r1 as i32 - r2 as i32).unsigned_abs()
                    + (c1 as i32 - c2 as i32).unsigned_abs();
                let color = if dist <= 1 { "#4488CC" } else if dist <= 3 { "#CC8844" } else { "#CC4444" };
                let penwidth = 0.5 + conn.weight as f64 * 0.5;
                dot.push_str(&format!(
                    "  t_{0}_{1} -- t_{2}_{3} [color=\"{4}\", penwidth={5:.1}, label=\"w{6}\"];\n",
                    r1, c1, r2, c2, color, penwidth, conn.weight
                ));
            }
        }

        // Overlay congested links as thick red edges
        dot.push_str("\n  // Congested links\n");
        for (link, &usage) in &link_usage {
            if usage > 1 {
                let color = Self::congestion_color(usage);
                let pw = 1.0 + usage as f64 * 0.8;
                dot.push_str(&format!(
                    "  t_{0}_{1} -- t_{2}_{3} [color=\"{4}\", penwidth={5:.1}, style=bold, label=\"{6}\", constraint=false];\n",
                    link.r1, link.c1, link.r2, link.c2, color, pw, usage
                ));
            }
        }

        dot.push_str("}\n");
        dot
    }

    /// Write cost history to a CSV file for external plotting.
    pub fn write_cost_csv(&self, path: &str) {
        let mut csv = String::from("iteration,cost\n");
        for &(iter, cost) in &self.cost_history {
            csv.push_str(&format!("{},{:.2}\n", iter, cost));
        }
        match std::fs::write(path, csv) {
            Ok(_) => println!("Cost history written to {}", path),
            Err(e) => eprintln!("Failed to write cost CSV: {}", e),
        }
    }
}

// ============================================================================
// TESTS
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    fn make_default_fabric() -> CgraFabric {
        default_fabric()
    }

    #[test]
    fn test_synthetic_placement() {
        let fabric = make_default_fabric();
        println!("Fabric:\n{}", fabric);

        // 4 IO groups, 4 PMU groups, 4 MU groups, 4 CU groups, 2 MMU groups
        let groups: Vec<GroupInfo> = vec![
            GroupInfo { id: 0, tile_type: TileType::IO },
            GroupInfo { id: 1, tile_type: TileType::IO },
            GroupInfo { id: 2, tile_type: TileType::IO },
            GroupInfo { id: 3, tile_type: TileType::IO },
            GroupInfo { id: 4, tile_type: TileType::PMU },
            GroupInfo { id: 5, tile_type: TileType::PMU },
            GroupInfo { id: 6, tile_type: TileType::PMU },
            GroupInfo { id: 7, tile_type: TileType::PMU },
            GroupInfo { id: 8, tile_type: TileType::MU },
            GroupInfo { id: 9, tile_type: TileType::MU },
            GroupInfo { id: 10, tile_type: TileType::MU },
            GroupInfo { id: 11, tile_type: TileType::MU },
            GroupInfo { id: 12, tile_type: TileType::CU },
            GroupInfo { id: 13, tile_type: TileType::CU },
            GroupInfo { id: 14, tile_type: TileType::CU },
            GroupInfo { id: 15, tile_type: TileType::CU },
            GroupInfo { id: 16, tile_type: TileType::MMU },
            GroupInfo { id: 17, tile_type: TileType::MMU },
        ];

        // A chain: IO0->PMU4->MU8->CU12->MMU16->CU13->MU9->PMU5->IO1
        // plus some cross-connections
        let connections = vec![
            Connection { src: 0, dst: 4, weight: 2 },
            Connection { src: 4, dst: 8, weight: 2 },
            Connection { src: 8, dst: 12, weight: 2 },
            Connection { src: 12, dst: 16, weight: 2 },
            Connection { src: 16, dst: 13, weight: 2 },
            Connection { src: 13, dst: 9, weight: 2 },
            Connection { src: 9, dst: 5, weight: 2 },
            Connection { src: 5, dst: 1, weight: 2 },
            // Second chain
            Connection { src: 2, dst: 6, weight: 1 },
            Connection { src: 6, dst: 10, weight: 1 },
            Connection { src: 10, dst: 14, weight: 1 },
            Connection { src: 14, dst: 17, weight: 1 },
            Connection { src: 17, dst: 15, weight: 1 },
            Connection { src: 15, dst: 11, weight: 1 },
            Connection { src: 11, dst: 7, weight: 1 },
            Connection { src: 7, dst: 3, weight: 1 },
            // Cross connections
            Connection { src: 12, dst: 14, weight: 1 },
            Connection { src: 8, dst: 10, weight: 1 },
        ];

        let cluster_membership = single_cluster(&groups);

        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
        };

        let result = anneal(&problem);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();
        result.write_dot_files("test_synthetic_placement", &problem);

        assert!(result.cost < f64::INFINITY);
        println!("\nSynthetic test passed! Final cost: {:.1}", result.cost);
    }

    #[test]
    fn test_multi_cluster_shared_groups() {
        use TileType::*;
        let fabric = CgraFabric::uniform(4, &[IO, PMU, MU, CU, MMU, IO]);

        // 2 clusters, PMU group 2 is shared
        let groups = vec![
            GroupInfo { id: 0, tile_type: IO },
            GroupInfo { id: 1, tile_type: CU },
            GroupInfo { id: 2, tile_type: PMU },  // shared across both clusters
            GroupInfo { id: 3, tile_type: MU },
            GroupInfo { id: 4, tile_type: IO },    // cluster 1 only
            GroupInfo { id: 5, tile_type: CU },    // cluster 1 only
        ];

        let connections = vec![
            // Cluster 0: IO0 -> PMU2 -> CU1
            Connection { src: 0, dst: 2, weight: 1 },
            Connection { src: 2, dst: 1, weight: 1 },
            // Cluster 1: IO4 -> PMU2 -> CU5
            Connection { src: 4, dst: 2, weight: 1 },
            Connection { src: 2, dst: 5, weight: 1 },
        ];

        let mut cluster_membership = HashMap::new();
        cluster_membership.insert(0, vec![0]);    // IO0 in cluster 0
        cluster_membership.insert(1, vec![0]);    // CU1 in cluster 0
        cluster_membership.insert(2, vec![0, 1]); // PMU2 shared
        cluster_membership.insert(3, vec![0]);    // MU3 in cluster 0
        cluster_membership.insert(4, vec![1]);    // IO4 in cluster 1
        cluster_membership.insert(5, vec![1]);    // CU5 in cluster 1

        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
        };

        let result = anneal(&problem);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();

        // Shared group 2 should have a single position
        let pos2 = result.state.pos[&2];
        println!("Shared PMU group 2 placed at ({}, {})", pos2.0, pos2.1);
        assert!(result.cost < f64::INFINITY);
    }

    /// Realistic test mimicking a Mixtral MoE layer:
    /// 16 IO, 16 PMU, 10 MU, 12 CU, 8 MMU = 62 groups.
    #[test]
    fn test_realistic_mixtral_placement() {
        use TileType::*;
        let fabric = default_fabric();
        println!("Fabric (9x10):\n{}", fabric);
        println!("Type counts: {:?}", fabric.type_counts());

        let mut groups = Vec::new();
        let mut id = 0usize;

        // 16 IO groups (readers + writers for 8 expert branches)
        let io_start = id;
        for _ in 0..16 { groups.push(GroupInfo { id, tile_type: IO }); id += 1; }
        let io_end = id;

        // 16 PMU groups (weight buffers for experts)
        let pmu_start = id;
        for _ in 0..16 { groups.push(GroupInfo { id, tile_type: PMU }); id += 1; }
        let pmu_end = id;

        // 10 MU groups (routing/meta)
        let mu_start = id;
        for _ in 0..10 { groups.push(GroupInfo { id, tile_type: MU }); id += 1; }
        let mu_end = id;

        // 12 CU groups (compute)
        let cu_start = id;
        for _ in 0..12 { groups.push(GroupInfo { id, tile_type: CU }); id += 1; }
        let cu_end = id;

        // 8 MMU groups (matmul engines)
        let mmu_start = id;
        for _ in 0..8 { groups.push(GroupInfo { id, tile_type: MMU }); id += 1; }
        let mmu_end = id;

        let total = id;
        println!("Total groups: {} (IO={}, PMU={}, MU={}, CU={}, MMU={})",
            total, io_end - io_start, pmu_end - pmu_start,
            mu_end - mu_start, cu_end - cu_start, mmu_end - mmu_start);

        // Build realistic connectivity: 8 expert pipelines
        // Each expert: IO_read -> PMU -> MU -> MMU -> CU -> CU -> MU -> PMU -> IO_write
        let mut connections = Vec::new();
        for expert in 0..8 {
            let io_r = io_start + expert * 2;
            let io_w = io_start + expert * 2 + 1;
            let pmu0 = pmu_start + expert * 2;
            let pmu1 = pmu_start + expert * 2 + 1;
            let mu0 = mu_start + expert.min(9);
            let mu1 = mu_start + (expert + 1).min(9);
            let cu0 = cu_start + expert.min(11);
            let cu1 = cu_start + (expert + 4).min(11);
            let mmu = mmu_start + expert;

            connections.push(Connection { src: io_r, dst: pmu0, weight: 2 });
            connections.push(Connection { src: pmu0, dst: mu0, weight: 2 });
            connections.push(Connection { src: mu0, dst: mmu, weight: 3 });
            connections.push(Connection { src: mmu, dst: cu0, weight: 3 });
            connections.push(Connection { src: cu0, dst: cu1, weight: 1 });
            connections.push(Connection { src: cu1, dst: mu1, weight: 2 });
            connections.push(Connection { src: mu1, dst: pmu1, weight: 2 });
            connections.push(Connection { src: pmu1, dst: io_w, weight: 2 });
        }
        // Router/gating connections between experts
        connections.push(Connection { src: mu_start, dst: mu_start + 2, weight: 1 });
        connections.push(Connection { src: mu_start + 2, dst: mu_start + 4, weight: 1 });
        connections.push(Connection { src: mu_start + 4, dst: mu_start + 6, weight: 1 });
        connections.push(Connection { src: mu_start + 1, dst: mu_start + 3, weight: 1 });
        connections.push(Connection { src: mu_start + 3, dst: mu_start + 5, weight: 1 });
        // Cross-expert accumulation
        connections.push(Connection { src: cu_start, dst: cu_start + 4, weight: 1 });
        connections.push(Connection { src: cu_start + 1, dst: cu_start + 5, weight: 1 });
        connections.push(Connection { src: cu_start + 2, dst: cu_start + 6, weight: 1 });
        connections.push(Connection { src: cu_start + 3, dst: cu_start + 7, weight: 1 });

        println!("Total connections: {}", connections.len());

        let cluster_membership = single_cluster(&groups);
        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
        };

        let result = anneal(&problem);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();
        result.write_cost_csv("test_mixtral_placement_cost.csv");
        result.write_dot_files("test_mixtral_placement", &problem);

        println!("\n=== SUMMARY ===");
        println!("Groups: {}", total);
        println!("Final cost:        {:.1}", result.cost);
        println!("Total wirelength:  {}", result.total_wirelength);
        println!("Total congestion:  {}", result.total_congestion);
        println!("Max congestion:    {}", result.max_congestion);
        println!("Congested links:   {}", result.congested_links);
        println!("SA iterations:     {}", result.cost_history.last().map(|h| h.0).unwrap_or(0));

        assert!(result.cost < f64::INFINITY);
        assert!(result.max_congestion < 20, "Max congestion should be bounded");
    }

    /// Co-optimize fabric layout + placement for the mixtral workload.
    #[test]
    fn test_co_optimize_mixtral() {
        use TileType::*;

        let fabric = default_fabric();

        let mut groups = Vec::new();
        let mut id = 0usize;
        let io_start = id; for _ in 0..16 { groups.push(GroupInfo { id, tile_type: IO }); id += 1; }
        let pmu_start = id; for _ in 0..16 { groups.push(GroupInfo { id, tile_type: PMU }); id += 1; }
        let mu_start = id; for _ in 0..10 { groups.push(GroupInfo { id, tile_type: MU }); id += 1; }
        let cu_start = id; for _ in 0..12 { groups.push(GroupInfo { id, tile_type: CU }); id += 1; }
        let mmu_start = id; for _ in 0..8 { groups.push(GroupInfo { id, tile_type: MMU }); id += 1; }

        let mut connections = Vec::new();
        for expert in 0..8 {
            let io_r = io_start + expert * 2;
            let io_w = io_start + expert * 2 + 1;
            let pmu0 = pmu_start + expert * 2;
            let pmu1 = pmu_start + expert * 2 + 1;
            let mu0 = mu_start + expert.min(9);
            let mu1 = mu_start + (expert + 1).min(9);
            let cu0 = cu_start + expert.min(11);
            let cu1 = cu_start + (expert + 4).min(11);
            let mmu = mmu_start + expert;
            connections.push(Connection { src: io_r, dst: pmu0, weight: 2 });
            connections.push(Connection { src: pmu0, dst: mu0, weight: 2 });
            connections.push(Connection { src: mu0, dst: mmu, weight: 3 });
            connections.push(Connection { src: mmu, dst: cu0, weight: 3 });
            connections.push(Connection { src: cu0, dst: cu1, weight: 1 });
            connections.push(Connection { src: cu1, dst: mu1, weight: 2 });
            connections.push(Connection { src: mu1, dst: pmu1, weight: 2 });
            connections.push(Connection { src: pmu1, dst: io_w, weight: 2 });
        }
        connections.push(Connection { src: mu_start, dst: mu_start + 2, weight: 1 });
        connections.push(Connection { src: mu_start + 2, dst: mu_start + 4, weight: 1 });
        connections.push(Connection { src: mu_start + 4, dst: mu_start + 6, weight: 1 });
        connections.push(Connection { src: mu_start + 1, dst: mu_start + 3, weight: 1 });
        connections.push(Connection { src: mu_start + 3, dst: mu_start + 5, weight: 1 });
        connections.push(Connection { src: cu_start, dst: cu_start + 4, weight: 1 });
        connections.push(Connection { src: cu_start + 1, dst: cu_start + 5, weight: 1 });
        connections.push(Connection { src: cu_start + 2, dst: cu_start + 6, weight: 1 });
        connections.push(Connection { src: cu_start + 3, dst: cu_start + 7, weight: 1 });

        let cluster_membership = single_cluster(&groups);
        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
        };

        let config = AnnealConfig {
            max_seconds: 30.0,
            max_outer: 500,
            ..Default::default()
        };

        let co_result = anneal_co_optimize(&problem, &config);

        // Write DOTs: final placement on final fabric
        let mut final_problem = problem.clone();
        final_problem.fabric = co_result.final_fabric.clone();
        co_result.placement.write_dot_files("test_coopt_mixtral", &final_problem);

        // Overwrite the initial DOT with the actual initial fabric
        let initial_dot = PlacementResult::generate_dot(
            &co_result.placement.initial_state, &problem, co_result.placement.initial_cost);
        std::fs::write("test_coopt_mixtral_initial.dot", &initial_dot).unwrap();
        PlacementResult::render_dot_to_pdf("test_coopt_mixtral_initial.dot");

        co_result.placement.print_cost_history();

        // Verify Reserved (switch) tiles are untouched by co-optimization
        let initial = default_fabric();
        for r in 0..co_result.final_fabric.rows() {
            for c in 0..co_result.final_fabric.cols() {
                if initial.grid[r][c] == TileType::Reserved {
                    assert_eq!(co_result.final_fabric.grid[r][c], TileType::Reserved,
                        "Reserved tile at ({},{}) was modified", r, c);
                }
            }
        }

        // Print tile type distribution
        let mut type_counts: HashMap<TileType, usize> = HashMap::new();
        for row in &co_result.final_fabric.grid {
            for &ty in row { *type_counts.entry(ty).or_default() += 1; }
        }
        println!("\nFinal tile distribution: {:?}", type_counts);

        println!("\n=== CO-OPT SUMMARY ===");
        println!("Initial cost: {:.0}", co_result.placement.initial_cost);
        println!("Final cost:   {:.0}", co_result.placement.cost);
        println!("Improvement:  {:.1}%",
            (1.0 - co_result.placement.cost / co_result.placement.initial_cost) * 100.0);

        assert!(co_result.placement.cost <= co_result.placement.initial_cost,
            "Co-optimization should not make things worse");
    }

    #[test]
    fn test_4x4_linear_chain() {
        use TileType::*;

        let fabric = CgraFabric::uniform(4, &[CU, CU, CU, CU]);

        let groups: Vec<GroupInfo> = (0..16)
            .map(|i| GroupInfo { id: i, tile_type: CU })
            .collect();

        let connections: Vec<Connection> = (0..15)
            .map(|i| Connection { src: i, dst: i + 1, weight: 1 })
            .collect();

        let cluster_membership = single_cluster(&groups);

        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
        };

        let config = AnnealConfig {
            max_seconds: 10.0,
            ..Default::default()
        };
        let result = anneal_with_config(&problem, &config);

        result.print_ascii(&fabric, &groups);
        result.print_congestion_heatmap(&problem);
        result.print_cost_history();
        result.write_dot_files("test_4x4_linear", &problem);

        let (_, breakdown) = compute_cost(&problem, &result.state);
        println!("\nFinal: WL={}, Cong={}, MaxCong={}",
            breakdown.total_wirelength, breakdown.total_congestion, breakdown.max_congestion);

        assert!(breakdown.max_congestion == 0,
            "Trivial snake solution should have zero congestion, got max_cong={}",
            breakdown.max_congestion);
    }
}
