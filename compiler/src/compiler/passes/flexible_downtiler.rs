use dam::channel::ChannelID;

use crate::compiler::graph::{
    function::Operation,
    nodes::{
        next_id, AddressReader, AddressWriter, Broadcast, Bufferize, Deparallelize, Map, Node,
        ParallelHelper, ParallelSync, Partition, Reassemble, RepeatStatic, Threshold,
    },
    tile::SymTileDim,
};

use super::downtiler::Downtiler;

/// Configuration for the flexible (dynamic-parallelism) downtiler pass.
pub struct FlexibleDowntilerConfig {
    pub hardware_tile_size: usize,
    pub lo_par_factor: usize,
    pub hi_par_factor: usize,
    /// Stream rank at which the Threshold node evaluates the tile count.
    pub threshold_rank: usize,
    /// If the count of tiles below `threshold_rank` >= this value, use `hi_par_factor`.
    pub threshold_value: usize,
}

pub struct FlexibleDowntiler;

#[cfg(test)]
mod chiplet_metadata_tests {
    use super::*;
    use crate::compiler::{graph::{nodes::ChipletPlacement, function::{BaseOp, TypelessFunction, ValueType}}, scalar::Scalar};

    #[test]
    fn chiplet_ownership_survives_flexible_gemm_helpers() {
        let a = ChannelID::new();
        let b = ChannelID::new();
        let c = ChannelID::new();
        let tile = [SymTileDim::Static(32), SymTileDim::Static(32)];
        let reader = |output, id, shard| {
            let mut r = AddressReader::new(ChannelID::new(), output, id, Scalar::FP32(0.0));
            r.tile_size = Some(tile.clone());
            r.tensor_shape_tiled = vec![SymTileDim::Static(4)];
            r.out_shape_tiled = vec![SymTileDim::Static(4)];
            r.stride_tiled = vec![SymTileDim::Static(1)];
            r.ragged = vec![false];
            r.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard, grid_rows: 0, grid_cols: 0 });
            r
        };
        let ar_a = reader(a, 0, 2);
        let ar_b = reader(b, 1, 3);
        let mut matmul = Map::new_with_tile_size(vec![a,b], c, TypelessFunction {
            operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])],
            n_inputs: 2, n_outputs: 1,
        }, tile.clone());
        matmul.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard: 4, grid_rows: 0, grid_cols: 0 });
        let mut aw = AddressWriter::new(c, 2, vec![SymTileDim::Static(4)], Scalar::FP32(0.0));
        aw.tile_size = Some(tile);
        aw.meta.chiplet_placement = Some(ChipletPlacement { domain: 7, shard: 5, grid_rows: 0, grid_cols: 0 });
        let nodes = build_flexible_gemm(&ar_a, &ar_b, &matmul, &aw, &FlexibleDowntilerConfig {
            hardware_tile_size: 16, lo_par_factor: 1, hi_par_factor: 2, threshold_rank: 1, threshold_value: 4,
        });
        assert!(nodes.len() > 4);
        for node in &nodes { assert!(node.get_meta().chiplet_placement.is_some(), "missing ownership: {node:?}"); }
        for node in &nodes {
            let want = if node.as_any().is::<Threshold>() { Some(2) }
                else if node.as_any().is::<Reassemble>() { Some(5) } else { None };
            if let Some(shard) = want { assert_eq!(node.get_meta().chiplet_placement, Some(ChipletPlacement { domain: 7, shard, grid_rows: 0, grid_cols: 0 })); }
        }
    }
}

impl FlexibleDowntiler {
    /// Transform a graph by replacing each MatmulT GEMM with a dynamically-routed
    /// pair of downtiled subgraphs selected by a Threshold predicate.
    ///
    /// The input graph is expected to have the standard structure:
    ///   AddressReader(A) ─┐
    ///                     ├─ Map(MatmulT) ─ AddressWriter(C)
    ///   AddressReader(B) ─┘
    ///
    /// Each such GEMM is replaced with:
    ///   AR(A) → Threshold → Broadcast(pred) → Partition(A) ──┬── Downtile(lo) ──┬── Reassemble → AW(C)
    ///   AR(B) ─────────────────────────────→ Partition(B) ──┤                   │
    ///                                                        └── Downtile(hi) ──┘
    pub fn run(
        graph: Vec<Box<dyn Node>>,
        config: &FlexibleDowntilerConfig,
    ) -> Vec<Box<dyn Node>> {
        let matmul_indices = find_matmul_nodes(&graph);

        if matmul_indices.is_empty() {
            return graph;
        }

        let mut result: Vec<Box<dyn Node>> = Vec::new();
        let mut consumed: Vec<bool> = vec![false; graph.len()];

        for &matmul_idx in &matmul_indices {
            let matmul_node = graph[matmul_idx]
                .as_any()
                .downcast_ref::<Map>()
                .unwrap();
            let matmul_inputs = matmul_node.get_inputs();
            let matmul_output = matmul_node.get_outputs()[0];

            // Find the two AddressReaders feeding A and B
            let (ar_a_idx, ar_b_idx) =
                find_address_readers(&graph, matmul_inputs[0], matmul_inputs[1]);
            // Find the AddressWriter consuming C
            let aw_idx = find_address_writer(&graph, matmul_output);

            consumed[matmul_idx] = true;
            consumed[ar_a_idx] = true;
            consumed[ar_b_idx] = true;
            consumed[aw_idx] = true;

            let ar_a = graph[ar_a_idx]
                .as_any()
                .downcast_ref::<AddressReader>()
                .unwrap();
            let ar_b = graph[ar_b_idx]
                .as_any()
                .downcast_ref::<AddressReader>()
                .unwrap();
            let aw = graph[aw_idx]
                .as_any()
                .downcast_ref::<AddressWriter>()
                .unwrap();

            let flexible_nodes = build_flexible_gemm(
                ar_a, ar_b, matmul_node, aw, config,
            );
            result.extend(flexible_nodes);
        }

        // Keep all unconsumed nodes
        for (i, node) in graph.into_iter().enumerate() {
            if !consumed[i] {
                result.push(node);
            }
        }

        result
    }
}

fn find_matmul_nodes(graph: &[Box<dyn Node>]) -> Vec<usize> {
    graph
        .iter()
        .enumerate()
        .filter_map(|(i, n)| {
            let map = n.as_any().downcast_ref::<Map>()?;
            if map.func.operations.len() == 1 {
                if let Operation::MatmulT(_, _) = &map.func.operations[0].0 {
                    return Some(i);
                }
            }
            None
        })
        .collect()
}

fn find_address_readers(
    graph: &[Box<dyn Node>],
    a_channel: ChannelID,
    b_channel: ChannelID,
) -> (usize, usize) {
    let mut a_idx = None;
    let mut b_idx = None;
    for (i, n) in graph.iter().enumerate() {
        if n.get_outputs().contains(&a_channel) {
            a_idx = Some(i);
        }
        if n.get_outputs().contains(&b_channel) {
            b_idx = Some(i);
        }
    }
    (
        a_idx.expect("AddressReader for A not found"),
        b_idx.expect("AddressReader for B not found"),
    )
}

fn find_address_writer(graph: &[Box<dyn Node>], output_channel: ChannelID) -> usize {
    graph
        .iter()
        .position(|n| n.get_inputs().contains(&output_channel))
        .expect("AddressWriter for C not found")
}

/// Build the full flexible GEMM subgraph for a single MatmulT operation.
fn build_flexible_gemm(
    ar_a: &AddressReader,
    ar_b: &AddressReader,
    matmul: &Map,
    aw: &AddressWriter,
    config: &FlexibleDowntilerConfig,
) -> Vec<Box<dyn Node>> {
    // Reconstruct the base GEMM graph for downtiling
    let make_base_gemm = || -> Vec<Box<dyn Node>> {
        let mut a_clone = ar_a.clone();
        let a_out = ChannelID::new();
        a_clone.output = a_out;

        let mut b_clone = ar_b.clone();
        let b_out = ChannelID::new();
        // b_clone.input = ChannelID::new();
        b_clone.output = b_out;

        let mut m_clone = matmul.clone();
        let c_out = ChannelID::new();
        m_clone.inputs = vec![a_out, b_out];
        m_clone.output = c_out;

        let mut w_clone = aw.clone();
        w_clone.input = c_out;
        // w_clone.output = ChannelID::new();

        vec![
            Box::new(a_clone) as Box<dyn Node>,
            Box::new(b_clone),
            Box::new(m_clone),
            Box::new(w_clone),
        ]
    };

    // Downtile both paths
    let lo_all = Downtiler::downtile_uniform(
        make_base_gemm(),
        config.hardware_tile_size,
        config.lo_par_factor,
    );
    let hi_all = Downtiler::downtile_uniform(
        make_base_gemm(),
        config.hardware_tile_size,
        config.hi_par_factor,
    );

    let (a_lo_ins, b_lo_ins, c_lo_outs, lo_internal) = extract_subgraph(lo_all);
    let (a_hi_ins, b_hi_ins, c_hi_outs, hi_internal) = extract_subgraph(hi_all);

    // Keep the original top-level AddressReader/Writer nodes but rewire channels
    let top_a_out = ChannelID::new();
    let mut top_ar_a = ar_a.clone();
    top_ar_a.output = top_a_out;

    let top_b_out = ChannelID::new();
    let mut top_ar_b = ar_b.clone();
    top_ar_b.output = top_b_out;

    // Threshold on A stream
    let thresh_data = ChannelID::new();
    let thresh_pred = ChannelID::new();
    let mut threshold = Threshold::new(
        top_a_out,
        thresh_data,
        thresh_pred,
        config.threshold_rank,
        config.threshold_value,
    );

    // PMU (Bufferize + RepeatStatic) on the Threshold data output path
    let buf_token_out = ChannelID::new();
    let buf_token_in = ChannelID::new();
    let buf_data_out = ChannelID::new();
    let tile_size = ar_a.tile_size.clone().unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);
    let mut pmu = Bufferize::new_inlined_streamify_with_tile_size(
        vec![thresh_data],
        vec![buf_token_out],
        vec![buf_token_in],
        vec![buf_data_out],
        config.threshold_rank,
        vec![],
        false,
        None,
        next_id(),
        tile_size.clone(),
    );
    let mut pmu_rpt = RepeatStatic::new_with_tile_size(
        buf_token_out,
        1,
        buf_token_in,
        tile_size,
    );

    // Broadcast predicate → partition_a, partition_b, reassemble
    let pred_a = ChannelID::new();
    let pred_b = ChannelID::new();
    let pred_reassemble = ChannelID::new();
    let mut bc_pred = Broadcast::new(thresh_pred, vec![pred_a, pred_b, pred_reassemble]);

    // Partition A and B
    let a_lo = ChannelID::new();
    let a_hi = ChannelID::new();
    let mut part_a = Partition::new(buf_data_out, pred_a, vec![a_lo, a_hi], 2, 0);

    let b_lo = ChannelID::new();
    let b_hi = ChannelID::new();
    let mut part_b = Partition::new(top_b_out, pred_b, vec![b_lo, b_hi], 2, 0);

    // Split trees
    let mut split_a_lo = build_split_tree(a_lo, &a_lo_ins);
    let mut split_b_lo = build_split_tree(b_lo, &b_lo_ins);
    let mut split_a_hi = build_split_tree(a_hi, &a_hi_ins);
    let mut split_b_hi = build_split_tree(b_hi, &b_hi_ins);

    // Merge trees
    let (c_lo_merged, mut merge_lo) = build_merge_tree(&c_lo_outs);
    let (c_hi_merged, mut merge_hi) = build_merge_tree(&c_hi_outs);

    // Final Reassemble (predicate-driven)
    let c_out = ChannelID::new();
    let mut reassemble = Reassemble::new(
        vec![c_lo_merged, c_hi_merged],
        pred_reassemble,
        c_out,
        config.threshold_rank,
        2,
        vec![0, 1],
        0,
        1,
    );

    // Output writer
    // Routing helpers belong to their data emitter; output merges belong to the writer.
    threshold.meta = ar_a.meta.clone();
    pmu.meta = ar_a.meta.clone();
    pmu_rpt.meta = ar_a.meta.clone();
    bc_pred.meta = ar_a.meta.clone();
    part_a.meta = ar_a.meta.clone();
    part_b.meta = ar_b.meta.clone();
    reassemble.meta = aw.meta.clone();
    for child in split_a_lo.iter_mut().chain(split_a_hi.iter_mut()) {
        *child.get_meta_mut() = ar_a.meta.clone();
    }
    for child in split_b_lo.iter_mut().chain(split_b_hi.iter_mut()) {
        *child.get_meta_mut() = ar_b.meta.clone();
    }
    for child in merge_lo.iter_mut().chain(merge_hi.iter_mut()) {
        *child.get_meta_mut() = aw.meta.clone();
    }
    let mut top_aw = aw.clone();
    top_aw.input = c_out;

    // Assemble the full graph
    let mut nodes: Vec<Box<dyn Node>> = vec![
        Box::new(top_ar_a),
        Box::new(top_ar_b),
        Box::new(threshold),
        Box::new(pmu),
        Box::new(pmu_rpt),
        Box::new(bc_pred),
        Box::new(part_a),
        Box::new(part_b),
    ];
    nodes.extend(split_a_lo);
    nodes.extend(split_b_lo);
    nodes.extend(lo_internal);
    nodes.extend(merge_lo);
    nodes.extend(split_a_hi);
    nodes.extend(split_b_hi);
    nodes.extend(hi_internal);
    nodes.extend(merge_hi);
    nodes.push(Box::new(reassemble));
    nodes.push(Box::new(top_aw));
    nodes
}

/// Extract boundary channels and internal nodes from a downtiled GEMM subgraph.
/// Returns (a_input_channels, b_input_channels, c_output_channels, internal_nodes).
fn extract_subgraph(
    downtiled: Vec<Box<dyn Node>>,
) -> (Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>) {
    let mut a_ins = vec![];
    let mut b_ins = vec![];
    let mut c_outs = vec![];
    let mut internal = vec![];
    for n in downtiled {
        if let Some(ar) = n.as_any().downcast_ref::<AddressReader>() {
            if ar.file_path_id == 0 {
                a_ins.push(ar.output);
            } else {
                b_ins.push(ar.output);
            }
        } else if let Some(aw) = n.as_any().downcast_ref::<AddressWriter>() {
            c_outs.push(aw.input);
        } else {
            internal.push(n);
        }
    }
    (a_ins, b_ins, c_outs, internal)
}

/// Build a ParallelHelper + ParallelSync tree that splits 1 stream into N targets.
/// Each level produces a ParallelHelper (round-robin 1→2 splitter) followed by
/// a ParallelSync (2→2 synchronization barrier, BSV `mkParallelize`).
/// For N=1, uses a Broadcast(1→1) to create the channel connection.
/// Supports arbitrary N >= 1 (not limited to powers of two).
pub fn build_split_tree(input: ChannelID, targets: &[ChannelID]) -> Vec<Box<dyn Node>> {
    let n = targets.len();
    assert!(n >= 1);
    if n == 1 {
        return vec![Box::new(Broadcast::new(input, vec![targets[0]]))];
    }
    if n == 2 {
        let ph_a = ChannelID::new();
        let ph_b = ChannelID::new();
        return vec![
            Box::new(ParallelHelper::new(input, ph_a, ph_b)),
            Box::new(ParallelSync::new(ph_a, ph_b, targets[0], targets[1])),
        ];
    }
    let ph_a = ChannelID::new();
    let ph_b = ChannelID::new();
    let sync_a = ChannelID::new();
    let sync_b = ChannelID::new();
    let mut nodes: Vec<Box<dyn Node>> = vec![
        Box::new(ParallelHelper::new(input, ph_a, ph_b)),
        Box::new(ParallelSync::new(ph_a, ph_b, sync_a, sync_b)),
    ];
    let mid = (n + 1) / 2;
    let left = &targets[..mid];
    let right = &targets[mid..];
    nodes.extend(build_split_tree(sync_a, left));
    nodes.extend(build_split_tree(sync_b, right));
    nodes
}

/// Build a Deparallelize tree that merges N source streams into 1.
/// For N=1, returns the source directly (no nodes needed).
pub fn build_merge_tree(sources: &[ChannelID]) -> (ChannelID, Vec<Box<dyn Node>>) {
    let n = sources.len();
    assert!(n >= 1 && n.is_power_of_two());
    if n == 1 {
        return (sources[0], vec![]);
    }
    if n == 2 {
        let out = ChannelID::new();
        return (
            out,
            vec![Box::new(Deparallelize::new(vec![sources[0], sources[1]], out))],
        );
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
