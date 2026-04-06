// packed_packing.rs
//
// Keep-file: templates, packing, scoring, CSV IO, rescore+display.
// Public interfaces preserved.

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::hwsim::{graph::nodes::Node, passes::nodetype::{NodeType, NodeTypeVisitor}};

pub const MAX_PORTS: u32 = 4;

// ============================================================================
// TEMPLATE GENERATION
// ============================================================================

#[derive(Clone, Debug)]
pub struct GroupTemplate {
    pub name: String,
    pub types: Vec<NodeType>,
    pub connections: Vec<(isize, isize, isize)>,
}

#[derive(Clone, Copy, Debug)]
pub struct TemplateLimits {
    pub pmu_meta_max: usize,
    pub pmu_add_compute: bool,
    pub io_meta_max: usize,
    pub compute_meta_max: usize,
    pub include_compute_direct: bool,
    pub matmul_pre_meta_max: usize,
    pub matmul_post_meta_max: usize,
    pub meta_chain_max: usize,
    pub include_matmul_only: bool,
}

impl Default for TemplateLimits {
    fn default() -> Self {
        Self {
            pmu_meta_max: 2,
            pmu_add_compute: true,
            io_meta_max: 2,
            compute_meta_max: 2,
            include_compute_direct: true,
            matmul_pre_meta_max: 2,
            matmul_post_meta_max: 1,
            meta_chain_max: 3,
            include_matmul_only: true,
        }
    }
}

fn gen_pmu_variants(l: TemplateLimits) -> Vec<GroupTemplate> {
    let mut variants = Vec::new();

    for num_metas in 0..=l.pmu_meta_max {
        let mut types = vec![NodeType::PMU];
        types.extend(std::iter::repeat(NodeType::Meta).take(num_metas));

        let mut connections = vec![(-1, 0, 4)];
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4));

        variants.push(GroupTemplate {
            name: format!("PMU_{}META", num_metas),
            types,
            connections,
        });
    }

    if l.pmu_add_compute {
        for num_metas in 0..=l.pmu_meta_max {
            let mut types = vec![NodeType::PMU];
            types.extend(std::iter::repeat(NodeType::Meta).take(num_metas));
            types.push(NodeType::ElementWise);

            let mut connections = vec![(-1, 0, 4)];
            for i in 0..(types.len().saturating_sub(1)) {
                connections.push((i as isize, (i + 1) as isize, 4));
            }
            connections.push(((types.len() - 1) as isize, (types.len()) as isize, 4));

            variants.push(GroupTemplate {
                name: format!("PMU_{}META_COMPUTE", num_metas),
                types,
                connections,
            });
        }
    }

    variants
}

fn gen_io_variants(l: TemplateLimits) -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    for num_metas in 0..=l.io_meta_max {
        let mut types = vec![NodeType::IO];
        types.extend(std::iter::repeat(NodeType::Meta).take(num_metas));

        let mut connections = vec![(-1, 0, 4)];
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4));

        variants.push(GroupTemplate {
            name: format!("IO_{}META", num_metas),
            types,
            connections,
        });
    }
    variants
}

fn gen_compute_variants(l: TemplateLimits) -> Vec<GroupTemplate> {
    let mut variants = Vec::new();

    if l.include_compute_direct {
        variants.push(GroupTemplate {
            name: "COMPUTE_DIRECT".to_string(),
            types: vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta],
            connections: vec![(-1, 0, 4), (0, 1, 4), (1, 2, 4), (2, 3, 4)],
        });
    }

    for num_metas in 1..=l.compute_meta_max.max(1) {
        let mut types = vec![NodeType::ElementWise];
        types.extend(std::iter::repeat(NodeType::Meta).take(num_metas));
        types.push(NodeType::ElementWise);

        let mut connections = vec![(-1, 0, 4)];
        for i in 0..(types.len() - 1) {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push(((types.len() - 1) as isize, (types.len()) as isize, 4));
        connections.push((0, (num_metas + 1) as isize, 4));

        variants.push(GroupTemplate {
            name: format!("COMPUTE_{}META", num_metas),
            types,
            connections,
        });
    }

    for num_metas in 0..=l.compute_meta_max {
        let mut types = vec![NodeType::ElementWise];
        types.extend(std::iter::repeat(NodeType::Meta).take(num_metas));

        let mut connections = vec![(-1, 0, 4)];
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4));

        variants.push(GroupTemplate {
            name: format!("COMPUTE_{}META_NOEW", num_metas),
            types,
            connections,
        });
    }

    variants
}

fn gen_matmul_variants(l: TemplateLimits) -> Vec<GroupTemplate> {
    let mut variants = Vec::new();

    if l.include_matmul_only {
        variants.push(GroupTemplate {
            name: "MATMUL_ONLY".to_string(),
            types: vec![NodeType::Matmul],
            connections: vec![(-1, 0, 4), (0, 1, 4)],
        });
    }

    for pre in 0..=l.matmul_pre_meta_max {
        for post in 0..=l.matmul_post_meta_max {
            let mut types = vec![NodeType::Matmul];
            types.extend(std::iter::repeat(NodeType::Meta).take(pre));
            types.push(NodeType::ElementWise);
            types.extend(std::iter::repeat(NodeType::Meta).take(post));

            let mut connections = vec![(-1, 0, 4)];
            for i in 0..(types.len() - 1) {
                connections.push((i as isize, (i + 1) as isize, 4));
            }
            connections.push(((types.len() - 1) as isize, (types.len()) as isize, 4));

            variants.push(GroupTemplate {
                name: format!("MATMUL_{}PRE_{}POST", pre, post),
                types,
                connections,
            });
        }
    }

    variants
}

fn gen_meta_variants(l: TemplateLimits) -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    for len in 1..=l.meta_chain_max.max(1) {
        let types = vec![NodeType::Meta; len];
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..(len - 1) {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push(((len - 1) as isize, len as isize, 4));

        variants.push(GroupTemplate {
            name: format!("META_CHAIN_{}", len),
            types,
            connections,
        });
    }
    variants
}

pub fn generate_all_template_variants() -> Vec<GroupTemplate> {
    let sup = TemplateLimits {
        pmu_meta_max: 4,
        pmu_add_compute: true,
        io_meta_max: 4,
        compute_meta_max: 4,
        include_compute_direct: true,
        matmul_pre_meta_max: 4,
        matmul_post_meta_max: 4,
        meta_chain_max: 6,
        include_matmul_only: true,
    };
    generate_templates_with_limits(sup)
}

pub fn generate_templates_with_limits(l: TemplateLimits) -> Vec<GroupTemplate> {
    let mut all = Vec::new();
    all.extend(gen_pmu_variants(l));
    all.extend(gen_io_variants(l));
    all.extend(gen_compute_variants(l));
    all.extend(gen_matmul_variants(l));
    all.extend(gen_meta_variants(l));
    all
}

// ============================================================================
// HELPERS: build missing templates by NAME (for rescore)
// ============================================================================

fn build_template_by_name(name: &str) -> Option<GroupTemplate> {
    // All connections use legacy "4" capacity.
    let cap = 4;

    // MATMUL_ONLY
    if name == "MATMUL_ONLY" {
        return Some(GroupTemplate {
            name: name.to_string(),
            types: vec![NodeType::Matmul],
            connections: vec![(-1, 0, cap), (0, 1, cap)],
        });
    }

    // COMPUTE_DIRECT
    if name == "COMPUTE_DIRECT" {
        return Some(GroupTemplate {
            name: name.to_string(),
            types: vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta],
            connections: vec![(-1, 0, cap), (0, 1, cap), (1, 2, cap), (2, 3, cap)],
        });
    }

    // META_CHAIN_k
    if let Some(rest) = name.strip_prefix("META_CHAIN_") {
        if let Ok(len) = rest.parse::<usize>() {
            if len >= 1 {
                let types = vec![NodeType::Meta; len];
                let mut connections = vec![(-1, 0, cap)];
                for i in 0..(len - 1) {
                    connections.push((i as isize, (i + 1) as isize, cap));
                }
                connections.push(((len - 1) as isize, len as isize, cap));
                return Some(GroupTemplate { name: name.to_string(), types, connections });
            }
        }
    }

    // IO_kMETA
    if let Some(rest) = name.strip_prefix("IO_") {
        if let Some(kstr) = rest.strip_suffix("META") {
            if let Ok(k) = kstr.parse::<usize>() {
                let mut types = vec![NodeType::IO];
                types.extend(std::iter::repeat(NodeType::Meta).take(k));
                let mut connections = vec![(-1, 0, cap)];
                for i in 0..k {
                    connections.push((i as isize, (i + 1) as isize, cap));
                }
                connections.push((k as isize, (k + 1) as isize, cap));
                return Some(GroupTemplate { name: name.to_string(), types, connections });
            }
        }
    }

    // PMU_kMETA or PMU_kMETA_COMPUTE
    if let Some(rest) = name.strip_prefix("PMU_") {
        if let Some(kstr) = rest.strip_suffix("META_COMPUTE") {
            if let Ok(k) = kstr.parse::<usize>() {
                let mut types = vec![NodeType::PMU];
                types.extend(std::iter::repeat(NodeType::Meta).take(k));
                types.push(NodeType::ElementWise);
                let mut connections = vec![(-1, 0, cap)];
                for i in 0..(types.len() - 1) {
                    connections.push((i as isize, (i + 1) as isize, cap));
                }
                connections.push(((types.len() - 1) as isize, (types.len()) as isize, cap));
                return Some(GroupTemplate { name: name.to_string(), types, connections });
            }
        }
        if let Some(kstr) = rest.strip_suffix("META") {
            if let Ok(k) = kstr.parse::<usize>() {
                let mut types = vec![NodeType::PMU];
                types.extend(std::iter::repeat(NodeType::Meta).take(k));
                let mut connections = vec![(-1, 0, cap)];
                for i in 0..k {
                    connections.push((i as isize, (i + 1) as isize, cap));
                }
                connections.push((k as isize, (k + 1) as isize, cap));
                return Some(GroupTemplate { name: name.to_string(), types, connections });
            }
        }
    }

    // COMPUTE_kMETA or COMPUTE_kMETA_NOEW
    if let Some(rest) = name.strip_prefix("COMPUTE_") {
        if let Some(kstr) = rest.strip_suffix("META_NOEW") {
            if let Ok(k) = kstr.parse::<usize>() {
                let mut types = vec![NodeType::ElementWise];
                types.extend(std::iter::repeat(NodeType::Meta).take(k));
                let mut connections = vec![(-1, 0, cap)];
                for i in 0..k {
                    connections.push((i as isize, (i + 1) as isize, cap));
                }
                connections.push((k as isize, (k + 1) as isize, cap));
                return Some(GroupTemplate { name: name.to_string(), types, connections });
            }
        }
        if let Some(kstr) = rest.strip_suffix("META") {
            if let Ok(k) = kstr.parse::<usize>() {
                let mut types = vec![NodeType::ElementWise];
                types.extend(std::iter::repeat(NodeType::Meta).take(k));
                types.push(NodeType::ElementWise);

                let mut connections = vec![(-1, 0, cap)];
                for i in 0..(types.len() - 1) {
                    connections.push((i as isize, (i + 1) as isize, cap));
                }
                connections.push(((types.len() - 1) as isize, (types.len()) as isize, cap));
                connections.push((0, (k + 1) as isize, cap));
                return Some(GroupTemplate { name: name.to_string(), types, connections });
            }
        }
    }

    // MATMUL_prePRE_postPOST
    if let Some(rest) = name.strip_prefix("MATMUL_") {
        // MATMUL_{pre}PRE_{post}POST
        let parts: Vec<&str> = rest.split('_').collect();
        if parts.len() == 3 && parts[1].starts_with("PRE") && parts[2].ends_with("POST") {
            let pre = parts[0].parse::<usize>().ok();
            let post_str = parts[2].trim_end_matches("POST");
            let post = post_str.parse::<usize>().ok();
            if let (Some(pre), Some(post)) = (pre, post) {
                let mut types = vec![NodeType::Matmul];
                types.extend(std::iter::repeat(NodeType::Meta).take(pre));
                types.push(NodeType::ElementWise);
                types.extend(std::iter::repeat(NodeType::Meta).take(post));

                let mut connections = vec![(-1, 0, cap)];
                for i in 0..(types.len() - 1) {
                    connections.push((i as isize, (i + 1) as isize, cap));
                }
                connections.push(((types.len() - 1) as isize, (types.len()) as isize, cap));
                return Some(GroupTemplate { name: name.to_string(), types, connections });
            }
        }
    }

    None
}

// ============================================================================
// PORT FOOTPRINT (ONLY HARD CONSTRAINT)
// ============================================================================

#[derive(Default, Clone, Copy)]
struct PortFootprint {
    in_ports: usize,
    out_ports: usize,
}

pub struct GraphPackingCtx<'a> {
    pub graph: &'a Vec<Box<dyn Node>>,
    pub node_types: Vec<NodeType>,
    pub channel_producers: HashMap<ChannelID, usize>,
    pub channel_consumers: HashMap<ChannelID, usize>,
}

fn node_to_nodetype(node: &Box<dyn Node>) -> NodeType {
    let mut visitor = NodeTypeVisitor {};
    node.accept(&mut visitor).downcast_ref::<NodeType>().unwrap().clone()
}

pub fn build_packing_ctx<'a>(graph: &'a Vec<Box<dyn Node>>) -> GraphPackingCtx<'a> {
    let node_types: Vec<NodeType> = graph.iter().map(node_to_nodetype).collect();

    let mut channel_producers: HashMap<ChannelID, usize> = HashMap::new();
    let mut channel_consumers: HashMap<ChannelID, usize> = HashMap::new();

    for (i, node) in graph.iter().enumerate() {
        for &output in node.get_outputs().iter() {
            if channel_producers.insert(output, i).is_some() {
                panic!("Channel {:?} has multiple producers", output);
            }
        }
        for &input in node.get_inputs().iter() {
            if channel_consumers.insert(input, i).is_some() {
                panic!("Channel {:?} has multiple consumers", input);
            }
        }
    }

    GraphPackingCtx { graph, node_types, channel_producers, channel_consumers }
}

fn footprint_for_pack(ctx: &GraphPackingCtx, pack_nodes_in_order: &[usize]) -> PortFootprint {
    let mut in_edges = HashSet::<ChannelID>::new();
    let mut out_edges = HashSet::<ChannelID>::new();

    let mut idx_to_pos = HashMap::<usize, usize>::new();
    for (pos, &nid) in pack_nodes_in_order.iter().enumerate() {
        idx_to_pos.insert(nid, pos);
    }

    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_outputs() {
            if let Some(&cidx) = ctx.channel_consumers.get(&ch) {
                if let Some(&cpos) = idx_to_pos.get(&cidx) {
                    let ppos = idx_to_pos[&nid];
                    if ppos >= cpos {
                        out_edges.insert(ch);
                    }
                } else {
                    out_edges.insert(ch);
                }
            } else {
                out_edges.insert(ch);
            }
        }
    }

    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_inputs() {
            if let Some(&pidx) = ctx.channel_producers.get(&ch) {
                if let Some(&ppos) = idx_to_pos.get(&pidx) {
                    let cpos = idx_to_pos[&nid];
                    if ppos >= cpos {
                        in_edges.insert(ch);
                    }
                } else {
                    in_edges.insert(ch);
                }
            } else {
                in_edges.insert(ch);
            }
        }
    }

    PortFootprint { in_ports: in_edges.len(), out_ports: out_edges.len() }
}

/// Compute the maximum number of FIFO slots occupied at any point during
/// sequential execution of the group's nodes. Meta nodes execute in order
/// and can reuse ports after a value is consumed, so the constraint is
/// max liveness, not total unique channels.
fn max_liveness_for_pack(ctx: &GraphPackingCtx, pack_nodes_in_order: &[usize]) -> usize {
    let pos_of: HashMap<usize, usize> = pack_nodes_in_order
        .iter()
        .enumerate()
        .map(|(pos, &nid)| (nid, pos))
        .collect();

    // Initially live: channels whose producers are outside the group or
    // are back-edges (producer position >= consumer position).
    let mut live = HashSet::<ChannelID>::new();
    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_inputs() {
            let is_forward_internal = ctx.channel_producers.get(&ch).map_or(false, |&pidx| {
                match (pos_of.get(&pidx), pos_of.get(&nid)) {
                    (Some(&ppos), Some(&cpos)) => ppos < cpos,
                    _ => false,
                }
            });
            if !is_forward_internal {
                live.insert(ch);
            }
        }
    }

    let mut max_live = live.len();

    for &nid in pack_nodes_in_order {
        for ch in ctx.graph[nid].get_inputs() {
            live.remove(&ch);
        }
        for ch in ctx.graph[nid].get_outputs() {
            live.insert(ch);
        }
        max_live = max_live.max(live.len());
    }

    max_live
}

fn pack_ports_ok(ctx: &GraphPackingCtx, pack_nodes_in_order: &[usize], max_ports: usize) -> bool {
    // External/back-edge port check (original constraint)
    let fp = footprint_for_pack(ctx, pack_nodes_in_order);
    if fp.in_ports > max_ports || fp.out_ports > max_ports {
        return false;
    }
    // Liveness check: max simultaneously occupied FIFOs must fit in max_ports
    max_liveness_for_pack(ctx, pack_nodes_in_order) <= max_ports
}

// ============================================================================
// SCORING (unchanged from your pasted version)
// ============================================================================

#[derive(Debug, Clone)]
pub struct PackingMetrics {
    pub total_nodes: usize,
    pub packed_nodes: usize,
    pub num_groups: usize,
    pub groups_by_template: HashMap<String, usize>,
    pub utilization_by_template: HashMap<String, f64>,
    pub node_type_counts: HashMap<NodeType, usize>,
    pub packed_node_type_counts: HashMap<NodeType, usize>,
    pub node_type_utilization: HashMap<NodeType, f64>,
}

#[derive(Clone, Debug)]
pub struct ScoreConfigV4 {
    pub hard_penalty: f64,

    // big-groups driver (penalize many groups, convex)
    pub a_groups: f64,
    pub p_groups: f64,

    // utilization (count-weighted), keep mild
    pub a_idle: f64,
    pub p_idle: f64,

    // keep your structural penalties if you want them
    pub a_meta_chain: f64,
    pub a_compute_noew: f64,

    pub u_meta_min: f64,
}

impl Default for ScoreConfigV4 {
    fn default() -> Self {
        Self {
            hard_penalty: 1e18,

            a_groups: 40.0,
            p_groups: 1.7,

            a_idle: 0.4,
            p_idle: 2.0,

            a_meta_chain: 2.0,
            a_compute_noew: 1.0,

            u_meta_min: 0.10, // relax; v3 was harsh
        }
    }
}

impl PackingMetrics {
    pub fn score(&self) -> f64 { self.score_with_v4(&ScoreConfigV4::default()) }

    pub fn score_with_v4(&self, c: &ScoreConfigV4) -> f64 {
        if self.packed_nodes != self.total_nodes {
            return c.hard_penalty + (self.total_nodes - self.packed_nodes) as f64;
        }
        let n = self.total_nodes.max(1) as f64;

        let util01 = |nt: NodeType| -> f64 {
            (self.node_type_utilization.get(&nt).copied().unwrap_or(0.0) / 100.0).clamp(0.0, 1.0)
        };
        let u_meta = util01(NodeType::Meta);
        if u_meta < c.u_meta_min {
            return c.hard_penalty + (c.u_meta_min - u_meta) * 1e9;
        }

        // convex “more groups is bad”
        let groups_per_node = (self.num_groups as f64) / n;
        let group_cost = c.a_groups * groups_per_node.powf(c.p_groups);

        // FIX: utilization should be weighted by how many groups each template contributes
        let (sum_u, sum_cnt) = self.utilization_by_template.iter().fold((0.0, 0.0), |(su, sc), (k, &u)| {
            let cnt = *self.groups_by_template.get(k).unwrap_or(&0) as f64;
            (su + u * cnt, sc + cnt)
        });
        let avg_u = if sum_cnt > 0.0 { sum_u / sum_cnt } else { 100.0 };
        let idle = (1.0 - (avg_u / 100.0).clamp(0.0, 1.0)).max(0.0);
        let idle_cost = c.a_idle * idle.powf(c.p_idle);

        let meta_chain_cnt = self.groups_by_template.iter()
            .filter(|(k, _)| k.starts_with("META_CHAIN_"))
            .map(|(_, &v)| v as f64)
            .sum::<f64>() / n;

        let compute_noew_cnt = self.groups_by_template.iter()
            .filter(|(k, _)| k.starts_with("COMPUTE_") && k.contains("_NOEW"))
            .map(|(_, &v)| v as f64)
            .sum::<f64>() / n;

        group_cost
            + idle_cost
            + c.a_meta_chain * meta_chain_cnt
            + c.a_compute_noew * compute_noew_cnt
    }

    pub fn print_report(&self) {
        println!("\n╔══════════════════════════════════════════════════════════╗");
        println!("║              PACKING METRICS REPORT                      ║");
        println!("╚══════════════════════════════════════════════════════════╝");

        println!("\n📊 OVERALL STATISTICS:");
        println!("  Total Nodes:       {}", self.total_nodes);
        println!("  Packed Nodes:      {} ({:.1}%)",
                 self.packed_nodes,
                 100.0 * self.packed_nodes as f64 / self.total_nodes.max(1) as f64);
        println!("  Total Groups:      {}", self.num_groups);

        println!("\n📦 NODE TYPE UTILIZATION (slot-based):");
        let mut node_types: Vec<_> = self.node_type_counts.iter().collect();
        node_types.sort_by_key(|(_, count)| std::cmp::Reverse(*count));
        for (node_type, &total) in node_types {
            let util = self.node_type_utilization.get(node_type).copied().unwrap_or(0.0);
            println!("  {:?} Slots: {:4}  Util: {:5.1}%", node_type, total, util);
        }

        println!("\n🎯 GROUPS FORMED:");
        let mut groups: Vec<_> = self.groups_by_template.iter().collect();
        groups.sort_by_key(|(_, count)| std::cmp::Reverse(*count));
        for (template_name, &count) in groups {
            let util = self.utilization_by_template.get(template_name).copied().unwrap_or(0.0);
            println!("  {:30} Count: {:3}  Avg Util: {:5.1}%", template_name, count, util);
        }

        println!("\n🏆 SCORE: {:.2}", -self.score());
    }
}

fn slot_weight(nt: NodeType) -> f64 {
    match nt {
        NodeType::Matmul => 25.0,
        NodeType::PMU => 10.0,
        NodeType::IO => 5.0,
        NodeType::ElementWise => 2.0,
        NodeType::Meta => 1.0,
    }
}

fn slot_weight_i(nt: NodeType) -> i32 {
    match nt {
        NodeType::Matmul => 25,
        NodeType::PMU => 10,
        NodeType::IO => 5,
        NodeType::ElementWise => 2,
        NodeType::Meta => 1,
    }
}

fn topo_anchor_order(ctx: &GraphPackingCtx) -> Vec<usize> {
    use std::cmp::Reverse;
    use std::collections::BinaryHeap;

    let n = ctx.graph.len();
    let mut adj: Vec<Vec<usize>> = vec![Vec::new(); n];
    let mut indeg: Vec<usize> = vec![0; n];

    // Build edges producer -> consumer from channels.
    // Ignore self-edges (they create artificial cycles, e.g. token loops).
    for (ch, &p) in &ctx.channel_producers {
        if let Some(&c) = ctx.channel_consumers.get(ch) {
            if p == c { continue; }
            adj[p].push(c);
            indeg[c] += 1;
        }
    }

    // Kahn’s algorithm, but among ready nodes pick highest-weight first, then lowest index.
    let mut heap: BinaryHeap<(i32, Reverse<usize>)> = BinaryHeap::new();
    for i in 0..n {
        if indeg[i] == 0 {
            heap.push((slot_weight_i(ctx.node_types[i]), Reverse(i)));
        }
    }

    let mut order: Vec<usize> = Vec::with_capacity(n);
    let mut seen = vec![false; n];

    while let Some((_w, Reverse(u))) = heap.pop() {
        if seen[u] { continue; }
        seen[u] = true;
        order.push(u);

        for &v in &adj[u] {
            indeg[v] = indeg[v].saturating_sub(1);
            if indeg[v] == 0 {
                heap.push((slot_weight_i(ctx.node_types[v]), Reverse(v)));
            }
        }
    }

    // If any nodes remain (cycle(s) besides self-edges), append deterministically.
    if order.len() < n {
        for i in 0..n {
            if !seen[i] {
                order.push(i);
            }
        }
    }

    order
}

fn has_edge(ctx: &GraphPackingCtx, from: usize, to: usize) -> bool {
    for ch in ctx.graph[from].get_outputs() {
        if let Some(&cidx) = ctx.channel_consumers.get(&ch) {
            if cidx == to { return true; }
        }
    }
    false
}

fn neighbors(ctx: &GraphPackingCtx, nid: usize) -> Vec<usize> {
    let mut out = HashSet::new();
    for ch in ctx.graph[nid].get_outputs() {
        if let Some(&cidx) = ctx.channel_consumers.get(&ch) { out.insert(cidx); }
    }
    for ch in ctx.graph[nid].get_inputs() {
        if let Some(&pidx) = ctx.channel_producers.get(&ch) { out.insert(pidx); }
    }
    out.into_iter().collect()
}

fn find_pmu_in_loop_with_meta(ctx: &GraphPackingCtx, meta: usize, packed: &HashSet<usize>) -> Option<usize> {
    for n in neighbors(ctx, meta) {
        if packed.contains(&n) { continue; }
        if ctx.node_types[n] != NodeType::PMU { continue; }
        if has_edge(ctx, meta, n) && has_edge(ctx, n, meta) {
            return Some(n);
        }
    }
    None
}

// ============================================================================
// PACKING ALGORITHM (same core as your pasted version, but fixed)
// ============================================================================

#[derive(Clone)]
struct CandidateGroup {
    template: GroupTemplate,
    #[allow(dead_code)]
    slots: Vec<Option<usize>>,
    nodes_in_slot_order: Vec<usize>,
}

fn deps_ok(ctx: &GraphPackingCtx, node_idx: usize, packed: &HashSet<usize>, in_group: &HashSet<usize>) -> bool {
    ctx.graph[node_idx].get_inputs().iter().all(|ch| {
        match ctx.channel_producers.get(ch) {
            None => true,
            Some(&pidx) => packed.contains(&pidx) || in_group.contains(&pidx),
        }
    })
}

fn frontier_from_group(ctx: &GraphPackingCtx, in_group: &HashSet<usize>, packed: &HashSet<usize>) -> Vec<usize> {
    let mut cand = HashSet::new();
    for &nid in in_group {
        for ch in ctx.graph[nid].get_outputs() {
            if let Some(&cidx) = ctx.channel_consumers.get(&ch) {
                if !packed.contains(&cidx) && !in_group.contains(&cidx) {
                    cand.insert(cidx);
                }
            }
        }
    }
    cand.into_iter().collect()
}

fn order_nodes_by_slots(slots: &[Option<usize>]) -> Vec<usize> {
    let mut out = Vec::new();
    for s in slots {
        if let Some(n) = s { out.push(*n); }
    }
    out
}

fn pick_min_len_template_starting(templates: &[GroupTemplate], want0: NodeType) -> Option<GroupTemplate> {
    templates.iter()
        .filter(|t| t.types.first().copied() == Some(want0))
        .min_by_key(|t| t.types.len())
        .cloned()
}

fn is_bufferize(ctx: &GraphPackingCtx, i: usize) -> bool {
    use crate::hwsim::graph::nodes;
    ctx.graph[i].as_any().downcast_ref::<nodes::Bufferize>().is_some()
}

fn build_group_for_anchor(
    ctx: &GraphPackingCtx,
    templates: &[GroupTemplate],
    anchor: usize,
    packed: &HashSet<usize>,
    max_ports: usize,
) -> Option<CandidateGroup> {
    let anchor_ty = ctx.node_types[anchor];
    let mut best: Option<(f64, CandidateGroup)> = None;

    for tpl in templates.iter().filter(|t| t.types.first().copied() == Some(anchor_ty)) {
        let mut slots: Vec<Option<usize>> = vec![None; tpl.types.len()];
        slots[0] = Some(anchor);

        let mut in_group: HashSet<usize> = HashSet::new();
        in_group.insert(anchor);

        let anchor_context = ctx.graph[anchor].get_meta().context;

        for pos in 1..tpl.types.len() {
            let want = tpl.types[pos];

            let frontier = frontier_from_group(ctx, &in_group, packed);
            let mut cand: Vec<usize> = frontier.into_iter()
                .filter(|&n| ctx.node_types[n] == want)
                .filter(|&n| deps_ok(ctx, n, packed, &in_group))
                .filter(|&n| ctx.graph[n].get_meta().context == anchor_context)
                .collect();

            if cand.is_empty() { continue; }

            // cand.sort_by(|&a, &b| slot_weight(ctx.node_types[b]).partial_cmp(&slot_weight(ctx.node_types[a])).unwrap());
            cand.sort_by(|&a, &b| {
                // Prefer Bufferize first
                let ba = is_bufferize(ctx, a);
                let bb = is_bufferize(ctx, b);
                bb.cmp(&ba)
                    .then_with(|| {
                        slot_weight(ctx.node_types[b])
                            .partial_cmp(&slot_weight(ctx.node_types[a]))
                            .unwrap()
                    })
                    .then_with(|| a.cmp(&b)) // deterministic
            });
            cand.truncate(8);

            let current_nodes = order_nodes_by_slots(&slots);
            let fp0 = footprint_for_pack(ctx, &current_nodes);
            let base_ports = (fp0.in_ports + fp0.out_ports) as i32;

            let mut best_c: Option<(f64, usize)> = None;
            for &c in &cand {
                let mut trial_slots = slots.clone();
                trial_slots[pos] = Some(c);
                let trial_nodes = order_nodes_by_slots(&trial_slots);
                let fp1 = footprint_for_pack(ctx, &trial_nodes);
                if fp1.in_ports > max_ports || fp1.out_ports > max_ports { continue; }

                let delta_ports = (fp1.in_ports + fp1.out_ports) as i32 - base_ports;
                let gain = slot_weight(ctx.node_types[c]);
                let score = gain - 2.0 * (delta_ports as f64);

                if best_c.as_ref().map(|(s, _)| score > *s).unwrap_or(true) {
                    best_c = Some((score, c));
                }
            }

            if let Some((_s, chosen)) = best_c {
                slots[pos] = Some(chosen);
                in_group.insert(chosen);
            }
        }

        let nodes_in_slot_order = order_nodes_by_slots(&slots);
        if nodes_in_slot_order.is_empty() { continue; }
        if !pack_ports_ok(ctx, &nodes_in_slot_order, max_ports) { continue; }

        let used_weight: f64 = nodes_in_slot_order.iter().map(|&n| slot_weight(ctx.node_types[n])).sum();
        let avail_weight: f64 = tpl.types.iter().map(|&t| slot_weight(t)).sum();
        let weighted_util = if avail_weight > 0.0 { used_weight / avail_weight } else { 0.0 };

        let score = weighted_util + 0.05 * (nodes_in_slot_order.len() as f64);
        let cg = CandidateGroup { template: tpl.clone(), slots, nodes_in_slot_order };

        if best.as_ref().map(|(s, _)| score > *s).unwrap_or(true) {
            best = Some((score, cg));
        }
    }

    best.map(|(_, g)| g)
}

pub fn pack_graph_with_templates_ctx(
    ctx: &GraphPackingCtx,
    templates: &[GroupTemplate],
) -> (PackingMetrics, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let max_ports = MAX_PORTS as usize;

    // Sanity: if a node type appears in graph, we need at least one template starting with it.
    // (No defaults are inserted here.)
    let mut starts: HashSet<NodeType> = HashSet::new();
    for t in templates {
        if let Some(&h) = t.types.first() { starts.insert(h); }
    }
    let mut needed: HashSet<NodeType> = HashSet::new();
    for &nt in &ctx.node_types { needed.insert(nt); }
    for nt in needed {
        if !starts.contains(&nt) {
            panic!("template set missing a template that starts with {:?}", nt);
        }
    }

    let mut packed: HashSet<usize> = HashSet::new();
    let mut groups_for_return: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();

    // let mut anchors: Vec<usize> = (0..ctx.graph.len()).collect();
    // // anchors.sort_by(|&a, &b| slot_weight(ctx.node_types[b]).partial_cmp(&slot_weight(ctx.node_types[a])).unwrap());
    // anchors.sort_by(|&a, &b| {
    //     let wa = slot_weight(ctx.node_types[a]);
    //     let wb = slot_weight(ctx.node_types[b]);
    //     wb.partial_cmp(&wa).unwrap()
    //         .then_with(|| a.cmp(&b)) // deterministic tie-break
    // });
    let anchors: Vec<usize> = topo_anchor_order(ctx);

    for &a in &anchors {
        if packed.contains(&a) { continue; }

        let anchor = if ctx.node_types[a] == NodeType::Meta {
            find_pmu_in_loop_with_meta(ctx, a, &packed).unwrap_or(a)
        } else {
            a
        };

        if packed.contains(&anchor) { continue; }

        let group = build_group_for_anchor(ctx, templates, a, &packed, max_ports)
            .unwrap_or_else(|| {
                // Since you guarantee templates exist per type, this should never fail.
                // But if it does, fall back to the *shortest* template of that type and only fill slot0.
                let tpl = pick_min_len_template_starting(templates, ctx.node_types[a])
                    .expect("no template starts with anchor type (should have been caught)");
                CandidateGroup {
                    template: tpl.clone(),
                    slots: vec![Some(a)],
                    nodes_in_slot_order: vec![a],
                }
            });

        for &n in &group.nodes_in_slot_order { packed.insert(n); }
        groups_for_return.push((group.template.name.clone(), group.nodes_in_slot_order.clone(), group.template.types.clone()));
    }

    // Any remaining nodes (should be none) -> pack into shortest template of their type
    for i in 0..ctx.graph.len() {
        if packed.contains(&i) { continue; }
        let tpl = pick_min_len_template_starting(templates, ctx.node_types[i])
            .expect("missing template for node type");
        packed.insert(i);
        groups_for_return.push((tpl.name.clone(), vec![i], tpl.types.clone()));
    }

    // Promote Meta-only groups to PMU_3META_COMPUTE, splitting
    // multi-node chains into one PMU per Meta node.
    let pmu_types = vec![NodeType::PMU, NodeType::Meta, NodeType::Meta, NodeType::Meta, NodeType::ElementWise];
    let mut promoted: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();
    for entry in groups_for_return.drain(..) {
        if entry.2.iter().all(|t| matches!(t, NodeType::Meta)) {
            for nid in entry.1 {
                promoted.push(("PMU_3META_COMPUTE".to_string(), vec![nid], pmu_types.clone()));
            }
        } else {
            promoted.push(entry);
        }
    }
    groups_for_return = promoted;

    // metrics
    let mut groups_by_template: HashMap<String, usize> = HashMap::new();
    let mut utilization_by_template_samples: HashMap<String, Vec<f64>> = HashMap::new();

    let mut node_type_slots_used: HashMap<NodeType, usize> = HashMap::new();
    let mut node_type_slots_available: HashMap<NodeType, usize> = HashMap::new();

    for (tpl_name, node_indices, tpl_types) in &groups_for_return {
        *groups_by_template.entry(tpl_name.clone()).or_insert(0) += 1;

        let used_w: f64 = node_indices.iter().map(|&n| slot_weight(ctx.node_types[n])).sum();
        let avail_w: f64 = tpl_types.iter().map(|&t| slot_weight(t)).sum();
        let util = if avail_w > 0.0 { 100.0 * used_w / avail_w } else { 0.0 };
        utilization_by_template_samples.entry(tpl_name.clone()).or_default().push(util);

        for &t in tpl_types {
            *node_type_slots_available.entry(t).or_insert(0) += 1;
        }
        for &n in node_indices {
            *node_type_slots_used.entry(ctx.node_types[n]).or_insert(0) += 1;
        }
    }

    let utilization_by_template: HashMap<String, f64> = utilization_by_template_samples.into_iter()
        .map(|(k, v)| (k, v.iter().sum::<f64>() / (v.len().max(1) as f64)))
        .collect();

    let node_type_utilization: HashMap<NodeType, f64> = node_type_slots_available.iter()
        .map(|(nt, &avail)| {
            let used = node_type_slots_used.get(nt).copied().unwrap_or(0);
            let util = if avail > 0 { 100.0 * (used as f64) / (avail as f64) } else { 0.0 };
            (*nt, util)
        })
        .collect();

    (
        PackingMetrics {
            total_nodes: ctx.graph.len(),
            packed_nodes: packed.len(),
            num_groups: groups_for_return.len(),
            groups_by_template,
            utilization_by_template,
            node_type_counts: node_type_slots_available,
            packed_node_type_counts: node_type_slots_used,
            node_type_utilization,
        },
        groups_for_return
    )
}

pub fn pack_graph_with_templates(
    graph: &Vec<Box<dyn Node>>,
    templates: &[GroupTemplate],
) -> (PackingMetrics, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let ctx = build_packing_ctx(graph);
    pack_graph_with_templates_ctx(&ctx, templates)
}

pub fn pack_graph_with_best_templates(
    graph: Vec<Box<dyn Node>>,
    templates: &[GroupTemplate],
) -> (Vec<Box<dyn Node>>, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let (_, groups) = pack_graph_with_templates(&graph, templates);
    (graph, groups)
}

// ============================================================================
// FILE I/O FOR RESULTS (unchanged; keep your implementations)
// ============================================================================
// ... keep save_results_to_file/save_results_to_csv/save_detailed_csv/rescore_from_csv as-is ...

/// Keeps interface.
/// Behavior change (per your request):
/// - CSV does NOT need to enumerate a full library.
/// - We load the names it *does* contain, building any missing-by-name templates.
/// - Then we *only* add templates for node types that are present in THIS graph but missing in that name set.
pub fn rescore_and_display(
    graph: Vec<Box<dyn Node>>,
    csv_filename: &str
) -> (Vec<Box<dyn Node>>, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    println!("📂 Reading results from {}...\n", csv_filename);
    let mut results = rescore_from_csv(csv_filename).expect("ERROR REREADING CSV");
    println!("✅ Loaded {} configurations\n", results.len());

    results.sort_by(|a, b| a.1.score().partial_cmp(&b.1.score()).unwrap());

    let _ = save_results_to_file(&results, "sweep_results_rescored.txt");
    let _ = save_results_to_csv(&results, "sweep_results_rescored.csv");
    let _ = save_detailed_csv(&results, "sweep_results_rescored_detailed.csv");

    let (winning_names, _winning_metrics) = &results[0];

    // Build a global name->template map from current generator
    let mut global_map: HashMap<String, GroupTemplate> = HashMap::new();
    for t in generate_all_template_variants() {
        global_map.insert(t.name.clone(), t);
    }

    // Start from the names in CSV: map known ones, build unknown ones.
    let mut selected: Vec<GroupTemplate> = Vec::new();
    for n in winning_names {
        if let Some(t) = global_map.get(n) {
            selected.push(t.clone());
        } else if let Some(t) = build_template_by_name(n) {
            // “build it” if it doesn’t exist
            global_map.insert(t.name.clone(), t.clone());
            selected.push(t);
        } else if n.starts_with("POLICY:") {
            // keep your old policy path (optional)
            let mut lim = TemplateLimits::default();
            for part in n.trim_start_matches("POLICY:").split(',') {
                let mut it = part.split('=');
                let k = it.next().unwrap_or("");
                let v = it.next().unwrap_or("");
                match k {
                    "pmuM" => lim.pmu_meta_max = v.parse().unwrap_or(lim.pmu_meta_max),
                    "pmuC" => lim.pmu_add_compute = v.parse::<u32>().unwrap_or(lim.pmu_add_compute as u32) != 0,
                    "ioM" => lim.io_meta_max = v.parse().unwrap_or(lim.io_meta_max),
                    "cuM" => lim.compute_meta_max = v.parse().unwrap_or(lim.compute_meta_max),
                    "mmPre" => lim.matmul_pre_meta_max = v.parse().unwrap_or(lim.matmul_pre_meta_max),
                    "mmPost" => lim.matmul_post_meta_max = v.parse().unwrap_or(lim.matmul_post_meta_max),
                    "meta" => lim.meta_chain_max = v.parse().unwrap_or(lim.meta_chain_max),
                    _ => {}
                }
            }
            selected = generate_templates_with_limits(lim);
            break;
        } else {
            panic!("CSV references unknown template name '{}', and I don't know how to build it.", n);
        }
    }

    // Ensure coverage *only for node types present in this graph*.
    let graph_nts: HashSet<NodeType> = graph.iter().map(|n| node_to_nodetype(n)).collect();
    let mut have_starts: HashSet<NodeType> = HashSet::new();
    for t in &selected {
        if let Some(&h) = t.types.first() { have_starts.insert(h); }
    }

    for nt in graph_nts {
        if have_starts.contains(&nt) { continue; }

        // Add a minimal-length template starting with nt, chosen from global_map.
        // This does NOT force META_CHAIN_1 if you already had a Meta-start template.
        let mut best: Option<GroupTemplate> = None;
        for t in global_map.values() {
            if t.types.first().copied() == Some(nt) {
                if best.as_ref().map(|b| t.types.len() < b.types.len()).unwrap_or(true) {
                    best = Some(t.clone());
                }
            }
        }
        let best = best.unwrap_or_else(|| panic!("No available template starts with {:?} in global generator", nt));
        have_starts.insert(nt);
        selected.push(best);
    }

    // Now pack using this (possibly small) template set.
    let (nodes, packed_groups) = pack_graph_with_best_templates(graph, &selected);
    (nodes, packed_groups)
}

// ============================================================================
// FILE I/O FOR RESULTS (interfaces preserved)
// ============================================================================

pub fn save_results_to_file(
    results: &[(Vec<String>, PackingMetrics)],
    filename: &str,
) -> std::io::Result<()> {
    use std::fs::File;
    use std::io::Write;

    let mut file = File::create(filename)?;
    writeln!(file, "=== TEMPLATE SWEEP RESULTS ===")?;
    writeln!(file, "Total configurations: {}\n", results.len())?;

    for (rank, (template_names, metrics)) in results.iter().enumerate() {
        writeln!(file, "----------------------------------------")?;
        writeln!(file, "Rank: {}", rank + 1)?;
        writeln!(file, "Score: {:.2}", -metrics.score())?;
        writeln!(file, "Templates: {}", template_names.join(", "))?;
        writeln!(file, "Total Nodes: {}", metrics.total_nodes)?;
        writeln!(file, "Packed Nodes: {}", metrics.packed_nodes)?;
        writeln!(file, "Pack Rate: {:.2}%", 100.0 * metrics.packed_nodes as f64 / metrics.total_nodes.max(1) as f64)?;
        writeln!(file, "Num Groups: {}", metrics.num_groups)?;

        writeln!(file, "\nNode Type Utilization:")?;
        let mut node_types: Vec<_> = metrics.node_type_utilization.iter().collect();
        node_types.sort_by_key(|(nt, _)| format!("{:?}", nt));
        for (node_type, util) in node_types {
            writeln!(file, "  {:?}: {:.2}%", node_type, util)?;
        }

        writeln!(file, "\nTemplate Utilization:")?;
        let mut tpls: Vec<_> = metrics.utilization_by_template.iter().collect();
        tpls.sort_by_key(|(name, _)| name.as_str());
        for (tpl_name, util) in tpls {
            let count = metrics.groups_by_template.get(tpl_name).copied().unwrap_or(0);
            writeln!(file, "  {}: {} groups @ {:.2}%", tpl_name, count, util)?;
        }
        writeln!(file)?;
    }
    Ok(())
}

pub fn save_results_to_csv(
    results: &[(Vec<String>, PackingMetrics)],
    filename: &str,
) -> std::io::Result<()> {
    use std::fs::File;
    use std::io::Write;

    let mut file = File::create(filename)?;
    writeln!(file, "Rank,Score,Templates,TotalNodes,PackedNodes,PackRate,NumGroups,AvgUtilization")?;

    for (rank, (template_names, metrics)) in results.iter().enumerate() {
        let avg_util = if metrics.utilization_by_template.is_empty() {
            0.0
        } else {
            metrics.utilization_by_template.values().sum::<f64>() / metrics.utilization_by_template.len() as f64
        };
        let pack_rate = 100.0 * metrics.packed_nodes as f64 / metrics.total_nodes.max(1) as f64;

        writeln!(
            file,
            "{},{:.2},\"{}\",{},{},{:.2},{},{:.2}",
            rank + 1,
            -metrics.score(),
            template_names.join("|"),
            metrics.total_nodes,
            metrics.packed_nodes,
            pack_rate,
            metrics.num_groups,
            avg_util
        )?;
    }
    Ok(())
}

pub fn save_detailed_csv(
    results: &[(Vec<String>, PackingMetrics)],
    filename: &str,
) -> std::io::Result<()> {
    use std::fs::File;
    use std::io::Write;

    let mut file = File::create(filename)?;

    let mut all_node_types = HashSet::new();
    let mut all_template_names = HashSet::new();
    for (_, metrics) in results {
        all_node_types.extend(metrics.node_type_utilization.keys());
        all_template_names.extend(metrics.groups_by_template.keys().map(|s| s.as_str()));
    }

    let mut node_types: Vec<_> = all_node_types.into_iter().collect();
    node_types.sort_by_key(|nt| format!("{:?}", nt));

    let mut template_names: Vec<_> = all_template_names.into_iter().collect();
    template_names.sort();

    write!(file, "Rank,Score,Templates,TotalNodes,PackedNodes,PackRate,NumGroups")?;
    for node_type in &node_types {
        write!(file, ",{:?}_Util", node_type)?;
    }
    for template_name in &template_names {
        write!(file, ",{}_Count,{}_Util", template_name, template_name)?;
    }
    writeln!(file)?;

    for (rank, (config_templates, metrics)) in results.iter().enumerate() {
        let pack_rate = 100.0 * metrics.packed_nodes as f64 / metrics.total_nodes.max(1) as f64;

        write!(
            file,
            "{},{:.2},\"{}\",{},{},{:.2},{}",
            rank + 1,
            -metrics.score(),
            config_templates.join("|"),
            metrics.total_nodes,
            metrics.packed_nodes,
            pack_rate,
            metrics.num_groups
        )?;

        for node_type in &node_types {
            let util = metrics.node_type_utilization.get(node_type).copied().unwrap_or(0.0);
            write!(file, ",{:.2}", util)?;
        }

        for template_name in &template_names {
            let count = metrics.groups_by_template.get(*template_name).copied().unwrap_or(0);
            let util = metrics.utilization_by_template.get(*template_name).copied().unwrap_or(0.0);
            write!(file, ",{},{:.2}", count, util)?;
        }

        writeln!(file)?;
    }

    Ok(())
}

pub fn rescore_from_csv(csv_filename: &str) -> std::io::Result<Vec<(Vec<String>, PackingMetrics)>> {
    use std::fs::File;
    use std::io::{BufRead, BufReader};

    let file = File::open(csv_filename)?;
    let reader = BufReader::new(file);
    let mut lines = reader.lines();

    let header = lines.next().ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::InvalidData, "Empty CSV file")
    })??;
    let headers: Vec<&str> = header.split(',').collect();

    let node_type_column_map: HashMap<&str, NodeType> = [
        ("PMU_Util", NodeType::PMU),
        ("Meta_Util", NodeType::Meta),
        ("ElementWise_Util", NodeType::ElementWise),
        ("Matmul_Util", NodeType::Matmul),
        ("IO_Util", NodeType::IO),
    ].iter().cloned().collect();

    let mut node_type_util_indices: HashMap<NodeType, usize> = HashMap::new();
    let mut template_util_indices: HashMap<String, usize> = HashMap::new();
    let mut template_count_indices: HashMap<String, usize> = HashMap::new();

    for (i, &h) in headers.iter().enumerate() {
        if let Some(&nt) = node_type_column_map.get(h) {
            node_type_util_indices.insert(nt, i);
        } else if h.ends_with("_Util") && !node_type_column_map.contains_key(h) {
            template_util_indices.insert(h.trim_end_matches("_Util").to_string(), i);
        } else if h.ends_with("_Count") {
            template_count_indices.insert(h.trim_end_matches("_Count").to_string(), i);
        }
    }

    let mut results = Vec::new();

    for line in lines {
        let line = line?;
        let mut fields = Vec::new();
        let mut cur = String::new();
        let mut in_quotes = false;

        for ch in line.chars() {
            match ch {
                '"' => in_quotes = !in_quotes,
                ',' if !in_quotes => {
                    fields.push(cur.clone());
                    cur.clear();
                }
                _ => cur.push(ch),
            }
        }
        fields.push(cur);

        if fields.len() < 7 { continue; }

        let template_names: Vec<String> = fields[2].split('|').map(|s| s.to_string()).collect();
        let total_nodes: usize = fields[3].parse().unwrap_or(0);
        let packed_nodes: usize = fields[4].parse().unwrap_or(0);
        let num_groups: usize = fields[6].parse().unwrap_or(0);

        let mut node_type_utilization = HashMap::new();
        let mut node_type_counts = HashMap::new();

        for (&nt, &idx) in &node_type_util_indices {
            if idx < fields.len() {
                if let Ok(util) = fields[idx].parse::<f64>() {
                    node_type_utilization.insert(nt, util);
                    if util > 0.0 { node_type_counts.insert(nt, 1); }
                }
            }
        }

        let mut utilization_by_template = HashMap::new();
        let mut groups_by_template = HashMap::new();

        for (tpl, &idx) in &template_count_indices {
            if idx < fields.len() {
                if let Ok(count) = fields[idx].parse::<usize>() {
                    if count > 0 { groups_by_template.insert(tpl.clone(), count); }
                }
            }
        }
        for (tpl, &idx) in &template_util_indices {
            if groups_by_template.contains_key(tpl) && idx < fields.len() {
                if let Ok(util) = fields[idx].parse::<f64>() {
                    utilization_by_template.insert(tpl.clone(), util);
                }
            }
        }

        println!("Number of groups generated: {} from total number of nodes {}", num_groups, total_nodes);

        results.push((
            template_names,
            PackingMetrics {
                total_nodes,
                packed_nodes,
                num_groups,
                groups_by_template,
                utilization_by_template,
                node_type_counts,
                packed_node_type_counts: HashMap::new(),
                node_type_utilization,
            }
        ));
    }

    Ok(results)
}