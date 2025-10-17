use crate::proto_driver::proto_headers::step_perf_ir_proto::{ProgramGraph, self as step_perf_ir_proto};
use crate::hwsim::graph::nodes::{next_id, Accum, AddressReader, AddressWriter, Broadcast, Bufferize, DynOffChipLoad, Flatten, Map, Partition, Promote, PromoteOuter, Reassemble, RepeatStatic, Reshape, RetileStreamify, SelectGen, Streamify};
use crate::hwsim::graph::function::{BaseOp, TypelessFunction, ValueType};
use crate::hwsim::scalar::Scalar;
use dam::channel::ChannelID;

pub fn parse_to_nodes_graph(program_graph: &ProgramGraph) -> Vec<Box<dyn crate::hwsim::graph::nodes::Node>> {
    let mut nodes: Vec<Box<dyn crate::hwsim::graph::nodes::Node>> = Vec::new();
    
    let mut input_channels: std::collections::HashMap<(u32, u32), Vec<ChannelID>> = std::collections::HashMap::new();
    let mut output_channels: std::collections::HashMap<(u32, u32), Vec<ChannelID>> = std::collections::HashMap::new();
    
    macro_rules! get_or_create_input {
        ($id:expr, $idx:expr) => {
            if !input_channels.contains_key(&($id, $idx)) || input_channels.get(&($id, $idx)).unwrap().is_empty() {
                let cid = ChannelID::new();
                output_channels.entry(($id, $idx)).or_insert(Vec::new()).push(cid);
                cid
            } else {
                input_channels.get_mut(&($id, $idx)).unwrap().pop().unwrap()
            }
        };
    }

    macro_rules! get_or_create_output {
        ($id:expr, $idx:expr) => {
            if !output_channels.contains_key(&($id, $idx)) || output_channels.get(&($id, $idx)).unwrap().is_empty() {
                let cid = ChannelID::new();
                input_channels.entry(($id, $idx)).or_insert(Vec::new()).push(cid);
                cid
            } else {
                output_channels.get_mut(&($id, $idx)).unwrap().pop().unwrap()
            }
        };
    }

    // First pass: create all channels based on operation IDs
    for operation in program_graph.operators.iter() {
        match &operation.op_type {
            Some(step_perf_ir_proto::operation::OpType::Unarymap(unary)) => {
                // Input channel
                let input = get_or_create_input!(unary.input_id, 0);
                // Output channel
                let output = get_or_create_output!(operation.id, 0);

                let func = match unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Silu(_silu) => {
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
                let input_1 = get_or_create_input!(binary.input_id1, binary.stream_idx1.unwrap_or(0));
                let input_2 = get_or_create_input!(binary.input_id2, binary.stream_idx2.unwrap_or(0));
                // Output channel
                println!("Map {:?} output port: {:?}", binary, operation.id);
                let output = get_or_create_output!(operation.id, 0);

                let func = match binary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Matmul(matmul) => {
                        println!("Matmul: Weight transposed? {}", matmul.weight_transposed);
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Matmul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![])],
                            n_inputs: 2,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Mul(_mul) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Mul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![])],
                            n_inputs: 2,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::elemto_elem_func::ElemElemFn::Add(_add) => {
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
                let input_channel = get_or_create_input!(broadcast.input_id, broadcast.stream_idx.unwrap_or(0));
                let output_channels = (0..broadcast.num_consumers).map(
                    |x| {
                        get_or_create_output!(operation.id, x)
                    }
                ).collect::<Vec<_>>();

                nodes.push(Box::new(Broadcast::new(
                    input_channel,
                    output_channels
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Flatten(flatten)) => {
                // Input channel
                let input_channel = get_or_create_input!(flatten.input_id, flatten.stream_idx.unwrap_or(0));
                // Output channel
                let cur_output = get_or_create_output!(operation.id, 0);
                let intermediates = (flatten.min_rank+1..flatten.max_rank).map(
                    |_| ChannelID::new()
                ).collect::<Vec<_>>();

                let mut all_channels = intermediates.clone();
                all_channels.insert(0, input_channel);
                all_channels.push(cur_output);

                for (i, rank) in (flatten.min_rank+1..=flatten.max_rank).enumerate() {
                    nodes.push(Box::new(Flatten::new(
                        all_channels[i],
                        all_channels[i + 1],
                        vec![rank as usize]
                    )));
                }
            }
            Some(step_perf_ir_proto::operation::OpType::Reshape(reshape)) => {
                if reshape.add_outer_dim {
                    panic!("No support for add_outer_dim = True!");
                }

                // Input channel
                let input_channel = get_or_create_input!(reshape.input_id, reshape.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                
                let reshape_node = Reshape::new(
                    input_channel,
                    output_channel,
                    None,
                    vec![reshape.split_dim as usize],
                    vec![reshape.chunk_size as usize],
                    None
                );

                if let Some(_func) = reshape.pad_func.as_ref() {
                    panic!("Found reshape with padding stream in graph that does not output padding stream.")
                }

                println!("Built a classic reshape node.");

                // Create a Reshape node
                nodes.push(Box::new(reshape_node))
            }
            Some(step_perf_ir_proto::operation::OpType::ReshapePadStream(rs_pad)) => {
                // Input channel
                let input_channel = get_or_create_input!(rs_pad.input_id, rs_pad.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                println!("Stream idx of rs_pad: {:?}", rs_pad.stream_idx);
                let pad_channel= rs_pad.pad_func.as_ref().map(|_| get_or_create_output!(operation.id, 1));
                
                let mut reshape_node = Reshape::new(
                    input_channel,
                    output_channel,
                    pad_channel,
                    vec![rs_pad.split_dim as usize],
                    vec![rs_pad.chunk_size as usize],
                    None
                );

                if let Some(func) = rs_pad.pad_func.as_ref() {
                    if let Some(func) = func.init_fn.as_ref() {
                        match func {
                            step_perf_ir_proto::init_func::InitFn::Zero(_zero) => {
                                reshape_node.elem = Some(Scalar::I32(0));
                            },
                            step_perf_ir_proto::init_func::InitFn::Empty(_empty) => {
                                reshape_node.elem = None;
                            },
                        }
                    }
                }

                println!("Build a ReshapePadStream variant of Reshape");

                // Create a Reshape node
                nodes.push(Box::new(reshape_node))
            }
            Some(step_perf_ir_proto::operation::OpType::Accum(accum)) => {
                // Input channel
                let input_channel = get_or_create_input!(accum.input_id, accum.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create an Accum node
                let func = match accum.func.as_ref().unwrap().accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::accum_func::AccumFn::Add(_add) => {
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
                        println!("Matmul: Weight transposed: {}", matmul.weight_transposed);
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Matmul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![0])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::accum_func::AccumFn::Mul(_mul) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::Mul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float)
                            ), vec![0])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::accum_func::AccumFn::RetileCol(_retile_col) => {
                        TypelessFunction {
                            operations: vec![(crate::hwsim::graph::function::Operation::RetileCol(
                                BaseOp::Variable(0, ValueType::Float)
                            ), vec![0])],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
                    step_perf_ir_proto::accum_func::AccumFn::RetileRow(_retile_row) => {
                        println!("Retiling: Tile/Row: {}, Tile/Col: {}", accum.tile_row, accum.tile_col);
                        println!("Input: {:?}, Output: {:?}", accum.input_id, operation.id);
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
                let input_channel = get_or_create_input!(promote.input_id, promote.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Promote node
                nodes.push(Box::new(Promote::new(
                    input_channel,
                    output_channel,
                    promote.promote_rank as usize
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::PromoteOuter(promote)) => {
                // Input channel
                let input_channel = get_or_create_input!(promote.input_id, promote.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Promote node
                nodes.push(Box::new(PromoteOuter::new(
                    input_channel,
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Bufferize(bufferize)) => {
                // Input channel
                let input_channel = get_or_create_input!(bufferize.input_id, bufferize.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Bufferize node
                nodes.push(Box::new(Bufferize::new(
                    input_channel,
                    output_channel,
                    bufferize.rank as usize
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::RepeatStatic(repeat)) => {
                // Input channel
                let input_channel = get_or_create_input!(repeat.input_id, repeat.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a RepeatStatic node
                nodes.push(Box::new(RepeatStatic::new(
                    input_channel,
                    repeat.repeat_factor as usize,
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::LinearOffChipLoad(load)) => {
                // Output channel (load produces output)
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create an AddressReader node for OffChipLoad
                nodes.push(Box::new(AddressReader::new_with_tile_size(
                    ChannelID::new(), // Dummy input (load doesn't have input)
                    vec![output_channel],
                    [load.tile_row as usize, load.tile_col as usize], // TODO: Could be wrong way around.
                    load.tensor_shape_tiled.iter().map(|&dim| dim as usize).collect::<Vec<_>>(),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::OffChipStore(store)) => {
                // Input channel (store consumes input)
                let input_channel = get_or_create_input!(store.input_id, store.stream_idx.unwrap_or(0));

                // Create an AddressWriter node for OffChipStore
                nodes.push(Box::new(AddressWriter::new(
                    vec![input_channel],
                    ChannelID::new() // Dummy output (store doesn't have output)
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::BinarymapAccum(accum)) => {
                // Input channels
                let input_channel1 = get_or_create_input!(accum.input_id1, accum.stream_idx1.unwrap_or(0));
                let input_channel2 = get_or_create_input!(accum.input_id2, accum.stream_idx2.unwrap_or(0));
                // Output channel
                let intermediate_channel = ChannelID::new();
                let output_channel = get_or_create_output!(operation.id, 0);

                let _map_func = match accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::map_accum_func::MapAccumFn::Matmul(_matmul) => {
                        // fine 
                    },
                    _ => {
                        panic!("Unsupported map accum operation: {:?}", accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap());
                    }
                };

                match accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::map_accum_func::MapAccumFn::Matmul(matmul) => {
                        println!("Transposed? {:?}", matmul.weight_transposed);
                    },
                    step_perf_ir_proto::map_accum_func::MapAccumFn::DynMatmul(_dyn_matmul) => {
                        panic!("DynMatmul not supported in BinarymapAccum yet");
                    },
                };

                // println!("BinarymapAccum: Matmul weight transposed? {}", accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap());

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
                let input_channel = get_or_create_input!(partition.input_id, partition.input_stream_idx.unwrap_or(0));
                let sel_channel = get_or_create_input!(partition.control_id, partition.control_stream_idx.unwrap_or(0));
                // Output channel
                let output_channels = (0..partition.num_consumers).map(
                    |i| {
                        get_or_create_output!(operation.id, i)
                    }
                ).collect::<Vec<_>>();

                // Create a Partition node
                nodes.push(Box::new(Partition::new(
                    input_channel,
                    sel_channel,
                    output_channels,
                    partition.partition_rank as usize,
                    0 // min_sel_idx set to 0 for now
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::FlatReassemble(reassemble)) => {
                // Input channels (use first input from list)
                let input_channels = 
                    reassemble.input_id_list.iter()
                        .zip(reassemble.input_stream_idx_list.iter())
                        .map(|(id, idx)| {
                            let idx = if *idx < 0 {0} else {*idx};
                            println!("Reassemble from {id}, {idx}");
                            get_or_create_input!(*id, idx as u32)
                    }).collect::<Vec<_>>();
                let select_channel = get_or_create_input!(reassemble.control_id, reassemble.control_stream_idx.unwrap_or(0));
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Reassemble node for FlatReassemble
                nodes.push(Box::new(Reassemble::new(
                    input_channels,
                    select_channel,
                    output_channel,
                    reassemble.reassemble_rank as usize, 
                    4, 
                    vec![1, 2, 3],
                    0, 
                    3
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Streamify(streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(streamify.input_id, streamify.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Streamify node
                nodes.push(Box::new(Streamify::new(
                    input_channel,
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::FlatmapFilterRowStreamify(streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(streamify.input_id, streamify.stream_idx.unwrap_or(0));
                let mask_channel = get_or_create_input!(streamify.mask_id, streamify.mask_stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                println!("Mask id: {:?}", streamify.mask_id);


                // Create a Streamify node
                nodes.push(Box::new(RetileStreamify::new(
                    input_channel,
                    output_channel,
                    true,
                   Some(mask_channel)
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::DynStreamify(dyn_streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(dyn_streamify.input_id, dyn_streamify.ref_stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Streamify node
                nodes.push(Box::new(Streamify::new(
                    input_channel,
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::PrinterContext(printer)) => {
                // Input channel
                let input_channel = get_or_create_input!(printer.input_id, printer.stream_idx.unwrap_or(0));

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
                let input_channel = get_or_create_input!(consumer.input_id, consumer.stream_idx.unwrap_or(0));
            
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
            Some(step_perf_ir_proto::operation::OpType::SelectGen(_select_gen)) => {
                // SelectGen doesn't have input_id, skip for now
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a SelectGen node
                nodes.push(Box::new(SelectGen::new(
                    ChannelID::new(),
                    output_channel
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::LinearOffChipLoadRef(dyn_load)) => {
                // Output channel
                let input_channel = get_or_create_input!(dyn_load.ref_id, dyn_load.ref_stream_idx.unwrap_or(0));
                let output_channel = get_or_create_output!(operation.id, 0);

                // dyn_load.stride;
                // dyn_load.tensor_shape_tiled;
                // dyn_load.par_dispatch; // TODO: How many parallel requests between memory & hbm are allowed (probably can disregard this for now)
                

                // Create an AddressReader node for DynOffChipLoad
                nodes.push(Box::new(DynOffChipLoad::new_with_tile_size(
                    input_channel,
                    output_channel,
                    next_id(),
                    [dyn_load.tile_row as usize, dyn_load.tile_col as usize],
                    dyn_load.tensor_shape_tiled.iter().map(|&dim| dim as usize).collect::<Vec<_>>(),
                    0
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::DynLinearOffChipLoad(_dyn_load)) => {
                todo!("TODO: This is an actual dynamic-shaped tensor. ")
            }
            Some(step_perf_ir_proto::operation::OpType::RetileStreamify(retile_streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(retile_streamify.input_id, retile_streamify.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                assert!(!retile_streamify.filter_mask, "If retilestreamify has a filter mask, it should have an extra output channel");

                // Create a Streamify node
                nodes.push(Box::new(RetileStreamify::new(
                    input_channel,
                    output_channel,
                    retile_streamify.split_row,
                    None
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

    use prost::Message;

    use crate::hwsim::passes::{broadcast_to_tree::BroadcastToTreePass, packed_codegen::ConvertPackedToDynamicBluespecPass, determine_tile_size::DetermineTileSize, downtiler::Downtiler, partition_to_tree::PartitionToTreePass, push_transpose::PushTranspose, reassemble_to_tree::ReassembleToTreePass};

    use super::*;
    
    #[test]
    fn parse_and_compile_mixtral_n16_graph() {
        let file_name = "examples/hwsim_mixtral_n16_graph.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_mixtral_n64_graph() {
        let file_name = "examples/hwsim_mixtral_n64_graph.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_small_mixtral_n16_graph() {
        let file_name = "examples/hwsim_small_mixtral_n16_graph.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_small_mixtral_n64_graph() {
        let file_name = "examples/hwsim_small_mixtral_n64_graph.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_mixtral() {
        let file_name = "mixtral.pb";
        parse_and_compile(file_name);
    }

    fn parse_and_compile(file_name: &str) {
        println!("Testing simple parser with {}...", file_name);

        // Read the protobuf file
        let file_contents = match fs::read(file_name) {
            Ok(contents) => {
                println!("✓ Successfully read {} ({} bytes)", file_name, contents.len());
                contents
            }
            Err(e) => {
                eprintln!("✗ Failed to read {}: {}", file_name, e);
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
        let nodes= parse_to_nodes_graph(&program_graph);
        println!("✓ Successfully parsed to {} nodes", nodes.len());

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let dot_content = dot_gen.to_string();
            match fs::write(format!("{}_original.dot", file_name), dot_content) {
                Ok(_) => println!("✓ Successfully wrote {}.dot (before shape annotation)", file_name),
                Err(e) => eprintln!("✗ Failed to write {}.dot (before shape annotation): {}", file_name, e),
            }
        }

        let mut nodes = PushTranspose::push_transpose(nodes);
        println!("✓ Successfully pushed the transposition up the graph");
        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let dot_content = dot_gen.to_string();
            match fs::write(format!("{}_with_propagated_transposes.dot", file_name), dot_content) {
                Ok(_) => println!("✓ Successfully wrote {}_with_propagated_transposes.dot (after shape annotation)", file_name),
                Err(e) => eprintln!("✗ Failed to write {}_with_propagated_transposes.dot (after shape annotation): {}", file_name, e),
            }
        }

        let determine_tile_size = DetermineTileSize::determine_tile_size(&mut nodes);
        println!("✓ Successfully determined tile size: {:?}", determine_tile_size);
        
        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let dot_content = dot_gen.to_string();
            match fs::write(format!("{}_after_tile_size.dot", file_name), dot_content) {
                Ok(_) => println!("✓ Successfully wrote {}_after_tile_size.dot (after shape annotation)", file_name),
                Err(e) => eprintln!("✗ Failed to write {}_after_tile_size.dot (after shape annotation): {}", file_name, e),
            }
        }

        
        // // Transform into hardware tile size
        let hardware_tile_size = 8;
        nodes = Downtiler::downtile(nodes, hardware_tile_size);

        
        // // Print some node details
        // for (i, node) in nodes.iter().enumerate().take(5) {
        //     println!("  Node {}: {:?}", i, node);
        // }
        
        // Generate dot graph
        use crate::hwsim::dot::graph_dot::DotGenerator;
        let mut dot_gen = DotGenerator::new(false);
        dot_gen.generate_dot_graph(&nodes, None);
        let dot_content = dot_gen.to_string();
        
        // Write dot file
        match fs::write(format!("{}.dot", file_name), dot_content) {
            Ok(_) => println!("✓ Successfully wrote {}.dot", file_name),
            Err(e) => eprintln!("✗ Failed to write {}.dot: {}", file_name, e),
        }

        // Run the ContractExperts pass
        // let nodes = ContractExperts::run(nodes);
        // println!("✅ Successfully ran ContractExperts pass");
        // println!("  - Number of nodes after contraction: {}", nodes.len());
        
        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let dot_content = dot_gen.to_string();
            match fs::write(format!("{}_after_contract_experts.dot", file_name), dot_content) {
                Ok(_) => println!("✓ Successfully wrote {}_after_contract_experts.dot", file_name),
                Err(e) => eprintln!("✗ Failed to write {}_after_contract_experts.dot: {}", file_name, e),
            }
        }

        // Remove high fan-out partitions
        let max_fan = 3; // can't be this big if I want to only have 4 connections in and out of a packed group -> would need 5 (selector wire)
        nodes = PartitionToTreePass::run(nodes, max_fan);
        // Remove high fan-in reassembles
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        // Remove high fan-out broadcasts
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        // Run packing
        println!("Running pack_graph...");
        // use crate::hwsim::passes::packing_sweep::run_template_sweep;
        // let (nodes, packed_groups) = run_template_sweep(nodes);

        use crate::hwsim::passes::packing_sweep::rescore_and_display;
        let (nodes, packed_groups) = rescore_and_display(nodes, "packing_sweep_results_detailed.csv");

        // use crate::hwsim::passes::packing::pack_graph;
        // let (nodes, packed_groups) = pack_graph(nodes);

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            use std::collections::HashMap;
            
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let mut dot_content = dot_gen.to_string();
            
            // Generate a unique color for each group using HSV color space
            fn generate_color(index: usize, total: usize) -> String {
                // Cycle through multiple passes with different saturation/value combos
                let passes = vec![
                    (0.9, 0.95),  // Very bright, very saturated
                    (0.7, 0.95),  // Very bright, medium-high saturation
                    (0.5, 0.95),  // Very bright, medium saturation (pastel)
                    (0.95, 0.85), // Bright, very saturated
                    (0.7, 0.85),  // Bright, medium saturation
                    (0.5, 0.85),  // Bright, low saturation
                    (0.9, 0.7),   // Medium brightness, very saturated
                    (0.7, 0.7),   // Medium brightness, medium saturation
                    (0.85, 0.6),  // Darker, high saturation
                    (0.6, 0.75),  // Medium-dark, medium saturation
                ];
                
                let pass_idx = index / (total / passes.len().max(1) + 1);
                let (saturation, value) = passes[pass_idx % passes.len()];
                
                // Distribute hues evenly within each pass
                let hues_per_pass = (total as f32 / passes.len() as f32).ceil() as usize;
                let hue_idx = index % hues_per_pass;
                let hue = (hue_idx as f32 * 360.0 / hues_per_pass as f32) % 360.0;
                
                // Convert HSV to RGB
                let c = value * saturation;
                let x = c * (1.0 - ((hue / 60.0) % 2.0 - 1.0).abs());
                let m = value - c;
                
                let (r, g, b) = if hue < 60.0 {
                    (c, x, 0.0)
                } else if hue < 120.0 {
                    (x, c, 0.0)
                } else if hue < 180.0 {
                    (0.0, c, x)
                } else if hue < 240.0 {
                    (0.0, x, c)
                } else if hue < 300.0 {
                    (x, 0.0, c)
                } else {
                    (c, 0.0, x)
                };
                
                let r = ((r + m) * 255.0) as u8;
                let g = ((g + m) * 255.0) as u8;
                let b = ((b + m) * 255.0) as u8;
                
                format!("#{:02X}{:02X}{:02X}", r, g, b)
            }
            
            // Create a map of node_idx -> (group_idx, group_size, group_types)
            let mut node_to_group: HashMap<usize, (usize, usize, String)> = HashMap::new();
            for (group_idx, (_name, indices, types)) in packed_groups.iter().enumerate() {
                let type_str = format!("{:?}", types);
                let group_size = indices.len();
                for &idx in indices {
                    node_to_group.insert(idx, (group_idx, group_size, type_str.clone()));
                }
            }
            
            println!("Highlighting {} packed nodes across {} groups...", node_to_group.len(), packed_groups.len());
            
            // Count non-singleton groups for color generation
            let non_singleton_groups: Vec<usize> = packed_groups.iter()
                .enumerate()
                .filter(|(_, (_name, indices, _))| indices.len() > 1)
                .map(|(idx, _)| idx)
                .collect();
            
            println!("Non-singleton groups: {}", non_singleton_groups.len());
            
            // Modify the DOT content to highlight packed nodes
            for (&node_idx, &(group_idx, group_size, ref _group_types)) in &node_to_group {
                // Determine color based on group size
                let color = if group_size == 1 {
                    "lightgrey".to_string()
                } else {
                    // Find position of this group among non-singleton groups
                    let position = non_singleton_groups.iter().position(|&g| g == group_idx).unwrap();
                    generate_color(position, non_singleton_groups.len())
                };
                
                // Look for the pattern: "  <node_idx> [label="
                let search_pattern = format!("  {} [label=", node_idx);
                
                if let Some(start_pos) = dot_content.find(&search_pattern) {
                    // Find the closing "]; for this node definition
                    if let Some(relative_end) = dot_content[start_pos..].find("\"];") {
                        let end_pos = start_pos + relative_end;
                        
                        // Insert style attributes before the closing ];
                        let insertion_point = end_pos + 1; // After the closing quote "
                        let style_attrs = format!(", style=filled, fillcolor=\"{}\", penwidth=2", color);
                        
                        dot_content.insert_str(insertion_point, &style_attrs);
                        
                        if group_idx % 20 == 0 {  // Print occasionally to show progress
                            println!("  ✓ Highlighted node {} (group {}, size {})", node_idx, group_idx, group_size);
                        }
                    } else {
                        println!("  ✗ Could not find closing bracket for node {}", node_idx);
                    }
                } else {
                    println!("  ✗ Could not find node {} in DOT content", node_idx);
                }
            }
            
            println!("\nWriting highlighted DOT graph...");
            match fs::write(format!("{}_packing.dot", file_name), &dot_content) {
                Ok(_) => println!("✓ Successfully wrote {}_packing.dot", file_name),
                Err(e) => eprintln!("✗ Failed to write {}_packing.dot: {}", file_name, e),
            }
        }

        
        // // Print packing results
        // println!("\n=== Packing Results ===");
        // println!("Total groups: {}", packed_groups.len());
        // for (group_idx, (indices, types)) in packed_groups.iter().enumerate() {
            //     println!("Group {}: {:?}", group_idx, types);
            //     println!("  {} nodes: {:?}", indices.len(), indices);
            // }
            
            // Optionally write to a file
            let packing_summary = packed_groups.iter().enumerate()
            .map(|(idx, (_name, indices, types))| format!("Group {}: {:?}\n  Nodes: {:?}", idx, types, indices))
            .collect::<Vec<_>>()
            .join("\n\n");
        
        match fs::write(format!("{}_packing.txt", file_name), packing_summary) {
            Ok(_) => println!("✓ Successfully wrote {}_packing.txt", file_name),
            Err(e) => eprintln!("✗ Failed to write {}_packing.txt: {}", file_name, e),
        }
        
        let mut packed_pass = ConvertPackedToDynamicBluespecPass::new(hardware_tile_size, file_name.replace(".pb", "").to_string() + "/");
        packed_pass.convert_to_bluespec(&nodes, &packed_groups);
        
        // Emit for static bluespec
        // let mut bluespec_pass = ConvertToDynamicBluespecPass::new(hardware_tile_size, file_name.replace(".pb", "").to_string() + "/");
        // bluespec_pass.convert_to_bluespec(&nodes);
        
        
        println!("✅ Parser test completed successfully!");
    }

} 