use std::println;

use crate::compiler::graph::nodes::{
    Accum, AccumRetile, AccumRetileAxis, AddressReader, AddressReaderRef, AddressWriter, Broadcast, Bufferize, CacheReadAddrGen, CacheWriteAddrGen, EagerMerge, ExpandRef, FilterLastTile, FlatmapCounter, Flatten, Map, Partition, Promote, PromoteOuter, RandomAddressWriter, Reassemble, RepeatRef, RepeatStatic, Reshape, RetileStreamify, SelectGen, StepDeparallelize, Streamify, Counter2D, Counter};
use crate::proto_driver::proto_headers::step_perf_ir_proto::{
    self as step_perf_ir_proto, data_type::Type, DimShape, ProgramGraph,
};

use crate::compiler::graph::function::{BaseOp, TypelessFunction, Value, ValueType};
use crate::compiler::graph::tile::{to_symbolic, SymTileDim};
use crate::compiler::scalar::Scalar;

use crate::compiler::passes::{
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
                    let mut promoted = match reshape.tile_size.clone() {
                        Some(tile_size) => Box::new(Promote::new_with_tile_size(
                            reshape.input,
                            reshape.output,
                            reshape.split_dims[0],
                            tile_size,
                        )) as Box<dyn crate::compiler::graph::nodes::Node>,
                        None => Box::new(Promote::new(
                            reshape.input,
                            reshape.output,
                            reshape.split_dims[0],
                        )),
                    };
                    *promoted.get_meta_mut() = reshape.meta.clone();
                    return promoted;
                }
            }
            node
        })
        .collect()
}

fn finish_pre_downtile_load(mut nodes: NodeVec) -> NodeVec {
    nodes = rewrite_reshape_chunk1_to_promote(nodes);
    nodes = crate::compiler::passes::eliminate_streamify::EliminateStreamify::run(nodes);
    // After Streamify is folded out of the token loop, each Bufferize's
    // `token_requests` edges are produced directly by Repeat\* nodes (for
    // user-authored Bufferize→Repeat chains). Mark those Bufferizes so the
    // runtime drain path promotes `t_st` alongside `st` on the dealloc'ing
    // last tile of each replay. The downtiler's per-lane scatter buffers
    // are inserted later and leave the flag at its default `false`, so
    // their physical-only replay semantics are unchanged.
    nodes = crate::compiler::passes::annotate_buffer_token_promotion::AnnotateBufferTokenPromotion::run(nodes);
    let mut nodes = topological_sort_nodes(nodes);
    propagate_out_shapes(&mut nodes);
    nodes
}

/// A graph of hardware simulation nodes.
pub type NodeVec = Vec<Box<dyn crate::compiler::graph::nodes::Node>>;

/// Packing result: each group is (name, node indices, node types).
pub type PackedGroups = Vec<(String, Vec<usize>, Vec<crate::compiler::passes::nodetype::NodeType>)>;

pub fn parse_to_nodes_graph(
    program_graph: &ProgramGraph,
) -> Vec<Box<dyn crate::compiler::graph::nodes::Node>> {
    parse_to_nodes_graph_inner(program_graph, None)
}

#[cfg(test)]
mod chiplet_metadata_tests {
    use super::*;
    use crate::compiler::graph::nodes::ChipletPlacement;
    use crate::compiler::passes::downtiler::Downtiler;
    use crate::compiler::passes::expand_systolic_array::ExpandSystolicArrayPass;

    #[test]
    fn chiplet_ownership_retile_accum_axes_reach_common_metadata_stamping() {
        use step_perf_ir_proto::{operation::OpType, accum_func::AccumFn};
        for (func, axis) in [
            (AccumFn::RetileRow(step_perf_ir_proto::RetileRow {}), AccumRetileAxis::Row),
            (AccumFn::RetileCol(step_perf_ir_proto::RetileCol {}), AccumRetileAxis::Col),
        ] {
            let mut graph = decode_program_graph("examples/attention_layernorm.pb");
            let op = graph.operators.iter_mut().find(|op| matches!(op.op_type, Some(OpType::Accum(_)))).expect("fixture Accum");
            if let Some(OpType::Accum(accum)) = &mut op.op_type {
                accum.func = Some(step_perf_ir_proto::AccumFunc { accum_fn: Some(func) });
            }
            op.chiplet_placement = Some(step_perf_ir_proto::ChipletPlacement { domain: 7, shard: 2, grid_rows: 2, grid_cols: 2 });
            op.parallel_factor = 3;
            let groups = [(op.id, 23)].into_iter().collect();
            let nodes = parse_to_nodes_graph_with_groups(&graph, &groups);
            let accum = nodes.iter().find_map(|n| n.as_any().downcast_ref::<AccumRetile>()).expect("retile descendant");
            assert_eq!(accum.axis, axis);
            let owner = accum.meta.chiplet_placement.unwrap();
            assert_eq!((owner.grid_rows, owner.grid_cols), (2, 2));
            assert_eq!(accum.meta.chiplet_placement, Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 }));
            assert_eq!(accum.meta.context, Some(23));
            assert_eq!(accum.meta.parallel_factor, 3);
        }
    }

    #[test]
    fn chiplet_ownership_survives_parser_clone_downtile_and_systolic_expansion() {
        let mut graph = decode_program_graph("examples/attention_layernorm.pb");
        let old_nodes = parse_to_nodes_graph(&graph);
        assert!(!old_nodes.is_empty());
        assert!(old_nodes.iter().all(|n| n.get_meta().chiplet_placement.is_none()));
        for op in &mut graph.operators {
            op.chiplet_placement = Some(step_perf_ir_proto::ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        }
        let groups = graph.operators.iter().map(|op| (op.id, 23)).collect();
        let nodes = parse_to_nodes_graph_with_groups(&graph, &groups);
        assert!(nodes.len() > graph.operators.len(), "fixture exercises parser expansion");
        let check = |nodes: &[Box<dyn crate::compiler::graph::nodes::Node>]| {
            assert!(!nodes.is_empty());
            for node in nodes {
                assert_eq!(node.get_meta().chiplet_placement, Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 }));
                assert_eq!(node.get_meta().context, Some(23));
                assert_eq!(node.clone_box().get_meta().chiplet_placement, Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 }));
            }
        };
        check(&nodes);
        let nodes = finish_pre_downtile_load(nodes);
        check(&nodes);
        let nodes = Downtiler::downtile_uniform(nodes, 16, 2);
        check(&nodes);
        check(&ExpandSystolicArrayPass::run(nodes));
    }

    #[test]
    fn chiplet_ownership_survives_silu_and_exp_helpers() {
        use crate::compiler::graph::{nodes::{Map, Node}, function::{BaseOp, Operation, TypelessFunction, ValueType}};
        let mut node = Map::new(vec![ChannelID::new()], ChannelID::new(), TypelessFunction {
            operations: vec![(Operation::Silu(BaseOp::Variable(0, ValueType::Float)), vec![0])],
            n_inputs: 1, n_outputs: 1,
        });
        node.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        let nodes = SiluToExpPass::run(vec![Box::new(node) as Box<dyn Node>]);
        assert!(nodes.len() > 1);
        for n in &nodes { assert_eq!(n.get_meta().chiplet_placement, Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 })); }
        let nodes = ExpToTaylorPass::run(nodes);
        for n in nodes { assert_eq!(n.get_meta().chiplet_placement, Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 })); }
    }

    #[test]
    fn chiplet_ownership_rescale_helper_belongs_to_its_emitter() {
        use crate::compiler::graph::nodes::{Node, ParallelismRescale};
        let channel = ChannelID::new();
        let mut producer = RepeatStatic::new(ChannelID::new(), 2, channel);
        producer.meta.parallel_factor = 2;
        producer.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        let mut consumer = RepeatStatic::new(channel, 2, ChannelID::new());
        consumer.meta.chiplet_placement = Some(ChipletPlacement { domain: 8, shard: 3, grid_rows: 0, grid_cols: 0 });
        let nodes = crate::compiler::passes::parallelism_adapters::insert_parallelism_rescale_nodes(
            vec![Box::new(producer) as Box<dyn Node>, Box::new(consumer)]);
        assert_eq!(nodes.len(), 3);
        let adapter = nodes.iter().find(|n| n.as_any().is::<ParallelismRescale>()).unwrap();
        assert_eq!(adapter.get_meta().chiplet_placement, Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 }));
    }

    #[test]
    fn chiplet_ownership_survives_reshape_and_flatmap_rewrites() {
        use crate::compiler::graph::nodes::{Node, FlatMap};
        let owner = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        let mut reshape = Reshape::new(ChannelID::new(), ChannelID::new(), None, vec![1], vec![1], None);
        reshape.meta.chiplet_placement = owner;
        let nodes = rewrite_reshape_chunk1_to_promote(vec![Box::new(reshape)]);
        assert!(nodes[0].as_any().is::<Promote>());
        assert_eq!(nodes[0].get_meta().chiplet_placement, owner);
        let mut flatmap = FlatMap::new_no_send(ChannelID::new(), ChannelID::new(), 1);
        flatmap.meta.chiplet_placement = owner;
        let nodes = crate::compiler::passes::rewrite_flatmap::RewriteFlatmap::run(vec![Box::new(flatmap) as Box<dyn Node>]);
        assert_eq!(nodes[0].get_meta().chiplet_placement, owner);
    }

    #[test]
    fn chiplet_ownership_append_fusion_preserves_and_declines_conflicts() {
        use crate::compiler::graph::{nodes::Node, function::{Operation, ValueType}};
        let owner = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        for conflict in [false, true] {
            let mid = ChannelID::new();
            let var = |i| BaseOp::Variable(i, ValueType::Float);
            let mut offset = Map::new(vec![ChannelID::new(), ChannelID::new()], mid, TypelessFunction {
                operations: vec![(Operation::SetOffset(var(0), var(1)), vec![0])], n_inputs: 2, n_outputs: 1,
            });
            offset.meta.chiplet_placement = owner;
            let mut append = Map::new(vec![mid, ChannelID::new()], ChannelID::new(), TypelessFunction {
                operations: vec![(Operation::RowWiseAppend(var(0), var(1)), vec![0])], n_inputs: 2, n_outputs: 1,
            });
            if conflict { append.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard: 3, grid_rows: 0, grid_cols: 0 }); }
            let nodes = crate::compiler::passes::binarymap_to_append::BinaryMapToAppendPass::run(vec![Box::new(offset) as Box<dyn Node>, Box::new(append)]);
            assert_eq!(nodes.len(), if conflict { 2 } else { 1 });
            assert_eq!(nodes[0].get_meta().chiplet_placement, owner);
        }
    }

    #[test]
    fn chiplet_ownership_survives_concat_movement_and_hypernode_wrapper() {
        use crate::compiler::graph::nodes::{Node, Concatenate, Hypernode, next_id};
        let owner = Some(ChipletPlacement { domain: 7, shard: 2, grid_rows: 0, grid_cols: 0 });
        let token = ChannelID::new();
        let mut concat = Concatenate::new(vec![ChannelID::new(), ChannelID::new()], token, 1);
        concat.meta.chiplet_placement = owner;
        let mut buffer = Bufferize::new_inlined_streamify(vec![ChannelID::new()], vec![ChannelID::new()],
            vec![token], vec![ChannelID::new()], 1, vec![], false, None, next_id());
        buffer.meta.chiplet_placement = owner;
        let nodes = crate::compiler::passes::push_concat::PushConcat::run(vec![Box::new(concat) as Box<dyn Node>, Box::new(buffer)]);
        assert_eq!(nodes.len(), 2);
        for n in &nodes { assert_eq!(n.get_meta().chiplet_placement, owner); }
        let hypernode = Hypernode::new(nodes);
        assert_eq!(hypernode.get_meta().chiplet_placement, owner);
    }

    #[test]
    #[should_panic(expected = "incompatible chiplet ownership")]
    fn chiplet_ownership_rejects_conflicting_hypernode_wrapper() {
        use crate::compiler::graph::nodes::{Node, Hypernode};
        let nodes = [2, 3].into_iter().map(|shard| {
            let mut n = RepeatStatic::new(ChannelID::new(), 2, ChannelID::new());
            n.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard, grid_rows: 0, grid_cols: 0 });
            Box::new(n) as Box<dyn Node>
        }).collect();
        Hypernode::new(nodes);
    }

    #[test]
    #[should_panic(expected = "EliminateStreamify: incompatible chiplet ownership")]
    fn chiplet_ownership_rejects_conflicting_buffer_streamify_fusion() {
        let mut graph = decode_program_graph("examples/attention_layernorm.pb");
        for op in &mut graph.operators {
            let shard = if matches!(op.op_type, Some(step_perf_ir_proto::operation::OpType::Streamify(_))) { 3 } else { 2 };
            op.chiplet_placement = Some(step_perf_ir_proto::ChipletPlacement { domain: 7, shard, grid_rows: 0, grid_cols: 0 });
        }
        finish_pre_downtile_load(parse_to_nodes_graph(&graph));
    }
}

pub fn parse_to_nodes_graph_with_groups(
    program_graph: &ProgramGraph,
    op_groups: &std::collections::HashMap<u32, u32>,
) -> Vec<Box<dyn crate::compiler::graph::nodes::Node>> {
    parse_to_nodes_graph_inner(program_graph, Some(op_groups))
}

/// GH#3 [T5]: does any operator read `scan_id`'s INDEX tap (stream_idx 2)?
///
/// Gates channel CREATION, which matters more than it looks. Creating the
/// channel and pruning it afterwards still burns a `ChannelID` on every Scan,
/// and IDs are a global counter -- so every subsequent channel shifts, which
/// reorders packing and placement for the WHOLE graph. On this fabric that is
/// not cosmetic: docs/flashdecode/BASELINE_STATS.md 8 records placement alone flipping a config
/// between deadlock and completion. Gating here keeps a mask-off build
/// byte-identical to one without this feature at all.
///
/// Mirrors `scan_prior_is_consumed` in step-perf's proto_driver, including the
/// Debug-string matching, so the two stay recognisably the same check.
fn scan_index_is_consumed(program_graph: &ProgramGraph, scan_id: u32) -> bool {
    program_graph.operators.iter().any(|o| {
        let t = format!("{:?}", o);
        [
            format!("input_id: {}, stream_idx: Some(2)", scan_id),
            format!("input_id1: {}, stream_idx1: Some(2)", scan_id),
            format!("input_id2: Some({}), stream_idx2: Some(2)", scan_id),
        ]
        .iter()
        .any(|pat| t.contains(pat.as_str()))
    })
}

fn parse_to_nodes_graph_inner(
    program_graph: &ProgramGraph,
    op_groups: Option<&std::collections::HashMap<u32, u32>>,
) -> Vec<Box<dyn crate::compiler::graph::nodes::Node>> {
    let mut nodes: Vec<Box<dyn crate::compiler::graph::nodes::Node>> = Vec::new();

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
                crate::compiler::graph::channel_provenance::record(cid, $id, $idx);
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
                crate::compiler::graph::channel_provenance::record(cid, $id, $idx);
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
                    Some(OpType::Counter2d(c))        => { if let Some(i) = c.input_id { candidates.push(i) } }
                    Some(OpType::Counter(c))          => { if let Some(i) = c.input_id { candidates.push(i) } }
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
                    (Type::MultiHot(_), Type::U64(_)) if matches!(unary.func.as_ref().and_then(|f| f.elem_elem_fn.as_ref()), Some(step_perf_ir_proto::elemto_elem_func::ElemElemFn::MultihotToU64(_)) | Some(step_perf_ir_proto::elemto_elem_func::ElemElemFn::SelectToScalar(_))) => {
                        TypelessFunction { operations: vec![(crate::compiler::graph::function::Operation::MultihotToU64(BaseOp::Variable(0, ValueType::UInt)), vec![0])], n_inputs: 1, n_outputs: 1 }
                    }
                    (Type::U64(_), Type::MultiHot(m)) if matches!(unary.func.as_ref().and_then(|f| f.elem_elem_fn.as_ref()), Some(step_perf_ir_proto::elemto_elem_func::ElemElemFn::U64ToMultihot(_))) => {
                        assert!((1..=128).contains(&m.width), "Routing mask width must be 1..=128");
                        TypelessFunction { operations: vec![(crate::compiler::graph::function::Operation::U64ToMultihot(BaseOp::Variable(0, ValueType::UInt)), vec![0])], n_inputs: 1, n_outputs: 1 }
                    }
                    (Type::F32(_), Type::MultiHot(mask)) => {
                        let Some(step_perf_ir_proto::elemto_elem_func::ElemElemFn::TopkMultihot(topk)) =
                            unary.func.as_ref().and_then(|f| f.elem_elem_fn.as_ref()) else {
                                panic!("Unsupported F32-to-MultiHot unary operation");
                            };
                        let shape = to_symbolic(&unary.dtype_a);
                        let [SymTileDim::Static(rows), SymTileDim::Static(cols)] = shape else {
                            panic!("TopKMultihot hardware lowering requires a static 1xN input tile");
                        };
                        assert!(rows==1 || ((1..=16).contains(&rows) && cols==16), "TopK requires 1xN or dense Rx16");
                        let columns=rows*cols;
                        let width = if topk.width == 0 { columns } else { topk.width as usize };
                        assert!((1..=256).contains(&columns) && width > 0 && width <= columns
                            && topk.k as usize <= width && mask.width as usize == width,
                            "TopKMultihot requires k <= width <= N <= 256 and a matching multihot width");
                        TypelessFunction {
                            operations: vec![(crate::compiler::graph::function::Operation::TopKMultihot {
                                k: topk.k as usize, width, columns, lanes: 0, mock_file: topk.mock_file.map(|id| { assert!(id < 512, "TopK mock file ID must be < 512"); id as usize }),
                            }, vec![0])], n_inputs: 1, n_outputs: 1,
                        }
                    }
                    (Type::F32(_), Type::F32(_)) => {
                        let func_typed =
                            match unary.func.as_ref().unwrap().elem_elem_fn.as_ref().unwrap() {
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::Silu(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::compiler::graph::function::Operation::Silu(
                                                BaseOp::Variable(0, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::Softplus(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::compiler::graph::function::Operation::Softplus(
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
                                            crate::compiler::graph::function::Operation::Exp(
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
                                            crate::compiler::graph::function::Operation::RowWiseSum(
                                                BaseOp::Variable(0, ValueType::Float),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::RowWiseMax(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::compiler::graph::function::Operation::RowWiseMax(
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
                                            crate::compiler::graph::function::Operation::Mul(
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
                                            crate::compiler::graph::function::Operation::Rsqrt(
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
                                            crate::compiler::graph::function::Operation::Pow(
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
                                            crate::compiler::graph::function::Operation::Add(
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
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::ToConstInt(value)
                                    if to_symbolic(&unary.dtype_a) == [SymTileDim::Static(1), SymTileDim::Static(1)]
                                    && to_symbolic(&unary.dtype_b) == [SymTileDim::Static(1), SymTileDim::Static(1)] => {
                                    assert!(value.constant >= 0, "ToConstInt routing constant must be nonnegative");
                                    TypelessFunction {
                                        operations: vec![(crate::compiler::graph::function::Operation::ToConstInt(BaseOp::Constant(Value::UInt(value.constant as u32))), vec![0])],
                                        n_inputs: 1, n_outputs: 1,
                                    }
                                }

                                // Integer add-constant. `map_fn` emits the integer
                                // `constant` field when the Python literal is an
                                // `int` and `constant_float` when it is a float,
                                // so this reads `constant` like its MulConstant
                                // and SubConstant siblings. Callers on this path
                                // must pass `int`s -- and non-negative ones: this
                                // is unsigned, so a negative constant wraps
                                // rather than subtracting. Use SubConstant for
                                // that.
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::AddConstant(
                                    add_constant,
                                ) => TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Add(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Constant(Value::UInt(
                                                add_constant.constant.unwrap() as u32,
                                            )),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 1,
                                    n_outputs: 1,
                                },
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::MulConstant(
                                    mul_constant,
                                ) => TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Mul(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Constant(Value::UInt(
                                                mul_constant.constant.unwrap() as u32,
                                            )),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 1,
                                    n_outputs: 1,
                                },
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::SubConstant(
                                    sub_constant,
                                ) => TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Sub(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Constant(Value::UInt(
                                                sub_constant.constant.unwrap() as u32,
                                            )),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 1,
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
                                            crate::compiler::graph::function::Operation::MaskRow(
                                                BaseOp::Variable(0, ValueType::UInt),
                                            ),
                                            vec![0],
                                        )],
                                        n_inputs: 1,
                                        n_outputs: 1,
                                    }
                                }
                                // Column-oriented sibling: a valid-column count
                                // in, a [1, cols] mask tile out. Same (U64 ->
                                // F32) shape as MaskRow -- an integer count on
                                // the metadata side, a mask tile on the data
                                // side -- so it belongs in this arm.
                                //
                                // Reuses `Operation::MaskRow` deliberately.
                                // Downstream, `MASK_ROW_BF16` has no fabric
                                // opcode and falls back to `AddBf16`
                                // (fabric_builder.rs:127), so the emitted
                                // *values* are wrong either way. That is fine
                                // here and everywhere else: `mkALU` is a stub
                                // (MUL_BF16 adds), so no Bluesim value is real.
                                // What has to be right is the node -- that it
                                // exists, with correct dataflow, latency and
                                // stop-token behaviour -- and that is identical
                                // between the two orientations.
                                step_perf_ir_proto::elemto_elem_func::ElemElemFn::MaskCol(_) => {
                                    TypelessFunction {
                                        operations: vec![(
                                            crate::compiler::graph::function::Operation::MaskRow(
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
                                            crate::compiler::graph::function::Operation::MatmulT(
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
                                            crate::compiler::graph::function::Operation::Matmul(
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
                                        crate::compiler::graph::function::Operation::Mul(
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
                                        crate::compiler::graph::function::Operation::Add(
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
                                        crate::compiler::graph::function::Operation::Div(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Sub(_sub) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Sub(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::Float),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Max(_max) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Max(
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
                                            crate::compiler::graph::function::Operation::MatmulT(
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
                                        crate::compiler::graph::function::Operation::RowWiseAppend(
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
                                        crate::compiler::graph::function::Operation::ColWiseAppend(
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
                                        crate::compiler::graph::function::Operation::SetOffset(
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
                            // A float data tile compared against an integer limit: the
                            // ragged-padding mask (GH #3) is a column ramp
                            // `Leq` a per-tile valid-column count, and the ramp
                            // lives on the data path while the count comes from
                            // metadata. Operand 0 is Float and operand 1 UInt,
                            // which is exactly what distinguishes this from the
                            // all-UInt arm below.
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Leq(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Leq(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Mul(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Mul(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Sub(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Sub(
                                            BaseOp::Variable(0, ValueType::Float),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::SetOffset(_) => {
                                println!("[BinaryMap] SetOffset (F32, U64) -> F32 - applies offset to F32 tensor using U64 offset");
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::SetOffset(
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
                            // Integer multiply. `ValueType::UInt` matches the
                            // `MulConstant` arm on the U64 unary path, so this
                            // adds no new fabric capability -- it just lets both
                            // operands be streams. Needed to select between two
                            // limits without a select operator: `a*p + b*(1-p)`
                            // for a 0/1 predicate `p` (GH #3's padding mask).
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Mul(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Mul(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            // Integer subtract, same `ValueType::UInt` shape as
                            // the Mul above. CALLER BEWARE: this is unsigned,
                            // so `a - b` with b > a wraps. Every use on the
                            // padding-mask path is ordered so the result cannot
                            // go negative.
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Sub(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Sub(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            // Same op as the (U64, U64, MultiHot) arm below, for
                            // when step_tl types the 0/1 result as a `Tile` (so
                            // it can feed arithmetic) rather than as a control
                            // value. `map_fn.Leq.apply` takes its dtype from
                            // operand 1, so an index-vs-index compare lands here.
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Leq(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Leq(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Add(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Add(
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
                                // Dedicated node (see compiler::graph::nodes::CacheWriteAddrGen)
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
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::Leq(_) => {
                                // The mask primitive (GH #3): 1.0 where the
                                // predicate holds, else 0.0. Operands are index
                                // streams (raw integers, as Counter/Counter2D
                                // emit), so UInt like IsEqual rather than Float.
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::Leq(
                                            BaseOp::Variable(0, ValueType::UInt),
                                            BaseOp::Variable(1, ValueType::UInt),
                                        ),
                                        vec![0],
                                    )],
                                    n_inputs: 2,
                                    n_outputs: 1,
                                }
                            }
                            step_perf_ir_proto::elemto_elem_func::ElemElemFn::IsEqual(_) => {
                                TypelessFunction {
                                    operations: vec![(
                                        crate::compiler::graph::function::Operation::IsEqual(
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

                let mut map_node = Map::new_with_tile_size(
                    vec![input_1, input_2],
                    output,
                    func,
                    to_symbolic(&binary.dtype_out),
                );
                // An explicit frontend choice of which input's stop tokens
                // drive the output. `resolve_binarymap_st_provenance` leaves
                // Maps with `st_from_input` already set alone, so this wins
                // over the heuristic pass (the flash-decoding merge epilogue
                // needs it: its zips mix TakeLast-derived finals with
                // Accum-then-Repeat globals, which the heuristic can't
                // disambiguate).
                if let Some(idx) = binary.st_from_input {
                    map_node.st_from_input = Some(idx as usize);
                }
                nodes.push(Box::new(map_node))
            }
            Some(step_perf_ir_proto::operation::OpType::Counter(ctr)) => {
                // 1D index source. Unlike Counter2D this needs no new BSV:
                // codegen already lowers nodes::Counter to Tag_Counter.
                let trigger = ctr
                    .input_id
                    .map(|id| get_or_create_input!(id, ctr.stream_idx.unwrap_or(0)));
                let output = get_or_create_output!(operation.id, 0);
                nodes.push(Box::new(Counter::new_with_tile_size(
                    trigger,
                    output,
                    ctr.max as usize,
                    to_symbolic(&ctr.dtype),
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::Counter2d(c2d)) => {
                // Two outputs, ordered [row, col] -- the ports are not
                // interchangeable, so stream_idx 0 = row and 1 = col is part of
                // the contract (matches Counter2D::get_outputs).
                let trigger = c2d
                    .input_id
                    .map(|id| get_or_create_input!(id, c2d.stream_idx.unwrap_or(0)));
                let row_output = get_or_create_output!(operation.id, 0);
                let col_output = get_or_create_output!(operation.id, 1);
                nodes.push(Box::new(Counter2D::new_with_tile_size(
                    trigger,
                    row_output,
                    col_output,
                    c2d.rows as usize,
                    c2d.cols as usize,
                    to_symbolic(&c2d.dtype),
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
                let pad_channel = rs_pad.have_pad_stream
                    .then(|| get_or_create_output!(operation.id, 1));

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
                            step_perf_ir_proto::init_func::InitFn::Constant(c) => {
                                reshape_node.elem = Some(Scalar::FP32(c.value));
                            },
                        }
                    }
                }

                // println!("Build a ReshapePadStream variant of Reshape");

                // Create a Reshape node
                nodes.push(Box::new(reshape_node))
            }
            Some(step_perf_ir_proto::operation::OpType::Accum(accum)) => 'accum: {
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
                        break 'accum;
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
                        break 'accum;
                    }
                    _ => {}
                }

                // Create an Accum node
                let func = match accum.func.as_ref().unwrap().accum_fn.as_ref().unwrap() {
                    step_perf_ir_proto::accum_func::AccumFn::Add(_add) => TypelessFunction {
                        operations: vec![(
                            crate::compiler::graph::function::Operation::Add(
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
                                    crate::compiler::graph::function::Operation::MatmulT(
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
                            crate::compiler::graph::function::Operation::Mul(
                                BaseOp::Variable(0, ValueType::Float),
                                BaseOp::Variable(1, ValueType::Float),
                            ),
                            vec![0],
                        )],
                        n_inputs: 2,
                        n_outputs: 1,
                    },
                    // Rowwise-max reduction (e.g. online-softmax's `m_ij = rowmax(S_ij)`).
                    // `Operation::Max` already exists and is already wired through BinaryMap's
                    // own opcode table/BSV codegen (`opcode_tok` below, `MAX_FP32`) -- this is
                    // the first caller that reaches it via `Accum`'s reduction path specifically.
                    step_perf_ir_proto::accum_func::AccumFn::Max(_max) => TypelessFunction {
                        operations: vec![(
                            crate::compiler::graph::function::Operation::Max(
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
                                crate::compiler::graph::function::Operation::SignalReqAllRead(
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
                    Scalar::FP32(match accum.init_func.as_ref().and_then(|f| f.init_fn.as_ref()) {
                        Some(step_perf_ir_proto::init_func::InitFn::Constant(c)) => c.value,
                        Some(step_perf_ir_proto::init_func::InitFn::DynEmpty(_)) =>
                            panic!("Dynamic accumulator initialization is not supported"),
                        _ => 0.0,
                    }),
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
                let mut buf_node = Bufferize::new_with_tile_size(
                    input_channel,
                    output_channel,
                    bufferize.rank as usize,
                    to_symbolic(&bufferize.dtype),
                );
                // Explicit frontend choice; see `Bufferize.passthrough` in
                // ops.proto for why a reconvergent fast path needs the
                // no-token-round-trip mode.
                buf_node.passthrough = bufferize.passthrough.unwrap_or(false);
                eprintln!("[pt-parse] Bufferize op {} passthrough={:?} -> node {}",
                    operation.id, bufferize.passthrough, buf_node.passthrough);
                nodes.push(Box::new(buf_node))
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


                // Match the native LinearOffChipLoad token contract: stop levels
                // come from out_shape_tiled, not the frontend's leading shape
                // metadata. Inventing an invocation axis here adds a stop level
                // to constants that reconstructed streams do not have.
                let ts_tiled = load.tensor_shape_tiled.clone();
                let os_tiled = load.out_shape_tiled.clone();
                let stride_tiled = load.stride.clone();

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
                    stride_tiled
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
                // Control/timing lowering: one fixed-shape block per index.
                // Address values are honored by functional STeP; this legacy
                // hardware path is pulse-driven and does not validate addresses.
                let shape_tiled: Vec<SymTileDim> = vec![SymTileDim::Static(0)];
                let mut reader = AddressReaderRef::new_with_tile_size(
                    input_channel,
                    output_channel,
                    operation.id as usize,
                    [SymTileDim::Static(random_load.tile_row as usize),
                     SymTileDim::Static(random_load.tile_col as usize)],
                    random_load.transposed,
                    shape_tiled.clone(), shape_tiled.clone(), shape_tiled,
                    0, dtype,
                );
                reader.bsv_random_base_byte = Some(u64::from(random_load.base_addr_byte));
                nodes.push(Box::new(reader));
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
                                        crate::compiler::graph::function::Operation::MatmulT(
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
                                        crate::compiler::graph::function::Operation::Matmul(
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
                                        crate::compiler::graph::function::Operation::Add(
                                            crate::compiler::graph::function::BaseOp::Variable(
                                                0,
                                                crate::compiler::graph::function::ValueType::Float,
                                            ),
                                            crate::compiler::graph::function::BaseOp::Variable(
                                                1,
                                                crate::compiler::graph::function::ValueType::Float,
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
                                        crate::compiler::graph::function::Operation::MatmulT(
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
                                        crate::compiler::graph::function::Operation::Add(
                                            crate::compiler::graph::function::BaseOp::Variable(
                                                0,
                                                crate::compiler::graph::function::ValueType::Float,
                                            ),
                                            crate::compiler::graph::function::BaseOp::Variable(
                                                1,
                                                crate::compiler::graph::function::ValueType::Float,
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
            Some(step_perf_ir_proto::operation::OpType::Shuffle(sh)) => {
                let input = get_or_create_input!(sh.input_id, sh.input_stream_idx.unwrap_or(0));
                let index = get_or_create_input!(sh.index_id, sh.index_stream_idx.unwrap_or(0));
                let output = get_or_create_output!(operation.id, 0);
                let index_output = get_or_create_output!(operation.id, 1);
                let width = match sh.index_dtype.as_ref().and_then(|d| d.r#type.as_ref()) {
                    Some(step_perf_ir_proto::data_type::Type::MultiHot(m)) => m.width as usize,
                    _ => panic!("Shuffle index dtype must be MultiHot"),
                };
                nodes.push(Box::new(crate::compiler::graph::nodes::Shuffle::new(input, index, output, index_output, sh.rank as usize, width, to_symbolic(&sh.input_dtype))));
            }
            Some(step_perf_ir_proto::operation::OpType::Topk(topk)) => {
                if topk.rank != 0 {
                    panic!(
                        "TopK with rank={} (> 0) is not yet supported by hardware lowering; only rank=0 (single-tile) is supported",
                        topk.rank
                    );
                }
                let input = get_or_create_input!(topk.input_id, topk.stream_idx.unwrap_or(0));
                let output = get_or_create_output!(operation.id, 0);
                let shape = to_symbolic(&topk.input_dtype);
                let [SymTileDim::Static(rows), SymTileDim::Static(cols)] = shape else {
                    panic!("TopK(rank=0) hardware lowering requires a static 1xN or dense Rx16 input tile");
                };
                assert!(
                    rows == 1 || ((1..=16).contains(&rows) && cols == 16),
                    "TopK(rank=0) requires 1xN or dense Rx16 input tile"
                );
                let columns = rows * cols;
                let width = if topk.width == 0 { columns } else { topk.width as usize };
                let k = topk.k as usize;
                assert!(
                    (1..=256).contains(&columns) && width > 0 && width <= columns && k > 0 && k <= width,
                    "TopK(rank=0) requires 1 <= k <= width <= N <= 256"
                );
                let scalar_tile = [SymTileDim::Static(1), SymTileDim::Static(1)];
                let mask_ch = ChannelID::new();
                let promoted_ch = ChannelID::new();
                let sh_data_ch = ChannelID::new();
                let sh_idx_ch = ChannelID::new();
                let unused_data_ch = ChannelID::new();
                let onehot_ch = ChannelID::new();

                let topk_fn = TypelessFunction {
                    operations: vec![(
                        crate::compiler::graph::function::Operation::TopKMultihot {
                            k,
                            width,
                            columns,
                            lanes: 0,
                            mock_file: topk.mock_file.map(|id| {
                                assert!(id < 512, "TopK mock file ID must be < 512");
                                id as usize
                            }),
                        },
                        vec![0],
                    )],
                    n_inputs: 1,
                    n_outputs: 1,
                };
                nodes.push(Box::new(Map::new_with_tile_size(
                    vec![input],
                    mask_ch,
                    topk_fn,
                    scalar_tile.clone(),
                )));
                nodes.push(Box::new(Promote::new_with_tile_size(
                    mask_ch,
                    promoted_ch,
                    0,
                    scalar_tile.clone(),
                )));
                nodes.push(Box::new(Broadcast::new_with_tile_size(
                    promoted_ch,
                    vec![sh_data_ch, sh_idx_ch],
                    scalar_tile.clone(),
                )));
                nodes.push(Box::new(crate::compiler::graph::nodes::Shuffle::new(
                    sh_data_ch,
                    sh_idx_ch,
                    unused_data_ch,
                    onehot_ch,
                    1,
                    width,
                    scalar_tile.clone(),
                )));
                nodes.push(Box::new(crate::compiler::graph::nodes::Printer::new_with_tile_size(
                    unused_data_ch,
                    scalar_tile.clone(),
                )));
                let to_u64_fn = TypelessFunction {
                    operations: vec![(
                        crate::compiler::graph::function::Operation::MultihotToU64(
                            BaseOp::Variable(0, ValueType::UInt),
                        ),
                        vec![0],
                    )],
                    n_inputs: 1,
                    n_outputs: 1,
                };
                nodes.push(Box::new(Map::new_with_tile_size(
                    vec![onehot_ch],
                    output,
                    to_u64_fn,
                    scalar_tile,
                )));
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
                // A DECLARED repeat axis gets a `RepeatStatic`, even when its
                // extent is 1.
                //
                // `step_py`'s `Streamify` builds its stream shape as
                // `in_stream.shape + tuple(repeat_factor) + buffer_shape`, so
                // `repeat_factor = [k]` always contributes one stream level --
                // `k == 1` is a degenerate axis, not an absent one. Dropping the
                // `RepeatStatic` for `k == 1` (as this did) builds a stream one
                // nesting level shallower than the IR declares, which silently
                // breaks every downstream consumer that thresholds on stop-token
                // depth. The token-loop replay is what promotes a chunk
                // boundary's stop token by one (`Pmu`'s `folded_repeat_bump` /
                // `RepeatStatic`'s own `Ref` bump), so without it an
                // `AddressReaderRef` with `trigger_rank = r` sees `r - 1` at
                // every chunk boundary and only ever pulses on the last one.
                //
                // Concretely, in `full_decoder_flashattn.pb` (`d_qkv ==
                // tile_d_qkv`, so `Streamify(ln_x_buf, [d_qkv // tile_d_qkv], 1)`
                // has `repeat_factor = [1]`): the weight `LinearOffChipLoadRef`
                // declares `out_shape = [1, 2, 1, 1]` -- one burst per row-block
                // of x, two in total -- but pulsed only once, delivering half the
                // weight tiles its matmul's 1:1 operand zip needs, and the
                // MatmulT group deadlocked with its A operand backed up.
                //
                // `repeat_factor` being *absent* (`[]`, the common
                // `Streamify(buf, [], rank)`) still means "no replay axis" and
                // still lowers to a bare Streamify.
                let repeat_factor = streamify.repeat_factor.first().copied();

                if let Some(repeat_factor) = repeat_factor {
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
                        crate::compiler::graph::function::Operation::Add(
                            crate::compiler::graph::function::BaseOp::Variable(
                                0,
                                crate::compiler::graph::function::ValueType::Float,
                            ),
                            crate::compiler::graph::function::BaseOp::Variable(
                                0,
                                crate::compiler::graph::function::ValueType::Float,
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
                        crate::compiler::graph::function::Operation::Add(
                            crate::compiler::graph::function::BaseOp::Variable(
                                0,
                                crate::compiler::graph::function::ValueType::Float,
                            ),
                            crate::compiler::graph::function::BaseOp::Variable(
                                0,
                                crate::compiler::graph::function::ValueType::Float,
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
                    // The frontend source has one outer invocation axis; the
                    // protobuf stores only the underlying tensor axes.
                    std::iter::once(SymTileDim::Static(1))
                        .chain(select_gen.tensor_shape_tiled.iter()
                            .map(|&dim| SymTileDim::Static(dim as usize)))
                        .collect::<Vec<_>>(),
                        false
                )))
            }
            Some(step_perf_ir_proto::operation::OpType::MetadataGen(metadata_gen)) => {
                let output_channel = get_or_create_output!(operation.id, 0);

                nodes.push(Box::new(SelectGen::new_with_tile_size(
                    output_channel,
                    operation.id as usize,
                    to_symbolic(&metadata_gen.dtype),
                    // The frontend source has one outer invocation axis; the
                    // protobuf stores only the underlying tensor axes.
                    std::iter::once(SymTileDim::Static(1))
                        .chain(metadata_gen.tensor_shape_tiled.iter()
                            .map(|&dim| SymTileDim::Static(dim as usize)))
                        .collect::<Vec<_>>(),
                        true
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

                // Dedicated node (see compiler::graph::nodes::CacheReadAddrGen) instead of a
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

                let switch_cycles: Vec<usize> = if reassemble.switch_cycles.is_empty() {
                    vec![1; input_channels.len()]
                } else {
                    reassemble.switch_cycles.iter().map(|&c| c as usize).collect()
                };
                assert_eq!(switch_cycles.len(), input_channels.len(), "one count per lane required");
                assert!(switch_cycles.iter().all(|&n| (1..=255).contains(&n)),
                        "deparallelize boundary counts must fit nonzero UInt#(8)");

                // StepDeparallelize clips every data stop to merge_rank, even
                // the final tile. StaticReassemble promises a complete shaped
                // stream: restore its terminal boundary once, after the N:1
                // End join. This is stream closure, not an extra tensor axis.
                // Without it the Llama norm->QKV assembly loses one level and
                // repeated activations end at st=4 while weights end at st=5.
                let merged_body = ChannelID::new();
                let dtype = to_symbolic(&reassemble.input_dtype);
                nodes.push(Box::new(StepDeparallelize::new_with_tile_size(
                    input_channels,
                    merged_body,
                    reassemble.merge_rank as usize,
                    switch_cycles,
                    dtype.clone(),
                    None,
                )));
                nodes.push(Box::new(PromoteOuter::new_with_tile_size(
                    vec![merged_body], output_channel, dtype,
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
                if matches!(parallelize.input_dtype.as_ref().and_then(|d| d.r#type.as_ref()),
                    Some(step_perf_ir_proto::data_type::Type::Buffer(_))) {
                    // Reference PromoteOuter has a separate legacy DFSIM contract.
                    // Keep reference routing unchanged; this normalization is for
                    // complete frontend data streams (including GEMM operands).
                    nodes.push(Box::new(crate::compiler::graph::nodes::StepParallelize::new_with_tile_size(
                        input, outputs, parallelize.parallelize_rank as usize, switch_cycles,
                        to_symbolic(&parallelize.input_dtype), None,
                    )));
                } else {
                    // Parallelize flattens the old global closure once, while
                    // preserving inner stop tags. Each lane terminates with End;
                    // consumers that need a shape must request reconstruction.
                    // PromoteOuter is emitted only for explicitly authored ops.
                    let tile = to_symbolic(&parallelize.input_dtype);
                    let body = ChannelID::new();
                    nodes.push(Box::new(Flatten::new_with_tile_size(
                        input, body, vec![parallelize.parallelize_rank as usize + 1], tile.clone(),
                    )));
                    nodes.push(Box::new(crate::compiler::graph::nodes::StepParallelize::new_with_tile_size(
                        body,
                        outputs,
                        parallelize.parallelize_rank as usize,
                        switch_cycles,
                        tile,
                        None,
                    )));
                }
            }
            Some(step_perf_ir_proto::operation::OpType::ConsumerContext(consumer)) => {
                // A consumer is a real sink: Shuffle's unused bucket mask must be
                // drained, otherwise its mask-before-data protocol deadlocks.
                let input = get_or_create_input!(consumer.input_id, consumer.stream_idx.unwrap_or(0));
                nodes.push(Box::new(crate::compiler::graph::nodes::Printer::new_with_tile_size(
                    input, to_symbolic(&consumer.dtype))))
            }
            Some(step_perf_ir_proto::operation::OpType::Scan(scan)) => {
                let input1 = get_or_create_input!(scan.input_id1, scan.stream_idx1.unwrap_or(0));
                // `scan.ctr_id` names the user's real Python-authored `ctr`
                // source. When the trip count is statically known (below),
                // it's discarded in favor of a synthesized Literal, because
                // *if* that source happens to be a `LinearOffChipLoad`
                // (`mkAR_Linear`), it can only ever emit that unit's
                // synthetic tile_counter payload (see its own doc), never a
                // real configured value. When the trip count is genuinely
                // dynamic, though, this edge IS used for real below: a
                // `MetaDataGen`-backed `ctr` (a real per-invocation value
                // read from an actual table, e.g. this production decode
                // layer's ragged per-request KV-cache length) has no such
                // limitation, and `Select.bsv`'s hardware already captures
                // `ctr_max` from a real per-invocation tile at runtime, not
                // static config (see its own module doc / `recv_ctr_max`).
                let real_ctr_source_edge =
                    get_or_create_input!(scan.ctr_id, scan.ctr_stream_idx.unwrap_or(0));
                let input2 = scan
                    .input_id2
                    .map(|id| get_or_create_input!(id, scan.stream_idx2.unwrap_or(0)));
                let output = get_or_create_output!(operation.id, 0);
                let output_prior = get_or_create_output!(operation.id, 1);
                // GH#3 [T5]: stream 2 is the per-step index along the scanned
                // axis. Scan outputs are addressed by the CONSUMER's
                // `stream_idx`, so this needs no new proto field -- a graph
                // opts in simply by reading `(scan_op, 2)`.
                //
                // Created unconditionally here because the two channel maps
                // rendezvous in whichever order the ops happen to parse; the
                // opt-in is enforced by the prune below, which drops the port
                // again when nothing consumed it. Leaving it wired on every
                // Scan would claim a second output lane in every meta unit
                // hosting one, and NUM_PORTS is 4.
                // Only when a consumer actually reads stream 2 -- see
                // `scan_index_is_consumed`. Creating it unconditionally burned
                // a ChannelID per Scan even when pruned, shifting every later
                // ID and perturbing placement across the whole graph.
                let output_index = if scan_index_is_consumed(program_graph, operation.id) {
                    Some(get_or_create_output!(operation.id, 2))
                } else {
                    None
                };

                // `func1`/`func2` fold the loop's running state (`Variable(0)`) with
                // this step's streamed operand (`Variable(1)`) — a binary combine,
                // exactly like `Accum`'s fold of (old accumulator, new input tile).
                // Add/Mul/Max supported so far (Max needed for a running-max Scan,
                // e.g. FlashAttention's online-softmax `m_j = max(m_{j-1}, s_j)`).
                fn scan_elem_func(f: &step_perf_ir_proto::ElemtoElemFunc) -> TypelessFunction {
                    use step_perf_ir_proto::elemto_elem_func::ElemElemFn;
                    let op = match f.elem_elem_fn.as_ref().unwrap() {
                        ElemElemFn::Add(_) => crate::compiler::graph::function::Operation::Add(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        ElemElemFn::Mul(_) => crate::compiler::graph::function::Operation::Mul(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        ElemElemFn::Max(_) => crate::compiler::graph::function::Operation::Max(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        other => panic!(
                            "Scan: unsupported fold func {:?} (only Add/Mul/Max supported so far)",
                            other
                        ),
                    };
                    TypelessFunction {
                        operations: vec![(op, vec![0])],
                        n_inputs: 2,
                        n_outputs: 1,
                    }
                }

                let func1 = scan_elem_func(scan.func1.as_ref().unwrap());
                let func2 = scan.func2.as_ref().map(scan_elem_func);

                // Read the trip count off the last dim of the operator's own
                // out_stream_shape (the scanned axis keeps the input's
                // shape, per Scan's semantics), when it's statically known.
                let static_rank = match dim_shapes_to_sym(&operation.out_stream_shape).last() {
                    Some(SymTileDim::Static(n)) => Some(*n),
                    _ => None,
                };

                // `Select`'s real `ctr_max` delivery: when the trip count is
                // statically known, synthesize a `Literal` carrying it
                // (the real BSV `mkAR_Const` unit, `codegen_config.rs`'s
                // `IOCfg::ARConst`, not a simulation-only stand-in) --
                // avoids depending on the real `ctr` source's own delivery
                // mechanism in the common case. Otherwise, wire the real
                // `ctr` source through directly (see its doc above): `rank`
                // itself is then just a placeholder (its only other reader
                // is the doc comment on `IOCfg::ARConst` describing this
                // exact static path; nothing downstream reads `Scan.rank`
                // once `ctr` is a real wired edge instead of a Literal).
                //
                // `Select` consumes one `ctr_max` tile *per loop invocation*,
                // not one per program run, so the synthesized `Literal` has to
                // answer as many times as the loop restarts. That count is the
                // product of every stream axis except the innermost (scanned)
                // one -- e.g. a decode layer scanning per (batch, query-tile)
                // restarts `B * n/tile_n` times. Dynamic outer axes count as 1:
                // a genuinely dynamic invocation count would need a real
                // trigger stream instead of a compile-time constant, which is
                // out of scope here.
                //
                // This is the *declared* (pre-downtile) count. Downtiling
                // splits each logical tile of the running state into
                // independent hardware sub-tiles, each of which is its own
                // loop carry and so its own extra invocation, so
                // `passes/downtiler.rs`'s `compute_scan_invocations` refines
                // this number and feeds both halves of `Select`'s
                // per-invocation pair (this `Literal`'s `count` and the
                // trigger `Counter`'s `max`) from one place -- if those two
                // cardinalities disagree, `Select` blocks forever on
                // whichever side runs short.
                let invocations: usize = dim_shapes_to_sym(&operation.out_stream_shape)
                    .iter()
                    .rev()
                    .skip(1)
                    .map(|d| match d {
                        SymTileDim::Static(n) => *n,
                        SymTileDim::Dynamic(_) => 1,
                    })
                    .product::<usize>()
                    .max(1);

                // Flash-decoding experiment knob (`HWSIM_SCAN_CHUNK_FACTOR=C`):
                // split every static-trip-count Scan into C independent
                // chunk recurrences (strided dealing; see
                // `nodes::Scan::chunk_factor`'s contract). The per-chunk
                // trip count is `n / C` — the division happens HERE because
                // this is where the static count is known and the ctr
                // `Literal` is synthesized. Requires divisibility (neutral-
                // element padding of the scanned stream isn't synthesized
                // yet); dynamic-ctr scans are left unchunked with a loud
                // warning. NOTE: with C > 1 each Scan's `TakeLast` tap
                // emits C context-finals per invocation instead of 1, so
                // the epilogue is only numerically meaningful once the
                // frontend adds the merge (FLASH_DECODING_FEASIBILITY.md) —
                // this knob exists for ring-throughput measurements.
                let chunk_factor: usize = std::env::var("HWSIM_SCAN_CHUNK_FACTOR")
                    .ok()
                    .and_then(|v| v.parse().ok())
                    .filter(|&cf| cf > 1)
                    .unwrap_or(1);

                // Frontend-declared chunking (proto `chunk_factor`,
                // flash-decoding): the frontend already divided the ctr
                // metadata (ceil(tiles/C)) and padded every DynN walk to a
                // multiple of C, so NO division happens here -- works for
                // dynamic ctrs, which the env knob above cannot handle.
                // Declared per-Scan in the graph, it takes precedence over
                // the whole-graph env experiment knob.
                let proto_chunk_factor = scan.chunk_factor.unwrap_or(0).max(1) as usize;
                if proto_chunk_factor > 1 {
                    if chunk_factor > 1 {
                        eprintln!(
                            "WARNING: HWSIM_SCAN_CHUNK_FACTOR={chunk_factor} ignored for \
                             Scan (op {}) -- the graph declares chunk_factor={} itself \
                             (ctr already divided by the frontend)",
                            operation.id, proto_chunk_factor
                        );
                    }
                    println!(
                        "flash-decoding: Scan (op {}) runs {proto_chunk_factor} \
                         chunk contexts (per-chunk ctr supplied by the frontend)",
                        operation.id
                    );
                }

                // For a STATIC ctr the parser synthesizes the ctr Literal
                // from the declared (already padded, full-length) axis, so
                // the per-chunk division happens here whichever mechanism
                // requested the chunking. For a DYNAMIC ctr the frontend's
                // divided metadata stream is used as-is.
                let effective_chunk_factor = if proto_chunk_factor > 1 {
                    proto_chunk_factor
                } else {
                    chunk_factor
                };
                let (ctr, rank) = match static_rank {
                    Some(n) => {
                        let per_chunk = if effective_chunk_factor > 1 {
                            assert!(
                                n % effective_chunk_factor == 0,
                                "chunk factor {effective_chunk_factor} must divide the \
                                 scanned axis length {n} (stream padding is not \
                                 synthesized yet; pick a divisible C or pad the model)"
                            );
                            println!(
                                "chunking Scan (op {}) into \
                                 {effective_chunk_factor} contexts x {} steps (was 1 x {n})",
                                operation.id,
                                n / effective_chunk_factor
                            );
                            n / effective_chunk_factor
                        } else {
                            n
                        };
                        let ctr = ChannelID::new();
                        let ctr_tile_size = to_symbolic(&scan.dtype_b);
                        nodes.push(Box::new(crate::compiler::graph::nodes::Literal::new_with_count(
                            crate::compiler::graph::tile::Tile::from_scalar(Scalar::U32(per_chunk as u32)),
                            ctr,
                            ctr_tile_size,
                            invocations,
                        )));
                        (ctr, per_chunk)
                    }
                    None => {
                        if chunk_factor > 1 && proto_chunk_factor <= 1 {
                            eprintln!(
                                "WARNING: HWSIM_SCAN_CHUNK_FACTOR={chunk_factor} ignored for \
                                 Scan (op {}) with a dynamic ctr — per-chunk trip-count \
                                 division needs a static count (frontend must divide for \
                                 ragged lengths, see proto Scan.chunk_factor)",
                                operation.id
                            );
                        }
                        (real_ctr_source_edge, 0)
                    }
                };

                // Preserve the frontend's uniform seed through Select codegen.
                // In particular, a running softmax maximum must not start at 0.
                let init_value = match scan.init_func.as_ref().and_then(|f| f.init_fn.as_ref()) {
                    Some(step_perf_ir_proto::init_func::InitFn::Constant(c)) => c.value,
                    _ => 0.0,
                };
                let loop_init = crate::compiler::graph::nodes::SelectInit {
                    value: Scalar::FP32(init_value),
                    st: 1,
                    t_st: 0,
                };

                let mut scan_node = crate::compiler::graph::nodes::Scan::new_with_loop_fields(
                    input1,
                    ctr,
                    output,
                    output_prior,
                    func1,
                    Some(loop_init),
                    rank,
                    input2,
                    func2,
                    scan.inclusive,
                    Some(to_symbolic(&scan.dtype_b)),
                );
                // The node field's contract is "ctr already carries the
                // per-chunk count", which holds for: proto-declared chunking
                // (frontend divided the dynamic metadata / parser divided
                // the static Literal above), or the env knob on a static
                // ctr (divided above). The env knob on a DYNAMIC ctr never
                // divided anything, so it must not set the field.
                if proto_chunk_factor > 1 {
                    scan_node.chunk_factor = proto_chunk_factor;
                } else if chunk_factor > 1 && static_rank.is_some() {
                    scan_node.chunk_factor = chunk_factor;
                }
                scan_node.output_index = output_index;
                scan_node.feedback_buffer = scan.feedback_buffer;
                nodes.push(Box::new(scan_node))
            }
            Some(step_perf_ir_proto::operation::OpType::TakeLast(take_last)) => {
                let input = get_or_create_input!(take_last.input_id, take_last.stream_idx.unwrap_or(0));
                let output = get_or_create_output!(operation.id, 0);
                // Rank 2, not 1. A real `AR_Linear` stamps `t_st = 1` on
                // every physical tile (one physical tile per logical tile),
                // so level 1 closes constantly and cannot delimit anything.
                // The Scan loop adds its own logical level on top of that
                // (`T_ST.md` rule 2; supplied by `Select` on the step where
                // `idx + 1 == ctr_max`), so the invocation boundary lands at
                // 2. With rank 1 `TakeLast` matched every tile and reduced
                // nothing -- see
                // `scan_loop_supplies_its_own_logical_level_so_take_last_reduces`.
                //
                // ...UNLESS the tapped Scan is CHUNKED (flash-decoding,
                // `chunk_factor > 1`). A chunked Select interleaves C
                // contexts and stamps each context's loop-end one level
                // shallower, so the per-chunk finals sit at t_st = 1, not 2.
                // `rank` is the LOGICAL-TILE LEVEL AT WHICH THE SCANNED AXIS
                // CLOSES (see `TakeLast`'s own doc in hwsim-df): the operator
                // forwards a tile iff `t_st >= rank`. A `Scan` consumes the
                // INNERMOST logical axis of its output stream, so its finals
                // close at level 1 and a Scan tap is rank 1.
                //
                // This used to be derived from whether the tapped Scan was
                // CHUNKED (1 if chunked, else 2). That discriminator is
                // provably wrong: chunking does not change the Scan's stream
                // shape at all. Measured on the decode layer, the Scan's
                // `out_stream_shape` is `[16, 8, <dynamic trip count>]` for
                // C=1, C=2 AND C=4 alike -- chunking is expressed as a
                // division of the trip count with no shape change (see
                // `docs/flashdecode/START_HERE.md` §3). So chunkedness carries no information
                // about where the scanned axis closes, and using it gave
                // unchunked taps rank 2, which drops every tile below the
                // outermost close and starves the consumer.
                //
                // Evidence for rank 1 on the UNCHUNKED layer: prepack dfsim on
                // `dynamic_combined_elasticy_fa` (B=16, scale 1, C=1) never
                // terminates at rank 2 (180s deadline, zero dataflow errors --
                // a silent starvation) and completes with `351 active, 351
                // terminated, 0 error` at rank 1. The hand-written numeric
                // oracle agrees: every TakeLast in
                // `hwsim-df/flash_decoding_numeric_test.rs` is constructed at
                // rank 1. This also matches GH elasticy-integrated#5, where
                // patching these two configs from rank 2 to 1 made an
                // otherwise-identical placement drain.
                //
                // A tap that does NOT trace back to a Scan keeps rank 2: its
                // level is whatever its own producer closes at, which this
                // walk cannot see. `HWSIM_TAKELAST_RANK` still force-overrides
                // for experiments.
                //
                // LIMITATION: a Scan whose scanned axis is NOT innermost would
                // need `1 + levels_below_scanned_axis`. No such graph exists in
                // the lowering today -- Scan always walks the last logical
                // axis -- so that case is left to the override rather than
                // guessed at from chunkedness.
                let taps_scan = {
                    let mut cur_id = take_last.input_id;
                    let mut found = false;
                    // Bounded walk: proto graphs are DAGs, but don't trust it.
                    for _ in 0..64 {
                        let Some(producer) = program_graph
                            .operators
                            .iter()
                            .find(|o| o.id == cur_id)
                        else {
                            break;
                        };
                        match &producer.op_type {
                            Some(step_perf_ir_proto::operation::OpType::Scan(_)) => {
                                found = true;
                                break;
                            }
                            Some(step_perf_ir_proto::operation::OpType::Broadcast(b)) => {
                                cur_id = b.input_id;
                            }
                            _ => break,
                        }
                    }
                    found
                };
                let derived_rank = if taps_scan { 1 } else { 2 };
                let take_last_rank: usize = std::env::var("HWSIM_TAKELAST_RANK")
                    .ok()
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(derived_rank);
                if take_last_rank != 2 || taps_scan {
                    println!(
                        "TakeLast (op {}): rank {} ({}, taps {})",
                        operation.id,
                        take_last_rank,
                        if std::env::var("HWSIM_TAKELAST_RANK").is_ok() {
                            "env override"
                        } else {
                            "derived"
                        },
                        if taps_scan { "a Scan" } else { "no Scan" },
                    );
                }
                nodes.push(Box::new(crate::compiler::graph::nodes::TakeLast::new_with_rank(
                    input,
                    output,
                    to_symbolic(&take_last.dtype),
                    take_last_rank,
                )))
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
            meta.chiplet_placement = operation.chiplet_placement.as_ref().map(|p|
                crate::compiler::graph::nodes::ChipletPlacement { domain: p.domain, shard: p.shard, grid_rows: p.grid_rows, grid_cols: p.grid_cols });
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

    // GH#3 [T5]: un-wire any `Scan` index port nothing actually reads.
    //
    // The Scan arm always creates stream 2 (the channel maps rendezvous in
    // parse order, so the producer cannot know yet whether a consumer
    // exists). This is where the opt-in is really decided: a graph that
    // never reads `(scan_op, 2)` gets `output_index = None`, the downtiler
    // then leaves `Select.index_output` unset, and codegen emits
    // `tagged Invalid` -- so the meta unit routes no second output lane.
    //
    // Runs BEFORE the dead-producer sweep below so the dangling edge is
    // already gone by the time that pass computes reachability.
    {
        let consumed: std::collections::HashSet<ChannelID> =
            nodes.iter().flat_map(|n| n.get_inputs()).collect();
        for n in nodes.iter_mut() {
            if let Some(scan) =
                n.as_any_mut().downcast_mut::<crate::compiler::graph::nodes::Scan>()
            {
                if let Some(ix) = scan.output_index {
                    if !consumed.contains(&ix) {
                        scan.output_index = None;
                    }
                }
            }
        }
    }

    // Drop nodes that produce output(s) but have NO real consumer for any
    // of them -- e.g. a `Scan`'s real Python-authored `ctr` source, now
    // that `Select`'s real `ctr_max` delivery is synthesized directly as a
    // `Literal` instead (see the `Scan` parsing branch above), plus
    // whatever `Broadcast`(s) it used to fan out through, once every real
    // consumer switched to its own synthesized `Literal`. A dead producer
    // has zero effect on the compiled program either way, but *leaving* it
    // in matters: packing doesn't know two same-shaped IO/meta nodes
    // sharing a group can only occupy that group's single `io1` slot (and
    // a fixed number of meta/compute slots besides), so an unused one can
    // silently steal a slot a genuinely-needed one needs, with no error at
    // all. Requiring `!get_outputs().is_empty()` excludes true sinks
    // (`OffChipStore`, `Printer`, ...) -- their job is to have no outputs,
    // which must never be mistaken for "dead". Iterated to a fixed point
    // since a dead producer can feed a chain (source -> Broadcast ->
    // Broadcast), and removing one link can orphan the next.
    loop {
        let used_edges: std::collections::HashSet<ChannelID> =
            nodes.iter().flat_map(|n| n.get_inputs()).collect();
        let before = nodes.len();
        if std::env::var("HWSIM_DEBUG_DEAD_SWEEP").is_ok() {
            for n in nodes.iter() {
                let outs = n.get_outputs();
                if n.as_any().downcast_ref::<RandomAddressWriter>().is_none()
                    && !outs.is_empty()
                    && outs.iter().all(|o| !used_edges.contains(o))
                {
                    eprintln!(
                        "[dead-sweep] removing {} outputs={:?} inputs={:?}",
                        std::any::type_name_of_val(&**n), outs, n.get_inputs()
                    );
                }
            }
        }
        nodes.retain(|n| {
            // A random store is a side-effecting sink. When its protobuf has
            // `has_done_stream = false`, the parser gives it an unconsumed dummy
            // output; that optional acknowledgement must not make the write dead.
            if n.as_any().downcast_ref::<RandomAddressWriter>().is_some() {
                return true;
            }
            let outs = n.get_outputs();
            !(!outs.is_empty() && outs.iter().all(|o| !used_edges.contains(o)))
        });
        if nodes.len() == before {
            break;
        }
    }

    nodes
}

fn topological_sort_nodes(nodes: NodeVec) -> NodeVec {
    use std::collections::{HashMap, HashSet, VecDeque};
    use crate::compiler::graph::nodes::{Bufferize, EdgeID};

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

    let mut indexed: Vec<(usize, Box<dyn crate::compiler::graph::nodes::Node>)> =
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
pub fn propagate_out_shapes(nodes: &mut [Box<dyn crate::compiler::graph::nodes::Node>]) {
    use crate::compiler::graph::nodes;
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
    // After BroadcastToTreePass (final Broadcast fan-out shape), before
    // packing: drop Broadcasts with <= 1 live consumer so they never
    // occupy a group slot. See the pass's module doc.
    nodes = crate::compiler::passes::eliminate_singleton_broadcast::EliminateSingletonBroadcastPass::run(nodes);

    if std::env::var("HWSIM_PREPACK_DF_SIM").as_deref() == Ok("1") {
        let reader_hex_base_dir =
            std::path::Path::new(file_name).parent().map(|p| p.to_path_buf());
        let cfg = crate::compiler::passes::prepack_df_sim::PrepackDfSimConfig {
            reader_hex_base_dir,
            ..Default::default()
        };
        let mut pb = dam::simulation::ProgramBuilder::default();
        match crate::compiler::passes::prepack_df_sim::attach_prepack_df_simulation(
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
                    match crate::compiler::passes::prepack_df_sim::run_prepack_df_simulation(pb) {
                        Ok(cycles) => eprintln!("[hwsim] prepack DF sim: elapsed cycles = {:?}", cycles),
                        Err(e) => eprintln!("[hwsim] prepack DF sim run failed: {:?}", e),
                    }
                }
            }
            Err(e) => eprintln!("[hwsim] prepack DF sim attach failed: {}", e),
        }
    }

    // Expand abstract SystolicArray nodes into n² MatmulT PE meshes for packing + BSV codegen.
    nodes = crate::compiler::passes::expand_systolic_array::ExpandSystolicArrayPass::run(nodes);

    nodes
}

use crate::compiler::graph::nodes::Node;
use crate::compiler::passes::nodetype::NodeType;

use crate::compiler::passes::placer::{CgraFabric, TileType};

/// Auto-size a CGRA fabric grid to fit at least `demand` tiles of each type,
/// using the same fixed row layout (IO top/bottom rows, alternating
/// MMU/PMU and PMU/CU row pairs) as the rest of hwsim's fabrics. Does not
/// account for context/phase sharing — every group in `demand` is assumed
/// to need its own dedicated tile, so this intentionally over-provisions
/// until phase-folding lands.
pub fn build_fabric(demand: &std::collections::HashMap<TileType, usize>) -> CgraFabric {
    use TileType::*;
    let sw = Reserved;

    let need = |t: TileType| *demand.get(&t).unwrap_or(&0);

    let fits = |nc: usize, nr: usize| -> bool {
        nc * nr >= need(CU)
            && nc * nr >= need(MMU)
            && nc * (2 * nr + 1) >= need(PMU) + need(MU)
            && 2 * nc + nr >= need(IO)
    };

    let mut n_cols = 4usize;
    let mut n_row_pairs = 4usize;
    while !fits(n_cols, n_row_pairs) {
        if n_row_pairs <= n_cols {
            n_row_pairs += 1;
        } else {
            n_cols += 1;
        }
    }

    let width = 1 + 2 * n_cols;

    let mut top_io = vec![sw; width];
    for c in 0..n_cols {
        top_io[1 + 2 * c] = IO;
    }

    let mut bot_io = vec![sw; width];
    for c in 0..n_cols {
        let base = 1 + 2 * c;
        bot_io[base] = IO;
        bot_io[base + 1] = PMU;
    }

    let mut grid = vec![top_io];
    for _ in 0..n_row_pairs {
        let mut row_a = vec![IO; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_a[base] = MMU;
            row_a[base + 1] = PMU;
        }
        let mut row_b = vec![sw; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            row_b[base] = PMU;
            row_b[base + 1] = CU;
        }
        grid.push(row_a);
        grid.push(row_b);
    }
    grid.push(bot_io);

    let fabric = CgraFabric::new(grid);
    let counts = fabric.type_counts();
    println!(
        "Auto-sized fabric: {}x{} — CU={}, MMU={}, PMU={}, MU={}, IO={}",
        fabric.rows(),
        fabric.cols(),
        counts.get(&CU).unwrap_or(&0),
        counts.get(&MMU).unwrap_or(&0),
        counts.get(&PMU).unwrap_or(&0),
        counts.get(&MU).unwrap_or(&0),
        counts.get(&IO).unwrap_or(&0),
    );
    fabric
}

/// Run the packing pass on a prepared graph.
/// Returns the (possibly modified) nodes and the packed groups.
pub fn run_packing(nodes: NodeVec) -> (NodeVec, PackedGroups) {
    crate::compiler::passes::packed_packing::run_packing(nodes)
}

/// Write a DOT graph with packed groups highlighted in unique colors.
pub fn write_packing_dot(file_name: &str, nodes: &NodeVec, packed_groups: &PackedGroups) {
    use crate::compiler::dot::graph_dot::DotGenerator;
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
) -> crate::compiler::passes::placer::PlacementResult {
    run_placement_with_fabric(file_name, nodes, packed_groups, None)
}

pub fn run_placement_with_fabric(
    file_name: &str,
    nodes: &NodeVec,
    packed_groups: &PackedGroups,
    custom_fabric: Option<crate::compiler::passes::placer::CgraFabric>,
) -> crate::compiler::passes::placer::PlacementResult {
    use crate::compiler::passes::placer::{
        self, AnnealConfig, PlacementProblem, TileType,
    };

    // Determine per-group context and placement_group
    let group_ctx: Vec<Option<usize>> = packed_groups.iter().map(|(_, nids, _)| {
        nids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next()
    }).collect();
    let group_pg: Vec<Option<usize>> = packed_groups.iter().map(|(_, nids, _)| {
        nids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next()
    }).collect();

    let mut contexts: Vec<usize> = group_ctx.iter().filter_map(|c| *c).collect();
    contexts.sort_unstable();
    contexts.dedup();

    let multi_context = contexts.len() > 1;

    // For multi-context: place the context with the most groups (handles
    // asymmetric programs), then assign co-located positions to others.
    let _primary_ctx = {
        let mut ctx_counts: std::collections::HashMap<usize, usize> = std::collections::HashMap::new();
        for c in &group_ctx { if let Some(c) = c { *ctx_counts.entry(*c).or_default() += 1; } }
        ctx_counts.into_iter().max_by_key(|&(_, count)| count).map(|(ctx, _)| ctx)
    };

    let (all_groups, all_connections) = placer::extract_problem(nodes, packed_groups);
    let fabric = custom_fabric.unwrap_or_else(placer::default_fabric);

    if !multi_context {
        // Single-context path (original behavior)
        let cluster_membership = placer::single_cluster(&all_groups);
        let mut demand: std::collections::HashMap<TileType, usize> = std::collections::HashMap::new();
        for g in &all_groups { *demand.entry(g.tile_type).or_insert(0) += 1; }

        let type_counts = fabric.type_counts();
        for (&ty, &need) in &demand {
            if ty == TileType::Reserved { continue; }
            let have = type_counts.get(&ty).copied().unwrap_or(0);
            assert!(have >= need, "Fabric has {} {:?} tiles but {} groups need it", have, ty, need);
        }

        println!("\n========================================");
        println!("CGRA Placement for {}", file_name);
        println!("========================================");
        println!("Fabric: {}x{} ({} tiles)", fabric.rows(), fabric.cols(), fabric.rows() * fabric.cols());
        println!("Type demand: {:?}", demand);

        let problem = PlacementProblem {
            fabric: fabric.clone(),
            groups: all_groups.clone(),
            connections: all_connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: std::collections::HashMap::new(),
            blocked_contexts: std::collections::HashMap::new(),
        };
        let config = AnnealConfig { max_seconds: placer::anneal_seconds(300.0), fixed_fabric: true, ..Default::default() };
        let result = placer::anneal_with_config(&problem, &config);

        let final_fabric = result.final_fabric.as_ref().unwrap_or(&fabric);
        result.print_ascii(final_fabric, &all_groups);
        let mut viz_problem = problem.clone();
        viz_problem.fabric = final_fabric.clone();
        result.print_congestion_heatmap(&viz_problem);
        result.print_cost_history();
        let base = file_name.replace(".pb", "");
        result.write_cost_csv(&format!("{}_placement_cost.csv", base));
        result.write_dot_files(&format!("{}_placement", base), &viz_problem);
        return result;
    }

    // --- Multi-context joint placement ---
    // All groups from all contexts are placed simultaneously.  Groups sharing
    // a placement_group across contexts are co-located on the same tile.
    // Different-context groups may share tiles (one per context per tile).
    println!("\n========================================");
    println!("CGRA Multi-Context Joint Placement for {}", file_name);
    println!("========================================");
    println!("Contexts: {:?}, {} total groups", contexts, all_groups.len());

    let (co_location_sets, group_context_map) =
        placer::build_co_location_from_contexts(nodes, packed_groups);

    println!("Co-location sets: {}", co_location_sets.len());
    for (i, set) in co_location_sets.iter().enumerate() {
        let ctxs: Vec<_> = set.iter().filter_map(|&gid| group_context_map.get(&gid)).collect();
        println!("  Set {}: groups={:?}, contexts={:?}", i, set, ctxs);
    }

    let blocked_contexts = placer::detect_cross_context_blocking(nodes, packed_groups, &group_context_map);

    // Per-context demand check: each context must fit on the fabric
    // independently, counting groups that block additional contexts as
    // consuming a tile in those contexts too.
    for &ctx in &contexts {
        let mut demand: std::collections::HashMap<TileType, usize> = std::collections::HashMap::new();
        for g in &all_groups {
            let is_primary = group_context_map.get(&g.id) == Some(&ctx);
            let blocks_ctx = blocked_contexts.get(&g.id).map_or(false, |s| s.contains(&ctx));
            if is_primary || blocks_ctx {
                *demand.entry(g.tile_type).or_insert(0) += 1;
            }
        }
        let type_counts = fabric.type_counts();
        for (&ty, &need) in &demand {
            if ty == TileType::Reserved { continue; }
            let have = type_counts.get(&ty).copied().unwrap_or(0);
            assert!(have >= need, "Fabric has {} {:?} tiles but context {} needs {}", have, ty, ctx, need);
        }
    }
    println!("Fabric: {}x{} ({} tiles)", fabric.rows(), fabric.cols(), fabric.rows() * fabric.cols());

    let all_cluster = placer::cluster_membership_from_contexts(nodes, packed_groups);
    if !blocked_contexts.is_empty() {
        println!("Cross-context blocking: {} groups block additional contexts", blocked_contexts.len());
        for (&gid, ctxs) in &blocked_contexts {
            println!("  Group {}: blocks contexts {:?}", gid, ctxs);
        }
    }
    let problem = PlacementProblem {
        fabric: fabric.clone(),
        groups: all_groups.clone(),
        connections: all_connections.clone(),
        cluster_membership: all_cluster,
        co_location_sets,
        group_context: group_context_map,
        blocked_contexts,
    };
    let config = AnnealConfig { max_seconds: placer::anneal_seconds(300.0), fixed_fabric: true, ..Default::default() };
    let result = placer::anneal_with_config(&problem, &config);

    let final_fabric = result.final_fabric.as_ref().unwrap_or(&fabric);
    result.print_ascii(final_fabric, &all_groups);

    println!("\n=== Multi-context position assignment ===");
    for gid in 0..packed_groups.len() {
        let ctx = group_ctx[gid];
        let pg = group_pg[gid];
        let pos = result.state.pos.get(&gid);
        println!("  Group {}: ctx={:?}, pg={:?}, pos={:?}", gid, ctx, pg, pos);
    }

    let base = file_name.replace(".pb", "");
    let viz_problem = PlacementProblem {
        fabric: final_fabric.clone(),
        groups: all_groups.clone(),
        connections: all_connections,
        cluster_membership: placer::cluster_membership_from_contexts(nodes, packed_groups),
        co_location_sets: problem.co_location_sets.clone(),
        group_context: problem.group_context.clone(),
        blocked_contexts: problem.blocked_contexts.clone(),
    };
    result.write_dot_files(&format!("{}_placement", base), &viz_problem);
    result.write_cost_csv(&format!("{}_placement_cost.csv", base));

    result
}

/// Generate templates and emit Bluespec code from packed groups.
/// `placement` is optional -- pass `None` to emit `tagged Invalid` for all groups.
///
/// The phased variant (`run_bluespec_codegen_with_phases`, which threaded a
/// context -> phase-index map through so `order_index` ranked configs sharing a
/// tile by real phase rather than raw context number) is gone: the
/// full-decoder cleanup removed `convert_to_bluespec_with_phases` from
/// packed_codegen, and its only non-None callers lived in the deleted
/// `pb_pnr` module. Every surviving caller passed `None`, so nothing observable
/// changes here.
pub fn run_bluespec_codegen(
    file_name: &str,
    hardware_tile_size: usize,
    nodes: &NodeVec,
    packed_groups: &PackedGroups,
    placement: Option<&std::collections::HashMap<usize, (usize, usize)>>,
) {
    use crate::compiler::passes::packed_codegen::ConvertPackedToDynamicBluespecPass;

    let empty = std::collections::HashMap::new();
    let placement = placement.unwrap_or(&empty);

    // Templates (Reconfigurable_*.bsv) are hand-maintained; only PackedConfigs.bsv
    // is generated here.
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

    #[test]
    fn random_store_without_done_stream_survives_parser_sweep_and_contracts() {
        use crate::compiler::{
            graph::nodes::ChipletPlacement,
            passes::contract_kv_cache::ContractKvWrites,
        };
        use step_perf_ir_proto::{
            data_type::Type,
            elemto_elem_func::ElemElemFn,
            f32, operation::OpType, u64, BinaryMap, CacheWriteAddrGen, DataType,
            ElemtoElemFunc, F32, LinearOffChipLoad, Operation, RandomOffChipStore,
            RepeatStatic as ProtoRepeatStatic, U64,
        };

        let u64_dtype = || DataType {
            r#type: Some(Type::U64(U64 {
                row_size: Some(u64::RowSize::RowStatic(1)),
                col_size: Some(u64::ColSize::ColStatic(1)),
            })),
        };
        let f32_dtype = || DataType {
            r#type: Some(Type::F32(F32 {
                row_size: Some(f32::RowSize::RowStatic(32)),
                col_size: Some(f32::ColSize::ColStatic(16)),
            })),
        };
        let operation = |id: u32, name: &str, op_type: OpType| Operation {
            name: name.to_string(),
            id,
            group_id: 0,
            out_stream_shape: vec![],
            parallel_factor: 1,
            op_type: Some(op_type),
            chiplet_placement: Some(step_perf_ir_proto::ChipletPlacement {
                domain: 7,
                shard: 2, grid_rows: 0, grid_cols: 0 }),
        };
        let load = |id: u32, name: &str, dtype: DataType, tile_row, tile_col| {
            operation(
                id,
                name,
                OpType::LinearOffChipLoad(LinearOffChipLoad {
                    tensor_shape_tiled: vec![1, 1],
                    stride: vec![1, 1],
                    out_shape_tiled: vec![1, 1],
                    npy_path: None,
                    tile_row,
                    tile_col,
                    n_byte: 4,
                    dtype: Some(dtype),
                    par_dispatch: 1,
                    transposed: false,
                }),
            )
        };

        let graph = ProgramGraph {
            name: "no_done_kv_write".to_string(),
            phases: vec![],
            operators: vec![
                load(0, "idx", u64_dtype(), 1, 1),
                load(1, "seq_len", u64_dtype(), 1, 1),
                load(2, "wdata", f32_dtype(), 32, 16),
                operation(
                    3,
                    "cache_write_addr",
                    OpType::Binarymap(BinaryMap {
                        input_id1: 0,
                        stream_idx1: Some(0),
                        input_id2: 1,
                        stream_idx2: Some(0),
                        func: Some(ElemtoElemFunc {
                            elem_elem_fn: Some(ElemElemFn::CacheWriteAddrGen(
                                CacheWriteAddrGen { offset_per_idx: 32 },
                            )),
                        }),
                        compute_bw: 1,
                        write_back_mu: false,
                        dtype_a: Some(u64_dtype()),
                        dtype_b: Some(u64_dtype()),
                        dtype_out: Some(u64_dtype()),
                        st_from_input: None,
                    }),
                ),
                operation(
                    4,
                    "repeat_address",
                    OpType::RepeatStatic(ProtoRepeatStatic {
                        input_id: 3,
                        stream_idx: Some(0),
                        repeat_factor: 8,
                        dtype: Some(u64_dtype()),
                    }),
                ),
                operation(
                    5,
                    "cache_store_without_done",
                    OpType::RandomOffChipStore(RandomOffChipStore {
                        waddr_id: 4,
                        waddr_stream_idx: Some(0),
                        wdata_id: 2,
                        wdata_stream_idx: Some(0),
                        tensor_shape_tiled: vec![1, 1],
                        npy_path: None,
                        tile_row: 32,
                        tile_col: 16,
                        n_byte: 2,
                        base_addr_byte: 0,
                        par_dispatch: 1,
                        ack_based_on_waddr: false,
                        wdata_dtype: Some(f32_dtype()),
                        has_done_stream: false,
                        transposed: false,
                    }),
                ),
            ],
        };

        let parsed = parse_to_nodes_graph(&graph);
        assert_eq!(
            parsed
                .iter()
                .filter(|node| node.as_any().downcast_ref::<RandomAddressWriter>().is_some())
                .count(),
            1,
            "a side-effecting random store without a done stream must survive the dead sweep",
        );

        let contracted = ContractKvWrites::run(parsed);
        let kv_write = contracted
            .iter()
            .find(|node| {
                node.as_any()
                    .downcast_ref::<crate::compiler::graph::nodes::KvCacheWrite>()
                    .is_some()
            })
            .expect("the surviving no-done store chain must contract into one KV$write");
        assert_eq!(
            kv_write.get_meta().chiplet_placement,
            Some(ChipletPlacement {
                domain: 7,
                shard: 2, grid_rows: 0, grid_cols: 0 }),
            "the contracted write must preserve the source chain's chiplet owner",
        );
    }

    #[test]
    fn annealing_packs_adjacent_metadata_with_its_host() {
        use crate::compiler::graph::{
            nodes,
            tile::SymTileDim,
        };

        let in_ch = dam::channel::ChannelID::new();
        let buf_to_rot = dam::channel::ChannelID::new();
        let rot_to_promote_0 = dam::channel::ChannelID::new();
        let rot_to_promote_1 = dam::channel::ChannelID::new();
        let out_ch = dam::channel::ChannelID::new();

        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        let mut buf = nodes::Bufferize::new_with_tile_size(in_ch, buf_to_rot, 0, tile.clone());
        buf.meta.context = Some(0);

        let mut rotate = nodes::Rotate::new_with_tile_size(
            buf_to_rot,
            vec![rot_to_promote_0, rot_to_promote_1],
            None,
            tile.clone(),
        );
        rotate.meta.context = Some(0);

        let mut promote = nodes::PromoteOuter::new_with_tile_size(
            vec![rot_to_promote_0, rot_to_promote_1],
            out_ch,
            tile.clone(),
        );
        promote.meta.context = Some(0);

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(buf),
            Box::new(rotate),
            Box::new(promote),
        ];

        let (_, repaired) = run_packing(nodes);

        assert_eq!(repaired.len(), 1, "expected adjacent Meta singletons to merge into the PMU host");
        assert_eq!(repaired[0].1, vec![0, 1, 2]);
    }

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

    /// Writes `examples/attention_dynamic_seq_len_pre_downtile.dot` (graph after parse + streamify elimination, before downtiling).
    #[test]
    fn write_attention_dynamic_seq_len_pre_downtile_dot() {
        use crate::compiler::dot::graph_dot::DotGenerator;
        let file_name = "examples/attention_dynamic_seq_len.pb";
        let nodes = load_graph_before_downtile(file_name);
        let out = "examples/attention_dynamic_seq_len_pre_downtile.dot";
        DotGenerator::write_dot_graph(&nodes, None, out, false);
        println!("Wrote {out}");
    }

    /// Writes `examples/attention_layernorm_pre_downtile.dot`.
    #[test]
    fn write_attention_layernorm_pre_downtile_dot() {
        use crate::compiler::dot::graph_dot::DotGenerator;
        let file_name = "examples/attention_layernorm.pb";
        let nodes = load_graph_before_downtile(file_name);
        let out = "examples/attention_layernorm_pre_downtile.dot";
        DotGenerator::write_dot_graph(&nodes, None, out, false);
        println!("Wrote {out}");
    }

    /// Operator-level weakly-connected components in the protobuf (decoded with proto3 defaults).
    /// Each edge is (producer_op_id, consumer_op_id) for a data/control reference.
    #[test]
    fn attention_pb_operator_graph_components() {
        use prost::Message;
        use step_perf_ir_proto::operation::OpType;
        let buf = std::fs::read("examples/attention_dynamic_seq_len.pb").unwrap();
        let g = ProgramGraph::decode(buf.as_slice()).unwrap();

        let mut refs: Vec<(u32, u32)> = Vec::new();
        for op in &g.operators {
            let dst = op.id;
            let mut add = |src: u32| {
                refs.push((src, dst));
            };
            match &op.op_type {
                Some(OpType::Unarymap(u)) => add(u.input_id),
                Some(OpType::Binarymap(b)) => {
                    add(b.input_id1);
                    add(b.input_id2);
                }
                Some(OpType::Broadcast(b)) => add(b.input_id),
                Some(OpType::Flatten(f)) => add(f.input_id),
                Some(OpType::Reshape(r)) => add(r.input_id),
                Some(OpType::ReshapePadStream(r)) => add(r.input_id),
                Some(OpType::Accum(a)) => add(a.input_id),
                Some(OpType::Promote(p)) => add(p.input_id),
                Some(OpType::PromoteOuter(p)) => add(p.input_id),
                Some(OpType::Bufferize(b)) => add(b.input_id),
                Some(OpType::RepeatStatic(r)) => add(r.input_id),
                Some(OpType::LinearOffChipLoad(_)) => {}
                Some(OpType::RandomOffChipStore(s)) => {
                    add(s.waddr_id);
                    add(s.wdata_id);
                }
                Some(OpType::RandomOffChipLoad(r)) => add(r.raddr_id),
                Some(OpType::OffChipStore(s)) => add(s.input_id),
                Some(OpType::BinarymapAccum(a)) => {
                    add(a.input_id1);
                    add(a.input_id2);
                }
                Some(OpType::Shuffle(s)) => { add(s.input_id); add(s.index_id); }
                Some(OpType::Topk(t)) => add(t.input_id),
                Some(OpType::FlatPartition(p)) => {
                    add(p.input_id);
                    add(p.control_id);
                }
                Some(OpType::FlatReassemble(r)) => {
                    for &id in &r.input_id_list {
                        add(id);
                    }
                    add(r.control_id);
                }
                Some(OpType::Streamify(s)) => add(s.input_id),
                Some(OpType::FlatmapFilterRowStreamify(s)) => {
                    add(s.input_id);
                    if let Some(mask_id) = s.mask_id {
                        add(mask_id);
                    }
                }
                Some(OpType::DynStreamify(d)) => {
                    add(d.input_id);
                    add(d.ref_id);
                }
                Some(OpType::SelectGen(_)) => {}
                Some(OpType::LinearOffChipLoadRef(l)) => add(l.ref_id),
                Some(OpType::ExpandRef(e)) => {
                    add(e.input_id);
                    add(e.ref_id);
                }
                Some(OpType::FlatmapCounter(f)) => add(f.input_id),
                Some(OpType::RepeatRef(r)) => {
                    add(r.input_id);
                    add(r.ref_id);
                }
                Some(OpType::DynLinearOffChipLoad(_)) => {}
                Some(OpType::DynOffChipStore(s)) => add(s.input_id),
                Some(OpType::RetileStreamify(_)) => {}
                Some(OpType::PrinterContext(p)) => add(p.input_id),
                Some(OpType::ConsumerContext(c)) => add(c.input_id),
                Some(OpType::EagerMerge(em)) => {
                    for &id in &em.input_id_list {
                        add(id);
                    }
                }
                Some(OpType::ExpertAddrGen(_))
                | Some(OpType::Parallelize(_))
                | Some(OpType::CacheReadAddrGen(_))
                | Some(OpType::FilterLastTile(_))
                | Some(OpType::StaticReassemble(_)) => {}
                Some(OpType::Scan(s)) => {
                    add(s.input_id1);
                    add(s.ctr_id);
                    if let Some(input_id2) = s.input_id2 {
                        add(input_id2);
                    }
                }
                Some(OpType::TakeLast(t)) => add(t.input_id),
                Some(OpType::Counter(c)) => {
                    if let Some(i) = c.input_id { add(i) }
                }
                Some(OpType::Counter2d(c)) => {
                    if let Some(i) = c.input_id { add(i) }
                }
                Some(OpType::StaticStreamify(s)) => add(s.input_id),
                Some(OpType::AccumBuffer(a)) => add(a.input_id),
                Some(OpType::MetadataGen(_)) | None => {}
            }
        }

        // DSU on op ids 0..=max_id
        let max_id = g.operators.iter().map(|o| o.id).max().unwrap_or(0) as usize;
        let mut parent: Vec<usize> = (0..=max_id).collect();
        fn find(p: &mut [usize], mut x: usize) -> usize {
            while p[x] != x {
                p[x] = p[p[x]];
                x = p[x];
            }
            x
        }
        fn union(p: &mut [usize], a: usize, b: usize) {
            let (ra, rb) = (find(p, a), find(p, b));
            if ra != rb {
                p[ra] = rb;
            }
        }
        for &(a, b) in &refs {
            let (a, b) = (a as usize, b as usize);
            if a <= max_id && b <= max_id {
                union(&mut parent, a, b);
            }
        }
        let mut sz: std::collections::HashMap<usize, usize> = std::collections::HashMap::new();
        for i in 0..=max_id {
            *sz.entry(find(&mut parent, i)).or_insert(0) += 1;
        }
        let mut comps: Vec<usize> = sz.values().copied().collect();
        comps.sort_by(|a, b| b.cmp(a));
        println!(
            "attention_dynamic_seq_len.pb: {} ops (max id {}), operator-level WCC sizes: {:?}",
            g.operators.len(),
            max_id,
            comps
        );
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
    fn parse_and_compile_attention_layernorm() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::parse_and_compile_attention_layernorm --exact --show-output
        // Note: attention+layernorm at par_factor=4 exceeds single-context fabric capacity.
        // This test validates parsing through packing; placement requires extra context buffers.
        let file_name = "examples/attention_layernorm.pb";

        let nodes = prepare_graph_for_packing(file_name);

        {
            use crate::compiler::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(&nodes, None, &format!("{}.dot", file_name), false);
        }

        let (nodes, packed_groups) =
            run_packing(nodes);
        write_packing_dot(file_name, &nodes, &packed_groups);
        write_packing_summary(file_name, &packed_groups);
        println!("Attention+layernorm: parsed, downtiled, and packed successfully ({} groups)", packed_groups.len());
    }

    #[test]
    fn compile_parallel_gemm_par2() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::compile_parallel_gemm_par2 --exact --show-output
        use dam::channel::ChannelID;
        use crate::compiler::{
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
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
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
            use crate::compiler::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(
                &nodes,
                None,
                &format!("{}_after_downtile.dot", output_name),
                false,
            );
        }

        let (nodes, packed_groups) =
            run_packing(nodes);

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        let placement = run_placement(output_name, &nodes, &packed_groups);

        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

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
        use crate::compiler::{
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
            out_a, 0,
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
                out_b, i + 1,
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
            prev_output, 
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
            use crate::compiler::dot::graph_dot::DotGenerator;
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
        use crate::compiler::passes::placer::{
            self, AnnealConfig, CgraFabric, PlacementProblem, TileType,
        };
        use TileType::*;
        use std::collections::HashMap;

        let hardware_tile_size = 16;

        // --- Program A: 4 serial GEMMs, par_factor=2 ---
        println!("=== Building Program A: 4-GEMM chain, par_factor=2 ===");
        let nodes_a = build_gemm_chain(4, 2, hardware_tile_size, "examples/gemm_chain_4x_par2.pb");
        let (nodes_a, groups_a) = run_packing(nodes_a);
        write_packing_summary("examples/gemm_chain_4x_par2.pb", &groups_a);

        // --- Program B: 1 GEMM, par_factor=4 ---
        println!("\n=== Building Program B: single GEMM, par_factor=4 ===");
        let nodes_b = build_gemm_chain(1, 4, hardware_tile_size, "examples/gemm_single_par4.pb");
        let (nodes_b, groups_b) = run_packing(nodes_b);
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
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };
        let prob_b = PlacementProblem {
            fabric: fabric.clone(),
            groups: grps_b.clone(),
            connections: conns_b.clone(),
            cluster_membership: placer::single_cluster(&grps_b),
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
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
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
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
    fn compile_simple_gemm_8x8x8() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::compile_simple_gemm_8x8x8 --exact --show-output
        use dam::channel::ChannelID;
        use crate::compiler::{
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{AddressReader, AddressWriter, Map, Node},
                tile::SymTileDim,
            },
            passes::downtiler::Downtiler,
            scalar::Scalar,
        };

        let hardware_tile_size = 8;
        let par_factor = 2;
        let output_name = "examples/simple_gemm_8x8x8_par2";

        // GEMM: C[16,16] = A[16,16] * B[16,16]^T → tiled into 8x8 hw tiles
        // A: [M, K] = [16, 16] → 2x2 hw tiles
        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            out_a,
            0,
            [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            false,
            Scalar::FP32(0.0),
        );

        // B: [N, K] = [16, 16] → 2x2 hw tiles
        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            out_b,
            1,
            [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            false,
            Scalar::FP32(0.0),
        );

        // MatmulT: C = A * B^T, output [M, N] = [16, 16] → 2x2 hw tiles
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
            [SymTileDim::Static(16), SymTileDim::Static(16)],
        );

        // Writer for C: [M, N] = [16, 16]
        let writer = AddressWriter::new_with_tile_size(
            out_c,
            2,
            [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(1)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(a),
            Box::new(b),
            Box::new(matmul),
            Box::new(writer),
        ];

        let mut nodes = Downtiler::downtile(nodes, hardware_tile_size, par_factor);

        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        {
            use crate::compiler::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(
                &nodes,
                None,
                &format!("{}.dot", output_name),
                false,
            );
        }

        let (nodes, packed_groups) =
            run_packing(nodes);

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        let placement = run_placement(output_name, &nodes, &packed_groups);
        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

        println!("Simple GEMM 8x8x8 par2 compiled successfully!");
        println!("BSV output: examples/simple_gemm_8x8x8_par2/PackedConfigs.bsv");
    }

    #[test]
    fn compile_scan_loop_to_bluespec() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::compile_scan_loop_to_bluespec --exact --show-output
        use dam::channel::ChannelID;
        use crate::compiler::{
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{AddressReader, Filter, Node, Printer, Scan, Select},
                tile::SymTileDim,
            },
            passes::downtiler::Downtiler,
            scalar::Scalar,
        };

        let hardware_tile_size = 4;
        let output_name = "examples/scan_loop_par1";
        let tile = [SymTileDim::Static(4), SymTileDim::Static(4)];
        let ctr_max = 4usize;
        let stream_shape = vec![SymTileDim::Static(ctr_max)];

        let input1_out = ChannelID::new();
        let input2_out = ChannelID::new();
        let ctr_out = ChannelID::new();
        let scan_out = ChannelID::new();
        let scan_out_prior = ChannelID::new();

        let input1 = AddressReader::new_with_tile_size(
            input1_out, 0, tile.clone(), stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
            false, Scalar::FP32(0.0),
        );
        let input2 = AddressReader::new_with_tile_size(
            input2_out, 1, tile.clone(), stream_shape.clone(), stream_shape.clone(), stream_shape.clone(),
            false, Scalar::FP32(0.0),
        );
        // Real per-invocation `ctr_max` source. This test only checks
        // generated BSV *text* (no simulation runs here), so an
        // `AddressReader` with no backing hex file (defaulting to a zero
        // payload) is fine -- its real BSV codegen support already
        // exists, and its actual value is irrelevant to these assertions.
        let ctr_reader = AddressReader::new_with_tile_size(
            ctr_out, 2, tile.clone(), vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)], false, Scalar::FP32(0.0),
        );

        let scan = Scan::new_with_loop_fields(
            input1_out,
            ctr_out,
            scan_out,
            scan_out_prior,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            Some(crate::compiler::graph::nodes::SelectInit {
                value: Scalar::FP32(0.0),
                st: 1,
                t_st: 0,
            }),
            ctr_max,
            Some(input2_out),
            Some(TypelessFunction {
                operations: vec![(
                    Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            }),
            true,
            Some(tile.clone()),
        );

        let printer = Printer::new_with_tile_size(scan_out, tile.clone());
        let printer_prior = Printer::new_with_tile_size(scan_out_prior, tile.clone());

        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(input1),
            Box::new(input2),
            Box::new(ctr_reader),
            Box::new(scan),
            Box::new(printer),
            Box::new(printer_prior),
        ];

        // tile == hw_tile (4x4 with hw=4) => no retiling => exercises visit_scan directly,
        // same as `scan_lowers_to_select_map_broadcast_and_runs_in_df_sim`.
        let nodes = Downtiler::downtile_heterogeneous(graph, hardware_tile_size);

        let select_count = nodes.iter().filter(|n| n.as_any().downcast_ref::<Select>().is_some()).count();
        assert_eq!(select_count, 1, "Scan should lower into exactly one Select node");
        // `visit_scan` no longer applies its own `Filter` to `prior`/`next`
        // (see its doc comment) -- both taps are wired directly from
        // `Select`'s own output / the fold's own output.
        let filter_count = nodes.iter().filter(|n| n.as_any().downcast_ref::<Filter>().is_some()).count();
        assert_eq!(filter_count, 0, "Scan's own lowering no longer applies a Filter");

        let (nodes, packed_groups) = run_packing(nodes);
        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        let placement = run_placement(output_name, &nodes, &packed_groups);
        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

        let bsv = fs::read_to_string(format!("{}/PackedConfigs.bsv", output_name))
            .expect("PackedConfigs.bsv should have been generated");

        assert!(bsv.contains("Tag_Select"), "generated BSV should configure a Select unit:\n{bsv}");
        assert!(bsv.contains("SelectConfig"), "generated BSV should reference SelectConfig:\n{bsv}");
        assert!(!bsv.contains("Tag_Filter"), "Scan's own lowering no longer applies a Filter:\n{bsv}");
        // `SelectConfig` no longer carries an `inclusive` field -- Select's
        // own end-token decision is purely trigger+counter driven now
        // (`ctr_max` vs its own counter), independent of inclusive/exclusive
        // semantics, which only ever mattered for the removed Filter step.
        assert!(bsv.contains("tokens_from_input_1: True"),
            "the loop-state fold's BinaryMap should emit tokens_from_input_1: True:\n{bsv}");

        println!("Scan loop compiled successfully!");
        println!("BSV output: {}/PackedConfigs.bsv", output_name);
    }

    #[test]
    fn compile_swiglu_par1() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::compile_swiglu_par1 --exact --show-output
        use dam::channel::ChannelID;
        use crate::compiler::{
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{Accum, AddressReader, AddressWriter, Broadcast, Map, Node, Promote},
                tile::SymTileDim,
            },
            passes::downtiler::Downtiler,
            scalar::Scalar,
        };

        let hardware_tile_size = 16;
        let par_factor = 1;
        let output_name = "examples/swiglu_par1";

        // Match step_paper.rs dimensions exactly
        let b = 64usize;
        let d = 256usize;
        let d_ff = 512usize;
        let tile_b = 16usize;
        let tile_inter = 16usize;

        let s = |v: usize| SymTileDim::Static(v);

        // Old working convention (commit 2f52874): last-2 dims are [K, M/N]
        // x:      [1, b/tile_b, d_ff/tile_inter, 1, d, tile_b]  → crop → [d, tile_b]
        // W_gate: [1, b/tile_b, d_ff/tile_inter, 1, d, tile_inter] → crop → [d, tile_inter]
        // matmul: [1, b/tile_b, d_ff/tile_inter, 1, tile_inter, tile_b] → crop → [tile_inter, tile_b]
        // accum:  [1, b/tile_b, d_ff/tile_inter, tile_inter, tile_b] → crop → [tile_inter, tile_b]

        // --- Load x ---
        let in_x = ChannelID::new();
        let out_x = ChannelID::new();
        let load_x = AddressReader::new_with_tile_size(
            out_x, 0,
            [s(d), s(tile_b)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            false,
            Scalar::FP32(0.0),
        );

        // --- Broadcast x ---
        let bc_out_gate = ChannelID::new();
        let bc_out_up = ChannelID::new();
        let broadcast_x = Broadcast::new_with_tile_size(
            out_x,
            vec![bc_out_gate, bc_out_up],
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_inter), s(1), s(d), s(tile_b)]),
        );

        // --- Load W_gate ---
        let in_wg = ChannelID::new();
        let out_wg = ChannelID::new();
        let load_w_gate = AddressReader::new_with_tile_size(
            out_wg, 1,
            [s(d), s(tile_inter)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            true,
            Scalar::FP32(0.0),
        );

        // --- Load W_up ---
        let in_wu = ChannelID::new();
        let out_wu = ChannelID::new();
        let load_w_up = AddressReader::new_with_tile_size(
            out_wu, 2,
            [s(d), s(tile_inter)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            vec![s(1), s(b / tile_b), s(d_ff / tile_inter), s(1)],
            true,
            Scalar::FP32(0.0),
        );

        // --- Gate matmul: x @ W_gate^T ---
        let gate_matmul_out = ChannelID::new();
        let gate_matmul = Map::new_with_tile_size(
            vec![bc_out_gate, out_wg],
            gate_matmul_out,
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
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_inter), s(1), s(tile_inter), s(tile_b)]),
        );
        let gate_accum_out = ChannelID::new();
        let gate_accum = Accum::new_with_tile_size(
            vec![gate_matmul_out],
            gate_accum_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            1,
            Scalar::FP32(0.0),
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_inter), s(tile_inter), s(tile_b)]),
        );

        // --- Up matmul: x @ W_up^T ---
        let up_matmul_out = ChannelID::new();
        let up_matmul = Map::new_with_tile_size(
            vec![bc_out_up, out_wu],
            up_matmul_out,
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
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_inter), s(1), s(tile_inter), s(tile_b)]),
        );
        let up_accum_out = ChannelID::new();
        let up_accum = Accum::new_with_tile_size(
            vec![up_matmul_out],
            up_accum_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            1,
            Scalar::FP32(0.0),
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_inter), s(tile_inter), s(tile_b)]),
        );

        // --- SiLU on gate path ---
        let silu_out = ChannelID::new();
        let silu = Map::new_with_tile_size(
            vec![gate_accum_out],
            silu_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Silu(BaseOp::Variable(0, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 1,
                n_outputs: 1,
            },
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_inter), s(1), s(tile_inter), s(tile_b)]),
        );

        // --- Element-wise multiply: SiLU(gate) * up ---
        let mul_out = ChannelID::new();
        let mul = Map::new_with_tile_size(
            vec![silu_out, up_accum_out],
            mul_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_inter), s(1), s(tile_inter), s(tile_b)]),
        );

        // --- Promote for down projection ---
        let promote_out = ChannelID::new();
        let promote = Promote::new_with_tile_size(
            mul_out,
            promote_out,
            1,
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(1), s(d_ff / tile_inter), s(tile_inter), s(tile_b)]),
        );

        // --- Load W_down ---
        let in_wd = ChannelID::new();
        let out_wd = ChannelID::new();
        let load_w_down = AddressReader::new_with_tile_size(
            out_wd, 3,
            [s(d), s(tile_inter)],
            vec![s(1), s(b / tile_b), s(1), s(d_ff / tile_inter)],
            vec![s(1), s(b / tile_b), s(1), s(d_ff / tile_inter)],
            vec![s(1), s(b / tile_b), s(1), s(d_ff / tile_inter)],
            true,
            Scalar::FP32(0.0),
        );

        // --- Down matmul: W_down @ promote^T (W_down as input[0] to match old convention) ---
        let down_matmul_out = ChannelID::new();
        let down_matmul = Map::new_with_tile_size(
            vec![out_wd, promote_out],
            down_matmul_out,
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
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(1), s(d_ff / tile_inter), s(d), s(tile_b)]),
        );
        let down_accum_out = ChannelID::new();
        let down_accum = Accum::new_with_tile_size(
            vec![down_matmul_out],
            down_accum_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
            1,
            Scalar::FP32(0.0),
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(1), s(d), s(tile_b)]),
        );

        // --- Store output ---
        let out_final = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            down_accum_out,
            4,
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(1), s(d), s(tile_b)]),
            vec![s(1), s(b / tile_b), s(1)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(load_x),
            Box::new(broadcast_x),
            Box::new(load_w_gate),
            Box::new(load_w_up),
            Box::new(gate_matmul),
            Box::new(gate_accum),
            Box::new(up_matmul),
            Box::new(up_accum),
            Box::new(silu),
            Box::new(mul),
            Box::new(promote),
            Box::new(load_w_down),
            Box::new(down_matmul),
            Box::new(down_accum),
            Box::new(writer),
        ];

        // Downtile
        let mut nodes = Downtiler::downtile(nodes, hardware_tile_size, par_factor);

        // Cleanup passes
        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        // Write pre-packing DOT
        {
            use crate::compiler::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(
                &nodes,
                None,
                &format!("{}.dot", output_name),
                false,
            );
        }

        // Packing
        let (nodes, packed_groups) =
            run_packing(nodes);

        // Write packing DOT + summary
        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        // Placement + Bluespec codegen
        let placement = run_placement(output_name, &nodes, &packed_groups);
        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

        println!("SwiGLU par1 compiled successfully!");
        println!("DOT graph: {}.dot", output_name);
        println!("Packing DOT: {}_packing.dot", output_name);
        println!("BSV output: {}/PackedConfigs.bsv", output_name);
    }

    #[test]
    fn compile_dynamic_par_gemm() {
        // cargo test --package hwsim --lib -- simple_step_perf_parser::test::compile_dynamic_par_gemm --exact --show-output
        use dam::channel::ChannelID;
        use crate::compiler::{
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
                out_a, 0,
                [SymTileDim::Static(32), SymTileDim::Static(16)],
                vec![SymTileDim::Static(2)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(2)],
                false, Scalar::FP32(0.0),
            );
            let in_b = ChannelID::new();
            let out_b = ChannelID::new();
            let b = AddressReader::new_with_tile_size(
                out_b, 1,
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
                out_c, 2,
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
                return (out, vec![Box::new(Deparallelize::new(vec![sources[0], sources[1]], out))]);
            }
            let even: Vec<ChannelID> = sources.iter().step_by(2).copied().collect();
            let odd: Vec<ChannelID> = sources.iter().skip(1).step_by(2).copied().collect();
            let (lo_merged, lo_nodes) = build_merge_tree(&even);
            let (hi_merged, hi_nodes) = build_merge_tree(&odd);
            let out = ChannelID::new();
            let mut nodes = lo_nodes;
            nodes.extend(hi_nodes);
            nodes.push(Box::new(Deparallelize::new(vec![lo_merged, hi_merged], out)));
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
            ar_a_out, 0,
            [SymTileDim::Static(16), SymTileDim::Static(16)],
            vec![SymTileDim::Static(64)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(64)],
            false, Scalar::FP32(0.0),
        );

        let ar_b_in = ChannelID::new();
        let ar_b_out = ChannelID::new();
        let ar_b = AddressReader::new_with_tile_size(
            ar_b_out, 1,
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
            c_out, 2,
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
            use crate::compiler::dot::graph_dot::DotGenerator;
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


    // intensity_dispatch_gemm and fusion_dispatch_gemm tests moved to src/dispatch_graphs.rs

    #[test]
    fn compile_flexible_downtiler_pass() {
        use dam::channel::ChannelID;
        use crate::compiler::{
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
            ar_a_out, 0,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(64)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(64)],
            false, Scalar::FP32(0.0),
        );

        let ar_b_in = ChannelID::new();
        let ar_b_out = ChannelID::new();
        let ar_b = AddressReader::new_with_tile_size(
            ar_b_out, 1,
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
            out_c, 2,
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
        use crate::compiler::passes::{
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
            run_packing(nodes);

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        let placement = run_placement(output_name, &nodes, &packed_groups);
        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

        println!("Flexible downtiler GEMM compiled successfully!");
        println!("BSV output: {}/PackedConfigs.bsv", output_name);
    }

    fn parse_and_compile(file_name: &str) {
        let hardware_tile_size = 16;
        println!("Testing simple parser with {}...", file_name);

        // 1. Load, parse, downtile, and run cleanup passes
        let nodes = prepare_graph_for_packing(file_name);

        // 2. Write pre-packing DOT graph
        {
            use crate::compiler::dot::graph_dot::DotGenerator;
            DotGenerator::write_dot_graph(&nodes, None, &format!("{}_after_contract_experts.dot", file_name), false);
        }

        // 3. Run packing (intermediate result available here)
        let (nodes, packed_groups) =
            run_packing(nodes);

        // 4. Write packing visualizations
        write_packing_dot(file_name, &nodes, &packed_groups);
        write_packing_summary(file_name, &packed_groups);

        // 5. Run CGRA placement
        let placement = run_placement(file_name, &nodes, &packed_groups);

        // 6. Generate templates + Bluespec codegen
        run_bluespec_codegen(file_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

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
            use crate::compiler::dot::graph_dot::DotGenerator;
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
            use crate::compiler::dot::graph_dot::DotGenerator;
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

    #[test]
    fn linear_load_shape_override_roundtrip_op_id_zero() {
        use step_perf_ir_proto::operation::OpType;

        let mut g = super::decode_program_graph("examples/attention_layernorm.pb");
        let ar = g
            .operators
            .iter()
            .find(|op| op.id == 0)
            .expect("examples/attention_layernorm.pb should have op id 0");
        assert!(
            matches!(ar.op_type, Some(OpType::LinearOffChipLoad(_))),
            "op id 0 should be LinearOffChipLoad in this example"
        );
        let tensor_shape = match &ar.op_type {
            Some(OpType::LinearOffChipLoad(l)) => l.tensor_shape_tiled.clone(),
            _ => unreachable!(),
        };
        let out_shape = match &ar.op_type {
            Some(OpType::LinearOffChipLoad(l)) => l.out_shape_tiled.clone(),
            _ => unreachable!(),
        };

        super::apply_linear_load_shape_override(
            &mut g,
            &LinearLoadShapeOverride {
                op_id: 0,
                tensor_shape_tiled: tensor_shape.clone(),
                out_shape_tiled: out_shape.clone(),
                tensor_ragged: vec![],
            },
        )
        .expect("override with identical shapes should succeed");

        let load2 = g
            .operators
            .iter()
            .find(|op| op.id == 0)
            .and_then(|op| match &op.op_type {
                Some(OpType::LinearOffChipLoad(l)) => Some(l),
                _ => None,
            })
            .expect("reload op 0");
        assert_eq!(load2.tensor_shape_tiled, tensor_shape);
        assert_eq!(load2.out_shape_tiled, out_shape);
        assert_eq!(load2.stride, super::row_major_stride_tiled(&tensor_shape));

        assert!(super::apply_linear_load_shape_override(
            &mut g,
            &LinearLoadShapeOverride {
                op_id: u32::MAX,
                tensor_shape_tiled: tensor_shape.clone(),
                out_shape_tiled: out_shape.clone(),
                tensor_ragged: vec![],
            },
        )
        .is_err());
    }

    #[test]
    fn linear_load_shape_override_roundtrip_op_id_25() {
        use step_perf_ir_proto::operation::OpType;

        let mut g = super::decode_program_graph("examples/attention_layernorm.pb");
        let ar = g
            .operators
            .iter()
            .find(|op| op.id == 25)
            .expect("examples/attention_layernorm.pb should have op id 25");
        assert!(
            matches!(ar.op_type, Some(OpType::LinearOffChipLoad(_))),
            "op id 25 should be LinearOffChipLoad in this example"
        );
        let tensor_shape = match &ar.op_type {
            Some(OpType::LinearOffChipLoad(l)) => l.tensor_shape_tiled.clone(),
            _ => unreachable!(),
        };
        let out_shape = match &ar.op_type {
            Some(OpType::LinearOffChipLoad(l)) => l.out_shape_tiled.clone(),
            _ => unreachable!(),
        };

        super::apply_linear_load_shape_override(
            &mut g,
            &LinearLoadShapeOverride {
                op_id: 25,
                tensor_shape_tiled: tensor_shape.clone(),
                out_shape_tiled: out_shape.clone(),
                tensor_ragged: vec![],
            },
        )
        .expect("override with identical shapes should succeed");

        let load2 = g
            .operators
            .iter()
            .find(|op| op.id == 25)
            .and_then(|op| match &op.op_type {
                Some(OpType::LinearOffChipLoad(l)) => Some(l),
                _ => None,
            })
            .expect("reload op 25");
        assert_eq!(load2.tensor_shape_tiled, tensor_shape);
        assert_eq!(load2.out_shape_tiled, out_shape);
        assert_eq!(load2.stride, super::row_major_stride_tiled(&tensor_shape));
    }

    #[test]
    fn linear_load_shape_overrides_apply_op_0_and_25_together() {
        use step_perf_ir_proto::operation::OpType;

        let mut g = super::decode_program_graph("examples/attention_layernorm.pb");
        let mut overrides: Vec<LinearLoadShapeOverride> = Vec::new();
        for id in [0u32, 25] {
            let op = g
                .operators
                .iter()
                .find(|o| o.id == id)
                .unwrap_or_else(|| panic!("missing op id {id}"));
            let (ts, os) = match &op.op_type {
                Some(OpType::LinearOffChipLoad(l)) => {
                    (l.tensor_shape_tiled.clone(), l.out_shape_tiled.clone())
                }
                _ => panic!("op id {id} should be LinearOffChipLoad"),
            };
            overrides.push(LinearLoadShapeOverride {
                op_id: id,
                tensor_shape_tiled: ts,
                out_shape_tiled: os,
                tensor_ragged: vec![],
            });
        }
        super::apply_linear_load_shape_overrides(&mut g, &overrides).expect("both overrides");

        for o in &overrides {
            let l = g
                .operators
                .iter()
                .find(|op| op.id == o.op_id)
                .and_then(|op| match &op.op_type {
                    Some(OpType::LinearOffChipLoad(l)) => Some(l),
                    _ => None,
                })
                .unwrap();
            assert_eq!(l.tensor_shape_tiled, o.tensor_shape_tiled);
            assert_eq!(l.out_shape_tiled, o.out_shape_tiled);
        }
    }

    #[test]
    fn linear_load_shape_override_propagates_to_address_reader() {
        use crate::compiler::graph::nodes::AddressReader;
        use crate::compiler::graph::tile::SymTileDim;
        use step_perf_ir_proto::operation::OpType;

        const X_LOAD_OP_ID: u32 = 0;

        let path = "examples/attention_layernorm.pb";
        let g = super::decode_program_graph(path);
        let op = g
            .operators
            .iter()
            .find(|op| op.id == X_LOAD_OP_ID)
            .expect("op id 0");
        assert!(
            matches!(op.op_type, Some(OpType::LinearOffChipLoad(_))),
            "op id 0 should be LinearOffChipLoad"
        );
        let (mut tensor_shape, out_shape) = match &op.op_type {
            Some(OpType::LinearOffChipLoad(l)) => {
                (l.tensor_shape_tiled.clone(), l.out_shape_tiled.clone())
            }
            _ => unreachable!(),
        };
        assert!(
            !tensor_shape.is_empty(),
            "need at least one tiled dim to tweak"
        );
        tensor_shape[0] = tensor_shape[0].wrapping_add(1);

        let nodes = load_graph_before_downtile_with_options(
            path,
            GraphLoadOptions {
                linear_load_shape_overrides: vec![LinearLoadShapeOverride {
                    op_id: X_LOAD_OP_ID,
                    tensor_shape_tiled: tensor_shape.clone(),
                    out_shape_tiled: out_shape.clone(),
                    tensor_ragged: vec![],
                }],
            },
        );

        let ar = nodes
            .iter()
            .find_map(|n| {
                n.as_any()
                    .downcast_ref::<AddressReader>()
                    .filter(|ar| ar.file_path_id == X_LOAD_OP_ID as usize)
            })
            .expect("AddressReader for overridden op id");

        let got: Vec<u32> = ar
            .tensor_shape_tiled
            .iter()
            .map(|d| match d {
                SymTileDim::Static(x) => *x as u32,
                SymTileDim::Dynamic(_) => panic!("expected static SymTileDim in test"),
            })
            .collect();
        assert_eq!(got, tensor_shape);
    }

    #[test]
    fn linear_load_tensor_ragged_sets_flag_on_marked_axes() {
        use crate::compiler::graph::nodes::AddressReader;
        use step_perf_ir_proto::operation::OpType;

        let path = "examples/attention_layernorm.pb";
        let g = super::decode_program_graph(path);
        let op = g.operators.iter().find(|o| o.id == 0).expect("op 0");
        let (ts, os) = match &op.op_type {
            Some(OpType::LinearOffChipLoad(l)) => {
                (l.tensor_shape_tiled.clone(), l.out_shape_tiled.clone())
            }
            _ => unreachable!(),
        };
        assert!(
            os.len() >= 2,
            "example graph should have at least 2 out dims for op 0"
        );
        let mut tensor_ragged = vec![false; os.len()];
        tensor_ragged[0] = true;

        let nodes = load_graph_before_downtile_with_options(
            path,
            GraphLoadOptions {
                linear_load_shape_overrides: vec![LinearLoadShapeOverride {
                    op_id: 0,
                    tensor_shape_tiled: ts,
                    out_shape_tiled: os,
                    tensor_ragged,
                }],
            },
        );

        let ar = nodes
            .iter()
            .find_map(|n| {
                n.as_any()
                    .downcast_ref::<AddressReader>()
                    .filter(|ar| ar.file_path_id == 0)
            })
            .expect("AddressReader op 0");
        assert!(ar.ragged[0], "axis 0 should be ragged");
        assert!(!ar.ragged[1], "axis 1 should not be ragged");
        assert!(!ar.ragged[2], "axis 2 should not be ragged");
    }

    /// A `Streamify` whose declared `repeat_factor` is `[1]` must still lower
    /// to a `RepeatStatic` on the token loop.
    ///
    /// `step_py`'s `Streamify` shape is
    /// `in_stream.shape + tuple(repeat_factor) + buffer_shape`, so a
    /// `repeat_factor` entry of `1` is a *degenerate* stream level, not an
    /// absent one -- and that level is load-bearing: the token-loop replay is
    /// what promotes each chunk boundary's stop token by one, which is what
    /// downstream `trigger_rank`/`rank` thresholds are written against.
    /// Optimising the `count == 1` node away (as this used to) silently built a
    /// stream one level too shallow and deadlocked
    /// `full_decoder_flashattn` / `full_decoder_tile_d_512`'s q/k-gen matmuls,
    /// whose weight `AddressReaderRef` then pulsed once instead of once per
    /// row-block of x. An *absent* `repeat_factor` (`[]`) still means "no
    /// replay axis" and still lowers to a bare `Streamify`.
    #[test]
    fn streamify_repeat_factor_one_still_emits_a_repeat_static() {
        use step_perf_ir_proto::{
            f32,
            operation::OpType,
            {DataType, Operation, F32},
        };

        let dtype = || {
            Some(DataType {
                r#type: Some(step_perf_ir_proto::data_type::Type::F32(F32 {
                    row_size: Some(f32::RowSize::RowStatic(16)),
                    col_size: Some(f32::ColSize::ColStatic(16)),
                })),
            })
        };
        let op = |id: u32, name: &str, op_type: OpType| Operation {
            id,
            op_type: Some(op_type),
            out_stream_shape: vec![],
            group_id: 0,
            name: name.to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };

        // load -> Bufferize(rank 1) -> Streamify(repeat_factor) -> store.
        // The store keeps the chain off the parser's dead-producer sweep.
        let build = |repeat_factor: Vec<u32>| {
            ProgramGraph {
                name: "streamify_repeat_factor".to_string(),
                phases: vec![],
                operators: vec![
                    op(
                        0,
                        "load",
                        OpType::LinearOffChipLoad(step_perf_ir_proto::LinearOffChipLoad {
                            tensor_shape_tiled: vec![2],
                            stride: vec![1],
                            out_shape_tiled: vec![2],
                            npy_path: None,
                            tile_row: 16,
                            tile_col: 16,
                            n_byte: 4,
                            dtype: dtype(),
                            par_dispatch: 1,
                            transposed: false,
                        }),
                    ),
                    op(
                        1,
                        "bufferize",
                        OpType::Bufferize(step_perf_ir_proto::Bufferize {
                            input_id: 0,
                            stream_idx: Some(0),
                            rank: 1,
                            dtype: dtype(),
                            passthrough: None,
                        }),
                    ),
                    op(
                        2,
                        "streamify",
                        OpType::Streamify(step_perf_ir_proto::Streamify {
                            input_id: 1,
                            stream_idx: Some(0),
                            repeat_factor,
                            rank: 1,
                            dtype: dtype(),
                        }),
                    ),
                    op(
                        3,
                        "store",
                        OpType::OffChipStore(step_perf_ir_proto::OffChipStore {
                            input_id: 2,
                            stream_idx: Some(0),
                            tensor_shape_tiled: vec![2],
                            store_path: None,
                            tile_row: 16,
                            tile_col: 16,
                            dtype: dtype(),
                            par_dispatch: 1,
                        }),
                    ),
                ],
            }
        };

        let repeats = |nodes: &[Box<dyn Node>]| -> Vec<usize> {
            nodes
                .iter()
                .filter_map(|n| n.as_any().downcast_ref::<RepeatStatic>().map(|r| r.count))
                .collect()
        };

        // The regression: a declared extent-1 replay axis keeps its node...
        let nodes = parse_to_nodes_graph(&build(vec![1]));
        assert_eq!(
            repeats(&nodes),
            vec![1],
            "Streamify with repeat_factor=[1] must still lower to RepeatStatic(1)"
        );
        let streamify = nodes
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<Streamify>())
            .expect("a Streamify node");
        let repeat = nodes
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<RepeatStatic>())
            .expect("a RepeatStatic node");
        assert_eq!(
            repeat.output,
            streamify.get_inputs()[0],
            "the RepeatStatic must be spliced between the Bufferize and the Streamify"
        );

        // ...and an extent > 1 one behaves as it always did.
        assert_eq!(repeats(&parse_to_nodes_graph(&build(vec![4]))), vec![4]);

        // An absent repeat_factor still means "no replay axis" at all.
        assert!(
            repeats(&parse_to_nodes_graph(&build(vec![]))).is_empty(),
            "Streamify with no repeat_factor must not gain a RepeatStatic"
        );
    }

    /// GH#3 [T5]: the `Scan` index port is OPT-IN at the proto level.
    ///
    /// Scan outputs are addressed by the consumer's `stream_idx`, so a graph
    /// opts in just by reading `(scan_op, 2)` -- no new proto field. The
    /// parser creates the channel unconditionally (the two channel maps
    /// rendezvous in parse order) and then prunes it when nothing consumed
    /// it. This pins BOTH directions, because only the negative one protects
    /// against silently claiming a second output lane on every Scan in every
    /// graph, and NUM_PORTS is 4.
    #[test]
    fn scan_index_port_is_opt_in_at_the_proto_level() {
        use step_perf_ir_proto::{
            f32,
            elemto_elem_func::ElemElemFn,
            init_func::InitFn,
            operation::OpType,
            {DataType, Operation, F32},
        };
        use crate::compiler::graph::nodes::Scan;

        let dtype = || {
            Some(DataType {
                r#type: Some(step_perf_ir_proto::data_type::Type::F32(F32 {
                    row_size: Some(f32::RowSize::RowStatic(16)),
                    col_size: Some(f32::ColSize::ColStatic(16)),
                })),
            })
        };
        let op = |id: u32, name: &str, op_type: OpType| Operation {
            id,
            op_type: Some(op_type),
            out_stream_shape: vec![],
            group_id: 0,
            name: name.to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };
        let load = |id: u32, name: &str| {
            op(id, name, OpType::LinearOffChipLoad(step_perf_ir_proto::LinearOffChipLoad {
                tensor_shape_tiled: vec![4],
                stride: vec![1],
                out_shape_tiled: vec![4],
                npy_path: None,
                tile_row: 16,
                tile_col: 16,
                n_byte: 4,
                dtype: dtype(),
                par_dispatch: 1,
                transposed: false,
            }))
        };
        let store = |id: u32, name: &str, input_id: u32, stream_idx: u32| {
            op(id, name, OpType::OffChipStore(step_perf_ir_proto::OffChipStore {
                input_id,
                stream_idx: Some(stream_idx),
                tensor_shape_tiled: vec![4],
                store_path: None,
                tile_row: 16,
                tile_col: 16,
                dtype: dtype(),
                par_dispatch: 1,
            }))
        };

        // load(0) -> Scan(2) -> store(3);  ctr from load(1).
        // `with_index_consumer` adds a second store reading stream 2.
        let build = |with_index_consumer: bool| {
            let mut operators = vec![
                load(0, "input1"),
                load(1, "ctr"),
                op(2, "scan", OpType::Scan(step_perf_ir_proto::Scan {
                    input_id1: 0,
                    stream_idx1: Some(0),
                    input_id2: None,
                    stream_idx2: None,
                    ctr_id: 1,
                    ctr_stream_idx: Some(0),
                    func1: Some(step_perf_ir_proto::ElemtoElemFunc {
                        elem_elem_fn: Some(ElemElemFn::Add(step_perf_ir_proto::Add {})),
                    }),
                    func2: None,
                    init_func: Some(step_perf_ir_proto::InitFunc {
                        init_fn: Some(InitFn::Zero(step_perf_ir_proto::Zero {})),
                    }),
                    inclusive: false,
                    dtype_a: dtype(),
                    dtype_b: dtype(),
                    tile_row: 16,
                    tile_col: 16,
                    compute_bw: 1,
                    write_back_mu: false,
                    chunk_factor: None,
                    feedback_buffer: None,
                })),
                store(3, "store_next", 2, 0),
            ];
            if with_index_consumer {
                operators.push(store(4, "store_index", 2, 2));
            }
            ProgramGraph {
                name: "scan_index_opt_in".to_string(),
                phases: vec![],
                operators,
            }
        };

        let scan_of = |nodes: &[Box<dyn Node>]| -> Option<Option<crate::compiler::graph::nodes::EdgeID>> {
            nodes.iter().find_map(|n| n.as_any().downcast_ref::<Scan>()).map(|s| s.output_index)
        };

        // Nobody reads stream 2 -> the port must be pruned back off.
        let mut seeded = build(false);
        if let Some(OpType::Scan(scan)) = seeded.operators[2].op_type.as_mut() {
            scan.init_func = Some(step_perf_ir_proto::InitFunc {
                init_fn: Some(InitFn::Constant(step_perf_ir_proto::Constant { value: -1000.0 })),
            });
        }
        let seeded_nodes = parse_to_nodes_graph(&seeded);
        let seeded_scan = seeded_nodes.iter().find_map(|n| n.as_any().downcast_ref::<Scan>()).unwrap();
        assert!(matches!(seeded_scan.loop_init.as_ref().unwrap().value, Scalar::FP32(v) if v == -1000.0));

        let without = parse_to_nodes_graph(&build(false));
        assert_eq!(
            scan_of(&without),
            Some(None),
            "a Scan whose index stream nothing consumes must end up with \
             output_index = None, or every Scan in every graph silently \
             claims a second output lane"
        );

        // A consumer on stream 2 -> the port survives.
        let with = parse_to_nodes_graph(&build(true));
        let ix = scan_of(&with).expect("a Scan node");
        assert!(
            ix.is_some(),
            "a Scan whose stream 2 IS consumed must keep output_index"
        );
        // ...and it must be the edge the consumer actually reads.
        let consumed: std::collections::HashSet<_> =
            with.iter().flat_map(|n| n.get_inputs()).collect();
        assert!(
            consumed.contains(&ix.unwrap()),
            "the surviving index edge must be the one the consumer reads"
        );
    }

    #[test]
    fn parallelize_flattens_without_implicit_promote_outer() {
        use step_perf_ir_proto::{operation::OpType, DataType, F32, f32, Operation};
        use crate::compiler::graph::nodes::StepParallelize;
        let dtype = Some(DataType { r#type: Some(step_perf_ir_proto::data_type::Type::F32(F32 {
            row_size: Some(f32::RowSize::RowStatic(16)),
            col_size: Some(f32::ColSize::ColStatic(16)),
        })) });
        let mut operators = vec![
            Operation { id: 0, parallel_factor: 1,
                op_type: Some(OpType::MetadataGen(step_perf_ir_proto::MetadataGen {
                    tensor_shape_tiled: vec![8], dtype: dtype.clone(), npy_path: "unused.npy".into(),
                })), ..Default::default() },
            Operation { id: 1, parallel_factor: 1,
                op_type: Some(OpType::Parallelize(step_perf_ir_proto::Parallelize {
                    input_id: 0, input_stream_idx: Some(0), parallelize_rank: 0,
                    num_consumers: 4, switch_cycles: vec![1;4], input_dtype: dtype.clone(),
                    ..Default::default()
                })), ..Default::default() },
        ];
        for lane in 0..4 {
            operators.push(Operation { id: lane+2, parallel_factor: 1,
                op_type: Some(OpType::OffChipStore(step_perf_ir_proto::OffChipStore {
                    input_id: 1, stream_idx: Some(lane), tensor_shape_tiled: vec![2],
                    tile_row: 16, tile_col: 16, dtype: dtype.clone(), par_dispatch: 1, store_path: None,
                })), ..Default::default() });
        }
        let graph = ProgramGraph { name: "parallelize_boundary".into(), phases: vec![], operators };
        let nodes = parse_to_nodes_graph(&graph);
        let split = nodes.iter().find_map(|n| n.as_any().downcast_ref::<StepParallelize>()).unwrap();
        let clip = nodes.iter().find_map(|n| n.as_any().downcast_ref::<Flatten>());
        assert!(clip.is_some(), "frontend split must remove the old global outer closure");
        let clip = clip.unwrap();
        assert_eq!(clip.ranks, vec![1]);
        assert_eq!(split.input, clip.output);
        assert!(!nodes.iter().any(|n| n.as_any().is::<PromoteOuter>()),
            "Parallelize must not synthesize per-lane outer restoration");
        for output in &split.outputs {
            assert!(nodes.iter().filter_map(|n| n.as_any().downcast_ref::<AddressWriter>())
                .any(|w| w.get_inputs() == vec![*output]));
        }
        // Explicit user-authored PromoteOuter remains supported.
        let mut explicit = graph.clone();
        explicit.operators.insert(2, Operation { id: 100, parallel_factor: 1,
            op_type: Some(OpType::PromoteOuter(step_perf_ir_proto::PromoteOuter {
                input_id: 1, stream_idx: Some(0), dtype: dtype.clone(),
                ..Default::default()
            })), ..Default::default() });
        if let Some(OpType::OffChipStore(store)) = explicit.operators[3].op_type.as_mut() {
            store.input_id = 100;
            store.stream_idx = Some(0);
        }
        let explicit = parse_to_nodes_graph(&explicit);
        assert_eq!(explicit.iter().filter(|n| n.as_any().is::<PromoteOuter>()).count(), 1);
        // Do not change the legacy Ref path as a side effect of fixing data.
        let mut refs = graph.clone();
        if let Some(OpType::Parallelize(p)) = refs.operators[1].op_type.as_mut() {
            p.input_dtype = Some(DataType { r#type: Some(step_perf_ir_proto::data_type::Type::Buffer(
                step_perf_ir_proto::Buffer { r#type: Some(step_perf_ir_proto::buffer::Type::F32(F32 {
                    row_size: Some(f32::RowSize::RowStatic(16)),
                    col_size: Some(f32::ColSize::ColStatic(16)),
                })) }
            )) });
        }
        let refs = parse_to_nodes_graph(&refs);
        assert_eq!(refs.iter().filter(|n| n.as_any().is::<StepParallelize>()).count(), 1);
        assert!(!refs.iter().any(|n| n.as_any().is::<Flatten>() || n.as_any().is::<PromoteOuter>()));
    }

    #[test]
    fn static_reassemble_restores_merged_stream_boundary() {
        use step_perf_ir_proto::{operation::OpType, DataType, F32, f32, Operation};
        let dtype = Some(DataType { r#type: Some(step_perf_ir_proto::data_type::Type::F32(F32 {
            row_size: Some(f32::RowSize::RowStatic(1)),
            col_size: Some(f32::ColSize::ColStatic(64)),
        })) });
        let source = |id| Operation { id, parallel_factor: 1,
            op_type: Some(OpType::MetadataGen(step_perf_ir_proto::MetadataGen {
                tensor_shape_tiled: vec![2], dtype: dtype.clone(), npy_path: "unused.npy".into(),
            })), ..Default::default() };
        let graph = ProgramGraph { name: "reassemble_boundary".into(), phases: vec![], operators: vec![
            source(0), source(1),
            Operation { id: 2, parallel_factor: 1,
                out_stream_shape: vec![DimShape { r#type: Some(step_perf_ir_proto::dim_shape::Type::Static(4)) }],
                op_type: Some(OpType::StaticReassemble(step_perf_ir_proto::StaticReassemble {
                    input_id_list: vec![0, 1], input_stream_idx_list: vec![0, 0],
                    merge_rank: 0, switch_cycles: vec![1, 1], input_dtype: dtype.clone(),
                    write_back_mu: false,
                })), ..Default::default() },
            Operation { id: 3, parallel_factor: 1,
                op_type: Some(OpType::OffChipStore(step_perf_ir_proto::OffChipStore {
                    input_id: 2, stream_idx: Some(0), tensor_shape_tiled: vec![4],
                    tile_row: 1, tile_col: 64, dtype, par_dispatch: 1, store_path: None,
                })), ..Default::default() },
        ] };
        let nodes = parse_to_nodes_graph(&graph);
        let merge = nodes.iter().find_map(|n| n.as_any().downcast_ref::<StepDeparallelize>()).unwrap();
        let outer = nodes.iter().find_map(|n| n.as_any().downcast_ref::<PromoteOuter>()).unwrap();
        let writer = nodes.iter().find_map(|n| n.as_any().downcast_ref::<AddressWriter>()).unwrap();
        assert_eq!(merge.get_tile_size(), Some([SymTileDim::Static(1), SymTileDim::Static(64)]));
        assert_eq!(outer.get_tile_size(), merge.get_tile_size());
        assert_eq!(merge.rank, 0); // clipping semantics stay unchanged
        assert_eq!(outer.get_inputs(), merge.get_outputs());
        assert_eq!(writer.get_inputs(), outer.get_outputs());
        assert_eq!(outer.get_meta().out_shape, Some(vec![SymTileDim::Static(4)]));
    }

    #[test]
    fn linear_reader_matches_native_boundary() {
        use step_perf_ir_proto::{operation::OpType, DataType, F32, f32, Operation};
        let dtype = Some(DataType { r#type: Some(step_perf_ir_proto::data_type::Type::F32(F32 {
            row_size: Some(f32::RowSize::RowStatic(16)),
            col_size: Some(f32::ColSize::ColStatic(16)),
        })) });
        // Address geometry follows the native five-axis walk. A separately
        // declared singleton invocation must not be inserted into that walk;
        // BSV emission restores the declared boundary once after axis alignment.
        for with_invocation in [false, true] {
            let mut shape = vec![16, 1, 1, 1, 1];
            if with_invocation { shape.insert(0, 1); }
            let graph = ProgramGraph { name: "linear_invocation".into(), phases: vec![], operators: vec![
                Operation { id: 0, parallel_factor: 1,
                    out_stream_shape: shape.iter().map(|&d| DimShape {
                        r#type: Some(step_perf_ir_proto::dim_shape::Type::Static(d)),
                    }).collect(),
                    op_type: Some(OpType::LinearOffChipLoad(step_perf_ir_proto::LinearOffChipLoad {
                        tensor_shape_tiled: vec![16, 1, 1, 1, 1],
                        out_shape_tiled: vec![16, 1, 1, 1, 1],
                        stride: vec![1, 1, 1, 16, 1], tile_row: 16, tile_col: 16,
                        dtype: dtype.clone(), ..Default::default()
                    })), ..Default::default() },
                Operation { id: 1, parallel_factor: 1,
                    op_type: Some(OpType::OffChipStore(step_perf_ir_proto::OffChipStore {
                        input_id: 0, stream_idx: Some(0), tensor_shape_tiled: shape.clone(),
                        tile_row: 16, tile_col: 16, dtype: dtype.clone(), par_dispatch: 1, store_path: None,
                    })), ..Default::default() },
            ] };
            let nodes = parse_to_nodes_graph(&graph);
            let reader = nodes.iter().find_map(|n| n.as_any().downcast_ref::<AddressReader>()).unwrap();
            let expected = vec![SymTileDim::Static(16), SymTileDim::Static(1),
                SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1)];
            assert_eq!(reader.out_shape_tiled, expected);
            assert_eq!(reader.tensor_shape_tiled, expected);
            assert_eq!(reader.stride_tiled.len(), expected.len());
            assert_eq!(reader.stride_tiled, vec![SymTileDim::Static(1), SymTileDim::Static(1),
                SymTileDim::Static(1), SymTileDim::Static(16), SymTileDim::Static(1)]);
        }
    }

    #[test]
    fn unified_reader_keeps_source_invocation_axis() {
        use step_perf_ir_proto::{operation::OpType, DataType, F32, f32, Operation};
        let dtype = Some(DataType { r#type: Some(step_perf_ir_proto::data_type::Type::F32(F32 {
            row_size: Some(f32::RowSize::RowStatic(1)),
            col_size: Some(f32::ColSize::ColStatic(1)),
        })) });
        for is_meta in [false, true] {
            let source = if is_meta {
                OpType::MetadataGen(step_perf_ir_proto::MetadataGen {
                    tensor_shape_tiled: vec![2, 3], dtype: dtype.clone(), npy_path: "unused.npy".into(),
                })
            } else {
                OpType::SelectGen(step_perf_ir_proto::SelectGen {
                    tensor_shape_tiled: vec![2, 3], dtype: dtype.clone(), npy_path: "unused.npy".into(),
                    is_multihot: false,
                })
            };
            let graph = ProgramGraph { name: "reader_shape".into(), phases: vec![], operators: vec![
                Operation { id: 0, op_type: Some(source), parallel_factor: 1, ..Default::default() },
                Operation { id: 1, parallel_factor: 1,
                    op_type: Some(OpType::OffChipStore(step_perf_ir_proto::OffChipStore {
                        input_id: 0, stream_idx: Some(0), tensor_shape_tiled: vec![1, 2, 3],
                        tile_row: 1, tile_col: 1, dtype: dtype.clone(), par_dispatch: 1, store_path: None,
                    })), ..Default::default() },
            ] };
            let nodes = parse_to_nodes_graph(&graph);
            let reader = nodes.iter().find_map(|n| n.as_any().downcast_ref::<SelectGen>()).unwrap();
            assert_eq!(reader.is_meta, is_meta);
            assert_eq!(reader.tensor_shape_tiled, Some(vec![SymTileDim::Static(1), SymTileDim::Static(2), SymTileDim::Static(3)]));
        }
    }

    #[test]
    fn test_parse_filter_last_tile() {
        use step_perf_ir_proto::{
            operation::OpType,
            {Operation, DataType, F32, f32},
        };

        // Create a producer operation (SelectGen) with id 0
        let select_gen_op = step_perf_ir_proto::SelectGen {
            npy_path: "test.npy".to_string(),
            is_multihot: false,
            dtype: Some(DataType {
                r#type: Some(step_perf_ir_proto::data_type::Type::F32(
                    F32 {
                        row_size: Some(f32::RowSize::RowStatic(16)),
                        col_size: Some(f32::ColSize::ColStatic(16)),
                    },
                )),
            }),
            tensor_shape_tiled: vec![1],
        };

        let producer_operation = Operation {
            id: 0,
            op_type: Some(OpType::SelectGen(select_gen_op)),
            out_stream_shape: vec![],
            group_id: 0,
            name: "test_select_gen".to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };

        // Create FilterLastTile operation that consumes output of producer
        let filter_last_tile_op = step_perf_ir_proto::FilterLastTile {
            seq_len_id: 0,
            seq_len_stream_idx: Some(0),
        };

        let filter_operation = Operation {
            id: 1,
            op_type: Some(OpType::FilterLastTile(filter_last_tile_op)),
            out_stream_shape: vec![],
            group_id: 0,
            name: "test_filter_last_tile".to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };

        // Sink for FilterLastTile's output -- without a real consumer, the
        // parser's dead-producer elimination pass (unused-output nodes get
        // pruned to a fixed point, see `parse_to_nodes_graph_inner`) treats
        // FilterLastTile, and then SelectGen behind it, as dead and removes
        // both. Every real FilterLastTile use has a downstream consumer;
        // this sink just makes the synthetic test graph match that reality.
        let store_op = step_perf_ir_proto::OffChipStore {
            input_id: 1,
            stream_idx: Some(0),
            tensor_shape_tiled: vec![1],
            store_path: None,
            tile_row: 16,
            tile_col: 16,
            dtype: Some(DataType {
                r#type: Some(step_perf_ir_proto::data_type::Type::F32(F32 {
                    row_size: Some(f32::RowSize::RowStatic(16)),
                    col_size: Some(f32::ColSize::ColStatic(16)),
                })),
            }),
            par_dispatch: 1,
        };

        let store_operation = Operation {
            id: 2,
            op_type: Some(OpType::OffChipStore(store_op)),
            out_stream_shape: vec![],
            group_id: 0,
            name: "test_off_chip_store".to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };

        let program_graph = ProgramGraph {
            operators: vec![producer_operation, filter_operation, store_operation],
            name: "test_graph".to_string(),
            phases: vec![],
        };

        // Parse the graph
        let nodes = parse_to_nodes_graph(&program_graph);

        // Verify that a FilterLastTile node was created
        let filter_last_tile_node = nodes
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<FilterLastTile>())
            .expect("Should have created a FilterLastTile node");

        // Verify basic properties
        assert_eq!(nodes.len(), 3, "Should have exactly three nodes");
        assert!(filter_last_tile_node.tile_size.is_some(), "FilterLastTile should have tile_size set");
    }

    /// Real end-to-end proof that `step_py.ops.Scan` -- including its real
    /// per-invocation `ctr_max` trip-count port (see `Select.bsv`/
    /// `hwsim-df`'s `select.rs` module docs) -- works all the way from a
    /// genuine STeP program down to real BSV codegen, not just from a
    /// hand-built Rust IR graph. Fixture regenerated by
    /// `step_tl/tests/test_scan_dynamic_ctr_max.py` (see that file for the
    /// exact Python program: one `Scan` with a real `LinearOffChipLoad`
    /// `ctr` source and both output taps consumed by real `OffChipStore`
    /// sinks).
    #[test]
    fn parses_real_python_scan_program_to_bsv() {
        let path = "examples/scan_dynamic_ctr_max.pb";
        let nodes = load_graph_before_downtile(path);
        println!("Parsed {} top-level nodes", nodes.len());

        use crate::compiler::passes::downtiler::Downtiler;
        let downtiled = Downtiler::downtile_heterogeneous(nodes, 4);
        println!("Downtiled to {} nodes", downtiled.len());

        let select_count = downtiled.iter()
            .filter(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Select>().is_some())
            .count();
        assert_eq!(select_count, 1, "the real Python Scan program should lower into exactly one Select node");

        // Full "Python down to real BSV" proof: pack, place, and generate
        // real PackedConfigs.bsv from this Python-authored, proto-serialized
        // program -- not just a hand-built Rust IR graph.
        let (packed_nodes, packed_groups) = run_packing(downtiled);
        assert!(!packed_groups.is_empty(), "should pack into at least one group");

        std::env::set_var("HWSIM_ANNEAL_SECS", "2");
        let placement_result = run_placement("examples/python_scan_dynamic_ctr_max", &packed_nodes, &packed_groups);
        run_bluespec_codegen(
            "examples/python_scan_dynamic_ctr_max", 4, &packed_nodes, &packed_groups,
            Some(&placement_result.state.pos),
        );

        let generated = std::fs::read_to_string("examples/python_scan_dynamic_ctr_max/PackedConfigs.bsv")
            .expect("run_bluespec_codegen should have written PackedConfigs.bsv");
        assert!(generated.contains("Tag_Select") && generated.contains("SelectConfig"),
            "expected a Tag_Select SelectConfig literal, got:\n{generated}");
        assert!(generated.contains("ctr_max_input_idx:"),
            "expected the real per-invocation ctr_max port index, got:\n{generated}");
        println!("Real BSV codegen from a Python-authored Scan program succeeded.");
    }

    /// The `st` provenance pass must trust a real per-step source over a
    /// `Scan`'s `next` tap.
    ///
    /// `expterm_sub = Sub(score, m_next)` in the FlashAttention cascade
    /// combines the score stream (a real source that closes a level at every
    /// tile boundary) with a running-max `next` tap (whose tokens only carry
    /// the loop's per-step structure). Left in strict-match mode this
    /// `$fatal`s on real BSV as soon as the score's stop token varies --
    /// which is exactly what the decode layer does and what every standalone
    /// cascade fixture, whose score operand is a flat reader, does not. The
    /// pass must mark the score operand (index 0) as the trusted one; because
    /// `Sub` is not commutative the operands cannot simply be swapped to put
    /// it at index 1.
    #[test]
    fn st_provenance_trusts_real_source_over_scan_next_tap() {
        use crate::compiler::graph::nodes;
        let path = "examples/flash_attention_full_cascade_dynamic_ctr_max.pb";
        let mut graph = load_graph_before_downtile(path);
        crate::compiler::passes::downtiler::resolve_binarymap_st_provenance(&mut graph);

        let mut trusts_input_0 = Vec::new();
        for n in graph.iter() {
            let Some(m) = n.as_any().downcast_ref::<nodes::Map>() else { continue };
            if m.inputs.len() != 2 { continue }
            if m.st_from_input == Some(0) {
                trusts_input_0.push(crate::compiler::passes::codegen_config::opcode_tok(
                    &m.func.operations[0].0,
                ));
            }
        }
        assert_eq!(
            trusts_input_0, vec!["SUB_BF16"],
            "exactly the `exp(s - m_next)` Sub should end up trusting its real \
             per-step operand at index 0, got {trusts_input_0:?}"
        );
    }

    /// The `TakeLast` provenance rule must touch ONLY matmuls.
    ///
    /// Regression test for a defect I introduced. The rule originally fired on
    /// any two-input `Map` with exactly one operand descending from a
    /// `TakeLast`, which caught the post-attention residual `ADD` as well as
    /// the intended `o_proj` matmul. Setting `st_from_input` there silently
    /// disabled that node's strict `st1 == st2` check, corrupted the
    /// downstream Bufferize/Accum reduction boundaries and starved the MLP
    /// path -- 1-2 tiles delivered where 16 were due, deadlocking the layer
    /// one stage past attention.
    ///
    /// The rule is justified only for matmuls: their operands come from
    /// unrelated sources (Scan-derived data vs. a weight reader), so the two
    /// `st` are different kinds of quantity. Downstream of a matmul's `Accum`
    /// the tokens are re-derived and carry a proper logical structure, so the
    /// ordinary strict check applies exactly as in the single-shot layer.
    ///
    /// Built by hand rather than loaded from a fixture: no committed `.pb`
    /// contains this shape (a non-matmul consuming a `TakeLast`-derived
    /// operand alongside an independent one), so a fixture-based version of
    /// this test passes even with the guard removed -- verified.
    #[test]
    fn take_last_provenance_rule_skips_non_matmuls() {
        use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
        use crate::compiler::graph::nodes::{self, Map, Node, TakeLast};
        use crate::compiler::passes::downtiler::resolve_binarymap_st_provenance;
        use dam::channel::ChannelID;

        fn two_input(op: Operation) -> TypelessFunction {
            TypelessFunction { operations: vec![(op, vec![0])], n_inputs: 2, n_outputs: 1 }
        }
        let var = |i| BaseOp::Variable(i, ValueType::Float);
        use crate::compiler::graph::tile::SymTileDim;
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        // src -> TakeLast -> { elementwise Sub , MatmulT }, each paired with an
        // independent operand that does NOT come from a Scan or TakeLast.
        let (src, tl_out) = (ChannelID::new(), ChannelID::new());
        let (indep_a, indep_b) = (ChannelID::new(), ChannelID::new());
        let (sub_out, mm_out) = (ChannelID::new(), ChannelID::new());

        let mut graph: Vec<Box<dyn Node>> = vec![
            Box::new(TakeLast::new_with_tile_size(src, tl_out, tile.clone())),
            Box::new(Map::new(vec![tl_out, indep_a], sub_out, two_input(Operation::Sub(var(0), var(1))))),
            Box::new(Map::new(vec![tl_out, indep_b], mm_out, two_input(Operation::MatmulT(var(0), var(1))))),
        ];
        resolve_binarymap_st_provenance(&mut graph);

        let mut seen = 0;
        for n in graph.iter() {
            let Some(m) = n.as_any().downcast_ref::<nodes::Map>() else { continue };
            let is_matmul = crate::compiler::passes::codegen_config::map_is_matmul(m);
            seen += 1;
            if is_matmul {
                assert_eq!(
                    m.st_from_input, Some(1),
                    "the matmul SHOULD trust its non-TakeLast operand (index 1)"
                );
            } else {
                assert_eq!(
                    m.st_from_input, None,
                    "a plain elementwise Map must be left in strict-match mode; claiming it \
                     disables its st check and corrupts downstream reduction boundaries"
                );
            }
        }
        assert_eq!(seen, 2, "expected to inspect both Maps");
    }

    /// `st_from_input == Some(0)` must reach real BSV as
    /// `tokens_from_input_1: False, skip_stop_token_check: True` -- keep
    /// input 0's tokens, and skip the strict agreement check that would
    /// otherwise `$fatal`. Before `skip_stop_token_check` existed this
    /// combination was unrepresentable and codegen asserted instead.
    #[test]
    fn st_from_input_0_emits_skip_stop_token_check_in_bsv() {
        let path = "examples/flash_attention_full_cascade_dynamic_ctr_max.pb";
        let nodes = load_graph_before_downtile(path);
        use crate::compiler::passes::downtiler::Downtiler;
        let downtiled = Downtiler::downtile_heterogeneous(nodes, 4);
        let (packed_nodes, packed_groups) = run_packing(downtiled);

        std::env::set_var("HWSIM_ANNEAL_SECS", "2");
        let out_dir = "examples/python_fa_cascade_st_from_input_0";
        let placement_result = run_placement(out_dir, &packed_nodes, &packed_groups);
        run_bluespec_codegen(out_dir, 4, &packed_nodes, &packed_groups,
            Some(&placement_result.state.pos));
        let bsv = std::fs::read_to_string(format!("{out_dir}/PackedConfigs.bsv"))
            .expect("run_bluespec_codegen should have written PackedConfigs.bsv");

        let trusts_input_0 = bsv
            .matches("tokens_from_input_1: False, skip_stop_token_check: True")
            .count();
        assert_eq!(
            trusts_input_0, 1,
            "expected exactly one BinaryMapConfig keeping input 0's tokens with the \
             agreement check skipped, got {trusts_input_0} in:\n{bsv}"
        );
        // The `Scan` folds still take their tokens from input 1, and every one
        // of those skips the check too -- an explicit choice always means the
        // operands are known not to agree.
        assert_eq!(
            bsv.matches("tokens_from_input_1: True, skip_stop_token_check: True").count(),
            bsv.matches("tokens_from_input_1: True").count(),
            "every tokens_from_input_1 config should also skip the check:\n{bsv}"
        );
    }

    /// Full "Python down to real BSV" proof for the entire 3-Scan
    /// FlashAttention line-9 cascade (running max, running softmax
    /// denominator, running output accumulator + final normalization),
    /// built with genuine `step_py.ops` primitives -- not a hand-built
    /// Rust IR graph, unlike `flash_attention_line9_full_cascade_with_output_accumulator`
    /// in `prepack_df_sim_graph_examples.rs`, which this test's topology
    /// mirrors. See `step_tl/tests/test_flash_attention_full_cascade.py`
    /// for the exact Python program and its documented scope note (Scan
    /// A's running-max fold starts at 0, not -inf -- a real gap in
    /// `step_py.functions.init_fn`, not something this test's compiler-path
    /// proof depends on; numeric correctness of the real recurrence,
    /// including the -inf init, is independently verified at the Rust IR
    /// level in `flash_attention_numeric_test.rs`).
    #[test]
    fn parses_real_python_flash_attention_cascade_to_bsv() {
        let path = "examples/flash_attention_full_cascade_dynamic_ctr_max.pb";
        let nodes = load_graph_before_downtile(path);
        println!("Parsed {} top-level nodes", nodes.len());

        use crate::compiler::passes::downtiler::Downtiler;
        let downtiled = Downtiler::downtile_heterogeneous(nodes, 4);
        println!("Downtiled to {} nodes", downtiled.len());

        let select_count = downtiled.iter()
            .filter(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Select>().is_some())
            .count();
        assert_eq!(select_count, 3, "three independent Scans (m, l, O) should lower into three Select nodes");

        let (packed_nodes, packed_groups) = run_packing(downtiled);
        assert!(!packed_groups.is_empty(), "should pack into at least one group");

        std::env::set_var("HWSIM_ANNEAL_SECS", "2");
        let placement_result = run_placement("examples/python_flash_attention_full_cascade", &packed_nodes, &packed_groups);
        run_bluespec_codegen(
            "examples/python_flash_attention_full_cascade", 4, &packed_nodes, &packed_groups,
            Some(&placement_result.state.pos),
        );

        let generated = std::fs::read_to_string("examples/python_flash_attention_full_cascade/PackedConfigs.bsv")
            .expect("run_bluespec_codegen should have written PackedConfigs.bsv");
        let select_config_count = generated.matches("SelectConfig").count();
        assert!(select_config_count >= 3,
            "expected at least three SelectConfig literals (one per Scan), got {select_config_count} in:\n{generated}");
        assert!(generated.contains("ctr_max_input_idx:"),
            "expected the real per-invocation ctr_max port index, got:\n{generated}");
        println!("Real BSV codegen from a Python-authored full FlashAttention cascade succeeded.");
    }

    /// Minimal CHUNKED (flash-decoding) cascade fixture: the same 3-Scan
    /// cascade as [`parses_real_python_flash_attention_cascade_to_bsv`], but
    /// with `chunk_factor=2` on every Scan, `TakeLast(keep_last=2)` finals
    /// taps, and the rescale-and-sum merge epilogue in its OWN group (own
    /// phase). Protobuf comes from
    /// `step_tl/tests/test_flash_decode_chunked_cascade.py`.
    ///
    /// Purpose: the full decode layer with `ELASTICY_FLASH_DECODE_CHUNKS=2`
    /// deadlocks on real Bluesim at ~cycle 6,600 with the merge phase never
    /// fully activating (PMU 39 / PMU 76 get zero `Next config` events while
    /// the rest of the merge chain activates and jams against them) -- see
    /// FLASH_DECODE_DEBUG_STATUS.md. This emits the minimal PackedConfigs.bsv
    /// reproducing that phase structure, replayable on the prebuilt fabric
    /// binary in ~50s per iteration instead of the layer's 16-minute builds:
    ///
    /// ```text
    /// cp examples/flash_decode_chunked_cascade_c2/PackedConfigs.bsv \
    ///    ../hardware/test/flash_decode_merge_c2/
    /// cd ../elasticy
    /// make TOPFILE=test/flash_decode_merge_c2/PackedConfigs.bsv \
    ///      TOPMODULE=mkPackedConfigsSmoke b_all       # encode instructions.hex
    /// ./build/bin/mkModernHeteroSystemTest_b_sim      # replay on the fabric
    /// ```
    ///
    /// The ctr reader's hex (per-chunk trip count, raw integer lines) must
    /// exist in the elasticy cwd as `{file_path_id}.hex` -- the test prints
    /// the assigned id.
    #[test]
    fn flash_decode_chunked_cascade_compiles_to_bsv() {
        let path = "examples/flash_decode_chunked_cascade_c2.pb";
        let nodes = load_graph_before_downtile(path);
        println!("Parsed {} top-level nodes", nodes.len());

        use crate::compiler::passes::downtiler::Downtiler;
        let downtiled = Downtiler::downtile_heterogeneous(nodes, 4);

        let select_contexts: Vec<usize> = downtiled.iter()
            .filter_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Select>())
            .map(|s| s.num_contexts)
            .collect();
        // `FD_CHUNKS` mirrors the generator's env knob so the C=1 control
        // (chunking off, the plain multi-invocation cascade) can reuse this
        // test verbatim -- that control is what proves the deadlock needs
        // num_contexts > 1 and not merely invocations > 1.
        let expect_ctx: usize = std::env::var("FD_CHUNKS")
            .ok().and_then(|v| v.parse().ok()).unwrap_or(2);
        // Count is not asserted: `FD_SCANS=1` trims the cascade to a single
        // Scan (the one-Select variant, needed because Bluesim's
        // SELECT_TRACE lines carry no sid and three Selects interleave).
        // What must hold either way is that EVERY Select got exactly
        // `chunk_factor` contexts.
        assert!(!select_contexts.is_empty()
                && select_contexts.iter().all(|&c| c == expect_ctx),
            "chunk_factor={expect_ctx} on a single-tile state should give every \
             Scan's Select exactly {expect_ctx} contexts, got {select_contexts:?}");
        let num_selects = select_contexts.len();

        // Print the reader file ids so the Bluesim-side hex can be staged.
        for n in &downtiled {
            if let Some(r) = n.as_any().downcast_ref::<crate::compiler::graph::nodes::AddressReader>() {
                println!("AddressReader file_path_id={}", r.file_path_id);
            }
        }

        let (packed_nodes, packed_groups) = run_packing(downtiled);

        std::env::set_var("HWSIM_ANNEAL_SECS", "2");
        let out_dir = "examples/flash_decode_chunked_cascade_c2";
        let placement_result = run_placement(out_dir, &packed_nodes, &packed_groups);
        run_bluespec_codegen(out_dir, 4, &packed_nodes, &packed_groups,
            Some(&placement_result.state.pos));

        let generated = std::fs::read_to_string(format!("{out_dir}/PackedConfigs.bsv"))
            .expect("run_bluespec_codegen should have written PackedConfigs.bsv");
        assert!(generated.matches(&format!("num_contexts: {expect_ctx}")).count() >= num_selects,
            "expected {num_selects} SelectConfig literals with num_contexts: {expect_ctx} in:\n{generated}");
        // The four merge zips must carry the explicit st source choice the
        // layer uses (st from input 0 == tokens_from_input_1 False + skip).
        let skip_count = generated.matches("skip_stop_token_check: True").count();
        assert!(num_selects == 1 || skip_count >= 4,
            "expected the merge zips (Sub/Mul/Mul/Div) plus scan folds to skip \
             the strict stop-token check, got only {skip_count} skips in:\n{generated}");
        println!("Chunked flash-decode cascade BSV codegen succeeded -> {out_dir}");
    }

    /// Same Python-authored FlashAttention cascade, but downtiled 4 -> 2 so
    /// every Scan's carried state spans MULTIPLE hardware sub-tiles: all
    /// three states are carried as [4,4] tiles in this graph (m/l are
    /// tile-padded), so each folds 2x2 = S=4 contexts. This is the first
    /// end-to-end BSV fixture that exercises the
    /// multi-context Select (num_contexts > 1) on the real fabric -- the
    /// bug it guards against (adjacent sub-tiles chained into each other's
    /// state) drains cleanly and is only visible numerically, so the
    /// Bluesim run this fixture feeds checks the control side: S
    /// interleaved loop carries all complete and the graph drains.
    #[test]
    fn flash_attention_cascade_multi_subtile_state_to_bsv() {
        let path = "examples/flash_attention_full_cascade_dynamic_ctr_max.pb";
        let nodes = load_graph_before_downtile(path);

        use crate::compiler::passes::downtiler::Downtiler;
        let downtiled = Downtiler::downtile_heterogeneous(nodes, 2);

        let select_contexts: Vec<usize> = downtiled.iter()
            .filter_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Select>())
            .map(|s| s.num_contexts)
            .collect();
        assert_eq!(select_contexts, vec![4, 4, 4],
            "each scan's [4,4] state tile should fold 2x2 into S=4 contexts, got {select_contexts:?}");

        let (packed_nodes, packed_groups) = run_packing(downtiled);

        std::env::set_var("HWSIM_ANNEAL_SECS", "2");
        let out_dir = "examples/python_flash_attention_cascade_multictx";
        let placement_result = run_placement(out_dir, &packed_nodes, &packed_groups);
        run_bluespec_codegen(out_dir, 2, &packed_nodes, &packed_groups,
            Some(&placement_result.state.pos));

        let generated = std::fs::read_to_string(format!("{out_dir}/PackedConfigs.bsv"))
            .expect("run_bluespec_codegen should have written PackedConfigs.bsv");
        assert!(generated.matches("num_contexts: 4").count() >= 3,
            "expected three SelectConfig literals with num_contexts: 4 in:\n{generated}");
        println!("Multi-subtile-state FlashAttention cascade BSV codegen succeeded.");
    }

    /// Compile a big-logical-state FlashAttention cascade at the REAL
    /// hardware tile size.
    ///
    /// `flash_attention_cascade_multi_subtile_state_to_bsv` above reaches
    /// S=4 by downtiling the 4x4-state graph at `hardware_tile_size=2` --
    /// shrinking the hardware instead of growing the program. That proves the
    /// multi-context path works but leaves open whether a real program with a
    /// large logical tile actually compiles into it. Here the state tile is
    /// `edge x edge` in the Python source and downtiling happens at 4, so
    /// `num_contexts = (edge/4)^2` is produced by the compiler from the
    /// program's own shapes. Protobufs come from
    /// `step_tl/tests/gen_flash_attention_bigtile_cascade.py`.
    fn compile_bigtile_cascade(edge: usize, tc: usize) -> String {
        let fold = edge / 4;
        let expect_contexts = fold * fold;
        let path = format!("examples/flash_attention_cascade_tc{tc}_state{edge}x{edge}.pb");
        let nodes = load_graph_before_downtile(&path);

        use crate::compiler::passes::downtiler::Downtiler;
        let downtiled = Downtiler::downtile_heterogeneous(nodes, 4);

        let select_contexts: Vec<usize> = downtiled.iter()
            .filter_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Select>())
            .map(|s| s.num_contexts)
            .collect();
        assert_eq!(select_contexts, vec![expect_contexts; 3],
            "a {edge}x{edge} state should fold {fold}x{fold} into S={expect_contexts} \
             contexts at hardware tile 4, got {select_contexts:?}");

        let (packed_nodes, packed_groups) = run_packing(downtiled);

        std::env::set_var("HWSIM_ANNEAL_SECS", "2");
        let out_dir = format!("examples/python_fa_cascade_tc{tc}_state{edge}x{edge}");
        let placement_result = run_placement(&out_dir, &packed_nodes, &packed_groups);
        run_bluespec_codegen(&out_dir, 4, &packed_nodes, &packed_groups,
            Some(&placement_result.state.pos));

        let generated = std::fs::read_to_string(format!("{out_dir}/PackedConfigs.bsv"))
            .expect("run_bluespec_codegen should have written PackedConfigs.bsv");
        assert!(generated.matches(&format!("num_contexts: {expect_contexts}")).count() >= 3,
            "expected three SelectConfig literals with num_contexts: {expect_contexts}");
        println!("{edge}x{edge} state, tc={tc}: compiled to S={expect_contexts} contexts -> {out_dir}");
        generated
    }

    #[test]
    fn flash_attention_bigtile_state_8x8_compiles_to_4_contexts() {
        compile_bigtile_cascade(8, 1024);
    }

    #[test]
    fn flash_attention_bigtile_state_16x16_compiles_to_16_contexts() {
        compile_bigtile_cascade(16, 1024);
    }

    /// 25 contexts is the first size past the ~23-cycle loop recurrence
    /// measured on the single-context tc1024 fixture, so this is the one that
    /// should be able to hide the recurrence entirely.
    #[test]
    fn flash_attention_bigtile_state_20x20_compiles_to_25_contexts() {
        compile_bigtile_cascade(20, 1024);
    }
}

#[cfg(test)]
mod leq_wire_tests {
    /// Python and Rust read `step_perf_ir` from **separate submodule checkouts
    /// pinned at different commits**, so agreeing on `Leq`'s field number is not
    /// automatic. This decodes the exact bytes `step_tl` produces.
    ///
    /// `f2 01 00` = tag 242 (field 30, wire type 2) + length 0, i.e. an empty
    /// `Leq` message in the `elem_elem_fn` oneof. Generated by:
    ///   pb = func_pb2.ElemtoElemFunc(); pb.leq.CopyFrom(func_pb2.Leq())
    ///   pb.SerializeToString().hex()  -> "f20100"
    #[test]
    fn leq_wire_format_matches_step_tl_encoding() {
        use crate::proto_driver::proto_headers::step_perf_ir_proto::{elemto_elem_func::ElemElemFn, ElemtoElemFunc};
        use prost::Message;

        let bytes = [0xf2u8, 0x01, 0x00];
        let decoded = ElemtoElemFunc::decode(&bytes[..])
            .expect("hwsim's proto must decode what step_tl emits for Leq");
        match decoded.elem_elem_fn {
            Some(ElemElemFn::Leq(_)) => {}
            other => panic!("expected ElemElemFn::Leq, got {other:?}"),
        }

        // And the reverse: what hwsim encodes must be byte-identical, or the
        // two pinned copies have drifted apart on the field number.
        let mut out = Vec::new();
        ElemtoElemFunc { elem_elem_fn: Some(ElemElemFn::Leq(Default::default())) }
            .encode(&mut out)
            .unwrap();
        assert_eq!(out, bytes, "field number drift between the two proto copies");
    }
}

#[cfg(test)]
mod shuffle_tests {
    #[test]
    fn scalar_metadata_constant_parser_retains_function_and_single_input() {
        use step_perf_ir_proto::{operation::OpType, data_type::Type, elemto_elem_func::ElemElemFn, *};
        let scalar = Some(DataType { r#type: Some(Type::U64(U64 { row_size: Some(u64::RowSize::RowStatic(1)), col_size: Some(u64::ColSize::ColStatic(1)) })) });
        let op = |id, kind| Operation { id, op_type: Some(kind), ..Default::default() };
        let graph = ProgramGraph { operators: vec![
            op(1, OpType::MetadataGen(MetadataGen { dtype: scalar.clone(), npy_path: "unused.npy".into(), tensor_shape_tiled: vec![1] })),
            op(2, OpType::Unarymap(UnaryMap { input_id: 1, dtype_a: scalar.clone(), dtype_b: scalar.clone(), func: Some(ElemtoElemFunc { elem_elem_fn: Some(ElemElemFn::ToConstInt(ToConstInt {constant:7})) }), ..Default::default() })),
            op(3, OpType::Unarymap(UnaryMap { input_id: 2, dtype_a: scalar.clone(), dtype_b: scalar.clone(), func: Some(ElemtoElemFunc { elem_elem_fn: Some(ElemElemFn::MulConstant(MulConstant {constant:Some(4),constant_float:None})) }), ..Default::default() })),
            op(4, OpType::ConsumerContext(ConsumerContext { input_id: 3, dtype: scalar, ..Default::default() })),
        ], ..Default::default() };
        let graph = parse_to_nodes_graph(&graph);
        let maps: Vec<_> = graph.iter().filter_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Map>()).collect();
        assert_eq!(maps.len(),2);
        assert!(matches!(&maps[0].func.operations[0].0,crate::compiler::graph::function::Operation::ToConstInt(BaseOp::Constant(Value::UInt(7)))));
        assert!(maps.iter().all(|m|m.func.n_inputs==1 && m.inputs.len()==1));
    }
    use super::*;
    use crate::compiler::graph::{nodes::{Node, Shuffle as GraphShuffle}, tile::SymTileDim};
    use crate::compiler::passes::{downtiler::{compute_select_channels, compute_token_channels}, codegen_config::{collect_pmu_cfg_for_group, PMUCfg}};

    #[test]
    fn shuffle_bucket_conversions_parse_as_real_unary_ops() {
        use step_perf_ir_proto::{operation::OpType, elemto_elem_func::ElemElemFn, data_type::Type, *};
        let mask = Some(DataType { r#type: Some(Type::MultiHot(MultiHot { width: 128 })) });
        let scalar = Some(DataType { r#type: Some(Type::U64(U64 { row_size: Some(u64::RowSize::RowStatic(1)), col_size: Some(u64::ColSize::ColStatic(1)) })) });
        let op = |id, kind| Operation { id, op_type: Some(kind), parallel_factor: 1, ..Default::default() };
        let graph = ProgramGraph { operators: vec![
            op(1, OpType::SelectGen(SelectGen { dtype: mask.clone(), is_multihot: true, tensor_shape_tiled: vec![1], ..Default::default() })),
            op(2, OpType::Unarymap(UnaryMap { input_id: 1, dtype_a: mask.clone(), dtype_b: scalar.clone(), func: Some(ElemtoElemFunc { elem_elem_fn: Some(ElemElemFn::MultihotToU64(MultihotToU64 {})) }), ..Default::default() })),
            op(3, OpType::Unarymap(UnaryMap { input_id: 2, dtype_a: scalar, dtype_b: mask.clone(), func: Some(ElemtoElemFunc { elem_elem_fn: Some(ElemElemFn::U64ToMultihot(U64ToMultihot { width: 128 })) }), ..Default::default() })),
            op(4, OpType::ConsumerContext(ConsumerContext { input_id: 3, dtype: mask, ..Default::default() })),
        ], ..Default::default() };
        let graph = parse_to_nodes_graph(&graph);
        let ops: Vec<_> = graph.iter().filter_map(|n| n.as_any().downcast_ref::<Map>()).map(|n| crate::compiler::passes::codegen_config::opcode_tok(&n.func.operations[0].0)).collect();
        assert_eq!(ops, vec!["MULTIHOT_TO_U64", "U64_TO_MULTIHOT"]);
        let down = Downtiler::downtile_heterogeneous(graph, 16);
        for map in down.iter().filter_map(|n| n.as_any().downcast_ref::<Map>()) {
            assert_eq!(map.tile_size, Some([SymTileDim::Static(1), SymTileDim::Static(1)]));
        }
    }

    #[test]
    fn shuffle_scalar_ids_keep_logical_rank_and_control_output() {
        use crate::compiler::graph::nodes::{SelectGen, Printer};
        let data = ChannelID::new(); let index = ChannelID::new();
        let output = ChannelID::new(); let masks = ChannelID::new();
        let tile = [SymTileDim::Static(1), SymTileDim::Static(1)];
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(SelectGen::new_with_tile_size(data, 1, tile.clone(), vec![SymTileDim::Static(4)], true)),
            Box::new(SelectGen::new_with_tile_size(index, 2, tile.clone(), vec![SymTileDim::Static(4)], false)),
            Box::new(GraphShuffle::new(data, index, output, masks, 1, 4, tile.clone())),
            Box::new(Printer::new(output)), Box::new(Printer::new(masks)),
        ];
        assert!(compute_select_channels(&nodes).contains(&output));
        let nodes = Downtiler::downtile_heterogeneous(nodes, 16);
        let sh = nodes.iter().find_map(|n| n.as_any().downcast_ref::<GraphShuffle>()).unwrap();
        assert_eq!((sh.rank, sh.logical_rank), (1, 1));
        assert_eq!(sh.tile_size, Some(tile));
    }

    #[test]
    fn shuffle_parser_preserves_two_outputs_and_downtiles_only_data_rank() {
        use step_perf_ir_proto::{operation::OpType, data_type::Type, *};
        let dtype = Some(DataType { r#type: Some(Type::F32(F32 { row_size: Some(f32::RowSize::RowStatic(32)), col_size: Some(f32::ColSize::ColStatic(16)) })) });
        let op = Operation { id: 3, name: "shuffle".into(), parallel_factor: 1, op_type: Some(OpType::Shuffle(step_perf_ir_proto::Shuffle { input_id: 1, index_id: 2, rank: 2, input_dtype: dtype.clone(), index_dtype: Some(DataType { r#type: Some(Type::MultiHot(MultiHot { width: 4 })) }), ..Default::default() })), ..Default::default() };
        let load = |id, dtype, row, col| Operation { id, parallel_factor: 1, op_type: Some(OpType::LinearOffChipLoad(LinearOffChipLoad { dtype, tile_row: row, tile_col: col, n_byte: 4, tensor_shape_tiled: vec![2], out_shape_tiled: vec![2], stride: vec![1], par_dispatch: 1, ..Default::default() })), ..Default::default() };
        let graph = ProgramGraph { name: "shuffle".into(), operators: vec![load(1, dtype.clone(), 32, 16), Operation { id: 2, parallel_factor: 1, op_type: Some(OpType::SelectGen(SelectGen { dtype: Some(DataType { r#type: Some(Type::MultiHot(MultiHot { width: 4 })) }), is_multihot: true, tensor_shape_tiled: vec![2], npy_path: "unused.npy".into() })), ..Default::default() }, op, Operation { id: 4, op_type: Some(OpType::OffChipStore(OffChipStore { input_id: 3, stream_idx: Some(0), dtype: dtype.clone(), ..Default::default() })), ..Default::default() }, Operation { id: 5, op_type: Some(OpType::ConsumerContext(ConsumerContext { input_id: 3, stream_idx: Some(1), dtype: dtype.clone(), ..Default::default() })), ..Default::default() }], ..Default::default() };
        let nodes = parse_to_nodes_graph(&graph);
        let sh = nodes.iter().find_map(|n| n.as_any().downcast_ref::<GraphShuffle>()).unwrap();
        assert_eq!(sh.get_outputs().len(), 2);
        assert_ne!(sh.output, sh.index_output);
        assert!(nodes.iter().any(|n| n.as_any().is::<crate::compiler::graph::nodes::Printer>() && n.get_inputs() == vec![sh.index_output]));
        let selectors = compute_select_channels(&nodes);
        assert!(selectors.contains(&sh.index)); assert!(selectors.contains(&sh.index_output));
        assert!(!selectors.contains(&sh.output)); assert!(!compute_token_channels(&nodes).contains(&sh.index_output));
        let nodes = Downtiler::downtile_heterogeneous(nodes, 16);
        let sh = nodes.iter().find_map(|n| n.as_any().downcast_ref::<GraphShuffle>()).unwrap();
        assert_eq!((sh.rank, sh.logical_rank, sh.num_buckets), (4, 2, 4));
        assert_eq!(sh.tile_size, Some([SymTileDim::Static(16), SymTileDim::Static(16)]));
        let inputs = [(sh.input, 1), (sh.index, 2)].into_iter().collect();
        let outputs = [(sh.output, 2), (sh.index_output, 3)].into_iter().collect();
        let idx = nodes.iter().position(|n| n.get_id() == sh.id).unwrap();
        let cfgs = collect_pmu_cfg_for_group(&nodes, &[idx], &outputs, &inputs, 0);
        assert!(matches!(cfgs[&sh.id], PMUCfg::Shuffle { data_input_idx: 1, index_input_idx: 2, data_output_idx: 2, index_output_idx: 3, rank: 4, logical_rank: 2, num_buckets: 4 }));
    }
}

#[cfg(test)]
mod topk_tests {
    use super::*;
    use step_perf_ir_proto::{operation::OpType, elemto_elem_func::ElemElemFn, data_type::Type, *};
    use crate::compiler::passes::codegen_config::{collect_compute_cfg_for_group,ComputeCfg};
    use crate::compiler::passes::downtiler::compute_select_channels;
    /// Cross-language entry point used by scripts/test_topk_step_lowering.py.
    /// Require a real Python export; never substitute a hand-built graph here.
    #[test]
    #[ignore = "run through scripts/test_topk_step_lowering.py with exported STeP inputs"]
    fn topk_exported_step_program_lowers_and_runs() {
        use crate::compiler::passes::prepack_df_sim::{attach_prepack_df_simulation, PrepackDfSimConfig};
        let path = std::env::var("TOPK_EXPORTED_PROGRAM").expect("Python-exported program required");
        let source = decode_program_graph(&path);
        let expected = source.operators.iter().find_map(|op| match &op.op_type {
            Some(OpType::Unarymap(m)) => match &m.func.as_ref()?.elem_elem_fn {
                Some(ElemElemFn::TopkMultihot(f)) => Some(f.clone()),
                _ => None,
            },
            _ => None,
        }).expect("export must contain TopK");
        let nodes = Downtiler::downtile_heterogeneous(load_graph_before_downtile(&path), 16);
        let maps: Vec<_> = nodes.iter().enumerate().filter_map(|(i,n)|
            n.as_any().downcast_ref::<Map>().map(|m| (i,m))).collect();
        assert_eq!(maps.len(), 1, "one physical TopK, no replicated maps");
        let (idx, map) = maps[0];
        let cfg = collect_compute_cfg_for_group(&nodes, &[idx],
            &[(map.output,0)].into_iter().collect(), &[(map.inputs[0],0)].into_iter().collect());
        assert!(matches!(&cfg[&map.id], ComputeCfg::TopK {k,width,mock_file,..}
            if *k == expected.k as usize && *width == expected.width as usize
            && *mock_file == expected.mock_file.map(|id| id as usize)));
        let gathers = nodes.iter().filter(|n| n.as_any().is::<crate::compiler::graph::nodes::AccumRetile>()).count();
        assert_eq!(gathers, std::env::var("TOPK_EXPECT_GATHERS").unwrap().parse::<usize>().unwrap());
        let mut builder = dam::simulation::ProgramBuilder::default();
        attach_prepack_df_simulation(&mut builder, &nodes, PrepackDfSimConfig {
            reader_hex_base_dir: Some(std::path::Path::new(&path).parent().unwrap().into()),
            channel_capacity: 1, ..Default::default()
        }).unwrap();
        assert!(builder.initialize(Default::default()).unwrap().run(Default::default()).passed());
    }
    #[test]
    #[ignore = "requires QWEN_EXPORTED_PROGRAM from the Python Qwen reproduction"]
    fn qwen_exported_topk_moe_lowers() {
        use crate::compiler::graph::function::Operation as FnOp;
        use crate::compiler::passes::{contract_kv_cache::{ContractKvReads, ContractKvWrites},
            binarymap_to_append::BinaryMapToAppendPass, push_transpose::PushTranspose};
        use crate::phased_pnr::{apply_protobuf_colors, push_straddling_broadcast_to_consumer, PhaseSpec};
        let path = std::env::var("QWEN_EXPORTED_PROGRAM").expect("exported Qwen program required");
        let source = decode_program_graph(&path);
        assert_eq!(source.operators.iter().filter(|op| matches!(&op.op_type, Some(OpType::Shuffle(_)))).count(), 4);
        assert!(!source.operators.iter().any(|op| matches!(&op.op_type, Some(OpType::SelectGen(_)))),
            "expert dispatch must use the computed TopK, not a host SelectGen");
        // Match pnr.rs preprocessing: ordinary matmuls must be transposed
        // before physical tiling, and KV append/read patterns contracted.
        let (mut nodes, groups) = load_graph_before_downtile_with_groups(&path);
        apply_protobuf_colors(&mut nodes, &groups);
        nodes = ContractKvReads::run(nodes);
        nodes = ContractKvWrites::run(nodes);
        nodes = BinaryMapToAppendPass::run(nodes);
        nodes = PushTranspose::push_transpose(nodes);
        let mut ids: Vec<_> = groups.values().copied().collect();
        ids.sort_unstable(); ids.dedup();
        let phases: Vec<_> = ids.into_iter().map(|id| PhaseSpec {
            name: format!("color_{id}"), group_ids: vec![id]
        }).collect();
        push_straddling_broadcast_to_consumer(&mut nodes, &phases);
        let nodes = Downtiler::downtile_heterogeneous(nodes, 16);
        let topks: Vec<_> = nodes.iter().enumerate().filter_map(|(i,n)| {
            let m = n.as_any().downcast_ref::<Map>()?;
            matches!(m.func.operations[0].0, FnOp::TopKMultihot {..}).then_some((i,m))
        }).collect();
        assert_eq!(topks.len(), 1);
        let (idx, map) = topks[0];
        let cfg = collect_compute_cfg_for_group(&nodes, &[idx],
            &[(map.output,0)].into_iter().collect(), &[(map.inputs[0],0)].into_iter().collect());
        assert!(matches!(&cfg[&map.id], ComputeCfg::TopK {k:4,width:60,..}));
        println!("QWEN_TOPK_LOWERING_PASS: {} lowered nodes", nodes.len());
    }
    fn graph(rows:u32,cols:u32,k:u32,width:u32,mask_width:u32)->ProgramGraph {
        let dtype=Some(DataType {r#type:Some(Type::F32(F32 {
            row_size:Some(f32::RowSize::RowStatic(rows)),col_size:Some(f32::ColSize::ColStatic(cols))}))});
        let mask=Some(DataType {r#type:Some(Type::MultiHot(MultiHot {width:mask_width}))});
        let op=|id,kind| step_perf_ir_proto::Operation {id,parallel_factor:1,op_type:Some(kind),..Default::default()};
        ProgramGraph {operators:vec![
            op(1,OpType::LinearOffChipLoad(LinearOffChipLoad {dtype:dtype.clone(),tile_row:rows,tile_col:cols,n_byte:4,
                tensor_shape_tiled:vec![2],out_shape_tiled:vec![2],stride:vec![1],par_dispatch:1,..Default::default()})),
            op(2,OpType::Unarymap(UnaryMap {input_id:1,dtype_a:dtype,dtype_b:mask.clone(),
                func:Some(ElemtoElemFunc {elem_elem_fn:Some(ElemElemFn::TopkMultihot(TopKMultihot {k,width,..Default::default()}))}),..Default::default()})),
            op(3,OpType::ConsumerContext(ConsumerContext {input_id:2,dtype:mask,..Default::default()}))],..Default::default()}
    }
    #[test]
    fn topk_parser_lowering_and_configuration_preserve_single_unary_operator() {
        use crate::compiler::graph::function::Operation as FnOp;
        for (cols,width,k) in [(60,60,4),(64,60,4),(128,128,128),(256,256,256),(256,256,1),(1,1,0)] {
            let nodes=parse_to_nodes_graph(&graph(1,cols,k,width,width));
            let map=nodes.iter().find_map(|n|n.as_any().downcast_ref::<Map>()).unwrap();
            assert!(compute_select_channels(&nodes).contains(&map.output));
            let nodes=Downtiler::downtile_heterogeneous(nodes,16);
            let maps:Vec<_>=nodes.iter().enumerate().filter_map(|(i,n)|n.as_any().downcast_ref::<Map>().map(|m|(i,m))).collect();
            assert_eq!(maps.len(),1,"top-k must remain one hardware operator");
            let (idx,m)=maps[0];
            assert_eq!(m.tile_size,Some([SymTileDim::Static(1),SymTileDim::Static(1)]));
            assert!(matches!(m.func.operations[0].0,FnOp::TopKMultihot {k:kk,width:ww,columns:cc,lanes:256,..} if kk==k as usize&&ww==width as usize&&cc==cols as usize));
            let cfg=collect_compute_cfg_for_group(&nodes,&[idx],&[(m.output,0)].into_iter().collect(),&[(m.inputs[0],0)].into_iter().collect());
            assert!(matches!(&cfg[&m.id],ComputeCfg::TopK {k:kk,width:ww,..} if *kk==k as usize && *ww==width as usize));
        }
    }
    #[test]
    fn topk_rejects_unsupported_shapes_and_invalid_parameters() {
        for (rows,cols,k,width,mask) in [(2,60,4,60,60),(1,257,4,60,60),(1,60,61,60,60),(1,60,4,61,61),(1,60,4,60,59)] {
            assert!(std::panic::catch_unwind(||parse_to_nodes_graph(&graph(rows,cols,k,width,mask))).is_err());
        }
    }
    #[test]
    fn topk_lowered_graph_dfsim_child() {
        let Ok(dir)=std::env::var("TOPK_TEST_HEX_DIR") else {return;};
        use crate::compiler::passes::prepack_df_sim::{attach_prepack_df_simulation,PrepackDfSimConfig};
        let source=if std::env::var("TOPK_DENSE").is_ok() {graph(16,16,1,256,256)} else {graph(1,64,4,60,60)};
        let mut nodes=Downtiler::downtile_heterogeneous(parse_to_nodes_graph(&source),16);
        let mut adapters: Vec<Box<dyn crate::compiler::graph::nodes::Node>>=vec![];
        for n in &mut nodes {
            if let Some(reader)=n.as_any_mut().downcast_mut::<crate::compiler::graph::nodes::AddressReader>() {
                reader.file_path_id=123;
            }
            // Emulate an explicit frontend RetileRow, without the compiler hint.
            if let Some(gather)=n.as_any_mut().downcast_mut::<crate::compiler::graph::nodes::AccumRetile>() {gather.bf16_rows=false;}
            if let Some(map)=n.as_any_mut().downcast_mut::<Map>() {
                let middle=ChannelID::new();
                adapters.push(Box::new(crate::compiler::graph::nodes::Flatten::new(map.inputs[0],middle,vec![4])));
                map.inputs[0]=middle;
            }
        }
        nodes.extend(adapters);
        let mut builder=dam::simulation::ProgramBuilder::default();
        attach_prepack_df_simulation(&mut builder,&nodes,PrepackDfSimConfig {
            reader_hex_base_dir:Some(dir.into()),channel_capacity:1,..Default::default()
        }).unwrap();
        assert!(builder.initialize(Default::default()).unwrap().run(Default::default()).passed());
    }
    #[test]
    fn topk_end_to_end_lowered_graph_reads_scores_and_prints_oracle_masks() {
        let cases:serde_json::Value=serde_json::from_str(include_str!("../tests/data/topk_multihot.json")).unwrap();
        let rows=cases[0]["rows"].as_array().unwrap();
        let dir=std::env::temp_dir().join(format!("topk-pipeline-{}",std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let hex=rows.iter().flat_map(|r|r["tiles"].as_array().unwrap()).map(|s|s.as_str().unwrap()).collect::<Vec<_>>().join("\n");
        std::fs::write(dir.join("123.hex"),hex).unwrap();
        let output=std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact","simple_step_perf_parser::topk_tests::topk_lowered_graph_dfsim_child","--nocapture"])
            .env("TOPK_TEST_HEX_DIR",&dir).output().unwrap();
        std::fs::remove_dir_all(dir).unwrap();
        let stderr=String::from_utf8_lossy(&output.stderr);
        assert!(output.status.success(),"stdout={} stderr={stderr}",String::from_utf8_lossy(&output.stdout));
        let printed:Vec<_>=stderr.lines().filter(|line|line.contains("[hwsim-df Printer]")).collect();
        assert_eq!(printed.len(),3,"{stderr}");
        for (i,row) in rows.iter().enumerate() {
            let mask=u128::from_str_radix(row["mask"].as_str().unwrap(),16).unwrap();
            assert!(printed[i].contains(&format!("data: {mask}, upper: 0")),"{}",printed[i]);
            assert!(printed[i].contains(&format!("st: {i}, t_st: {i}")),"{}",printed[i]);
        }
        assert!(printed[2].ends_with("End"));
    }
    #[test]
    fn topk_dense_input_skips_gather_and_preserves_high_selector_bits() {
        let nodes=Downtiler::downtile_heterogeneous(parse_to_nodes_graph(&graph(16,16,1,256,256)),16);
        assert!(!nodes.iter().any(|n|n.as_any().is::<crate::compiler::graph::nodes::AccumRetile>()));
        let cases:serde_json::Value=serde_json::from_str(include_str!("../tests/data/topk_multihot.json")).unwrap();
        let rows=cases[12]["rows"].as_array().unwrap();
        let dir=std::env::temp_dir().join(format!("topk-dense-pipeline-{}",std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let hex=rows.iter().map(|r|r["tiles"].as_array().unwrap().iter().rev().map(|s|s.as_str().unwrap()).collect::<String>()).collect::<Vec<_>>().join("\n");
        std::fs::write(dir.join("123.hex"),hex).unwrap();
        let output=std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact","simple_step_perf_parser::topk_tests::topk_lowered_graph_dfsim_child","--nocapture"])
            .env("TOPK_TEST_HEX_DIR",&dir).env("TOPK_DENSE","1").output().unwrap();
        std::fs::remove_dir_all(dir).unwrap();
        let stderr=String::from_utf8_lossy(&output.stderr);
        assert!(output.status.success(),"stdout={} stderr={stderr}",String::from_utf8_lossy(&output.stdout));
        let printed:Vec<_>=stderr.lines().filter(|line|line.contains("[hwsim-df Printer]")).collect();
        assert_eq!(printed.len(),3,"{stderr}");
        assert!(printed[0].contains(&format!("data: 0, upper: {}",1u128<<127)),"{stderr}");
        assert!(printed[1].contains("data: 1, upper: 0"),"{stderr}");
        for i in 0..2 {assert!(printed[i].contains(&format!("st: {i}, t_st: {i}")),"{stderr}");}
    }
    #[test]
    fn topk_wire_tag_matches_step_tl() {
        use prost::Message;
        let f=ElemtoElemFunc {elem_elem_fn:Some(ElemElemFn::TopkMultihot(TopKMultihot {k:4,width:60,..Default::default()}))};
        assert_eq!(f.encode_to_vec(),[0x92,0x02,0x04,0x08,0x04,0x10,0x3c]);
    }
}
