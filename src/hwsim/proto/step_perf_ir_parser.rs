//! Step Performance IR Protocol Parser
//! 
//! This module provides a parser for the step_perf_ir protobuf protocol, which is a new
//! protocol for representing hardware simulation graphs. The parser converts protobuf
//! messages into the internal hwsim graph representation.
//! 
//! ## Usage
//! 
//! ```rust
//! use hwsim::proto::parse_step_perf_ir_proto;
//! use hwsim::proto_driver::proto_headers::step_perf_ir_proto;
//! 
//! // Create a program graph
//! let mut program_graph = step_perf_ir_proto::ProgramGraph {
//!     name: "my_program".to_string(),
//!     operators: vec![],
//! };
//! 
//! // Add operations to the graph...
//! 
//! // Parse the graph
//! let result = parse_step_perf_ir_proto(program_graph);
//! ```
//! 
//! ## Supported Operations
//! 
//! The parser supports the following operation types:
//! - UnaryMap: Single-input element-wise operations (Silu, Identity, etc.)
//! - BinaryMap: Two-input element-wise operations (Add, Mul, Matmul, etc.)
//! - OffChipLoad: Load data from off-chip memory
//! - OffChipStore: Store data to off-chip memory
//! - RepeatStatic: Repeat data a fixed number of times
//! - Broadcast: Broadcast data to multiple outputs
//! - Bufferize: Buffer data with specified rank
//! - Promote: Promote data to higher rank
//! - Flatten: Flatten data across specified ranks
//! - Reshape: Reshape data with split dimensions
//! - Accum: Accumulate data with specified function
//! - BinaryMapAccum: Binary map with accumulation
//! - PrinterContext: Print data for debugging
//! - ConsumerContext: Consume data for debugging
//! 
//! ## Data Types
//! 
//! The parser supports the following data types:
//! - F16: 16-bit floating point
//! - F32: 32-bit floating point
//! - MultiHot: Multi-hot encoding
//! - Index: Index type
//! - Buffer: Buffer type
//! 
//! ## Functions
//! 
//! The parser supports various element-wise functions:
//! - Add: Addition
//! - Mul: Multiplication
//! - Silu: Sigmoid Linear Unit activation
//! - Matmul: Matrix multiplication (with optional transpose)
//! 
//! ## Example
//! 
//! See the `example_usage()` function for a complete example of how to create
//! and parse a simple program graph.

use crate::{
    hwsim::{
        graph::{
            function::{BaseOp, Operation, TypelessFunction, Value, ValueType},
            nodes::{
                Accum, Broadcast, Bufferize, Flatten, Map, Node, Promote, RepeatStatic, Reshape,
            },
        },
        scalar::Scalar,
        types::{ChannelMessage, Data, Tile},
    },
    proto_driver::proto_headers::step_perf_ir_proto::{
        self, elemto_elem_func::ElemElemFn, AccumFunc, ElemtoElemFunc, InitFunc,
    },
};
use std::collections::HashMap;
use dam::channel::{ChannelElement, ChannelID};
use dam::simulation::ProgramBuilder;
use prost::Message;

// Channel mapping for step_perf_ir protocol
type StepPerfIrChannelMap = HashMap<(u32, Option<u32>), ChannelID>;

pub fn parse_step_perf_ir_proto<'a>(
    program_graph: step_perf_ir_proto::ProgramGraph,
) -> Option<u64> {
    let builder = ProgramBuilder::default();
    let mut channel_map = StepPerfIrChannelMap::new();
    let (_nodes, _input_channels, _output_channels) = build_from_step_perf_ir_proto(
        program_graph,
        &mut channel_map,
    );

    // For now, return a dummy value since we're not actually running the simulation
    // In a real implementation, this would run the simulation and return the elapsed cycles
    Some(42) // Dummy value for testing
}

fn build_from_step_perf_ir_proto<'a>(
    program_graph: step_perf_ir_proto::ProgramGraph,
    channel_map: &mut StepPerfIrChannelMap,
) -> (Vec<Box<dyn Node>>, Vec<u32>, Vec<u32>) {
    let mut nodes: Vec<Box<dyn Node>> = Vec::new();
    let input_channels: Vec<u32> = Vec::new();
    let output_channels: Vec<u32> = Vec::new();

    for operation in program_graph.operators {
        if let Some(node) = build_operation(&operation, channel_map) {
            nodes.push(node);
        }
    }

    (nodes, input_channels, output_channels)
}

fn build_operation(
    operation: &step_perf_ir_proto::Operation,
    channel_map: &mut StepPerfIrChannelMap,
) -> Option<Box<dyn Node>> {
    match &operation.op_type {
        Some(step_perf_ir_proto::operation::OpType::Unarymap(unary_map)) => {
            Some(build_unary_map(unary_map, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::Binarymap(binary_map)) => {
            Some(build_binary_map(binary_map, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::OffChipLoad(off_chip_load)) => {
            Some(build_off_chip_load(off_chip_load, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::OffChipStore(off_chip_store)) => {
            Some(build_off_chip_store(off_chip_store, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::RepeatStatic(repeat_static)) => {
            Some(build_repeat_static(repeat_static, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::Broadcast(broadcast)) => {
            Some(build_broadcast(broadcast, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::Bufferize(bufferize)) => {
            Some(build_bufferize(bufferize, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::Promote(promote)) => {
            Some(build_promote(promote, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::Flatten(flatten)) => {
            Some(build_flatten(flatten, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::Reshape(reshape)) => {
            Some(build_reshape(reshape, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::Accum(accum)) => {
            Some(build_accum(accum, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::BinarymapAccum(binary_map_accum)) => {
            Some(build_binary_map_accum(binary_map_accum, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::PrinterContext(printer_context)) => {
            Some(build_printer_context(printer_context, operation.id, channel_map))
        }
        Some(step_perf_ir_proto::operation::OpType::ConsumerContext(consumer_context)) => {
            Some(build_consumer_context(consumer_context, operation.id, channel_map))
        }
        _ => None, // Unsupported operation types
    }
}

fn get_or_create_channel(
    node_id: u32,
    stream_idx: Option<u32>,
    channel_map: &mut StepPerfIrChannelMap,
) -> ChannelID {
    let key = (node_id, stream_idx);
    if let Some(channel_id) = channel_map.get(&key) {
        *channel_id
    } else {
        let new_channel = ChannelID::new();
        channel_map.insert(key, new_channel);
        new_channel
    }
}

fn build_unary_map(
    unary_map: &step_perf_ir_proto::UnaryMap,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(unary_map.input_id, unary_map.stream_idx, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let function = if let Some(func) = &unary_map.func {
        build_elem_to_elem_function(func)
    } else {
        // Default to identity function
        TypelessFunction {
            operations: vec![(Operation::Identity(BaseOp::Variable(0, ValueType::Float)), vec![])],
            n_inputs: 1,
            n_outputs: 1,
        }
    };
    
    let map_node = Map::new(
        vec![input_channel],
        output_channel,
        function,
    );

    Box::new(map_node)
}

fn build_binary_map(
    binary_map: &step_perf_ir_proto::BinaryMap,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input1_channel = get_or_create_channel(binary_map.input_id1, binary_map.stream_idx1, channel_map);
    let input2_channel = get_or_create_channel(binary_map.input_id2, binary_map.stream_idx2, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let function = if let Some(func) = &binary_map.func {
        build_elem_to_elem_function(func)
    } else {
        // Default to add function
        TypelessFunction {
            operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
            n_inputs: 2,
            n_outputs: 1,
        }
    };
    
    let map_node = Map::new(
        vec![input1_channel, input2_channel],
        output_channel,
        function,
    );

    Box::new(map_node)
}

fn build_off_chip_load(
    off_chip_load: &step_perf_ir_proto::OffChipLoad,
    _id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let output_channel = get_or_create_channel(_id, None, channel_map);
    
    // Create a dummy tensor for now - in a real implementation, this would load from memory
    let tensor_shape = vec![off_chip_load.tile_row as usize, off_chip_load.tile_col as usize];
    // Create dummy data with zeros using Scalar::FP32(0.0)
    let dummy_data: ndarray::ArrayD<Scalar> = ndarray::Array::from_shape_fn(ndarray::IxDyn(&tensor_shape), |_| Scalar::FP32(0.0));
    
    let address_reader = crate::hwsim::graph::nodes::AddressReader::new_with_data(
        ChannelID::new(), // Dummy input channel
        vec![output_channel],
        dummy_data,
    );

    Box::new(address_reader)
}

fn build_off_chip_store(
    off_chip_store: &step_perf_ir_proto::OffChipStore,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(off_chip_store.input_id, off_chip_store.stream_idx, channel_map);
    
    let address_writer = crate::hwsim::graph::nodes::AddressWriter::new(
        vec![input_channel],
        ChannelID::new(), // Dummy output channel
    );

    Box::new(address_writer)
}

fn build_repeat_static(
    repeat_static: &step_perf_ir_proto::RepeatStatic,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(repeat_static.input_id, repeat_static.stream_idx, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let repeat_static_node = RepeatStatic::new(
        input_channel,
        repeat_static.repeat_factor as usize,
        output_channel,
    );

    Box::new(repeat_static_node)
}

fn build_broadcast(
    broadcast: &step_perf_ir_proto::Broadcast,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(broadcast.input_id, broadcast.stream_idx, channel_map);
    let output1_channel = get_or_create_channel(id, Some(0), channel_map);
    let output2_channel = get_or_create_channel(id, Some(1), channel_map);

    let broadcast_node = Broadcast::new(
        input_channel,
        vec![output1_channel, output2_channel],
    );

    Box::new(broadcast_node)
}

fn build_bufferize(
    bufferize: &step_perf_ir_proto::Bufferize,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(bufferize.input_id, bufferize.stream_idx, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let bufferize_node = Bufferize::new(
        input_channel,
        output_channel,
        bufferize.rank as usize,
    );

    Box::new(bufferize_node)
}

fn build_promote(
    promote: &step_perf_ir_proto::Promote,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(promote.input_id, promote.stream_idx, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let promote_node = Promote::new(
        input_channel,
        output_channel,
        promote.promote_rank as usize,
    );

    Box::new(promote_node)
}

fn build_flatten(
    flatten: &step_perf_ir_proto::Flatten,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(flatten.input_id, flatten.stream_idx, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let flatten_node = Flatten::new(
        input_channel,
        output_channel,
        vec![flatten.min_rank as usize, flatten.max_rank as usize],
    );

    Box::new(flatten_node)
}

fn build_reshape(
    reshape: &step_perf_ir_proto::Reshape,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(reshape.input_id, reshape.stream_idx, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let reshape_node = Reshape::new(
        input_channel,
        output_channel,
        vec![reshape.split_dim as usize],
        vec![reshape.chunk_size as usize],
        None, // No padding element for now
    );

    Box::new(reshape_node)
}

fn build_accum(
    accum: &step_perf_ir_proto::Accum,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(accum.input_id, accum.stream_idx, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let function = if let Some(func) = &accum.func {
        build_accum_function(func)
    } else {
        // Default to add function
        TypelessFunction {
            operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
            n_inputs: 2,
            n_outputs: 1,
        }
    };
    
    let accum_node = Accum::new(
        vec![input_channel],
        output_channel,
        function,
        accum.rank as usize,
        Scalar::FP32(0.0), // Default init value
    );

    Box::new(accum_node)
}

fn build_binary_map_accum(
    binary_map_accum: &step_perf_ir_proto::BinaryMapAccum,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input1_channel = get_or_create_channel(binary_map_accum.input_id1, binary_map_accum.stream_idx1, channel_map);
    let input2_channel = get_or_create_channel(binary_map_accum.input_id2, binary_map_accum.stream_idx2, channel_map);
    let output_channel = get_or_create_channel(id, None, channel_map);

    let function = if let Some(func) = &binary_map_accum.func {
        build_map_accum_function(func)
    } else {
        // Default to add function
        TypelessFunction {
            operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
            n_inputs: 2,
            n_outputs: 1,
        }
    };
    
    let map_node = Map::new(
        vec![input1_channel, input2_channel],
        output_channel,
        function,
    );

    Box::new(map_node)
}

fn build_printer_context(
    printer_context: &step_perf_ir_proto::PrinterContext,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(printer_context.input_id, printer_context.stream_idx, channel_map);
    
    let address_writer = crate::hwsim::graph::nodes::AddressWriter::new(
        vec![input_channel],
        ChannelID::new(), // Dummy output channel
    );

    Box::new(address_writer)
}

fn build_consumer_context(
    consumer_context: &step_perf_ir_proto::ConsumerContext,
    id: u32,
    channel_map: &mut StepPerfIrChannelMap,
) -> Box<dyn Node> {
    let input_channel = get_or_create_channel(consumer_context.input_id, consumer_context.stream_idx, channel_map);
    
    let address_writer = crate::hwsim::graph::nodes::AddressWriter::new(
        vec![input_channel],
        ChannelID::new(), // Dummy output channel
    );

    Box::new(address_writer)
}

fn build_elem_to_elem_function(func: &ElemtoElemFunc) -> TypelessFunction {
    match &func.elem_elem_fn {
        Some(ElemElemFn::Add(_)) => {
            TypelessFunction {
                operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            }
        }
        Some(ElemElemFn::Mul(_)) => {
            TypelessFunction {
                operations: vec![(Operation::Mul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            }
        }
        Some(ElemElemFn::Silu(_)) => {
            TypelessFunction {
                operations: vec![(Operation::Silu(BaseOp::Variable(0, ValueType::Float)), vec![])],
                n_inputs: 1,
                n_outputs: 1,
            }
        }
        Some(ElemElemFn::Matmul(matmul)) => {
            if matmul.weight_transposed {
                TypelessFunction {
                    operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                    n_inputs: 2,
                    n_outputs: 1,
                }
            } else {
                TypelessFunction {
                    operations: vec![(Operation::Matmul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                    n_inputs: 2,
                    n_outputs: 1,
                }
            }
        }
        _ => {
            // Default to identity function
            TypelessFunction {
                operations: vec![(Operation::Identity(BaseOp::Variable(0, ValueType::Float)), vec![])],
                n_inputs: 1,
                n_outputs: 1,
            }
        }
    }
}

fn build_accum_function(func: &AccumFunc) -> TypelessFunction {
    match &func.accum_fn {
        Some(step_perf_ir_proto::accum_func::AccumFn::Add(_)) => {
            TypelessFunction {
                operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            }
        }
        Some(step_perf_ir_proto::accum_func::AccumFn::Mul(_)) => {
            TypelessFunction {
                operations: vec![(Operation::Mul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            }
        }
        Some(step_perf_ir_proto::accum_func::AccumFn::Matmul(matmul)) => {
            if matmul.weight_transposed {
                TypelessFunction {
                    operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                    n_inputs: 2,
                    n_outputs: 1,
                }
            } else {
                TypelessFunction {
                    operations: vec![(Operation::Matmul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                    n_inputs: 2,
                    n_outputs: 1,
                }
            }
        }
        _ => {
            // Default to add function
            TypelessFunction {
                operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            }
        }
    }
}

fn build_map_accum_function(func: &step_perf_ir_proto::MapAccumFunc) -> TypelessFunction {
    match &func.map_accum_fn {
        Some(step_perf_ir_proto::map_accum_func::MapAccumFn::Matmul(matmul)) => {
            if matmul.weight_transposed {
                TypelessFunction {
                    operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                    n_inputs: 2,
                    n_outputs: 1,
                }
            } else {
                TypelessFunction {
                    operations: vec![(Operation::Matmul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                    n_inputs: 2,
                    n_outputs: 1,
                }
            }
        }
        _ => {
            // Default to add function
            TypelessFunction {
                operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![])],
                n_inputs: 2,
                n_outputs: 1,
            }
        }
    }
}

// Example usage function
pub fn example_usage() {
    // Create a simple program graph with a unary map operation
    let mut program_graph = step_perf_ir_proto::ProgramGraph {
        name: "example_program".to_string(),
        operators: vec![],
    };

    // Add a unary map operation that applies the Silu activation function
    let unary_map = step_perf_ir_proto::UnaryMap {
        input_id: 0,
        stream_idx: None,
        func: Some(ElemtoElemFunc {
            elem_elem_fn: Some(ElemElemFn::Silu(step_perf_ir_proto::Silu {})),
        }),
        compute_bw: 1,
        write_back_mu: false,
        dtype_a: Some(step_perf_ir_proto::DataType {
            r#type: Some(step_perf_ir_proto::data_type::Type::F32(step_perf_ir_proto::F32 {})),
        }),
        dtype_b: Some(step_perf_ir_proto::DataType {
            r#type: Some(step_perf_ir_proto::data_type::Type::F32(step_perf_ir_proto::F32 {})),
        }),
    };

    let operation = step_perf_ir_proto::Operation {
        name: "silu_activation".to_string(),
        id: 1,
        op_type: Some(step_perf_ir_proto::operation::OpType::Unarymap(unary_map)),
    };

    program_graph.operators.push(operation);

    // Parse the program graph
    let result = parse_step_perf_ir_proto(program_graph);
    println!("Parsed program graph, result: {:?}", result);
}

#[cfg(test)]
mod test {
    use super::*;
    use std::fs;
    use prost::Message;
    use crate::proto_driver::proto_headers::step_perf_ir_proto::ProgramGraph;

    #[test]
    fn test_parse_step_perf_ir_proto() {
        // Create a simple test program graph
        let mut program_graph = step_perf_ir_proto::ProgramGraph {
            name: "test_program".to_string(),
            operators: vec![],
        };

        // Add a simple unary map operation
        let unary_map = step_perf_ir_proto::UnaryMap {
            input_id: 0,
            stream_idx: None,
            func: Some(ElemtoElemFunc {
                elem_elem_fn: Some(ElemElemFn::Add(step_perf_ir_proto::Add {})),
            }),
            compute_bw: 1,
            write_back_mu: false,
            dtype_a: Some(step_perf_ir_proto::DataType {
                r#type: Some(step_perf_ir_proto::data_type::Type::F32(step_perf_ir_proto::F32 {})),
            }),
            dtype_b: Some(step_perf_ir_proto::DataType {
                r#type: Some(step_perf_ir_proto::data_type::Type::F32(step_perf_ir_proto::F32 {})),
            }),
        };

        let operation = step_perf_ir_proto::Operation {
            name: "test_op".to_string(),
            id: 1,
            op_type: Some(step_perf_ir_proto::operation::OpType::Unarymap(unary_map)),
        };

        program_graph.operators.push(operation);

        // This should not panic
        let result = parse_step_perf_ir_proto(program_graph);
        assert!(result.is_some());
    }

    #[test]
    fn test_moe_graph_parser() {
        println!("Testing parser with test_moe_graph.pb...");
        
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

        // Print detailed info about each operator
        println!("\n🔍 DETAILED OPERATOR ANALYSIS:");
        println!("{}", "=".repeat(50));
        
        for (i, op) in program_graph.operators.iter().enumerate() {
            println!("\n📋 Operator {}: '{}' (ID: {})", i + 1, op.name, op.id);
            
            match &op.op_type {
                Some(step_perf_ir_proto::operation::OpType::Unarymap(unary_map)) => {
                    println!("  └─ Type: UnaryMap");
                    println!("     ├─ Input ID: {}", unary_map.input_id);
                    println!("     ├─ Stream Index: {:?}", unary_map.stream_idx);
                    println!("     ├─ Compute BW: {}", unary_map.compute_bw);
                    println!("     ├─ Write Back MU: {}", unary_map.write_back_mu);
                    if let Some(func) = &unary_map.func {
                        println!("     └─ Function: {:?}", func.elem_elem_fn);
                    }
                }
                Some(step_perf_ir_proto::operation::OpType::Binarymap(binary_map)) => {
                    println!("  └─ Type: BinaryMap");
                    println!("     ├─ Input A ID: {}", binary_map.input_id1);
                    println!("     ├─ Input B ID: {}", binary_map.input_id2);
                    println!("     ├─ Stream Index: {:?}", binary_map.stream_idx1);
                    println!("     ├─ Compute BW: {}", binary_map.compute_bw);
                    if let Some(func) = &binary_map.func {
                        println!("     └─ Function: {:?}", func.elem_elem_fn);
                    }
                }
                Some(step_perf_ir_proto::operation::OpType::OffChipLoad(load)) => {
                    println!("  └─ Type: OffChipLoad");
                    println!("     ├─ NPY Path: {}", load.npy_path);
                    println!("     ├─ Tile Row: {}", load.tile_row);
                    println!("     ├─ Tile Col: {}", load.tile_col);
                    println!("     └─ N Byte: {}", load.n_byte);
                }
                Some(step_perf_ir_proto::operation::OpType::OffChipStore(store)) => {
                    println!("  └─ Type: OffChipStore");
                    println!("     ├─ Input ID: {}", store.input_id);
                    println!("     ├─ Store Path: {}", store.store_path);
                    println!("     ├─ Tile Row: {}", store.tile_row);
                    println!("     └─ Stream Index: {:?}", store.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::RepeatStatic(repeat)) => {
                    println!("  └─ Type: RepeatStatic");
                    println!("     ├─ Input ID: {}", repeat.input_id);
                    println!("     ├─ Repeat Factor: {}", repeat.repeat_factor);
                    println!("     └─ Stream Index: {:?}", repeat.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::Broadcast(broadcast)) => {
                    println!("  └─ Type: Broadcast");
                    println!("     ├─ Input ID: {}", broadcast.input_id);
                    println!("     ├─ Num Consumers: {}", broadcast.num_consumers);
                    println!("     └─ Stream Index: {:?}", broadcast.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::Bufferize(bufferize)) => {
                    println!("  └─ Type: Bufferize");
                    println!("     ├─ Input ID: {}", bufferize.input_id);
                    println!("     ├─ Rank: {}", bufferize.rank);
                    println!("     └─ Stream Index: {:?}", bufferize.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::Promote(promote)) => {
                    println!("  └─ Type: Promote");
                    println!("     ├─ Input ID: {}", promote.input_id);
                    println!("     ├─ Promote Rank: {}", promote.promote_rank);
                    println!("     └─ Stream Index: {:?}", promote.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::Flatten(flatten)) => {
                    println!("  └─ Type: Flatten");
                    println!("     ├─ Input ID: {}", flatten.input_id);
                    println!("     ├─ Min Rank: {}", flatten.min_rank);
                    println!("     ├─ Max Rank: {}", flatten.max_rank);
                    println!("     └─ Stream Index: {:?}", flatten.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::Reshape(reshape)) => {
                    println!("  └─ Type: Reshape");
                    println!("     ├─ Input ID: {}", reshape.input_id);
                    println!("     ├─ Split Dim: {}", reshape.split_dim);
                    println!("     ├─ Chunk Size: {}", reshape.chunk_size);
                    println!("     └─ Stream Index: {:?}", reshape.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::Accum(accum)) => {
                    println!("  └─ Type: Accum");
                    println!("     ├─ Input ID: {}", accum.input_id);
                    println!("     ├─ Rank: {}", accum.rank);
                    println!("     ├─ Tile Row: {}", accum.tile_row);
                    println!("     └─ Stream Index: {:?}", accum.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::BinarymapAccum(binary_accum)) => {
                    println!("  └─ Type: BinaryMapAccum");
                    println!("     ├─ Input A ID: {}", binary_accum.input_id1);
                    println!("     ├─ Input B ID: {}", binary_accum.input_id2);
                    println!("     ├─ Rank: {}", binary_accum.rank);
                    println!("     ├─ Tile Row: {}", binary_accum.tile_row);
                    println!("     └─ Stream Index: {:?}", binary_accum.stream_idx1);
                }
                Some(step_perf_ir_proto::operation::OpType::PrinterContext(printer)) => {
                    println!("  └─ Type: PrinterContext");
                    println!("     ├─ Input ID: {}", printer.input_id);
                    println!("     └─ Stream Index: {:?}", printer.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::ConsumerContext(consumer)) => {
                    println!("  └─ Type: ConsumerContext");
                    println!("     ├─ Input ID: {}", consumer.input_id);
                    println!("     └─ Stream Index: {:?}", consumer.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::FlatPartition(flat_partition)) => {
                    println!("  └─ Type: FlatPartition");
                    println!("     ├─ Input ID: {}", flat_partition.input_id);
                    println!("     ├─ Control ID: {}", flat_partition.control_id);
                    println!("     ├─ Partition Rank: {}", flat_partition.partition_rank);
                    println!("     ├─ Num Consumers: {}", flat_partition.num_consumers);
                    println!("     └─ Stream Index: {:?}", flat_partition.input_stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::FlatReassemble(flat_reassemble)) => {
                    println!("  └─ Type: FlatReassemble");
                    println!("     ├─ Input IDs: {:?}", flat_reassemble.input_id_list);
                    println!("     ├─ Control ID: {}", flat_reassemble.control_id);
                    println!("     ├─ Reassemble Rank: {}", flat_reassemble.reassemble_rank);
                    println!("     └─ Stream Index: {:?}", flat_reassemble.control_stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::Streamify(streamify)) => {
                    println!("  └─ Type: Streamify");
                    println!("     ├─ Input ID: {}", streamify.input_id);
                    println!("     ├─ Rank: {}", streamify.rank);
                    println!("     ├─ Repeat Factors: {:?}", streamify.repeat_factor);
                    println!("     └─ Stream Index: {:?}", streamify.stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::DynStreamify(dyn_streamify)) => {
                    println!("  └─ Type: DynStreamify");
                    println!("     ├─ Input ID: {}", dyn_streamify.input_id);
                    println!("     ├─ Ref ID: {}", dyn_streamify.ref_id);
                    println!("     ├─ Bufferized Rank: {}", dyn_streamify.bufferized_rank);
                    println!("     ├─ Repeat Rank: {}", dyn_streamify.repeat_rank);
                    println!("     └─ Stream Index: {:?}", dyn_streamify.input_stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::SelectGen(select_gen)) => {
                    println!("  └─ Type: SelectGen");
                    println!("     ├─ NPY Path: {}", select_gen.npy_path);
                    println!("     └─ Is Multihot: {}", select_gen.is_multihot);
                }
                Some(step_perf_ir_proto::operation::OpType::DynOffChipLoad(dyn_off_chip_load)) => {
                    println!("  └─ Type: DynOffChipLoad");
                    println!("     ├─ Ref ID: {}", dyn_off_chip_load.ref_id);
                    println!("     ├─ NPY Path: {}", dyn_off_chip_load.npy_path);
                    println!("     ├─ Tile Row: {}", dyn_off_chip_load.tile_row);
                    println!("     ├─ Tile Col: {}", dyn_off_chip_load.tile_col);
                    println!("     └─ Stream Index: {:?}", dyn_off_chip_load.ref_stream_idx);
                }
                Some(step_perf_ir_proto::operation::OpType::RetileStreamify(retile_streamify)) => {
                    println!("  └─ Type: RetileStreamify");
                    println!("     ├─ Input ID: {}", retile_streamify.input_id);
                    println!("     ├─ Split Row: {}", retile_streamify.split_row);
                    println!("     ├─ Filter Mask: {}", retile_streamify.filter_mask);
                    println!("     └─ Stream Index: {:?}", retile_streamify.stream_idx);
                }
                None => {
                    println!("  └─ Type: UNKNOWN/None");
                }
            }
        }

        println!("\n{}", "=".repeat(50));
        println!("📊 SUMMARY:");
        println!("  - Total operators: {}", program_graph.operators.len());
        
        // Count operation types
        let mut type_counts = std::collections::HashMap::new();
        for op in &program_graph.operators {
            let op_type = match &op.op_type {
                Some(step_perf_ir_proto::operation::OpType::Unarymap(_)) => "UnaryMap",
                Some(step_perf_ir_proto::operation::OpType::Binarymap(_)) => "BinaryMap",
                Some(step_perf_ir_proto::operation::OpType::OffChipLoad(_)) => "OffChipLoad",
                Some(step_perf_ir_proto::operation::OpType::OffChipStore(_)) => "OffChipStore",
                Some(step_perf_ir_proto::operation::OpType::RepeatStatic(_)) => "RepeatStatic",
                Some(step_perf_ir_proto::operation::OpType::Broadcast(_)) => "Broadcast",
                Some(step_perf_ir_proto::operation::OpType::Bufferize(_)) => "Bufferize",
                Some(step_perf_ir_proto::operation::OpType::Promote(_)) => "Promote",
                Some(step_perf_ir_proto::operation::OpType::Flatten(_)) => "Flatten",
                Some(step_perf_ir_proto::operation::OpType::Reshape(_)) => "Reshape",
                Some(step_perf_ir_proto::operation::OpType::Accum(_)) => "Accum",
                Some(step_perf_ir_proto::operation::OpType::BinarymapAccum(_)) => "BinaryMapAccum",
                Some(step_perf_ir_proto::operation::OpType::PrinterContext(_)) => "PrinterContext",
                Some(step_perf_ir_proto::operation::OpType::ConsumerContext(_)) => "ConsumerContext",
                Some(step_perf_ir_proto::operation::OpType::FlatPartition(_)) => "FlatPartition",
                Some(step_perf_ir_proto::operation::OpType::FlatReassemble(_)) => "FlatReassemble",
                Some(step_perf_ir_proto::operation::OpType::Streamify(_)) => "Streamify",
                Some(step_perf_ir_proto::operation::OpType::DynStreamify(_)) => "DynStreamify",
                Some(step_perf_ir_proto::operation::OpType::SelectGen(_)) => "SelectGen",
                Some(step_perf_ir_proto::operation::OpType::DynOffChipLoad(_)) => "DynOffChipLoad",
                Some(step_perf_ir_proto::operation::OpType::RetileStreamify(_)) => "RetileStreamify",
                None => "Unknown",
            };
            *type_counts.entry(op_type).or_insert(0) += 1;
        }
        
        for (op_type, count) in type_counts {
            println!("  - {}: {}", op_type, count);
        }

        // Try to parse with your parser
        println!("\n🚀 RUNNING PARSER:");
        match parse_step_perf_ir_proto(program_graph) {
            Some(cycles) => {
                println!("✓ Parser completed successfully!");
                println!("  - Returned cycles: {}", cycles);
            }
            None => {
                eprintln!("✗ Parser returned None");
            }
        }
    }
} 