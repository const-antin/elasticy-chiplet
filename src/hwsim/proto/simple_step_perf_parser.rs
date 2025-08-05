use std::fs;
use prost::Message;
use crate::proto_driver::proto_headers::step_perf_ir_proto::ProgramGraph;
use crate::hwsim::graph::nodes::{Map, Broadcast, Flatten, Reshape, Accum, Promote, Bufferize, RepeatStatic, next_id};
use crate::hwsim::graph::function::TypelessFunction;
use crate::hwsim::scalar::Scalar;
use dam::channel::ChannelID;

pub fn parse_to_nodes_graph(program_graph: ProgramGraph) -> Vec<Box<dyn crate::hwsim::graph::nodes::Node>> {
    let mut nodes: Vec<Box<dyn crate::hwsim::graph::nodes::Node>> = Vec::new();
    let mut channel_counter = 0;
    
    for operation in program_graph.operators {
        if let Some(node) = build_simple_node(&operation, &mut channel_counter) {
            nodes.push(node);
        }
    }
    
    nodes
}

fn build_simple_node(
    operation: &step_perf_ir_proto::Operation,
    channel_counter: &mut usize,
) -> Option<Box<dyn crate::hwsim::graph::nodes::Node>> {
    let input_channel = ChannelID::new();
    let output_channel = ChannelID::new();
    *channel_counter += 2;
    
    match &operation.op_type {
        Some(step_perf_ir_proto::operation::OpType::Unarymap(_)) => {
            // Create a simple Map node for unary operations
            let func = TypelessFunction {
                operations: vec![(crate::hwsim::graph::function::Operation::Add(
                    crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float),
                    crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float)
                ), vec![])],
                n_inputs: 1,
                n_outputs: 1,
            };
            
            Some(Box::new(Map::new(
                vec![input_channel],
                output_channel,
                func
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::Binarymap(_)) => {
            // Create a Map node for binary operations
            let func = TypelessFunction {
                operations: vec![(crate::hwsim::graph::function::Operation::Add(
                    crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float),
                    crate::hwsim::graph::function::BaseOp::Variable(1, crate::hwsim::graph::function::ValueType::Float)
                ), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            };
            
            Some(Box::new(Map::new(
                vec![input_channel, ChannelID::new()],
                output_channel,
                func
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::Broadcast(_)) => {
            // Create a Broadcast node
            Some(Box::new(Broadcast::new(
                input_channel,
                vec![output_channel, ChannelID::new()]
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::Flatten(flatten)) => {
            // Create a Flatten node
            Some(Box::new(Flatten::new(
                input_channel,
                output_channel,
                vec![flatten.min_rank as usize, flatten.max_rank as usize]
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::Reshape(reshape)) => {
            // Create a Reshape node
            Some(Box::new(Reshape::new(
                input_channel,
                output_channel,
                vec![reshape.split_dim as usize],
                vec![reshape.chunk_size as usize],
                None
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::Accum(accum)) => {
            // Create an Accum node
            let func = TypelessFunction {
                operations: vec![(crate::hwsim::graph::function::Operation::Add(
                    crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float),
                    crate::hwsim::graph::function::BaseOp::Variable(1, crate::hwsim::graph::function::ValueType::Float)
                ), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            };
            
            Some(Box::new(Accum::new(
                vec![input_channel],
                output_channel,
                func,
                accum.rank as usize,
                Scalar::Float(0.0)
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::Promote(promote)) => {
            // Create a Promote node
            Some(Box::new(Promote::new(
                input_channel,
                output_channel,
                promote.promote_rank as usize
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::Bufferize(bufferize)) => {
            // Create a Bufferize node
            Some(Box::new(Bufferize::new(
                input_channel,
                output_channel,
                bufferize.rank as usize
            )))
        }
        Some(step_perf_ir_proto::operation::OpType::RepeatStatic(repeat)) => {
            // Create a RepeatStatic node
            Some(Box::new(RepeatStatic::new(
                input_channel,
                repeat.repeat_factor as usize,
                output_channel
            )))
        }
        _ => None, // Skip unsupported operations
    }
}

#[cfg(test)]
mod test {
    use super::*;
    
    #[test]
    fn test_simple_moe_graph_parser() {
        println!("Testing simple parser with test_moe_graph.pb...");
        
        // Read the protobuf file
        let file_contents = match fs::read("test_moe_graph.pb") {
            Ok(contents) => {
                println!("✓ Successfully read test_moe_graph.pb ({} bytes)", contents.len());
                contents
            }
            Err(e) => {
                eprintln!("✗ Failed to read test_moe_graph.pb: {}", e);
                return;
            }
        };

        // Try to decode the protobuf
        let program_graph = match ProgramGraph::decode(file_contents.as_slice()) {
            Ok(graph) => {
                println!("✓ Successfully decoded protobuf");
                println!("  - Program name: '{}'", graph.name);
                println!("  - Number of operators: {}", graph.operators.len());
                graph
            }
            Err(e) => {
                eprintln!("✗ Failed to decode protobuf: {}", e);
                return;
            }
        };

        // Parse to nodes.rs graph
        let nodes = parse_to_nodes_graph(program_graph);
        println!("✓ Successfully built {} nodes.rs nodes", nodes.len());
        
        // Print each node
        for (i, node) in nodes.iter().enumerate() {
            println!("  Node {}: {:?}", i + 1, node);
        }
    }
} 