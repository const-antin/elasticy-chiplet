use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::hwsim::{graph::nodes::Node, passes::nodetype::{NodeType, NodeTypeVisitor}};

// PRELIMINARY DEFINITION OF COMPUTE TYPES
pub static PARTITION_OR_BROADCAST_GROUP: [NodeType; 1] = [
    NodeType::Meta,
];

pub static PARTITION_OR_BROADCAST_GROUP_CONNECTIONS : [(isize, isize, isize); 2] = [
    (-1, 0, 16), // 16 Connections into Meta block
    (0, 1, 16), // 16 Connections from Meta to Output
];

pub static META_GROUP: [NodeType; 3] = [
    NodeType::Meta,
    NodeType::Meta,
    NodeType::Meta,
];

pub static META_GROUP_CONNECTIONS : [(isize, isize, isize); 5] = [
    (-1, 0, 4), // 4 Connections into Meta block
    (0, 1, 4), // 4 Connections from Meta to Meta
    (1, 2, 4), // 4 Connections from Meta to Meta
    (2, 3, 4), // 4 Connections from Meta to Meta
    (3, 4, 4), // 4 Connections from Meta to Output
];

pub static PMU_GROUP: [NodeType; 3] = [
    NodeType::PMU,
    NodeType::Meta, 
    NodeType::Meta, 
    // NodeType::Meta, 
    // NodeType::Meta, 
];

// Connections are (from, to, count), where -1 means external input or output
pub static PMU_GROUP_CONNECTIONS : [(isize, isize, isize); 5] = [
    (-1, 0, 4), // 4 connections from IC to PMU
    ( 0, 1, 4), // 4 connections from PMU to Meta
    ( 1, 2, 4), // 4 connections from PMU to Meta
    ( 2, 3, 4), // 4 connections from PMU to Meta
    // ( 3, 4, 4), // 4 connections from PMU to Meta
    // ( 4, 5, 4), // 4 connections from Meta to IC
    ( 1, 0, 1), // 1 backwards connection inside PMU
];

static IO_GROUP: [NodeType; 3] = [
    NodeType::IO,
    NodeType::Meta,
    NodeType::Meta,
];
static IO_GROUP_CONNECTIONS : [(isize, isize, isize); 4] = [
    (-1, 0, 4), // 4 Connections into IO block
    (0, 1, 4), // 4 Connections from IO to Meta
    (1, 2, 4), // 4 Connections from Meta to Meta
    (2, 3, 4), // 4 Connections from Meta to Output
];

static COMPUTE_GROUP: [NodeType; 3] = [
    NodeType::ElementWise,
    NodeType::Meta,
    NodeType::ElementWise,
];
static COMPUTE_GROUP_CONNECTIONS : [(isize, isize, isize); 5] = [
    (-1, 0, 4), // 4 Connections into ElementWise block
    (0, 1, 4), // 4 Connections from ElementWise to Meta
    (0, 2, 4), // 4 Connections from ElementWise to ElementWise
    (1, 2, 4), // 4 Connections from Meta to ElementWise
    (2, 3, 4), // 4 Connections from ElementWise to Output
];

static MATMUL_GROUP: [NodeType; 4] = [
    NodeType::Matmul,
    NodeType::Meta,
    NodeType::ElementWise,
    NodeType::Meta,
];
static MATMUL_GROUP_CONNECTIONS : [(isize, isize, isize); 5] = [
    (-1, 0, 4), // 4 Connections into Matmul block
    (0, 1, 4),  // 4 Connections from Matmul to Meta
    (1, 2, 4), // 4 Connections from Meta to ElementWise
    (2, 3, 4), // 4 Connections from ElementWise to Meta
    (3, 4, 4), // 4 Connections from Meta to Output
];

fn node_to_nodetype(node: &Box<dyn Node>) -> NodeType {
    let mut visitor = NodeTypeVisitor {};
    return node.accept(&mut visitor).downcast_ref::<NodeType>().unwrap().clone();
}

// Scoring function for a given mapping. Lower is better.
// fn score_mapping(mapping: Vec<(Vec<Box<dyn Node>>, NodeType)>) -> usize {
//     return mapping.len();
// }

// Helper function to check if a pack is valid (moved outside to avoid borrow issues)
pub fn can_pack_with_positions(
    graph: &Vec<Box<dyn Node>>,
    pack: &Vec<(usize, usize)>,
    group_types: &[NodeType],
    group_connections: &[(isize, isize, isize)]
) -> bool {
    use dam::channel::ChannelID;

    if pack.is_empty() {
        return false;
    }
    
    // Position 0 must be filled
    if !pack.iter().any(|(_, pos)| *pos == 0) {
        return false;
    }
    
    // Check node types match their template positions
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

    // Check connections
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

pub fn pack_graph(graph: Vec<Box<dyn Node>>) -> (Vec<Box<dyn Node>>, Vec<(Vec<usize>, Vec<NodeType>)>) {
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
    
    // Find initial candidates: source nodes + special types
    let mut candidates = Vec::new();
    for (i, node) in graph.iter().enumerate() {
        let is_source = node.get_inputs().iter().all(|input| {
            !channel_producers.contains_key(input)
        });
        
        let node_type = node_to_nodetype(node);
        let is_special = matches!(node_type, NodeType::PMU | NodeType::Matmul | NodeType::IO);
        
        if is_source || is_special {
            candidates.push(i);
        }
    }
    
    // Group templates to try
    let group_templates = vec![
        (&PMU_GROUP[..], &PMU_GROUP_CONNECTIONS[..]),
        (&IO_GROUP[..], &IO_GROUP_CONNECTIONS[..]),
        (&COMPUTE_GROUP[..], &COMPUTE_GROUP_CONNECTIONS[..]),
        (&MATMUL_GROUP[..], &MATMUL_GROUP_CONNECTIONS[..]),
        (&META_GROUP[..], &META_GROUP_CONNECTIONS[..]),
        (&PARTITION_OR_BROADCAST_GROUP[..], &PARTITION_OR_BROADCAST_GROUP_CONNECTIONS[..]),
    ];
    
    // Main packing loop
    let mut made_progress = true;
    while made_progress {
        made_progress = false;
        
        // Sort candidates by topological order (fewer unpacked dependencies first)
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
            
            // Try each group template
            for &(group_types, group_connections) in &group_templates {
                let start_node_type = node_to_nodetype(&graph[start_idx]);
                
                // Skip if start node doesn't match first node in group
                if start_node_type != group_types[0] {
                    continue;
                } 
                
                // Greedy packing: start with seed node at position 0
                let mut current_pack: Vec<(usize, usize)> = vec![(start_idx, 0)];
                
                // Try to add more nodes
                let mut added = true;
                while added {
                    added = false;
                    
                    // Find which template positions are already filled
                    let filled_positions: HashSet<usize> = current_pack.iter()
                        .map(|(_, pos)| *pos)
                        .collect();
                    
                    // Collect all outputs from current pack
                    let current_outputs: HashSet<ChannelID> = current_pack.iter()
                        .flat_map(|&(idx, _)| graph[idx].get_outputs())
                        .collect();
                    
                    // Try to fill any unfilled template position (starting from position 1)
                    for template_pos in 1..group_types.len() {
                        if filled_positions.contains(&template_pos) {
                            continue;
                        }
                        
                        // Build list of candidates for this position
                        let mut next_candidates = Vec::new();
                        
                        for (i, node) in graph.iter().enumerate() {
                            if packed.contains(&i) || current_pack.iter().any(|(idx, _)| *idx == i) {
                                continue;
                            }
                            
                            // Check if this node is connected to current pack
                            let is_connected = node.get_inputs().iter()
                                .any(|input| current_outputs.contains(input));
                            
                            // Check if all dependencies are satisfied
                            let deps_ok = node.get_inputs().iter().all(|input| {
                                !channel_producers.contains_key(input) ||
                                packed.contains(&channel_producers[input]) ||
                                current_pack.iter().any(|(idx, _)| *idx == channel_producers[input])
                            });
                            
                            let node_type = node_to_nodetype(node);
                            
                            // Must be: connected AND right type AND dependencies satisfied
                            if is_connected && node_type == group_types[template_pos] && deps_ok {
                                next_candidates.push(i);
                            }
                        }
                        
                        // Try each candidate
                        for candidate_idx in next_candidates {
                            let mut test_pack = current_pack.clone();
                            test_pack.push((candidate_idx, template_pos));
                            
                            if can_pack_with_positions(&graph, &test_pack, group_types, group_connections) {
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
                
                // Check if the pack is valid and mark as packed
                if can_pack_with_positions(&graph, &current_pack, group_types, group_connections) {
                    // Extract just the node indices for storage
                    let node_indices: Vec<usize> = current_pack.iter().map(|(idx, _)| *idx).collect();
                    
                    println!("Formed group with nodes {:?} of types {:?}", node_indices, group_types);
                    for &idx in &node_indices {
                        packed.insert(idx);
                    }
                    groups.push((node_indices, group_types.to_vec()));
                    made_progress = true;
                    breaker = true;
                    break;
                }
            }
        }
        
        // Update candidates: add nodes whose dependencies are now satisfied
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
    
    println!("Packed {} of {} nodes into {} groups", packed.len(), graph.len(), groups.len());
    
    // Analyze unpacked nodes
    println!("\n=== Analyzing Unpacked Nodes ===");
    let unpacked: Vec<usize> = (0..graph.len()).filter(|i| !packed.contains(i)).collect();

    // Count node types in unpacked nodes
    let mut unpacked_type_counts: HashMap<NodeType, Vec<usize>> = HashMap::new();
    for &idx in &unpacked {
        let node_type = node_to_nodetype(&graph[idx]);
        unpacked_type_counts.entry(node_type).or_default().push(idx);
    }

    println!("Unpacked node types:");
    for (node_type, indices) in unpacked_type_counts.iter() {
        println!("  {:?}: {} nodes (e.g., {:?})", node_type, indices.len(), &indices[..indices.len().min(5)]);
    }
    
    (graph, groups)
}
