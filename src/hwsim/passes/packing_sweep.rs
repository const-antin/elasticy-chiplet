use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;
use crate::hwsim::{graph::nodes::Node, passes::nodetype::{NodeType, NodeTypeVisitor}};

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
    
    variants
}

/// Generate matmul group variants
fn generate_matmul_variants() -> Vec<GroupTemplate> {
    let mut variants = Vec::new();
    
    // Matmul -> N Metas -> ElementWise -> M Metas
    for pre_metas in 1..=2 {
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
fn generate_partition_variants() -> Vec<GroupTemplate> {
    vec![
        GroupTemplate {
            name: "PARTITION_BROADCAST".to_string(),
            types: vec![NodeType::Meta],
            connections: vec![
                (-1, 0, 16),
                (0, 1, 16),
            ],
        }
    ]
}

pub fn generate_all_template_variants() -> Vec<GroupTemplate> {
    let mut all_variants = Vec::new();
    
    all_variants.extend(generate_pmu_variants());
    all_variants.extend(generate_io_variants());
    all_variants.extend(generate_compute_variants());
    all_variants.extend(generate_matmul_variants());
    all_variants.extend(generate_meta_variants());
    all_variants.extend(generate_partition_variants());
    
    all_variants
}

// ============================================================================
// METRICS AND EVALUATION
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

impl PackingMetrics {
    pub fn score(&self) -> f64 {
        // Lower is better: prioritize packing more nodes, then fewer groups
        let pack_rate = self.packed_nodes as f64 / self.total_nodes as f64;
        let avg_utilization = self.utilization_by_template.values().sum::<f64>() 
            / self.utilization_by_template.len().max(1) as f64;
        
        // Score: maximize pack_rate and utilization, minimize groups
        // Negate because lower is better
        -(pack_rate * 100.0 + avg_utilization * 10.0 - self.num_groups as f64 * 0.1)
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
) -> PackingMetrics {
    let mut packed = HashSet::new();
    let mut groups = Vec::new();
    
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
    
    // Find initial candidates
    let mut candidates = Vec::new();
    for (i, node) in graph.iter().enumerate() {
        let is_source = node.get_inputs().iter().all(|input| {
            !channel_producers.contains_key(input)
        });
        
        let node_type = node_to_nodetype(node);
        let is_special = special_types.contains(&node_type);
        
        if is_source || is_special {
            candidates.push(i);
        }
    }
    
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
                    groups.push((node_indices, template.name.clone(), template.types.len(), current_pack.len()));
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
                candidates.push(i);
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
    
    let mut node_type_counts: HashMap<NodeType, usize> = HashMap::new();
    for node in graph.iter() {
        let node_type = node_to_nodetype(node);
        *node_type_counts.entry(node_type).or_insert(0) += 1;
    }
    let mut packed_node_type_counts: HashMap<NodeType, usize> = HashMap::new();
    
    for (i, node) in graph.iter().enumerate() {
        let node_type = node_to_nodetype(node);
        *node_type_counts.entry(node_type).or_insert(0) += 1;
        if packed.contains(&i) {
            *packed_node_type_counts.entry(node_type).or_insert(0) += 1;
        }
    }
    
    PackingMetrics {
        total_nodes: graph.len(),
        packed_nodes: packed.len(),
        num_groups: groups.len(),
        groups_by_template,
        utilization_by_template: utilization_averages,
        node_type_counts,
        packed_node_type_counts,
        node_type_utilization,
    }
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
                            all_variants.iter().find(|t| t.name == "PARTITION_BROADCAST").unwrap().clone(),
                        ];
                        
                        let metrics = pack_graph_with_templates(graph, &templates);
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

pub fn run_template_sweep(graph: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
    println!("🔍 Starting Template Configuration Sweep...\n");
    
    let results = sweep_template_combinations(&graph);
    
    println!("\n🏆 TOP 10 CONFIGURATIONS:\n");
    
    for (rank, (template_names, metrics)) in results.iter().take(10).enumerate() {
        println!("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
        println!("Rank #{}: Score = {:.2}", rank + 1, -metrics.score());
        println!("Templates: {}", template_names.join(", "));
        metrics.print_report();
        println!();
    }

    graph
}