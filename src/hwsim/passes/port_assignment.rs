// port_assignment.rs
// Handles all port assignment logic for packed groups

use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;
use crate::hwsim::graph::nodes::Node;
use crate::hwsim::passes::nodetype::NodeType;

/// Result of port assignment containing all necessary mappings
pub struct PortAssignment {
    /// Maps each channel to its output port number (on the producer side)
    pub ch_to_port: HashMap<ChannelID, u32>,
    
    /// Maps each channel to (destination_group_id, destination_input_port)
    pub ch_to_dst: HashMap<ChannelID, (usize, u32)>,
}

/// Assign ports to all channels in the packed groups
/// 
/// # Arguments
/// * `nodes` - All nodes in the graph
/// * `groups` - List of (name, node_ids, node_types) for each group
/// * `max_ports` - Maximum number of ports available per group (typically 4)
/// 
/// # Returns
/// PortAssignment containing channel->port and channel->destination mappings
pub fn assign_ports(
    nodes: &[Box<dyn Node>],
    groups: &[(String, Vec<usize>, Vec<NodeType>)],
    max_ports: u32,
) -> PortAssignment {
    let mut ch_to_port = HashMap::new();
    let mut ch_to_dst = HashMap::new();
    
    // Step 1: Build node-to-group mapping
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
        for &nid in node_ids {
            node_to_group.insert(nid, gid);
        }
    }
    
    // Step 2: Build ch_to_dst - map every channel to (dest_group_id, dest_input_port)
    // The destination is determined by which group contains the consumer node
    for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
        for &nid in node_ids {
            let node = &nodes[nid];
            for (input_port, ch) in node.get_inputs().iter().enumerate() {
                ch_to_dst.insert(ch.clone(), (gid, input_port as u32));
            }
        }
    }
    
    // Step 3: For each group, categorize edges and assign ports
    for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
        // Build a map from array index to its position in the group
        let idx_to_pos: HashMap<usize, usize> = node_ids.iter()
            .enumerate()
            .map(|(pos, &idx)| (idx, pos))
            .collect();
        
        // Collect all edges from this group
        let mut group_outputs = Vec::new();  // External outputs and back-edges (need group ports)
        let mut internal_edges = Vec::new(); // Internal edges (don't need group ports)
        
        for &nid in node_ids {
            let node = &nodes[nid];
            let producer_pos = idx_to_pos[&nid];
            
            for ch in node.get_outputs() {
                if let Some(&(dest_gid, _dest_port)) = ch_to_dst.get(&ch) {
                    if dest_gid != gid {
                        // External edge - goes to different group
                        group_outputs.push(ch.clone());
                    } else {
                        // Same destination group - need to find the specific consumer node
                        // to determine if it's a back-edge or internal forward edge
                        
                        // Find the consumer node's array index
                        let consumer_idx = nodes.iter()
                            .position(|n| n.get_inputs().contains(&ch));
                        
                        if let Some(cidx) = consumer_idx {
                            // Check if consumer is in this group and get its position
                            if let Some(&consumer_pos) = idx_to_pos.get(&cidx) {
                                if producer_pos > consumer_pos {
                                    // Back-edge: producer comes after consumer in group packing order
                                    group_outputs.push(ch.clone());
                                } else {
                                    // Internal forward edge: producer comes before consumer in group packing order
                                    internal_edges.push(ch.clone());
                                }
                            } else {
                                // Consumer not in this group - shouldn't happen since dest_gid == gid
                                // But treat as group output to be safe
                                group_outputs.push(ch.clone());
                            }
                        }
                    }
                }
            }
        }
        
        // Step 4: Assign group output ports based on destination input port
        // For external edges and back-edges, the output port must match the destination input port
        // (physical routing constraint: port X on source connects to port X on destination)
        // If there's a collision, we reassign BOTH the output port AND the destination input port
        let mut port_to_channel: HashMap<u32, ChannelID> = HashMap::new();
        
        for ch in &group_outputs {
            if let Some(&(dest_gid, original_dest_port)) = ch_to_dst.get(ch) {
                let mut assigned_port = original_dest_port;
                
                // If this port is already used, find an available port
                if port_to_channel.contains_key(&assigned_port) {
                    assigned_port = (0..max_ports)
                        .find(|p| !port_to_channel.contains_key(p))
                        .unwrap_or_else(|| {
                            eprintln!("Group {} port assignment failed:", gid);
                            eprintln!("  Group has {} output channels (external + back-edges)", group_outputs.len());
                            eprintln!("  Current port assignments:");
                            for (port, ch) in &port_to_channel {
                                let dest = ch_to_dst.get(ch);
                                eprintln!("    Port {}: channel {:?} -> {:?}", port, ch, dest);
                            }
                            eprintln!("  Failed to assign channel {:?} -> dest group {}, original port {}", 
                                ch, dest_gid, original_dest_port);
                            panic!("Group {} has more than {} output channels", gid, max_ports)
                        });
                }
                
                if assigned_port >= max_ports {
                    panic!("Group {} channel {:?} assigned to port {} which exceeds MAX_PORTS {}", 
                        gid, ch, assigned_port, max_ports);
                }
                
                port_to_channel.insert(assigned_port, ch.clone());
                ch_to_port.insert(ch.clone(), assigned_port);
                
                // Update ch_to_dst to reflect the actual port assignment
                ch_to_dst.insert(ch.clone(), (dest_gid, assigned_port));
            }
        }
        
        // Step 5: Assign ports for internal edges
        // They can use any port numbers not already used by group outputs
        // Find which ports are already taken by group outputs
        let group_output_ports: HashSet<u32> = group_outputs.iter()
            .filter_map(|ch| ch_to_port.get(ch).copied())
            .collect();
        
        let mut node_used_ports: HashMap<usize, HashSet<u32>> = HashMap::new();
        
        for ch in internal_edges {
            // Find producer node
            let producer_nid = nodes.iter()
                .find(|n| n.get_outputs().contains(&ch))
                .map(|n| n.get_id());
            
            if let Some(prod_nid) = producer_nid {
                let used = node_used_ports.entry(prod_nid).or_insert_with(HashSet::new);
                
                // Find a free port for this node that's not used by group outputs
                let mut assigned_port = None;
                for port in 0..max_ports {
                    if !group_output_ports.contains(&port) && !used.contains(&port) {
                        used.insert(port);
                        assigned_port = Some(port);
                        break;
                    }
                }
                
                if let Some(port) = assigned_port {
                    ch_to_port.insert(ch.clone(), port);
                } else {
                    panic!("Node {} in group {} cannot find available port (group output ports: {:?}, node already used: {:?})", 
                        prod_nid, gid, group_output_ports, used);
                }
            }
        }
    }
    
    PortAssignment {
        ch_to_port,
        ch_to_dst,
    }
}
