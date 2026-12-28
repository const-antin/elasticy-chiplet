//! Bounded, seeded search over hardware-legal operator groups.
//!
//! Graph rewrites (including buffering before expansion) belong before/after
//! this pass. Search changes only group membership, stage order and template.
//! Candidate legality uses the very same lane allocator as code generation.
use super::*;
use crate::compiler::graph::nodes::ChipletPlacement;
use crate::compiler::fabric::CgraFabric;
use rand::{Rng, SeedableRng};
use std::collections::BTreeMap;

#[derive(Clone, Debug)]
pub struct PackingConfig {
    pub seed: u64,
    /// Counts proposals, including rejected and infeasible moves.
    pub iterations: usize,
}

impl Default for PackingConfig {
    fn default() -> Self {
        Self {
            seed: 42,
            iterations: 20_000,
        }
    }
}

impl PackingConfig {
    pub fn from_env() -> Self {
        let mut config = Self::default();
        if let Ok(s) = std::env::var("HWSIM_PACK_SEED") {
            config.seed = s.parse().expect("HWSIM_PACK_SEED must be a u64");
        }
        if let Ok(s) = std::env::var("HWSIM_PACK_ITERS") {
            config.iterations = s
                .parse()
                .expect("HWSIM_PACK_ITERS must be a nonnegative integer");
        }
        config
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Group {
    nodes: Vec<usize>,
    template: usize,
}

/// Lexicographic incumbent selection: capacity, group count, communication.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Score {
    pub overflow: usize,
    pub groups: usize,
    pub external_connections: usize,
    pub unused_slots: usize,
}

pub struct PackingResult {
    pub groups: PackedGroups,
    pub score: Score,
    pub proposals: usize,
}

const NUM_TILE_TYPES: usize = 7;

#[inline]
fn tile_type_idx(ty: TileType) -> usize {
    match ty {
        TileType::IO => 0,
        TileType::PMU => 1,
        TileType::MU => 2,
        TileType::CU => 3,
        TileType::Collective => 4,
        TileType::MMU => 5,
        TileType::Reserved => 6,
    }
}

struct ConvexScratch {
    seen_gen: Vec<u32>,
    in_ids_gen: Vec<u32>,
    gen: u32,
    stack: Vec<usize>,
}

impl ConvexScratch {
    fn new(n: usize) -> Self {
        Self {
            seen_gen: vec![0; n],
            in_ids_gen: vec![0; n],
            gen: 0,
            stack: Vec::with_capacity(64),
        }
    }

    #[inline]
    fn next_gen(&mut self) -> u32 {
        if self.gen == u32::MAX {
            self.seen_gen.fill(0);
            self.in_ids_gen.fill(0);
            self.gen = 0;
        }
        self.gen += 1;
        self.gen
    }
}

#[inline]
fn node_type_slot_idx(nt: NodeType) -> usize {
    match nt {
        NodeType::IO => 0,
        NodeType::PMU => 1,
        NodeType::Matmul => 2,
        NodeType::ElementWise => 3,
        NodeType::Meta => 4,
        NodeType::Collective => 5,
    }
}

/// Iterative Tarjan SCC algorithm on `forward` adjacency lists.
/// Returns `(scc_rank, in_nontrivial_scc)` where `scc_rank[u] <= scc_rank[v]`
/// for every edge `u -> v` (strict `<` across distinct SCCs), and
/// `in_nontrivial_scc[u]` is true iff `u`'s SCC has size > 1 or a self-loop.
fn compute_scc_ranks(forward: &[Vec<usize>]) -> (Vec<u32>, Vec<bool>) {
    let n = forward.len();
    let mut index = vec![u32::MAX; n];
    let mut lowlink = vec![0u32; n];
    let mut on_stack = vec![false; n];
    let mut tarjan_stack: Vec<usize> = Vec::with_capacity(n.min(1024));
    let mut call_stack: Vec<(usize, usize)> = Vec::with_capacity(n.min(1024));
    let mut scc_id = vec![0u32; n];
    let mut scc_sizes: Vec<u32> = Vec::new();
    let mut cur_index = 0u32;

    for root in 0..n {
        if index[root] != u32::MAX {
            continue;
        }
        index[root] = cur_index;
        lowlink[root] = cur_index;
        cur_index += 1;
        tarjan_stack.push(root);
        on_stack[root] = true;
        call_stack.push((root, 0));

        while let Some((v, next_i)) = call_stack.last_mut() {
            let v_node = *v;
            if *next_i < forward[v_node].len() {
                let w = forward[v_node][*next_i];
                *next_i += 1;
                if index[w] == u32::MAX {
                    index[w] = cur_index;
                    lowlink[w] = cur_index;
                    cur_index += 1;
                    tarjan_stack.push(w);
                    on_stack[w] = true;
                    call_stack.push((w, 0));
                } else if on_stack[w] {
                    if index[w] < lowlink[v_node] {
                        lowlink[v_node] = index[w];
                    }
                }
            } else {
                call_stack.pop();
                if let Some(&(parent, _)) = call_stack.last() {
                    if lowlink[v_node] < lowlink[parent] {
                        lowlink[parent] = lowlink[v_node];
                    }
                }
                if lowlink[v_node] == index[v_node] {
                    let cid = scc_sizes.len() as u32;
                    let mut sz = 0u32;
                    while let Some(w) = tarjan_stack.pop() {
                        on_stack[w] = false;
                        scc_id[w] = cid;
                        sz += 1;
                        if w == v_node {
                            break;
                        }
                    }
                    scc_sizes.push(sz);
                }
            }
        }
    }

    let num_sccs = scc_sizes.len();
    let mut scc_members: Vec<Vec<usize>> = vec![Vec::new(); num_sccs];
    for u in 0..n {
        scc_members[scc_id[u] as usize].push(u);
    }
    // Longest-path depth in the SCC condensation DAG:
    // Tarjan emits SCCs in reverse topological order (edges go high cid -> low cid),
    // so iterating cid from num_sccs-1 down to 0 processes every predecessor SCC first.
    // For every edge u -> v: scc_depth[u] <= scc_depth[v] (strict < across distinct SCCs).
    let mut scc_comp_depth = vec![0u32; num_sccs];
    for cid in (0..num_sccs).rev() {
        let d_next = scc_comp_depth[cid] + 1;
        for &u in &scc_members[cid] {
            for &v in &forward[u] {
                let v_cid = scc_id[v] as usize;
                if v_cid != cid && d_next > scc_comp_depth[v_cid] {
                    scc_comp_depth[v_cid] = d_next;
                }
            }
        }
    }

    let mut scc_rank = vec![0u32; n];
    let mut in_nontrivial = vec![false; n];
    for u in 0..n {
        let cid = scc_id[u] as usize;
        scc_rank[u] = scc_comp_depth[cid];
        if scc_sizes[cid] > 1 || forward[u].contains(&u) {
            in_nontrivial[u] = true;
        }
    }
    (scc_rank, in_nontrivial)
}

struct Problem<'a> {
    ctx: GraphPackingCtx<'a>,
    scan_hot_channels: HashSet<ChannelID>,
    scan_contexts: HashSet<usize>,
    port_checker: port_assignment::CandidatePortChecker<'a>,
    templates: Vec<GroupTemplate>,
    edges: Vec<(usize, usize)>,
    out_edges: Vec<Vec<(usize, ChannelID)>>,
    in_edges: Vec<Vec<(usize, ChannelID)>>,
    neighbors: Vec<Vec<usize>>,
    forward: Vec<Vec<usize>>,
    phase: Vec<usize>,
    num_phases: usize,
    node_context: Vec<Option<usize>>,
    node_owner: Vec<Option<ChipletPlacement>>,
    node_owner_id: Vec<Option<usize>>,
    unique_owners: Vec<ChipletPlacement>,
    shared_placement_groups: HashSet<usize>,
    node_shared_pg: Vec<Option<usize>>,
    shared_pg_members: Vec<Vec<usize>>,
    capacity: HashMap<TileType, usize>,
    owner_capacity: HashMap<(ChipletPlacement, TileType), usize>,
    reservations: HashMap<(usize, TileType), usize>,
    phase_owner_reservations: HashMap<(usize, u32, TileType), usize>,
    replay_anchors: HashSet<usize>,
    is_replay_anchor: Vec<bool>,
    is_step_parallelize: Vec<bool>,
    is_step_deparallelize: Vec<bool>,
    template_tile_type: Vec<TileType>,
    template_tile_idx: Vec<usize>,
    template_is_comm: Vec<bool>,
    template_is_scan: Vec<bool>,
    template_is_collective: Vec<bool>,
    template_is_matmul: Vec<bool>,
    template_len: Vec<usize>,
    template_type_counts: Vec<[u8; 6]>,
    template_has_cap: Vec<bool>,
    max_template_len: usize,
    node_type_idx: Vec<u8>,
    is_forward_dag: bool,
    topo_rank: Vec<u32>,
    scc_rank: Vec<u32>,
    in_nontrivial_scc: Vec<bool>,
    convex_scratch: ConvexScratch,
    key_buf: Vec<usize>,
    token_buf: Vec<ChannelID>,
    // Keys use stable vector indices, never process-global node/channel IDs.
    layouts: HashMap<Vec<usize>, Vec<Group>>,
}

impl<'a> Problem<'a> {
    fn sync_templates(&mut self) {
        self.template_tile_type.clear();
        self.template_tile_idx.clear();
        self.template_is_comm.clear();
        self.template_is_scan.clear();
        self.template_is_collective.clear();
        self.template_is_matmul.clear();
        self.template_len.clear();
        self.template_type_counts.clear();
        self.template_has_cap.clear();
        let mut max_len = 0usize;
        for tpl in &self.templates {
            let ty = node_type_to_tile_type(&tpl.types);
            self.template_tile_type.push(ty);
            self.template_tile_idx.push(tile_type_idx(ty));
            self.template_is_comm.push(port_assignment::is_comm(&tpl.types));
            self.template_is_scan.push(tpl.name == "PMU_SCAN");
            self.template_is_collective.push(tpl.types.contains(&NodeType::Collective));
            self.template_is_matmul.push(tpl.name == "MATMUL_2BUF_1BUF");
            self.template_len.push(tpl.types.len());
            let mut counts = [0u8; 6];
            for &nt in &tpl.types {
                counts[node_type_slot_idx(nt)] += 1;
            }
            self.template_type_counts.push(counts);
            self.template_has_cap.push(self.capacity.get(&ty).copied().unwrap_or(0) > 0);
            if tpl.types.len() > max_len {
                max_len = tpl.types.len();
            }
        }
        self.max_template_len = max_len;
    }

    fn new(nodes: &'a NodeVec, fabric: &CgraFabric, phases: &[Vec<usize>]) -> Self {
        let ctx = build_packing_ctx(nodes);
        let mut pg_contexts: HashMap<usize, HashSet<Option<usize>>> = HashMap::new();
        let mut node_context = Vec::with_capacity(nodes.len());
        let mut node_owner = Vec::with_capacity(nodes.len());
        let mut owner_to_id: HashMap<ChipletPlacement, usize> = HashMap::new();
        let mut unique_owners: Vec<ChipletPlacement> = Vec::new();
        let mut node_owner_id = Vec::with_capacity(nodes.len());
        for n in nodes {
            let meta = n.get_meta();
            node_context.push(meta.context);
            node_owner.push(meta.chiplet_placement);
            if let Some(owner) = meta.chiplet_placement {
                let id = *owner_to_id.entry(owner).or_insert_with(|| {
                    let id = unique_owners.len();
                    unique_owners.push(owner);
                    id
                });
                node_owner_id.push(Some(id));
            } else {
                node_owner_id.push(None);
            }
            if let Some(pg) = meta.placement_group {
                pg_contexts
                    .entry(pg)
                    .or_default()
                    .insert(meta.context);
            }
        }
        let shared_placement_groups: HashSet<usize> = pg_contexts
            .into_iter()
            .filter(|(_, contexts)| contexts.len() > 1)
            .map(|(pg, _)| pg)
            .collect();
        let mut shared_pg_to_id: HashMap<usize, usize> = HashMap::with_capacity(shared_placement_groups.len());
        let mut shared_pg_members: Vec<Vec<usize>> = Vec::with_capacity(shared_placement_groups.len());
        let mut node_shared_pg: Vec<Option<usize>> = Vec::with_capacity(nodes.len());
        for (i, n) in nodes.iter().enumerate() {
            if let Some(pg) = n.get_meta().placement_group.filter(|pg| shared_placement_groups.contains(pg)) {
                let pg_id = *shared_pg_to_id.entry(pg).or_insert_with(|| {
                    let id = shared_pg_members.len();
                    shared_pg_members.push(Vec::new());
                    id
                });
                shared_pg_members[pg_id].push(i);
                node_shared_pg.push(Some(pg_id));
            } else {
                node_shared_pg.push(None);
            }
        }
        let mut phase_of = BTreeMap::new();
        for (p, contexts) in phases.iter().enumerate() {
            for &c in contexts {
                assert!(
                    phase_of.insert(c, p).is_none(),
                    "context {c} occurs in multiple phases"
                );
            }
        }
        let phase: Vec<usize> = nodes
            .iter()
            .map(|n| {
                let c = n.get_meta().context.unwrap_or(0);
                if phases.is_empty() {
                    c
                } else {
                    *phase_of
                        .get(&c)
                        .unwrap_or_else(|| panic!("context {c} has no declared phase"))
                }
            })
            .collect();
        let num_phases = phase.iter().copied().max().map_or(0, |m| m + 1);
        let mut edges = Vec::new();
        let mut out_edges = vec![Vec::new(); nodes.len()];
        let mut in_edges = vec![Vec::new(); nodes.len()];
        let mut neighbors = vec![Vec::new(); nodes.len()];
        // Select explicitly carries state between iterations. Its feedback
        // input is not a same-iteration dependency; treating it as one would
        // prevent packing almost any adjacent operators in a scan body.
        let feedback: HashSet<_> = nodes
            .iter()
            .filter_map(|node| {
                node.as_any()
                    .downcast_ref::<crate::compiler::graph::nodes::Select>()
                    .map(|select| select.feedback_input)
            })
            .collect();
        let mut forward = vec![Vec::new(); nodes.len()];
        for (src, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() {
                if let Some(&dst) = ctx.channel_consumers.get(&ch) {
                    edges.push((src, dst));
                    out_edges[src].push((dst, ch));
                    in_edges[dst].push((src, ch));
                    if !feedback.contains(&ch) {
                        forward[src].push(dst);
                    }
                    if src != dst {
                        neighbors[src].push(dst);
                        neighbors[dst].push(src);
                    }
                }
            }
        }
        edges.sort_unstable();
        for ns in &mut neighbors {
            ns.sort_unstable();
            ns.dedup();
        }
        // Topological order of `forward` via Kahn's algorithm for convex() pruning.
        let mut indeg = vec![0usize; nodes.len()];
        for adj in &forward {
            for &v in adj {
                indeg[v] += 1;
            }
        }
        let mut kahn_q: std::collections::VecDeque<usize> =
            (0..nodes.len()).filter(|&i| indeg[i] == 0).collect();
        let mut topo_rank = vec![0u32; nodes.len()];
        let mut visited = 0usize;
        while let Some(u) = kahn_q.pop_front() {
            visited += 1;
            let next_d = topo_rank[u] + 1;
            for &v in &forward[u] {
                if next_d > topo_rank[v] {
                    topo_rank[v] = next_d;
                }
                indeg[v] -= 1;
                if indeg[v] == 0 {
                    kahn_q.push_back(v);
                }
            }
        }
        let is_forward_dag = visited == nodes.len();
        let (scc_rank, in_nontrivial_scc) = if is_forward_dag {
            (Vec::new(), Vec::new())
        } else {
            compute_scc_ranks(&forward)
        };
        let node_type_idx: Vec<u8> = ctx
            .node_types
            .iter()
            .map(|&nt| node_type_slot_idx(nt) as u8)
            .collect();

        let capacity = fabric.type_counts();
        let mut owner_capacity = HashMap::new();
        if !unique_owners.is_empty() {
            let mut by_chip_by_ty: HashMap<TileType, BTreeMap<(usize, usize), usize>> =
                HashMap::with_capacity(capacity.len());
            for &ty in capacity.keys() {
                let mut by_chip = BTreeMap::new();
                for pos in fabric.tiles_of_type(ty) {
                    *by_chip.entry(fabric.chiplet_at(pos)).or_insert(0usize) += 1;
                }
                by_chip_by_ty.insert(ty, by_chip);
            }
            for &owner in &unique_owners {
                let fixed = fabric
                    .chiplets
                    .as_ref()
                    .and_then(|t| t.bindings.get(&owner));
                for (&ty, by_chip) in &by_chip_by_ty {
                    let cap = fixed.map_or_else(
                        || by_chip.values().copied().max().unwrap_or(0),
                        |chip| by_chip.get(chip).copied().unwrap_or(0),
                    );
                    owner_capacity.insert((owner, ty), cap);
                }
            }
        }
        let scan_target_cycles = std::env::var("HWSIM_SCAN_TARGET_CYCLES")
            .unwrap_or_else(|_| "4096".into())
            .parse::<u64>()
            .expect("scan target cycles");
        let n_nodes = nodes.len();
        let mut problem = Self {
            scan_contexts: crate::compiler::passes::placer::scan_traffic::contexts(nodes),
            scan_hot_channels: crate::compiler::passes::placer::scan_traffic::volumes(nodes,true).unwrap_or_default().into_iter()
                .filter(|(_,v)| *v >= scan_target_cycles)
                .map(|(c,_)|c).collect(),
            port_checker: port_assignment::CandidatePortChecker::new(nodes),
            ctx,
            templates: hardware_groups(),
            edges,
            out_edges,
            in_edges,
            neighbors,
            forward,
            phase,
            num_phases,
            node_context,
            node_owner,
            node_owner_id,
            unique_owners,
            capacity,
            owner_capacity,
            reservations: HashMap::new(),
            phase_owner_reservations: HashMap::new(),
            replay_anchors: HashSet::new(),
            is_replay_anchor: vec![false; n_nodes],
            is_step_parallelize: nodes
                .iter()
                .map(|n| n.as_any().is::<crate::compiler::graph::nodes::StepParallelize>())
                .collect(),
            is_step_deparallelize: nodes
                .iter()
                .map(|n| n.as_any().is::<crate::compiler::graph::nodes::StepDeparallelize>())
                .collect(),
            shared_placement_groups,
            node_shared_pg,
            shared_pg_members,
            template_tile_type: Vec::new(),
            template_tile_idx: Vec::new(),
            template_is_comm: Vec::new(),
            template_is_scan: Vec::new(),
            template_is_collective: Vec::new(),
            template_is_matmul: Vec::new(),
            template_len: Vec::new(),
            template_type_counts: Vec::new(),
            template_has_cap: Vec::new(),
            max_template_len: 0,
            node_type_idx,
            is_forward_dag,
            topo_rank,
            scc_rank,
            in_nontrivial_scc,
            convex_scratch: ConvexScratch::new(n_nodes),
            key_buf: Vec::with_capacity(16),
            token_buf: Vec::new(),
            layouts: HashMap::new(),
        };
        problem.sync_templates();
        problem
    }

    /// Reserve each complete GEMM data path before generic greedy/search moves
    /// can consume its buffers or accumulator. The ordinary legality oracle
    /// remains authoritative, including ownership, contexts and live lanes.
    fn gemm_cores(&mut self) -> Vec<Group> {
        use crate::compiler::graph::nodes::{Accum, Bufferize};
        let mut cores = Vec::new();
        let mut reserved = HashSet::new();
        for mm in 0..self.ctx.graph.len() {
            if self.ctx.node_types[mm] != NodeType::Matmul { continue; }
            let operands: Vec<_> = self.ctx.graph[mm].get_inputs().iter()
                .filter_map(|ch| self.ctx.channel_producers.get(ch).copied()).collect();
            if operands.len() != 2 || operands[0] == operands[1]
                || !operands.iter().all(|&n| self.ctx.graph[n].as_any().is::<Bufferize>()) {
                continue;
            }
            let acc = self.forward[mm].iter().copied()
                .find(|&n| self.ctx.graph[n].as_any().is::<Accum>());
            let Some(acc) = acc else { continue; };
            let out = self.forward[acc].iter().copied()
                .find(|&n| self.ctx.graph[n].as_any().is::<Bufferize>());
            let Some(out) = out else { continue; };
            let ids = vec![operands[0], operands[1], mm, acc, out];
            if ids.iter().any(|n| reserved.contains(n)) { continue; }
            if let Some(g) = self.layouts(ids).into_iter()
                .find(|g| self.templates[g.template].name == "MATMUL_2BUF_1BUF") {
                reserved.extend(g.nodes.iter().copied());
                cores.push(g);
            }
        }
        cores
    }

    /// Explicit carry-budget guidance for monolithic native packing. Actual
    /// placement still inserts/checks all barriers and physical reservations.
    fn reserve_context_capacity(&mut self, json: &str) -> Result<(),String> {
        let budgets: BTreeMap<usize,BTreeMap<String,usize>>=serde_json::from_str(json)
            .map_err(|e|format!("invalid context reservation JSON: {e}"))?;
        let mut reserved=HashMap::new(); let mut used_phases=HashSet::new();
        for (context,resources) in budgets {
            let phase=self.ctx.graph.iter().enumerate().find(|(_,n)|n.get_meta().context==Some(context))
                .map(|(i,_)|self.phase[i]).ok_or_else(||format!("unknown reservation context {context}"))?;
            if !used_phases.insert(phase) {return Err(format!("multiple reservation contexts map to phase {phase}"));}
            for (name,count) in resources {
                let ty=match name.as_str() {
                    "PMU"=>TileType::PMU,"MMU"=>TileType::MMU,
                    "CU"=>TileType::CU,"IO"=>TileType::IO,
                    _=>return Err(format!("unknown reserved resource type {name}")),
                };
                let capacity=*self.capacity.get(&ty).unwrap_or(&0);
                if count>capacity {return Err(format!("context {context} reserves {count} {name}, capacity {capacity}"));}
                reserved.insert((phase,ty),count);
            }
        }
        self.reservations=reserved;
        Ok(())
    }

    /// Leave local sites for buffers inserted after packing. This changes the
    /// native packing budget, never the hardware capacity or chiplet owner.
    /// A domain budget applies to all its shards in every phase; final phase
    /// placement still validates the actual buffers and carried reservations.
    fn reserve_owned_capacity(&mut self, json: &str) -> Result<(),String> {
        let budgets: BTreeMap<u32,BTreeMap<String,usize>> = serde_json::from_str(json)
            .map_err(|e|format!("invalid owned reservation JSON: {e}"))?;
        let mut capacity=self.owner_capacity.clone();
        for (domain, resources) in budgets {
            if !capacity.keys().any(|(owner,_)|owner.domain==domain) {
                return Err(format!("unknown reservation domain {domain}"));
            }
            for (name,count) in resources {
                let ty=match name.as_str() {
                    "PMU"=>TileType::PMU,"MMU"=>TileType::MMU,
                    "CU"=>TileType::CU,"IO"=>TileType::IO,
                    _=>return Err(format!("unknown reserved resource type {name}")),
                };
                for ((owner,kind),available) in capacity.iter_mut() {
                    if owner.domain==domain && *kind==ty {
                        *available=available.checked_sub(count).ok_or_else(||
                            format!("domain {domain} reserves {count} {name}, capacity {available}"))?;
                    }
                }
            }
        }
        self.owner_capacity=capacity;
        Ok(())
    }

    /// Additional local headroom only in the phase containing a context.
    /// Counts are subtracted from the domain-wide native budget. Placement
    /// remains responsible for checking actual live buffers and physical sites.
    fn reserve_phase_owned_capacity(&mut self, json: &str) -> Result<(), String> {
        let budgets: BTreeMap<usize, BTreeMap<u32, BTreeMap<String, usize>>> =
            serde_json::from_str(json).map_err(|e| format!("invalid phase owner reservation JSON: {e}"))?;
        let mut reserved = HashMap::new();
        let mut seen = HashSet::new();
        for (context, domains) in budgets {
            let phases: HashSet<_> = self.ctx.graph.iter().enumerate()
                .filter(|(_, n)| n.get_meta().context == Some(context))
                .map(|(n, _)| self.phase[n]).collect();
            if phases.len() != 1 { return Err(format!("context {context} must identify exactly one phase")); }
            let phase = *phases.iter().next().unwrap();
            if !seen.insert(phase) { return Err(format!("multiple reservation contexts map to phase {phase}")); }
            for (domain, resources) in domains {
                if !self.owner_capacity.keys().any(|(owner, _)| owner.domain == domain) {
                    return Err(format!("unknown reservation domain {domain}"));
                }
                for (name, count) in resources {
                    let ty = match name.as_str() {
                        "PMU" => TileType::PMU, "MMU" => TileType::MMU,
                        "CU" => TileType::CU, "IO" => TileType::IO,
                        _ => return Err(format!("unknown reserved resource type {name}")),
                    };
                    for ((owner, kind), available) in &self.owner_capacity {
                        if owner.domain == domain && *kind == ty && count > *available {
                            return Err(format!("context {context} domain {domain} reserves {count} {name}, remaining capacity {available}"));
                        }
                    }
                    reserved.insert((phase, domain, ty), count);
                }
            }
        }
        self.phase_owner_reservations = reserved;
        Ok(())
    }

    fn owner_limit(&self, phase: usize, owner: ChipletPlacement, ty: TileType) -> usize {
        self.owner_capacity.get(&(owner, ty)).copied().unwrap_or(0)
            .saturating_sub(self.phase_owner_reservations.get(&(phase, owner.domain, ty)).copied().unwrap_or(0))
    }

    /// Opt-in PMU-only cores free standalone slots before native packing.
    /// Unlike PMU->external Flatten->EW grouping, singleton PMUs are convex.
    /// The normal layouts() gate still checks ports, ownership and stage order.
    fn replay_cores(&mut self, context: usize, count: usize, reserved: &HashSet<usize>) -> Result<Vec<Group>,String> {
        use crate::compiler::graph::nodes::Bufferize;
        if count==0 {return Err("Replay MMU count must be positive".into());}
        let mut candidates=Vec::new();
        for (i,node) in self.ctx.graph.iter().enumerate() {
            let Some(b)=node.as_any().downcast_ref::<Bufferize>() else {continue;};
            if reserved.contains(&i) || b.meta.context!=Some(context)
                || b.self_loop_repeat<=1 || b.data_inputs.len()!=1 || b.data_outputs.len()!=1
                || b.token_outputs.len()!=1 || b.token_requests!=b.token_outputs
                || b.passthrough || b.transpose || !b.permute.is_empty()
                || b.accum_rank.is_some() || b.accum_fn.is_some() || b.retile.is_some()
                || b.retile_tile_dims.is_some() || b.parallel_reorder.is_some()
                || self.ctx.graph.iter().enumerate().any(|(j,n)|j!=i&&n.get_inputs().contains(&b.token_outputs[0]))
                || b.meta.placement_group.is_some_and(|pg|self.ctx.graph.iter().enumerate()
                    .any(|(j,n)|j!=i&&n.get_meta().placement_group==Some(pg)))
            {continue;}
            candidates.push((std::cmp::Reverse(b.size_hint.unwrap_or(0)),b.id,i));
        }
        candidates.sort_unstable();
        let mut result=Vec::new();
        for (_,id,i) in candidates {
            if let Some(g)=self.layouts(vec![i]).into_iter()
                .find(|g|self.templates[g.template].name=="MATMUL_2BUF_1BUF") {
                eprintln!("Convex replay MMU core: context={context} Bufferize#{id} node_index={i}");
                result.push(g);
                if result.len()==count {return Ok(result);}
            }
        }
        Err(format!("context {context}: {} eligible convex replay cores, requested {count}",result.len()))
    }

    fn pin_replay_cores(&mut self, cores: &[Group]) {
        for g in cores {
            for &n in &g.nodes {
                self.replay_anchors.insert(n);
                self.is_replay_anchor[n] = true;
            }
        }
        self.layouts.clear();
    }

    fn can_extract_node(&self, node: usize) -> bool {
        !self.is_replay_anchor[node]
    }

    #[inline]
    fn template_accepts_counts(&self, template: usize, counts: &[u8; 6], anchors: usize) -> bool {
        if !self.template_has_cap[template] {
            return false;
        }
        if self.template_is_collective[template] && counts[5] == 0 {
            return false;
        }
        if anchors == 1 && !self.template_is_matmul[template] {
            return false;
        }
        if self.template_is_comm[template] {
            return counts[0] == 0
                && counts[1] == 0
                && counts[2] == 0
                && (counts[4] + counts[5]) <= 10
                && counts[3] <= 2;
        }
        let tc = &self.template_type_counts[template];
        counts[0] <= tc[0]
            && counts[1] <= tc[1]
            && counts[2] <= tc[2]
            && counts[3] <= tc[3]
            && counts[4] <= tc[4]
            && counts[5] <= tc[5]
    }

    /// Read-only (`&self`, `Sync`) layout oracle using caller-supplied scratch
    /// buffers so rayon workers can evaluate candidate merges in parallel.
    fn compute_layouts_sync(
        &self,
        raw_ids: &[usize],
        scratch: &mut ConvexScratch,
        key_buf: &mut Vec<usize>,
        token_buf: &mut Vec<ChannelID>,
        out: &mut Vec<Group>,
    ) {
        out.clear();
        if raw_ids.is_empty() || raw_ids.len() > self.max_template_len {
            return;
        }
        let mut anchors = 0usize;
        let mut has_step_par = false;
        let mut has_step_depar = false;
        let mut counts = [0u8; 6];
        for &i in raw_ids {
            if self.is_replay_anchor[i] {
                anchors += 1;
                if anchors > 1 {
                    return;
                }
            }
            if self.is_step_parallelize[i] {
                has_step_par = true;
            }
            if self.is_step_deparallelize[i] {
                has_step_depar = true;
            }
            if has_step_par && has_step_depar {
                // Reconfigurable_PMU_3META_COMPUTE internal_fifos are depth-1 mkPipelineFIFOFs,
                // which deadlock when StepParallelize and StepDeparallelize reorder/cross lanes
                // (e.g. RoPE rotate_half) inside a single tile without interconnect buffering.
                return;
            }
            counts[self.node_type_idx[i] as usize] += 1;
        }
        let any_tpl = (0..self.templates.len())
            .any(|t| self.template_accepts_counts(t, &counts, anchors));
        if !any_tpl {
            return;
        }
        if raw_ids.len() > 1 {
            let ctx0 = self.node_context[raw_ids[0]];
            if !raw_ids.iter().all(|&n| self.node_context[n] == ctx0) {
                return;
            }
            let owner0 = self.node_owner[raw_ids[0]];
            if !raw_ids.iter().all(|&n| self.node_owner[n] == owner0) {
                return;
            }
            let mut first_pg: Option<usize> = None;
            for &n in raw_ids {
                if let Some(pg) = self.node_shared_pg[n] {
                    if let Some(prev) = first_pg {
                        if prev != pg {
                            return;
                        }
                    } else {
                        first_pg = Some(pg);
                    }
                }
            }
            if !self.convex_with_scratch(raw_ids, scratch) {
                return;
            }
        }
        key_buf.clear();
        key_buf.extend_from_slice(raw_ids);
        if key_buf.len() > 1 {
            key_buf.sort_unstable();
        }
        let topo = if key_buf.len() <= 1 {
            key_buf.clone()
        } else if key_buf.len() <= 32 {
            internal_topo_order_fast(&self.out_edges, key_buf)
        } else {
            internal_topo_order(&self.ctx, key_buf)
        };
        for template in 0..self.templates.len() {
            if !self.template_accepts_counts(template, &counts, anchors) {
                continue;
            }
            if self.template_is_scan[template] {
                if let Some(layout) = self.port_checker.scan_layout_fast(&topo, &[]) {
                    out.push(Group {
                        nodes: layout.slots.into_iter().flatten().collect(),
                        template,
                    });
                }
                continue;
            }
            if let Some(ordered) = layout_on_template(&self.ctx, &topo, &self.templates[template]) {
                if self.template_is_comm[template] {
                    if self.port_checker.comm_layout_fast(&ordered, &[]).is_some() {
                        out.push(Group {
                            nodes: ordered,
                            template,
                        });
                    }
                    continue;
                }
                if ordered.len() > 1 {
                    self.port_checker.internal_tokens_into(&ordered, token_buf);
                    let forward = ordered.iter().enumerate().all(|(stage, &n)| {
                        self.out_edges[n].iter().all(|&(dst, ch)| {
                            token_buf.contains(&ch)
                                || ordered
                                    .iter()
                                    .position(|&x| x == dst)
                                    .is_none_or(|consumer| consumer >= stage)
                        })
                    });
                    if !forward {
                        continue;
                    }
                }
                if self.port_checker.fits_ordered_with_buf(&ordered, MAX_PORTS, token_buf) {
                    out.push(Group {
                        nodes: ordered,
                        template,
                    });
                }
            }
        }
    }

    fn compute_layouts_into(&mut self, raw_ids: &[usize], out: &mut Vec<Group>) {
        if self.template_tile_idx.len() != self.templates.len() {
            self.sync_templates();
        }
        let mut scratch = std::mem::replace(&mut self.convex_scratch, ConvexScratch::new(0));
        let mut key_buf = std::mem::take(&mut self.key_buf);
        let mut token_buf = std::mem::take(&mut self.token_buf);
        self.compute_layouts_sync(raw_ids, &mut scratch, &mut key_buf, &mut token_buf, out);
        self.convex_scratch = scratch;
        self.key_buf = key_buf;
        self.token_buf = token_buf;
    }

    fn layouts(&mut self, ids: Vec<usize>) -> Vec<Group> {
        let mut out = Vec::new();
        self.compute_layouts_into(&ids, &mut out);
        out
    }

    fn layouts_ref(&mut self, raw_ids: &[usize]) -> &[Group] {
        if self.template_tile_idx.len() != self.templates.len() {
            self.sync_templates();
        }
        if raw_ids.is_empty() || raw_ids.len() > self.max_template_len {
            return &[];
        }
        let mut anchors = 0usize;
        let mut has_step_par = false;
        let mut has_step_depar = false;
        let mut counts = [0u8; 6];
        for &i in raw_ids {
            if self.is_replay_anchor[i] {
                anchors += 1;
                if anchors > 1 {
                    return &[];
                }
            }
            if self.is_step_parallelize[i] {
                has_step_par = true;
            }
            if self.is_step_deparallelize[i] {
                has_step_depar = true;
            }
            if has_step_par && has_step_depar {
                return &[];
            }
            counts[self.node_type_idx[i] as usize] += 1;
        }
        if !(0..self.templates.len()).any(|t| self.template_accepts_counts(t, &counts, anchors)) {
            return &[];
        }
        self.key_buf.clear();
        self.key_buf.extend_from_slice(raw_ids);
        self.key_buf.sort_unstable();
        if self.layouts.contains_key(self.key_buf.as_slice()) {
            return &self.layouts[self.key_buf.as_slice()];
        }
        let ids = self.key_buf.clone();
        let mut result = Vec::new();
        self.compute_layouts_into(&ids, &mut result);
        self.layouts.insert(ids, result);
        &self.layouts[self.key_buf.as_slice()]
    }

    /// Do not create a new same-iteration cycle between groups by folding a dependency path
    /// around operators that remain on another tile. Real feedback to the
    /// same operator is retained; it is not a cycle introduced by grouping.
    #[allow(dead_code)]
    fn convex(&mut self, ids: &[usize]) -> bool {
        let mut scratch = std::mem::replace(&mut self.convex_scratch, ConvexScratch::new(0));
        let ok = self.convex_with_scratch(ids, &mut scratch);
        self.convex_scratch = scratch;
        ok
    }

    fn convex_with_scratch(&self, ids: &[usize], scratch: &mut ConvexScratch) -> bool {
        if ids.len() <= 1 {
            return true;
        }
        let ids_gen = scratch.next_gen();
        let mut max_rank = 0u32;
        for &u in ids {
            scratch.in_ids_gen[u] = ids_gen;
            let r = self.topo_rank[u];
            if r > max_rank {
                max_rank = r;
            }
        }
        if self.is_forward_dag {
            let seen_gen = scratch.next_gen();
            scratch.stack.clear();
            for &start in ids {
                for &n in &self.forward[start] {
                    if scratch.in_ids_gen[n] != ids_gen
                        && self.topo_rank[n] < max_rank
                        && scratch.seen_gen[n] != seen_gen
                    {
                        scratch.seen_gen[n] = seen_gen;
                        scratch.stack.push(n);
                    }
                }
            }
            while let Some(n) = scratch.stack.pop() {
                for &nxt in &self.forward[n] {
                    if scratch.in_ids_gen[nxt] == ids_gen {
                        return false;
                    }
                    if self.topo_rank[nxt] < max_rank && scratch.seen_gen[nxt] != seen_gen {
                        scratch.seen_gen[nxt] = seen_gen;
                        scratch.stack.push(nxt);
                    }
                }
            }
            return true;
        }
        // Exact SCC condensation-DAG pruning: scc_rank is non-decreasing along all
        // forward edges, so no node with scc_rank > max_scc_rank can ever reach `ids`.
        let mut max_scc_rank = 0u32;
        let mut any_nontrivial = false;
        for &u in ids {
            let r = self.scc_rank[u];
            if r > max_scc_rank {
                max_scc_rank = r;
            }
            if self.in_nontrivial_scc[u] {
                any_nontrivial = true;
            }
        }
        if !any_nontrivial {
            // No node in `ids` lies on any cycle in `forward`, so a path starting at
            // `start in ids` can never return to `start`; a single shared DFS is exact.
            let seen_gen = scratch.next_gen();
            scratch.stack.clear();
            for &start in ids {
                for &n in &self.forward[start] {
                    if scratch.in_ids_gen[n] != ids_gen
                        && self.scc_rank[n] <= max_scc_rank
                        && scratch.seen_gen[n] != seen_gen
                    {
                        scratch.seen_gen[n] = seen_gen;
                        scratch.stack.push(n);
                    }
                }
            }
            while let Some(n) = scratch.stack.pop() {
                for &nxt in &self.forward[n] {
                    if scratch.in_ids_gen[nxt] == ids_gen {
                        return false;
                    }
                    if self.scc_rank[nxt] <= max_scc_rank && scratch.seen_gen[nxt] != seen_gen {
                        scratch.seen_gen[nxt] = seen_gen;
                        scratch.stack.push(nxt);
                    }
                }
            }
            return true;
        }
        for &start in ids {
            let seen_gen = scratch.next_gen();
            scratch.stack.clear();
            for &n in &self.forward[start] {
                if scratch.in_ids_gen[n] != ids_gen && self.scc_rank[n] <= max_scc_rank {
                    scratch.stack.push(n);
                }
            }
            while let Some(n) = scratch.stack.pop() {
                if scratch.in_ids_gen[n] == ids_gen {
                    if n != start {
                        return false;
                    }
                    continue;
                }
                if scratch.seen_gen[n] == seen_gen {
                    continue;
                }
                scratch.seen_gen[n] = seen_gen;
                for &nxt in &self.forward[n] {
                    if self.scc_rank[nxt] <= max_scc_rank {
                        scratch.stack.push(nxt);
                    }
                }
            }
        }
        true
    }

    /// Two saturated logical streams between the same physical PSG pair
    /// inevitably share the first and last directed network links.
    fn scan_collisions(&self, groups:&[Group])->Vec<(usize,usize)> {
        if self.scan_hot_channels.is_empty(){return Vec::new();}
        let mut owner=vec![usize::MAX;self.ctx.graph.len()];
        for (g,group) in groups.iter().enumerate(){for &n in &group.nodes{owner[n]=g;}}
        self.scan_collisions_for_owner(&owner)
    }

    fn scan_collisions_for_owner(&self, owner: &[usize]) -> Vec<(usize, usize)> {
        if self.scan_hot_channels.is_empty() { return Vec::new(); }
        let mut pairs=BTreeMap::<_,usize>::new();
        for &ch in &self.scan_hot_channels {
            let (Some(&a),Some(&b))=(self.ctx.channel_producers.get(&ch),self.ctx.channel_consumers.get(&ch))else{continue};
            if !self.node_context[a].is_some_and(|c| self.scan_contexts.contains(&c)){continue;}
            if owner[a]!=owner[b] {*pairs.entry((owner[a],owner[b])).or_default()+=1;}
        }
        pairs.into_iter().filter(|(_,n)|*n>1).map(|(p,_)|p).collect()
    }

    fn repair_scan_contention(&mut self, groups:&mut Vec<Group>, reserved:&HashSet<usize>)->Result<(),String>{
        for _ in 0..256 {
            let bad=self.scan_collisions(groups);if bad.is_empty(){return Ok(());}
            let capacity=self.score(groups).overflow;
            let mut owner=vec![usize::MAX;self.ctx.graph.len()];
            for (g,group) in groups.iter().enumerate(){for &n in &group.nodes{owner[n]=g;}}
            let (a,b)=bad[0];let mut replacement=None;
            'search: for src in [a,b] {
                if groups[src].nodes.len()<2 || groups[src].nodes.iter().any(|n|reserved.contains(n)){continue;}
                for n in groups[src].nodes.clone() {
                    if !self.can_extract_node(n){continue;}
                    let left:Vec<_>=groups[src].nodes.iter().copied().filter(|i|*i!=n).collect();
                    let lefts=self.layouts(left);
                    if lefts.is_empty() { continue; }
                    let candidates:Vec<_>=groups.iter().enumerate().filter(|(g,v)|*g!=src
                        && !v.nodes.iter().any(|i|reserved.contains(i))
                        && self.phase[v.nodes[0]]==self.phase[n]
                        && self.node_owner[v.nodes[0]]==self.node_owner[n])
                        .map(|(g,_)|g).collect();
                    for dst in candidates {
                        owner[n] = dst;
                        let new_bad_len = self.scan_collisions_for_owner(&owner).len();
                        owner[n] = src;
                        if new_bad_len >= bad.len() { continue; }
                        let mut right=groups[dst].nodes.clone();right.push(n);
                        let rights=self.layouts(right);
                        for l in &lefts { for r in &rights {
                            let mut trial=groups.clone();trial[src]=l.clone();trial[dst]=r.clone();
                            if self.score(&trial).overflow>capacity {continue;}
                            eprintln!("SCAN_PACK_REPAIR move node {} group {} -> {}; duplicate full-rate pairs {} -> {}",n,src,dst,bad.len(),new_bad_len);
                            replacement=Some(trial);break 'search;
                        }}
                    }
                }
            }
            // Splitting a movable fanout can break two saturated pairs at
            // once. Only use spare sites and keep the recurrence cores intact.
            if std::env::var_os("HWSIM_SCAN_TRAFFIC").is_none() {
                let target = replacement.as_ref().map_or(bad.len(), |trial| self.scan_collisions(trial).len());
                'split: for src in [a, b] {
                    if groups[src].nodes.len() < 2 || groups[src].nodes.iter().any(|n| reserved.contains(n)) {
                        continue;
                    }
                    for &n in &groups[src].nodes {
                        if !self.can_extract_node(n) { continue; }
                        owner[n] = groups.len();
                        let remaining = self.scan_collisions_for_owner(&owner).len();
                        owner[n] = src;
                        if remaining >= target { continue; }
                        let left = self.layouts(groups[src].nodes.iter().copied().filter(|&i| i != n).collect());
                        let right = self.layouts(vec![n]);
                        for l in &left {
                            for r in &right {
                                let mut trial = groups.clone();
                                trial[src] = l.clone();
                                trial.push(r.clone());
                                if self.score(&trial).overflow > capacity { continue; }
                                eprintln!("Reduce packing: split node {n}, duplicate full-rate pairs {} -> {remaining}", bad.len());
                                replacement = Some(trial);
                                break 'split;
                            }
                        }
                    }
                }
            }
            *groups=replacement.ok_or_else(||format!("cannot eliminate full-rate scan pair {a}->{b} without capacity/port violation"))?;
        }
        Err("scan packing repair exceeded bounded budget".into())
    }

    fn score(&self, groups: &[Group]) -> Score {
        let mut usage = self.reservations.clone();
        let mut owned = HashMap::new();
        let mut node_group = vec![usize::MAX; self.ctx.graph.len()];
        let mut node_stage = vec![0; self.ctx.graph.len()];
        let mut internal_tokens = HashSet::new();
        let mut token_buf = Vec::new();
        let mut coloc_types = BTreeMap::new();
        let mut overflow = 0;
        for (gid, g) in groups.iter().enumerate() {
            let ty = if g.template < self.template_tile_type.len() {
                self.template_tile_type[g.template]
            } else {
                node_type_to_tile_type(&self.templates[g.template].types)
            };
            let phase = self.phase[g.nodes[0]];
            *usage.entry((phase, ty)).or_insert(0usize) += 1;
            if let Some(owner) = self.node_owner[g.nodes[0]] {
                *owned.entry((phase, owner, ty)).or_insert(0usize) += 1;
            }
            self.port_checker.internal_tokens_into(&g.nodes, &mut token_buf);
            internal_tokens.extend(token_buf.iter().copied());
            for (stage, &n) in g.nodes.iter().enumerate() {
                node_group[n] = gid;
                node_stage[n] = stage;
                if let Some(pg) = self.node_shared_pg[n] {
                    if coloc_types.insert(pg, ty).is_some_and(|prev| prev != ty) {
                        overflow += 1;
                    }
                }
            }
        }
        overflow += usage
            .iter()
            .map(|((_, t), &n)| n.saturating_sub(*self.capacity.get(t).unwrap_or(&0)))
            .sum::<usize>();
        overflow += owned
            .iter()
            .map(|((phase, o, t), &n)| {
                n.saturating_sub(self.owner_limit(*phase, *o, *t))
            })
            .sum::<usize>();
        let external_connections = (0..self.ctx.graph.len())
            .map(|src| {
                let gs = node_group[src];
                let src_is_comm = groups.get(gs).is_some_and(|g| {
                    if g.template < self.template_is_comm.len() {
                        self.template_is_comm[g.template]
                    } else {
                        port_assignment::is_comm(&self.templates[g.template].types)
                    }
                });
                self.out_edges[src]
                    .iter()
                    .filter(|&&(dst, ch)| {
                        !internal_tokens.contains(&ch)
                            && (gs != node_group[dst]
                                || (!src_is_comm && node_stage[src] >= node_stage[dst]))
                    })
                    .count()
            })
            .sum();
        let unused_slots = groups
            .iter()
            .map(|g| self.templates[g.template].types.len() - g.nodes.len())
            .sum();
        Score {
            overflow,
            groups: groups.len(),
            external_connections,
            unused_slots,
        }
    }
}

enum ProposedMove {
    ReplaceOne { a: usize, new_a: Group },
    Split { a: usize, new_a: Group, new_b: Group },
    ReplaceTwo { a: usize, new_a: Group, b: usize, new_b: Group },
    MergeRemove { a: usize, b: usize, new_b: Group },
}

struct SearchState {
    groups: Vec<Group>,
    group_reserved: Vec<bool>,
    node_group: Vec<usize>,
    node_stage: Vec<usize>,
    usage: Vec<[usize; NUM_TILE_TYPES]>,
    capacity: [usize; NUM_TILE_TYPES],
    owned: Vec<Vec<[usize; NUM_TILE_TYPES]>>,
    owner_limit: Vec<Vec<[usize; NUM_TILE_TYPES]>>,
    pg_overflow: Vec<usize>,
    score: Score,
    // Reusable scratch buffers for zero-alloc delta evaluation.
    affected_nodes: Vec<usize>,
    affected_pgs: Vec<usize>,
    old_tokens: Vec<ChannelID>,
    new_tokens: Vec<ChannelID>,
    seen_node_gen: Vec<u32>,
    gen: u32,
    tentative_loc: Vec<(usize, usize, bool, TileType)>,
    pg_members_buf: Vec<(usize, usize, TileType)>,
    tentative_pg_ov: Vec<(usize, usize)>,
}

impl SearchState {
    fn new(p: &Problem, groups: Vec<Group>, reserved: &HashSet<usize>) -> Self {
        let n_nodes = p.ctx.graph.len();
        let n_phases = p.num_phases;
        let n_owners = p.unique_owners.len();
        let mut capacity = [0usize; NUM_TILE_TYPES];
        for (&ty, &cap) in &p.capacity {
            capacity[tile_type_idx(ty)] = cap;
        }
        let mut usage = vec![[0usize; NUM_TILE_TYPES]; n_phases];
        for (&(ph, ty), &res) in &p.reservations {
            if ph < n_phases {
                usage[ph][tile_type_idx(ty)] = res;
            }
        }
        let mut owner_limit = vec![vec![[0usize; NUM_TILE_TYPES]; n_owners]; n_phases];
        for ph in 0..n_phases {
            for (oid, &owner) in p.unique_owners.iter().enumerate() {
                for ty in [
                    TileType::IO,
                    TileType::PMU,
                    TileType::MU,
                    TileType::CU,
                    TileType::Collective,
                    TileType::MMU,
                    TileType::Reserved,
                ] {
                    owner_limit[ph][oid][tile_type_idx(ty)] = p.owner_limit(ph, owner, ty);
                }
            }
        }
        let mut owned = vec![vec![[0usize; NUM_TILE_TYPES]; n_owners]; n_phases];
        let mut node_group = vec![usize::MAX; n_nodes];
        let mut node_stage = vec![0usize; n_nodes];
        let mut group_reserved = Vec::with_capacity(groups.len());
        let mut pg_last: Vec<Option<TileType>> = vec![None; p.shared_pg_members.len()];
        let mut pg_overflow = vec![0usize; p.shared_pg_members.len()];
        let mut internal_tokens = HashSet::new();
        let mut token_buf = Vec::new();
        let mut unused_slots = 0usize;

        for (gid, g) in groups.iter().enumerate() {
            let ti = p.template_tile_idx[g.template];
            let ty = p.template_tile_type[g.template];
            let ph = p.phase[g.nodes[0]];
            usage[ph][ti] += 1;
            if let Some(oid) = p.node_owner_id[g.nodes[0]] {
                owned[ph][oid][ti] += 1;
            }
            unused_slots += p.template_len[g.template] - g.nodes.len();
            group_reserved.push(g.nodes.iter().any(|n| reserved.contains(n)));
            p.port_checker.internal_tokens_into(&g.nodes, &mut token_buf);
            internal_tokens.extend(token_buf.iter().copied());
            for (stage, &n) in g.nodes.iter().enumerate() {
                node_group[n] = gid;
                node_stage[n] = stage;
                if let Some(pg) = p.node_shared_pg[n] {
                    if let Some(prev) = pg_last[pg] {
                        if prev != ty {
                            pg_overflow[pg] += 1;
                        }
                    }
                    pg_last[pg] = Some(ty);
                }
            }
        }

        let mut overflow: usize = pg_overflow.iter().sum();
        for ph in 0..n_phases {
            for ti in 0..NUM_TILE_TYPES {
                overflow += usage[ph][ti].saturating_sub(capacity[ti]);
            }
            for oid in 0..n_owners {
                for ti in 0..NUM_TILE_TYPES {
                    overflow += owned[ph][oid][ti].saturating_sub(owner_limit[ph][oid][ti]);
                }
            }
        }
        let external_connections: usize = (0..n_nodes)
            .map(|src| {
                let gs = node_group[src];
                let src_is_comm = p.template_is_comm[groups[gs].template];
                p.out_edges[src]
                    .iter()
                    .filter(|&&(dst, ch)| {
                        !internal_tokens.contains(&ch)
                            && (gs != node_group[dst]
                                || (!src_is_comm && node_stage[src] >= node_stage[dst]))
                    })
                    .count()
            })
            .sum();

        let score = Score {
            overflow,
            groups: groups.len(),
            external_connections,
            unused_slots,
        };

        Self {
            groups,
            group_reserved,
            node_group,
            node_stage,
            usage,
            capacity,
            owned,
            owner_limit,
            pg_overflow,
            score,
            affected_nodes: Vec::with_capacity(32),
            affected_pgs: Vec::with_capacity(8),
            old_tokens: Vec::with_capacity(8),
            new_tokens: Vec::with_capacity(8),
            seen_node_gen: vec![0; n_nodes],
            gen: 0,
            tentative_loc: vec![(0, 0, false, TileType::PMU); n_nodes],
            pg_members_buf: Vec::with_capacity(16),
            tentative_pg_ov: Vec::with_capacity(8),
        }
    }

    #[inline]
    fn dec_group_usage(&mut self, p: &Problem, first_node: usize, template: usize) -> isize {
        let ph = p.phase[first_node];
        let ti = p.template_tile_idx[template];
        let mut delta = 0isize;
        self.usage[ph][ti] -= 1;
        if self.usage[ph][ti] >= self.capacity[ti] {
            delta -= 1;
        }
        if let Some(oid) = p.node_owner_id[first_node] {
            self.owned[ph][oid][ti] -= 1;
            if self.owned[ph][oid][ti] >= self.owner_limit[ph][oid][ti] {
                delta -= 1;
            }
        }
        delta
    }

    #[inline]
    fn inc_group_usage(&mut self, p: &Problem, first_node: usize, template: usize) -> isize {
        let ph = p.phase[first_node];
        let ti = p.template_tile_idx[template];
        let mut delta = 0isize;
        if self.usage[ph][ti] >= self.capacity[ti] {
            delta += 1;
        }
        self.usage[ph][ti] += 1;
        if let Some(oid) = p.node_owner_id[first_node] {
            if self.owned[ph][oid][ti] >= self.owner_limit[ph][oid][ti] {
                delta += 1;
            }
            self.owned[ph][oid][ti] += 1;
        }
        delta
    }

    fn record_new_group(&mut self, p: &Problem, gid: usize, g: &Group, gen: u32, tmp_tokens: &mut Vec<ChannelID>) {
        let is_comm = p.template_is_comm[g.template];
        let ty = p.template_tile_type[g.template];
        p.port_checker.internal_tokens_into(&g.nodes, tmp_tokens);
        for &ch in tmp_tokens.iter() {
            if !self.new_tokens.contains(&ch) {
                self.new_tokens.push(ch);
            }
        }
        for (stage, &u) in g.nodes.iter().enumerate() {
            self.seen_node_gen[u] = gen;
            self.tentative_loc[u] = (gid, stage, is_comm, ty);
            self.affected_nodes.push(u);
            if let Some(pg) = p.node_shared_pg[u] {
                if !self.affected_pgs.contains(&pg) {
                    self.affected_pgs.push(pg);
                }
            }
        }
    }

    fn eval_move(&mut self, p: &Problem, mv: &ProposedMove) -> Score {
        if self.gen == u32::MAX {
            self.seen_node_gen.fill(0);
            self.gen = 0;
        }
        self.gen += 1;
        let gen = self.gen;

        self.affected_nodes.clear();
        self.affected_pgs.clear();
        self.old_tokens.clear();
        self.new_tokens.clear();
        self.tentative_pg_ov.clear();

        let mut overflow_delta = 0isize;
        let mut unused_delta = 0isize;
        let groups_delta: isize;
        let mut tmp_tokens = Vec::new();

        match mv {
            ProposedMove::ReplaceOne { a, new_a } => {
                groups_delta = 0;
                let old_a_first = self.groups[*a].nodes[0];
                let old_a_tpl = self.groups[*a].template;
                let old_a_len = self.groups[*a].nodes.len();
                unused_delta -= (p.template_len[old_a_tpl] - old_a_len) as isize;
                unused_delta += (p.template_len[new_a.template] - new_a.nodes.len()) as isize;
                p.port_checker.internal_tokens_into(&self.groups[*a].nodes, &mut self.old_tokens);
                overflow_delta += self.dec_group_usage(p, old_a_first, old_a_tpl);
                overflow_delta += self.inc_group_usage(p, new_a.nodes[0], new_a.template);
                self.record_new_group(p, *a, new_a, gen, &mut tmp_tokens);
            }
            ProposedMove::Split { a, new_a, new_b } => {
                groups_delta = 1;
                let old_a_first = self.groups[*a].nodes[0];
                let old_a_tpl = self.groups[*a].template;
                let old_a_len = self.groups[*a].nodes.len();
                unused_delta -= (p.template_len[old_a_tpl] - old_a_len) as isize;
                unused_delta += (p.template_len[new_a.template] - new_a.nodes.len()) as isize;
                unused_delta += (p.template_len[new_b.template] - new_b.nodes.len()) as isize;
                p.port_checker.internal_tokens_into(&self.groups[*a].nodes, &mut self.old_tokens);
                overflow_delta += self.dec_group_usage(p, old_a_first, old_a_tpl);
                overflow_delta += self.inc_group_usage(p, new_a.nodes[0], new_a.template);
                overflow_delta += self.inc_group_usage(p, new_b.nodes[0], new_b.template);
                let new_b_gid = self.groups.len();
                self.record_new_group(p, *a, new_a, gen, &mut tmp_tokens);
                self.record_new_group(p, new_b_gid, new_b, gen, &mut tmp_tokens);
            }
            ProposedMove::ReplaceTwo { a, new_a, b, new_b } => {
                groups_delta = 0;
                let old_a_first = self.groups[*a].nodes[0];
                let old_a_tpl = self.groups[*a].template;
                let old_b_first = self.groups[*b].nodes[0];
                let old_b_tpl = self.groups[*b].template;
                unused_delta -= (p.template_len[old_a_tpl] - self.groups[*a].nodes.len()) as isize;
                unused_delta -= (p.template_len[old_b_tpl] - self.groups[*b].nodes.len()) as isize;
                unused_delta += (p.template_len[new_a.template] - new_a.nodes.len()) as isize;
                unused_delta += (p.template_len[new_b.template] - new_b.nodes.len()) as isize;
                p.port_checker.internal_tokens_into(&self.groups[*a].nodes, &mut self.old_tokens);
                p.port_checker.internal_tokens_into(&self.groups[*b].nodes, &mut tmp_tokens);
                for &ch in &tmp_tokens {
                    if !self.old_tokens.contains(&ch) {
                        self.old_tokens.push(ch);
                    }
                }
                overflow_delta += self.dec_group_usage(p, old_a_first, old_a_tpl);
                overflow_delta += self.dec_group_usage(p, old_b_first, old_b_tpl);
                overflow_delta += self.inc_group_usage(p, new_a.nodes[0], new_a.template);
                overflow_delta += self.inc_group_usage(p, new_b.nodes[0], new_b.template);
                self.record_new_group(p, *a, new_a, gen, &mut tmp_tokens);
                self.record_new_group(p, *b, new_b, gen, &mut tmp_tokens);
            }
            ProposedMove::MergeRemove { a, b, new_b } => {
                groups_delta = -1;
                let old_a_first = self.groups[*a].nodes[0];
                let old_a_tpl = self.groups[*a].template;
                let old_b_first = self.groups[*b].nodes[0];
                let old_b_tpl = self.groups[*b].template;
                unused_delta -= (p.template_len[old_a_tpl] - self.groups[*a].nodes.len()) as isize;
                unused_delta -= (p.template_len[old_b_tpl] - self.groups[*b].nodes.len()) as isize;
                unused_delta += (p.template_len[new_b.template] - new_b.nodes.len()) as isize;
                p.port_checker.internal_tokens_into(&self.groups[*a].nodes, &mut self.old_tokens);
                p.port_checker.internal_tokens_into(&self.groups[*b].nodes, &mut tmp_tokens);
                for &ch in &tmp_tokens {
                    if !self.old_tokens.contains(&ch) {
                        self.old_tokens.push(ch);
                    }
                }
                overflow_delta += self.dec_group_usage(p, old_a_first, old_a_tpl);
                overflow_delta += self.dec_group_usage(p, old_b_first, old_b_tpl);
                overflow_delta += self.inc_group_usage(p, new_b.nodes[0], new_b.template);
                self.record_new_group(p, *b, new_b, gen, &mut tmp_tokens);
            }
        }

        // Exact co-location transition overflow for touched shared placement groups.
        for &pg in &self.affected_pgs {
            self.pg_members_buf.clear();
            for &u in &p.shared_pg_members[pg] {
                let (gid, stage, ty) = if self.seen_node_gen[u] == gen {
                    let (g, st, _, t) = self.tentative_loc[u];
                    (g, st, t)
                } else {
                    let g = self.node_group[u];
                    (g, self.node_stage[u], p.template_tile_type[self.groups[g].template])
                };
                self.pg_members_buf.push((gid, stage, ty));
            }
            self.pg_members_buf.sort_unstable_by_key(|&(gid, stage, _)| (gid, stage));
            let mut new_pg_ov = 0usize;
            let mut prev_ty: Option<TileType> = None;
            for &(_, _, ty) in &self.pg_members_buf {
                if let Some(prev) = prev_ty {
                    if prev != ty {
                        new_pg_ov += 1;
                    }
                }
                prev_ty = Some(ty);
            }
            overflow_delta += new_pg_ov as isize - self.pg_overflow[pg] as isize;
            self.tentative_pg_ov.push((pg, new_pg_ov));
        }

        // Exact external_connections delta over all unique edges incident to affected_nodes.
        let mut old_ext = 0usize;
        let mut new_ext = 0usize;
        for &u in &self.affected_nodes {
            let old_gs = self.node_group[u];
            let old_st_u = self.node_stage[u];
            let old_comm_u = p.template_is_comm[self.groups[old_gs].template];
            let (new_gs, new_st_u, new_comm_u, _) = self.tentative_loc[u];

            for &(dst, ch) in &p.out_edges[u] {
                // Old contribution
                if !self.old_tokens.contains(&ch) {
                    let old_gd = self.node_group[dst];
                    if old_gs != old_gd || (!old_comm_u && old_st_u >= self.node_stage[dst]) {
                        old_ext += 1;
                    }
                }
                // New contribution
                if !self.new_tokens.contains(&ch) {
                    let (new_gd, new_st_d) = if self.seen_node_gen[dst] == gen {
                        let (g, st, _, _) = self.tentative_loc[dst];
                        (g, st)
                    } else {
                        (self.node_group[dst], self.node_stage[dst])
                    };
                    if new_gs != new_gd || (!new_comm_u && new_st_u >= new_st_d) {
                        new_ext += 1;
                    }
                }
            }

            for &(src, ch) in &p.in_edges[u] {
                if self.seen_node_gen[src] == gen {
                    continue; // Already counted when processing out_edges[src].
                }
                // src is outside affected_nodes, so src and u are in different groups both before and after,
                // and ch cannot be an internal PMU token channel.
                // Still check exact predicate in case of any degenerate edge.
                let gs = self.node_group[src];
                if !self.old_tokens.contains(&ch) {
                    if gs != old_gs || (!p.template_is_comm[self.groups[gs].template] && self.node_stage[src] >= old_st_u) {
                        old_ext += 1;
                    }
                }
                if !self.new_tokens.contains(&ch) {
                    if gs != new_gs || (!p.template_is_comm[self.groups[gs].template] && self.node_stage[src] >= new_st_u) {
                        new_ext += 1;
                    }
                }
            }
        }

        Score {
            overflow: (self.score.overflow as isize + overflow_delta) as usize,
            groups: (self.score.groups as isize + groups_delta) as usize,
            external_connections: self.score.external_connections + new_ext - old_ext,
            unused_slots: (self.score.unused_slots as isize + unused_delta) as usize,
        }
    }

    fn abort_move(&mut self, p: &Problem, mv: &ProposedMove) {
        match mv {
            ProposedMove::ReplaceOne { a, new_a } => {
                let (a_first, a_tpl) = (self.groups[*a].nodes[0], self.groups[*a].template);
                self.dec_group_usage(p, new_a.nodes[0], new_a.template);
                self.inc_group_usage(p, a_first, a_tpl);
            }
            ProposedMove::Split { a, new_a, new_b } => {
                let (a_first, a_tpl) = (self.groups[*a].nodes[0], self.groups[*a].template);
                self.dec_group_usage(p, new_b.nodes[0], new_b.template);
                self.dec_group_usage(p, new_a.nodes[0], new_a.template);
                self.inc_group_usage(p, a_first, a_tpl);
            }
            ProposedMove::ReplaceTwo { a, new_a, b, new_b } => {
                let (a_first, a_tpl) = (self.groups[*a].nodes[0], self.groups[*a].template);
                let (b_first, b_tpl) = (self.groups[*b].nodes[0], self.groups[*b].template);
                self.dec_group_usage(p, new_b.nodes[0], new_b.template);
                self.dec_group_usage(p, new_a.nodes[0], new_a.template);
                self.inc_group_usage(p, b_first, b_tpl);
                self.inc_group_usage(p, a_first, a_tpl);
            }
            ProposedMove::MergeRemove { a, b, new_b } => {
                let (a_first, a_tpl) = (self.groups[*a].nodes[0], self.groups[*a].template);
                let (b_first, b_tpl) = (self.groups[*b].nodes[0], self.groups[*b].template);
                self.dec_group_usage(p, new_b.nodes[0], new_b.template);
                self.inc_group_usage(p, b_first, b_tpl);
                self.inc_group_usage(p, a_first, a_tpl);
            }
        }
    }

    fn commit_move(&mut self, mv: ProposedMove, new_score: Score) {
        self.score = new_score;
        for &(pg, ov) in &self.tentative_pg_ov {
            self.pg_overflow[pg] = ov;
        }
        match mv {
            ProposedMove::ReplaceOne { a, new_a } => {
                for (st, &u) in new_a.nodes.iter().enumerate() {
                    self.node_group[u] = a;
                    self.node_stage[u] = st;
                }
                self.groups[a] = new_a;
            }
            ProposedMove::Split { a, new_a, new_b } => {
                let b = self.groups.len();
                for (st, &u) in new_a.nodes.iter().enumerate() {
                    self.node_group[u] = a;
                    self.node_stage[u] = st;
                }
                for (st, &u) in new_b.nodes.iter().enumerate() {
                    self.node_group[u] = b;
                    self.node_stage[u] = st;
                }
                self.groups[a] = new_a;
                self.groups.push(new_b);
                self.group_reserved.push(false);
            }
            ProposedMove::ReplaceTwo { a, new_a, b, new_b } => {
                for (st, &u) in new_a.nodes.iter().enumerate() {
                    self.node_group[u] = a;
                    self.node_stage[u] = st;
                }
                for (st, &u) in new_b.nodes.iter().enumerate() {
                    self.node_group[u] = b;
                    self.node_stage[u] = st;
                }
                self.groups[a] = new_a;
                self.groups[b] = new_b;
            }
            ProposedMove::MergeRemove { a, b, new_b } => {
                self.groups[b] = new_b;
                self.groups.remove(a);
                self.group_reserved.remove(a);
                let new_b_idx = if b > a { b - 1 } else { b };
                for (st, &u) in self.groups[new_b_idx].nodes.iter().enumerate() {
                    self.node_group[u] = new_b_idx;
                    self.node_stage[u] = st;
                }
                for gid in a..self.groups.len() {
                    for &u in &self.groups[gid].nodes {
                        self.node_group[u] = gid;
                    }
                }
            }
        }
    }

    /// O(1) MergeRemove commit using `swap_remove(a)` (instead of O(N) `remove(a)`
    /// + full suffix re-indexing). Safe for `greedy_prepack` which indexes groups
    /// exclusively through `node_group[u]`.
    fn commit_merge_fast(&mut self, a: usize, b: usize, new_b: Group, new_score: Score) {
        self.score = new_score;
        for &(pg, ov) in &self.tentative_pg_ov {
            self.pg_overflow[pg] = ov;
        }
        self.groups[b] = new_b;
        let last = self.groups.len() - 1;
        self.groups.swap_remove(a);
        self.group_reserved.swap_remove(a);
        let new_b_idx = if b == last { a } else { b };
        for (st, &u) in self.groups[new_b_idx].nodes.iter().enumerate() {
            self.node_group[u] = new_b_idx;
            self.node_stage[u] = st;
        }
        // If another group (not b) was swapped from `last` into slot `a`, update its nodes.
        if a < self.groups.len() && a != new_b_idx {
            for &u in &self.groups[a].nodes {
                self.node_group[u] = a;
            }
        }
    }
}

// During initial seeding every candidate appends the SAME singleton node.
// Group count, communication and all previous groups are therefore constant.
// Only capacity, shared-placement type transitions and unused slots can differ.
// Track those exactly instead of rebuilding whole-graph scores O(N^2) times.
#[inline]
fn tile_scarcity_rank(ty: TileType) -> usize {
    match ty {
        TileType::CU => 0,
        TileType::PMU => 1,
        TileType::Collective => 2,
        TileType::MMU => 3,
        TileType::IO => 4,
        _ => 5,
    }
}

#[derive(Default)]
struct SeedUsage {
    usage: HashMap<(usize, TileType), usize>,
    owned: HashMap<(usize, ChipletPlacement, TileType), usize>,
    coloc: BTreeMap<usize, TileType>,
}
impl SeedUsage {
    fn new(p: &Problem, groups: &[Group]) -> Self {
        let mut result=Self { usage:p.reservations.clone(), ..Self::default() };
        for group in groups { result.append(p,group); }
        result
    }
    fn append(&mut self, p: &Problem, group: &Group) {
        let ty=node_type_to_tile_type(&p.templates[group.template].types);
        let phase=p.phase[group.nodes[0]];
        *self.usage.entry((phase,ty)).or_default()+=1;
        if let Some(owner)=p.ctx.graph[group.nodes[0]].get_meta().chiplet_placement {
            *self.owned.entry((phase,owner,ty)).or_default()+=1;
        }
        for &n in &group.nodes {
            if let Some(pg)=p.ctx.graph[n].get_meta().placement_group
                .filter(|pg|p.shared_placement_groups.contains(pg)) {
                self.coloc.insert(pg,ty);
            }
        }
    }
    fn key(&self,p:&Problem,group:&Group)->(usize,usize,usize,usize) {
        assert_eq!(group.nodes.len(),1);
        let n=group.nodes[0]; let meta=p.ctx.graph[n].get_meta();
        let ty=node_type_to_tile_type(&p.templates[group.template].types);
        let phase=p.phase[n];
        let mut overflow=usize::from(self.usage.get(&(phase,ty)).copied().unwrap_or(0)
            >=p.capacity.get(&ty).copied().unwrap_or(0));
        if let Some(owner)=meta.chiplet_placement {
            overflow+=usize::from(self.owned.get(&(phase,owner,ty)).copied().unwrap_or(0)
                >=p.owner_limit(phase,owner,ty));
        }
        if let Some(pg)=meta.placement_group.filter(|pg|p.shared_placement_groups.contains(pg)) {
            overflow+=usize::from(self.coloc.get(&pg).is_some_and(|previous|*previous!=ty));
        }
        (overflow,tile_scarcity_rank(ty),p.templates[group.template].types.len(),group.template)
    }
}

// Exact-incumbent diagnostics deliberately reuse the production legality checks.
fn snapshot_identity(p: &Problem, atomic: &[Group]) -> serde_json::Value {
    let mut reservations: Vec<_> = p.reservations.iter().map(|((ph,ty),n)| (*ph,format!("{ty:?}"),*n)).collect();
    reservations.sort();
    let mut owned_capacity:Vec<_>=p.owner_capacity.iter().map(|((o,t),n)|
        (o.domain,o.shard,o.grid_rows,o.grid_cols,format!("{t:?}"),*n)).collect();
    owned_capacity.sort();
    let mut phase_owner_reservations: Vec<_> = p.phase_owner_reservations.iter().map(|((ph,domain,ty),n)| (*ph,*domain,format!("{ty:?}"),*n)).collect();
    phase_owner_reservations.sort();
    let mut anchors: Vec<_> = p.replay_anchors.iter().copied().collect(); anchors.sort();
    let mut capacity:Vec<_>=p.capacity.iter().map(|(t,n)|(format!("{t:?}"),*n)).collect(); capacity.sort();
    serde_json::json!({"nodes":p.ctx.graph.iter().map(|n|format!("{n:?}")).collect::<Vec<_>>(),
        "phase":p.phase,"reservations":reservations,"owned_capacity":owned_capacity,"phase_owner_reservations":phase_owner_reservations,"anchors":anchors,
        "atomic":atomic.iter().map(|g|(&g.nodes,&p.templates[g.template].name)).collect::<Vec<_>>(),
        "fabric":capacity})
}

fn load_snapshot(p: &mut Problem, atomic: &[Group], value: &serde_json::Value) -> Result<Vec<Group>,String> {
    if value["version"].as_u64()!=Some(1) {return Err("unsupported packing snapshot version".into());}
    let expected=snapshot_identity(p,atomic);
    let actual=value["identity"].clone();
    if actual!=expected {
        if let Some(path)=std::env::var_os("HWSIM_PACK_IDENTITY_DIAGNOSTIC") {
            std::fs::write(path,serde_json::to_vec_pretty(&expected).unwrap()).map_err(|e|e.to_string())?;
        }
        let fields: Vec<_> = expected.as_object().unwrap().iter()
            .filter(|(key,v)| actual.get(*key) != Some(*v)).map(|(key,_)| key.as_str()).collect();
        return Err(format!("packing snapshot graph/phase/reservation/core identity mismatch in {}", fields.join(", ")));
    }
    let mut groups=Vec::new();
    for entry in value["groups"].as_array().ok_or("missing groups")? {
        let ids:Vec<usize>=serde_json::from_value(entry["nodes"].clone()).map_err(|e|e.to_string())?;
        if ids.is_empty() || ids.iter().any(|n|*n>=p.ctx.graph.len()) {return Err("empty or out-of-range snapshot group".into());}
        let template=entry["template"].as_str().ok_or("missing template")?;
        let g=p.layouts(ids.clone()).into_iter().find(|g|g.nodes==ids&&p.templates[g.template].name==template)
            .ok_or("snapshot group fails normal template/convexity/ports/ownership checks")?;
        groups.push(g);
    }
    let mut ids:Vec<_>=groups.iter().flat_map(|g|g.nodes.iter().copied()).collect(); ids.sort();
    if ids!=(0..p.ctx.graph.len()).collect::<Vec<_>>() {return Err("snapshot nodes must occur exactly once".into());}
    if atomic.iter().any(|a|!groups.contains(a)) {return Err("snapshot changed an atomic GEMM core".into());}
    Ok(groups)
}

/// Validate an explicitly requested post-boundary regrouping with normal
/// template, convexity, ownership and physical lane checks. Unchanged groups
/// retain phase-boundary legality established by phase_concat.
pub fn scan_template_layout_options(nodes: &NodeVec, original: &PackedGroups,
    requested: &[(String, Vec<usize>)]) -> Vec<serde_json::Value> {
    let mut p=Problem::new(nodes,&crate::compiler::fabric::default_fabric(),&[]);
    requested.iter().map(|(name,ids)| {
        let mut layouts=p.layouts(ids.clone());
        if original.iter().any(|(t,old,_)|t==name&&old==ids) {
            let template=p.templates.iter().position(|t|t.name==*name).unwrap();
            if !layouts.iter().any(|g|g.template==template) {layouts.push(Group{nodes:ids.clone(),template});}
        }
        serde_json::json!(layouts.iter().map(|g|serde_json::json!({"template":p.templates[g.template].name,"nodes":g.nodes})).collect::<Vec<_>>())
    }).collect()
}

pub fn validate_scan_template_groups(nodes: &NodeVec, original: &PackedGroups,
    requested: &[(String, Vec<usize>)]) -> Result<PackedGroups,String> {
    let mut p=Problem::new(nodes,&crate::compiler::fabric::default_fabric(),&[]);
    let mut seen=vec![false;nodes.len()]; let mut checked=Vec::new();
    for (name,ids) in requested {
        if ids.is_empty() || ids.iter().any(|&n|n>=nodes.len()) {return Err("empty/out-of-range template group".into());}
        for &n in ids {if seen[n] {return Err(format!("template duplicates node {n}"));} seen[n]=true;}
        let same=original.iter().any(|(t,old,_)|t==name&&old==ids);
        let template=p.templates.iter().position(|t|t.name==*name).ok_or("unknown template")?;
        let g=if same {Group{nodes:ids.clone(),template}} else {
            p.layouts(ids.clone()).into_iter().find(|g|g.template==template)
                .ok_or_else(||format!("illegal template {name}: {ids:?}"))?
        };
        checked.push(g);
    }
    if seen.iter().any(|v|!*v) {return Err("template omits nodes".into());}
    let collisions=p.scan_collisions(&checked);
    if !collisions.is_empty(){return Err(format!("template duplicates full-rate pairs: {collisions:?}"));}
    Ok(checked.into_iter().map(|g|(p.templates[g.template].name.clone(),g.nodes,p.templates[g.template].types.clone())).collect())
}

/// Bounded evacuation of one small non-atomic group. Every intermediate
/// group remains legal; only a strict capacity improvement is adopted.
fn repair_incumbent(p: &mut Problem, groups: &[Group], reserved: &HashSet<usize>) -> Option<Vec<Group>> {
    fn evacuate(p:&mut Problem, groups:Vec<Group>, source:usize, remaining:&[usize],
        reserved:&HashSet<usize>, initial:Score, budget:&mut usize)->Option<Vec<Group>> {
        if *budget==0 {return None;} *budget-=1;
        if remaining.is_empty() {
            let mut result=groups; result.remove(source);
            return (p.score(&result).overflow<initial.overflow).then_some(result);
        }
        let n=remaining[0];
        for target in 0..groups.len() {
            if target==source || groups[target].nodes.iter().any(|n|reserved.contains(n))
                || p.phase[groups[target].nodes[0]]!=p.phase[n] {continue;}
            // Explicitly owned groups on other chiplets can never accept this
            // node. Do not spend the bounded allocator budget on those sites.
            let source_owner = p.ctx.graph[n].get_meta().chiplet_placement;
            if groups[target].nodes.iter().any(|&i| {
                let target_owner = p.ctx.graph[i].get_meta().chiplet_placement;
                source_owner.is_some() && target_owner.is_some() && source_owner != target_owner
            }) { continue; }
            if *budget==0 {return None;} *budget-=1; // Count rejected allocator probes too.
            let mut ids=groups[target].nodes.clone(); ids.push(n);
            for layout in p.layouts(ids) {
                let mut trial=groups.clone(); trial[target]=layout;
                // Source is only a staging list. It is removed before scoring;
                // all newly formed destination groups use the normal allocator.
                trial[source].nodes.retain(|x|*x!=n);
                if let Some(result)=evacuate(p,trial,source,&remaining[1..],reserved,initial,budget) {return Some(result);}
                if *budget==0 {return None;}
            }
        }
        None
    }
    let initial=p.score(groups); let mut budget=100_000usize;
    // Try every cheap whole-group retarget before spending the bounded
    // search budget on evacuation of the first difficult group. Otherwise
    // one unmovable IO reader hides legal metadata moves later in the list.
    for retarget_only in [true, false] {
        for source in 0..groups.len() {
            let ids=&groups[source].nodes;
            let phase=p.phase[ids[0]];
            let ty=node_type_to_tile_type(&p.templates[groups[source].template].types);
            let used=groups.iter().filter(|g|p.phase[g.nodes[0]]==phase && node_type_to_tile_type(&p.templates[g.template].types)==ty).count();
            let global_overflow=used+p.reservations.get(&(phase,ty)).copied().unwrap_or(0)>p.capacity.get(&ty).copied().unwrap_or(0);
            let owner_overflow=p.ctx.graph[ids[0]].get_meta().chiplet_placement.is_some_and(|owner| {
                let owned=groups.iter().filter(|g|p.phase[g.nodes[0]]==phase
                    && p.ctx.graph[g.nodes[0]].get_meta().chiplet_placement==Some(owner)
                    && node_type_to_tile_type(&p.templates[g.template].types)==ty).count();
                owned>p.owner_limit(phase,owner,ty)
            });
            if !global_overflow && !owner_overflow {continue;}
            if ids.iter().any(|n|reserved.contains(n)) {continue;}
            // A legal template change can free a scarce local IO site without
            // moving any operator or touching its chiplet/phase/atomic membership.
            if retarget_only {
            for alternative in p.layouts(ids.clone()) {
                if budget==0 {return None;} budget-=1;
                let mut trial=groups.to_vec();trial[source]=alternative;
                if p.score(&trial).overflow<initial.overflow {
                    eprintln!("Packing legal repair retargeted group {source}: {:?} -> {:?}",initial,p.score(&trial));
                    return Some(trial);
                }
            }
            continue;
            }
            if ids.len()>3 || ids.iter().any(|n|!p.can_extract_node(*n)) {continue;}
            if let Some(result)=evacuate(p,groups.to_vec(),source,ids,reserved,initial,&mut budget) {
                eprintln!("Packing legal repair evacuated nodes {:?}: {:?} -> {:?}; probes={}",ids,initial,p.score(&result),100_000-budget);
                return Some(result);
            }
        }
    }
    eprintln!("Packing legal repair found no improvement in {} probes",100_000-budget);
    None
}

fn save_snapshot(p: &Problem, atomic: &[Group], groups: &[Group], path: &str, config: &PackingConfig) -> Result<(),String> {
    use sha2::{Digest,Sha256};
    let exe=std::env::current_exe().map_err(|e|e.to_string())?;
    let binary=std::fs::read(exe).map_err(|e|e.to_string())?;
    let source=std::env::var("HWSIM_PACK_SOURCE_PB").ok().map(|path|std::fs::read(path).map(|b|format!("{:x}",Sha256::digest(b)))).transpose().map_err(|e|e.to_string())?;
    let score=p.score(groups);
    let value=serde_json::json!({"version":1,"identity":snapshot_identity(p,atomic),"source_pb_sha256":source,
        "compiler_sha256":format!("{:x}",Sha256::digest(binary)),"seed":config.seed,"iterations":config.iterations,
        "score":{"overflow":score.overflow,"groups":score.groups,"external_connections":score.external_connections,"unused_slots":score.unused_slots},
        "groups":groups.iter().map(|g|serde_json::json!({"nodes":g.nodes,"template":p.templates[g.template].name})).collect::<Vec<_>>()});
    std::fs::write(path,serde_json::to_vec_pretty(&value).unwrap()).map_err(|e|e.to_string())
}

/// Empty `phases` scores resources per context (automatic phase planning
/// follows). Explicit phases score the combined demand of their contexts.
/// Capacity is a search objective; stage/port/ownership legality is mandatory.
/// Deterministic O(V + E) greedy pre-packer run before SA (opt out with
/// `HWSIM_PACK_NO_GREEDY=1`).
///
/// 1. Connected-neighbor coalescing (up to 4 sweeps): folds connected
///    same-phase, same-owner operators into `IO_3META_PMU` (up to 3 Metas),
///    `MATMUL_2BUF_1BUF` (EW/PMU around Matmul), `COMPUTE_DIRECT` (2 EW + Meta),
///    and `PMU_SCAN` (up to 6 EW + 8 Meta chains).
/// 2. Same-(phase, context, owner) bin-packing of remaining unreserved CU/PMU
///    groups (bounded lookback per bucket so runtime stays O(V)): packs
///    independent singletons/pairs into `COMPUTE_DIRECT` and idle `PMU_SCAN`.
///
/// Every merge uses `p.layouts_ref` (exact template/stage/4-port/convexity
/// legality) and `state.eval_move` (exact capacity/overflow/co-location score),
/// strictly refusing any move that increases `overflow` or fails to improve
/// `Score`.
fn greedy_prepack(p: &mut Problem, state: &mut SearchState) {
    let mut merged_buf: Vec<usize> = Vec::with_capacity(p.max_template_len + 1);
    let mut options_buf: Vec<Group> = Vec::with_capacity(p.templates.len());
    let initial_groups = state.groups.len();
    let mut group_uid: Vec<u64> = (0..state.groups.len() as u64).collect();
    let mut next_uid: u64 = state.groups.len() as u64;
    let mut failed_layouts: HashSet<(u64, u64)> = HashSet::new();

    let try_merge = |p: &mut Problem,
                     state: &mut SearchState,
                     a: usize,
                     b: usize,
                     merged_buf: &mut Vec<usize>,
                     options_buf: &mut Vec<Group>,
                     group_uid: &mut Vec<u64>,
                     next_uid: &mut u64,
                     failed_layouts: &mut HashSet<(u64, u64)>|
     -> bool {
        if a == b || state.group_reserved[a] || state.group_reserved[b] {
            return false;
        }
        let na = state.groups[a].nodes.len();
        let nb = state.groups[b].nodes.len();
        if na + nb > p.max_template_len {
            return false;
        }
        let u0 = state.groups[a].nodes[0];
        let v0 = state.groups[b].nodes[0];
        if p.phase[u0] != p.phase[v0]
            || p.node_context[u0] != p.node_context[v0]
            || p.node_owner_id[u0] != p.node_owner_id[v0]
        {
            return false;
        }
        let (ua, ub) = (group_uid[a], group_uid[b]);
        let fail_key = if ua < ub { (ua, ub) } else { (ub, ua) };
        if failed_layouts.contains(&fail_key) {
            return false;
        }
        merged_buf.clear();
        merged_buf.extend_from_slice(&state.groups[b].nodes);
        merged_buf.extend_from_slice(&state.groups[a].nodes);
        p.compute_layouts_into(merged_buf, options_buf);
        if options_buf.is_empty() {
            failed_layouts.insert(fail_key);
            return false;
        }
        let cur_score = state.score;
        let mut best_opt: Option<((usize, usize, usize, usize, usize), Score, usize)> = None;
        for (oi, opt) in options_buf.iter().enumerate() {
            let opt_ty = p.template_tile_type[opt.template];
            let mv = ProposedMove::MergeRemove {
                a,
                b,
                new_b: opt.clone(),
            };
            let sc = state.eval_move(p, &mv);
            state.abort_move(p, &mv);
            if sc.overflow <= cur_score.overflow && sc < cur_score {
                let rank = (
                    sc.overflow,
                    sc.groups,
                    sc.external_connections,
                    tile_scarcity_rank(opt_ty),
                    sc.unused_slots,
                );
                if best_opt.as_ref().is_none_or(|(br, _, _)| rank < *br) {
                    best_opt = Some((rank, sc, oi));
                }
            }
        }
        if let Some((_, best_sc, best_oi)) = best_opt {
            let best_grp = options_buf.swap_remove(best_oi);
            let mv = ProposedMove::MergeRemove {
                a,
                b,
                new_b: best_grp,
            };
            let sc = state.eval_move(p, &mv);
            debug_assert_eq!(sc, best_sc);
            let ProposedMove::MergeRemove { new_b, .. } = mv else { unreachable!() };
            state.commit_merge_fast(a, b, new_b, sc);
            // Mirror swap_remove(a) on group_uid and assign fresh unique ID to merged group b.
            let b_after = if b == group_uid.len() - 1 { a } else { b };
            group_uid.swap_remove(a);
            group_uid[b_after] = *next_uid;
            *next_uid += 1;
            return true;
        }
        false
    };

    // Pass 1: Connected-neighbor coalescing (IO -> Meta, Matmul -> EW, EW/Meta chains).
    for _sweep in 0..4 {
        let mut progress = 0usize;
        let n_nodes = p.ctx.graph.len();
        for u in 0..n_nodes {
            let a = state.node_group[u];
            if state.group_reserved[a] {
                continue;
            }
            let n_neighbors = p.neighbors[u].len();
            for ni in 0..n_neighbors {
                let v = p.neighbors[u][ni];
                let a_now = state.node_group[u];
                let b_now = state.node_group[v];
                if a_now == b_now {
                    continue;
                }
                if try_merge(
                    p,
                    state,
                    a_now,
                    b_now,
                    &mut merged_buf,
                    &mut options_buf,
                    &mut group_uid,
                    &mut next_uid,
                    &mut failed_layouts,
                ) {
                    progress += 1;
                    break;
                }
            }
        }
        if progress == 0 {
            break;
        }
    }

    // Pass 2: Same-(phase, context, owner) bin-packing of remaining unreserved
    // CU/PMU groups into COMPUTE_DIRECT and idle PMU_SCAN tiles (bounded
    // lookback = 8 bins per bucket for strict O(V) runtime).
    let mut buckets: HashMap<(usize, Option<usize>, Option<usize>), Vec<usize>> = HashMap::new();
    for u in 0..p.ctx.graph.len() {
        let g = state.node_group[u];
        if state.group_reserved[g] || state.groups[g].nodes[0] != u {
            continue;
        }
        let ty = p.template_tile_type[state.groups[g].template];
        if matches!(ty, TileType::CU | TileType::PMU) {
            buckets
                .entry((p.phase[u], p.node_context[u], p.node_owner_id[u]))
                .or_default()
                .push(u);
        }
    }
    let mut keys: Vec<_> = buckets.keys().copied().collect();
    keys.sort_unstable();
    for key in keys {
        let reps = &buckets[&key];
        let mut open_bins: Vec<usize> = Vec::new();
        for &u in reps {
            let a = state.node_group[u];
            if state.group_reserved[a] {
                continue;
            }
            let mut merged = false;
            let start = open_bins.len().saturating_sub(8);
            for idx in (start..open_bins.len()).rev() {
                let b = state.node_group[open_bins[idx]];
                if a == b || state.group_reserved[b] {
                    continue;
                }
                if try_merge(
                    p,
                    state,
                    a,
                    b,
                    &mut merged_buf,
                    &mut options_buf,
                    &mut group_uid,
                    &mut next_uid,
                    &mut failed_layouts,
                ) {
                    merged = true;
                    break;
                }
            }
            if !merged {
                open_bins.push(u);
            }
        }
    }

    if state.groups.len() < initial_groups {
        eprintln!(
            "[greedy-prepack] {} -> {} groups (overflow={})",
            initial_groups, state.groups.len(), state.score.overflow
        );
    }
}

/// Parallel `greedy_prepack` across independent `(phase, owner)` chiplet buckets
/// using `rayon`. Safe and bit-exact when every node has a chiplet owner,
/// `overflow == 0`, and there are no cross-group `shared_placement_groups`.
fn greedy_prepack_parallel(p: &Problem, state: &mut SearchState, reserved: &HashSet<usize>) -> bool {
    use rayon::prelude::*;

    if p.unique_owners.len() <= 1
        || state.score.overflow != 0
        || !p.shared_placement_groups.is_empty()
        || std::env::var("HWSIM_PACK_NO_PARALLEL").as_deref() == Ok("1")
    {
        return false;
    }
    if p.node_owner_id.iter().any(|o| o.is_none()) {
        return false;
    }

    let initial_groups = state.groups.len();
    // Group initial groups by (phase, owner_id).
    let mut bucket_map: BTreeMap<(usize, usize), Vec<(Group, bool)>> = BTreeMap::new();
    for (gi, grp) in state.groups.iter().enumerate() {
        let u0 = grp.nodes[0];
        let key = (p.phase[u0], p.node_owner_id[u0].unwrap());
        bucket_map
            .entry(key)
            .or_default()
            .push((grp.clone(), state.group_reserved[gi]));
    }
    let buckets: Vec<((usize, usize), Vec<(Group, bool)>)> = bucket_map.into_iter().collect();
    let n_nodes = p.ctx.graph.len();

    let results: Vec<Vec<Group>> = buckets
        .into_par_iter()
        .map_init(
            || {
                (
                    ConvexScratch::new(n_nodes),
                    Vec::<usize>::with_capacity(p.max_template_len + 1),
                    Vec::<ChannelID>::with_capacity(32),
                    Vec::<usize>::with_capacity(p.max_template_len + 1),
                    Vec::<Group>::with_capacity(p.templates.len()),
                )
            },
            |(scratch, key_buf, token_buf, merged_buf, options_buf), ((phase, owner_id), init)| {
                let owner = p.unique_owners[owner_id];
                let mut local_limit = [0usize; NUM_TILE_TYPES];
                for ty in [
                    TileType::IO,
                    TileType::PMU,
                    TileType::MU,
                    TileType::CU,
                    TileType::Collective,
                    TileType::MMU,
                    TileType::Reserved,
                ] {
                    local_limit[tile_type_idx(ty)] = p.owner_limit(phase, owner, ty);
                }

                let mut groups: Vec<Group> = Vec::with_capacity(init.len());
                let mut g_reserved: Vec<bool> = Vec::with_capacity(init.len());
                let mut local_used = [0usize; NUM_TILE_TYPES];
                let mut local_nodes: Vec<usize> = Vec::new();
                let mut node_to_local: HashMap<usize, usize> = HashMap::with_capacity(init.len() * 2);

                for (gi, (grp, is_res)) in init.into_iter().enumerate() {
                    let ti = p.template_tile_idx[grp.template];
                    local_used[ti] += 1;
                    for &u in &grp.nodes {
                        local_nodes.push(u);
                        node_to_local.insert(u, gi);
                    }
                    groups.push(grp);
                    g_reserved.push(is_res);
                }
                local_nodes.sort_unstable();

                let mut group_uid: Vec<u64> = (0..groups.len() as u64).collect();
                let mut next_uid: u64 = groups.len() as u64;
                let mut failed_layouts: HashSet<(u64, u64)> = HashSet::new();

                #[allow(clippy::too_many_arguments)]
                fn try_merge_local(
                    p: &Problem,
                    a: usize,
                    b: usize,
                    groups: &mut Vec<Group>,
                    g_reserved: &mut Vec<bool>,
                    local_used: &mut [usize; NUM_TILE_TYPES],
                    local_limit: &[usize; NUM_TILE_TYPES],
                    node_to_local: &mut HashMap<usize, usize>,
                    group_uid: &mut Vec<u64>,
                    next_uid: &mut u64,
                    failed_layouts: &mut HashSet<(u64, u64)>,
                    scratch: &mut ConvexScratch,
                    key_buf: &mut Vec<usize>,
                    token_buf: &mut Vec<ChannelID>,
                    merged_buf: &mut Vec<usize>,
                    options_buf: &mut Vec<Group>,
                ) -> bool {
                    if a == b || g_reserved[a] || g_reserved[b] {
                        return false;
                    }
                    if groups[a].nodes.len() + groups[b].nodes.len() > p.max_template_len {
                        return false;
                    }
                    let u0 = groups[a].nodes[0];
                    let v0 = groups[b].nodes[0];
                    if p.node_context[u0] != p.node_context[v0] {
                        return false;
                    }
                    let (ua, ub) = (group_uid[a], group_uid[b]);
                    let fail_key = if ua < ub { (ua, ub) } else { (ub, ua) };
                    if failed_layouts.contains(&fail_key) {
                        return false;
                    }
                    merged_buf.clear();
                    merged_buf.extend_from_slice(&groups[b].nodes);
                    merged_buf.extend_from_slice(&groups[a].nodes);
                    p.compute_layouts_sync(merged_buf, scratch, key_buf, token_buf, options_buf);
                    if options_buf.is_empty() {
                        failed_layouts.insert(fail_key);
                        return false;
                    }

                    let ti_a = p.template_tile_idx[groups[a].template];
                    let ti_b = p.template_tile_idx[groups[b].template];
                    let merged_len = merged_buf.len();

                    let mut best: Option<((usize, usize), usize)> = None;
                    for (oi, opt) in options_buf.iter().enumerate() {
                        let ti_opt = p.template_tile_idx[opt.template];
                        let used_after = local_used[ti_opt]
                            + 1
                            - usize::from(ti_a == ti_opt)
                            - usize::from(ti_b == ti_opt);
                        if used_after > local_limit[ti_opt] {
                            continue;
                        }
                        let opt_ty = p.template_tile_type[opt.template];
                        let unused = p.template_len[opt.template] - merged_len;
                        let rank = (tile_scarcity_rank(opt_ty), unused);
                        if best.as_ref().is_none_or(|(br, _)| rank < *br) {
                            best = Some((rank, oi));
                        }
                    }

                    if let Some((_, best_oi)) = best {
                        let best_grp = options_buf.swap_remove(best_oi);
                        let ti_opt = p.template_tile_idx[best_grp.template];
                        local_used[ti_a] -= 1;
                        local_used[ti_b] -= 1;
                        local_used[ti_opt] += 1;

                        let last = groups.len() - 1;
                        groups[b] = best_grp;
                        groups.swap_remove(a);
                        g_reserved.swap_remove(a);
                        group_uid.swap_remove(a);
                        let new_b = if b == last { a } else { b };
                        group_uid[new_b] = *next_uid;
                        *next_uid += 1;
                        for &u in &groups[new_b].nodes {
                            node_to_local.insert(u, new_b);
                        }
                        if a < groups.len() && a != new_b {
                            for &u in &groups[a].nodes {
                                node_to_local.insert(u, a);
                            }
                        }
                        return true;
                    }
                    false
                }

                // Pass 1: Connected-neighbor coalescing (up to 4 sweeps).
                for _sweep in 0..4 {
                    let mut progress = 0usize;
                    for &u in &local_nodes {
                        let a = node_to_local[&u];
                        if g_reserved[a] {
                            continue;
                        }
                        for &v in &p.neighbors[u] {
                            let Some(&b_now) = node_to_local.get(&v) else {
                                continue;
                            };
                            let a_now = node_to_local[&u];
                            if a_now == b_now {
                                continue;
                            }
                            if try_merge_local(
                                p,
                                a_now,
                                b_now,
                                &mut groups,
                                &mut g_reserved,
                                &mut local_used,
                                &local_limit,
                                &mut node_to_local,
                                &mut group_uid,
                                &mut next_uid,
                                &mut failed_layouts,
                                scratch,
                                key_buf,
                                token_buf,
                                merged_buf,
                                options_buf,
                            ) {
                                progress += 1;
                                break;
                            }
                        }
                    }
                    if progress == 0 {
                        break;
                    }
                }

                // Pass 2: Same-context bin-packing of remaining unreserved CU/PMU groups.
                let mut ctx_buckets: BTreeMap<Option<usize>, Vec<usize>> = BTreeMap::new();
                for &u in &local_nodes {
                    let g = node_to_local[&u];
                    if g_reserved[g] || groups[g].nodes[0] != u {
                        continue;
                    }
                    let ty = p.template_tile_type[groups[g].template];
                    if matches!(ty, TileType::CU | TileType::PMU) {
                        ctx_buckets.entry(p.node_context[u]).or_default().push(u);
                    }
                }
                for (_ctx, reps) in ctx_buckets {
                    let mut open_bins: Vec<usize> = Vec::new();
                    for u in reps {
                        let a = node_to_local[&u];
                        if g_reserved[a] {
                            continue;
                        }
                        let mut merged = false;
                        let start = open_bins.len().saturating_sub(8);
                        for idx in (start..open_bins.len()).rev() {
                            let b = node_to_local[&open_bins[idx]];
                            if a == b || g_reserved[b] {
                                continue;
                            }
                            if try_merge_local(
                                p,
                                a,
                                b,
                                &mut groups,
                                &mut g_reserved,
                                &mut local_used,
                                &local_limit,
                                &mut node_to_local,
                                &mut group_uid,
                                &mut next_uid,
                                &mut failed_layouts,
                                scratch,
                                key_buf,
                                token_buf,
                                merged_buf,
                                options_buf,
                            ) {
                                merged = true;
                                break;
                            }
                        }
                        if !merged {
                            open_bins.push(u);
                        }
                    }
                }

                groups
            },
        )
        .collect();

    let mut all_groups: Vec<Group> = Vec::with_capacity(initial_groups);
    for mut gvec in results {
        all_groups.append(&mut gvec);
    }
    let new_state = SearchState::new(p, all_groups, reserved);
    if new_state.score.overflow <= state.score.overflow {
        *state = new_state;
        if state.groups.len() < initial_groups {
            eprintln!(
                "[greedy-prepack] {} -> {} groups (overflow={})",
                initial_groups, state.groups.len(), state.score.overflow
            );
        }
        true
    } else {
        false
    }
}

pub fn pack(
    nodes: &NodeVec,
    fabric: &CgraFabric,
    phases: &[Vec<usize>],
    config: &PackingConfig,
) -> Result<PackingResult, String> {
    // Prefer separate sites for full-rate paths when both the interleaved
    // fold and its serial merge have local carries. Retry without these
    // reservations on a fabric with too few spare sites.
    use super::super::rewrites::reduce_lower::ChunkingModelConfig;
    use crate::compiler::graph::nodes::{Bufferize, Select};
    if fabric.chiplets.is_none() {
        let credit_depth = ChunkingModelConfig::default().net_credit_depth;
        let mut serial_inputs = HashSet::new();
        let mut interleaved = false;
        for node in nodes {
            let Some(s) = node.as_any().downcast_ref::<Select>() else { continue };
            if !s.emit_final || s.static_scan.is_none() { continue; }
            interleaved |= s.num_contexts > credit_depth;
            if s.num_contexts == 1 { serial_inputs.insert(s.feedback_input); }
        }
        let has_carry = || nodes.iter().any(|node| {
            node.as_any().downcast_ref::<Bufferize>().is_some_and(|b|
                b.passthrough && b.data_outputs.iter().any(|ch| serial_inputs.contains(ch)))
        });
        if interleaved && !serial_inputs.is_empty() && has_carry() {
            if let Ok(result) = pack_inner(nodes, fabric, phases, config, true) {
                if result.score.overflow == 0 { return Ok(result); }
            }
        }
    }
    pack_inner(nodes, fabric, phases, config, false)
}

fn pack_inner(
    nodes: &NodeVec,
    fabric: &CgraFabric,
    phases: &[Vec<usize>],
    config: &PackingConfig,
    isolate: bool,
) -> Result<PackingResult, String> {
    let mut p = Problem::new(nodes, fabric, phases);
    if let Ok(json)=std::env::var("HWSIM_PACK_CONTEXT_RESERVATIONS") {
        if fabric.chiplets.is_some() {return Err("Context carry budgets currently require monolithic fabric".into());}
        p.reserve_context_capacity(&json)?;
        eprintln!("Packing context carry reservations: {json}");
    }
    if let Ok(json)=std::env::var("HWSIM_PACK_OWNER_RESERVATIONS") {
        p.reserve_owned_capacity(&json)?;
        eprintln!("Packing per-chiplet domain headroom: {json}");
    }
    if let Ok(json)=std::env::var("HWSIM_PACK_PHASE_OWNER_RESERVATIONS") {
        p.reserve_phase_owned_capacity(&json)?;
        eprintln!("Packing phase-specific per-chiplet headroom: {json}");
    }
    let mut rng = rand::rngs::StdRng::seed_from_u64(config.seed);
    let mut groups = p.gemm_cores();
    // Independent broadcasts can share the communication PSG without a graph
    // edge between them. Seed those sets explicitly: neighbor-only annealing
    // cannot discover disconnected operators that belong to the same PSG.
    let mut comm_used:HashSet<_>=groups.iter().flat_map(|g|g.nodes.iter().copied()).collect();
    if super::super::rewrites::scan_pmu::enabled() {
        for ids in super::super::rewrites::scan_pmu::recurrences(nodes) {
            if ids.iter().any(|n|comm_used.contains(n)) {continue;}
            let Some(mut group)=p.layouts(ids.clone()).into_iter().find(|g|p.templates[g.template].name=="PMU_SCAN") else {
                eprintln!("Scan PMU: recurrence does not fit: {ids:?}"); continue;
            };
            // Absorb adjacent metadata only after the whole recurrence fits.
            // The normal convexity, ownership, phase and lane oracle remains authoritative.
            loop {
                let mut next = None;
                for n in 0..nodes.len() {
                    if group.nodes.contains(&n) || comm_used.contains(&n) {
                        continue;
                    }
                    if !(p.ctx.node_types[n] == NodeType::ElementWise
                        || nodes[n].as_any().is::<crate::compiler::graph::nodes::TakeLast>()
                        || nodes[n].as_any().is::<crate::compiler::graph::nodes::RepeatStatic>()
                        || nodes[n].as_any().is::<crate::compiler::graph::nodes::Flatten>()
                        || nodes[n].as_any().is::<crate::compiler::graph::nodes::Broadcast>())
                    {
                        continue;
                    }
                    let adjacent = group.nodes.iter().any(|i| p.neighbors[n].binary_search(i).is_ok());
                    if !adjacent {
                        continue;
                    }
                    let mut ids = group.nodes.clone();
                    ids.push(n);
                    if let Some(g) = p.layouts(ids).into_iter().find(|g| p.templates[g.template].name == "PMU_SCAN") {
                        next = Some(g);
                        break;
                    }
                }
                match next {Some(g)=>group=g,None=>break}
            }
            comm_used.extend(group.nodes.iter().copied()); groups.push(group);
        }
        eprintln!("Scan PMU: {} complete recurrences reserved",groups.iter().filter(|g|p.templates[g.template].name=="PMU_SCAN").count());
    }
    // Keep a full-rate fork with its producing map chain. Include the
    // bypass FIFO only when the port layout admits a local return path.
    let demand = crate::compiler::passes::placer::scan_traffic::static_reduce_loads(nodes);
    let mut branch_fifos = HashSet::new();
    if let Some(&peak) = demand.values().max() {
        use crate::compiler::graph::nodes::{AddressReader, Broadcast, Bufferize, Map, Promote};
        let before = groups.len();
        for (i, node) in nodes.iter().enumerate() {
            let Some(buf) = node.as_any().downcast_ref::<Bufferize>() else { continue };
            if !buf.passthrough || comm_used.contains(&i) || buf.data_inputs.len() != 1
                || demand.get(&buf.data_inputs[0]) != Some(&peak) { continue; }
            let Some(&fork) = p.ctx.channel_producers.get(&buf.data_inputs[0]) else { continue };
            if !nodes[fork].as_any().is::<Broadcast>() || comm_used.contains(&fork) { continue; }
            let mut ids = vec![i, fork];
            let mut cursor = fork;
            let mut candidate = None;
            while let [ch] = nodes[cursor].get_inputs().as_slice() {
                let Some(&producer) = p.ctx.channel_producers.get(ch) else { break };
                if !nodes[producer].as_any().is::<Map>() || comm_used.contains(&producer)
                    || ids.contains(&producer) { break; }
                ids.push(producer);
                let mut layout = p.layouts(ids.clone()).into_iter()
                    .find(|g| p.templates[g.template].name == "PMU_SCAN");
                if layout.is_none() && isolate && candidate.is_none() && ids[0] == i {
                    // Forward-only PMUs cannot route a map result back to
                    // their own memory. Reserve the FIFO on a separate PMU
                    // so it does not displace a matrix operation on an MMU.
                    ids.remove(0);
                    layout = p.layouts(ids.clone()).into_iter()
                        .find(|g| p.templates[g.template].name == "PMU_SCAN");
                }
                let Some(group) = layout else { break };
                candidate = Some(group);
                cursor = producer;
            }
            if let Some(group) = candidate {
                if !group.nodes.contains(&i) { branch_fifos.insert(i); }
                comm_used.extend(group.nodes.iter().copied());
                groups.push(group);
            }
        }
        // Do not turn another stream's IO tile into a detour for a
        // full-rate metadata adapter. Keep it at the originating reader.
        if groups.len() > before {
            for (i, node) in nodes.iter().enumerate() {
                let Some(reader) = node.as_any().downcast_ref::<AddressReader>() else { continue };
                if comm_used.contains(&i) || demand.get(&reader.output) != Some(&peak) { continue; }
                let Some(&j) = p.ctx.channel_consumers.get(&reader.output) else { continue };
                if comm_used.contains(&j) || !(nodes[j].as_any().is::<Promote>()
                    || nodes[j].as_any().is::<Broadcast>()) { continue; }
                if let Some(group) = p.layouts(vec![i, j]).into_iter()
                    .find(|g| node_type_to_tile_type(&p.templates[g.template].types) == TileType::IO) {
                    comm_used.extend(group.nodes.iter().copied());
                    groups.push(group);
                }
            }
        }
    }
    if let Some(&peak) = demand.values().max().filter(|_| isolate) {
        use crate::compiler::graph::nodes::{Broadcast, Bufferize};
        // Give fanout its own CU first. Use idle MMU memory for the
        // short arms to keep PMUs available for local feedback rings.
        for stage in 0..3 {
            for (i, node) in nodes.iter().enumerate() {
                if comm_used.contains(&i)
                    || !node.get_inputs().iter().any(|ch| demand.get(ch) == Some(&peak)) {
                    continue;
                }
                let ty = match stage {
                    0 if node.as_any().is::<Broadcast>() => TileType::CU,
                    1 if branch_fifos.contains(&i) => TileType::PMU,
                    1 if node.as_any().is::<Bufferize>() => TileType::MMU,
                    2 if p.ctx.node_types[i] == NodeType::Matmul => TileType::MMU,
                    2 if node.as_any().is::<Bufferize>() => TileType::PMU,
                    2 if node.as_any().is::<Broadcast>() => TileType::IO,
                    2 => TileType::CU,
                    _ => continue,
                };
                if let Some(group) = p.layouts(vec![i]).into_iter()
                    .find(|g| node_type_to_tile_type(&p.templates[g.template].types) == ty) {
                    comm_used.insert(i);
                    groups.push(group);
                }
            }
        }
    }
    for anchor in 0..nodes.len() {
        if p.ctx.node_types[anchor]!=NodeType::Collective || comm_used.contains(&anchor) {continue;}
        let mut group=p.layouts(vec![anchor]).into_iter().find(|g|p.templates[g.template].name=="COMM")
            .ok_or_else(||format!("collective {anchor} has no COMM layout"))?;
        for n in 0..nodes.len() {
            if n==anchor || comm_used.contains(&n) || !nodes[n].as_any().is::<crate::compiler::graph::nodes::Broadcast>() {continue;}
            if nodes[n].get_meta().chiplet_placement!=nodes[anchor].get_meta().chiplet_placement
                || nodes[n].get_meta().context!=nodes[anchor].get_meta().context {continue;}
            let mut ids=group.nodes.clone(); ids.push(n);
            if let Some(candidate)=p.layouts(ids).into_iter().find(|g|p.templates[g.template].name=="COMM") {group=candidate;}
        }
        comm_used.extend(group.nodes.iter().copied()); groups.push(group);
    }
    let atomic = groups.clone();
    let reserved: HashSet<_> = groups.iter().flat_map(|g|g.nodes.iter().copied()).collect();
    if let Ok(value)=std::env::var("HWSIM_REPLAY_MMU_CONTEXT") {
        let context=value.parse::<usize>().map_err(|_|"HWSIM_REPLAY_MMU_CONTEXT must be a context index")?;
        let count=std::env::var("HWSIM_REPLAY_MMU_COUNT").map_err(|_|"HWSIM_REPLAY_MMU_COUNT is required")?
            .parse::<usize>().map_err(|_|"HWSIM_REPLAY_MMU_COUNT must be positive")?;
        let cores=p.replay_cores(context,count,&reserved)?;
        p.pin_replay_cores(&cores);
        groups.extend(cores);
    }
    let replay=std::env::var("HWSIM_PACK_REPLAY_SNAPSHOT").ok();
    let assigned: HashSet<_> = groups.iter().flat_map(|g|g.nodes.iter().copied()).collect();
    let mut seed_usage=SeedUsage::new(&p,&groups);
    let mut seed_cands: Vec<Group> = Vec::with_capacity(p.templates.len());
    for n in 0..if replay.is_some() { 0 } else { nodes.len() } {
        if assigned.contains(&n) { continue; }
        p.compute_layouts_into(&[n], &mut seed_cands);
        let Some(best_idx) = (0..seed_cands.len()).min_by_key(|&i| seed_usage.key(&p, &seed_cands[i])) else {
            return Err(format!(
                "operator {n} cannot fit any hardware template's slots and ports"
            ));
        };
        let g = seed_cands.swap_remove(best_idx);
        seed_usage.append(&p, &g);
        groups.push(g);
    }
    if let Some(path)=&replay {
        let value:serde_json::Value=serde_json::from_slice(&std::fs::read(path).map_err(|e|e.to_string())?).map_err(|e|e.to_string())?;
        if let Ok(pb)=std::env::var("HWSIM_PACK_SOURCE_PB") {
            use sha2::{Digest,Sha256};
            let hash=format!("{:x}",Sha256::digest(std::fs::read(pb).map_err(|e|e.to_string())?));
            if value["source_pb_sha256"].as_str()!=Some(&hash) {return Err("snapshot source PB hash mismatch".into());}
        }
        groups=load_snapshot(&mut p,&atomic,&value)?;
        eprintln!("Replaying validated packing incumbent {path}");
    }
    // A validated incumbent can seed a further search when a larger or more
    // constrained graph needs more packing work. Default replay remains exact.
    let refine_replay = std::env::var("HWSIM_PACK_REFINE_REPLAY").as_deref() == Ok("1");
    let iterations=if replay.is_some() && !refine_replay {0}else{config.iterations};
    if replay.is_some() && refine_replay {
        eprintln!("Refining validated packing incumbent for {iterations} proposals");
    }
    p.sync_templates();
    let mut state = SearchState::new(&p, groups, &reserved);
    if replay.is_none() && std::env::var("HWSIM_PACK_NO_GREEDY").as_deref() != Ok("1") {
        if !greedy_prepack_parallel(&p, &mut state, &reserved) {
            greedy_prepack(&mut p, &mut state);
        }
    }
    let mut best_score = state.score;
    let mut best = state.groups.clone();
    // One fewer overflow dominates all possible group/edge savings. One fewer
    // group dominates every possible external-edge saving. This scalar energy
    // agrees with the lexicographic incumbent ordering without magic weights.
    let max_slots = p.max_template_len;
    let group_weight = (p.edges.len() + 1) as f64;
    let capacity_weight = (nodes.len() + 1) as f64 * group_weight;
    let energy = |s: Score| {
        s.overflow as f64 * capacity_weight
            + s.groups as f64 * group_weight
            + s.external_connections as f64
            + s.unused_slots as f64 / ((nodes.len() * max_slots + 1) as f64)
    };
    let epoch_len = (config.iterations / 4).max(1);
    let mut left_buf: Vec<usize> = Vec::with_capacity(max_slots + 1);
    let mut right_buf: Vec<usize> = Vec::with_capacity(max_slots + 1);
    for iteration in 0..iterations {
        if state.groups.is_empty() {
            break;
        }
        // Reheat from the best incumbent at fixed proposal counts, allowing
        // splits and exchanges to escape irreversible greedy merge choices.
        if iteration > 0 && iteration % epoch_len == 0 {
            state = SearchState::new(&p, best.clone(), &reserved);
        }
        let a = rng.gen_range(0..state.groups.len());
        // Complete GEMM cores are atomic hardware units. Search still packs
        // every surrounding operator and can optimize incomplete GEMMs.
        if state.group_reserved[a] {
            continue;
        }
        let kind = rng.gen_range(0..100);
        let proposed = if kind < 15 {
            let alternatives = p.layouts_ref(&state.groups[a].nodes);
            let chosen = alternatives[rng.gen_range(0..alternatives.len())].clone();
            ProposedMove::ReplaceOne { a, new_a: chosen }
        } else if kind < 30 && state.groups[a].nodes.len() > 1 {
            let index = rng.gen_range(0..state.groups[a].nodes.len());
            let n = state.groups[a].nodes[index];
            if !p.can_extract_node(n) {
                continue;
            }
            left_buf.clear();
            left_buf.extend_from_slice(&state.groups[a].nodes);
            left_buf.remove(index);
            let left_len = p.layouts_ref(&left_buf).len();
            if left_len == 0 {
                continue;
            }
            let right_len = p.layouts_ref(&[n]).len();
            if right_len == 0 {
                continue;
            }
            let l_idx = rng.gen_range(0..left_len);
            let r_idx = rng.gen_range(0..right_len);
            let new_a = p.layouts_ref(&left_buf)[l_idx].clone();
            let new_b = p.layouts_ref(&[n])[r_idx].clone();
            ProposedMove::Split { a, new_a, new_b }
        } else {
            let n = state.groups[a].nodes[rng.gen_range(0..state.groups[a].nodes.len())];
            let b = if !p.neighbors[n].is_empty() && rng.gen_bool(0.8) {
                let other = p.neighbors[n][rng.gen_range(0..p.neighbors[n].len())];
                state.node_group[other]
            } else {
                rng.gen_range(0..state.groups.len())
            };
            if a == b || state.group_reserved[b] {
                continue;
            }
            left_buf.clear();
            left_buf.extend_from_slice(&state.groups[a].nodes);
            right_buf.clear();
            right_buf.extend_from_slice(&state.groups[b].nodes);
            if kind < 65 {
                right_buf.append(&mut left_buf);
            } else {
                if !p.can_extract_node(n) {
                    continue;
                }
                left_buf.retain(|&id| id != n);
                if kind >= 85 {
                    let i = rng.gen_range(0..right_buf.len());
                    if !p.can_extract_node(right_buf[i]) {
                        continue;
                    }
                    left_buf.push(right_buf.remove(i));
                }
                right_buf.push(n);
            }
            let right_options = p.layouts_ref(&right_buf);
            if right_options.is_empty() {
                continue;
            }
            let new_b = right_options[rng.gen_range(0..right_options.len())].clone();
            if left_buf.is_empty() {
                ProposedMove::MergeRemove { a, b, new_b }
            } else {
                let left_options = p.layouts_ref(&left_buf);
                if left_options.is_empty() {
                    continue;
                }
                let new_a = left_options[rng.gen_range(0..left_options.len())].clone();
                ProposedMove::ReplaceTwo { a, new_a, b, new_b }
            }
        };
        let score = state.eval_move(&p, &proposed);
        let delta = energy(score) - energy(state.score);
        let accept = if delta <= 0.0 {
            true
        } else {
            let fraction = (iteration % epoch_len) as f64 / epoch_len as f64;
            let hot = if best_score.overflow > 0 {
                capacity_weight * 0.5
            } else {
                group_weight * 2.0
            };
            let temperature = hot * (0.005f64).powf(fraction);
            rng.gen::<f64>() < (-delta / temperature).exp()
        };
        if accept {
            state.commit_move(proposed, score);
            if score < best_score {
                best_score = score;
                best = state.groups.clone();
            }
        } else {
            state.abort_move(&p, &proposed);
        }
    }
    if let Ok(path)=std::env::var("HWSIM_PACK_SNAPSHOT_OUT") {
        save_snapshot(&p,&atomic,&best,&path,config)?;
        eprintln!("Saved packing incumbent {path}: {best_score:?}");
    }
    if std::env::var("HWSIM_PACK_REPAIR_INCUMBENT").as_deref()==Ok("1") && best_score.overflow>0 {
        let repair_passes = std::env::var("HWSIM_PACK_REPAIR_PASSES")
            .unwrap_or_else(|_| "64".into()).parse::<usize>()
            .map_err(|_| "HWSIM_PACK_REPAIR_PASSES must be an integer from 0 to 1024")?;
        if repair_passes > 1024 { return Err("HWSIM_PACK_REPAIR_PASSES exceeds 1024".into()); }
        eprintln!("Packing legal repair budget: {repair_passes} passes");
        for _ in 0..best_score.overflow.min(repair_passes) {
            let Some(repaired)=repair_incumbent(&mut p,&best,&reserved) else {break;};
            best=repaired; best_score=p.score(&best);
            if let Ok(path)=std::env::var("HWSIM_PACK_SNAPSHOT_OUT") {
                save_snapshot(&p,&atomic,&best,&format!("{path}.repaired.json"),config)?;
            }
            if best_score.overflow==0 {break;}
        }
    }
    p.repair_scan_contention(&mut best,&reserved)?;
    assert!(p.scan_collisions(&best).is_empty(),"packing may not emit duplicated full-rate scan streams");
    // A predicted collision is a performance hint. Keep a legal packing
    // even if the remaining full-rate streams cannot be separated.
    if replay.is_none() {
        if let Some(&peak) = demand.values().max() {
            p.scan_hot_channels = demand.into_iter().filter_map(|(ch, v)| (v == peak).then_some(ch)).collect();
            if let Err(reason) = p.repair_scan_contention(&mut best, &reserved) {
                eprintln!("Reduce packing: {reason}");
            }
        }
    }
    best_score=p.score(&best);
    if let Ok(path)=std::env::var("HWSIM_PACK_SNAPSHOT_OUT") {
        if std::env::var_os("HWSIM_SCAN_TRAFFIC").is_some(){save_snapshot(&p,&atomic,&best,&format!("{path}.traffic-repaired.json"),config)?;}
    }
    best.sort_by_key(|g| *g.nodes.iter().min().unwrap());
    let groups: PackedGroups = best
        .into_iter()
        .map(|g| {
            let tpl = &p.templates[g.template];
            (tpl.name.clone(), g.nodes, tpl.types.clone())
        })
        .collect();
    // Whole-graph validation also catches missing/duplicated nodes and keeps
    // the contract independent of how proposals evolve in future.
    let mut assigned: Vec<_> = groups.iter().flat_map(|g| g.1.iter().copied()).collect();
    assigned.sort_unstable();
    assert_eq!(assigned, (0..nodes.len()).collect::<Vec<_>>());
    port_assignment::assign_ports(nodes, &groups, MAX_PORTS);
    if best_score.overflow != 0 {
        // The scalar overflow includes both resource demand and cross-context
        // co-location type conflicts. Expose which constraint actually failed.
        let mut demand = BTreeMap::new();
        let mut owner_demand = BTreeMap::new();
        let mut shared_types: BTreeMap<usize, std::collections::BTreeSet<String>> = BTreeMap::new();
        for (_, ids, types) in &groups {
            let ty = node_type_to_tile_type(types);
            let key = (p.phase[ids[0]], format!("{ty:?}"));
            let entry = demand.entry(key).or_insert((0usize, *p.capacity.get(&ty).unwrap_or(&0)));
            entry.0 += 1;
            if let Some(owner)=nodes[ids[0]].get_meta().chiplet_placement {
                let key=(p.phase[ids[0]],owner.domain,owner.shard,format!("{ty:?}"));
                let entry=owner_demand.entry(key).or_insert((0usize,
                    p.owner_limit(p.phase[ids[0]],owner,ty)));
                entry.0+=1;
            }
            for &id in ids {
                if let Some(pg) = nodes[id].get_meta().placement_group.filter(|pg| p.shared_placement_groups.contains(pg)) {
                    shared_types.entry(pg).or_default().insert(format!("{ty:?}"));
                }
            }
        }
        for (&(phase,ty),&reserved) in &p.reservations {
            demand.entry((phase,format!("{ty:?}"))).or_insert((0,*p.capacity.get(&ty).unwrap_or(&0)));
            eprintln!("Packing carry reservation: phase={phase} type={ty:?} reserved={reserved}");
        }
        for ((phase, ty), (used, available)) in demand {
            let reserved=p.reservations.iter().filter(|((ph,t),_)|*ph==phase&&format!("{t:?}")==ty).map(|(_,n)|*n).sum::<usize>();
            eprintln!("Packing demand: phase={phase} type={ty} used={used} reserved={reserved} capacity={available} excess={}", (used+reserved).saturating_sub(available));
        }
        for ((phase,domain,shard,ty),(used,available)) in owner_demand {
            if used>available {
                eprintln!("Packing owner overflow: phase={phase} domain={domain} shard={shard} type={ty} used={used} capacity={available}");
            }
        }
        for (pg, types) in shared_types.into_iter().filter(|(_, types)| types.len() > 1) {
            eprintln!("Packing co-location conflict: placement_group={pg} types={types:?}");
        }
    }
    Ok(PackingResult {
        groups,
        score: best_score,
        proposals: if nodes.is_empty() {
            0
        } else {
            config.iterations
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::{Flatten, StepDeparallelize};

    #[test]
    fn scan_pmu_anchors_all_three_shapes_and_emits_native_configs() {
        use crate::compiler::passes::rewrites::scan_pmu::scan_fixture;
        let previous=std::env::var_os("HWSIM_PMU_SCAN");
        std::env::set_var("HWSIM_PMU_SCAN","1");
        for kind in 0..3 {
            let nodes=scan_fixture(kind);
            let fabric=CgraFabric::new(vec![vec![TileType::PMU]]);
            let result=pack(&nodes,&fabric,&[],&PackingConfig{seed:42,iterations:1000}).unwrap();
            assert_eq!(result.score.overflow,0);
            assert_eq!(result.groups.len(),1,"shape {kind}: {:?}",result.groups);
            let (name,ids,types)=&result.groups[0];
            assert_eq!(name,"PMU_SCAN");assert_eq!(ids.len(),nodes.len());
            let layout=port_assignment::scan_layout(&nodes,ids,&[]).unwrap();
            assert_eq!(layout.input_lanes.len(),if kind==0 {2} else {3});
            assert_eq!(layout.output_lanes.len(),if kind==0 {4} else {2});
            assert!(port_assignment::group_fits_ports(&nodes,ids,types,4));
            // Select feedback remains local; the state return uses the external link.
            for n in &nodes {if n.as_any().is::<crate::compiler::graph::nodes::Select>() {
                for ch in n.get_inputs() {assert!(!layout.input_lanes.contains_key(&ch));}
            }}
            let dir=std::env::var("HWSIM_SCAN_TEST_OUT").map(|root|format!("{root}/config-{kind}"))
                .unwrap_or_else(|_|format!("/tmp/scan-pmu-codegen-{}-{kind}",std::process::id()));
            std::fs::create_dir_all(&dir).unwrap();
            let input0=nodes[if kind==2 {5} else if kind==0 {3} else {2}].get_inputs()[if kind==2 {0}else{1}];
            let input1=if kind==0 {None}else{Some(nodes[3].get_inputs()[1])};
            let feedback=nodes[0].get_inputs()[0];
            let final_ch=nodes.last().unwrap().get_outputs()[0];
            let meta=serde_json::json!({"slots":layout.slots,"input0":layout.input_lanes[&input0],
                "input1":input1.map(|c|layout.input_lanes[&c]),"feedback_in":layout.input_lanes[&feedback],
                "feedback_out":layout.output_lanes[&feedback],"final_out":layout.output_lanes[&final_ch],
                "outputs":layout.output_lanes.values().collect::<Vec<_>>()});
            std::fs::write(format!("{dir}/layout.json"),serde_json::to_string_pretty(&meta).unwrap()).unwrap();
            let mut codegen=crate::compiler::passes::config_gen::bsv::ConvertPackedToDynamicBluespecPass::new(16,dir.clone());
            codegen.convert_to_bluespec(&nodes,&result.groups,&HashMap::from([(0,(0,0))]));
            let emitted=std::fs::read_to_string(format!("{dir}/PackedConfigs.bsv")).unwrap();
            assert!(emitted.contains("scan: tagged Valid ScanPMUConfig"));
            assert!(emitted.contains("autonomous: True"));
            assert!(!emitted.contains("tagged Tag_Counter"));
            assert!(emitted.contains("Tag_PMU_3META_COMPUTE"));
            // Ownership and phase rules still reject an indivisible crossing.
            let mut mixed=scan_fixture(kind);mixed[1].get_meta_mut().context=Some(1);
            let mut p=Problem::new(&mixed,&fabric,&[]);
            assert!(p.layouts((0..mixed.len()).collect()).is_empty());
        }
        if let Some(value)=previous {std::env::set_var("HWSIM_PMU_SCAN",value)} else {std::env::remove_var("HWSIM_PMU_SCAN")}
    }

    #[test]
    fn scan_pmu_two_cell_resource_fixture_keeps_three_scans_and_two_mmu_cores() {
        use crate::compiler::{graph::{nodes::{Bufferize,Map,Accum},tile::SymTileDim::Static,
            function::{BaseOp,Operation,TypelessFunction,ValueType}},scalar::Scalar};
        let previous=std::env::var_os("HWSIM_PMU_SCAN");std::env::set_var("HWSIM_PMU_SCAN","1");
        let mut nodes:NodeVec=(0..3).flat_map(super::super::super::super::rewrites::scan_pmu::expanded_scan_fixture).collect();
        for _ in 0..2 {
            let ch:Vec<_>=(0..8).map(|_|ChannelID::new()).collect();let tile=[Static(16),Static(16)];
            let v=|i|BaseOp::Variable(i,ValueType::Float);
            let f=|op|TypelessFunction{operations:vec![(op,vec![0])],n_inputs:2,n_outputs:1};
            let mut core:NodeVec=vec![
                Box::new(Bufferize::new_with_tile_size(ch[0],ch[2],0,tile.clone())),
                Box::new(Bufferize::new_with_tile_size(ch[1],ch[3],0,tile.clone())),
                Box::new(Map::new_with_tile_size(vec![ch[2],ch[3]],ch[4],f(Operation::MatmulT(v(0),v(1))),tile.clone())),
                Box::new(Accum::new_with_tile_size(vec![ch[4]],ch[5],f(Operation::Add(v(0),v(1))),1,Scalar::FP32(0.0),tile.clone())),
                Box::new(Bufferize::new_with_tile_size(ch[5],ch[6],0,tile)),
            ];
            for n in &mut core{n.get_meta_mut().context=Some(0);}nodes.extend(core);
        }
        // The fourth PMU and both regular CUs are part of the same budget.
        let mut score=Bufferize::new_with_tile_size(ChannelID::new(),ChannelID::new(),0,[Static(16),Static(16)]);
        score.meta.context=Some(0);nodes.push(Box::new(score));
        for alpha in [false,true] {
            let a=ChannelID::new();let b=ChannelID::new();let mid=ChannelID::new();let out=ChannelID::new();
            let v=|i|BaseOp::Variable(i,ValueType::Float);
            let f=|op,n|TypelessFunction{operations:vec![(op,vec![0])],n_inputs:n,n_outputs:1};
            let mut first=Map::new_with_tile_size(vec![a,b],mid,f(if alpha{Operation::Sub(v(0),v(1))}else{Operation::Mul(v(0),v(1))},2),[Static(16),Static(16)]);
            let mut last=Map::new_with_tile_size(if alpha{vec![mid]}else{vec![mid,ChannelID::new()]},out,f(if alpha{Operation::Exp(v(0))}else{Operation::Add(v(0),v(1))},if alpha{1}else{2}),[Static(16),Static(16)]);
            first.meta.context=Some(0);last.meta.context=Some(0);nodes.extend([Box::new(first) as Box<dyn Node>,Box::new(last)]);
        }
        let fabric=CgraFabric::new(vec![vec![TileType::MMU,TileType::PMU,TileType::MMU,TileType::PMU],vec![TileType::PMU,TileType::CU,TileType::PMU,TileType::CU]]);
        let result=pack(&nodes,&fabric,&[],&PackingConfig{seed:42,iterations:2000}).unwrap();
        assert_eq!(result.score.overflow,0,"{:?}",result.groups);
        // All PMU tiles now share the Scan-PMU template, including the spare
        // ordinary group. Count the three actual recurrences, not tile names.
        assert_eq!(result.groups.iter().filter(|g| g.0 == "PMU_SCAN" && g.1.iter()
            .any(|&n| nodes[n].as_any().is::<crate::compiler::graph::nodes::Select>())).count(), 3);
        assert_eq!(result.groups.iter().filter(|g|g.0=="MATMUL_2BUF_1BUF" && g.1.len()==5).count(),2);
        // Resource/packing fixture only: these streams are not a connected full attention program.
        let out=std::env::var("HWSIM_SCAN_TEST_OUT").unwrap_or("/tmp/scan-lanes-tests".into());
        std::fs::create_dir_all(&out).unwrap();
        std::fs::write(format!("{out}/two-cell-packing.json"),serde_json::to_string_pretty(&result.groups.iter().map(|(name,ids,types)|serde_json::json!({"name":name,"nodes":ids,"types":format!("{types:?}")})).collect::<Vec<_>>()).unwrap()).unwrap();
        if let Some(v)=previous{std::env::set_var("HWSIM_PMU_SCAN",v)}else{std::env::remove_var("HWSIM_PMU_SCAN")}
    }

    fn chain(contexts: &[usize]) -> NodeVec {
        let channels: Vec<_> = (0..=contexts.len()).map(|_| ChannelID::new()).collect();
        contexts
            .iter()
            .enumerate()
            .map(|(i, &c)| {
                let mut n = Flatten::new(channels[i], channels[i + 1], vec![0]);
                n.meta.context = Some(c);
                Box::new(n) as Box<dyn Node>
            })
            .collect()
    }

    #[test]
    fn dedicated_collective_template_requires_its_collective_node() {
        use crate::compiler::graph::nodes::Broadcast;
        use crate::compiler::graph::nodetype::NodeType;
        let mut nodes = chain(&[0]);
        let input = nodes[0].get_outputs()[0];
        let mut branch = Broadcast::new(input, vec![ChannelID::new(), ChannelID::new()]);
        branch.meta.context = Some(0);
        branch.meta.collective = true;
        nodes.push(Box::new(branch));
        let fabric = CgraFabric::new(vec![vec![TileType::PMU, TileType::Collective]]);
        let mut p = Problem::new(&nodes, &fabric, &[]);
        // Synthetic spare metadata stage exercises the same reservation rule
        // as the real PSG's spare arithmetic stages without a compute fixture.
        p.templates.push(GroupTemplate {
            name: "TEST_PSG".into(), types: vec![NodeType::Meta, NodeType::Collective],
            connections: vec![(-1,0,4),(0,1,4),(1,2,4)],
        });
        assert!(p.layouts(vec![0]).iter().all(|g| p.templates[g.template].name != "TEST_PSG"));
        assert!(p.layouts(vec![1]).iter().any(|g| p.templates[g.template].name == "TEST_PSG"));
        assert!(p.layouts(vec![0,1]).iter().any(|g| p.templates[g.template].name == "TEST_PSG"));
    }

    #[test]
    fn singleton_seed_ranking_matches_full_score_with_owners_and_colocation() {
        let mut nodes=chain(&(0..96).map(|i|i%3).collect::<Vec<_>>());
        for (i,node) in nodes.iter_mut().enumerate() {
            node.get_meta_mut().placement_group=Some(i/4);
            node.get_meta_mut().chiplet_placement=Some(ChipletPlacement { domain:0, shard:(i%2) as u32, ..Default::default() });
        }
        let fabric=crate::compiler::fabric::default_fabric();
        let mut p=Problem::new(&nodes,&fabric,&[]);
        // Exercise both capacity overflow and carried reservations.
        for capacity in p.capacity.values_mut() { *capacity=2; }
        p.reservations.insert((0,TileType::CU),1);
        let mut groups=Vec::new();
        let mut usage=SeedUsage::new(&p,&groups);
        let mut compared=0;
        for n in 0..nodes.len() {
            let candidates=p.layouts(vec![n]);
            let key_full=|g:&Group| {
                let mut trial=groups.clone();trial.push(g.clone());
                (p.score(&trial),p.templates[g.template].types.len(),g.template)
            };
            for a in &candidates { for b in &candidates {
                assert_eq!(usage.key(&p,a).cmp(&usage.key(&p,b)),key_full(a).cmp(&key_full(b)));
                compared+=1;
            }}
            let chosen=candidates.into_iter().min_by_key(|g|usage.key(&p,g)).unwrap();
            usage.append(&p,&chosen);groups.push(chosen);
        }
        assert!(compared>96);
    }

    #[test]
    fn bounded_repair_evacuates_group_without_changing_nodes_or_atomic_core() {
        let nodes=chain(&[0,0]);
        let fabric=CgraFabric::new(vec![vec![TileType::IO]]);
        let mut p=Problem::new(&nodes,&fabric,&[]);
        let groups=vec![p.layouts(vec![0]).remove(0),p.layouts(vec![1]).remove(0)];
        assert_eq!(p.score(&groups).overflow,1);
        assert!(repair_incumbent(&mut p,&groups,&HashSet::from([0,1])).is_none());
        let repaired=repair_incumbent(&mut p,&groups,&HashSet::new()).unwrap();
        assert_eq!(p.score(&repaired).overflow,0);
        let mut ids:Vec<_>=repaired.iter().flat_map(|g|g.nodes.iter().copied()).collect(); ids.sort();
        assert_eq!(ids,vec![0,1]);
        for g in repaired {assert!(p.layouts(g.nodes.clone()).contains(&g));}
    }

    #[test]
    fn bounded_repair_handles_local_owner_overflow_with_spare_global_capacity() {
        let mut nodes=chain(&[0,0]);
        let owner=ChipletPlacement {domain:0,shard:0,grid_rows:1,grid_cols:2};
        for node in &mut nodes {node.get_meta_mut().chiplet_placement=Some(owner);}
        let fabric=crate::compiler::fabric::chiplet_fabric(2,1,1,1.0);
        let mut p=Problem::new(&nodes,&fabric,&[]);
        p.owner_capacity.insert((owner,TileType::IO),1);
        let groups:Vec<_>=(0..2).map(|n|p.layouts(vec![n]).into_iter()
            .find(|g|node_type_to_tile_type(&p.templates[g.template].types)==TileType::IO).unwrap()).collect();
        assert!(p.capacity[&TileType::IO]>=2);
        assert_eq!(p.score(&groups).overflow,1);
        assert!(repair_incumbent(&mut p,&groups,&HashSet::from([0,1])).is_none());
        let repaired=repair_incumbent(&mut p,&groups,&HashSet::new()).unwrap();
        assert_eq!(p.score(&repaired).overflow,0);
        for group in repaired {assert!(p.layouts(group.nodes.clone()).contains(&group));}
    }

    #[test]
    fn owned_headroom_repackages_without_changing_hardware_or_ownership() {
        let mut nodes=chain(&[2,2]);
        let owner=ChipletPlacement {domain:1,shard:0,grid_rows:1,grid_cols:2};
        for node in &mut nodes {node.get_meta_mut().chiplet_placement=Some(owner);}
        let fabric=crate::compiler::fabric::chiplet_fabric(2,1,4,1.0);
        let mut p=Problem::new(&nodes,&fabric,&[]);
        let hardware_capacity=p.capacity.clone();
        let local=p.owner_capacity[&(owner,TileType::PMU)];
        let groups:Vec<_>=(0..2).map(|n|p.layouts(vec![n]).into_iter()
            .find(|g|node_type_to_tile_type(&p.templates[g.template].types)==TileType::PMU).unwrap()).collect();
        assert_eq!(p.score(&groups).overflow,0);
        let budget=serde_json::json!({"1":{"PMU":local-1}}).to_string();
        p.reserve_owned_capacity(&budget).unwrap();
        assert_eq!(p.capacity,hardware_capacity);
        assert_eq!(p.score(&groups).overflow,1);
        let repaired=repair_incumbent(&mut p,&groups,&HashSet::new()).unwrap();
        assert_eq!(p.score(&repaired).overflow,0);
        assert!(p.ctx.graph.iter().all(|n|n.get_meta().chiplet_placement==Some(owner)));
        let before=p.owner_capacity.clone();
        for bad in [r#"{"9":{"PMU":1}}"#,r#"{"1":{"PMU":999}}"#,r#"{"1":{"NOPE":1}}"#] {
            assert!(p.reserve_owned_capacity(bad).is_err());
            assert_eq!(p.owner_capacity,before);
        }
    }

    #[test]
    fn phase_owned_headroom_preserves_other_phases_and_rejects_invalid_budgets() {
        let mut nodes=chain(&[0,0,2,2]);
        let owner=ChipletPlacement {domain:1,shard:0,grid_rows:1,grid_cols:2};
        for node in &mut nodes {node.get_meta_mut().chiplet_placement=Some(owner);}
        let fabric=crate::compiler::fabric::chiplet_fabric(2,1,4,1.0);
        let mut p=Problem::new(&nodes,&fabric,&[]);
        let local=p.owner_limit(p.phase[0],owner,TileType::IO);
        p.reserve_owned_capacity(&serde_json::json!({"1":{"IO":local-2}}).to_string()).unwrap();
        let hardware=p.capacity.clone();
        let groups:Vec<_>=(0..4).map(|n|p.layouts(vec![n]).into_iter()
            .find(|g|node_type_to_tile_type(&p.templates[g.template].types)==TileType::IO).unwrap()).collect();
        assert_eq!(p.score(&groups).overflow,0);
        p.reserve_phase_owned_capacity(r#"{"2":{"1":{"IO":1}}}"#).unwrap();
        assert_eq!(p.owner_limit(p.phase[0],owner,TileType::IO),2);
        assert_eq!(p.owner_limit(p.phase[2],owner,TileType::IO),1);
        assert_eq!(p.score(&groups).overflow,1);
        assert_eq!(p.capacity,hardware);
        let before=p.phase_owner_reservations.clone();
        for bad in [r#"{"9":{"1":{"IO":1}}}"#,r#"{"2":{"9":{"IO":1}}}"#,
                    r#"{"2":{"1":{"IO":3}}}"#,r#"{"2":{"1":{"BAD":1}}}"#] {
            assert!(p.reserve_phase_owned_capacity(bad).is_err());
            assert_eq!(p.phase_owner_reservations,before);
        }
        let mut combined=Problem::new(&nodes,&fabric,&[vec![0,2]]);
        assert!(combined.reserve_phase_owned_capacity(r#"{"0":{"1":{"IO":1}},"2":{"1":{"IO":1}}}"#).is_err());
    }

    #[test]
    fn snapshot_roundtrip_rejects_duplicate_missing_and_illegal_groups() {
        let nodes=chain(&[0,0]);
        let fabric=CgraFabric::new(vec![vec![TileType::IO,TileType::CU]]);
        let mut p=Problem::new(&nodes,&fabric,&[]);
        let groups=vec![p.layouts(vec![0]).remove(0),p.layouts(vec![1]).remove(0)];
        let value=serde_json::json!({"version":1,"identity":snapshot_identity(&p,&[]),"groups":groups.iter().map(|g|serde_json::json!({"nodes":g.nodes,"template":p.templates[g.template].name})).collect::<Vec<_>>()});
        assert_eq!(load_snapshot(&mut p,&[],&value).unwrap(),groups);
        let mut bad=value.clone(); bad["groups"][1]=bad["groups"][0].clone();
        assert!(load_snapshot(&mut p,&[],&bad).is_err());
        let mut bad=value.clone(); bad["groups"][0]["nodes"]=serde_json::json!([999]);
        assert!(load_snapshot(&mut p,&[],&bad).is_err());
        let mut bad=value.clone(); bad["groups"][0]["template"]=serde_json::json!("invalid");
        assert!(load_snapshot(&mut p,&[],&bad).is_err());
        assert!(load_snapshot(&mut p,&[groups[0].clone()],&value).is_err());
    }

    #[test]
    fn carried_reservations_prefer_fitting_layout_and_validate_budgets() {
        let nodes=chain(&[2,2]);
        let fabric=CgraFabric::new(vec![vec![TileType::PMU,TileType::PMU,TileType::CU]]);
        let mut p=Problem::new(&nodes,&fabric,&[vec![2]]);
        let mut layout=|i,name|p.layouts(vec![i]).into_iter().find(|g|p.templates[g.template].name==name).unwrap();
        let a=layout(0,"PMU_SCAN");
        let b=layout(1,"PMU_SCAN");
        let c=layout(1,"COMPUTE_DIRECT");
        let native=vec![a.clone(),b]; let fitting=vec![a,c];
        assert_eq!(p.score(&native).overflow,0);
        p.reserve_context_capacity(r#"{"2":{"PMU":1}}"#).unwrap();
        assert_eq!(p.score(&native).overflow,1);
        assert_eq!(p.score(&fitting).overflow,0);
        assert!(p.score(&fitting)<p.score(&native));
        let before=p.reservations.clone();
        for invalid in [r#"{"999":{"PMU":1}}"#,r#"{"2":{"Bogus":1}}"#,
            r#"{"2":{"PMU":-1}}"#,r#"{"2":{"PMU":3}}"#] {
            assert!(p.reserve_context_capacity(invalid).is_err());
            assert_eq!(p.reservations,before);
        }
        let merged=chain(&[2,3]);
        let mut p=Problem::new(&merged,&fabric,&[vec![2,3]]);
        assert!(p.reserve_context_capacity(r#"{"2":{"PMU":1},"3":{"CU":1}}"#).is_err());
        assert!(p.reservations.is_empty());
    }

    #[test]
    fn replay_mmu_core_is_convex_preserves_identity_and_rejects_external_ref() {
        use crate::compiler::graph::{nodes, tile::SymTileDim};
        let a=ChannelID::new(); let b=ChannelID::new(); let c=ChannelID::new();
        let d=ChannelID::new(); let token=ChannelID::new();
        let mut buffer=nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![a],vec![token],vec![token],vec![b],2,vec![],false,None,
            nodes::next_id(),[SymTileDim::Static(16),SymTileDim::Static(16)]);
        buffer.self_loop_repeat=16; buffer.size_hint=Some(48); buffer.meta.context=Some(5);
        let mut graph: NodeVec=vec![Box::new(buffer),Box::new(nodes::Flatten::new(b,c,vec![2])),
            Box::new(nodes::TiledRetileStreamify::new(c,d,false,16,None))];
        let extra_token=ChannelID::new();
        let mut extra=nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![ChannelID::new()],vec![extra_token],vec![extra_token],vec![ChannelID::new()],2,vec![],false,None,
            nodes::next_id(),[SymTileDim::Static(16),SymTileDim::Static(16)]);
        extra.meta.context=Some(5);
        graph.push(Box::new(extra));
        let fabric=CgraFabric::new(vec![vec![TileType::MMU,TileType::PMU,TileType::CU]]);
        let before=format!("{:?}",graph);
        let mut p=Problem::new(&graph,&fabric,&[]);
        assert!(!p.convex(&[0,2]),"external Flatten detour must remain disallowed");
        let cores=p.replay_cores(5,1,&HashSet::new()).unwrap();
        assert_eq!(cores.len(),1);
        assert_eq!(cores[0].nodes,vec![0]);
        assert_eq!(p.templates[cores[0].template].name,"MATMUL_2BUF_1BUF");
        p.pin_replay_cores(&cores);
        assert!(p.layouts(vec![0]).iter().all(|g|p.templates[g.template].name=="MATMUL_2BUF_1BUF"));
        let joined=p.layouts(vec![0,3]);
        assert!(!joined.is_empty(),"independent legal PMU must use spare slots");
        assert!(joined.iter().all(|g|p.templates[g.template].name=="MATMUL_2BUF_1BUF"));
        assert!(!p.can_extract_node(0)); assert!(p.can_extract_node(3));
        assert!(p.layouts(vec![0,2]).is_empty(),"external Flatten detour remains forbidden");
        let second=p.layouts(vec![3]).into_iter().find(|g|p.templates[g.template].name=="MATMUL_2BUF_1BUF").unwrap();
        p.pin_replay_cores(&[second]);
        assert!(p.layouts(vec![0,3]).is_empty(),"parallel replay anchors must retain separate MMUs");
        assert!(p.convex(&cores[0].nodes));
        assert!(port_assignment::group_fits_ports(&graph,&cores[0].nodes,&p.templates[cores[0].template].types,4));
        assert_eq!(format!("{:?}",graph),before);
        assert!(p.replay_cores(5,1,&HashSet::from([0])).is_err());
        drop(p);
        graph[0].as_any_mut().downcast_mut::<nodes::Bufferize>().unwrap().token_requests=vec![ChannelID::new()];
        graph.push(Box::new(nodes::Printer::new(token)));
        let mut p=Problem::new(&graph,&fabric,&[]);
        assert!(p.replay_cores(5,1,&HashSet::new()).is_err());
    }

    #[test]
    fn scan_feedback_does_not_forbid_packing_adjacent_body_operators() {
        use crate::compiler::graph::nodes::Select;
        let ch: Vec<_> = (0..5).map(|_| ChannelID::new()).collect();
        let nodes: NodeVec = vec![
            Box::new(Select::new(None, ch[0], ch[3], ch[1], ch[4])),
            Box::new(Flatten::new(ch[1], ch[2], vec![0])),
            Box::new(Flatten::new(ch[2], ch[3], vec![0])),
        ];
        let fabric = CgraFabric::new(vec![vec![TileType::IO, TileType::CU]]);
        let mut problem = Problem::new(&nodes, &fabric, &[]);
        assert!(problem.convex(&[1, 2]));
        assert!(!problem.layouts(vec![1, 2]).is_empty());
        // Skipping a body operator still creates a same-iteration detour.
        assert!(!problem.convex(&[0, 2]));
    }

    #[test]
    fn reproducible_without_global_node_or_channel_identity() {
        let fabric = CgraFabric::new(vec![vec![TileType::IO, TileType::CU, TileType::PMU]]);
        let config = PackingConfig {
            seed: 7,
            iterations: 2000,
        };
        let first = pack(&chain(&[0; 6]), &fabric, &[], &config).unwrap();
        for _ in 0..4 {
            let again = pack(&chain(&[0; 6]), &fabric, &[], &config).unwrap();
            assert_eq!(first.groups, again.groups);
            assert_eq!(first.score, again.score);
            assert_eq!(again.proposals, 2000);
        }
        assert_eq!(first.score.overflow, 0);
        assert_eq!(first.groups.len(), 1);
        assert_eq!(first.groups[0].0, "PMU_SCAN");
    }

    #[test]
    fn resource_fit_precedes_template_preference_and_respects_contexts() {
        let nodes = chain(&[0, 1]);
        let fabric = CgraFabric::new(vec![vec![TileType::CU, TileType::PMU]]);
        let result = pack(&nodes, &fabric, &[vec![0, 1]], &PackingConfig::default()).unwrap();
        assert_eq!(
            result.groups.len(),
            2,
            "contexts must not merge even within one phase"
        );
        assert_eq!(result.score.overflow, 0);
        let mut types: Vec<_> = result
            .groups
            .iter()
            .map(|g| node_type_to_tile_type(&g.2) as usize)
            .collect();
        types.sort_unstable();
        types.dedup();
        assert_eq!(types.len(), 2, "use both pools rather than overfilling CU");
    }

    #[test]
    fn exact_phase_capacity_cannot_be_hidden_by_context_time_sharing() {
        let fabric = CgraFabric::new(vec![vec![TileType::CU]]);
        let nodes = chain(&[0, 1]);
        let config = PackingConfig {
            iterations: 100,
            ..PackingConfig::default()
        };
        assert_eq!(
            pack(&nodes, &fabric, &[vec![0], vec![1]], &config)
                .unwrap()
                .score
                .overflow,
            0
        );
        assert!(
            pack(&nodes, &fabric, &[vec![0, 1]], &config)
                .unwrap()
                .score
                .overflow
                > 0
        );
    }

    #[test]
    fn ownership_and_per_chiplet_capacity_survive_search() {
        let mut nodes = chain(&[0; 3]);
        let owner = ChipletPlacement {
            domain: 0,
            shard: 0, grid_rows: 0, grid_cols: 0 };
        for n in nodes.iter_mut().take(2) {
            n.get_meta_mut().chiplet_placement = Some(owner);
        }
        let fabric = crate::compiler::fabric::chiplet_fabric(2, 2, 1, 0.0);
        let result = pack(&nodes, &fabric, &[], &PackingConfig::default()).unwrap();
        assert_eq!(result.score.overflow, 0);
        for (_, ids, _) in result.groups {
            assert!(compatible_chiplet_owners(&nodes, &ids));
        }
    }

    #[test]
    fn upstream_buffer_cut_cannot_turn_four_inputs_into_five() {
        let ch: Vec<_> = (0..8).map(|_| ChannelID::new()).collect();
        let mut nodes: NodeVec = (0..4)
            .map(|i| Box::new(Flatten::new(ChannelID::new(), ch[i], vec![0])) as Box<dyn Node>)
            .collect();
        nodes.push(Box::new(StepDeparallelize::new(
            ch[..4].to_vec(),
            ch[4],
            0,
            vec![1; 4],
        )));
        nodes.push(Box::new(Flatten::new(ch[4], ch[5], vec![0])));
        nodes.push(Box::new(Flatten::new(ch[5], ch[6], vec![0])));
        let types = hardware_groups()[0].types.clone();
        assert!(port_assignment::group_fits_ports(
            &nodes,
            &[4, 5],
            &types,
            4
        ));
        assert!(!port_assignment::group_fits_ports_with_cuts(
            &nodes,
            &[4, 5],
            &types,
            4,
            &[ch[4]]
        ));
    }
    #[test]
    fn scan_packing_separates_two_saturated_streams_without_capacity_growth(){
        for context in [2,4] { scan_packing_fixture(context); }
    }
    fn scan_packing_fixture(context: usize){
        let c:Vec<_>=(0..9).map(|_|ChannelID::new()).collect();
        let mut nodes:NodeVec=vec![Box::new(Flatten::new(c[0],c[1],vec![0])),Box::new(Flatten::new(c[2],c[3],vec![0])),
            Box::new(Flatten::new(c[1],c[4],vec![0])),Box::new(Flatten::new(c[3],c[5],vec![0])),Box::new(Flatten::new(c[6],c[7],vec![0]))];
        for n in &mut nodes {n.get_meta_mut().context=Some(context);}
        let fabric=CgraFabric::new(vec![vec![TileType::IO;5]]);
        let mut p=Problem::new(&nodes,&fabric,&[]);p.scan_contexts=HashSet::from([context]);p.scan_hot_channels=HashSet::from([c[1],c[3]]);
        let mut groups=vec![];
        for ids in [vec![0,1],vec![2,3],vec![4]] {groups.push(p.layouts(ids).into_iter().find(|g|node_type_to_tile_type(&p.templates[g.template].types)==TileType::IO).unwrap());}
        assert_eq!(p.scan_collisions(&groups),vec![(0,1)]);
        let count=groups.len();p.repair_scan_contention(&mut groups,&HashSet::new()).unwrap();
        assert!(p.scan_collisions(&groups).is_empty());assert_eq!(p.score(&groups).overflow,0);assert_eq!(groups.len(),count);
        for g in groups {assert!(p.layouts(g.nodes.clone()).contains(&g));}
    }

}
