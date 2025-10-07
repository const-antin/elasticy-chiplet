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
    (0, 1, 4), // 4 Connections into ElementWise block
    (1, 2, 4), // 4 Connections from ElementWise to Meta
    (2, 3, 4), // 4 Connections from Meta to ElementWise
    (3, 4, 4), // 4 Connections from ElementWise to Output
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
pub fn can_pack(
    graph: &Vec<Box<dyn Node>>,
    indices: &Vec<usize>,
    group_types: &[NodeType],
    group_connections: &[(isize, isize, isize)]
) -> bool {
    use dam::channel::ChannelID;
    
    let node_refs: Vec<&Box<dyn Node>> = indices.iter().map(|&i| &graph[i]).collect();
    
    if node_refs.len() > group_types.len() {
        return false;
    }

    // Check node types
    for (i, node) in node_refs.iter().enumerate() {
        let node_type = node_to_nodetype(node);
        if node_type != group_types[i] {
            return false;
        }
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

pub fn pack_graph(graph: Vec<Box<dyn Node>>) -> Vec<(Vec<usize>, Vec<NodeType>)> {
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
                    // println!("Skipping node {}: expected {:?}, found {:?}", start_idx, group_types[0], start_node_type);
                    continue;
                } 
                println!("Starting pack with node {:?} of type {:?}", start_idx, start_node_type);
                
                // Greedy packing: start with seed node and try to grow
                let mut current_pack = vec![start_idx];
                
                // Try to add more nodes
                let mut added = true;
                println!("Current pack len: {:?}, group_types.len(): {:?}", current_pack.len(), group_types.len());
                while added && current_pack.len() < group_types.len() {
                    added = false;
                    
                    // Build list of candidates to add next 
                    let mut next_candidates = Vec::new();
                    for (i, node) in graph.iter().enumerate() {
                        if packed.contains(&i) || current_pack.contains(&i) {
                            continue;
                        }
                        
                        let deps_ok = node.get_inputs().iter().all(|input| {
                            !channel_producers.contains_key(input) || 
                            packed.contains(&channel_producers[input]) ||
                            current_pack.contains(&channel_producers[input])
                        });
                        
                        let node_type = node_to_nodetype(node);
                        if node_type == group_types[current_pack.len()] && deps_ok {
                            next_candidates.push(i);
                        }
                    }
                    
                    // SECOND PASS: If no candidates with satisfied deps, try ALL matching nodes
                    if next_candidates.is_empty() {
                        println!("  No candidates with satisfied deps, trying all matching nodes");
                        for (i, node) in graph.iter().enumerate() {
                            if packed.contains(&i) || current_pack.contains(&i) {
                                continue;
                            }
                            
                            let node_type = node_to_nodetype(node);
                            if node_type == group_types[current_pack.len()] {
                                next_candidates.push(i);
                            }
                        }
                    }
                    
                    // Try each candidate
                    for candidate_idx in next_candidates {
                        let mut test_pack = current_pack.clone();
                        test_pack.push(candidate_idx);
                        
                        if can_pack(&graph, &test_pack, group_types, group_connections) {
                            println!("Adding node {} to current pack", candidate_idx);
                            current_pack.push(candidate_idx);
                            added = true;
                            break;
                        }
                    }
                }
                
                // Check if the pack is valid and mark as packed
                if can_pack(&graph, &current_pack, group_types, group_connections) {
                    println!("Formed group with nodes {:?} of types {:?}", current_pack, group_types);
                    for &idx in &current_pack {
                        packed.insert(idx);
                    }
                    groups.push((current_pack.clone(), group_types.to_vec()));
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
    
    // Report unpacked nodes
    let unpacked: Vec<usize> = (0..graph.len()).filter(|i| !packed.contains(i)).collect();
    if !unpacked.is_empty() {
        println!("Warning: {} nodes could not be packed: {:?}", unpacked.len(), unpacked);
    }
    
    // Print group summary
    for (i, (indices, types)) in groups.iter().enumerate() {
        println!("Group {}: {:?} with {} nodes", i, types, indices.len());
    }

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

    // Check if unpacked nodes are candidates
    let mut unpacked_candidates = 0;
    for &idx in &unpacked {
        if candidates.contains(&idx) {
            unpacked_candidates += 1;
        }
    }
    println!("\nUnpacked nodes in candidates list: {}", unpacked_candidates);

    // Sample some unpacked nodes to see why they can't pack
    println!("\nSample unpacked nodes analysis:");
    for &idx in unpacked.iter().take(5) {
        let node_type = node_to_nodetype(&graph[idx]);
        let node = &graph[idx];
        let inputs = node.get_inputs();
        let outputs = node.get_outputs();
        
        // Check dependencies
        let unsatisfied_deps: Vec<_> = inputs.iter()
            .filter(|input| {
                channel_producers.contains_key(input) && 
                !packed.contains(&channel_producers[input])
            })
            .collect();
        
        println!("  Node {}: type={:?}, inputs={}, outputs={}, unsatisfied_deps={}", 
                idx, node_type, inputs.len(), outputs.len(), unsatisfied_deps.len());
        
        if !unsatisfied_deps.is_empty() {
            println!("    → Has unpacked dependencies, not a candidate");
        } else if !candidates.contains(&idx) {
            println!("    → Dependencies satisfied but not in candidates (should be added!)");
        } else {
            println!("    → Is a candidate but failed to pack with any template");
        }
    }
    
    groups
}