use hop::primitives::elem::Elem;
use prost::Message;
use crate::{hwsim::{self, graph::{self, function::{Operation, TypelessFunction, Value, ValueType}, nodes::{Accum, Broadcast, Bufferize, Concatenate, Enumerate, Flatten, Map, Node, Parallelize, Partition, Promote, RepeatRef, RepeatStatic, Reshape, Scan, Streamify, Unzip, Zip}}, passes::{hop_lower::Lowered, run_all_passes}}, proto_driver::proto_headers::graph_proto::{elemto_elem_func::ElemElemFn, AccumFunc, Concat, ElemtoElemFunc}};
//use protobuf::Message;
use std::{collections::HashMap, fs, hash::Hash};

use pyo3::exceptions::PyTypeError;
use pyo3::prelude::*;

use crate::proto_driver::proto_headers::graph_proto::{
        self,
        operation::OpType::*, type_a::OpA::*, type_ab::OpAb::*,
        StepGraph,
    };


use dam::{
    channel::{self, ChannelID}, simulation::ProgramBuilder
};

// Define a Rust struct matching the Python SimConfig
#[derive(Debug)]
pub struct SimConfig {
    input_json: Vec<i32>,
    input_numpy: Vec<i32>,
    per_user_nodes: Vec<i32>,
    users: i32,
    outputs: Vec<i32>,
}

impl<'py> FromPyObject<'py> for SimConfig {
    fn extract_bound(obj: &pyo3::Bound<'py, PyAny>) -> PyResult<Self> {
        // Retrieve the `outputs` attribute from the object
        let input_json_obj = obj.getattr("input_json").map_err(|_| {
            PyTypeError::new_err("Expected 'input_json' attribute in SimConfig object")
        })?;

        let input_numpy_obj = obj.getattr("input_numpy").map_err(|_| {
            PyTypeError::new_err("Expected 'input_numpy' attribute in SimConfig object")
        })?;

        let per_user_nodes_obj = obj.getattr("per_user_nodes").map_err(|_| {
            PyTypeError::new_err("Expected 'per_user_nodes' attribute in SimConfig object")
        })?;

        let users_obj = obj
            .getattr("users")
            .map_err(|_| PyTypeError::new_err("Expected 'users' attribute in SimConfig object"))?;

        let outputs_obj = obj.getattr("outputs").map_err(|_| {
            PyTypeError::new_err("Expected 'outputs' attribute in SimConfig object")
        })?;

        // Extract it into a Vec<i32> directly
        let input_json: Vec<i32> = input_json_obj
            .extract()
            .map_err(|_| PyTypeError::new_err("Expected 'input_json' to be a list of integers"))?;

        let input_numpy: Vec<i32> = input_numpy_obj
            .extract()
            .map_err(|_| PyTypeError::new_err("Expected 'input_numpy' to be a list of integers"))?;

        let per_user_nodes: Vec<i32> = per_user_nodes_obj
            .extract()
            .map_err(|_| PyTypeError::new_err("Expected 'param_nodes' to be a list of integers"))?;

        let users: i32 = users_obj
            .extract()
            .map_err(|_| PyTypeError::new_err("Expected 'users' to be a list of integers"))?;

        let outputs: Vec<i32> = outputs_obj
            .extract()
            .map_err(|_| PyTypeError::new_err("Expected 'outputs' to be a list of integers"))?;

        Ok(SimConfig {
            input_json,
            input_numpy,
            per_user_nodes,
            users,
            outputs,
        })
    }
}

// (Channel, Option(Out_Stream_Idx) => ChannelID)
type ChannelMap = HashMap<(u64, Option<u64>), ChannelID>;

pub fn parse_proto<'a>(step_graph: StepGraph, config: SimConfig) -> Option<u64> {
    let builder = ProgramBuilder::default();
    let mut channel_map = ChannelMap::new();
    build_from_proto(
        step_graph,
        &mut channel_map
    );

    let initialized = builder.initialize(Default::default()).unwrap();
    let executed = initialized.run(Default::default());

    executed.elapsed_cycles()
}

fn build_from_proto<'a>(
    step_graph: StepGraph,
    channel_map: &mut ChannelMap,
) -> (Vec<Box<dyn Node>>, Vec<u64>, Vec<u64>) {
    let prog_graph = step_graph.graph.unwrap();

    let mut inputs = vec![];
    let mut outputs = vec![];

    for operation in &prog_graph.operators {
        if let TypeA(t_a) = operation.op_type.as_ref().unwrap() {
            if let Input(input) = t_a.op_a.as_ref().unwrap() {
                inputs.push(operation.id);
            } else if let Output(output) = t_a.op_a.as_ref().unwrap() {
                outputs.push(operation.id);
            } 
            
            if let Broadcast(bc) = t_a.op_a.as_ref().unwrap() {
                bc.out_stream_idxes.iter().for_each(|idx| {
                    channel_map.insert((operation.id, Some(*idx)), ChannelID::new());
                });
            } else if let Parallelize(p) = t_a.op_a.as_ref().unwrap() {
                (0..p.par_factor).for_each(|idx| {
                    channel_map.insert((operation.id, Some(idx)), ChannelID::new());
                });
            } else {
                channel_map.insert((operation.id, None), ChannelID::new());
            }
        } else {
            channel_map.insert((operation.id, None), ChannelID::new());
        }
    }
    // println!("Channel Map: {:#?}", channel_map);

    let nodes = prog_graph.operators.iter().filter_map(|operation| {
        match operation.op_type.as_ref().unwrap() {
            TypeA(type_a) => build_op_type_a(
                &type_a,
                &operation.a.as_ref().unwrap(),
                operation.id,
                channel_map
            ),
            TypeAB(type_ab) => Some(build_op_type_ab(
                &type_ab,
                &operation.a.as_ref().unwrap(),
                &operation.b.as_ref().unwrap(),
                operation.id,
                channel_map
            ))
        }
    }).collect::<Vec<_>>();
    
    nodes.iter().for_each(|n| {
        println!("Node: {:#?}", n);
    });

    (nodes, inputs, outputs)
}

fn build_op_type_a(
    type_a: &graph_proto::TypeA,
    type_input_a: &graph_proto::Sim,
    id: u64,
    channel_map: &mut ChannelMap
) -> Option<Box<dyn Node>> {
    match type_a.op_a.as_ref().unwrap() {
        Input(input) => build_input(&input, id, channel_map),
        Output(output) => build_output(&output, id, channel_map),
        Broadcast(broadcast) => Some(build_broadcast(broadcast, id, channel_map)),
        RepeatStatic(repeat_static) => Some(build_repeat_static(&repeat_static, id, channel_map)),
        Bufferize(bufferize) => Some(build_bufferize(&bufferize, id, channel_map)),
        Promote(promote) => Some(build_promote(&promote, id, channel_map)),
        Reshape(reshape) => Some(build_reshape(&reshape, id, channel_map)),
        Flatten(flatten) => Some(build_flatten(&flatten, id, channel_map)),
        Parallelize(parallelize) => Some(build_parallelize(&parallelize, id, channel_map)),
        ScanInclusive(scan_inclusive) => Some(build_scan_inclusive(&scan_inclusive, type_input_a, id, channel_map)),
        RepeatRef(repeat_ref) => Some(build_repeat_ref(&repeat_ref, id, channel_map)),
        Enumerate(enumerate) => Some(build_enumerate(&enumerate, id, channel_map)),
        RepeatRefRank(repeat_ref_rank) => Some(build_repeat_ref_rank(&repeat_ref_rank, id, channel_map)),
    }
}
fn build_input(
    input: &graph_proto::Input,
    id: u64,
    channel_map: &mut ChannelMap
) -> Option<Box<dyn Node>> {
    return None;
}

fn build_output(
    output: &graph_proto::Output,
    id: u64,
    channel_map: &mut ChannelMap
) -> Option<Box<dyn Node>> {
    return None;
    todo!()
}

fn build_broadcast(
    broadcast: &graph_proto::Broadcast,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(broadcast.node_id, broadcast.stream_idx)).unwrap();
    let output_channels = broadcast.out_stream_idxes.iter().map(|idx| {
        channel_map.get(&(id, Some(*idx))).unwrap().clone()
    }).collect::<Vec<_>>();
    
    Box::new(Broadcast::new(*input_channel, output_channels.clone()))
}

fn build_repeat_static(
    repeat_static: &graph_proto::RepeatStatic,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(repeat_static.node_id, repeat_static.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    Box::new(
        RepeatStatic::new(
            input_channel.clone(), 
            repeat_static.repeat as usize,
            output_channel.clone()
        )
    )
}

fn build_bufferize(
    bufferize: &graph_proto::Bufferize,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(bufferize.node_id, bufferize.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    Box::new(
        Bufferize::new(
            input_channel.clone(), 
            output_channel.clone(), 
            bufferize.rank as usize,
        )
    )
}

fn build_promote(
    promote: &graph_proto::Promote,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(promote.node_id, promote.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    Box::new(Promote::new(input_channel.clone(), output_channel.clone(), promote.rank as usize))
}

fn build_reshape(
    reshape: &graph_proto::Reshape,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(reshape.node_id, reshape.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();
    
    Box::new(
        Reshape::new(
            input_channel.clone(), 
            output_channel.clone(), 
            reshape.split_dims.iter().map(|v| *v as usize).collect(),
            reshape.chunk_sizes.iter().map(|v| *v as usize).collect(),
            reshape.pad_val.map(|v| Elem::Val(
                hwsim::graph::function::Value::UInt(v as u32)
            )),
        ))
}

fn build_flatten(
    flatten: &graph_proto::Flatten,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(flatten.node_id, flatten.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    Box::new(
        Flatten::new(
            input_channel.clone(), 
            output_channel.clone(), 
            flatten.flattened_ranks.iter().map(|v| *v as usize).collect(),
        )
    )
}

fn build_parallelize(
    parallelize: &graph_proto::Parallelize,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node>{
    let input_channel = channel_map.get(&(parallelize.node_id, parallelize.stream_idx)).unwrap();
    let output_channels = (0..parallelize.par_factor).map(|i| {
        channel_map.get(&(id, Some(i))).unwrap().clone()
    }).collect::<Vec<_>>();

    Box::new(
        Parallelize::new(
            input_channel.clone(), 
            output_channels.clone(),
            parallelize.par_factor as usize,
            parallelize.parallelized_dim as usize,
        )
    )
}

fn build_scan_inclusive(
    scan_inclusive: &graph_proto::ScanInclusive,
    a_type: &graph_proto::Sim,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(scan_inclusive.node_id, scan_inclusive.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();
    let type_ = proto_type_to_hwsim(a_type);
    let types = type_.iter().chain(type_.iter()).map(|v| v.clone()).collect::<Vec<_>>();
        
    let func = build_accum_function(scan_inclusive.fold_func.as_ref().unwrap(), &types);

    Box::new(
        Scan::new(
            input_channel.clone(), 
            output_channel.clone(), 
            func,
            None,
            scan_inclusive.rank as usize,
        )
    )
}

fn build_repeat_ref(
    repeat_ref: &graph_proto::RepeatRef,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(repeat_ref.node_id_data, repeat_ref.stream_idx_data)).unwrap();
    let ref_channel = channel_map.get(&(repeat_ref.node_id_ref, repeat_ref.stream_idx_ref)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    Box::new(
        RepeatRef::new(
            input_channel.clone(), 
            ref_channel.clone(),
            output_channel.clone(),
            1
        )
    )
}

fn build_enumerate(
    enumerate: &graph_proto::Enumerate,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(enumerate.node_id, enumerate.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();
    
    Box::new(
        Enumerate::new(
            vec![input_channel.clone()], 
            output_channel.clone(), 
            enumerate.rank as usize,
        )
    )
}

fn build_repeat_ref_rank(
    repeat_ref_rank: &graph_proto::RepeatRefRank,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(repeat_ref_rank.node_id_data, repeat_ref_rank.stream_idx_data)).unwrap();
    let ref_channel = channel_map.get(&(repeat_ref_rank.node_id_ref, repeat_ref_rank.stream_idx_ref)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    Box::new(

        RepeatRef::new(
            input_channel.clone(), 
            ref_channel.clone(),
            output_channel.clone(),
            repeat_ref_rank.rank as usize,
        )
    )
}

fn build_op_type_ab(
    type_b: &graph_proto::TypeAb,
    type_input_a: &graph_proto::Sim,
    type_input_b: &graph_proto::Sim,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    match type_b.op_ab.as_ref().unwrap() {
        Map(map) => {
            match map.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                ElemElemFn::Concat(concat) => {
                    build_concat(&concat, id, map.node_id, channel_map)
                },
                _ => build_map(&map, type_input_a, type_input_b, id, channel_map)
            }
        },
        Accum(accum) => build_accum(&accum, type_input_a, type_input_b, id, channel_map),
        ScanExclusive(scan_exclusive) => build_scan_exclusive(&scan_exclusive, type_input_a, type_input_b, id, channel_map),
        FnBlock(fn_block) => build_fn_block(&fn_block, id, channel_map),
        Zip(zip) => build_zip(&zip, id, channel_map),
        Unzip(unzip) => build_unzip(&unzip, id, channel_map),
        FlatPartition(partition) => build_partition(&partition, id, channel_map),
        FlatReassemble(reassemble) => build_reassemble(&reassemble, id, channel_map),
    }
}

fn build_concat(concat: &Concat, output_id: u64, input_id: u64, channel_map: &mut ChannelMap) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(input_id, None)).unwrap();
    let output_channel = channel_map.get(&(output_id, None)).unwrap();

    Box::new(Concatenate::new(
        vec![*input_channel],
        *output_channel,
        concat.axis as usize,
    ))
}

fn proto_type_to_hwsim(
    t: &graph_proto::Sim,
) -> Vec<ValueType> {
    match t.sim_type.as_ref().unwrap() {
        graph_proto::sim::SimType::I16(_) => todo!(),
        graph_proto::sim::SimType::I32(_) => vec![ValueType::Int],
        graph_proto::sim::SimType::U16(_) => todo!(),
        graph_proto::sim::SimType::U32(_) => vec![ValueType::UInt],
        graph_proto::sim::SimType::F16(_) => todo!(),
        graph_proto::sim::SimType::F32(_) => vec![ValueType::Float],
        graph_proto::sim::SimType::F64(_) => todo!(),
        graph_proto::sim::SimType::Dummy(_) => vec![ValueType::UInt],
        graph_proto::sim::SimType::Multihot(_) => todo!(),
        graph_proto::sim::SimType::Index(_) => todo!(),
        graph_proto::sim::SimType::Tile(_) => todo!(),
        graph_proto::sim::SimType::View(_) => vec![ValueType::View],
        graph_proto::sim::SimType::ViewView(_) => vec![ValueType::ViewView],
        graph_proto::sim::SimType::F32F32(_) => vec![ValueType::Float, ValueType::Float],
        graph_proto::sim::SimType::F32U32(_) => vec![ValueType::Float, ValueType::Int],
        graph_proto::sim::SimType::F32U32U32(_) => {
            vec![ValueType::Float, ValueType::Int, ValueType::Int]
        },
    }
}

fn build_map(
    map: &graph_proto::Map,
    type_input_a: &graph_proto::Sim,
    _type_input_b: &graph_proto::Sim,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channels = channel_map.get(&(map.node_id, map.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    let in_type = proto_type_to_hwsim(type_input_a);
    let func = build_map_function(map.func.as_ref().unwrap(), &in_type);

    let map_node = Map::new(
        vec![input_channels.clone()],
        output_channel.clone(),
        func
    );
    Box::new(map_node)
}

fn gen_typeless_tuple_function(operation: Operation, usize: usize) -> TypelessFunction {
    TypelessFunction {
        operations: vec!{
            (operation, usize)
        },
        n_inputs: 2,
        n_outputs: 1,
    }
}

macro_rules! make_binary_op {
    ($operation:expr, $vt:expr) => {
        gen_typeless_tuple_function(
            $operation(
                Box::new(Operation::Variable(0, $vt[0].clone())),
                Box::new(Operation::Variable(1, $vt[1].clone()))
            ),
        0usize)
    };
}

macro_rules! make_unary_op {
    ($operation:expr, $vt:expr) => {
        gen_typeless_tuple_function(
            $operation(
                Box::new(Operation::Variable(0, $vt[0].clone()))
            ),
        0usize)
    };
}


fn build_map_function(func: &ElemtoElemFunc, vt: &Vec<ValueType>) -> TypelessFunction {
    match func.elem_elem_fn.as_ref().unwrap() {
        ElemElemFn::TupleAdd(_) => make_binary_op!(Operation::Add, vt),
        ElemElemFn::TupleSub(_) => make_binary_op!(Operation::Sub, vt),
        ElemElemFn::TupleMul(_) => make_binary_op!(Operation::Mul, vt),
        ElemElemFn::TupleDiv(_) => make_binary_op!(Operation::Div, vt),
        ElemElemFn::Square(_) => make_unary_op!(Operation::Square, vt),
        ElemElemFn::Exp(_) => make_unary_op!(Operation::Exp, vt),
        ElemElemFn::Pow(pow) => {
            let constant = pow.operand.as_ref().unwrap();
            let constant = match constant {
                graph_proto::pow::Operand::F32(c) => Operation::Constant(Value::Float(*c)),
                graph_proto::pow::Operand::F64(_) => todo!(),
                graph_proto::pow::Operand::I32(c) => Operation::Constant(Value::Int(*c)),
                graph_proto::pow::Operand::I64(c) => todo!(),
            };
            TypelessFunction {
                operations: vec![
                    (Operation::Pow(
                        Box::new(Operation::Variable(0, vt[0].clone())),
                        Box::new(constant)), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
        ElemElemFn::Tanh(_) => make_unary_op!(Operation::Tanh, vt),
        ElemElemFn::Concat(c) => {
            panic!("Concat should be handled in build_concat");
        },
        ElemElemFn::Add(add) => {
            let constant = add.operand.as_ref().unwrap();
            let constant = match constant {
                graph_proto::add::Operand::F32(c) => Operation::Constant(Value::Float(*c)),
                graph_proto::add::Operand::F64(_) => todo!(),
                graph_proto::add::Operand::I32(c) => Operation::Constant(Value::Int(*c)),
                graph_proto::add::Operand::I64(_) => todo!(),
            };
            TypelessFunction {
                operations: vec![
                    (Operation::Add(
                        Box::new(Operation::Variable(0, vt[0].clone())),
                        Box::new(constant)), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
        ElemElemFn::Sub(sub) => {
            let constant = sub.operand.as_ref().unwrap();
            let constant = match constant {
                graph_proto::sub::Operand::F32(c) => Operation::Constant(Value::Float(*c)),
                graph_proto::sub::Operand::F64(_) => todo!(),
                graph_proto::sub::Operand::I32(c) => Operation::Constant(Value::Int(*c)),
                graph_proto::sub::Operand::I64(_) => todo!(),
            };
            TypelessFunction {
                operations: vec![
                    (Operation::Sub(
                        Box::new(Operation::Variable(0, vt[0].clone())),
                        Box::new(constant)), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
        ElemElemFn::Mul(mul) =>  {
            let constant = mul.operand.as_ref().unwrap();
            let constant = match constant {
                graph_proto::mul::Operand::F32(c) => Operation::Constant(Value::Float(*c)),
                graph_proto::mul::Operand::F64(_) => todo!(),
                graph_proto::mul::Operand::I32(c) => Operation::Constant(Value::Int(*c)),
                graph_proto::mul::Operand::I64(_) => todo!(),
            };
            TypelessFunction {
                operations: vec![
                    (Operation::Mul(
                        Box::new(Operation::Variable(0, vt[0].clone())),
                        Box::new(constant)), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
        ElemElemFn::Div(div) => {
            let constant = div.operand.as_ref().unwrap();
            let constant = match constant {
                graph_proto::div::Operand::F32(c) => Operation::Constant(Value::Float(*c)),
                graph_proto::div::Operand::F64(_) => todo!(),
                graph_proto::div::Operand::I32(c) => Operation::Constant(Value::Int(*c)),
                graph_proto::div::Operand::I64(_) => todo!(),
            };
            TypelessFunction {
                operations: vec![
                    (Operation::Div(
                        Box::new(Operation::Variable(0, vt[0].clone())),
                        Box::new(constant)), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
        ElemElemFn::CausalMask(_causal_mask) => {
            // Causal Mask is translated into a predication-based implementation
            TypelessFunction {
                operations: vec![
                    (Operation::Lt(
                        Box::new(Operation::Variable(1, vt[1].clone())),
                        Box::new(Operation::Variable(2, vt[2].clone()))), 3),
                    (Operation::Sub(
                        Box::new(Operation::Constant(Value::Float(1.0))), 
                        Box::new(Operation::Variable(3, vt[1].clone()))), 4),
                    (Operation::Mul(
                        Box::new(Operation::Constant(Value::Float(f32::NEG_INFINITY))),
                        Box::new(Operation::Variable(4, vt[0].clone()))), 5),
                    (Operation::Mul(
                        Box::new(Operation::Variable(0, vt[0].clone())),
                        Box::new(Operation::Variable(3, vt[0].clone()))), 6),
                    (Operation::Add(
                        Box::new(Operation::Variable(5, vt[0].clone())),
                        Box::new(Operation::Variable(6, vt[0].clone()))
                    ), 0) // .. assume number 0 is the output?
                    ],
                n_inputs: 3,
                n_outputs: 1,
            }
        },
        ElemElemFn::Permute(permute) => {
            let permute = permute.permute_orders.iter().map(|v| *v as usize).collect::<Vec<_>>();
            TypelessFunction {
                operations: vec![
                    (Operation::Permute(
                        Box::new(Operation::Variable(0, vt[0].clone())),
                        permute), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
        ElemElemFn::ExpandStatic(expand_static) => {
            let ranks = expand_static
                .expand_ranks
                .iter()
                .map(|(u, v)| (*u as usize, *v as usize))
                .collect::<HashMap<usize, usize>>();

            TypelessFunction {
                operations: vec![
                    ((Operation::ExpandStatic(
                        Box::new(
                            Operation::Variable(0,vt[0].clone())
                        ), 
                        ranks)), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
        ElemElemFn::RepeatStatic(repeat_static_fn) => {
            TypelessFunction {
                operations: vec![
                    (Operation::RepeatStatic(
                        graph::function::RepeatStatic {
                            op: Box::new(Operation::Variable(0,vt[0].clone())),
                            expand_rank: repeat_static_fn.expand_rank as usize, 
                            expand_size: repeat_static_fn.expand_size as usize }), 0)],
                n_inputs: 1,
                n_outputs: 1,
            }
        },
    }
}

fn build_accum(
    accum: &graph_proto::Accum,
    type_input_a: &graph_proto::Sim,
    type_input_b: &graph_proto::Sim,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(accum.node_id, accum.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    let in_type = proto_type_to_hwsim(type_input_a);
    let accum_type = proto_type_to_hwsim(type_input_b);
    let compound_type = in_type.into_iter().chain(accum_type.into_iter()).collect();

    let func = build_accum_function(accum.accum_func.as_ref().unwrap(), &compound_type);

    Box::new(
        Accum::new(
            vec![*input_channel],
            output_channel.clone(),
            func,
            vec![],
            accum.rank as usize,
        )
    )
}

fn build_accum_function(func: &AccumFunc, vt: &Vec<ValueType>) -> TypelessFunction {
    match func.accum_fn.as_ref().unwrap() {
        graph_proto::accum_func::AccumFn::Add(accum_add) => make_binary_op!(Operation::Add, vt),
        graph_proto::accum_func::AccumFn::ScaleAdd(accum_scale_add) => {
            TypelessFunction {
                operations: vec!{
                    (Operation::ScaleAdd(Box::new(Operation::Variable(0, vt[0].clone())), 
                    Box::new(Operation::Variable(1, vt[1].clone())), 
                    Box::new(Operation::Variable(2, vt[2].clone()))
                ), 0)
                },
                n_inputs: 2,
                n_outputs: 1,
            }
        },
        graph_proto::accum_func::AccumFn::Max(accum_max) => make_binary_op!(Operation::Max, vt),

        /* We can use any function for dummy, it's just about the stop tokens being processed correctly */
        graph_proto::accum_func::AccumFn::Dummy(accum_dummy) => make_binary_op!(Operation::Add, vt),
    }
}

fn build_scan_exclusive(
    scan_exclusive: &graph_proto::ScanExclusive,
    type_input_a: &graph_proto::Sim,
    type_input_b: &graph_proto::Sim,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input_channel = channel_map.get(&(scan_exclusive.node_id, scan_exclusive.stream_idx)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();
    let type_ = proto_type_to_hwsim(type_input_a);
    let types = type_.iter().chain(type_.iter()).map(|v| v.clone()).collect::<Vec<_>>();
        
    let func = build_accum_function(scan_exclusive.fold_func.as_ref().unwrap(), &types);

    Box::new(
        Scan::new(
            input_channel.clone(), 
            output_channel.clone(), 
            func,
            None,
            scan_exclusive.rank as usize,
        )
    )
}

fn build_fn_block(
    fn_block: &graph_proto::FnBlock,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let binding = fn_block.func.as_ref().unwrap();
    let func = binding.elem_stream_fn.as_ref().unwrap();
    match func {
        graph_proto::elemto_stream_func::ElemStreamFn::Range(range) => {
            todo!("Repeat(range, range) -> Enumerate(range) -> Unzip(range) -> Get second element, drown first one. (Map id:b)");
        },
        graph_proto::elemto_stream_func::ElemStreamFn::Streamify(streamify) => {
            let input = channel_map.get(&(fn_block.node_id, fn_block.stream_idx)).unwrap();
            let output_channel = channel_map.get(&(id, None)).unwrap();

            Box::new(
                Streamify::new(
                    *input,
                    output_channel.clone()
                )
            )
        },
    }
}

fn build_zip(
    zip: &graph_proto::Zip,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input = channel_map.get(&(zip.node_id_a, zip.stream_idx_a)).unwrap();
    let input2 = channel_map.get(&(zip.node_id_b, zip.stream_idx_b)).unwrap();
    let output_channel = channel_map.get(&(id, None)).unwrap();

    Box::new(
        Zip::new(
            *input,
            *input2,
            vec![output_channel.clone()]
        )
    )
}

fn build_unzip(
    unzip: &graph_proto::Unzip,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input = channel_map.get(&(unzip.node_id, unzip.stream_idx)).unwrap();
    todo!();
    let out = channel_map.get(&(id, None)).unwrap();

    Box::new(
        Unzip::new(
            vec![input.clone()],
            out.clone(),
            out.clone(),
        )
    )
}

fn build_partition(
    partition: &graph_proto::Partition,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    let input = channel_map.get(&(partition.node_id_data, partition.stream_idx_data)).unwrap();
    let sel = channel_map.get(&(partition.node_id_control, partition.stream_idx_control)).unwrap();
    let out = partition.out_stream_idxes.iter().map(|idx| {
            *channel_map.get(&(id, Some(*idx))).unwrap()
        }).collect();

    Box::new(
        Partition::new(
            *input,
            *sel,
            out,
            1 as usize,
        )
    )
}

fn build_reassemble(
    reassemble: &graph_proto::Reassemble,
    id: u64,
    channel_map: &mut ChannelMap
) -> Box<dyn Node> {
    todo!();
/*
    let input = todo!();
    let sel = todo!();
    let out = todo!();

    Box::new(
        Reassemble::new(
            input.clone(),
            *sel,
            *out, 
            1 as usize,
        )
    ) */
}

#[test]
fn test_parse_proto() {
    let step_graph: StepGraph = {
        let file_contents = fs::read("res/gpt2.pb").unwrap();
        StepGraph::decode(file_contents.as_slice()).unwrap()
    };

    // print!("STeP Graph{:#?}", step_graph);
    
    let mut channel_map = ChannelMap::new();
    let (hwsim_graph, inputs, outputs) = build_from_proto(
        step_graph,
        &mut channel_map
    );


    let mut program_builder = ProgramBuilder::default();
    
    run_all_passes(hwsim_graph, &mut program_builder, &mut HashMap::new(), Some("."));

    println!("Inputs: {:#?}", inputs);
    println!("Outputs: {:#?}", outputs);
    
    // let cycles = parse_proto(step_graph, config);
    // assert!(cycles.is_some());
    // println!("Cycles: {}", cycles.unwrap());
}

/*
#[pyfunction]
fn run_graph(py: Python, proto: String, config: SimConfig) -> Option<u64> {
    let step_graph: StepGraph = {
        let file_contents = fs::read(proto).unwrap();
        StepGraph::decode(file_contents.as_slice()).unwrap()
    };

    let cycles = parse_proto(step_graph, config);

    match cycles {
        Some(cycles) => {
            println!("Cycles: {}", cycles);
            true
        }
        None => {
            println!("Failed to parse proto");
            false
        }
    };
    cycles
}

/// A Python module implemented in Rust.
#[pymodule]
fn hop(m: &Bound<'_, PyModule>) -> PyResult<()> {
    m.add_function(wrap_pyfunction!(run_graph, m)?)?;
    //    m.add_function(wrap_pyfunction!(run_graph_f64, m)?)?;
    Ok(())
}
 */