use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;
use crate::hwsim::{graph::nodes::Node, passes::nodetype::{NodeType, NodeTypeVisitor}};

const MAX_PORTS: u32 = 4;

// ============================================================================
// TEMPLATE GENERATION
// ============================================================================

#[derive(Clone, Debug)]
pub struct GroupTemplate {
    pub name: String,
    pub types: Vec<NodeType>,
    pub connections: Vec<(isize, isize, isize)>,
}

/// Generate variants of PMU groups with different numbers of Meta nodes
fn generate_pmu_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();

    // PMU with 1-3 Meta nodes
    for num_metas in 1..=3 {
        let mut types = vec![NodeType::PMU];
        types.extend(vec![NodeType::Meta; num_metas]);
        
        let mut connections = vec![(-1, 0, 4)]; // External to PMU
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4)); // To output
        connections.push((1, 0, 1)); // Backward connection
        
        variants.push(GroupTemplate {
            name: format!("PMU_{}META", num_metas),
            types,
            connections,
        });
    }

    // PMU with 1 Meta and compute nodes
    for num_metas in 1..=3 {
        let mut types = vec![NodeType::PMU];
        types.extend(vec![NodeType::Meta; num_metas]);
        // append a compute node after the metas
        types.push(NodeType::ElementWise);

        let mut connections = vec![(-1, 0, 4)]; // External to PMU
        for i in 0..types.len() - 1 {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        // to output
        connections.push(((types.len() - 1) as isize, types.len() as isize, 4));
        // backward connection (PMU -> first meta)
        connections.push((1, 0, 1));

        variants.push(GroupTemplate {
            name: format!("PMU_{}META_COMPUTE", num_metas),
            types,
            connections,
        });
    }
    
    variants
}

/// Generate variants of IO groups
fn generate_io_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    for num_metas in 1..=3 {
        let mut types = vec![NodeType::IO];
        types.extend(vec![NodeType::Meta; num_metas]);
        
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

/// Generate compute group variants (ElementWise -> Meta -> ElementWise patterns)
fn generate_compute_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    // Direct ElementWise to ElementWise (no Meta)
    variants.push(GroupTemplate {
        name: "COMPUTE_DIRECT".to_string(),
        types: vec![NodeType::ElementWise, NodeType::ElementWise],
        connections: vec![
            (-1, 0, 4),
            (0, 1, 4),
            (1, 2, 4),
        ],
    });
    
    // ElementWise -> N Metas -> ElementWise
    for num_metas in 1..=3 {
        let mut types = vec![NodeType::ElementWise];
        types.extend(vec![NodeType::Meta; num_metas]);
        types.push(NodeType::ElementWise);
        
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..=num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push(((num_metas + 1) as isize, (num_metas + 2) as isize, 4));
        
        // Add bypass from first ElementWise to last ElementWise if we have metas
        if num_metas > 0 {
            connections.push((0, (num_metas + 1) as isize, 4));
        }
        
        variants.push(GroupTemplate {
            name: format!("COMPUTE_{}META", num_metas),
            types,
            connections,
        });
    }

    for num_metas in 1..=3 {
        let mut types = vec![NodeType::ElementWise];
        types.extend(vec![NodeType::Meta; num_metas]);
        
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..num_metas {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push((num_metas as isize, (num_metas + 1) as isize, 4)); // To output
        
        variants.push(GroupTemplate {
            name: format!("COMPUTE_{}META_NOEW", num_metas),
            types,
            connections,
        });
    }
    
    variants
}

/// Generate matmul group variants
fn generate_matmul_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    // Matmul -> N Metas -> ElementWise -> M Metas
    for pre_metas in 0..=2 {
        for post_metas in 0..=2 {
            let mut types = vec![NodeType::Matmul];
            types.extend(vec![NodeType::Meta; pre_metas]);
            types.push(NodeType::ElementWise);
            types.extend(vec![NodeType::Meta; post_metas]);
            
            let mut connections = vec![(-1, 0, 4)];
            for i in 0..(types.len() - 1) {
                connections.push((i as isize, (i + 1) as isize, 4));
            }
            connections.push(((types.len() - 1) as isize, types.len() as isize, 4));
            
            variants.push(GroupTemplate {
                name: format!("MATMUL_{}PRE_{}POST", pre_metas, post_metas),
                types,
                connections,
            });
        }
    }
    
    variants
}

/// Generate Meta chain variants
fn generate_meta_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    for num_metas in 1..=3 {
        let types = vec![NodeType::Meta; num_metas];
        
        let mut connections = vec![(-1, 0, 4)];
        for i in 0..(num_metas - 1) {
            connections.push((i as isize, (i + 1) as isize, 4));
        }
        connections.push(((num_metas - 1) as isize, num_metas as isize, 4));
        
        variants.push(GroupTemplate {
            name: format!("META_CHAIN_{}", num_metas),
            types,
            connections,
        });
    }
    
    variants
}

/// Generate partition/broadcast variants
// fn generate_partition_variants() -> Vec<GroupTemplate> {
//     vec![
//         GroupTemplate {
//             name: "PARTITION_BROADCAST".to_string(),
//             types: vec![NodeType::Meta],
//             connections: vec![
//                 (-1, 0, 16),
//                 (0, 1, 16),
//             ],
//         }
//     ]
// }

pub fn generate_all_template_variants() -> Vec<GroupTemplate> {
    let mut all_variants = Vec::new();
    
    all_variants.extend(generate_pmu_variants());
    all_variants.extend(generate_io_variants());
    all_variants.extend(generate_compute_variants());
    all_variants.extend(generate_matmul_variants());
    all_variants.extend(generate_meta_variants());
    // all_variants.extend(generate_partition_variants());
    
    all_variants
}

// ============================================================================
// METRICS AND EVALUATION
// ============================================================================

#[derive(Clone, Debug)]
pub struct ScoreConfig {
    // Area weights (relative). From your LUTs; memory/IO are conservative guesses.
    pub w_scalar: f64,   // ~53.76
    pub w_matmul: f64,   // ~233.06
    pub w_meta: f64,     // ~23.23
    pub w_memory: f64,   // SRAM-dominant → smaller LUT pressure
    pub w_io: f64,

    // Objective weights
    pub a_area_idle: f64,     // area-weighted unused fraction
    pub a_mm_convex: f64,     // extra penalty for idle matmuls
    pub a_mem_convex: f64,    // extra penalty for idle memory
    pub a_groups: f64,        // per-group reconfig cost
    pub a_pack_gap: f64,      // (1 - pack_rate) penalty
    pub a_meta_chain1: f64,   // META_CHAIN_1 spam penalty per group

    // Shape / floors
    pub p_convex: f64,        // convexity exponent (>1)
    pub u_mm_min: f64,        // hard floor on matmul util
    pub u_mem_min: f64,       // hard floor on memory util
    pub hard_penalty: f64,    // big penalty if floors violated
}

impl Default for ScoreConfig {
    fn default() -> Self {
        Self {
            w_scalar: 53.76, w_matmul: 233.06, w_meta: 23.23, w_memory: 80.0, w_io: 20.0,
            a_area_idle: 1.0, a_mm_convex: 2.0, a_mem_convex: 0.6,
            a_groups: 0.25, a_pack_gap: 0.10, a_meta_chain1: 0.05,
            p_convex: 2.0, u_mm_min: 0.60, u_mem_min: 0.50, hard_penalty: 1e6,
        }
    }
}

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

impl PackingMetrics {
    pub fn score(&self) -> f64 {
        self.score_with(&ScoreConfig::default())
    }

    pub fn score_with(&self, c: &ScoreConfig) -> f64 {
        // Helpers
        let f = |nt: NodeType| -> f64 {
            self.node_type_utilization.get(&nt).copied().unwrap_or(0.0).clamp(0.0, 100.0) / 100.0
        };
        let pack_rate = if self.total_nodes > 0 {
            self.packed_nodes as f64 / self.total_nodes as f64
        } else { 0.0 };

        // 1) Area-weighted idle fraction (big blocks dominate)
        let w_sum =
            c.w_scalar + c.w_matmul + c.w_meta + c.w_memory + c.w_io;
        let unused_area =
            c.w_scalar * (1.0 - f(NodeType::ElementWise)) +
            c.w_matmul * (1.0 - f(NodeType::Matmul)) +
            c.w_meta   * (1.0 - f(NodeType::Meta)) +
            c.w_memory * (1.0 - f(NodeType::PMU)) +          // PMU ~ memory unit here
            c.w_io     * (1.0 - f(NodeType::IO));
        let area_idle = if w_sum > 0.0 { unused_area / w_sum } else { 1.0 };

        // 2) Convex "don’t waste matmuls/memory"
        let u_mm  = f(NodeType::Matmul);
        let u_mem = f(NodeType::PMU);
        let mm_idle  = (1.0 - u_mm).powf(c.p_convex);
        let mem_idle = (1.0 - u_mem).powf(c.p_convex);

        // Optional hard floors
        let mut hard = 0.0;
        if u_mm  < c.u_mm_min  { hard += c.hard_penalty; }
        if u_mem < c.u_mem_min { hard += c.hard_penalty; }

        // 3) Reconfig cost (fewer groups better)
        let groups_pen = self.num_groups as f64 * c.a_groups;

        // 4) Penalize META_CHAIN_1 proliferation (lots of tiny metas)
        let meta_chain1 = self.groups_by_template.get("META_CHAIN_1").copied().unwrap_or(0) as f64;
        let meta_chain_pen = meta_chain1 * c.a_meta_chain1;

        // 5) Mild penalty for leaving nodes unpacked
        let pack_gap = (1.0 - pack_rate) * c.a_pack_gap;

        // Final (lower is better)
        hard
        + c.a_area_idle * area_idle
        + c.a_mm_convex * mm_idle
        + c.a_mem_convex * mem_idle
        + groups_pen
        + meta_chain_pen
        + pack_gap
    }
    
    pub fn print_report(&self) {
        println!("\n╔══════════════════════════════════════════════════════════╗");
        println!("║              PACKING METRICS REPORT                      ║");
        println!("╚══════════════════════════════════════════════════════════╝");
        
        println!("\n📊 OVERALL STATISTICS:");
        println!("  Total Nodes:       {}", self.total_nodes);
        println!("  Packed Nodes:      {} ({:.1}%)", 
            self.packed_nodes, 
            100.0 * self.packed_nodes as f64 / self.total_nodes as f64
        );
        println!("  Unpacked Nodes:    {}", self.total_nodes - self.packed_nodes);
        println!("  Total Groups:      {}", self.num_groups);
        
        println!("\n📦 NODE TYPE UTILIZATION:");
        let mut node_types: Vec<_> = self.node_type_counts.iter().collect();
        node_types.sort_by_key(|(_, count)| std::cmp::Reverse(*count));
        
        for (node_type, &total) in node_types {
            let util = self.node_type_utilization.get(node_type).copied().unwrap_or(0.0);
            println!("  {:?} Total: {:4}  Avg Utilization: ({:5.1}%)", 
                node_type, total, util);
        }
        
        println!("\n🎯 GROUPS FORMED:");
        let mut groups: Vec<_> = self.groups_by_template.iter().collect();
        groups.sort_by_key(|(_, count)| std::cmp::Reverse(*count));
        
        for (template_name, &count) in groups {
            let util = self.utilization_by_template.get(template_name).copied().unwrap_or(0.0);
            println!("  {:30} Count: {:3}  Avg Utilization: {:5.1}%", 
                template_name, count, util);
        }
        
        println!("\n🏆 SCORE: {:.2}", -self.score()); // Negate for display
    }
}

// ============================================================================
// MODIFIED PACKING FUNCTION
// ============================================================================

fn node_to_nodetype(node: &Box<dyn Node>) -> NodeType {
    let mut visitor = NodeTypeVisitor {};
    return node.accept(&mut visitor).downcast_ref::<NodeType>().unwrap().clone();
}

// Check if a node is exclusive (Partition, Broadcast, or Reassemble)
// These nodes can only be the LAST node in a group - nothing can follow them
fn is_exclusive_node(node: &Box<dyn Node>) -> bool {
    use crate::hwsim::graph::nodes;
    node.as_any().downcast_ref::<nodes::Partition>().is_some()
        || node.as_any().downcast_ref::<nodes::Broadcast>().is_some()
        || node.as_any().downcast_ref::<nodes::Reassemble>().is_some()
}

pub fn can_pack_with_positions(
    graph: &Vec<Box<dyn Node>>,
    pack: &Vec<(usize, usize)>,
    group_types: &[NodeType],
    group_connections: &[(isize, isize, isize)]
) -> bool {
    if pack.is_empty() {
        return false;
    }
    
    if !pack.iter().any(|(_, pos)| *pos == 0) {
        return false;
    }
    
    for &(node_idx, template_pos) in pack {
        let node = &graph[node_idx];
        let node_type = node_to_nodetype(node);
        if node_type != group_types[template_pos] {
            return false;
        }
    }
    
    let node_refs: Vec<&Box<dyn Node>> = pack.iter().map(|(idx, _)| &graph[*idx]).collect();
    
    if node_refs.len() > group_types.len() {
        return false;
    }

    let all_inputs = node_refs.iter().flat_map(|n| n.get_inputs()).collect::<HashSet<_>>();
    let all_outputs = node_refs.iter().flat_map(|n| n.get_outputs()).collect::<HashSet<_>>();
    let external_inputs = all_inputs.difference(&all_outputs).cloned().collect::<HashSet<_>>();
    let external_outputs = all_outputs.difference(&all_inputs).cloned().collect::<HashSet<_>>();

    if (external_inputs.len() as isize) > group_connections.iter().filter(|(from, _, _)| *from == -1).map(|(_, _, count)| *count).sum::<isize>() {
        return false
    }
    if (external_outputs.len() as isize) > group_connections.iter().filter(|(_, to, _)| *to == group_types.len() as isize).map(|(_, _, count)| *count).sum::<isize>() {
        return false
    }
    
    let mut channel_producers: HashMap<ChannelID, isize> = HashMap::new();
    let mut channel_consumers: HashMap<ChannelID, Vec<isize>> = HashMap::new();
    for (i, node) in node_refs.iter().enumerate() {
        for &input in node.get_inputs().iter() {
            channel_consumers.entry(input).or_default().push(i as isize);
        }
        for &output in node.get_outputs().iter() {
            channel_producers.insert(output, i as isize);
        }
    }

    let mut forward_connections: HashMap<(isize, isize), isize> = HashMap::new();
    let mut backward_connections: HashMap<(isize, isize), isize> = HashMap::new();

    for channel in all_inputs.union(&all_outputs) {
        let producer = channel_producers.get(channel).copied().unwrap_or(-1);
        let consumers = channel_consumers.get(channel).cloned().unwrap_or_else(|| vec![group_types.len() as isize]);

        for &consumer in &consumers {
            if producer < consumer {
                for idx in producer..consumer {
                    *forward_connections.entry((idx, idx + 1)).or_default() += 1;
                }
            } else if producer > consumer {
                *backward_connections.entry((producer, consumer)).or_default() += 1;
            }
        }
    }

    for (&(from, to), &count) in &forward_connections {
        if let Some(&(_, _, allowed)) = group_connections.iter().find(|&&(f, t, _)| f == from && t == to) {
            if count > allowed {
                return false;
            }
        } else {
            return false;
        }
    }
    for (&(from, to), &count) in &backward_connections {
        if let Some(&(_, _, allowed)) = group_connections.iter().find(|&&(f, t, _)| f == from && t == to) {
            if count > allowed {
                return false;
            }
        } else {
            return false;
        }
    }

    true
}

pub fn pack_graph_with_templates(
    graph: &Vec<Box<dyn Node>>,
    templates: &[GroupTemplate],
) -> (PackingMetrics, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let mut packed = HashSet::new();
    let mut groups = Vec::new();
    let mut groups_for_return = Vec::new();
    let mut exclusive_groups: HashSet<usize> = HashSet::new(); // Track groups containing exclusive nodes
    
    // Build dependency maps
    let mut channel_producers: HashMap<ChannelID, usize> = HashMap::new();
    let mut channel_consumers: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    
    for (i, node) in graph.iter().enumerate() {
        for &output in node.get_outputs().iter() {
            channel_producers.insert(output, i);
        }
        for &input in node.get_inputs().iter() {
            channel_consumers.entry(input).or_default().push(i);
        }
    }
    
    // Find special node types from templates
    let mut special_types = HashSet::new();
    for template in templates {
        if let Some(&first_type) = template.types.first() {
            if !matches!(first_type, NodeType::Meta | NodeType::ElementWise) {
                special_types.insert(first_type);
            }
        }
    }
    
    // Find initial candidates, prioritizing exclusive nodes
    let mut candidates = Vec::new();
    let mut exclusive_candidates = Vec::new();
    for (i, node) in graph.iter().enumerate() {
        let is_source = node.get_inputs().iter().all(|input| {
            !channel_producers.contains_key(input)
        });
        
        let node_type = node_to_nodetype(node);
        let is_special = special_types.contains(&node_type);
        let is_exclusive = is_exclusive_node(node);
        
        if is_source || is_special {
            if is_exclusive {
                exclusive_candidates.push(i);
            } else {
                candidates.push(i);
            }
        }
    }
    
    // Process exclusive nodes first
    candidates = exclusive_candidates.into_iter().chain(candidates).collect();
    
    // Main packing loop
    let mut made_progress = true;
    while made_progress {
        made_progress = false;
        
        candidates.sort_by_key(|&idx| {
            graph[idx].get_inputs().iter()
                .filter(|input| {
                    channel_producers.contains_key(input) && 
                    !packed.contains(&channel_producers[input])
                })
                .count()
        });
        
        let mut breaker = false;
        for &start_idx in candidates.clone().iter() {
            if breaker || packed.contains(&start_idx) {
                continue;
            }
            
            for template in templates {
                let start_node_type = node_to_nodetype(&graph[start_idx]);
                
                if start_node_type != template.types[0] {
                    continue;
                }
                
                let mut current_pack: Vec<(usize, usize)> = vec![(start_idx, 0)];
                
                let mut added = true;
                while added {
                    added = false;
                    
                    // Check if pack already contains an exclusive node
                    let has_exclusive = current_pack.iter().any(|(idx, _)| {
                        is_exclusive_node(&graph[*idx])
                    });
                    
                    // Check if pack contains an exclusive node that's not in the last position
                    let has_exclusive_not_at_end = current_pack.iter().any(|(idx, pos)| {
                        is_exclusive_node(&graph[*idx]) && *pos < template.types.len() - 1
                    });
                    
                    // If we have an exclusive node not at the end, or already have one, we can't add more nodes
                    if has_exclusive_not_at_end || has_exclusive {
                        break;
                    }
                    
                    let filled_positions: HashSet<usize> = current_pack.iter()
                        .map(|(_, pos)| *pos)
                        .collect();
                    
                    let current_outputs: HashSet<ChannelID> = current_pack.iter()
                        .flat_map(|&(idx, _)| graph[idx].get_outputs())
                        .collect();
                    
                    for template_pos in 1..template.types.len() {
                        if filled_positions.contains(&template_pos) {
                            continue;
                        }
                        
                        let mut next_candidates = Vec::new();
                        
                        for (i, node) in graph.iter().enumerate() {
                            if packed.contains(&i) || current_pack.iter().any(|(idx, _)| *idx == i) {
                                continue;
                            }
                            
                            // Skip exclusive nodes if pack already has an exclusive node
                            if is_exclusive_node(node) && has_exclusive {
                                continue;
                            }
                            
                            // Exclusive nodes can only go in the last position of the template
                            if is_exclusive_node(node) && template_pos != template.types.len() - 1 {
                                continue;
                            }
                            
                            let is_connected = node.get_inputs().iter()
                                .any(|input| current_outputs.contains(input));
                            
                            let deps_ok = node.get_inputs().iter().all(|input| {
                                !channel_producers.contains_key(input) ||
                                packed.contains(&channel_producers[input]) ||
                                current_pack.iter().any(|(idx, _)| *idx == channel_producers[input])
                            });
                            
                            let node_type = node_to_nodetype(node);
                            
                            if is_connected && node_type == template.types[template_pos] && deps_ok {
                                next_candidates.push(i);
                            }
                        }
                        
                        for candidate_idx in next_candidates {
                            // Don't add the same node twice to the pack (check by node ID, not array index)
                            let candidate_id = graph[candidate_idx].get_id();
                            if current_pack.iter().any(|(idx, _)| graph[*idx].get_id() == candidate_id) {
                                continue;
                            }
                            
                            let mut test_pack = current_pack.clone();
                            test_pack.push((candidate_idx, template_pos));
                            
                            if can_pack_with_positions(&graph, &test_pack, &template.types, &template.connections) {
                                current_pack.push((candidate_idx, template_pos));
                                added = true;
                                break;
                            }
                        }
                        
                        if added {
                            break;
                        }
                    }
                }
                
                if can_pack_with_positions(&graph, &current_pack, &template.types, &template.connections) {
                    let node_indices: Vec<usize> = current_pack.iter().map(|(idx, _)| *idx).collect();
                    
                    for &idx in &node_indices {
                        packed.insert(idx);
                    }
                    
                    // Mark this group if it contains an exclusive node
                    let has_exclusive = node_indices.iter().any(|idx| is_exclusive_node(&graph[*idx]));
                    if has_exclusive {
                        exclusive_groups.insert(groups.len());
                    }
                    
                    groups.push((node_indices.clone(), template.name.clone(), template.types.len(), current_pack.len()));
                    groups_for_return.push((template.name.clone(), node_indices, template.types.clone()));
                    made_progress = true;
                    breaker = true;
                    break;
                }
            }
        }
        
        for (i, node) in graph.iter().enumerate() {
            if packed.contains(&i) || candidates.contains(&i) {
                continue;
            }
            
            let deps_ok = node.get_inputs().iter().all(|input| {
                !channel_producers.contains_key(input) || 
                packed.contains(&channel_producers[input])
            });
            
            if deps_ok {
                // Exclusive nodes go to the front of the candidate list
                if is_exclusive_node(node) {
                    candidates.insert(0, i);
                } else {
                    candidates.push(i);
                }
            }
        }
    }
    
    // Compute metrics
    let mut groups_by_template: HashMap<String, usize> = HashMap::new();
    let mut utilization_by_template: HashMap<String, Vec<f64>> = HashMap::new();

    let mut node_type_slots_used: HashMap<NodeType, usize> = HashMap::new();
    let mut node_type_slots_available: HashMap<NodeType, usize> = HashMap::new();
    
    for (node_indices, template_name, template_size, packed_size) in &groups {
        *groups_by_template.entry(template_name.clone()).or_insert(0) += 1;
        let util = 100.0 * (*packed_size as f64) / (*template_size as f64);
        utilization_by_template.entry(template_name.clone()).or_default().push(util);

        let template = templates.iter().find(|t| &t.name == template_name).unwrap();

        // Count slots available for each NodeType in this template
        for &node_type in &template.types {
            *node_type_slots_available.entry(node_type).or_insert(0) += 1;
        }
        
        // Count slots actually used for each NodeType
        for &node_idx in node_indices {
            let node_type = node_to_nodetype(&graph[node_idx]);
            *node_type_slots_used.entry(node_type).or_insert(0) += 1;
        }
    }
    
    let utilization_averages: HashMap<String, f64> = utilization_by_template
        .into_iter()
        .map(|(name, utils)| {
            let avg = utils.iter().sum::<f64>() / utils.len() as f64;
            (name, avg)
        })
        .collect();

    let node_type_utilization: HashMap<NodeType, f64> = node_type_slots_available
        .iter()
        .map(|(node_type, &available)| {
            let used = node_type_slots_used.get(node_type).copied().unwrap_or(0);
            let util = if available > 0 { 
                100.0 * used as f64 / available as f64 
            } else { 
                0.0 
            };
            (*node_type, util)
        })
        .collect();
    
    // let mut node_type_counts: HashMap<NodeType, usize> = HashMap::new();
    // for node in graph.iter() {
    //     let node_type = node_to_nodetype(node);
    //     *node_type_counts.entry(node_type).or_insert(0) += 1;
    // }
    // let mut packed_node_type_counts: HashMap<NodeType, usize> = HashMap::new();
    
    // for (i, node) in graph.iter().enumerate() {
    //     let node_type = node_to_nodetype(node);
    //     *node_type_counts.entry(node_type).or_insert(0) += 1;
    //     if packed.contains(&i) {
    //         *packed_node_type_counts.entry(node_type).or_insert(0) += 1;
    //     }
    // }
    
    // (PackingMetrics {
    //     total_nodes: graph.len(),
    //     packed_nodes: packed.len(),
    //     num_groups: groups.len(),
    //     groups_by_template,
    //     utilization_by_template: utilization_averages,
    //     node_type_counts,
    //     packed_node_type_counts,
    //     node_type_utilization,
    // }, 
    // groups_for_return)
    let node_type_counts = node_type_slots_available.clone();   // "Total slots"
    let packed_node_type_counts = node_type_slots_used.clone(); // "Used slots"

    // VALIDATION: Check that no group has multiple exclusive nodes
    for (group_idx, (template_name, node_indices, _)) in groups_for_return.iter().enumerate() {
        let exclusive_count = node_indices.iter()
            .filter(|&&idx| is_exclusive_node(&graph[idx]))
            .count();
        if exclusive_count > 1 {
            eprintln!("⚠️  WARNING: Group {} ({}) has {} exclusive nodes: {:?}", 
                group_idx, template_name, exclusive_count, node_indices);
        }
    }

    (
    PackingMetrics {
        total_nodes: graph.len(),
        packed_nodes: packed.len(),
        num_groups: groups.len(),
        groups_by_template,
        utilization_by_template: utilization_averages,
        node_type_counts,                 // now slots, not raw graph nodes
        packed_node_type_counts,          // slots used
        node_type_utilization,            // 100 * used/available per type
    },
    groups_for_return
    )
}

pub fn pack_graph_with_best_templates(
    graph: Vec<Box<dyn Node>>,
    templates: &[GroupTemplate],
) -> (Vec<Box<dyn Node>>, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    let (_, groups) = pack_graph_with_templates(&graph, templates);
    (graph, groups)
}

// ============================================================================
// FILE I/O FOR RESULTS
// ============================================================================

pub fn save_results_to_file(
    results: &[(Vec<String>, PackingMetrics)],
    filename: &str,
) -> std::io::Result<()> {
    use std::fs::File;
    use std::io::Write;
    
    let mut file = File::create(filename)?;
    
    // Write header
    writeln!(file, "=== TEMPLATE SWEEP RESULTS ===")?;
    writeln!(file, "Total configurations: {}\n", results.len())?;
    
    for (rank, (template_names, metrics)) in results.iter().enumerate() {
        writeln!(file, "----------------------------------------")?;
        writeln!(file, "Rank: {}", rank + 1)?;
        writeln!(file, "Score: {:.2}", -metrics.score())?;
        writeln!(file, "Templates: {}", template_names.join(", "))?;
        writeln!(file, "Total Nodes: {}", metrics.total_nodes)?;
        writeln!(file, "Packed Nodes: {}", metrics.packed_nodes)?;
        writeln!(file, "Pack Rate: {:.2}%", 100.0 * metrics.packed_nodes as f64 / metrics.total_nodes as f64)?;
        writeln!(file, "Num Groups: {}", metrics.num_groups)?;
        
        writeln!(file, "\nNode Type Utilization:")?;
        let mut node_types: Vec<_> = metrics.node_type_utilization.iter().collect();
        node_types.sort_by_key(|(nt, _)| format!("{:?}", nt));
        for (node_type, util) in node_types {
            writeln!(file, "  {:?}: {:.2}%", node_type, util)?;
        }
        
        writeln!(file, "\nTemplate Utilization:")?;
        let mut templates: Vec<_> = metrics.utilization_by_template.iter().collect();
        templates.sort_by_key(|(name, _)| name.as_str());
        for (template_name, util) in templates {
            let count = metrics.groups_by_template.get(template_name).copied().unwrap_or(0);
            writeln!(file, "  {}: {} groups @ {:.2}%", template_name, count, util)?;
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
    
    // Write header
    writeln!(file, "Rank,Score,Templates,TotalNodes,PackedNodes,PackRate,NumGroups,AvgUtilization")?;
    
    for (rank, (template_names, metrics)) in results.iter().enumerate() {
        let avg_util = metrics.utilization_by_template.values().sum::<f64>() 
            / metrics.utilization_by_template.len().max(1) as f64;
        let pack_rate = 100.0 * metrics.packed_nodes as f64 / metrics.total_nodes as f64;
        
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
    
    // Collect all unique node types and template names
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
    
    // Write header
    write!(file, "Rank,Score,Templates,TotalNodes,PackedNodes,PackRate,NumGroups")?;
    for node_type in &node_types {
        write!(file, ",{:?}_Util", node_type)?;
    }
    for template_name in &template_names {
        write!(file, ",{}_Count,{}_Util", template_name, template_name)?;
    }
    writeln!(file)?;
    
    // Write data rows
    for (rank, (config_templates, metrics)) in results.iter().enumerate() {
        let pack_rate = 100.0 * metrics.packed_nodes as f64 / metrics.total_nodes as f64;
        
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
        
        // Node type utilizations
        for node_type in &node_types {
            let util = metrics.node_type_utilization.get(node_type).copied().unwrap_or(0.0);
            write!(file, ",{:.2}", util)?;
        }
        
        // Template counts and utilizations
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
    
    // Parse header
    let header = lines.next().ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::InvalidData, "Empty CSV file")
    })??;
    
    let headers: Vec<&str> = header.split(',').collect();
    println!("CSV has {} columns", headers.len());
    
    // NodeType columns (exact names)
    let node_type_column_map: HashMap<&str, NodeType> = [
        ("PMU_Util", NodeType::PMU),
        ("Meta_Util", NodeType::Meta),
        ("ElementWise_Util", NodeType::ElementWise),
        ("Matmul_Util", NodeType::Matmul),
        ("IO_Util", NodeType::IO),
    ].iter().cloned().collect();
    
    // Find template utilization column indices
    let mut node_type_util_indices: HashMap<NodeType, usize> = HashMap::new();
    let mut template_util_indices: HashMap<String, usize> = HashMap::new();
    let mut template_count_indices: HashMap<String, usize> = HashMap::new();
    
    for (i, &header_name) in headers.iter().enumerate() {
        if let Some(&node_type) = node_type_column_map.get(header_name) {
            node_type_util_indices.insert(node_type, i);
            println!("Found NodeType util column: {:?} at index {}", node_type, i);
        } else if header_name.ends_with("_Util") && !node_type_column_map.contains_key(header_name) {
            let template_name = header_name.trim_end_matches("_Util").to_string();
            template_util_indices.insert(template_name.clone(), i);
            println!("Found template util column: {} at index {}", template_name, i);
        } else if header_name.ends_with("_Count") {
            let template_name = header_name.trim_end_matches("_Count").to_string();
            template_count_indices.insert(template_name.clone(), i);
            println!("Found template count column: {} at index {}", template_name, i);
        }
    }
    
    println!("Found {} template util columns and {} count columns", 
             template_util_indices.len(), template_count_indices.len());
    
    let mut results = Vec::new();
    
    // Parse data rows
    for (line_num, line) in lines.enumerate() {
        let line = line?;
        
        // Simple CSV parser: split by comma but handle quoted fields
        let mut fields = Vec::new();
        let mut current_field = String::new();
        let mut in_quotes = false;
        
        for ch in line.chars() {
            match ch {
                '"' => in_quotes = !in_quotes,
                ',' if !in_quotes => {
                    fields.push(current_field.clone());
                    current_field.clear();
                }
                _ => current_field.push(ch),
            }
        }
        fields.push(current_field);
        
        if fields.len() < 7 {
            continue;
        }
        
        // Parse basic fields
        let template_names: Vec<String> = fields[2].split('|').map(|s| s.to_string()).collect();
        let total_nodes: usize = fields[3].parse().unwrap_or(0);
        let packed_nodes: usize = fields[4].parse().unwrap_or(0);
        let num_groups: usize = fields[6].parse().unwrap_or(0);

        let mut node_type_utilization = HashMap::new();
        let mut node_type_counts = HashMap::new();

        for (&node_type, &idx) in &node_type_util_indices {
            if idx < fields.len() {
                if let Ok(util) = fields[idx].parse::<f64>() {
                    node_type_utilization.insert(node_type, util);
                    // We don't have actual counts in CSV, so just mark as 1 if utilized
                    if util > 0.0 {
                        node_type_counts.insert(node_type, 1);
                    }
                }
            }
        }
        
        // Parse template utilizations
        let mut utilization_by_template = HashMap::new();
        let mut groups_by_template = HashMap::new();
        
        // First pass: get counts
        for (template_name, &idx) in &template_count_indices {
            if idx < fields.len() {
                if let Ok(count) = fields[idx].parse::<usize>() {
                    if count > 0 {
                        groups_by_template.insert(template_name.clone(), count);
                    }
                }
            }
        }
        
        // Second pass: only add utilizations for templates that were actually used
        for (template_name, &idx) in &template_util_indices {
            if groups_by_template.contains_key(template_name) && idx < fields.len() {
                if let Ok(util) = fields[idx].parse::<f64>() {
                    utilization_by_template.insert(template_name.clone(), util);
                    if line_num == 0 {
                        println!("  {} util = {} (count > 0)", template_name, util);
                    }
                }
            }
        }

        if line_num == 0 {
            println!("First row: {} templates with {} utilization entries", 
                     template_names.len(), utilization_by_template.len());
        }
        
        let metrics = PackingMetrics {
            total_nodes,
            packed_nodes,
            num_groups,
            groups_by_template,
            utilization_by_template,
            node_type_counts,
            packed_node_type_counts: HashMap::new(),
            node_type_utilization,
        };
        
        results.push((template_names, metrics));
    }
    
    println!("Parsed {} configurations", results.len());
    Ok(results)
}

pub fn rescore_and_display(graph: Vec<Box<dyn Node>>, csv_filename: &str) -> (Vec<Box<dyn Node>>, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    println!("📂 Reading results from {}...\n", csv_filename);
    
    let mut results = rescore_from_csv(csv_filename).expect("ERROR REREADING CSV");
    
    println!("✅ Loaded {} configurations\n", results.len());
    println!("🔄 Re-scoring with current score function...\n");
    
    // Re-sort by new scores
    results.sort_by(|a, b| a.1.score().partial_cmp(&b.1.score()).unwrap());
    
    // Save new results
    println!("💾 Saving re-scored results...\n");
    
    match save_results_to_file(&results, "sweep_results_rescored.txt") {
        Ok(_) => println!("✅ Saved to sweep_results_rescored.txt"),
        Err(e) => eprintln!("❌ Failed to save: {}", e),
    }
    
    match save_results_to_csv(&results, "sweep_results_rescored.csv") {
        Ok(_) => println!("✅ Saved to sweep_results_rescored.csv"),
        Err(e) => eprintln!("❌ Failed to save: {}", e),
    }
    
    match save_detailed_csv(&results, "sweep_results_rescored_detailed.csv") {
        Ok(_) => println!("✅ Saved to sweep_results_rescored_detailed.csv"),
        Err(e) => eprintln!("❌ Failed to save: {}", e),
    }
    
    println!("\n🏆 TOP 10 CONFIGURATIONS (with new scoring):\n");
    
    for (rank, (template_names, metrics)) in results.iter().take(10).enumerate() {
        println!("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
        println!("Rank #{}: Score = {:.2}", rank + 1, -metrics.score());
        println!("Templates: {}", template_names.join(", "));
        println!("Total Nodes: {} | Packed: {} ({:.1}%) | Groups: {}", 
            metrics.total_nodes,
            metrics.packed_nodes,
            100.0 * metrics.packed_nodes as f64 / metrics.total_nodes as f64,
            metrics.num_groups
        );
        
        let avg_util = metrics.utilization_by_template.values().sum::<f64>() 
            / metrics.utilization_by_template.len().max(1) as f64;
        println!("Avg Template Utilization: {:.1}%", avg_util);
        metrics.print_report();
        println!();
    }

    let (winning_template_names, _winning_metrics) = &results[0];
    let all_variants = generate_all_template_variants();
    
    let winning_templates: Vec<GroupTemplate> = winning_template_names
        .iter()
        .map(|name| {
            all_variants.iter()
                .find(|t| &t.name == name)
                .expect(&format!("Template {} not found", name))
                .clone()
        })
        .collect();

    let (nodes, mut packed_groups) = pack_graph_with_best_templates(graph, &winning_templates);

    use std::collections::HashSet;
    let used: HashSet<String> = packed_groups.iter().map(|(n, _, _)| n.clone()).collect();
    for tpl in &winning_templates {
        if !used.contains(&tpl.name) {
            // empty group = template selected but not instantiated
            // packed_groups.push((tpl.name.clone(), Vec::<usize>::new(), tpl.types.clone()));
        }
    }

    (nodes, packed_groups)
}


// ============================================================================
// TEMPLATE SWEEP
// ============================================================================

pub fn sweep_template_combinations(graph: &Vec<Box<dyn Node>>) -> Vec<(Vec<String>, PackingMetrics)> {
    let all_variants = generate_all_template_variants();
    
    println!("Generated {} template variants", all_variants.len());
    println!("Running template sweep...\n");
    
    // Strategy 1: Try all single template types
    let mut results = Vec::new();
    
    // Group variants by category
    let mut by_category: HashMap<&str, Vec<&GroupTemplate>> = HashMap::new();
    for variant in &all_variants {
        let category = variant.name.split('_').next().unwrap_or("UNKNOWN");
        by_category.entry(category).or_default().push(variant);
    }
    
    // Try each category combination
    for pmu in by_category.get("PMU").unwrap_or(&vec![]) {
        for io in by_category.get("IO").unwrap_or(&vec![]) {
            for compute in by_category.get("COMPUTE").unwrap_or(&vec![]) {
                for matmul in by_category.get("MATMUL").unwrap_or(&vec![]) {
                    for meta in by_category.get("META").unwrap_or(&vec![]) {
                        let templates = vec![
                            (*pmu).clone(),
                            (*io).clone(),
                            (*compute).clone(),
                            (*matmul).clone(),
                            (*meta).clone(),
                            // all_variants.iter().find(|t| t.name == "PARTITION_BROADCAST").unwrap().clone(),
                        ];
                        
                        let (metrics, _) = pack_graph_with_templates(graph, &templates);
                        let names: Vec<String> = templates.iter().map(|t| t.name.clone()).collect();
                        results.push((names, metrics));
                    }
                    println!("Meta variants done");
                }
                println!("Matmul variants done");
            }
            println!("Compute variants done");
        }
        println!("IO variants done");
    }
    println!("PMU variants done");
    
    results.sort_by(|a, b| a.1.score().partial_cmp(&b.1.score()).unwrap());
    
    results
}

pub fn run_template_sweep(graph: Vec<Box<dyn Node>>) -> (Vec<Box<dyn Node>>, Vec<(String, Vec<usize>, Vec<NodeType>)>) {
    println!("🔍 Starting Template Configuration Sweep...\n");
    
    let results = sweep_template_combinations(&graph);

    println!("\n💾 Saving results to files...\n");
    
    // ACTUALLY CALL THE SAVE FUNCTIONS HERE
    match save_results_to_file(&results, "packing_sweep_results.txt") {
        Ok(_) => println!("✅ Saved detailed results to packing_sweep_results.txt"),
        Err(e) => eprintln!("❌ Failed to save results to file: {}", e),
    }
    
    match save_results_to_csv(&results, "packing_sweep_results.csv") {
        Ok(_) => println!("✅ Saved summary CSV to packing_sweep_results.csv"),
        Err(e) => eprintln!("❌ Failed to save CSV: {}", e),
    }

    match save_detailed_csv(&results, "packing_sweep_results_detailed.csv") {
        Ok(_) => println!("✅ Saved detailed CSV to packing_sweep_results_detailed.csv"),
        Err(e) => eprintln!("❌ Failed to save detailed CSV: {}", e),
    }
    
    
    println!("\n🏆 TOP 10 CONFIGURATIONS:\n");
    
    for (rank, (template_names, metrics)) in results.iter().take(10).enumerate() {
        println!("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
        println!("Rank #{}: Score = {:.2}", rank + 1, -metrics.score());
        println!("Templates: {}", template_names.join(", "));
        metrics.print_report();
        println!();
    }

    let (winning_template_names, winning_metrics) = &results[0];
    println!("\n🎯 Using winning configuration to pack graph:");
    println!("   Templates: {}", winning_template_names.join(", "));
    println!("   Score: {:.2}\n", -winning_metrics.score());

    // Reconstruct the winning templates
    let all_variants = generate_all_template_variants();
    let winning_templates: Vec<GroupTemplate> = winning_template_names
        .iter()
        .map(|name| {
            all_variants.iter()
                .find(|t| &t.name == name)
                .expect(&format!("Template {} not found", name))
                .clone()
        })
        .collect();
    
    // Pack the graph with the winning templates
    let (nodes, mut packed_groups) = pack_graph_with_best_templates(graph, &winning_templates);

    use std::collections::HashSet;
    let used: HashSet<String> = packed_groups.iter().map(|(n, _, _)| n.clone()).collect();
    for tpl in &winning_templates {
        if !used.contains(&tpl.name) {
            // empty group = template selected but not instantiated
            packed_groups.push((tpl.name.clone(), Vec::<usize>::new(), tpl.types.clone()));
        }
    }

    (nodes, packed_groups)
}