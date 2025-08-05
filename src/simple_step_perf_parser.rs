use std::collections::HashMap;

use crate::proto_driver::proto_headers::step_perf_ir_proto::{ProgramGraph, self as step_perf_ir_proto};
use crate::hwsim::graph::nodes::{next_id, Accum, AddressReader, AddressWriter, Broadcast, Bufferize, DynOffChipLoad, Flatten, Map, Partition, Promote, Reassemble, RepeatStatic, Reshape, RetileStreamify, SelectGen, Streamify};
use crate::hwsim::graph::function::{BaseOp, TypelessFunction, ValueType};
use crate::hwsim::scalar::Scalar;
use dam::channel::ChannelID;
use prost::Message;

pub fn parse_to_nodes_graph(program_graph: &ProgramGraph) -> Vec<Box<dyn crate::hwsim::graph::nodes::Node>> {
    let mut nodes: Vec<Box<dyn crate::hwsim::graph::nodes::Node>> = Vec::new();
    
    let mut input_channels: std::collections::HashMap<u32, Vec<ChannelID>> = std::collections::HashMap::new();
    let mut output_channels: std::collections::HashMap<u32, Vec<ChannelID>> = std::collections::HashMap::new();
    
    macro_rules! get_or_create_input {
        ($id:expr) => {
            if !input_channels.contains_key(&$id) || input_channels.get(&$id).unwrap().is_empty() {
                let cid = ChannelID::new();
                output_channels.entry($id).or_insert(Vec::new()).push(cid);
                cid
            } else {
                input_channels.get_mut(&$id).unwrap().pop().unwrap()
            }
        };
    }

    macro_rules! get_or_create_output {
        ($id:expr) => {
            if !output_channels.contains_key(&$id) || output_channels.get(&$id).unwrap().is_empty() {
                let cid = ChannelID::new();
                input_channels.entry($id).or_insert(Vec::new()).push(cid);
                cid
            } else {
                output_channels.get_mut(&$id).unwrap().pop().unwrap()
            }
        };
    }

    // First pass: create all channels based on operation IDs
    for operation in program_graph.operators.iter() {
        match &operation.op_type {
            Some(step_perf_ir_proto::operation::OpType::Unarymap(unary)) => {
                // Input channel
                let input = get_or_create_input!(unary.input_id);
                // Output channel
                let output = get_or_create_output!(operation.id);

                let func = match unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Silu(silu) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Silu(
                                BaseOp::Variable(0, ValueType::Float)
                            ), vec![])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    _ => {
                        panic!("Unsupported unary operation: {:?}", unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap());
                    }
                };
                
                nodes.push(Box::new(Map::new(
                    vec![input],
                    output,
                    func
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Binarymap(binary)) => {
                // Input channels
                let input_1 = get_or_create_input!(binary.input_id1);
                let input_2 = get_or_create_input!(binary.input_id2);
                // Output channel
                let output = get_or_create_output!(operation.id);

                let func = match binary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Matmul(matmul) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Matmul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![])],
                            n_inputs: 2,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Mul(mul) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Mul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![])],
                            n_inputs: 2,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Add(add) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Add(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![])],
                            n_inputs: 2,
                            n_outputs: 1,
                        }
                    },
                    _ => {
                        panic!("Unsupported binary operation: {:?}", binary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap());
                    }
                };
                
                nodes.push(Box::new(Map::new(
                    vec![input_1, input_2],
                    output,
                    func
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Broadcast(broadcast)) => {
                let input_channel = get_or_create_input!(broadcast.input_id);
                let output_channels = (0..broadcast.num_consumers).map(
                    |_| {
                        get_or_create_output!(operation.id)
                    }
                ).collect::<Vec<_>>();

                nodes.push(Box::new(Broadcast::new(
                    input_channel,
                    output_channels
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Flatten(flatten)) => {
                // Input channel
                let input_channel = get_or_create_input!(flatten.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a Flatten node
                nodes.push(Box::new(Flatten::new(
                    input_channel,
                    output_channel,
                    vec![flatten.min_rank as usize, flatten.max_rank as usize]
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Reshape(reshape)) => {
                // Input channel
                let input_channel = get_or_create_input!(reshape.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a Reshape node
                nodes.push(Box::new(Reshape::new(
                    input_channel,
                    output_channel,
                    vec![reshape.split_dim as usize],
                    vec![reshape.chunk_size as usize],
                    None
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Accum(accum)) => {
                // Input channel
                let input_channel = get_or_create_input!(accum.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create an Accum node
                let func = match accum.func.as_ref().unwrap().accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::accum_func::AccumFn::Add(add) => {
                                        TypelessFunction {
                                            operations: vec![(crate::hwsim::graph::function::Operation::Add(
                                                BaseOp::Variable(0, ValueType::Float),
                                                BaseOp::Variable(1, ValueType::Float)
                                            ), vec![0])],
                                            n_inputs: 1,
                                            n_outputs: 1,
                                        }
                                    },
                    step_perf_ir_proto::accum_func::AccumFn::Matmul(matmul) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Matmul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![0])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::accum_func::AccumFn::Mul(mul) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Mul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![0])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::accum_func::AccumFn::RetileCol(retile_col) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::RetileCol(
                                BaseOp::Variable(0, ValueType::Float)
                            ), vec![0])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::accum_func::AccumFn::RetileRow(retile_row) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::RetileRow(
                                BaseOp::Variable(0, ValueType::Float)
                            ), vec![0])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    _ => {
                        panic!("Unsupported accum operation: {:?}", accum.func.as_ref().unwrap().accum_fn.as_ref().unwrap());
                    }
                };
                
                nodes.push(Box::new(Accum::new(
                    vec![input_channel],
                    output_channel,
                    func,
                    accum.rank as usize,
                    Scalar::FP32(0.0)
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Promote(promote)) => {
                // Input channel
                let input_channel = get_or_create_input!(promote.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a Promote node
                nodes.push(Box::new(Promote::new(
                    input_channel,
                    output_channel,
                    promote.promote_rank as usize
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Bufferize(bufferize)) => {
                // Input channel
                let input_channel = get_or_create_input!(bufferize.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a Bufferize node
                nodes.push(Box::new(Bufferize::new(
                    input_channel,
                    output_channel,
                    bufferize.rank as usize
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::RepeatStatic(repeat)) => {
                // Input channel
                let input_channel = get_or_create_input!(repeat.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a RepeatStatic node
                nodes.push(Box::new(RepeatStatic::new(
                    input_channel,
                    repeat.repeat_factor as usize,
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::OffChipLoad(load)) => {
                // Output channel (load produces output)
                let output_channel = get_or_create_output!(operation.id);

                // Create an AddressReader node for OffChipLoad
                nodes.push(Box::new(AddressReader::new_with_tile_size(
                    ChannelID::new(), // Dummy input (load doesn't have input)
                    vec![output_channel],
                    [load.tile_row as usize, load.tile_col as usize] // TODO: Could be wrong way around.
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::OffChipStore(store)) => {
                // Input channel (store consumes input)
                let input_channel = get_or_create_input!(store.input_id);

                // Create an AddressWriter node for OffChipStore
                nodes.push(Box::new(AddressWriter::new(
                    vec![input_channel],
                    ChannelID::new() // Dummy output (store doesn't have output)
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::BinarymapAccum(accum)) => {
                // Input channels
                let input_channel1 = get_or_create_input!(accum.input_id1);
                let input_channel2 = get_or_create_input!(accum.input_id2);
                // Output channel
                let intermediate_channel = ChannelID::new();
                let output_channel = get_or_create_output!(operation.id);

                let map_func = match accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::map_accum_func::MapAccumFn::Matmul(matmul) => {
                        // fine 
                    },
                    _ => {
                        panic!("Unsupported map accum operation: {:?}", accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap());
                    }
                };

                nodes.push(Box::new(Map::new(
                    vec![input_channel1, input_channel2],
                    intermediate_channel,
                    TypelessFunction {
                        operations: vec![(crate::hwsim::graph::function::Operation::Matmul(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float)
                        ), vec![])],
                        n_inputs: 2,
                        n_outputs: 1,
                    }
                )));

                // Create an Accum node for BinarymapAccum
                let func = TypelessFunction {
                    operations: vec![(crate::hwsim::graph::function::Operation::Add(
                        crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float),
                        crate::hwsim::graph::function::BaseOp::Variable(1, crate::hwsim::graph::function::ValueType::Float)
                    ), vec![])],
                    n_inputs: 1,
                    n_outputs: 1,
                };
                
                nodes.push(Box::new(Accum::new(
                    vec![intermediate_channel],
                    output_channel,
                    func,
                    accum.rank as usize,
                    Scalar::FP32(0.0)
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::FlatPartition(partition)) => {
                // Input channel
                let input_channel = get_or_create_input!(partition.input_id);
                let sel_channel = get_or_create_input!(partition.control_id);
                // Output channel
                let output_channels = (0..partition.num_consumers).map(
                    |_| {
                        get_or_create_output!(operation.id)
                    }
                ).collect::<Vec<_>>();

                // Create a Partition node
                nodes.push(Box::new(Partition::new(
                    input_channel,
                    sel_channel,
                    output_channels,
                    partition.partition_rank as usize
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::FlatReassemble(reassemble)) => {
                // Input channels (use first input from list)
                let input_channels = reassemble.input_id_list.iter().map(|id| get_or_create_input!(*id)).collect::<Vec<_>>();
                let select_channel = get_or_create_input!(reassemble.control_id);
                let output_channel = get_or_create_output!(operation.id);

                // Create a Reassemble node for FlatReassemble
                nodes.push(Box::new(Reassemble::new(
                    input_channels,
                    select_channel,
                    output_channel,
                    reassemble.reassemble_rank as usize
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Streamify(streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(streamify.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a Streamify node
                nodes.push(Box::new(Streamify::new(
                    input_channel,
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::DynStreamify(dyn_streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(dyn_streamify.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a Streamify node
                nodes.push(Box::new(Streamify::new(
                    input_channel,
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::PrinterContext(printer)) => {
                // Input channel
                let input_channel = get_or_create_input!(printer.input_id);

                // Create a simple Map node for PrinterContext (just pass through)
                let func = TypelessFunction {
                    operations: vec![(crate::hwsim::graph::function::Operation::Add(
                        crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float),
                        crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float)
                    ), vec![])],
                    n_inputs: 1,
                    n_outputs: 1,
                };
                // TODO: tf? 
                nodes.push(Box::new(Map::new(
                    vec![input_channel],
                    ChannelID::new(), // Dummy output
                    func
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::ConsumerContext(consumer)) => {
                let input_channel = get_or_create_input!(consumer.input_id);
            
                // Create a simple Map node for ConsumerContext (just pass through)
                let func = TypelessFunction {
                    operations: vec![(crate::hwsim::graph::function::Operation::Add(
                        crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float),
                        crate::hwsim::graph::function::BaseOp::Variable(0, crate::hwsim::graph::function::ValueType::Float)
                    ), vec![])],
                    n_inputs: 1,
                    n_outputs: 1,
                };
                
                nodes.push(Box::new(Map::new(
                    vec![input_channel],
                    ChannelID::new(), // Dummy output
                    func
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::SelectGen(select_gen)) => {
                // SelectGen doesn't have input_id, skip for now
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a SelectGen node
                nodes.push(Box::new(SelectGen::new(
                    ChannelID::new(),
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::DynOffChipLoad(dyn_load)) => {
                // Output channel
                let input_channel = get_or_create_input!(dyn_load.ref_id);
                let output_channel = get_or_create_output!(operation.id);

                // Create an AddressReader node for DynOffChipLoad
                nodes.push(Box::new(DynOffChipLoad::new_with_tile_size(
                    input_channel,
                    output_channel,
                    next_id(),
                    [dyn_load.tile_row as usize, dyn_load.tile_col as usize]
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::RetileStreamify(retile_streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(retile_streamify.input_id);
                // Output channel
                let output_channel = get_or_create_output!(operation.id);

                // Create a Streamify node
                nodes.push(Box::new(RetileStreamify::new(
                    input_channel,
                    output_channel,
                    retile_streamify.split_row,
                    retile_streamify.filter_mask
                )))
            }
            _ => {
                panic!("Unsupported operation type: {:?}", operation.op_type);
            }
        }
    }
    
    nodes
}

#[cfg(test)]
mod test {
    use std::fs;

    use crate::hwsim::passes::determine_tile_size::DetermineTileSize;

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

        // Parse to nodes graph
        let mut nodes= parse_to_nodes_graph(&program_graph);
        println!("✓ Successfully parsed to {} nodes", nodes.len());

        let determine_tile_size = DetermineTileSize::determine_tile_size(&mut nodes);
        println!("✓ Successfully determined tile size: {:?}", determine_tile_size);
        
        // Print some node details
        for (i, node) in nodes.iter().enumerate().take(5) {
            println!("  Node {}: {:?}", i, node);
        }
        
        // Generate dot graph
        use crate::hwsim::dot::graph_dot::DotGenerator;
        let mut dot_gen = DotGenerator::new(false);
        dot_gen.generate_dot_graph(&nodes, None);
        let dot_content = dot_gen.to_string();
        
        // Write dot file
        match fs::write("moe_graph.dot", dot_content) {
            Ok(_) => println!("✓ Successfully wrote moe_graph.dot"),
            Err(e) => eprintln!("✗ Failed to write moe_graph.dot: {}", e),
        }
        
        println!("✅ Parser test completed successfully!");
    }
} 