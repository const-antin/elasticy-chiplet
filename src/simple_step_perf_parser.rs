use crate::hwsim::graph::nodes::{
    next_id, Accum, AddressReader, AddressReaderRef, AddressWriter, Broadcast, ExpandRef, FlatmapCounter, Flatten, Map, MetaDataGen, Partition, Promote, PromoteOuter, RandomAddressReader, RandomAddressWriter, Reassemble, RepeatRef, RepeatStatic, Reshape, RetileStreamify, SelectGen
};
use crate::proto_driver::proto_headers::step_perf_ir_proto::{
    self as step_perf_ir_proto, data_type::Type, ProgramGraph,
};

use crate::hwsim::graph::function::{BaseOp, TypelessFunction, Value, ValueType};
use crate::hwsim::graph::tile::{to_symbolic, SymTileDim};
use crate::hwsim::scalar::Scalar;
use crate::hwsim::passes::{
    broadcast_to_tree::BroadcastToTreePass, downtiler::Downtiler, exp_silu_pass::SiluToExpPass, exp_taylor_pass::ExpToTaylorPass, partition_to_tree::PartitionToTreePass, reassemble_to_tree::ReassembleToTreePass
};

use dam::channel::ChannelID;

/// A graph of hardware simulation nodes.
pub type NodeVec = Vec<Box<dyn crate::hwsim::graph::nodes::Node>>;

/// Packing result: each group is (name, node indices, node types).
pub type PackedGroups = Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>;

pub fn parse_to_nodes_graph(
    program_graph: &ProgramGraph,
) -> Vec<Box<dyn crate::hwsim::graph::nodes::Node>> {
    let mut nodes: Vec<Box<dyn crate::hwsim::graph::nodes::Node>> = Vec::new();

    let mut input_channels: std::collections::HashMap<(u32, u32), Vec<ChannelID>> =
        std::collections::HashMap::new();
    let mut output_channels: std::collections::HashMap<(u32, u32), Vec<ChannelID>> =
        std::collections::HashMap::new();

    macro_rules! get_or_create_input {
        ($id:expr, $idx:expr) => {
            if !input_channels.contains_key(&($id, $idx))
                || input_channels.get(&($id, $idx)).unwrap().is_empty()
            {
                let cid = ChannelID::new();
                output_channels
                    .entry(($id, $idx))
                    .or_insert(Vec::new())
                    .push(cid);
                cid
            } else {
                input_channels.get_mut(&($id, $idx)).unwrap().pop().unwrap()
            }
        };
    }

    macro_rules! get_or_create_output {
        ($id:expr, $idx:expr) => {
            if !output_channels.contains_key(&($id, $idx))
                || output_channels.get(&($id, $idx)).unwrap().is_empty()
            {
                let cid = ChannelID::new();
                input_channels
                    .entry(($id, $idx))
                    .or_insert(Vec::new())
                    .push(cid);
                cid
            } else {
                output_channels
                    .get_mut(&($id, $idx))
                    .unwrap()
                    .pop()
                    .unwrap()
            }
        };
    }

    // First pass: create all channels based on operation IDs

    for operation in program_graph.operators.iter() {
        match &operation.op_type {
            Some(step_perf_ir_proto::operation::OpType::Unarymap(unary)) => {
                // Input channel
                let input = get_or_create_input!(unary.input_id, unary.stream_idx.unwrap_or(0));
                // Output channel
                let output = get_or_create_output!(operation.id, 0);

                let func = match (
                    unary.dtype_a.clone().unwrap().r#type.clone().unwrap(),
                    unary.dtype_b.clone().unwrap().r#type.clone().unwrap(),
                ) {
                    (Type::F32(_), Type::F32(_)) => {
                        let func_typed =
                            match unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::Silu(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::Silu(
                                                BaseOp::Variable(0, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::Exp(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::Exp(
                                                BaseOp::Variable(0, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::RowWiseSum(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::RowWiseSum(
                                                BaseOp::Variable(0, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                _ => {
                                    println!(
                                    "Unsupported unary operation ({:?}) for dtypes: {:?} to {:?}",
                                    unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap(),
                                    unary.dtype_a,
                                    unary.dtype_b
                                );
                                    continue;
                                }
                            };
                        func_typed
                    }
                    (Type::U64(_), Type::U64(_)) => {
                        let func_typed =
                            match unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::MulConstant(
                                    mul_constant,
                                ) => TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Mul(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Constant(Value::UInt(
                                                mul_constant.constant.unwrap() as u32,
                                            )),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                },
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::SubConstant(
                                    sub_constant,
                                ) => TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Sub(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Constant(Value::UInt(
                                                sub_constant.constant.unwrap() as u32,
                                            )),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                },
                                _ => {
                                    println!(
                                    "Unsupported unary operation ({:?}) for dtypes: {:?} to {:?}",
                                    unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap(),
                                    unary.dtype_a,
                                    unary.dtype_b
                                );
                                    continue;
                                }
                            };
                        func_typed
                    }
                    (Type::U64(_), Type::F32(_)) => {
                        let func_typed =
                            match unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::MaskRow(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::MaskRow(
                                                BaseOp::Variable(0, ValueType::UInt),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                _ => {
                                    println!(
                                    "Unsupported unary operation ({:?}) for dtypes: {:?} to {:?}",
                                    unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap(),
                                    unary.dtype_a,
                                    unary.dtype_b
                                );
                                    continue;
                                }
                            };
                        func_typed
                    }
                    _ => {
                        println!("func: {:?}", unary.func);
                        println!(
                            "Unsupported data types for unary operation: {:?} to {:?}",
                            unary.dtype_a, unary.dtype_b
                        );
                        continue;
                    }
                };

                nodes.push(Box::new(Map::new_with_tile_size(
                    vec![input],
                    output,
                    func,
                    to_symbolic(&unary.dtype_b),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Binarymap(binary)) => {
                // Input channels
                let input_1 =
                    get_or_create_input!(binary.input_id1, binary.stream_idx1.unwrap_or(0));
                let input_2 =
                    get_or_create_input!(binary.input_id2, binary.stream_idx2.unwrap_or(0));
                // Output channel
                // println!("Map {:?} output port: {:?}", binary, operation.id);
                let output = get_or_create_output!(operation.id, 0);

                let func = match (
                    binary.dtype_a.clone().unwrap().r#type.unwrap(),
                    binary.dtype_b.clone().unwrap().r#type.unwrap(),
                    binary.dtype_out.clone().unwrap().r#type.unwrap(),
                ) {
                    (Type::F32(dtype_in1), Type::F32(dtype_in2), Type::F32(dtype_out)) => {
                        let func_typed = match binary
                            .func
                            .as_ref()
                            .unwrap()
                            .elem_elem_fn
                            .as_ref()
                            .unwrap()
                        {
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Matmul(matmul) => {
                                println!("Matmul: Weight transposed? {}", matmul.weight_transposed);
                                if matmul.weight_transposed {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::MatmulT(
                                                BaseOp::Variable(0, ValueType::Float),
                                                BaseOp::Variable(1, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 2,
                                        n_outputs: 1,
                                    }
                                } else {
                                    panic!("Non-transposed matmul not supported yet!");
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Mul(_mul) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Mul(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Add(_add) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Add(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Div(_div) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Div(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::DynMatmul(matmul) => {
                                println!(
                                    "DynMatmul: Weight transposed? {}",
                                    matmul.weight_transposed
                                );
                                if matmul.weight_transposed {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::MatmulT(
                                                BaseOp::Variable(0, ValueType::Float),
                                                BaseOp::Variable(1, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 2,
                                        n_outputs: 1,
                                    }
                                } else {
                                    panic!("Non-transposed dynmatmul not supported yet!");
                                }
                            }
                            e => {
                                println!(
                                    "[BinaryMap] Unsupported func ({:?}) for dtypes: {:?}, {:?} to {:?}",
                                    e,
                                    dtype_in1,
                                    dtype_in2,
                                    dtype_out
                                );
                                continue;
                            }
                        };
                        func_typed
                    }
                    (Type::U64(dtype_in1), Type::U64(dtype_in2), Type::U64(dtype_out)) => {
                        let func_typed = match binary
                            .func
                            .as_ref()
                            .unwrap()
                            .elem_elem_fn
                            .as_ref()
                            .unwrap()
                        {
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Add(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Add(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            e => {
                                println!(
                                    "[BinaryMap] Unsupported func ({:?}) for dtypes: {:?}, {:?} to {:?}",
                                    e,
                                    dtype_in1,
                                    dtype_in2,
                                    dtype_out
                                );
                                continue;
                            }
                        };
                        func_typed
                    }
                    (Type::U64(dtype_in1), Type::U64(dtype_in2), Type::MultiHot(dtype_out)) => {
                        let func_typed = match binary
                            .func
                            .as_ref()
                            .unwrap()
                            .elem_elem_fn
                            .as_ref()
                            .unwrap()
                        {
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::IsEqual(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::IsEqual(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            e => {
                                println!(
                                    "[BinaryMap] Unsupported func ({:?}) for dtypes: {:?}, {:?} to {:?}",
                                    e,
                                    dtype_in1,
                                    dtype_in2,
                                    dtype_out
                                );
                                continue;
                            }
                        };
                        func_typed
                    }
                    e => {
                        println!(
                            "Unsupported binary operation: func({:?}), dtypes: {:?}",
                            binary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap(),
                            e
                        );
                        continue;
                    }
                };

                nodes.push(Box::new(Map::new_with_tile_size(
                    vec![input_1, input_2],
                    output,
                    func,
                    to_symbolic(&binary.dtype_out),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Broadcast(broadcast)) => {
                let input_channel =
                    get_or_create_input!(broadcast.input_id, broadcast.stream_idx.unwrap_or(0));
                let output_channels = (0..broadcast.num_consumers)
                    .map(|x| get_or_create_output!(operation.id, x))
                    .collect::<Vec<_>>();

                nodes.push(Box::new(Broadcast::new_with_tile_size(
                    input_channel,
                    output_channels,
                    to_symbolic(&broadcast.dtype),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Flatten(flatten)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(flatten.input_id, flatten.stream_idx.unwrap_or(0));
                // Output channel
                let cur_output = get_or_create_output!(operation.id, 0);
                let intermediates = (flatten.min_rank + 1..flatten.max_rank)
                    .map(|_| ChannelID::new())
                    .collect::<Vec<_>>();

                let mut all_channels = intermediates.clone();
                all_channels.insert(0, input_channel);
                all_channels.push(cur_output);

                for (i, rank) in (flatten.min_rank + 1..=flatten.max_rank).enumerate() {
                    nodes.push(Box::new(Flatten::new_with_tile_size(
                        all_channels[i],
                        all_channels[i + 1],
                        vec![rank as usize],
                        to_symbolic(&flatten.dtype),
                    )));
                }
            }
            Some(step_perf_ir_proto::operation::OpType::Reshape(reshape)) => {
                if reshape.add_outer_dim {
                    panic!("No support for add_outer_dim = True!");
                }

                // Input channel
                let input_channel =
                    get_or_create_input!(reshape.input_id, reshape.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                let reshape_node = Reshape::new_with_tile_size(
                    input_channel,
                    output_channel,
                    None,
                    vec![reshape.split_dim as usize],
                    vec![reshape.chunk_size as usize],
                    None,
                    to_symbolic(&reshape.dtype),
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
                let input_channel =
                    get_or_create_input!(rs_pad.input_id, rs_pad.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                // println!("Stream idx of rs_pad: {:?}", rs_pad.stream_idx);
                let pad_channel = rs_pad
                    .pad_func
                    .as_ref()
                    .map(|_| get_or_create_output!(operation.id, 1));

                let mut reshape_node = Reshape::new_with_tile_size(
                    input_channel,
                    output_channel,
                    pad_channel,
                    vec![rs_pad.split_dim as usize],
                    vec![rs_pad.chunk_size as usize],
                    None,
                    to_symbolic(&rs_pad.dtype),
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
                            step_perf_ir_proto::init_func::InitFn::DynEmpty(_dyn_empty) => {
                                panic!("Dynamic empty not supported yet!");
                            },
                        }
                    }
                }

                // println!("Build a ReshapePadStream variant of Reshape");

                // Create a Reshape node
                nodes.push(Box::new(reshape_node))
            }
            Some(step_perf_ir_proto::operation::OpType::Accum(accum)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(accum.input_id, accum.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create an Accum node
                let func = match accum.func.as_ref().unwrap().accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::accum_func::AccumFn::Add(_add) => TypelessFunction {
                        operations: vec![(
                            crate::hwsim::graph::function::Operation::Add(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float),
                            ),
                            vec![0],
                        )],
                        n_inputs: 2,
                        n_outputs: 1,
                    },
                    step_perf_ir_proto::accum_func::AccumFn::Matmul(matmul) => {
                        println!("Matmul: Weight transposed: {}", matmul.weight_transposed);
                        if matmul.weight_transposed {
                            TypelessFunction {
                                operations: vec![(
                                    crate::hwsim::graph::function::Operation::MatmulT(
                                        BaseOp::Variable(0, ValueType::Float),
                                        BaseOp::Variable(1, ValueType::Float),
                                    ),
                                    vec![0],
                                )],
                                n_inputs: 2,
                                n_outputs: 1,
                            }
                        } else {
                            panic!("Non-transposed matmul not supported yet!");
                        }
                    }
                    step_perf_ir_proto::accum_func::AccumFn::Mul(_mul) => TypelessFunction {
                        operations: vec![(
                            crate::hwsim::graph::function::Operation::Mul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float),
                            ),
                            vec![0],
                        )],
                        n_inputs: 2,
                        n_outputs: 1,
                    },
                    step_perf_ir_proto::accum_func::AccumFn::RetileCol(_retile_col) => {
                        TypelessFunction {
                            operations: vec![(
                                crate::hwsim::graph::function::Operation::RetileCol(
                                    BaseOp::Variable(0, ValueType::Float),
                                ),
                                vec![0],
                            )],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    }
                    step_perf_ir_proto::accum_func::AccumFn::RetileRow(_retile_row) => {
                        println!(
                            "Retiling: Tile/Row: {}, Tile/Col: {}",
                            accum.tile_row, accum.tile_col
                        );
                        println!("Input: {:?}, Output: {:?}", accum.input_id, operation.id);
                        TypelessFunction {
                            operations: vec![(
                                crate::hwsim::graph::function::Operation::RetileRow(
                                    BaseOp::Variable(0, ValueType::Float),
                                ),
                                vec![0],
                            )],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    }
                    _ => {
                        panic!(
                            "Unsupported accum operation: {:?}",
                            accum.func.as_ref().unwrap().accum_fn.as_ref().unwrap()
                        );
                    }
                };
                nodes.push(Box::new(Accum::new_with_tile_size(
                    vec![input_channel],
                    output_channel,
                    func,
                    accum.rank as usize,
                    Scalar::FP32(0.0),
                    to_symbolic(&accum.dtype_b),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Promote(promote)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(promote.input_id, promote.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Promote node
                nodes.push(Box::new(Promote::new_with_tile_size(
                    input_channel,
                    output_channel,
                    promote.promote_rank as usize,
                    to_symbolic(&promote.dtype),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::PromoteOuter(promote)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(promote.input_id, promote.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                println!("Creating PromoteOuter node...{}", operation.id);
                println!("dtype: {:?}", promote.dtype);
                // Create a Promote node
                nodes.push(Box::new(PromoteOuter::new_with_tile_size(
                    vec![input_channel],
                    output_channel,
                    to_symbolic(&promote.dtype),
                )))
            } /*
            Some(step_perf_ir_proto::operation::OpType::Bufferize(bufferize)) => {
            // Input channel
            let input_channel =
            get_or_create_input!(bufferize.input_id, bufferize.stream_idx.unwrap_or(0));
            // Output channel
            let output_channel = get_or_create_output!(operation.id, 0);

            // Create a Bufferize node
            nodes.push(Box::new(Bufferize::new(
            input_channel,
            output_channel,
            bufferize.rank as usize,
            )))
            }
             */
            Some(step_perf_ir_proto::operation::OpType::RepeatStatic(repeat)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(repeat.input_id, repeat.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a RepeatStatic node
                nodes.push(Box::new(RepeatStatic::new_with_tile_size(
                    input_channel,
                    repeat.repeat_factor as usize,
                    output_channel,
                    to_symbolic(&repeat.dtype),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::LinearOffChipLoad(load)) => {
                // Output channel (load produces output)
                let output_channel = get_or_create_output!(operation.id, 0);

                // The value is just a dummy value to specify the dtype
                let dtype = match load.dtype.as_ref().unwrap().r#type.as_ref().unwrap() {
                    Type::F32(_) => Scalar::FP32(0.0),
                    Type::U64(_) => Scalar::U64(0),
                    e => {
                        panic!("Unsupported dtype for OffChipLoad: {:?}", e);
                    }
                };
                // Create an AddressReader node for OffChipLoad
                nodes.push(Box::new(AddressReader::new_with_tile_size(
                    ChannelID::new(), // Dummy input (load doesn't have input)
                    output_channel,
                    // load.npy_path.clone(),
                    operation.id as usize,
                    [
                        SymTileDim::Static(load.tile_row as usize),
                        SymTileDim::Static(load.tile_col as usize),
                    ], // TODO: Could be wrong way around.
                    load.tensor_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    load.stride
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    load.out_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    load.transposed,
                    dtype,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::RandomOffChipStore(random_store)) => {
                let waddr_channel = get_or_create_input!(
                    random_store.waddr_id,
                    random_store.waddr_stream_idx.unwrap_or(0)
                );
                let wdata_channel = get_or_create_input!(
                    random_store.wdata_id,
                    random_store.wdata_stream_idx.unwrap_or(0)
                );

                // Output channel (load produces output)
                let output_channel = if random_store.has_done_stream {
                    get_or_create_output!(operation.id, 0)
                } else {
                    ChannelID::new() // Dummy output (store doesn't have output)
                };

                // The value is just a dummy value to specify the dtype
                let dtype = match random_store
                    .wdata_dtype
                    .as_ref()
                    .unwrap()
                    .r#type
                    .as_ref()
                    .unwrap()
                {
                    Type::F32(_) => Scalar::FP32(0.0),
                    Type::U64(_) => Scalar::U64(0),
                    e => {
                        panic!("Unsupported dtype for OffChipLoad: {:?}", e);
                    }
                };
                // Create a RandomAddressWriter node for RandomOffChipStore
                nodes.push(Box::new(RandomAddressWriter::new_with_tile_size(
                    vec![wdata_channel, waddr_channel],
                    output_channel,
                    operation.id as usize,
                    [
                        SymTileDim::Static(random_store.tile_row as usize),
                        SymTileDim::Static(random_store.tile_col as usize),
                    ], // TODO: Could be wrong way around.
                    random_store
                        .tensor_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    random_store.base_addr_byte as usize,
                    dtype,
                    None,
                    None,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::RandomOffChipLoad(random_load)) => {
                let input_channel = get_or_create_input!(
                    random_load.raddr_id,
                    random_load.raddr_stream_idx.unwrap_or(0)
                );

                // Output channel (load produces output)
                let output_channel = get_or_create_output!(operation.id, 0);

                // The value is just a dummy value to specify the dtype
                let dtype = match random_load.dtype.as_ref().unwrap().r#type.as_ref().unwrap() {
                    Type::F32(_) => Scalar::FP32(0.0),
                    Type::U64(_) => Scalar::U64(0),
                    e => {
                        panic!("Unsupported dtype for OffChipLoad: {:?}", e);
                    }
                };
                // Create a RandomAddressReader node for RandomOffChipLoad
                nodes.push(Box::new(RandomAddressReader::new_with_tile_size(
                    input_channel,
                    output_channel,
                    operation.id as usize,
                    [
                        SymTileDim::Static(random_load.tile_row as usize),
                        SymTileDim::Static(random_load.tile_col as usize),
                    ], // TODO: Could be wrong way around.
                    random_load
                        .tensor_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    random_load.base_addr_byte as usize,
                    dtype,
                    None,
                    None,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::OffChipStore(store)) => {
                // Input channel (store consumes input)
                let input_channel =
                    get_or_create_input!(store.input_id, store.stream_idx.unwrap_or(0));

                let dtype = match store.dtype.as_ref().unwrap().r#type.as_ref().unwrap() {
                    Type::F32(_) => Scalar::FP32(0.0),
                    Type::U64(_) => Scalar::U64(0),
                    e => {
                        panic!("Unsupported dtype for OffChipLoad: {:?}", e);
                    }
                };

                // Create an AddressWriter node for OffChipStore
                nodes.push(Box::new(AddressWriter::new_with_tile_size(
                    input_channel,
                    ChannelID::new(), // Dummy output (store doesn't have output)
                    operation.id as usize,
                    to_symbolic(&store.dtype),
                    store
                        .tensor_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    dtype,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::BinarymapAccum(accum)) => {
                // Input channels
                let input_channel1 =
                    get_or_create_input!(accum.input_id1, accum.stream_idx1.unwrap_or(0));
                let input_channel2 =
                    get_or_create_input!(accum.input_id2, accum.stream_idx2.unwrap_or(0));
                // Output channel
                let intermediate_channel = ChannelID::new();
                let output_channel = get_or_create_output!(operation.id, 0);

                let (map_fn, map_tile_size, accum_fn, accum_tile_size) =
                    match accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap() {
                        step_perf_ir_proto::map_accum_func::MapAccumFn::Matmul(matmul) => {
                            let map_fn_matmul = match matmul.weight_transposed {
                                true => TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::MatmulT(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                },
                                false => panic!("Non-transposed matmul not supported yet!"),
                            };
                            (
                                map_fn_matmul,
                                to_symbolic(&accum.dtype_a),
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Add(
                                            crate::hwsim::graph::function::BaseOp::Variable(
                                                0,
                                                crate::hwsim::graph::function::ValueType::Float,
                                            ),
                                            crate::hwsim::graph::function::BaseOp::Variable(
                                                1,
                                                crate::hwsim::graph::function::ValueType::Float,
                                            ),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                },
                                to_symbolic(&accum.dtype_b),
                            )
                        }
                        step_perf_ir_proto::map_accum_func::MapAccumFn::DynMatmul(dyn_matmul) => {
                            let map_accum_fn = match dyn_matmul.weight_transposed {
                                true => TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::MatmulT(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                },
                                false => panic!("Non-transposed dynmatmul not supported yet!"),
                            };

                            (
                                map_accum_fn,
                                to_symbolic(&accum.dtype_a),
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Add(
                                            crate::hwsim::graph::function::BaseOp::Variable(
                                                0,
                                                crate::hwsim::graph::function::ValueType::Float,
                                            ),
                                            crate::hwsim::graph::function::BaseOp::Variable(
                                                1,
                                                crate::hwsim::graph::function::ValueType::Float,
                                            ),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                },
                                to_symbolic(&accum.dtype_b),
                            )
                        }
                        // _ => {
                        //     panic!(
                        //         "Unsupported map accum operation: {:?}",
                        //         accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap()
                        //     );
                        // }
                    };

                nodes.push(Box::new(Map::new_with_tile_size(
                    vec![input_channel1, input_channel2],
                    intermediate_channel,
                    map_fn,
                    map_tile_size,
                )));
                nodes.push(Box::new(Accum::new_with_tile_size(
                    vec![intermediate_channel],
                    output_channel,
                    accum_fn,
                    accum.rank as usize,
                    Scalar::FP32(0.0),
                    accum_tile_size,
                )))

                // println!("BinarymapAccum: Matmul weight transposed? {}", accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap());
            }
            Some(step_perf_ir_proto::operation::OpType::FlatPartition(partition)) => {
                // Input channel
                let input_channel = get_or_create_input!(
                    partition.input_id,
                    partition.input_stream_idx.unwrap_or(0)
                );
                let sel_channel = get_or_create_input!(
                    partition.control_id,
                    partition.control_stream_idx.unwrap_or(0)
                );
                // Output channel
                let output_channels = (0..partition.num_consumers)
                    .map(|i| get_or_create_output!(operation.id, i))
                    .collect::<Vec<_>>();

                // Create a Partition node
                nodes.push(Box::new(Partition::new_with_tile_size(
                    input_channel,
                    sel_channel,
                    output_channels,
                    partition.partition_rank as usize,
                    to_symbolic(&partition.input_dtype),
                    0,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::FlatReassemble(reassemble)) => {
                // Input channels (use first input from list)
                let input_channels = reassemble
                    .input_id_list
                    .iter()
                    .zip(reassemble.input_stream_idx_list.iter())
                    .map(|(id, idx)| {
                        let idx = if *idx < 0 { 0 } else { *idx };
                        // println!("Reassemble from {id}, {idx}");
                        get_or_create_input!(*id, idx as u32)
                    })
                    .collect::<Vec<_>>();
                let select_channel = get_or_create_input!(
                    reassemble.control_id,
                    reassemble.control_stream_idx.unwrap_or(0)
                );
                let output_channel = get_or_create_output!(operation.id, 0);

                let control_n = match reassemble
                    .control_dtype
                    .as_ref()
                    .unwrap()
                    .r#type
                    .as_ref()
                    .unwrap()
                {
                    Type::MultiHot(n) => n.width as usize,
                    _ => {
                        panic!("Unsupported control dtype for FlatReassemble")
                    }
                };

                // Create a Reassemble node for FlatReassemble
                nodes.push(Box::new(Reassemble::new_with_tile_size(
                    input_channels,
                    select_channel,
                    output_channel,
                    reassemble.reassemble_rank as usize,
                    to_symbolic(&reassemble.input_dtype),
                    3,
                    vec![],
                    0,
                    control_n,
                )))
            }
            /*
            Some(step_perf_ir_proto::operation::OpType::Streamify(streamify)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(streamify.input_id, streamify.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Streamify node
                nodes.push(Box::new(Streamify::new(input_channel, output_channel)))
            }
            */
            Some(step_perf_ir_proto::operation::OpType::FlatmapFilterRowStreamify(streamify)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(streamify.input_id, streamify.stream_idx.unwrap_or(0));
                let mask_channel =
                    get_or_create_input!(streamify.mask_id, streamify.mask_stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                // println!("Mask id: {:?}", streamify.mask_id);

                // Create a Streamify node
                nodes.push(Box::new(RetileStreamify::new_with_tile_size(
                    input_channel,
                    output_channel,
                    true,
                    Some(mask_channel),
                    to_symbolic(&streamify.dtype),
                )))
            }
            /*
            Some(step_perf_ir_proto::operation::OpType::DynStreamify(dyn_streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(
                    dyn_streamify.input_id,
                    dyn_streamify.ref_stream_idx.unwrap_or(0)
                );
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a Streamify node
                nodes.push(Box::new(Streamify::new(input_channel, output_channel)))
            }
            Some(step_perf_ir_proto::operation::OpType::PrinterContext(printer)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(printer.input_id, printer.stream_idx.unwrap_or(0));

                // Create a simple Map node for PrinterContext (just pass through)
                let func = TypelessFunction {
                    operations: vec![(
                        crate::hwsim::graph::function::Operation::Add(
                            crate::hwsim::graph::function::BaseOp::Variable(
                                0,
                                crate::hwsim::graph::function::ValueType::Float,
                            ),
                            crate::hwsim::graph::function::BaseOp::Variable(
                                0,
                                crate::hwsim::graph::function::ValueType::Float,
                            ),
                        ),
                        vec![],
                    )],
                    n_inputs: 1,
                    n_outputs: 1,
                };
                // TODO: tf?
                nodes.push(Box::new(Map::new(
                    vec![input_channel],
                    ChannelID::new(), // Dummy output
                    func,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::ConsumerContext(consumer)) => {
                let input_channel =
                    get_or_create_input!(consumer.input_id, consumer.stream_idx.unwrap_or(0));

                // Create a simple Map node for ConsumerContext (just pass through)
                let func = TypelessFunction {
                    operations: vec![(
                        crate::hwsim::graph::function::Operation::Add(
                            crate::hwsim::graph::function::BaseOp::Variable(
                                0,
                                crate::hwsim::graph::function::ValueType::Float,
                            ),
                            crate::hwsim::graph::function::BaseOp::Variable(
                                0,
                                crate::hwsim::graph::function::ValueType::Float,
                            ),
                        ),
                        vec![],
                    )],
                    n_inputs: 1,
                    n_outputs: 1,
                };

                nodes.push(Box::new(Map::new(
                    vec![input_channel],
                    ChannelID::new(), // Dummy output
                    func,
                )))
            }*/
            Some(step_perf_ir_proto::operation::OpType::SelectGen(select_gen)) => {
                // SelectGen doesn't have input_id, skip for now
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a SelectGen node
                nodes.push(Box::new(SelectGen::new_with_tile_size(
                    ChannelID::new(),
                    output_channel,
                    operation.id as usize,
                    to_symbolic(&select_gen.dtype),
                    select_gen
                        .tensor_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::MetadataGen(metadata_gen)) => {
                // MetadataGen doesn't have input_id, skip for now
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a MetadataGen node
                nodes.push(Box::new(MetaDataGen::new_with_tile_size(
                    ChannelID::new(),
                    output_channel,
                    operation.id as usize,
                    to_symbolic(&metadata_gen.dtype),
                    metadata_gen
                        .tensor_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::LinearOffChipLoadRef(load_ref)) => {
                // Output channel
                let input_channel =
                    get_or_create_input!(load_ref.ref_id, load_ref.ref_stream_idx.unwrap_or(0));
                let output_channel = get_or_create_output!(operation.id, 0);

                // dyn_load.stride;
                // dyn_load.tensor_shape_tiled;
                // dyn_load.par_dispatch; // TODO: How many parallel requests between memory & hbm are allowed (probably can disregard this for now)
                let dtype = match load_ref.dtype.as_ref().unwrap().r#type.as_ref().unwrap() {
                    Type::F32(_) => Scalar::FP32(0.0),
                    Type::U64(_) => Scalar::U64(0),
                    e => {
                        panic!("Unsupported dtype for OffChipLoad: {:?}", e);
                    }
                };

                // Create an AddressReaderRef node for LinearOffChipLoadRef
                nodes.push(Box::new(AddressReaderRef::new_with_tile_size(
                    input_channel,
                    output_channel,
                    next_id(),
                    operation.id as usize,
                    [
                        SymTileDim::Static(load_ref.tile_row as usize),
                        SymTileDim::Static(load_ref.tile_col as usize),
                    ],
                    load_ref.transposed,
                    load_ref
                        .tensor_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    load_ref
                        .stride
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    load_ref
                        .out_shape_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    load_ref.trigger_rank as usize,
                    dtype,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::ExpandRef(expand_ref)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(expand_ref.input_id, expand_ref.stream_idx.unwrap_or(0));
                let ref_channel =
                    get_or_create_input!(expand_ref.ref_id, expand_ref.ref_stream_idx.unwrap_or(0));
                // Output channel

                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a ExpandRef node
                nodes.push(Box::new(ExpandRef::new_with_tile_size(
                    input_channel,
                    ref_channel,
                    expand_ref.expand_rank as usize,
                    output_channel,
                    to_symbolic(&expand_ref.dtype),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::FlatmapCounter(flatmap_counter)) => {
                // Input channel
                let input_channel = get_or_create_input!(
                    flatmap_counter.input_id,
                    flatmap_counter.stream_idx.unwrap_or(0)
                );
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a FlatmapCounter node
                nodes.push(Box::new(FlatmapCounter::new_with_tile_size(
                    input_channel,
                    output_channel,
                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::RepeatRef(repeat_ref)) => {
                // Input channel
                let input_channel = get_or_create_input!(
                    repeat_ref.input_id,
                    repeat_ref.input_stream_idx.unwrap_or(0)
                );
                let ref_channel =
                    get_or_create_input!(repeat_ref.ref_id, repeat_ref.ref_stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                // Create a RepeatRef node
                nodes.push(Box::new(RepeatRef::new_with_tile_size(
                    input_channel,
                    ref_channel,
                    output_channel,
                    repeat_ref.rank as usize,
                    to_symbolic(&repeat_ref.dtype),
                )))
            }
            /*
            Some(step_perf_ir_proto::operation::OpType::DynLinearOffChipLoad(dyn_load)) => {
                todo!("TODO: This is an actual dynamic-shaped tensor. ")
            }
            Some(step_perf_ir_proto::operation::OpType::DynLinearOffChipLoad(dyn_load)) => {
                todo!("TODO: This is an actual dynamic-shaped tensor. ")
            }
            Some(step_perf_ir_proto::operation::OpType::RetileStreamify(retile_streamify)) => {
                // Input channel
                let input_channel = get_or_create_input!(
                    retile_streamify.input_id,
                    retile_streamify.stream_idx.unwrap_or(0)
                );
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                assert!(
                    !retile_streamify.filter_mask,
                    "If retilestreamify has a filter mask, it should have an extra output channel"
                );

                // Create a Streamify node
                nodes.push(Box::new(RetileStreamify::new(
                    input_channel,
                    output_channel,
                    retile_streamify.split_row,
                    None,
                )))
            }*/
            _ => {
                println!("Unsupported operation type: {:?}", operation.op_type);
                // panic!("Unsupported operation type: {:?}", operation.op_type);
            }
        }
    }

    nodes
}

/// Load a protobuf file, parse it, downtile, and run cleanup passes
/// to produce a graph ready for packing.
pub fn prepare_graph_for_packing(file_name: &str) -> NodeVec {
    use prost::Message;
    use std::fs;

    println!("Preparing graph for packing: {file_name}");

    let file_contents = fs::read(file_name).expect("failed to read pb");
    let program_graph = ProgramGraph::decode(file_contents.as_slice())
        .expect("failed to decode ProgramGraph");

    let mut nodes = parse_to_nodes_graph(&program_graph);

    // Transform into hardware tile size
    let hardware_tile_size = 16;
    let par_factor = 4;
    nodes = Downtiler::downtile(nodes, hardware_tile_size, par_factor);

    // Cleanup passes: replace silu/exp with Taylor expansions
    nodes = SiluToExpPass::run(nodes);
    nodes = ExpToTaylorPass::run(nodes);

    // Reduce high fan-out/fan-in to tree structures
    let max_fan = 3;
    nodes = PartitionToTreePass::run(nodes, max_fan);
    nodes = ReassembleToTreePass::run(nodes, max_fan);
    nodes = BroadcastToTreePass::run(nodes, max_fan);

    nodes
}

/// Run the packing pass on a prepared graph.
/// Returns the (possibly modified) nodes and the packed groups.
pub fn run_packing(nodes: NodeVec, csv_filename: &str) -> (NodeVec, PackedGroups) {
    use crate::hwsim::passes::packed_packing::rescore_and_display;

    println!("Running pack_graph...");
    rescore_and_display(nodes, csv_filename)
}

/// Write a DOT graph with packed groups highlighted in unique colors.
pub fn write_packing_dot(file_name: &str, nodes: &NodeVec, packed_groups: &PackedGroups) {
    use crate::hwsim::dot::graph_dot::DotGenerator;
    use std::collections::HashMap;

    let mut dot_gen = DotGenerator::new(false);
    dot_gen.generate_dot_graph(nodes, None);
    let mut dot_content = dot_gen.to_string();

    // Generate a unique color for each group using HSV color space
    fn generate_color(index: usize, total: usize) -> String {
        let passes = vec![
            (0.9, 0.95),
            (0.7, 0.95),
            (0.5, 0.95),
            (0.95, 0.85),
            (0.7, 0.85),
            (0.5, 0.85),
            (0.9, 0.7),
            (0.7, 0.7),
            (0.85, 0.6),
            (0.6, 0.75),
        ];

        let pass_idx = index / (total / passes.len().max(1) + 1);
        let (saturation, value) = passes[pass_idx % passes.len()];

        let hues_per_pass = (total as f32 / passes.len() as f32).ceil() as usize;
        let hue_idx = index % hues_per_pass;
        let hue = (hue_idx as f32 * 360.0 / hues_per_pass as f32) % 360.0;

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

    // Create a map of node_idx -> (group_idx, group_size)
    let mut node_to_group: HashMap<usize, (usize, usize)> = HashMap::new();
    for (group_idx, (_name, indices, _types)) in packed_groups.iter().enumerate() {
        let group_size = indices.len();
        for &idx in indices {
            node_to_group.insert(idx, (group_idx, group_size));
        }
    }

    println!(
        "Highlighting {} packed nodes across {} groups...",
        node_to_group.len(),
        packed_groups.len()
    );

    // Count non-singleton groups for color generation
    let non_singleton_groups: Vec<usize> = packed_groups
        .iter()
        .enumerate()
        .filter(|(_, (_name, indices, _))| indices.len() > 1)
        .map(|(idx, _)| idx)
        .collect();

    println!("Non-singleton groups: {}", non_singleton_groups.len());

    // Modify the DOT content to highlight packed nodes
    for (&node_idx, &(group_idx, group_size)) in &node_to_group {
        let color = if group_size == 1 {
            "lightgrey".to_string()
        } else {
            let position = non_singleton_groups
                .iter()
                .position(|&g| g == group_idx)
                .unwrap();
            generate_color(position, non_singleton_groups.len())
        };

        let search_pattern = format!("  {} [label=", node_idx);

        if let Some(start_pos) = dot_content.find(&search_pattern) {
            if let Some(relative_end) = dot_content[start_pos..].find("\"];") {
                let end_pos = start_pos + relative_end;
                let insertion_point = end_pos + 1;
                let style_attrs =
                    format!(", style=filled, fillcolor=\"{}\", penwidth=2", color);
                dot_content.insert_str(insertion_point, &style_attrs);

                if group_idx % 20 == 0 {
                    println!(
                        "  Highlighted node {} (group {}, size {})",
                        node_idx, group_idx, group_size
                    );
                }
            } else {
                println!("  Could not find closing bracket for node {}", node_idx);
            }
        } else {
            println!("  Could not find node {} in DOT content", node_idx);
        }
    }

    println!("\nWriting highlighted DOT graph...");
    let dot_path = format!("{}_packing.dot", file_name);
    match std::fs::write(&dot_path, &dot_content) {
        Ok(_) => println!("Successfully wrote {}", dot_path),
        Err(e) => eprintln!("Failed to write {}: {}", dot_path, e),
    }
}

/// Write a text summary of the packing groups to a file.
pub fn write_packing_summary(file_name: &str, packed_groups: &PackedGroups) {
    let packing_summary = packed_groups
        .iter()
        .enumerate()
        .map(|(idx, (_name, indices, types))| {
            format!("Group {}: {:?}\n  Nodes: {:?}", idx, types, indices)
        })
        .collect::<Vec<_>>()
        .join("\n\n");

    let summary_path = format!("{}_packing.txt", file_name);
    match std::fs::write(&summary_path, packing_summary) {
        Ok(_) => println!("Successfully wrote {}", summary_path),
        Err(e) => eprintln!("Failed to write {}: {}", summary_path, e),
    }
}

/// Run CGRA placement on packed groups and print results.
pub fn run_placement(
    file_name: &str,
    nodes: &NodeVec,
    packed_groups: &PackedGroups,
) -> crate::hwsim::passes::placer::PlacementResult {
    use crate::hwsim::passes::placer::{
        self, AnnealConfig, CgraFabric, PlacementProblem, TileType,
    };
    use TileType::*;

    let (groups, connections) = placer::extract_problem(nodes, packed_groups);
    let cluster_membership = placer::single_cluster(&groups);

    let mut demand: std::collections::HashMap<TileType, usize> = std::collections::HashMap::new();
    for g in &groups {
        *demand.entry(g.tile_type).or_insert(0) += 1;
    }

    // Fixed column layout matching the BSV ModernHeteroSystem hardware:
    //
    //  col:   0          1     2     3      4
    // row 0: [Reserved]  CU    MU    MMU    PMU
    // row 1:  IO         CU    MU    MMU    PMU
    // row 2:  IO         CU    MU    MMU    PMU
    //  ...   ...        ...   ...   ...    ...
    //
    // (0,0) is the preemption table in hardware — no group placed there.
    // Row count scales to fit the program's demand while keeping the
    // column structure fixed (IO | CU | MU | MMU | PMU).
    use TileType::Reserved;
    let io_need = demand.get(&IO).copied().unwrap_or(0);
    let cu_need = demand.get(&CU).copied().unwrap_or(0);
    let mu_need = demand.get(&MU).copied().unwrap_or(0);
    let mmu_need = demand.get(&MMU).copied().unwrap_or(0);
    let pmu_need = demand.get(&PMU).copied().unwrap_or(0);
    let n_data_rows = io_need
        .max(cu_need.saturating_sub(1))
        .max(mu_need.saturating_sub(1))
        .max(mmu_need.saturating_sub(1))
        .max(pmu_need.saturating_sub(1))
        .max(5);
    let row_0 = vec![Reserved, CU, MU, MMU, PMU];
    let standard_row = vec![IO, CU, MU, MMU, PMU];
    let grid: Vec<Vec<TileType>> = std::iter::once(row_0)
        .chain(std::iter::repeat(standard_row).take(n_data_rows))
        .collect();
    let rows = grid.len();
    let cols_count = grid[0].len();
    let fabric = CgraFabric::new(grid);

    let type_counts = fabric.type_counts();
    for (&ty, &need) in &demand {
        if ty == Reserved { continue; }
        let have = type_counts.get(&ty).copied().unwrap_or(0);
        assert!(
            have >= need,
            "Fabric has {} {:?} tiles but {} groups need it",
            have, ty, need
        );
    }

    println!("\n========================================");
    println!("CGRA Placement for {}", file_name);
    println!("========================================");
    println!("Fabric: {}x{} (fixed ModernHeteroSystem, {} tiles)", rows, cols_count, rows * cols_count);
    println!("Type demand: {:?}", demand);

    let problem = PlacementProblem {
        fabric: fabric.clone(),
        groups: groups.clone(),
        connections,
        cluster_membership,
    };

    let config = AnnealConfig {
        max_seconds: 300.0,
        fixed_fabric: true,
        ..Default::default()
    };
    let result = placer::anneal_with_config(&problem, &config);

    let final_fabric = result.final_fabric.as_ref().unwrap_or(&fabric);
    result.print_ascii(final_fabric, &groups);
    let mut viz_problem = problem.clone();
    viz_problem.fabric = final_fabric.clone();
    result.print_congestion_heatmap(&viz_problem);
    result.print_cost_history();

    let base = file_name.replace(".pb", "");
    result.write_cost_csv(&format!("{}_placement_cost.csv", base));
    result.write_dot_files(&format!("{}_placement", base), &viz_problem);

    result
}

/// Generate templates and emit Bluespec code from packed groups.
pub fn run_bluespec_codegen(
    file_name: &str,
    hardware_tile_size: usize,
    nodes: &NodeVec,
    packed_groups: &PackedGroups,
    placement: &std::collections::HashMap<usize, (usize, usize)>,
) {
    use crate::hwsim::passes::{
        packed_codegen::ConvertPackedToDynamicBluespecPass,
        template_gen::GenerateTemplatesPass,
    };

    // Only regenerate templates when the packing changes
    let tpl = GenerateTemplatesPass::new("");
    tpl.run_if_changed_from_groups(packed_groups);

    let mut packed_pass = ConvertPackedToDynamicBluespecPass::new(
        hardware_tile_size,
        file_name.replace(".pb", "").to_string() + "/",
    );
    packed_pass.convert_to_bluespec(nodes, packed_groups, placement);
}


#[cfg(test)]
mod test {
    use std::fs;

    use prost::Message;

    use super::*;

    // ======== Dynamic Tiling (MoE) ========
    #[test]
    fn parse_and_compile_mixtral_dynamic() {
        // let file_name = "hwsim_small_mixtral_dyn_timing_tile_size_graph2.pb";

        let file_name = "examples/small_mixtral_dyn_tile_b64_1103.pb";
        // parse_and_compile(file_name);
        // let hwtile_size = 16;
        parse_and_compile(file_name);
    }
    
    #[test]
    fn parse_and_compile_small_mixtral_16_static() {
        // let file_name = "hwsim_small_mixtral_dyn_timing_tile_size_graph2.pb";

        let file_name = "examples/small_mixtral_static_16_b64_1103.pb";
        // parse_and_compile(file_name);
        // let hwtile_size = 16;
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_small_mixtral_64_static() {
        // let file_name = "hwsim_small_mixtral_dyn_timing_tile_size_graph2.pb";

        let file_name = "examples/small_mixtral_static_64_b64_1103.pb";
        // parse_and_compile(file_name);
        // let hwtile_size = 16;
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_attention_dynamic_seq_length() {
        // let file_name = "hwsim_small_mixtral_dyn_timing_tile_size_graph2.pb";
        let file_name = "examples/attention_dynamic_seq_len.pb";
        // parse_and_compile(file_name);
        // let hwtile_size = 16;
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_simple_gemm() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::parse_and_compile_simple_gemm --exact --show-output
        let file_name = "examples/simple_gemm_hwsim_1103.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_paper_example() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::parse_and_compile_simple_gemm --exact --show-output
        let file_name = "examples/simple_plot_example.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_partition() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::parse_and_compile_partition --exact --show-output
        let file_name = "examples/simple_partition_1101.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn parse_and_compile_reassemble() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::parse_and_compile_reassemble --exact --show-output
        let file_name = "examples/simple_reassemble_1101.pb";
        parse_and_compile(file_name);
    }

    #[test]
    fn compile_parallel_gemm_par2() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::compile_parallel_gemm_par2 --exact --show-output
        use dam::channel::ChannelID;
        use crate::hwsim::{
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{AddressReader, AddressWriter, Map, Node},
                tile::SymTileDim,
            },
            passes::downtiler::Downtiler,
            scalar::Scalar,
        };

        let hardware_tile_size = 16;
        let par_factor = 2;
        let output_name = "examples/parallel_gemm_par2.pb";

        // A: logical tile [32, 16] (M=32, K=16), just 2 tiles in batch dim
        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            in_a,
            out_a,
            0,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(2)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(2)],
            false,
            Scalar::FP32(0.0),
        );

        // B: logical tile [32, 16] (N=32, K=16), just 2 tiles in batch dim
        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            in_b,
            out_b,
            1,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(2)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(2)],
            false,
            Scalar::FP32(0.0),
        );

        // MatmulT: C = A * B^T, output tile [32, 32]
        let out_c = ChannelID::new();
        let matmul = Map::new_with_tile_size(
            vec![out_a, out_b],
            out_c,
            TypelessFunction {
                operations: vec![(
                    Operation::MatmulT(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            [SymTileDim::Static(32), SymTileDim::Static(32)],
        );

        // Writer for C
        let out_final = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            out_c,
            out_final,
            2,
            [SymTileDim::Static(32), SymTileDim::Static(32)],
            vec![SymTileDim::Static(2)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(a),
            Box::new(b),
            Box::new(matmul),
            Box::new(writer),
        ];

        // Downtile with par_factor=2
        let mut nodes = Downtiler::downtile(nodes, hardware_tile_size, par_factor);

        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(
                &nodes,
                None,
                &format!("{}_after_downtile.dot", output_name),
                false,
            );
        }

        let (nodes, packed_groups) =
            run_packing(nodes, "packing_sweep_results_multi_detailed.csv");

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        let placement = run_placement(output_name, &nodes, &packed_groups);

        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, &placement.state.pos);

        println!("Parallel GEMM par2 compiled successfully!");
        println!("BSV output: examples/parallel_gemm_par2/PackedConfigs.bsv");
    }

    /// Build a chain of `n_gemms` serial GEMMs, downtile with `par_factor`,
    /// and run cleanup passes.  Returns the ready-to-pack node vec.
    fn build_gemm_chain(
        n_gemms: usize,
        par_factor: usize,
        hardware_tile_size: usize,
        output_name: &str,
    ) -> NodeVec {
        use dam::channel::ChannelID;
        use crate::hwsim::{
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{AddressReader, AddressWriter, Map, Node},
                tile::SymTileDim,
            },
            passes::downtiler::Downtiler,
            scalar::Scalar,
        };

        let spatial = par_factor * hardware_tile_size;
        let tile = SymTileDim::Static(spatial);
        let k_first = SymTileDim::Static(hardware_tile_size);
        let batch = vec![SymTileDim::Static(2)];
        let stride = vec![SymTileDim::Static(1)];
        let out_shape = vec![SymTileDim::Static(2)];

        let mut nodes: Vec<Box<dyn Node>> = Vec::new();

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_a, out_a, 0,
            [tile.clone(), k_first.clone()],
            batch.clone(), stride.clone(), out_shape.clone(),
            false, Scalar::FP32(0.0),
        )));

        let mut prev_output = out_a;

        for i in 0..n_gemms {
            let in_b = ChannelID::new();
            let out_b = ChannelID::new();
            let b_k = if i == 0 { k_first.clone() } else { tile.clone() };
            nodes.push(Box::new(AddressReader::new_with_tile_size(
                in_b, out_b, i + 1,
                [tile.clone(), b_k],
                batch.clone(), stride.clone(), out_shape.clone(),
                false, Scalar::FP32(0.0),
            )));

            let out_c = ChannelID::new();
            nodes.push(Box::new(Map::new_with_tile_size(
                vec![prev_output, out_b],
                out_c,
                TypelessFunction {
                    operations: vec![(
                        Operation::MatmulT(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
                [tile.clone(), tile.clone()],
            )));

            prev_output = out_c;
        }

        let out_final = ChannelID::new();
        nodes.push(Box::new(AddressWriter::new_with_tile_size(
            prev_output, out_final,
            n_gemms + 1,
            [tile.clone(), tile.clone()],
            batch.clone(),
            Scalar::FP32(0.0),
        )));

        let mut nodes = Downtiler::downtile(nodes, hardware_tile_size, par_factor);

        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(
                &nodes, None,
                &format!("{}_after_downtile.dot", output_name),
                false,
            );
        }

        nodes
    }

    #[test]
    fn build_gemm_programs_dot() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::build_gemm_programs_dot --exact --show-output
        let hardware_tile_size = 16;

        println!("=== Building Program A: 4-GEMM chain, par_factor=2 ===");
        let _nodes_a = build_gemm_chain(4, 2, hardware_tile_size, "examples/gemm_chain_4x_par2");

        println!("\n=== Building Program B: single GEMM, par_factor=4 ===");
        let _nodes_b = build_gemm_chain(1, 4, hardware_tile_size, "examples/gemm_single_par4");

        println!("\nDOT files written. Convert with dot -Tpdf.");
    }

    #[test]
    fn co_optimize_gemm_fabric_16() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::co_optimize_gemm_fabric_16 --exact --show-output
        use crate::hwsim::passes::placer::{
            self, AnnealConfig, CgraFabric, PlacementProblem, TileType,
        };
        use TileType::*;
        use std::collections::HashMap;

        let hardware_tile_size = 16;

        // --- Program A: 4 serial GEMMs, par_factor=2 ---
        println!("=== Building Program A: 4-GEMM chain, par_factor=2 ===");
        let nodes_a = build_gemm_chain(4, 2, hardware_tile_size, "examples/gemm_chain_4x_par2.pb");
        let (nodes_a, groups_a) = run_packing(nodes_a, "packing_sweep_results_multi_detailed.csv");
        write_packing_summary("examples/gemm_chain_4x_par2.pb", &groups_a);

        // --- Program B: 1 GEMM, par_factor=4 ---
        println!("\n=== Building Program B: single GEMM, par_factor=4 ===");
        let nodes_b = build_gemm_chain(1, 4, hardware_tile_size, "examples/gemm_single_par4.pb");
        let (nodes_b, groups_b) = run_packing(nodes_b, "packing_sweep_results_multi_detailed.csv");
        write_packing_summary("examples/gemm_single_par4.pb", &groups_b);

        let (grps_a, conns_a) = placer::extract_problem(&nodes_a, &groups_a);
        let (grps_b, conns_b) = placer::extract_problem(&nodes_b, &groups_b);

        let mut demand_a: HashMap<TileType, usize> = HashMap::new();
        for g in &grps_a { *demand_a.entry(g.tile_type).or_default() += 1; }
        let mut demand_b: HashMap<TileType, usize> = HashMap::new();
        for g in &grps_b { *demand_b.entry(g.tile_type).or_default() += 1; }
        println!("\nProgram A: {} groups, {} connections — {:?}", grps_a.len(), conns_a.len(), demand_a);
        println!("Program B: {} groups, {} connections — {:?}", grps_b.len(), conns_b.len(), demand_b);

        // Build initial fabric: square 9x9 = 81 tiles
        let tile_types = [IO, CU, MU, MMU, PMU];
        let grid_side = 9usize;
        let total_tiles = grid_side * grid_side;
        let mut min_needed: HashMap<TileType, usize> = HashMap::new();
        for &ty in &tile_types {
            let na = demand_a.get(&ty).copied().unwrap_or(0);
            let nb = demand_b.get(&ty).copied().unwrap_or(0);
            min_needed.insert(ty, na.max(nb));
        }
        let needed_sum: usize = min_needed.values().sum();
        assert!(needed_sum <= total_tiles,
            "Need {} tiles but only have {}", needed_sum, total_tiles);
        let spare = total_tiles - needed_sum;
        println!("\nSquare chip: {}x{} = {} tiles", grid_side, grid_side, total_tiles);
        println!("Min tiles per type (max across programs): {:?}", min_needed);
        println!("Spare tiles to distribute: {}", spare);

        let mut flat_tiles: Vec<TileType> = Vec::with_capacity(total_tiles);
        for &ty in &tile_types {
            let n = min_needed[&ty];
            flat_tiles.extend(std::iter::repeat(ty).take(n));
        }
        for i in 0..spare {
            flat_tiles.push(tile_types[i % tile_types.len()]);
        }
        let grid: Vec<Vec<TileType>> = flat_tiles.chunks(grid_side)
            .map(|chunk| chunk.to_vec())
            .collect();
        let fabric = CgraFabric::new(grid);
        println!("Fabric: {}x{} = {} tiles", fabric.rows(), fabric.cols(),
            fabric.rows() * fabric.cols());
        let mut type_counts_init: HashMap<TileType, usize> = HashMap::new();
        for row in &fabric.grid {
            for &ty in row { *type_counts_init.entry(ty).or_default() += 1; }
        }
        println!("Initial distribution: {:?}", type_counts_init);

        // Build a PlacementProblem per program, sharing the same initial fabric
        let prob_a = PlacementProblem {
            fabric: fabric.clone(),
            groups: grps_a.clone(),
            connections: conns_a.clone(),
            cluster_membership: placer::single_cluster(&grps_a),
        };
        let prob_b = PlacementProblem {
            fabric: fabric.clone(),
            groups: grps_b.clone(),
            connections: conns_b.clone(),
            cluster_membership: placer::single_cluster(&grps_b),
        };

        let config = AnnealConfig {
            max_seconds: 300.0,
            fixed_fabric: false,
            ..Default::default()
        };

        let result = placer::multi_program_co_optimize(
            &fabric,
            &[prob_a.clone(), prob_b.clone()],
            &config,
        );

        // Print final fabric in detail
        println!("\nFinal fabric ({} rows x {} cols):",
            result.final_fabric.rows(), result.final_fabric.cols());
        for (r, row) in result.final_fabric.grid.iter().enumerate() {
            let row_str: Vec<&str> = row.iter().map(|t| t.short_name()).collect();
            println!("  row {:2}: {}", r, row_str.join("  "));
        }

        let mut type_counts: HashMap<TileType, usize> = HashMap::new();
        for row in &result.final_fabric.grid {
            for &ty in row { *type_counts.entry(ty).or_default() += 1; }
        }
        println!("\nTile distribution: {:?}", type_counts);

        // Final placement on best fabric for each program (30s each)
        println!("\n--- Final placement on optimized fabric ---");
        for (label, grps, conns) in [("ProgramA_4xGEMM_par2", &grps_a, &conns_a),
                                     ("ProgramB_1xGEMM_par4", &grps_b, &conns_b)] {
            let cluster = placer::single_cluster(grps);
            let problem = PlacementProblem {
                fabric: result.final_fabric.clone(),
                groups: grps.clone(),
                connections: conns.clone(),
                cluster_membership: cluster,
            };
            let cfg = AnnealConfig {
                max_seconds: 30.0,
                fixed_fabric: true,
                ..Default::default()
            };
            let pr = placer::anneal_with_config(&problem, &cfg);
            pr.print_ascii(&result.final_fabric, grps);
            pr.write_dot_files(
                &format!("examples/coopt_gemm_16_{}", label),
                &problem,
            );
            println!("{}: initial={:.0}, final={:.0}", label, pr.initial_cost, pr.cost);
        }
    }

    #[test]
    fn compile_dynamic_par_gemm() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::compile_dynamic_par_gemm --exact --show-output
        use dam::channel::ChannelID;
        use crate::hwsim::{
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{
                    AddressReader, AddressWriter, Broadcast, Map, Node,
                    Partition, Reassemble,
                    Threshold, ParallelHelper, Deparallelize,
                },
                tile::SymTileDim,
            },
            passes::downtiler::Downtiler,
            scalar::Scalar,
        };

        let output_name = "examples/dynamic_par_gemm";
        let hardware_tile_size = 16;

        // Build a base GEMM graph for downtiling (A*B^T)
        let make_base_gemm = || -> Vec<Box<dyn Node>> {
            let in_a = ChannelID::new();
            let out_a = ChannelID::new();
            let a = AddressReader::new_with_tile_size(
                in_a, out_a, 0,
                [SymTileDim::Static(32), SymTileDim::Static(16)],
                vec![SymTileDim::Static(2)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(2)],
                false, Scalar::FP32(0.0),
            );
            let in_b = ChannelID::new();
            let out_b = ChannelID::new();
            let b = AddressReader::new_with_tile_size(
                in_b, out_b, 1,
                [SymTileDim::Static(32), SymTileDim::Static(16)],
                vec![SymTileDim::Static(2)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(2)],
                false, Scalar::FP32(0.0),
            );
            let out_c = ChannelID::new();
            let matmul = Map::new_with_tile_size(
                vec![out_a, out_b], out_c,
                TypelessFunction {
                    operations: vec![(
                        Operation::MatmulT(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2, n_outputs: 1,
                },
                [SymTileDim::Static(32), SymTileDim::Static(32)],
            );
            let out_final = ChannelID::new();
            let writer = AddressWriter::new_with_tile_size(
                out_c, out_final, 2,
                [SymTileDim::Static(32), SymTileDim::Static(32)],
                vec![SymTileDim::Static(2)],
                Scalar::FP32(0.0),
            );
            vec![Box::new(a), Box::new(b), Box::new(matmul), Box::new(writer)]
        };

        // Extract boundary channels and internal nodes from a downtiled GEMM
        let extract_subgraph = |downtiled: Vec<Box<dyn Node>>| -> (
            Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>
        ) {
            let mut a_ins = vec![];
            let mut b_ins = vec![];
            let mut c_outs = vec![];
            let mut internal = vec![];
            for n in downtiled {
                if let Some(ar) = n.as_any().downcast_ref::<AddressReader>() {
                    if ar.file_path_id == 0 { a_ins.push(ar.output); }
                    else { b_ins.push(ar.output); }
                } else if let Some(aw) = n.as_any().downcast_ref::<AddressWriter>() {
                    c_outs.push(aw.input);
                } else {
                    internal.push(n);
                }
            }
            (a_ins, b_ins, c_outs, internal)
        };

        // Build a ParallelHelper tree that splits 1 stream into N, outputting
        // to the given target channels in the correct interleaved order.
        // For N=1, rewires `input` directly to the single target (no nodes needed,
        // but we return a Broadcast(1) to create the channel connection).
        fn build_split_tree(input: ChannelID, targets: &[ChannelID]) -> Vec<Box<dyn Node>> {
            let n = targets.len();
            assert!(n >= 1 && n.is_power_of_two());
            if n == 1 {
                return vec![Box::new(Broadcast::new(input, vec![targets[0]]))];
            }
            if n == 2 {
                return vec![Box::new(ParallelHelper::new(input, targets[0], targets[1]))];
            }
            let lo_out = ChannelID::new();
            let hi_out = ChannelID::new();
            let mut nodes: Vec<Box<dyn Node>> = vec![
                Box::new(ParallelHelper::new(input, lo_out, hi_out)),
            ];
            let even: Vec<ChannelID> = targets.iter().step_by(2).copied().collect();
            let odd: Vec<ChannelID> = targets.iter().skip(1).step_by(2).copied().collect();
            nodes.extend(build_split_tree(lo_out, &even));
            nodes.extend(build_split_tree(hi_out, &odd));
            nodes
        }

        // Build a Deparallelize tree that merges N streams into 1.
        // For N=1, returns the source directly (no nodes needed).
        fn build_merge_tree(sources: &[ChannelID]) -> (ChannelID, Vec<Box<dyn Node>>) {
            let n = sources.len();
            assert!(n >= 1 && n.is_power_of_two());
            if n == 1 {
                return (sources[0], vec![]);
            }
            if n == 2 {
                let out = ChannelID::new();
                return (out, vec![Box::new(Deparallelize::new(sources[0], sources[1], out))]);
            }
            let even: Vec<ChannelID> = sources.iter().step_by(2).copied().collect();
            let odd: Vec<ChannelID> = sources.iter().skip(1).step_by(2).copied().collect();
            let (lo_merged, lo_nodes) = build_merge_tree(&even);
            let (hi_merged, hi_nodes) = build_merge_tree(&odd);
            let out = ChannelID::new();
            let mut nodes = lo_nodes;
            nodes.extend(hi_nodes);
            nodes.push(Box::new(Deparallelize::new(lo_merged, hi_merged, out)));
            (out, nodes)
        }

        // ===== DOWNTILE both GEMM subgraphs =====
        let par2_all = Downtiler::downtile(make_base_gemm(), hardware_tile_size, 1);
        let par4_all = Downtiler::downtile(make_base_gemm(), hardware_tile_size, 2);

        let (a2_ins, b2_ins, c2_outs, par2_internal) = extract_subgraph(par2_all);
        let (a4_ins, b4_ins, c4_outs, par4_internal) = extract_subgraph(par4_all);

        println!("Par=1 subgraph: {} internal nodes, {} A inputs, {} B inputs, {} C outputs",
            par2_internal.len(), a2_ins.len(), b2_ins.len(), c2_outs.len());
        println!("Par=2 subgraph: {} internal nodes, {} A inputs, {} B inputs, {} C outputs",
            par4_internal.len(), a4_ins.len(), b4_ins.len(), c4_outs.len());

        // ===== TOP-LEVEL INPUTS =====
        let ar_a_in = ChannelID::new();
        let ar_a_out = ChannelID::new();
        let ar_a = AddressReader::new_with_tile_size(
            ar_a_in, ar_a_out, 0,
            [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(64)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(64)],
            false, Scalar::FP32(0.0),
        );

        let ar_b_in = ChannelID::new();
        let ar_b_out = ChannelID::new();
        let ar_b = AddressReader::new_with_tile_size(
            ar_b_in, ar_b_out, 1,
            [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(64)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(64)],
            false, Scalar::FP32(0.0),
        );

        // ===== THRESHOLD on A =====
        let thresh_data = ChannelID::new();
        let thresh_pred = ChannelID::new();
        let threshold = Threshold::new(ar_a_out, thresh_data, thresh_pred, 1, 16);

        // ===== BROADCAST pred → partition_a, partition_b, reassemble =====
        let pred_a = ChannelID::new();
        let pred_b = ChannelID::new();
        let pred_reassemble = ChannelID::new();
        let bc_pred = Broadcast::new(thresh_pred, vec![pred_a, pred_b, pred_reassemble]);

        // ===== PARTITION A and B =====
        let a_par2 = ChannelID::new();
        let a_par4 = ChannelID::new();
        let part_a = Partition::new(thresh_data, pred_a, vec![a_par2, a_par4], 2, 0);

        let b_par2 = ChannelID::new();
        let b_par4 = ChannelID::new();
        let part_b = Partition::new(ar_b_out, pred_b, vec![b_par2, b_par4], 2, 0);

        // ===== SPLIT trees: connect routing to downtiled subgraph entry channels =====
        let split_a2 = build_split_tree(a_par2, &a2_ins);
        let split_b2 = build_split_tree(b_par2, &b2_ins);
        let split_a4 = build_split_tree(a_par4, &a4_ins);
        let split_b4 = build_split_tree(b_par4, &b4_ins);

        // ===== MERGE trees: connect downtiled subgraph exit channels to routing =====
        let (c_par2, merge_2) = build_merge_tree(&c2_outs);
        let (c_par4, merge_4) = build_merge_tree(&c4_outs);

        // ===== FINAL REASSEMBLE (predicate-driven merge, same rank as Threshold) =====
        let c_out = ChannelID::new();
        let reassemble = Reassemble::new(
            vec![c_par2, c_par4],
            pred_reassemble,
            c_out,
            1,    // in_stream_rank — same rank as Threshold
            2,    // max_fanin
            vec![0, 1],
            0,
            1,
        );

        // ===== OUTPUT WRITER =====
        let aw_out = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            c_out, aw_out, 2,
            [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(64)],
            Scalar::FP32(0.0),
        );

        // ===== ASSEMBLE FULL GRAPH =====
        let mut nodes: Vec<Box<dyn Node>> = vec![
            Box::new(ar_a), Box::new(ar_b),
            Box::new(threshold), Box::new(bc_pred),
            Box::new(part_a), Box::new(part_b),
        ];
        nodes.extend(split_a2);
        nodes.extend(split_b2);
        nodes.extend(par2_internal);
        nodes.extend(merge_2);
        nodes.extend(split_a4);
        nodes.extend(split_b4);
        nodes.extend(par4_internal);
        nodes.extend(merge_4);
        nodes.push(Box::new(reassemble));
        nodes.push(Box::new(writer));

        // ===== GENERATE DOT GRAPH =====
        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(
                &nodes, None,
                &format!("{}.dot", output_name),
                true,
            );
        }

        println!("Dynamic parallelism GEMM graph written to {}.dot", output_name);
        println!("Par=1 path: single MatmulT + Bufferize + AccumBigTile");
        println!("Par=2 path: 2x2 systolic MatmulT grid (4 PEs) + Bufferize + AccumBigTile");
    }

    #[test]
    fn compile_flexible_downtiler_pass() {
        use dam::channel::ChannelID;
        use crate::hwsim::{
            dot::graph_dot::DotGenerator,
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{AddressReader, AddressWriter, Map, Node},
                tile::SymTileDim,
            },
            passes::flexible_downtiler::{FlexibleDowntiler, FlexibleDowntilerConfig},
            scalar::Scalar,
        };

        let output_name = "examples/flexible_downtiler_gemm";

        // Build a simple GEMM graph: AR(A) → AR(B) → Map(MatmulT) → AW(C)
        let ar_a_in = ChannelID::new();
        let ar_a_out = ChannelID::new();
        let ar_a = AddressReader::new_with_tile_size(
            ar_a_in, ar_a_out, 0,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(64)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(64)],
            false, Scalar::FP32(0.0),
        );

        let ar_b_in = ChannelID::new();
        let ar_b_out = ChannelID::new();
        let ar_b = AddressReader::new_with_tile_size(
            ar_b_in, ar_b_out, 1,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(64)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(64)],
            false, Scalar::FP32(0.0),
        );

        let out_c = ChannelID::new();
        let matmul = Map::new_with_tile_size(
            vec![ar_a_out, ar_b_out], out_c,
            TypelessFunction {
                operations: vec![(
                    Operation::MatmulT(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2, n_outputs: 1,
            },
            [SymTileDim::Static(32), SymTileDim::Static(32)],
        );

        let aw_out = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            out_c, aw_out, 2,
            [SymTileDim::Static(32), SymTileDim::Static(32)],
            vec![SymTileDim::Static(64)],
            Scalar::FP32(0.0),
        );

        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(ar_a), Box::new(ar_b),
            Box::new(matmul), Box::new(writer),
        ];

        println!("Input graph: {} nodes", graph.len());

        // Run the flexible downtiler pass
        let config = FlexibleDowntilerConfig {
            hardware_tile_size: 16,
            lo_par_factor: 1,
            hi_par_factor: 2,
            threshold_rank: 1,
            threshold_value: 16,
        };
        let mut nodes = FlexibleDowntiler::run(graph, &config);
        let hardware_tile_size = config.hardware_tile_size;

        println!("Output graph: {} nodes", nodes.len());

        // Cleanup passes
        use crate::hwsim::passes::{
            broadcast_to_tree::BroadcastToTreePass,
            partition_to_tree::PartitionToTreePass,
            reassemble_to_tree::ReassembleToTreePass,
        };
        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        DotGenerator::write_dot_graph(
            &nodes, None,
            &format!("{}.dot", output_name),
            true,
        );
        println!("Flexible downtiler output written to {}.dot", output_name);

        // Packing + BSV codegen
        let (nodes, packed_groups) =
            run_packing(nodes, "packing_sweep_results_multi_detailed.csv");

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups);

        println!("Flexible downtiler GEMM compiled successfully!");
        println!("BSV output: {}/PackedConfigs.bsv", output_name);
    }

    #[test]
    fn sweep_templates_across_multiple_programs() {
        // Pick the programs you care about for tuning
        let files = &[
            "examples/small_mixtral_dyn_tile_b64_1103.pb",
            "examples/small_mixtral_static_16_b64_1103.pb",
            // "examples/small_mixtral_static_64_b64_1103.pb",
            "examples/attention_dynamic_seq_len.pb",
            "examples/simple_gemm_hwsim_1103.pb",
            "examples/simple_plot_example.pb",
            "examples/simple_partition_1101.pb",
            "examples/simple_reassemble_1101.pb",
        ];

        // Prepare all graphs (your existing helper)
        let graphs: Vec<NodeVec> =
            files.iter().map(|f| prepare_graph_for_packing(f)).collect();

        use crate::hwsim::passes::packing_sweep::run_template_sweep_multi_with_threads;
        let results = run_template_sweep_multi_with_threads(&graphs);

        // If you want, you can still inspect top configs here.
        let (best_names, best_metrics) = &results[0];
        println!("Best templates across all graphs: {}", best_names.join(", "));
        println!("Best aggregated score: {:.2}", -best_metrics.score());
    }

    fn parse_and_compile(file_name: &str) {
        let hardware_tile_size = 16;
        println!("Testing simple parser with {}...", file_name);

        // 1. Load, parse, downtile, and run cleanup passes
        let nodes = prepare_graph_for_packing(file_name);

        // 2. Write pre-packing DOT graph
        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(&nodes, None, &format!("{}_after_contract_experts.dot", file_name), false);
        }

        // 3. Run packing (intermediate result available here)
        let (nodes, packed_groups) =
            run_packing(nodes, "packing_sweep_results_multi_detailed.csv");

        // 4. Write packing visualizations
        write_packing_dot(file_name, &nodes, &packed_groups);
        write_packing_summary(file_name, &packed_groups);

        // 5. Run CGRA placement
        let placement = run_placement(file_name, &nodes, &packed_groups);

        // 6. Generate templates + Bluespec codegen
        run_bluespec_codegen(file_name, hardware_tile_size, &nodes, &packed_groups, &placement.state.pos);

        println!("Parser test completed successfully!");
    }

    #[allow(dead_code)]
    fn test_parsing(file_name: &str) {
        println!("Testing simple parser with {}...", file_name);

        let write_dot_graph = false;

        // Read the protobuf file
        let file_contents = match fs::read(file_name) {
            Ok(contents) => {
                println!(
                    "✓ Successfully read {} ({} bytes)",
                    file_name,
                    contents.len()
                );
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
        let nodes = parse_to_nodes_graph(&program_graph);
        println!("✓ Successfully parsed to {} nodes", nodes.len());

        if write_dot_graph {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let dot_content = dot_gen.to_string();
            match fs::write(format!("{}_original.dot", file_name), dot_content) {
                Ok(_) => println!(
                    "✓ Successfully wrote {}.dot (before shape annotation)",
                    file_name
                ),
                Err(e) => eprintln!(
                    "✗ Failed to write {}.dot (before shape annotation): {}",
                    file_name, e
                ),
            }
        }
    }

    #[allow(dead_code)]
    fn test_parsing_downtile(file_name: &str, hardware_tile_size: usize, write_dot_graph: bool) {
        println!("Testing simple parser with {}...", file_name);

        // Read the protobuf file
        let file_contents = match fs::read(file_name) {
            Ok(contents) => {
                println!(
                    "✓ Successfully read {} ({} bytes)",
                    file_name,
                    contents.len()
                );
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
        let mut nodes = parse_to_nodes_graph(&program_graph);
        println!("✓ Successfully parsed to {} nodes", nodes.len());

        // Transform into hardware tile size
        nodes = Downtiler::downtile(nodes, hardware_tile_size, 1);

        if write_dot_graph {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let dot_content = dot_gen.to_string();

            // Write dot file
            match fs::write(format!("{}.dot", file_name), dot_content) {
                Ok(_) => println!("✓ Successfully wrote {}.dot", file_name),
                Err(e) => eprintln!("✗ Failed to write {}.dot: {}", file_name, e),
            }
        }
        print!(
            "✓ Successfully downtiled the graph to hardware tile size {}\n",
            hardware_tile_size
        );
    }
}
