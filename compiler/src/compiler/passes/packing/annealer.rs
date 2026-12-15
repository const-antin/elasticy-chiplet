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

struct Problem<'a> {
    ctx: GraphPackingCtx<'a>,
    scan_hot_channels: HashSet<ChannelID>,
    scan_contexts: HashSet<usize>,
    port_checker: port_assignment::CandidatePortChecker<'a>,
    templates: Vec<GroupTemplate>,
    edges: Vec<(usize, usize)>,
    neighbors: Vec<Vec<usize>>,
    forward: Vec<Vec<usize>>,
    phase: Vec<usize>,
    shared_placement_groups: HashSet<usize>,
    capacity: HashMap<TileType, usize>,
    owner_capacity: HashMap<(ChipletPlacement, TileType), usize>,
    reservations: HashMap<(usize, TileType), usize>,
    phase_owner_reservations: HashMap<(usize, u32, TileType), usize>,
    replay_anchors: HashSet<usize>,
    // Keys use stable vector indices, never process-global node/channel IDs.
    layouts: BTreeMap<Vec<usize>, Vec<Group>>,
    // The graph is immutable during search. Avoid rescanning every node for
    // the same closed PMU token loop on each candidate score.
    token_channels: std::cell::RefCell<HashMap<Vec<usize>, HashSet<ChannelID>>>,
}

impl<'a> Problem<'a> {
    fn new(nodes: &'a NodeVec, fabric: &CgraFabric, phases: &[Vec<usize>]) -> Self {
        let ctx = build_packing_ctx(nodes);
        let mut pg_contexts: HashMap<usize, HashSet<Option<usize>>> = HashMap::new();
        for n in nodes {
            if let Some(pg) = n.get_meta().placement_group {
                pg_contexts
                    .entry(pg)
                    .or_default()
                    .insert(n.get_meta().context);
            }
        }
        let shared_placement_groups = pg_contexts
            .into_iter()
            .filter(|(_, contexts)| contexts.len() > 1)
            .map(|(pg, _)| pg)
            .collect();
        let mut phase_of = BTreeMap::new();
        for (p, contexts) in phases.iter().enumerate() {
            for &c in contexts {
                assert!(
                    phase_of.insert(c, p).is_none(),
                    "context {c} occurs in multiple phases"
                );
            }
        }
        let phase = nodes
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
        let mut edges = Vec::new();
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
        let capacity = fabric.type_counts();
        let mut owner_capacity = HashMap::new();
        for owner in nodes.iter().filter_map(|n| n.get_meta().chiplet_placement) {
            for &ty in capacity.keys() {
                let mut by_chip = BTreeMap::new();
                for pos in fabric.tiles_of_type(ty) {
                    *by_chip.entry(fabric.chiplet_at(pos)).or_insert(0usize) += 1;
                }
                let fixed = fabric
                    .chiplets
                    .as_ref()
                    .and_then(|t| t.bindings.get(&owner));
                let cap = fixed.map_or_else(
                    || by_chip.values().copied().max().unwrap_or(0),
                    |chip| by_chip.get(chip).copied().unwrap_or(0),
                );
                owner_capacity.insert((owner, ty), cap);
            }
        }
        Self {
            scan_contexts: crate::compiler::passes::placer::scan_traffic::contexts(),
            scan_hot_channels: crate::compiler::passes::placer::scan_traffic::volumes(nodes,true).unwrap_or_default().into_iter()
                .filter(|(_,v)| *v>=std::env::var("HWSIM_SCAN_TARGET_CYCLES").unwrap_or_else(|_|"4096".into()).parse::<u64>().expect("scan target cycles"))
                .map(|(c,_)|c).collect(),
            port_checker: port_assignment::CandidatePortChecker::new(nodes),
            ctx,
            templates: hardware_groups(),
            edges,
            neighbors,
            forward,
            phase,
            capacity,
            owner_capacity,
            reservations: HashMap::new(),
            phase_owner_reservations: HashMap::new(),
            replay_anchors: HashSet::new(),
            shared_placement_groups,
            layouts: BTreeMap::new(),
            token_channels: std::cell::RefCell::new(HashMap::new()),
        }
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
        self.replay_anchors.extend(cores.iter().flat_map(|g|g.nodes.iter().copied()));
        self.layouts.clear();
    }

    fn can_extract_node(&self, node: usize) -> bool {
        !self.replay_anchors.contains(&node)
    }

    fn layouts(&mut self, mut ids: Vec<usize>) -> Vec<Group> {
        ids.sort_unstable();
        let anchors=ids.iter().filter(|i|self.replay_anchors.contains(i)).count();
        // Keep parallel replay lanes on distinct MMUs, while allowing unused
        // slots alongside each anchor to host other compatible operators.
        if anchors>1 {return vec![];}
        if let Some(cached) = self.layouts.get(&ids) {
            return cached.clone();
        }
        let mut result = Vec::new();
        if ids.is_empty()
            || ids.len()
                > self
                    .templates
                    .iter()
                    .map(|t| t.types.len())
                    .max()
                    .unwrap_or(0)
        {
            return result;
        }
        let meta = self.ctx.graph[ids[0]].get_meta();
        let contexts_match = ids
            .iter()
            .all(|&n| self.ctx.graph[n].get_meta().context == meta.context);
        let mut placement_groups: Vec<_> = ids
            .iter()
            .filter_map(|&n| self.ctx.graph[n].get_meta().placement_group)
            .filter(|pg| self.shared_placement_groups.contains(pg))
            .collect();
        placement_groups.sort_unstable();
        placement_groups.dedup();
        if contexts_match
            && placement_groups.len() <= 1
            && compatible_chiplet_owners(self.ctx.graph, &ids)
            && self.convex(&ids)
        {
            let topo = internal_topo_order(&self.ctx, &ids);
            for (template, tpl) in self.templates.iter().enumerate() {
                // Reserve the single dedicated PSG for its assigned collective.
                // Otherwise spare arithmetic slots can seed several PSG groups
                // and consume the broadcast's only physical location.
                if tpl.types.contains(&NodeType::Collective)
                    && !ids.iter().any(|&i| self.ctx.node_types[i] == NodeType::Collective) {
                    continue;
                }
                // Reserve the PMU slot of a prefetched IO_3META_PMU group for
                // io1's own prefetch buffer (or a PMU directly fed by io1):
                // never pack unrelated network-fed PMUs into it.
                if tpl.types.contains(&NodeType::IO) && tpl.types.contains(&NodeType::PMU) {
                    let prefetched_readers: Vec<usize> = ids
                        .iter()
                        .copied()
                        .filter(|&i| {
                            crate::compiler::passes::rewrites::io_prefetch::is_prefetched_io_reader(
                                &self.ctx.graph[i],
                            )
                        })
                        .collect();
                    if !prefetched_readers.is_empty() {
                        let has_unrelated_pmu = ids.iter().any(|&i| {
                            self.ctx.node_types[i] == NodeType::PMU
                                && !prefetched_readers.iter().any(|&r| {
                                    self.ctx.graph[r].get_outputs().iter().any(|&ch| {
                                        crate::compiler::passes::rewrites::io_prefetch::pmu_consumes_data_channel(
                                            &self.ctx.graph[i],
                                            ch,
                                        )
                                    })
                                })
                        });
                        if has_unrelated_pmu {
                            continue;
                        }
                    }
                }
                if anchors==1 && tpl.name!="MATMUL_2BUF_1BUF" {continue;}
                if self
                    .capacity
                    .get(&node_type_to_tile_type(&tpl.types))
                    .copied()
                    .unwrap_or(0)
                    == 0
                {
                    continue;
                }
                if let Some(ordered) = layout_on_template(&self.ctx, &topo, tpl) {
                    // An ordinary value must move forward through the physical
                    // pipeline. Routing it out and back to an earlier stage can
                    // block the very passthrough FIFO needed by its producer.
                    // PMU credit loops are different: codegen folds them into
                    // the PMU's own controller, so they use no pipeline lane.
                    let tokens = crate::compiler::passes::config_gen::config::internal_pmu_token_channels(
                        self.ctx.graph,
                        &ordered,
                    );
                    let forward = ordered.iter().enumerate().all(|(stage, &n)| {
                        self.ctx.graph[n].get_outputs().iter().all(|ch| {
                            tokens.contains(ch)
                                || self
                                    .ctx
                                    .channel_consumers
                                    .get(ch)
                                    .and_then(|c| ordered.iter().position(|n| n == c))
                                    .is_none_or(|consumer| consumer >= stage)
                        })
                    });
                    if !forward && tpl.name != "COMM" && tpl.name != "PMU_SCAN" {
                        continue;
                    }
                    if self.port_checker.fits(
                        &ordered,
                        &tpl.types,
                        MAX_PORTS,
                    ) {
                        result.push(Group {
                            nodes: ordered,
                            template,
                        });
                    }
                }
            }
        }
        self.layouts.insert(ids, result.clone());
        result
    }

    /// Do not create a new same-iteration cycle between groups by folding a dependency path
    /// around operators that remain on another tile. Real feedback to the
    /// same operator is retained; it is not a cycle introduced by grouping.
    fn convex(&self, ids: &[usize]) -> bool {
        for &start in ids {
            let mut stack = vec![];
            let mut seen = vec![false; self.ctx.graph.len()];
            for &n in &self.forward[start] {
                if !ids.contains(&n) {
                    stack.push(n);
                }
            }
            while let Some(n) = stack.pop() {
                if ids.contains(&n) {
                    if n != start {
                        return false;
                    }
                    continue;
                }
                if seen[n] {
                    continue;
                }
                seen[n] = true;
                stack.extend(self.forward[n].iter().copied());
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
        let mut pairs=BTreeMap::<_,usize>::new();
        for &ch in &self.scan_hot_channels {
            let (Some(&a),Some(&b))=(self.ctx.channel_producers.get(&ch),self.ctx.channel_consumers.get(&ch))else{continue};
            if !self.ctx.graph[a].get_meta().context.is_some_and(|c| self.scan_contexts.contains(&c)){continue;}
            if owner[a]!=owner[b] {*pairs.entry((owner[a],owner[b])).or_default()+=1;}
        }
        pairs.into_iter().filter(|(_,n)|*n>1).map(|(p,_)|p).collect()
    }

    fn repair_scan_contention(&mut self, groups:&mut Vec<Group>, reserved:&HashSet<usize>)->Result<(),String>{
        for _ in 0..256 {
            let bad=self.scan_collisions(groups);if bad.is_empty(){return Ok(());}
            let capacity=self.score(groups).overflow;
            let (a,b)=bad[0];let mut replacement=None;
            'search: for src in [a,b] {
                if groups[src].nodes.len()<2 || groups[src].nodes.iter().any(|n|reserved.contains(n)){continue;}
                for n in groups[src].nodes.clone() {
                    if !self.can_extract_node(n){continue;}
                    let left:Vec<_>=groups[src].nodes.iter().copied().filter(|i|*i!=n).collect();
                    let lefts=self.layouts(left);
                    let candidates:Vec<_>=groups.iter().enumerate().filter(|(g,v)|*g!=src
                        && !v.nodes.iter().any(|i|reserved.contains(i))
                        && self.phase[v.nodes[0]]==self.phase[n]
                        && self.ctx.graph[v.nodes[0]].get_meta().chiplet_placement==self.ctx.graph[n].get_meta().chiplet_placement)
                        .map(|(g,_)|g).collect();
                    for dst in candidates {
                        let mut right=groups[dst].nodes.clone();right.push(n);
                        let rights=self.layouts(right);
                        for l in &lefts { for r in &rights {
                            let mut trial=groups.clone();trial[src]=l.clone();trial[dst]=r.clone();
                            if self.scan_collisions(&trial).len()>=bad.len(){continue;}
                            if self.score(&trial).overflow>capacity {continue;}
                            eprintln!("SCAN_PACK_REPAIR move node {} group {} -> {}; duplicate full-rate pairs {} -> {}",n,src,dst,bad.len(),self.scan_collisions(&trial).len());
                            replacement=Some(trial);break 'search;
                        }}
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
        let mut coloc_types = BTreeMap::new();
        let mut overflow = 0;
        for (gid, g) in groups.iter().enumerate() {
            let ty = node_type_to_tile_type(&self.templates[g.template].types);
            let meta = self.ctx.graph[g.nodes[0]].get_meta();
            let phase = self.phase[g.nodes[0]];
            *usage.entry((phase, ty)).or_insert(0usize) += 1;
            if let Some(owner) = meta.chiplet_placement {
                *owned.entry((phase, owner, ty)).or_insert(0usize) += 1;
            }
            let mut cached = self.token_channels.borrow_mut();
            let channels = cached.entry(g.nodes.clone()).or_insert_with(||
                crate::compiler::passes::config_gen::config::internal_pmu_token_channels(
                    self.ctx.graph, &g.nodes));
            internal_tokens.extend(channels.iter().copied());
            for (stage, &n) in g.nodes.iter().enumerate() {
                node_group[n] = gid;
                node_stage[n] = stage;
                if let Some(pg) = self.ctx.graph[n]
                    .get_meta()
                    .placement_group
                    .filter(|pg| self.shared_placement_groups.contains(pg))
                {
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
        let external_connections = self
            .ctx
            .graph
            .iter()
            .enumerate()
            .map(|(src, node)| {
                node.get_outputs()
                    .iter()
                    .filter(|ch| {
                        !internal_tokens.contains(ch)
                            && self.ctx.channel_consumers.get(ch).is_some_and(|&dst| {
                                node_group[src] != node_group[dst]
                                    || (groups.get(node_group[src]).is_none_or(|g| !port_assignment::is_comm(&self.templates[g.template].types)) && node_stage[src] >= node_stage[dst])
                            })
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

// During initial seeding every candidate appends the SAME singleton node.
// Group count, communication and all previous groups are therefore constant.
// Only capacity, shared-placement type transitions and unused slots can differ.
// Track those exactly instead of rebuilding whole-graph scores O(N^2) times.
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
    fn key(&self,p:&Problem,group:&Group)->(usize,usize,usize) {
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
        (overflow,p.templates[group.template].types.len(),group.template)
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
pub fn pack(
    nodes: &NodeVec,
    fabric: &CgraFabric,
    phases: &[Vec<usize>],
    config: &PackingConfig,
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
                let next=(0..nodes.len()).filter(|n|!group.nodes.contains(n)&&!comm_used.contains(n))
                    .filter(|&n|node_to_nodetype(&nodes[n])==NodeType::ElementWise ||
                        nodes[n].as_any().is::<crate::compiler::graph::nodes::TakeLast>() ||
                        nodes[n].as_any().is::<crate::compiler::graph::nodes::RepeatStatic>() ||
                        nodes[n].as_any().is::<crate::compiler::graph::nodes::Flatten>() ||
                        nodes[n].as_any().is::<crate::compiler::graph::nodes::Broadcast>())
                    .find_map(|n| {
                        let adjacent=nodes[n].get_inputs().iter().chain(nodes[n].get_outputs().iter()).any(|ch|
                            group.nodes.iter().any(|&i|nodes[i].get_inputs().contains(ch)||nodes[i].get_outputs().contains(ch)));
                        if !adjacent {return None;}
                        let mut ids=group.nodes.clone();ids.push(n);
                        p.layouts(ids).into_iter().find(|g|p.templates[g.template].name=="PMU_SCAN")
                    });
                match next {Some(g)=>group=g,None=>break}
            }
            comm_used.extend(group.nodes.iter().copied()); groups.push(group);
        }
        eprintln!("Scan PMU: {} complete recurrences reserved",groups.iter().filter(|g|p.templates[g.template].name=="PMU_SCAN").count());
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
    for n in 0..if replay.is_some() { 0 } else { nodes.len() } {
        if assigned.contains(&n) { continue; }
        let candidates = p.layouts(vec![n]);
        let Some(g) = candidates.into_iter().min_by_key(|g| seed_usage.key(&p,g)) else {
            return Err(format!(
                "operator {n} cannot fit any hardware template's slots and ports"
            ));
        };
        seed_usage.append(&p,&g);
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
    let mut current = p.score(&groups);
    let mut best_score = current;
    let mut best = groups.clone();
    // One fewer overflow dominates all possible group/edge savings. One fewer
    // group dominates every possible external-edge saving. This scalar energy
    // agrees with the lexicographic incumbent ordering without magic weights.
    let max_slots = p.templates.iter().map(|t| t.types.len()).max().unwrap_or(0);
    let group_weight = (p.edges.len() + 1) as f64;
    let capacity_weight = (nodes.len() + 1) as f64 * group_weight;
    let energy = |s: Score| {
        s.overflow as f64 * capacity_weight
            + s.groups as f64 * group_weight
            + s.external_connections as f64
            + s.unused_slots as f64 / ((nodes.len() * max_slots + 1) as f64)
    };
    for iteration in 0..iterations {
        if groups.is_empty() {
            break;
        }
        // Reheat from the best incumbent at fixed proposal counts, allowing
        // splits and exchanges to escape irreversible greedy merge choices.
        let epoch_len = (config.iterations / 4).max(1);
        if iteration % epoch_len == 0 {
            groups = best.clone();
            current = best_score;
        }
        let fraction = (iteration % epoch_len) as f64 / epoch_len as f64;
        let hot = if best_score.overflow > 0 {
            capacity_weight * 0.5
        } else {
            group_weight * 2.0
        };
        let temperature = hot * (0.005f64).powf(fraction);
        let mut trial = groups.clone();
        let a = rng.gen_range(0..trial.len());
        // Complete GEMM cores are atomic hardware units. Search still packs
        // every surrounding operator and can optimize incomplete GEMMs.
        if trial[a].nodes.iter().any(|n| reserved.contains(n)) { continue; }
        let kind = rng.gen_range(0..100);
        if kind < 15 {
            let alternatives = p.layouts(trial[a].nodes.clone());
            trial[a] = alternatives[rng.gen_range(0..alternatives.len())].clone();
        } else if kind < 30 && trial[a].nodes.len() > 1 {
            let index = rng.gen_range(0..trial[a].nodes.len());
            let n = trial[a].nodes[index];
            if !p.can_extract_node(n) {continue;}
            trial[a].nodes.remove(index);
            let left = p.layouts(trial[a].nodes.clone());
            let right = p.layouts(vec![n]);
            if left.is_empty() || right.is_empty() {
                continue;
            }
            trial[a] = left[rng.gen_range(0..left.len())].clone();
            trial.push(right[rng.gen_range(0..right.len())].clone());
        } else {
            let n = trial[a].nodes[rng.gen_range(0..trial[a].nodes.len())];
            let b = if !p.neighbors[n].is_empty() && rng.gen_bool(0.8) {
                let other = p.neighbors[n][rng.gen_range(0..p.neighbors[n].len())];
                trial.iter().position(|g| g.nodes.contains(&other)).unwrap()
            } else {
                rng.gen_range(0..trial.len())
            };
            if a == b || trial[b].nodes.iter().any(|n| reserved.contains(n)) {
                continue;
            }
            let mut left = trial[a].nodes.clone();
            let mut right = trial[b].nodes.clone();
            if kind < 65 {
                right.append(&mut left);
            } else {
                if !p.can_extract_node(n) {continue;}
                left.retain(|&id| id != n);
                if kind >= 85 {
                    let i = rng.gen_range(0..right.len());
                    if !p.can_extract_node(right[i]) {continue;}
                    left.push(right.remove(i));
                }
                right.push(n);
            }
            let right_options = p.layouts(right);
            if right_options.is_empty() {
                continue;
            }
            trial[b] = right_options[rng.gen_range(0..right_options.len())].clone();
            if left.is_empty() {
                trial.remove(a);
            } else {
                let options = p.layouts(left);
                if options.is_empty() {
                    continue;
                }
                trial[a] = options[rng.gen_range(0..options.len())].clone();
            }
        }
        let score = p.score(&trial);
        let delta = energy(score) - energy(current);
        if delta <= 0.0 || rng.gen::<f64>() < (-delta / temperature).exp() {
            groups = trial;
            current = score;
            if score < best_score {
                best_score = score;
                best = groups.clone();
            }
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
    best_score=p.score(&best);
    assert!(p.scan_collisions(&best).is_empty(),"packing may not emit duplicated full-rate scan streams");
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
