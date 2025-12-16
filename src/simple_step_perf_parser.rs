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
                            }
                            step_perf_ir_proto::init_func::InitFn::Empty(_empty) => {
                                reshape_node.elem = None;
                            }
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
                    input_channel,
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
                        _ => {
                            panic!(
                                "Unsupported map accum operation: {:?}",
                                accum.func.as_ref().unwrap().map_accum_fn.as_ref().unwrap()
                            );
                        }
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

fn prepare_graph_for_packing(file_name: &str) -> Vec<Box<dyn crate::hwsim::graph::nodes::Node>> {
    use prost::Message;
    use std::fs;

    println!("Preparing graph for packing: {file_name}");

    let file_contents = fs::read(file_name).expect("failed to read pb");
    let program_graph = ProgramGraph::decode(file_contents.as_slice())
        .expect("failed to decode ProgramGraph");

    let mut nodes = parse_to_nodes_graph(&program_graph);

    // Transform into hardware tile size
    let hardware_tile_size = 16;
    nodes = Downtiler::downtile(nodes, hardware_tile_size);

    // All your cleanup passes:
    nodes = SiluToExpPass::run(nodes);
    nodes = ExpToTaylorPass::run(nodes);

    let max_fan = 3;
    nodes = PartitionToTreePass::run(nodes, max_fan);
    nodes = ReassembleToTreePass::run(nodes, max_fan);
    nodes = BroadcastToTreePass::run(nodes, max_fan);

    nodes
}


#[cfg(test)]
mod test {
    use std::fs;

    use prost::Message;

    use crate::hwsim::passes::{packed_codegen::ConvertPackedToDynamicBluespecPass, template_gen::GenerateTemplatesPass};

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
        let graphs: Vec<Vec<Box<dyn crate::hwsim::graph::nodes::Node>>> =
            files.iter().map(|f| prepare_graph_for_packing(f)).collect();

        use crate::hwsim::passes::packing_sweep::run_template_sweep_multi_with_threads;
        let results = run_template_sweep_multi_with_threads(&graphs);

        // If you want, you can still inspect top configs here.
        let (best_names, best_metrics) = &results[0];
        println!("Best templates across all graphs: {}", best_names.join(", "));
        println!("Best aggregated score: {:.2}", -best_metrics.score());
    }

    fn parse_and_compile(file_name: &str) {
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
        let mut nodes = parse_to_nodes_graph(&program_graph);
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

        // This pass will break if you have mixed matmulT and matmul
        // This transposes every single matmuls
        // For attention test cases, don't run this pass as all the matmuls are already transposed.
        // nodes = PushTranspose::push_transpose(nodes);
        // println!("✓ Successfully pushed the transposition up the graph");
        // if write_dot_graph {
        //     use crate::hwsim::dot::graph_dot::DotGenerator;
        //     let mut dot_gen = DotGenerator::new(false);
        //     dot_gen.generate_dot_graph(&nodes, None);
        //     let dot_content = dot_gen.to_string();
        //     match fs::write(format!("{}_with_propagated_transposes.dot", file_name), dot_content) {
        //         Ok(_) => println!("✓ Successfully wrote {}_with_propagated_transposes.dot (after shape annotation)", file_name),
        //         Err(e) => eprintln!("✗ Failed to write {}_with_propagated_transposes.dot (after shape annotation): {}", file_name, e),
        //     }
        // }

        // let determine_tile_size = DetermineTileSize::determine_tile_size(&mut nodes);
        // println!(
        //     "✓ Successfully determined tile size: {:?}",
        //     determine_tile_size
        // );

        // if write_dot_graph {
        //     use crate::hwsim::dot::graph_dot::DotGenerator;
        //     let mut dot_gen = DotGenerator::new(false);
        //     dot_gen.generate_dot_graph(&nodes, None);
        //     let dot_content = dot_gen.to_string();
        //     match fs::write(format!("{}_after_tile_size.dot", file_name), dot_content) {
        //         Ok(_) => println!(
        //             "✓ Successfully wrote {}_after_tile_size.dot (after shape annotation)",
        //             file_name
        //         ),
        //         Err(e) => eprintln!(
        //             "✗ Failed to write {}_after_tile_size.dot (after shape annotation): {}",
        //             file_name, e
        //         ),
        //     }
        // }

        // Transform into hardware tile size
        let hardware_tile_size = 16;
        nodes = Downtiler::downtile(nodes, hardware_tile_size);

        // // Print some node details
        // // for (i, node) in nodes.iter().enumerate().take(5) {
        // //     println!("  Node {}: {:?}", i, node);
        // // }

        // // Generate dot graph

        // if write_dot_graph {
        //     use crate::hwsim::dot::graph_dot::DotGenerator;
        //     let mut dot_gen = DotGenerator::new(false);
        //     dot_gen.generate_dot_graph(&nodes, None);
        //     let dot_content = dot_gen.to_string();

        //     // Write dot file
        //     match fs::write(format!("{}.dot", file_name), dot_content) {
        //         Ok(_) => println!("✓ Successfully wrote {}.dot", file_name),
        //         Err(e) => eprintln!("✗ Failed to write {}.dot: {}", file_name, e),
        //     }
        // }

        // // Run the ContractExperts pass
        // let nodes = ContractExperts::run(nodes);
        // println!("✅ Successfully ran ContractExperts pass");
        // println!("  - Number of nodes after contraction: {}", nodes.len());

        // if write_dot_graph {
        //     use crate::hwsim::dot::graph_dot::DotGenerator;
        //     let mut dot_gen = DotGenerator::new(false);
        //     dot_gen.generate_dot_graph(&nodes, None);
        //     let dot_content = dot_gen.to_string();
        //     match fs::write(
        //         format!("{}_after_contract_experts.dot", file_name),
        //         dot_content,
        //     ) {
        //         Ok(_) => println!(
        //             "✓ Successfully wrote {}_after_contract_experts.dot",
        //             file_name
        //         ),
        //         Err(e) => eprintln!(
        //             "✗ Failed to write {}_after_contract_experts.dot: {}",
        //             file_name, e
        //         ),
        //     }
        // }

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let mut dot_gen = DotGenerator::new(false);
            dot_gen.generate_dot_graph(&nodes, None);
            let dot_content = dot_gen.to_string();
            match fs::write(
                format!("{}_after_contract_experts.dot", file_name),
                dot_content,
            ) {
                Ok(_) => println!(
                    "✓ Successfully wrote {}_after_contract_experts.dot",
                    file_name
                ),
                Err(e) => eprintln!(
                    "✗ Failed to write {}_after_contract_experts.dot: {}",
                    file_name, e
                ),
            }
        }

        // Remove silu and exp
        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);

        // Remove high fan-out partitions
        let max_fan = 3; // can't be this big if I want to only have 4 connections in and out of a packed group -> would need 5 (selector wire)
        nodes = PartitionToTreePass::run(nodes, max_fan);
        // Remove high fan-in reassembles
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        // Remove high fan-out broadcasts
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        // Run packing
        println!("Running pack_graph...");

        // Note that rescoring doesn't depend on input, only depends on the score function. So this doesn't generate different groups per input (this is correct behavior). 
        use crate::hwsim::passes::packed_packing::rescore_and_display;
        let (nodes, packed_groups) =
            rescore_and_display(nodes, "packing_sweep_results_multi_detailed.csv");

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
            for (&node_idx, &(group_idx, group_size, ref _group_types)) in &node_to_group {
                // Determine color based on group size
                let color = if group_size == 1 {
                    "lightgrey".to_string()
                } else {
                    // Find position of this group among non-singleton groups
                    let position = non_singleton_groups
                        .iter()
                        .position(|&g| g == group_idx)
                        .unwrap();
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
                        let style_attrs =
                            format!(", style=filled, fillcolor=\"{}\", penwidth=2", color);

                        dot_content.insert_str(insertion_point, &style_attrs);

                        if group_idx % 20 == 0 {
                            // Print occasionally to show progress
                            println!(
                                "  ✓ Highlighted node {} (group {}, size {})",
                                node_idx, group_idx, group_size
                            );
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
        let packing_summary = packed_groups
            .iter()
            .enumerate()
            .map(|(idx, (_name, indices, types))| {
                format!("Group {}: {:?}\n  Nodes: {:?}", idx, types, indices)
            })
            .collect::<Vec<_>>()
            .join("\n\n");

        match fs::write(format!("{}_packing.txt", file_name), packing_summary) {
            Ok(_) => println!("✓ Successfully wrote {}_packing.txt", file_name),
            Err(e) => eprintln!("✗ Failed to write {}_packing.txt: {}", file_name, e),
        }

        // Only run when the packing changes
        let tpl = GenerateTemplatesPass::new("");
        tpl.run_if_changed_from_groups(&packed_groups);

        // VALIDATION: Check packed_groups before codegen
        use crate::hwsim::graph::nodes;
        for (group_idx, (template_name, node_indices, _)) in packed_groups.iter().enumerate() {
            let exclusive_count = node_indices.iter()
                .filter(|&&idx| {
                    let node = &nodes[idx];
                    node.as_any().downcast_ref::<nodes::Partition>().is_some()
                        || node.as_any().downcast_ref::<nodes::Broadcast>().is_some()
                        || node.as_any().downcast_ref::<nodes::Reassemble>().is_some()
                })
                .count();
            if exclusive_count > 1 {
                eprintln!("⚠️  CODEGEN WARNING: Group {} ({}) has {} exclusive nodes: {:?}", 
                    group_idx, template_name, exclusive_count, node_indices);
            }
        }

        let mut packed_pass = ConvertPackedToDynamicBluespecPass::new(
            hardware_tile_size,
            file_name.replace(".pb", "").to_string() + "/",
        );
        packed_pass.convert_to_bluespec(&nodes, &packed_groups);

        // Emit for static bluespec
        // let mut bluespec_pass = ConvertToDynamicBluespecPass::new(hardware_tile_size, file_name.replace(".pb", "").to_string() + "/");
        // bluespec_pass.convert_to_bluespec(&nodes);

        println!("✅ Parser test completed successfully!");
    }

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
        nodes = Downtiler::downtile(nodes, hardware_tile_size);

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
