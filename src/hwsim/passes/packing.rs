use std::collections::{HashMap, HashSet};

use crate::hwsim::{graph::nodes::Node, passes::nodetype::{NodeType, NodeTypeVisitor}};

// PRELIMINARY DEFINITION OF COMPUTE TYPES
static PMU_GROUP: [NodeType; 2] = [
    NodeType::PMU,
    NodeType::Meta, 
];
static PMU_GROUP_CONNECTIONS : [(isize, isize, isize); 4] = [
    (-1, 0, 4), // 4 connections from IC to PMU
    ( 0, 1, 4), // 4 connections from PMU to Meta
    ( 1, 2, 4), // 4 connections from Meta to IC
    ( 1, 0, 1), // 1 backwards connection inside PMU
];

static IO_GROUP: [NodeType; 1] = [
    NodeType::IO
];
static IO_GROUP_CONNECTIONS : [(isize, isize, isize); 2] = [
    (-1, 0, 4), // 4 Connections into IO block
    (0, 1, 4) // 4 Connections out of IO block
];

static COMPUTE_GROUP: [NodeType; 3] = [
    NodeType::ElementWise,
    NodeType::Meta,
    NodeType::ElementWise,
];
static COMPUTE_GROUP_CONNECTIONS : [(isize, isize, isize); 4] = [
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
static MATMUL_GROUP_CONNECTIONS : [(isize, isize, isize); 7] = [
    (-1, 0, 4), // 4 Connections into Matmul block
    (0, 1, 4),  // 4 Connections from Matmul to Meta
    (1, 2, 4), // 4 Connections from Meta to ElementWise
    (2, 3, 4), // 4 Connections from ElementWise to Meta
    (1, 2, 4), // 4 Connections from Meta to ElementWise
    (2, 3, 4), // 4 Connections from ElementWise to Meta
    (3, 4, 4), // 4 Connections from Meta to Output
];

fn node_to_nodetype(node: &Box<dyn Node>) -> NodeType {
    let mut visitor = NodeTypeVisitor {};
    return node.accept(&mut visitor).downcast_ref::<NodeType>().unwrap().clone();
}

// Scoring function for a given mapping. Lower is better.
fn score_mapping(mapping: Vec<(Vec<Box<dyn Node>>, NodeType)>) -> usize {
    return mapping.len();
}

fn can_pack(nodes: &Vec<Box<dyn Node>>, group: Vec<NodeType>, connections: Vec<(isize, isize, isize)>) -> bool {
    if nodes.len() > group.len() {
        return false;
    }

    // 1. Node type is legal
    for (i, node) in nodes.iter().enumerate() {
        let node_type = node_to_nodetype(node);
        if node_type != group[i] {
            return false;
        }
    }

    // 2. Connections between node types are legal
    let all_inputs = nodes.iter().flat_map(|n| n.get_inputs()).collect::<HashSet<_>>();
    let all_outputs = nodes.iter().flat_map(|n| n.get_outputs()).collect::<HashSet<_>>();
    let external_inputs = all_inputs.difference(&all_outputs).cloned().collect::<HashSet<_>>();
    let external_outputs = all_outputs.difference(&all_inputs).cloned().collect::<HashSet<_>>();

    if (external_inputs.len() as isize) > connections.iter().filter(|(from, to, count)| *from == -1).map(|(_, _, count)| *count).sum::<isize>() {
        return false
    }
    if (external_outputs.len() as isize) > connections.iter().filter(|(from, to, count)| *to == (group.len() as isize)).map(|(_, _, count)| *count).sum::<isize>() {
        return false
    }
    
    // TODO: Find out how many channels feed into and out of the group,
    // and check if wires of the group are exceeded. 

    // for each channelid
    // find coord of input and output
    // 	 if only input: coord(output) = -1
	//   if only output: coord(input) = len(nodes)
    //   if coord(input) > coord(output)
	//       forward_connections[coord(input)..coord(output)] += 1
	//   if coord(input) < coord(output)
	//       backward_connections[coord(input)..coord(output)] += 1

    true
}