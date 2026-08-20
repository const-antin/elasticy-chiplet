use std::println;

use crate::hwsim::graph::nodes::{
    Accum, AccumRetile, AccumRetileAxis, AddressReader, AddressReaderRef, AddressWriter, Broadcast, Bufferize, CacheReadAddrGen, CacheWriteAddrGen, EagerMerge, ExpandRef, FilterLastTile, FlatmapCounter, Flatten, Map, MetaDataGen, Partition, Promote, PromoteOuter, RandomAddressWriter, Reassemble, RepeatRef, RepeatStatic, Reshape, RetileStreamify, SelectGen, StepDeparallelize, Streamify,
};
use crate::proto_driver::proto_headers::step_perf_ir_proto::{
    self as step_perf_ir_proto, data_type::Type, DimShape, ProgramGraph,
};

use crate::hwsim::graph::function::{BaseOp, TypelessFunction, Value, ValueType};
use crate::hwsim::graph::tile::{to_symbolic, SymTileDim};
use crate::hwsim::scalar::Scalar;
use crate::hwsim::passes::{
    broadcast_to_tree::BroadcastToTreePass, downtiler::Downtiler, exp_silu_pass::SiluToExpPass, exp_taylor_pass::ExpToTaylorPass, partition_to_tree::PartitionToTreePass, reassemble_to_tree::ReassembleToTreePass
};

use dam::channel::ChannelID;
use symbolica::parse;

fn dim_shapes_to_sym(shapes: &[DimShape]) -> Vec<SymTileDim> {
    shapes
        .iter()
        .map(|ds| match ds.r#type.as_ref().unwrap() {
            step_perf_ir_proto::dim_shape::Type::Static(v) => SymTileDim::Static(*v as usize),
            step_perf_ir_proto::dim_shape::Type::Dynamic(s) => SymTileDim::Dynamic(parse!(s)),
        })
        .collect()
}

/// Options applied to the decoded [`ProgramGraph`] before any IR nodes are built
/// (before streamify elimination, topological sort, and shape propagation).
#[derive(Clone, Debug, Default)]
pub struct GraphLoadOptions {
    /// For each entry, replaces tiled shapes and stride on that `LinearOffChipLoad` id,
    /// refreshes that operation's `out_stream_shape`, and optionally marks tensor axes as ragged
    /// (see [`LinearLoadShapeOverride::tensor_ragged`]). Empty = no rewriting.
    pub linear_load_shape_overrides: Vec<LinearLoadShapeOverride>,
}

/// Selects a `LinearOffChipLoad` by protobuf [`Operation::id`](step_perf_ir_proto::Operation)
/// (e.g. activations load `0`, or another load such as `25`).
///
/// Each vector entry in [`GraphLoadOptions::linear_load_shape_overrides`] is independent: its own
/// `tensor_shape_tiled`, `out_shape_tiled`, and optional ragged mask.
#[derive(Clone, Debug)]
pub struct LinearLoadShapeOverride {
    pub op_id: u32,
    pub tensor_shape_tiled: Vec<u32>,
    pub out_shape_tiled: Vec<u32>,
    /// Per-axis ragged flag, one per `out_shape_tiled` dimension.
    /// Codegen emits `ragged: True` for each `true` entry.
    /// Must match `out_shape_tiled.len()` when non-empty; empty means all axes static.
    pub tensor_ragged: Vec<bool>,
}

impl LinearLoadShapeOverride {
    pub fn new(op_id: u32, tensor_shape_tiled: Vec<u32>, out_shape_tiled: Vec<u32>) -> Self {
        Self {
            op_id,
            tensor_shape_tiled,
            out_shape_tiled,
            tensor_ragged: Vec::new(),
        }
    }
}

/// Row-major strides (in elements) for a tensor with the given per-dimension sizes.
fn row_major_stride_tiled(shape: &[u32]) -> Vec<u32> {
    let n = shape.len();
    let mut s = vec![0u32; n];
    if n == 0 {
        return s;
    }
    s[n - 1] = 1;
    for i in (0..n - 1).rev() {
        s[i] = s[i + 1] * shape[i + 1];
    }
    s
}

/// Mutates the [`LinearOffChipLoad`](step_perf_ir_proto::operation::OpType::LinearOffChipLoad)
/// whose [`Operation::id`](step_perf_ir_proto::Operation) equals [`LinearLoadShapeOverride::op_id`].
pub fn apply_linear_load_shape_override(
    program_graph: &mut ProgramGraph,
    o: &LinearLoadShapeOverride,
) -> Result<(), String> {
    use step_perf_ir_proto::dim_shape::Type as DimType;
    use step_perf_ir_proto::operation::OpType;

    if !o.tensor_ragged.is_empty() && o.tensor_ragged.len() != o.out_shape_tiled.len() {
        return Err(format!(
            "tensor_ragged length {} must equal out_shape_tiled length {}",
            o.tensor_ragged.len(),
            o.out_shape_tiled.len()
        ));
    }

    let stride = row_major_stride_tiled(&o.tensor_shape_tiled);
    if stride.len() != o.tensor_shape_tiled.len() {
        return Err("row_major_stride_tiled length mismatch".to_string());
    }

    let mut found = false;
    for op in program_graph.operators.iter_mut() {
        if op.id != o.op_id {
            continue;
        }
        if let Some(OpType::LinearOffChipLoad(load)) = op.op_type.as_mut() {
            load.tensor_shape_tiled.clone_from(&o.tensor_shape_tiled);
            load.out_shape_tiled.clone_from(&o.out_shape_tiled);
            load.stride.clone_from(&stride);
            op.out_stream_shape = o
                .out_shape_tiled
                .iter()
                .map(|&d| DimShape {
                    r#type: Some(DimType::Static(d)),
                })
                .collect();
            found = true;
            break;
        }
        return Err(format!(
            "operation id {} is not a LinearOffChipLoad",
            o.op_id
        ));
    }

    if !found {
        return Err(format!(
            "no operation with id {}",
            o.op_id
        ));
    }
    Ok(())
}

/// Applies [`apply_linear_load_shape_override`] for each entry, in order.
pub fn apply_linear_load_shape_overrides(
    program_graph: &mut ProgramGraph,
    overrides: &[LinearLoadShapeOverride],
) -> Result<(), String> {
    for o in overrides {
        apply_linear_load_shape_override(program_graph, o)?;
    }
    Ok(())
}

/// After [`parse_to_nodes_graph`], copies [`LinearLoadShapeOverride::tensor_ragged`] into
/// [`AddressReader::ragged`] for the matching `op_id`/`file_path_id`. Packed codegen reads
/// `ragged` directly to emit per-axis `ragged: True/False` in Bluespec.
fn apply_address_reader_tensor_ragged_overrides(
    nodes: &mut NodeVec,
    overrides: &[LinearLoadShapeOverride],
) {
    for o in overrides {
        if o.tensor_ragged.is_empty() {
            continue;
        }
        let id = o.op_id as usize;
        for n in nodes.iter_mut() {
            let Some(ar) = n.as_any_mut().downcast_mut::<AddressReader>() else {
                continue;
            };
            if ar.file_path_id != id {
                continue;
            }
            if ar.ragged.len() != o.tensor_ragged.len() {
                panic!(
                    "AddressReader op id {}: ragged len {} != override tensor_ragged len {}",
                    o.op_id,
                    ar.ragged.len(),
                    o.tensor_ragged.len()
                );
            }
            ar.ragged = o.tensor_ragged.clone();
            break;
        }
    }
}

/// `RandomOffChipLoad` is parsed from `tile_row` / `tile_col`, `tensor_shape_tiled`, etc.
/// The protobuf `out_stream_shape` is ignored for now (can carry large dynamic expressions).
fn strip_random_off_chip_load_out_stream_shapes(graph: &mut ProgramGraph) {
    use step_perf_ir_proto::operation::OpType;
    for op in graph.operators.iter_mut() {
        if matches!(op.op_type.as_ref(), Some(OpType::RandomOffChipLoad(_))) {
            op.out_stream_shape.clear();
        }
    }
}

fn decode_program_graph(file_name: &str) -> ProgramGraph {
    use prost::Message;
    use std::fs;

    let file_contents = fs::read(file_name).expect("failed to read pb");
    let mut graph = ProgramGraph::decode(file_contents.as_slice()).expect("failed to decode ProgramGraph");
    strip_random_off_chip_load_out_stream_shapes(&mut graph);
    graph
}

/// Rewrites `Reshape(split_dim, chunk_size=1)` nodes into `Promote(rank=split_dim)` nodes.
/// Splitting a dimension into chunks of size 1 just inserts a unit dimension, which is
/// exactly what Promote does, and Promote is cheaper to simulate/lower than a general Reshape.
/// Only plain reshapes (no pad stream, no fill element) are rewritten.
fn rewrite_reshape_chunk1_to_promote(nodes: NodeVec) -> NodeVec {
    nodes
        .into_iter()
        .map(|node| {
            if let Some(reshape) = node.as_any().downcast_ref::<Reshape>() {
                if reshape.pad_stream.is_none()
                    && reshape.elem.is_none()
                    && reshape.split_dims.len() == 1
                    && reshape.chunk_sizes == [1]
                {
                    return match reshape.tile_size.clone() {
                        Some(tile_size) => Box::new(Promote::new_with_tile_size(
                            reshape.input,
                            reshape.output,
                            reshape.split_dims[0],
                            tile_size,
                        )) as Box<dyn crate::hwsim::graph::nodes::Node>,
                        None => Box::new(Promote::new(
                            reshape.input,
                            reshape.output,
                            reshape.split_dims[0],
                        )),
                    };
                }
            }
            node
        })
        .collect()
}

fn finish_pre_downtile_load(mut nodes: NodeVec) -> NodeVec {
    nodes = rewrite_reshape_chunk1_to_promote(nodes);
    nodes = crate::hwsim::passes::eliminate_streamify::EliminateStreamify::run(nodes);
    // After Streamify is folded out of the token loop, each Bufferize's
    // `token_requests` edges are produced directly by Repeat\* nodes (for
    // user-authored Bufferize→Repeat chains). Mark those Bufferizes so the
    // runtime drain path promotes `t_st` alongside `st` on the dealloc'ing
    // last tile of each replay. The downtiler's per-lane scatter buffers
    // are inserted later and leave the flag at its default `false`, so
    // their physical-only replay semantics are unchanged.
    nodes = crate::hwsim::passes::annotate_buffer_token_promotion::AnnotateBufferTokenPromotion::run(nodes);
    let mut nodes = topological_sort_nodes(nodes);
    propagate_out_shapes(&mut nodes);
    nodes
}

/// A graph of hardware simulation nodes.
pub type NodeVec = Vec<Box<dyn crate::hwsim::graph::nodes::Node>>;

/// Packing result: each group is (name, node indices, node types).
pub type PackedGroups = Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>;

pub fn parse_to_nodes_graph(
    program_graph: &ProgramGraph,
) -> Vec<Box<dyn crate::hwsim::graph::nodes::Node>> {
    parse_to_nodes_graph_inner(program_graph, None)
}

pub fn parse_to_nodes_graph_with_groups(
    program_graph: &ProgramGraph,
    op_groups: &std::collections::HashMap<u32, u32>,
) -> Vec<Box<dyn crate::hwsim::graph::nodes::Node>> {
    parse_to_nodes_graph_inner(program_graph, Some(op_groups))
}

fn parse_to_nodes_graph_inner(
    program_graph: &ProgramGraph,
    op_groups: Option<&std::collections::HashMap<u32, u32>>,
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
                // Record the protobuf origin (producer_op_id, out_stream_idx)
                // for cross-simulator correlation. See channel_provenance.
                crate::hwsim::graph::channel_provenance::record(cid, $id, $idx);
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
                // Record the protobuf origin (producer_op_id, out_stream_idx)
                // for cross-simulator correlation. See channel_provenance.
                crate::hwsim::graph::channel_provenance::record(cid, $id, $idx);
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

    // Pre-compute how many leading dims out_stream_shape has beyond
    // out_shape_tiled for each AR/ARRef, then forward-propagate through
    // transparent operations so RepeatRef can adjust its rank.
    let ar_shape_deltas: std::collections::HashMap<u32, usize> = {
        use step_perf_ir_proto::operation::OpType;
        let mut deltas = std::collections::HashMap::<u32, usize>::new();
        for op in program_graph.operators.iter() {
            if op.out_stream_shape.is_empty() { continue; }
            let oss_len = op.out_stream_shape.len();
            match &op.op_type {
                Some(OpType::LinearOffChipLoad(l)) if oss_len > l.out_shape_tiled.len() =>
                    { deltas.insert(op.id, oss_len - l.out_shape_tiled.len()); }
                Some(OpType::LinearOffChipLoadRef(l)) if oss_len > l.out_shape_tiled.len() =>
                    { deltas.insert(op.id, oss_len - l.out_shape_tiled.len()); }
                _ => {}
            }
        }
        for _ in 0..20 {
            let mut changed = false;
            for op in program_graph.operators.iter() {
                if deltas.contains_key(&op.id) { continue; }
                let mut candidates: Vec<u32> = Vec::new();
                match &op.op_type {
                    Some(OpType::Broadcast(b))       => candidates.push(b.input_id),
                    Some(OpType::Bufferize(b))       => candidates.push(b.input_id),
                    Some(OpType::Flatten(f))          => candidates.push(f.input_id),
                    Some(OpType::Promote(p))          => candidates.push(p.input_id),
                    Some(OpType::PromoteOuter(p))     => candidates.push(p.input_id),
                    Some(OpType::RepeatStatic(r))     => candidates.push(r.input_id),
                    Some(OpType::Streamify(s))        => candidates.push(s.input_id),
                    Some(OpType::Unarymap(u))         => candidates.push(u.input_id),
                    Some(OpType::Accum(a))            => candidates.push(a.input_id),
                    Some(OpType::Reshape(r))          => candidates.push(r.input_id),
                    Some(OpType::OffChipStore(s))     => candidates.push(s.input_id),
                    Some(OpType::Binarymap(b))        => candidates.push(b.input_id1),
                    Some(OpType::BinarymapAccum(a))   => candidates.push(a.input_id1),
                    Some(OpType::RepeatRef(r))        => candidates.push(r.input_id),
                    Some(OpType::ExpandRef(e))        => candidates.push(e.input_id),
                    Some(OpType::FlatmapCounter(f))   => candidates.push(f.input_id),
                    Some(OpType::PrinterContext(p))   => candidates.push(p.input_id),
                    Some(OpType::ConsumerContext(c))  => candidates.push(c.input_id),
                    _ => {}
                };
                for id in candidates {
                    if let Some(&d) = deltas.get(&id) {
                        deltas.insert(op.id, d);
                        changed = true;
                        break;
                    }
                }
            }
            if !changed { break; }
        }
        deltas
    };

    // First pass: create all channels based on operation IDs

    for operation in program_graph.operators.iter() {
        let nodes_before = nodes.len();
        match &operation.op_type {
            Some(step_perf_ir_proto::operation::OpType::Unarymap(unary)) => {
                // Input channel
                let input = get_or_create_input!(unary.input_id, unary.stream_idx.unwrap_or(0));
                // Output channel
                let output = get_or_create_output!(operation.id, 0);

                macro_rules! skip_with_passthrough {
                    () => {{
                        input_channels.insert((operation.id, 0), vec![input]);
                        continue;
                    }};
                }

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
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::MulConstant(
                                    mul_constant,
                                ) => {
                                    let c = mul_constant.constant_float.unwrap_or(
                                        mul_constant.constant.map(|v| v as f32).unwrap_or(1.0)
                                    );
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::Mul(
                                                BaseOp::Variable(0, ValueType::Float),
                                                BaseOp::Constant(Value::Float(c)),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::Rsqrt(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::Rsqrt(
                                                BaseOp::Variable(0, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::Pow2(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::Pow(
                                                BaseOp::Constant(Value::Float(2.0)),
                                                BaseOp::Variable(0, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::AddConstant(
                                    add_constant,
                                ) => {
                                    let c = add_constant.constant_float.unwrap_or(
                                        add_constant.constant.map(|v| v as f32).unwrap_or(0.0)
                                    );
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::Add(
                                                BaseOp::Variable(0, ValueType::Float),
                                                BaseOp::Constant(Value::Float(c)),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                _ => {
                                    panic!(
                                    "Skipping unsupported unary op ({:?}) dtypes {:?}->{:?}, wiring input->output",
                                    unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap(),
                                    unary.dtype_a,
                                    unary.dtype_b
                                );
                                    skip_with_passthrough!();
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
                                    "Skipping unsupported unary op ({:?}) dtypes {:?}->{:?}, wiring input->output",
                                    unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap(),
                                    unary.dtype_a,
                                    unary.dtype_b
                                );
                                    skip_with_passthrough!();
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
                                    "Skipping unsupported unary op ({:?}) dtypes {:?}->{:?}, wiring input->output",
                                    unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap(),
                                    unary.dtype_a,
                                    unary.dtype_b
                                );
                                    skip_with_passthrough!();
                                }
                            };
                        func_typed
                    }
                    _ => {
                        println!("func: {:?}", unary.func);
                        println!(
                            "Skipping unsupported unary op dtypes {:?}->{:?}, wiring input->output",
                            unary.dtype_a, unary.dtype_b
                        );
                        skip_with_passthrough!();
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
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::hwsim::graph::function::Operation::Matmul(
                                                BaseOp::Variable(0, ValueType::Float),
                                                BaseOp::Variable(1, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 2,
                                        n_outputs: 1,
                                    }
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
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::RowWiseAppend(_) => {
                                println!("[BinaryMap] RowWiseAppend (F32, F32) -> F32 - row-wise concatenation");
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::RowWiseAppend(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::ColWiseAppend(_) => {
                                println!("[BinaryMap] ColWiseAppend (F32, F32) -> F32 - column-wise concatenation");
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::ColWiseAppend(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::SetOffset(_) => {
                                println!("[BinaryMap] SetOffset (F32, F32) -> F32 - memory offset operation");
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::SetOffset(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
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
                    (Type::F32(dtype_in1), Type::U64(dtype_in2), Type::F32(dtype_out)) => {
                        let func_typed = match binary
                            .func
                            .as_ref()
                            .unwrap()
                            .elem_elem_fn
                            .as_ref()
                            .unwrap()
                        {
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::SetOffset(_) => {
                                println!("[BinaryMap] SetOffset (F32, U64) -> F32 - applies offset to F32 tensor using U64 offset");
                                TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::SetOffset(
                                            BaseOp::Variable(0, ValueType::Float),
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
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::CacheWriteAddrGen(cag) => {
                                println!("[BinaryMap] CacheWriteAddrGen (U64, U64) -> U64 - generates write addresses for cache, offset_per_idx: {}", cag.offset_per_idx);
                                // Dedicated node (see hwsim::graph::nodes::CacheWriteAddrGen)
                                // instead of a generic Map+Operation, so
                                // passes::contract_kv_cache::ContractKvWrites can pattern-match
                                // on the concrete type. Bypasses the shared Map push below.
                                nodes.push(Box::new(CacheWriteAddrGen::new_with_tile_size(
                                    input_1,
                                    input_2,
                                    cag.offset_per_idx,
                                    output,
                                    to_symbolic(&binary.dtype_out),
                                )));
                                continue;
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

                for (i, rank) in (flatten.min_rank + 1..=flatten.max_rank).rev().enumerate() {
                    nodes.push(Box::new(Flatten::new_with_tile_size(
                        all_channels[i],
                        all_channels[i + 1],
                        vec![(rank) as usize],
                        to_symbolic(&flatten.dtype),
                    )));
                }
            }
            Some(step_perf_ir_proto::operation::OpType::Reshape(reshape)) => {
                println!("Building a classic reshape node: {:?}.", reshape);

                // Input channel
                let input_channel =
                    get_or_create_input!(reshape.input_id, reshape.stream_idx.unwrap_or(0));
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);

                let mut reshape_node = Reshape::new_with_tile_size(
                    input_channel,
                    output_channel,
                    None,
                    vec![reshape.split_dim as usize],
                    vec![reshape.chunk_size as usize],
                    None,
                    to_symbolic(&reshape.dtype),
                );

                if reshape.add_outer_dim {
                    println!("Reshape with add_outer_dim=True: marking for rank promotion");
                    reshape_node.add_outer_dim = true;
                }

                if let Some(_func) = reshape.pad_func.as_ref() {
                    println!("Found reshape with padding stream in graph that does not output padding stream.");
                    println!("The padding function is {:?}", _func);
                }


                println!("Built a classic reshape node.");

                // Create a Reshape node
                nodes.push(Box::new(reshape_node))
            }
            Some(step_perf_ir_proto::operation::OpType::ReshapePadStream(rs_pad)) => {

                println!("Building a ReshapePadStream variant of Reshape: {:?}.", rs_pad);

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

                match accum.func.as_ref().unwrap().accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::accum_func::AccumFn::RetileRow(_retile_row) => {
                        let row_limit = match to_symbolic(&accum.dtype_b)[0] {
                            SymTileDim::Static(v) => v as usize,
                            SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                        };
                        assert!(row_limit != 0, "AccumRetile: row_limit must be greater than 0 (RowLimit is {:?}, ColLimit is {:?})", accum.tile_row, accum.tile_col);
                        nodes.push(Box::new(AccumRetile::new_with_tile_size(
                            input_channel,
                            output_channel,
                            accum.rank as usize,
                            row_limit,
                            AccumRetileAxis::Row,
                            to_symbolic(&accum.dtype_b),
                        )));
                        continue;
                    }
                    step_perf_ir_proto::accum_func::AccumFn::RetileCol(_retile_col) => {
                        let col_limit = match to_symbolic(&accum.dtype_b)[1] {
                            SymTileDim::Static(v) => v as usize,
                            SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                        };
                        assert!(col_limit != 0, "AccumRetileCol {:?}: col_limit must be greater than 0 (RowLimit is {:?}, ColLimit is {:?})", accum, accum.tile_row, accum.tile_col);
                        nodes.push(Box::new(AccumRetile::new_with_tile_size(
                            input_channel,
                            output_channel,
                            accum.rank as usize,
                            col_limit,
                            AccumRetileAxis::Col,
                            to_symbolic(&accum.dtype_b),
                        )));
                        continue;
                    }
                    _ => {}
                }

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
                    step_perf_ir_proto::accum_func::AccumFn::SignalReqAllRead(_signal) => {
                        println!("SignalReqAllRead accumulation operation");
                        TypelessFunction {
                            operations: vec![(
                                crate::hwsim::graph::function::Operation::SignalReqAllRead(
                                    BaseOp::Variable(0, ValueType::Float),
                                ),
                                vec![0],
                            )],
                            n_inputs: 1,
                            n_outputs: 1,
                        }
                    },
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
            }
            Some(step_perf_ir_proto::operation::OpType::Bufferize(bufferize)) => {
                let input_channel =
                    get_or_create_input!(bufferize.input_id, bufferize.stream_idx.unwrap_or(0));
                let output_channel = get_or_create_output!(operation.id, 0);
                nodes.push(Box::new(Bufferize::new_with_tile_size(
                    input_channel,
                    output_channel,
                    bufferize.rank as usize,
                    to_symbolic(&bufferize.dtype),
                )))
            }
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


                let ts_tiled = load.tensor_shape_tiled.clone();
                let os_tiled = load.out_shape_tiled.clone();

                // Create an AddressReader node for OffChipLoad
                nodes.push(Box::new(AddressReader::new_with_tile_size(
                    output_channel,
                    // load.npy_path.clone(),
                    operation.id as usize,
                        [
                            SymTileDim::Static(load.tile_row as usize),
                            SymTileDim::Static(load.tile_col as usize),
                        ],
                    ts_tiled
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    load.stride
                        .iter()
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>(),
                    os_tiled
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
                    if random_store.transposed {
                        [
                            SymTileDim::Static(random_store.tile_col as usize),
                            SymTileDim::Static(random_store.tile_row as usize),
                        ]
                    } else {
                        [
                            SymTileDim::Static(random_store.tile_row as usize),
                            SymTileDim::Static(random_store.tile_col as usize),
                        ]
                    }, // TODO: Could be wrong way around.
                    random_store.transposed,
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
                // TEMPORARY: build AddressReaderRef instead of RandomAddressReader
                let shape_tiled: Vec<SymTileDim> = vec![SymTileDim::Static(0)];
                /*random_load
                    .tensor_shape_tiled
                    .iter()
                    .map(|&dim| SymTileDim::Static(dim as usize))
                    .collect();
                */
                nodes.push(Box::new(AddressReaderRef::new_with_tile_size(
                    input_channel,
                    output_channel,
                    operation.id as usize,
                    [
                        SymTileDim::Static(random_load.tile_row as usize),
                        SymTileDim::Static(random_load.tile_col as usize),
                    ],
                    random_load.transposed,
                    shape_tiled.clone(),
                    shape_tiled.clone(),
                    shape_tiled,
                    0, // trigger_rank
                    dtype,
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
                                false => TypelessFunction {
                                    operations: vec![(
                                        crate::hwsim::graph::function::Operation::Matmul(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                },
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

                let partition_indices = 1..=reassemble.input_id_list.len();

                // Create a Reassemble node for FlatReassemble
                nodes.push(Box::new(Reassemble::new_with_tile_size(
                    input_channels,
                    select_channel,
                    output_channel,
                    reassemble.reassemble_rank as usize,
                    to_symbolic(&reassemble.input_dtype),
                    3,
                    partition_indices.collect(),
                    0,
                    control_n,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Streamify(streamify)) => {
                let input_channel =
                    get_or_create_input!(streamify.input_id, streamify.stream_idx.unwrap_or(0));
                let output_channel = get_or_create_output!(operation.id, 0);

                assert!(
                    streamify.repeat_factor.len() <= 1,
                    "Streamify.repeat_factor is expected to have at most one entry, got {:?}",
                    streamify.repeat_factor
                );
                let repeat_factor = streamify.repeat_factor.first().copied().unwrap_or(1);

                if repeat_factor != 1 {
                    // Splice a RepeatStatic in front of the Streamify: input -> RepeatStatic -> Streamify -> output.
                    let repeated_channel = ChannelID::new();
                    nodes.push(Box::new(RepeatStatic::new_with_tile_size(
                        input_channel,
                        repeat_factor as usize,
                        repeated_channel,
                        to_symbolic(&streamify.dtype),
                    )));
                    nodes.push(Box::new(Streamify::new_with_tile_size(
                        repeated_channel,
                        output_channel,
                        to_symbolic(&streamify.dtype),
                    )))
                } else {
                    nodes.push(Box::new(Streamify::new_with_tile_size(
                        input_channel,
                        output_channel,
                        to_symbolic(&streamify.dtype),
                    )))
                }
            }
            Some(step_perf_ir_proto::operation::OpType::FlatmapFilterRowStreamify(streamify)) => {
                // Input channel
                let input_channel =
                    get_or_create_input!(streamify.input_id, streamify.stream_idx.unwrap_or(0));
                let mask_channel = streamify.mask_id.map(|mask_id| {
                    get_or_create_input!(mask_id, streamify.mask_stream_idx.unwrap_or(0))
                });
                // Output channel
                let output_channel = get_or_create_output!(operation.id, 0);
                // println!("Mask id: {:?}", streamify.mask_id);

                // Create a Streamify node
                nodes.push(Box::new(RetileStreamify::new_with_tile_size(
                    input_channel,
                    output_channel,
                    true,
                    mask_channel,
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
                    operation.id as usize,
                    if (load_ref.transposed) {
                        [
                            SymTileDim::Static(load_ref.tile_col as usize),
                            SymTileDim::Static(load_ref.tile_row as usize),
                        ]
                    } else {
                        [
                            SymTileDim::Static(load_ref.tile_row as usize),
                            SymTileDim::Static(load_ref.tile_col as usize),
                        ]
                    },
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
                    {
                        
                        println!("Old x: {:?}", load_ref.out_shape_tiled);
                        let x = load_ref
                        .out_shape_tiled
                        .iter()
                        .take(load_ref.tensor_shape_tiled.len())
                        .map(|&dim| SymTileDim::Static(dim as usize))
                        .collect::<Vec<_>>();

                        println!("x: {:?}", x);
                        x
                    },
       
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

                nodes.push(Box::new(RepeatRef::new_with_tile_size(
                    input_channel,
                    ref_channel,
                    output_channel,
                    repeat_ref.rank as usize,
                    to_symbolic(&repeat_ref.dtype),
                )))
            }
            // TODO(parser): DynLinearOffChipLoad — a *dynamic-shaped* tensor load, needed
            // for MoE expert weight loads where the tile count varies per expert/batch
            // (see the disabled MoE section in
            // step_tl/end_to_end/dynamic_combined_elasticy.py). Not hit by any graph
            // today (dynamic_combined_elasticy's MoE call is commented out), but will
            // panic here the moment that section is re-enabled. Model it similarly to
            // the `LinearOffChipLoad` arm below, plus whatever dynamic-extent plumbing
            // `DynStreamify` / `dyn_off_chip_load.rs`-style nodes already use elsewhere.
            Some(step_perf_ir_proto::operation::OpType::DynLinearOffChipLoad(_dyn_load)) => {
                todo!("DynLinearOffChipLoad: dynamic-shaped tensor load not implemented yet")
            }
            // TODO(parser): DynOffChipStore — dynamic-shaped counterpart of
            // `OffChipStore`, needed for MoE expert output stores (variable tile count
            // per expert/batch). Not hit by any graph today; mirror the `OffChipStore`
            // arm above once the dynamic-extent story for loads is settled.
            Some(step_perf_ir_proto::operation::OpType::DynOffChipStore(_dyn_store)) => {
                todo!("DynOffChipStore: dynamic-shaped tensor store not implemented yet")
            }
            // TODO(parser): ExpertAddrGen — generates per-expert base addresses
            // (expert_addr_base + input_id * num_tile_per_expert) for MoE weight
            // gather/scatter. Not hit by any graph today; mirror the
            // `CacheReadAddrGen` arm above (single input channel -> address-generating
            // Map node) once `Operation` grows an ExpertAddrGen variant.
            Some(step_perf_ir_proto::operation::OpType::ExpertAddrGen(_expert_addr)) => {
                todo!("ExpertAddrGen: MoE expert address generation not implemented yet")
            }
            Some(step_perf_ir_proto::operation::OpType::EagerMerge(em)) => {
                let input_channels: Vec<ChannelID> = em
                    .input_id_list
                    .iter()
                    .zip(em.input_stream_idx_list.iter())
                    .map(|(id, idx)| {
                        let idx = if *idx < 0 { 0 } else { *idx };
                        get_or_create_input!(*id, idx as u32)
                    })
                    .collect();
                let output_channel = get_or_create_output!(operation.id, 0);
                let index_output_channel = get_or_create_output!(operation.id, 1);
                let n_inputs = input_channels.len();
                let tile = to_symbolic(&em.dtype);

                nodes.push(Box::new(EagerMerge::new_with_tile_size(
                    input_channels,
                    output_channel,
                    index_output_channel,
                    em.input_rank as usize,
                    tile.clone(),
                    tile,
                    Scalar::FP32(0.0),
                    Scalar::FP32(0.0),
                    vec![None; n_inputs],
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::CacheReadAddrGen(cache_read)) => {
                println!("CacheReadAddrGen: idx_id={}, seq_len_id={}, offset_per_idx={}",
                    cache_read.idx_id, cache_read.seq_len_id, cache_read.offset_per_idx);
                let idx_channel = get_or_create_input!(cache_read.idx_id, cache_read.idx_stream_idx.unwrap_or(0));
                let seq_len_channel = get_or_create_input!(cache_read.seq_len_id, cache_read.seq_len_stream_idx.unwrap_or(0));
                let output_channel = get_or_create_output!(operation.id, 0);

                // Dedicated node (see hwsim::graph::nodes::CacheReadAddrGen) instead of a
                // generic Map+Operation, so passes::contract_kv_cache::ContractKvReads can
                // pattern-match on the concrete type.
                nodes.push(Box::new(CacheReadAddrGen::new_with_tile_size(
                    idx_channel,
                    seq_len_channel,
                    cache_read.offset_per_idx,
                    output_channel,
                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::FilterLastTile(op)) => {
                let input = get_or_create_input!(op.seq_len_id, op.seq_len_stream_idx.unwrap_or(0));
                let output = get_or_create_output!(operation.id, 0);

                let node = FilterLastTile::new_with_tile_size(
                    input,
                    output,
                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                );
                nodes.push(Box::new(node));
            }
            Some(step_perf_ir_proto::operation::OpType::StaticReassemble(reassemble)) => {
                println!("StaticReassemble: {} inputs, merge_rank={}",
                    reassemble.input_id_list.len(), reassemble.merge_rank);
                let input_channels: Vec<ChannelID> = reassemble
                    .input_id_list
                    .iter()
                    .zip(reassemble.input_stream_idx_list.iter())
                    .map(|(id, idx)| {
                        let idx = if *idx < 0 { 0 } else { *idx as u32 };
                        get_or_create_input!(*id, idx)
                    })
                    .collect();
                let output_channel = get_or_create_output!(operation.id, 0);

                reassemble.switch_cycles.iter().for_each(|&cycle| {
                    assert_eq!(cycle, 1, "StaticReassemble expects switch_cycle to be 1, got {:?}", reassemble.switch_cycles[0]);
                });

                let switch_cycles: Vec<usize> = if reassemble.switch_cycles.is_empty() {
                    vec![1; input_channels.len()]
                } else {
                    reassemble.switch_cycles.iter().map(|&c| c as usize).collect()
                };

                nodes.push(Box::new(StepDeparallelize::new_with_tile_size(
                    input_channels,
                    output_channel,
                    reassemble.merge_rank as usize, // rank
                    switch_cycles,
                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                    None,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::RetileStreamify(retile)) => {
                println!("RetileStreamify: input_id={}, split_row={}, filter_mask={}, chunk={}",
                    retile.input_id, retile.split_row, retile.filter_mask, retile.chunk);
                let input_channel = get_or_create_input!(retile.input_id, retile.stream_idx.unwrap_or(0));
                let output_channel = get_or_create_output!(operation.id, 0);

                // Note: filter_mask is an optional INPUT field in RetileStreamify, but the protobuf
                // only provides a boolean flag with no specification of which operator produces it.
                // Since we can't determine the producer, we leave filter_mask as None.
                // If the mask is needed, the protobuf should be extended with mask_id and mask_stream_idx.

                // Create a RetileStreamify node
                nodes.push(Box::new(RetileStreamify::new_with_tile_size(
                    input_channel,
                    output_channel,
                    retile.split_row,
                    None,  // filter_mask not specified in protobuf
                    to_symbolic(&retile.dtype),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Parallelize(parallelize)) => {
                let input = get_or_create_input!(parallelize.input_id, parallelize.input_stream_idx.unwrap_or(0));
                let outputs: Vec<ChannelID> = (0..parallelize.num_consumers)
                    .map(|i| get_or_create_output!(operation.id, i))
                    .collect();

                // STeP IR `Parallelize`: round-robins into `outputs`. Distinct from
                // `nodes::Parallelize`, which is a downtiler-internal adapter node.
                let switch_cycles: Vec<usize> = if parallelize.switch_cycles.is_empty() {
                    vec![1; parallelize.num_consumers as usize]
                } else {
                    parallelize.switch_cycles.iter().map(|&c| c as usize).collect()
                };
                nodes.push(Box::new(crate::hwsim::graph::nodes::StepParallelize::new_with_tile_size(
                    input,
                    outputs,
                    parallelize.parallelize_rank as usize,
                    switch_cycles,
                    to_symbolic(&parallelize.input_dtype),
                    None,
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::ConsumerContext(consumer)) => {
                // ConsumerContext is a metadata node - pass through the input unchanged
                let input = get_or_create_input!(consumer.input_id, consumer.stream_idx.unwrap_or(0));
                let output = get_or_create_output!(operation.id, 0);
                // Use Promote as a pass-through since ConsumerContext doesn't modify data
                nodes.push(Box::new(crate::hwsim::graph::nodes::Promote::new(input, output, 0)))
            }
            _ => {
                panic!("Unsupported operation type: {:?}", operation.op_type);
            }
        }

        // Operation-level parallel_factor (proto field 48) onto new nodes
        let pf = if operation.parallel_factor == 0 {
            1
        } else {
            operation.parallel_factor
        };
        for node in &mut nodes[nodes_before..] {
            let meta = node.get_meta_mut();
            meta.parallel_factor = pf;
        }

        // Stamp group_id as context on all nodes created by this operation
        if let Some(groups) = op_groups {
            if let Some(&gid) = groups.get(&operation.id) {
                for node in &mut nodes[nodes_before..] {
                    let meta = node.get_meta_mut();
                    meta.context = Some(gid as usize);
                }
            }
        }

        // Set out_shape from explicit proto out_stream_shape on the last node
        if !operation.out_stream_shape.is_empty() && nodes.len() > nodes_before {
            if !matches!(
                operation.op_type.as_ref(),
                Some(step_perf_ir_proto::operation::OpType::RandomOffChipLoad(_))
            ) {
                let shape = dim_shapes_to_sym(&operation.out_stream_shape);
                let last = nodes.last_mut().unwrap();
                last.get_meta_mut().out_shape = Some(shape);
            }
        }
    }

    // Validate graph connectivity:
    // 1. Each EdgeID must have exactly ONE producer
    // 2. Each consumed EdgeID must have a producer
    {
        use std::collections::HashMap;
        let mut edge_producers: HashMap<ChannelID, usize> = HashMap::new(); // EdgeID -> producer_node_idx

        // Collect all producers and check for duplicates
        for (node_idx, node) in nodes.iter().enumerate() {
            for output in node.get_outputs() {
                if let Some(prev_node_idx) = edge_producers.get(&output) {
                    panic!(
                        "EdgeID {:?} has multiple producers!\n  Producer 1: node {}\n  Producer 2: node {}",
                        output, prev_node_idx, node_idx
                    );
                }
                edge_producers.insert(output, node_idx);
            }
        }

        // Check: every consumed EdgeID must have a producer
        for (node_idx, node) in nodes.iter().enumerate() {
            for input in node.get_inputs() {
                if !edge_producers.contains_key(&input) {
                    panic!(
                        "EdgeID {:?} is consumed by node {} ({:?}) but has no producer!\n\
                        This means an operator was either skipped/not implemented or called get_or_create_input with wrong parameters.",
                        input, node_idx, node
                    );
                }
            }
        }
    }

    nodes
}

fn topological_sort_nodes(nodes: NodeVec) -> NodeVec {
    use std::collections::{HashMap, HashSet, VecDeque};
    use crate::hwsim::graph::nodes::{Bufferize, EdgeID};

    let n = nodes.len();
    // Only map data_outputs (not token_outputs) for Bufferize to avoid
    // feedback cycles from token_requests → data_outputs.
    let mut output_to_node: HashMap<EdgeID, usize> = HashMap::new();
    for (i, node) in nodes.iter().enumerate() {
        if let Some(buf) = node.as_any().downcast_ref::<Bufferize>() {
            for out in &buf.data_outputs {
                output_to_node.insert(*out, i);
            }
            for out in &buf.token_outputs {
                output_to_node.insert(*out, i);
            }
        } else {
            for out in node.get_outputs() {
                output_to_node.insert(out, i);
            }
        }
    }

    let mut in_degree = vec![0usize; n];
    let mut adj: Vec<Vec<usize>> = vec![vec![]; n];
    for (i, node) in nodes.iter().enumerate() {
        // For Bufferize, only data_inputs are forward dependencies;
        // token_requests are feedback and must not create edges.
        let forward_inputs: Vec<EdgeID> = if let Some(buf) = node.as_any().downcast_ref::<Bufferize>() {
            buf.data_inputs.clone()
        } else {
            node.get_inputs()
        };
        let mut deps: HashSet<usize> = HashSet::new();
        for inp in forward_inputs {
            if let Some(&producer) = output_to_node.get(&inp) {
                if producer != i {
                    deps.insert(producer);
                }
            }
        }
        in_degree[i] = deps.len();
        for &dep in &deps {
            adj[dep].push(i);
        }
    }

    let mut queue: VecDeque<usize> = VecDeque::new();
    for i in 0..n {
        if in_degree[i] == 0 {
            queue.push_back(i);
        }
    }

    let mut order: Vec<usize> = Vec::with_capacity(n);
    while let Some(idx) = queue.pop_front() {
        order.push(idx);
        for &next in &adj[idx] {
            in_degree[next] -= 1;
            if in_degree[next] == 0 {
                queue.push_back(next);
            }
        }
    }

    // Nodes not reachable in topo order (cycles or disconnected) go at the end
    if order.len() < n {
        let in_order: HashSet<usize> = order.iter().cloned().collect();
        for i in 0..n {
            if !in_order.contains(&i) {
                order.push(i);
            }
        }
    }

    let mut indexed: Vec<(usize, Box<dyn crate::hwsim::graph::nodes::Node>)> =
        nodes.into_iter().enumerate().collect();
    indexed.sort_by_key(|(i, _)| order.iter().position(|&o| o == *i).unwrap_or(*i));
    indexed.into_iter().map(|(_, n)| n).collect()
}

/// Forward-propagate output stream shapes through a topologically-sorted graph.
///
/// IO source nodes (`AddressReader`, `AddressReaderRef`, `RandomAddressReader`,
/// `SelectGen`, `MetaDataGen`) seed the shape from their stored
/// `out_shape_tiled` / `tensor_shape_tiled`.  Compute nodes derive their
/// output shape from their inputs:
///
/// * **Accum** — removes the inner `rank` dimensions.
/// * **Flatten** — merges adjacent dimensions.
/// * **RepeatStatic** — prepends the repeat dimension.
/// * **ExpandRef / RepeatRef** — prepends a dimension.
/// * **All others** (Map, Broadcast, Bufferize, Promote, etc.) — pass the
///   first known input shape through.
pub fn propagate_out_shapes(nodes: &mut [Box<dyn crate::hwsim::graph::nodes::Node>]) {
    use crate::hwsim::graph::nodes;
    use std::collections::HashMap;

    let mut shapes: HashMap<ChannelID, Vec<SymTileDim>> = HashMap::new();

    for _pass in 0..20 {
        let mut changed = false;
        for node in nodes.iter_mut() {
            if node.get_meta().out_shape.is_some() {
                for o in node.get_outputs() {
                    if !shapes.contains_key(&o) {
                        shapes.insert(o, node.get_meta().out_shape.clone().unwrap());
                        changed = true;
                    }
                }
                continue;
            }

            let outputs = node.get_outputs();

            // --- IO sources: seed from stored fields ---
            let maybe_shape: Option<Vec<SymTileDim>> = if let Some(ar) = node.as_any().downcast_ref::<nodes::AddressReader>() {
                Some(ar.out_shape_tiled.clone())
            } else if let Some(ar) = node.as_any().downcast_ref::<nodes::AddressReaderRef>() {
                Some(ar.out_shape_tiled.clone())
            } else if let Some(rar) = node.as_any().downcast_ref::<nodes::RandomAddressReader>() {
                Some(rar.tensor_shape_tiled.clone())
            } else if let Some(sg) = node.as_any().downcast_ref::<nodes::SelectGen>() {
                sg.tensor_shape_tiled.clone()
            } else if let Some(md) = node.as_any().downcast_ref::<nodes::MetaDataGen>() {
                md.tensor_shape_tiled.clone()
            } else if let Some(aw) = node.as_any().downcast_ref::<nodes::AddressWriter>() {
                Some(aw.tensor_shape_tiled.clone())
            } else if let Some(aw) = node.as_any().downcast_ref::<nodes::RandomAddressWriter>() {
                Some(aw.tensor_shape_tiled.clone())
            }
            // --- Accum: remove inner `rank` dims ---
            else if let Some(acc) = node.as_any().downcast_ref::<nodes::Accum>() {
                let first_in = acc.inputs.first().and_then(|i| shapes.get(i));
                first_in.map(|s| {
                    let r = acc.rank;
                    if s.len() > r { s[..s.len() - r].to_vec() } else { vec![] }
                })
            }
            // --- Flatten: merge dimension at each rank ---
            else if let Some(fl) = node.as_any().downcast_ref::<nodes::Flatten>() {
                shapes.get(&fl.input).map(|s| {
                    let mut out = s.clone();
                    if fl.ranks.len() == 1 {
                        let r = fl.ranks[0];
                        if r > 0 && r < out.len() {
                            let merged = out[r - 1].clone() * out[r].clone();
                            out[r - 1] = merged;
                            out.remove(r);
                        }
                    }
                    out
                })
            }
            // --- RepeatStatic: prepend repeat dimension ---
            else if let Some(rs) = node.as_any().downcast_ref::<nodes::RepeatStatic>() {
                shapes.get(&rs.input).map(|s| {
                    let mut out = vec![SymTileDim::Static(rs.count)];
                    out.extend(s.iter().cloned());
                    out
                })
            }
            // --- ExpandRef / RepeatRef: prepend a dimension from the ref stream ---
            else if let Some(er) = node.as_any().downcast_ref::<nodes::ExpandRef>() {
                shapes.get(&er.input).cloned()
            }
            else if let Some(rr) = node.as_any().downcast_ref::<nodes::RepeatRef>() {
                shapes.get(&rr.input).cloned()
            }
            // --- Default: pass first known input shape through ---
            else {
                let inputs = node.get_inputs();
                inputs.iter().find_map(|i| shapes.get(i)).cloned()
            };

            if let Some(shape) = maybe_shape {
                node.get_meta_mut().out_shape = Some(shape.clone());
                for o in &outputs {
                    if !shapes.contains_key(o) {
                        shapes.insert(*o, shape.clone());
                        changed = true;
                    }
                }
            }
        }
        if !changed { break; }
    }
}

/// Load protobuf, parse to nodes, eliminate streamify, topological sort — **before** [`Downtiler::downtile`].
pub fn load_graph_before_downtile(file_name: &str) -> NodeVec {
    load_graph_before_downtile_with_options(file_name, GraphLoadOptions::default())
}

/// Like [`load_graph_before_downtile`], with optional proto-level rewriting before IR is built.
pub fn load_graph_before_downtile_with_options(
    file_name: &str,
    options: GraphLoadOptions,
) -> NodeVec {
    let mut program_graph = decode_program_graph(file_name);
    if !options.linear_load_shape_overrides.is_empty() {
        apply_linear_load_shape_overrides(&mut program_graph, &options.linear_load_shape_overrides)
            .unwrap_or_else(|e| panic!("linear_load_shape_overrides: {e}"));
    }
    let mut nodes = parse_to_nodes_graph(&program_graph);
    apply_address_reader_tensor_ragged_overrides(&mut nodes, &options.linear_load_shape_overrides);
    finish_pre_downtile_load(nodes)
}

/// Like [`load_graph_before_downtile`] but also returns a map from
/// protobuf operator `id` to its `group_id` (color / context label).
pub fn load_graph_before_downtile_with_groups(
    file_name: &str,
) -> (NodeVec, std::collections::HashMap<u32, u32>) {
    load_graph_before_downtile_with_groups_and_options(file_name, GraphLoadOptions::default())
}

/// Like [`load_graph_before_downtile_with_groups`], with optional proto-level rewriting before IR is built.
pub fn load_graph_before_downtile_with_groups_and_options(
    file_name: &str,
    options: GraphLoadOptions,
) -> (NodeVec, std::collections::HashMap<u32, u32>) {
    let mut program_graph = decode_program_graph(file_name);
    if !options.linear_load_shape_overrides.is_empty() {
        apply_linear_load_shape_overrides(&mut program_graph, &options.linear_load_shape_overrides)
            .unwrap_or_else(|e| panic!("linear_load_shape_overrides: {e}"));
    }

    let op_group: std::collections::HashMap<u32, u32> = program_graph
        .operators
        .iter()
        .map(|op| (op.id, op.group_id))
        .collect();

    let mut nodes = parse_to_nodes_graph_with_groups(&program_graph, &op_group);
    apply_address_reader_tensor_ragged_overrides(&mut nodes, &options.linear_load_shape_overrides);
    (finish_pre_downtile_load(nodes), op_group)
}

/// Load a protobuf file, parse it, downtile, and run cleanup passes
/// to produce a graph ready for packing.
pub fn prepare_graph_for_packing(file_name: &str) -> NodeVec {
    println!("Preparing graph for packing: {file_name}");

    let mut nodes = load_graph_before_downtile(file_name);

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

    if std::env::var("HWSIM_PREPACK_DF_SIM").as_deref() == Ok("1") {
        let reader_hex_base_dir =
            std::path::Path::new(file_name).parent().map(|p| p.to_path_buf());
        let cfg = crate::hwsim::passes::prepack_df_sim::PrepackDfSimConfig {
            reader_hex_base_dir,
            ..Default::default()
        };
        let mut pb = dam::simulation::ProgramBuilder::default();
        match crate::hwsim::passes::prepack_df_sim::attach_prepack_df_simulation(
            &mut pb,
            &nodes,
            cfg,
        ) {
            Ok(()) => {
                eprintln!(
                    "[hwsim] prepack DF sim: attached {} DAM contexts",
                    pb.num_children()
                );
                if std::env::var("HWSIM_PREPACK_DF_SIM_RUN").as_deref() == Ok("1") {
                    match crate::hwsim::passes::prepack_df_sim::run_prepack_df_simulation(pb) {
                        Ok(cycles) => eprintln!("[hwsim] prepack DF sim: elapsed cycles = {:?}", cycles),
                        Err(e) => eprintln!("[hwsim] prepack DF sim run failed: {:?}", e),
                    }
                }
            }
            Err(e) => eprintln!("[hwsim] prepack DF sim attach failed: {}", e),
        }
    }

    // Expand abstract SystolicArray nodes into n² MatmulT PE meshes for packing + BSV codegen.
    nodes = crate::hwsim::passes::expand_systolic_array::ExpandSystolicArrayPass::run(nodes);

    nodes
}

// ========================== Port-safe group splitting ================

/// Run the packing pass on a prepared graph.
/// Returns the (possibly modified) nodes and the packed groups.
pub fn run_packing(nodes: NodeVec) -> (NodeVec, PackedGroups) {
    use crate::hwsim::passes::packed_packing::{hardware_groups, pack_graph_with_best_templates};

    println!("Running pack_graph with fixed hardware groups...");
    pack_graph_with_best_templates(nodes, &hardware_groups())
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

/// Generate templates and emit Bluespec code from packed groups.
/// `placement` is optional — pass `None` to emit `tagged Invalid` for all groups.
pub fn run_bluespec_codegen(
    file_name: &str,
    hardware_tile_size: usize,
    nodes: &NodeVec,
    packed_groups: &PackedGroups,
    placement: Option<&std::collections::HashMap<usize, (usize, usize)>>,
) {
    run_bluespec_codegen_with_phases(file_name, hardware_tile_size, nodes, packed_groups, placement, None)
}

/// Like [`run_bluespec_codegen`], but also threads through a derived
/// context -> phase-index mapping (`phase_of_context`) so generated
/// `order_index` fields rank configs sharing a tile by actual phase
/// execution order, not just raw context number ascending. Pass `None` for
/// single-phase / non-phased callers (matches `run_bluespec_codegen`'s
/// existing behavior exactly).
fn run_bluespec_codegen_with_phases(
    file_name: &str,
    hardware_tile_size: usize,
    nodes: &NodeVec,
    packed_groups: &PackedGroups,
    placement: Option<&std::collections::HashMap<usize, (usize, usize)>>,
    phase_of_context: Option<&std::collections::HashMap<usize, usize>>,
) {
    use crate::hwsim::passes::packed_codegen::ConvertPackedToDynamicBluespecPass;

    let empty = std::collections::HashMap::new();
    let placement = placement.unwrap_or(&empty);

    // Templates (Reconfigurable_*.bsv) are hand-maintained; only PackedConfigs.bsv
    // is generated here.
    let mut packed_pass = ConvertPackedToDynamicBluespecPass::new(
        hardware_tile_size,
        file_name.replace(".pb", "").to_string() + "/",
    );
    packed_pass.convert_to_bluespec_with_phases(nodes, packed_groups, placement, phase_of_context);
}