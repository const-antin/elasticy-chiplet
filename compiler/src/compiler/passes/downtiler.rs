use core::panic;
use std::{assert_eq, collections::{HashMap, HashSet}, println, todo, vec};

use dam::channel::ChannelID;

use crate::compiler::{
    graph::{
        function::{BaseOp, Operation::{self, RetileRow}, TypelessFunction, ValueType}, node_visitor::NodeVisitor, nodes::{self, AccumRetileAxis, Bufferize, BufferizeAccumFn, Deparallelize, EagerMerge, Node, Parallelize, PromoteOuter, Reshape, RetileConfig, next_id}, tile::SymTileDim::{self, Static},
    }, df::operators::Passthrough, scalar::Scalar,
};

/// Does `edge` descend from a `TakeLast` anywhere upstream?
///
/// `TakeLast` selects on `t_st` and forwards `st` completely untouched (see
/// `nodes::TakeLast`'s doc: `rank` "is compared against `t_st`, never `st`"),
/// so every tile downstream of one carries the `Scan`'s per-step PHYSICAL
/// rollover count in `st` rather than a logical level structure. The op it
/// replaces in FlashAttention -- `BinaryMapAccum(rank=1)` -- consumed the
/// scanned axis and emitted an `st` consistent with the reduced stream, so
/// nothing downstream had to care. `TakeLast` deliberately does not, to avoid
/// duplicating `Scan`'s fold.
///
/// A `Map` combining such an operand with one that carries genuine logical
/// levels (a weight reader, say) is therefore comparing two different kinds
/// of quantity, and the strict `st1 == st2` check fires on a difference that
/// means nothing -- this is what killed the FlashAttention decode layer at
/// its `o_proj` matmul.
pub(crate) fn descends_from_take_last(nodes: &[Box<dyn Node>], edge: ChannelID) -> bool {
    let mut producer_of: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, n) in nodes.iter().enumerate() {
        for out in n.get_outputs() {
            producer_of.insert(out, idx);
        }
    }
    let mut seen: HashSet<ChannelID> = HashSet::new();
    let mut stack = vec![edge];
    while let Some(e) = stack.pop() {
        if !seen.insert(e) {
            continue;
        }
        let Some(&prod_idx) = producer_of.get(&e) else {
            continue;
        };
        let producer = &nodes[prod_idx];
        if producer.as_any().downcast_ref::<nodes::TakeLast>().is_some() {
            return true;
        }
        stack.extend(producer.get_inputs());
    }
    false
}

/// Precompute the set of all edges reachable downstream from any `TakeLast`
/// node in a single O(V + E) forward pass.
fn edges_descending_from_take_last(nodes: &[Box<dyn Node>]) -> HashSet<ChannelID> {
    let mut reachable: HashSet<ChannelID> = HashSet::new();
    let mut stack: Vec<ChannelID> = Vec::new();
    for n in nodes {
        if n.as_any().downcast_ref::<nodes::TakeLast>().is_some() {
            for out in n.get_outputs() {
                if reachable.insert(out) {
                    stack.push(out);
                }
            }
        }
    }
    if stack.is_empty() {
        return reachable;
    }

    let mut consumers_of: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (idx, n) in nodes.iter().enumerate() {
        for inp in n.get_inputs() {
            consumers_of.entry(inp).or_default().push(idx);
        }
    }

    let mut visited_nodes: Vec<bool> = vec![false; nodes.len()];
    while let Some(e) = stack.pop() {
        let Some(consumers) = consumers_of.get(&e) else {
            continue;
        };
        for &cons_idx in consumers {
            if visited_nodes[cons_idx] {
                continue;
            }
            visited_nodes[cons_idx] = true;
            for out in nodes[cons_idx].get_outputs() {
                if reachable.insert(out) {
                    stack.push(out);
                }
            }
        }
    }
    reachable
}

#[cfg(test)]
mod size_hint_tests {
    use super::*;

    #[test]
    fn tiled_cache_walk_reads_each_physical_address_once() {
        // Include asymmetric K/V tiles, multiple blocks and KV heads, and
        // transposed walks. Checking only beat counts misses stride aliases.
        for (rows, cols) in [(16,64), (64,16), (32,48), (8,64)] {
            for transposed in [false, true] {
                let output = ChannelID::new();
                let reader = nodes::AddressReader::new_with_tile_size(output, 0,
                    [Static(rows), Static(cols)], vec![Static(2), Static(16)],
                    vec![Static(16), Static(1)], vec![Static(2), Static(16)],
                    transposed, Scalar::FP32(0.0));
                let lowered = Downtiler::downtile(vec![Box::new(reader)],16);
                let r = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::AddressReader>()).unwrap();
                let shape = crate::compiler::graph::tile::to_usize_vec(&r.out_shape_tiled).unwrap();
                let stride = crate::compiler::graph::tile::to_usize_vec(&r.stride_tiled).unwrap();
                assert_eq!(shape.len(),stride.len());
                let mut addresses=vec![0];
                for (extent,step) in shape.into_iter().zip(stride) {
                    addresses=addresses.into_iter().flat_map(|base| (0..extent).map(move |i| base+i*step)).collect();
                }
                addresses.sort_unstable();
                let beats=2*16*((rows+15)/16)*((cols+15)/16);
                assert_eq!(addresses,(0..beats).collect::<Vec<_>>(),"{rows}x{cols}, transpose={transposed}");
            }
        }
    }

    #[test]
    fn single_physical_row_broadcast_does_not_materialize_mask_stream() {
        for rows in [2, 8, 16] {
            for cols in [16, 32] {
                for mask_first in [false, true] {
                    let mask = ChannelID::new();
                    let scores = ChannelID::new();
                    let output = ChannelID::new();
                    let inputs = if mask_first { vec![mask, scores] } else { vec![scores, mask] };
                    let mut map = nodes::Map::new_with_tile_size(inputs.clone(), output,
                        TypelessFunction { operations: vec![(Operation::Add(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float)), vec![0])],
                            n_inputs: 2, n_outputs: 1 }, [Static(rows), Static(cols)]);
                    map.st_from_input = Some(if mask_first { 1 } else { 0 });
                    let graph: Vec<Box<dyn Node>> = vec![Box::new(map.clone())];
                    let mut pass = Downtiler::new(16, &graph);
                    pass.original_tile_sizes.insert(mask, [Static(1), Static(cols)]);
                    pass.original_tile_sizes.insert(scores, [Static(rows), Static(cols)]);
                    let lowered = pass.handle_implicit_broadcast_map_elementwise(&map);
                    assert_eq!(lowered.len(), 1, "single-row physical broadcast must stream");
                    let emitted = lowered[0].as_any().downcast_ref::<nodes::Map>().unwrap();
                    assert_eq!(emitted.inputs, inputs);
                    assert_eq!(emitted.output, output);
                    assert_eq!(emitted.st_from_input, map.st_from_input);
                    assert_eq!(emitted.tile_size, Some([Static(16), Static(16)]));
                }
            }
        }
    }

    #[test]
    fn multiple_physical_rows_still_replay_complete_rows() {
        let mask = ChannelID::new();
        let scores = ChannelID::new();
        let map = nodes::Map::new_with_tile_size(vec![mask, scores], ChannelID::new(),
            TypelessFunction { operations: vec![], n_inputs: 2, n_outputs: 1 },
            [Static(32), Static(32)]);
        let graph: Vec<Box<dyn Node>> = vec![Box::new(map.clone())];
        let mut pass = Downtiler::new(16, &graph);
        pass.original_tile_sizes.insert(mask, [Static(1), Static(32)]);
        pass.original_tile_sizes.insert(scores, [Static(32), Static(32)]);
        let lowered = pass.handle_implicit_broadcast_map_elementwise(&map);
        let buffer = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::Bufferize>()).unwrap();
        assert_eq!(buffer.rank, 1);
        assert_eq!(buffer.size_hint, Some(2));
        assert_eq!(lowered.iter().filter(|n| n.as_any().is::<nodes::RepeatStatic>()).count(), 1);
    }

    #[test]
    fn gqa_query_replay_capacity_is_independent_of_sequence_length() {
        for count in [16, 1024] {
            let input = ChannelID::new();
            let output = ChannelID::new();
            let tile = [Static(8), Static(64)];
            let reader = nodes::AddressReader::new_with_tile_size(input, 0, tile.clone(),
                vec![Static(1)], vec![Static(1)], vec![Static(1)], false, Scalar::FP32(0.0));
            let repeat = nodes::RepeatStatic::new_with_tile_size(input, count, output, tile);
            let graph: Vec<Box<dyn Node>> = vec![Box::new(reader), Box::new(repeat)];
            let lowered = Downtiler::downtile(graph, 16);
            let buffers: Vec<_> = lowered.iter().filter_map(|n| n.as_any().downcast_ref::<nodes::Bufferize>()).collect();
            assert_eq!(buffers.len(), 1);
            assert_eq!(buffers[0].rank, 2);
            assert_eq!(buffers[0].size_hint, Some(4));
        }
    }

    #[test]
    fn chunk_merge_max_stays_on_cu_with_restored_tile_axes() {
        let input = ChannelID::new();
        let output = ChannelID::new();
        let init = Scalar::FP32(f32::from_bits(0xff7f0000));
        let accum = nodes::Accum::new_with_tile_size(
            vec![input], output,
            TypelessFunction {
                operations: vec![(Operation::Max(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float)), vec![0])],
                n_inputs: 2, n_outputs: 1,
            },
            1, init.clone(), [Static(1), Static(1)],
        );
        let graph: Vec<Box<dyn Node>> = vec![Box::new(accum.clone())];
        let mut pass = Downtiler::new(16, &graph);
        let lowered = pass.visit_accum(&accum)
            .downcast::<Vec<Box<dyn Node>>>().unwrap();
        assert_eq!(lowered.len(), 3);
        let max = lowered[0].as_any().downcast_ref::<nodes::Accum>().unwrap();
        assert!(matches!(max.fold.operations[0].0, Operation::Max(..)));
        assert_eq!(max.init, init);
        assert_eq!(max.rank, 3);
        let first = lowered[1].as_any().downcast_ref::<nodes::Promote>().unwrap();
        let second = lowered[2].as_any().downcast_ref::<nodes::Promote>().unwrap();
        assert_eq!(first.rank, 0);
        assert_eq!(second.rank, 0);
        assert_eq!(lowered[1].get_inputs(), vec![max.output]);
        assert_eq!(lowered[2].get_inputs(), lowered[1].get_outputs());
        assert_eq!(lowered[2].get_outputs(), pass.channel_map[&output]);
    }

    #[test]
    fn passthrough_streamify_materializes_singleton_axis() {
        let input = ChannelID::new();
        let output = ChannelID::new();
        let token = ChannelID::new();
        let mut buffer = nodes::Bufferize::new_inlined_streamify_with_tile_size(
            vec![input], vec![token], vec![token], vec![output], 1,
            vec![], false, None, next_id(), [Static(1), Static(1)]);
        buffer.passthrough = true;
        buffer.token_promotes_t_st_level = true;
        let graph: Vec<Box<dyn Node>> = vec![Box::new(buffer.clone())];
        let mut pass = Downtiler::new(16, &graph);
        let lowered = pass.visit_bufferize(&buffer)
            .downcast::<Vec<Box<dyn Node>>>().unwrap();
        assert_eq!(lowered.len(), 2);
        let fifo = lowered[0].as_any().downcast_ref::<nodes::Bufferize>().unwrap();
        assert!(fifo.passthrough);
        let promote = lowered[1].as_any().downcast_ref::<nodes::Promote>().unwrap();
        assert_eq!(promote.rank, 3);
        assert_eq!(lowered[1].get_inputs(), fifo.data_outputs);
        assert_eq!(lowered[1].get_outputs(), pass.channel_map[&output]);
        // The following frontend Flatten lowers to rank 3. Their composition
        // must preserve every physical stop, including per-head boundaries.
        for stop in 0..8 {
            let promoted = stop + usize::from(stop >= promote.rank);
            let flattened = promoted - usize::from(promoted >= 3);
            assert_eq!(flattened, stop);
        }
    }

    #[test]
    fn pmu_size_hint_counts_physical_entries_without_truncation() {
        let graph = vec![];
        let pass = Downtiler::new(16, &graph);
        for (rank, rows, cols, expected) in [
            (1, 32, 48, Some(3)), (2, 32, 48, Some(6)),
            (1, 17, 33, Some(3)), (2, 17, 33, Some(6)),
            (2, 1, 1, Some(1)), (0, 32, 48, None), (3, 32, 48, None),
            (2, 0, 48, None), (1, 32, 0, None),
            (1, 16, 1_048_560, Some(65535)), (1, 16, 1_048_576, None),
            (2, 4096, 4096, None), (2, usize::MAX, usize::MAX, None),
        ] {
            assert_eq!(pass.bufferize_size_hint(rank, &[Static(rows), Static(cols)]), expected,
                "rank {rank}, logical {rows}x{cols}");
        }
        let dynamic = SymTileDim::Dynamic(symbolica::parse!("size_hint_extent"));
        for rank in [1, 2] {
            assert_eq!(pass.bufferize_size_hint(rank, &[dynamic.clone(), Static(48)]), None);
            assert_eq!(pass.bufferize_size_hint(rank, &[Static(32), dynamic.clone()]), None);
        }
    }
}

#[cfg(test)]
mod kv_cache_metadata_tests {
    use super::*;

    fn scalar_triggered_reader(transposed: bool) -> Vec<Box<dyn Node>> {
        let input = ChannelID::new(); let output = ChannelID::new();
        vec![
            Box::new(nodes::SelectGen::new_with_tile_size(input, 0, [Static(1),Static(1)], vec![Static(6)], true)),
            Box::new(nodes::AddressReaderRef::new_with_tile_size(input, output, 1, [Static(32),Static(16)], transposed,
                vec![Static(0)], vec![Static(0)], vec![Static(0)], 0, Scalar::FP32(0.0))),
        ]
    }

    #[test]
    fn shuffle_scalar_addresses_trigger_every_weight_tile() {
        let lowered = Downtiler::downtile(scalar_triggered_reader(false), 16);
        let reader = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::AddressReaderRef>()).unwrap();
        assert_eq!(reader.trigger_rank, 0, "scalar address st0 must trigger a full tile load");
        assert_eq!(reader.out_shape_tiled, vec![Static(0), Static(2), Static(1)]);
    }

    #[test]
    fn shuffle_transposed_weight_reader_swaps_physical_walk_axes() {
        let lowered = Downtiler::downtile(scalar_triggered_reader(true), 16);
        let reader = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::AddressReaderRef>()).unwrap();
        assert_eq!(reader.out_shape_tiled, vec![Static(0), Static(1), Static(2)]);
        assert_eq!(reader.tensor_shape_tiled, vec![Static(0), Static(1), Static(2)]);
        assert_eq!(reader.stride_tiled, vec![Static(0), Static(1), Static(1)]);
    }

    #[test]
    fn shuffle_scalar_expert_ids_repeat_without_tensor_buffering() {
        let data = ChannelID::new(); let count = ChannelID::new(); let output = ChannelID::new();
        let scalar = [Static(1), Static(1)]; let tensor = [Static(16), Static(16)];
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::SelectGen::new_with_tile_size(data, 0, scalar.clone(), vec![Static(3)], true)),
            Box::new(nodes::AddressReader::new_with_tile_size(count, 1, tensor.clone(), vec![Static(1), Static(3)], vec![Static(1), Static(1)], vec![Static(1), Static(3)], false, Scalar::FP32(0.0))),
            Box::new(nodes::RepeatRef::new_with_tile_size(data, count, output, 0, scalar.clone())),
        ];
        assert!(compute_select_channels(&graph).contains(&output));
        let lowered = Downtiler::downtile(graph, 16);
        assert!(!lowered.iter().any(|n| n.as_any().is::<nodes::Bufferize>()));
        let repeat = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::RepeatRef>()).unwrap();
        assert_eq!(repeat.rank, 2);
        assert_eq!(repeat.tile_size, Some(scalar));
    }

    #[test]
    fn data_repeat_ref_rewrites_replayed_logical_boundaries() {
        let input = ChannelID::new();
        let reference = ChannelID::new();
        let output = ChannelID::new();
        let tile = [Static(16), Static(16)];
        let reader = nodes::AddressReader::new_with_tile_size(input, 0, tile.clone(),
            vec![Static(1), Static(1), Static(1)],
            vec![Static(0), Static(1), Static(1)],
            vec![Static(1), Static(1), Static(1)], false, Scalar::FP32(0.0));
        let count = nodes::AddressReader::new_with_tile_size(reference, 1, tile.clone(),
            vec![Static(1), Static(3), Static(1), Static(1)],
            vec![Static(0), Static(1), Static(1), Static(1)],
            vec![Static(1), Static(3), Static(1), Static(1)], false, Scalar::FP32(0.0));
        let repeat = nodes::RepeatRef::new_with_tile_size(input, reference, output, 0, tile);
        let graph: Vec<Box<dyn Node>> = vec![Box::new(reader), Box::new(count), Box::new(repeat)];
        let lowered = Downtiler::downtile(graph, 16);
        let repeat = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::RepeatRef>())
            .expect("lowered reference replay");
        let replay = lowered.iter().filter_map(|n| n.as_any().downcast_ref::<nodes::Bufferize>())
            .find(|n| n.token_outputs.contains(&repeat.input)).expect("data RepeatRef must be buffered");
        assert!(replay.token_promotes_t_st_level,
            "retaining the stored boundary marks every replay as a final Scan tile");
        assert_eq!(replay.rank, 2);
    }

    #[test]
    fn metadata_counter_does_not_skip_scan_lowering() {
        let data = ChannelID::new();
        let ctr = ChannelID::new();
        let output = ChannelID::new();
        let prior = ChannelID::new();
        let tile = [Static(1), Static(1)];
        let fold = TypelessFunction {
            operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float),
                BaseOp::Variable(1, ValueType::Float)), vec![0])],
            n_inputs: 2, n_outputs: 1,
        };
        let mut scan = nodes::Scan::new_with_loop_fields(data, ctr, output, prior,
            fold, Some(nodes::SelectInit { value: Scalar::FP32(0.0), st: 1, t_st: 0 }),
            4, None, None, true, Some(tile.clone()));
        scan.meta.out_shape = Some(vec![Static(1), Static(4)]);
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::SelectGen::new_with_tile_size(data, 90, tile.clone(), vec![Static(1), Static(4)], true)),
            Box::new(nodes::SelectGen::new_with_tile_size(ctr, 91, tile, vec![Static(1)], true)),
            Box::new(scan),
        ];
        let control = compute_select_channels(&graph);
        assert!(!control.contains(&output));
        assert!(!control.contains(&prior));
        let lowered = Downtiler::downtile(graph, 16);
        assert!(!lowered.iter().any(|n| n.as_any().is::<nodes::Scan>()));
        assert_eq!(lowered.iter().filter(|n| n.as_any().is::<nodes::Select>()).count(), 1);
    }

    #[test]
    fn mixed_scalar_tensor_map_is_not_a_selector_stream() {
        let scalar = ChannelID::new();
        let tensor = ChannelID::new();
        let output = ChannelID::new();
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::SelectGen::new(scalar, 90, true)),
            Box::new(nodes::Map::new(vec![scalar, tensor], output, TypelessFunction {
                operations: vec![], n_inputs: 2, n_outputs: 1,
            })),
        ];
        assert!(!compute_select_channels(&graph).contains(&output));
    }

    fn metadata_driven_reader() -> (Vec<Box<dyn Node>>, ChannelID) {
        let idx = ChannelID::new();
        let seq_len = ChannelID::new();
        let output = ChannelID::new();
        let scalar_tile = [SymTileDim::Static(1), SymTileDim::Static(1)];
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::SelectGen::new_with_tile_size(
                idx, 1, scalar_tile.clone(), vec![SymTileDim::Static(1)], true,
            )),
            Box::new(nodes::SelectGen::new_with_tile_size(
                seq_len, 2, scalar_tile, vec![SymTileDim::Static(1)], true,
            )),
            Box::new(nodes::IndexedRangeReader::new(
                idx, seq_len, 0, output, 3,
                Some([SymTileDim::Static(32), SymTileDim::Static(16)]),
                false, vec![SymTileDim::Static(0)], vec![SymTileDim::Static(0)],
                vec![SymTileDim::Static(0)], Scalar::FP32(0.0), 0, 0,
            )),
        ];
        (graph, output)
    }

    #[test]
    fn kv_cache_read_output_is_tensor_despite_metadata_inputs() {
        let (graph, output) = metadata_driven_reader();
        assert!(!compute_select_channels(&graph).contains(&output));
    }

    #[test]
    fn kv_cache_read_with_metadata_inputs_gets_physical_tile_axes() {
        let (graph, _) = metadata_driven_reader();
        let lowered = Downtiler::downtile(graph, 16);
        let reader = lowered.iter().find_map(|node| {
            node.as_any().downcast_ref::<nodes::IndexedRangeReader>()
        }).unwrap();
        assert_eq!(reader.tile_size, Some([SymTileDim::Static(16), SymTileDim::Static(16)]));
        assert_eq!(reader.out_shape_tiled, vec![
            SymTileDim::Static(0), SymTileDim::Static(2), SymTileDim::Static(1),
        ]);
    }

    #[test]
    fn kv_cache_write_with_metadata_payload_still_gets_physical_tile_axes() {
        let channels = [ChannelID::new(), ChannelID::new(), ChannelID::new()];
        let mut graph: Vec<Box<dyn Node>> = channels.iter().enumerate().map(|(i, ch)| {
            Box::new(nodes::SelectGen::new_with_tile_size(
                *ch, i, [SymTileDim::Static(1), SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)], true,
            )) as Box<dyn Node>
        }).collect();
        graph.push(Box::new(nodes::IndexedRangeWriter::new(
            channels[0], channels[1], 0, 1, channels[2], 4,
            Some([SymTileDim::Static(32), SymTileDim::Static(16)]),
            vec![SymTileDim::Static(8), SymTileDim::Static(1)],
            0, Scalar::U64(0), None, None, 0,
        )));
        let lowered = Downtiler::downtile(graph, 16);
        let writer = lowered.iter().find_map(|node| {
            node.as_any().downcast_ref::<nodes::IndexedRangeWriter>()
        }).unwrap();
        assert_eq!(writer.tile_size, Some([SymTileDim::Static(16), SymTileDim::Static(16)]));
        assert_eq!(writer.tensor_shape_tiled, vec![
            SymTileDim::Static(8), SymTileDim::Static(1),
            SymTileDim::Static(2), SymTileDim::Static(1),
        ]);
        assert_eq!((writer.scale_row, writer.scale_col), (Some(2), Some(1)));
    }
}

/// Which of a `Scan`'s two taps an edge ultimately comes from.
#[derive(PartialEq, Eq, Clone, Copy, Debug)]
pub(crate) enum ScanTap {
    /// `output_prior` -- the pre-fold value, one step "behind" the real
    /// per-step operand it gets folded against.
    Prior,
    /// `output` -- this step's post-fold running value.
    Next,
}

/// Trace an edge back through any `Broadcast` passthroughs to find its
/// ultimate producer, then report which `Scan` tap it came from (see
/// `resolve_binarymap_st_provenance`'s doc for why the distinction
/// matters). `None` means the edge does not originate at a `Scan` at all,
/// i.e. it is a real per-step source (a reader, a matmul, ...) carrying the
/// genuine stop-token structure of the stream.
fn traces_to_scan_tap_with_map(
    nodes: &[Box<dyn Node>],
    producer_of: &HashMap<ChannelID, usize>,
    mut edge: ChannelID,
) -> Option<ScanTap> {
    let mut seen: HashSet<ChannelID> = HashSet::new();
    while seen.insert(edge) {
        let &prod_idx = producer_of.get(&edge)?;
        let producer = &nodes[prod_idx];
        if let Some(bc) = producer.as_any().downcast_ref::<nodes::Broadcast>() {
            edge = bc.input;
            continue;
        }
        if let Some(scan) = producer.as_any().downcast_ref::<nodes::Scan>() {
            if scan.output_prior == Some(edge) {
                return Some(ScanTap::Prior);
            }
            if scan.output == edge {
                return Some(ScanTap::Next);
            }
            return None;
        }
        return None;
    }
    None
}

pub(crate) fn traces_to_scan_tap(nodes: &[Box<dyn Node>], edge: ChannelID) -> Option<ScanTap> {
    let mut producer_of: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, n) in nodes.iter().enumerate() {
        for out in n.get_outputs() {
            producer_of.insert(out, idx);
        }
    }
    traces_to_scan_tap_with_map(nodes, &producer_of, edge)
}

/// Indices (into the PRE-downtile graph) of `TakeLast` taps whose producer
/// chain (through `Broadcast`) reaches a `Scan` with `chunk_factor > 1` --
/// i.e. the taps producing the per-chunk FINALS streams of a flash-decoding
/// chunked scan. Must run pre-downtile, where `TakeLast -> Broadcast ->
/// Scan` is still intact (the downtiler lowers `Scan` to its Select ring;
/// `num_contexts` on the lowered Select is NOT a usable chunk marker, since
/// physical tile folding also multiplies it). The caller translates these
/// indices through the downtiler's node `mapping`, because the visitor
/// rewires channel IDs even at parallel factor 1.
pub(crate) fn chunked_takelast_indices(nodes: &[Box<dyn Node>]) -> Vec<usize> {
    if !nodes.iter().any(|n| n.as_any().downcast_ref::<nodes::TakeLast>().is_some()) {
        return Vec::new();
    }
    let mut producer_of: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, n) in nodes.iter().enumerate() {
        for out in n.get_outputs() {
            producer_of.insert(out, idx);
        }
    }
    let mut idxs = Vec::new();
    for (i, n) in nodes.iter().enumerate() {
        let Some(tl) = n.as_any().downcast_ref::<nodes::TakeLast>() else {
            continue;
        };
        let mut edge = tl.input;
        let mut seen: HashSet<ChannelID> = HashSet::new();
        while seen.insert(edge) {
            let Some(&prod_idx) = producer_of.get(&edge) else {
                break;
            };
            let producer = &nodes[prod_idx];
            if let Some(bc) = producer.as_any().downcast_ref::<nodes::Broadcast>() {
                edge = bc.input;
                continue;
            }
            if let Some(scan) = producer.as_any().downcast_ref::<nodes::Scan>() {
                if scan.chunk_factor > 1 {
                    idxs.push(i);
                }
            }
            break;
        }
    }
    idxs
}

/// The `chunk_factor` of the chunked `Scan`(s) whose finals the merge reduces.
///
/// `visit_accum` needs it: the reduction it lowers must fold an extent of
/// `chunk_factor`, and MEASUREMENT shows a fixed Bufferize rank cannot express
/// that -- at rank 4 the fold extent is exactly 2 regardless of C and regardless
/// of tiles-per-chunk (L4, `slow/fast == C/2` at C=4 and C=8; clean MATCH at
/// C=2 with both 2 and 4 tiles per chunk). So the rank has to be derived from C.
///
/// Returns 1 when there is no chunked scan, which is what keeps unchunked graphs
/// on the legacy path. Panics on disagreeing chunk factors rather than silently
/// picking one: the merge epilogue reduces ONE scan region's finals, and a graph
/// with two different chunk factors feeding it would need per-Accum tracking
/// instead of this single value.
pub(crate) fn chunked_finals_chunk_factor(nodes: &[Box<dyn Node>], tap_idxs: &[usize]) -> usize {
    if tap_idxs.is_empty() {
        return 1;
    }
    let mut producer_of: HashMap<ChannelID, usize> = HashMap::with_capacity(nodes.len());
    for (idx, n) in nodes.iter().enumerate() {
        for out in n.get_outputs() {
            producer_of.insert(out, idx);
        }
    }
    let mut found: Option<usize> = None;
    for &i in tap_idxs {
        let Some(tl) = nodes[i].as_any().downcast_ref::<nodes::TakeLast>() else {
            continue;
        };
        let mut edge = tl.input;
        loop {
            let Some(&prod_idx) = producer_of.get(&edge) else {
                break;
            };
            let producer = &nodes[prod_idx];
            if let Some(bc) = producer.as_any().downcast_ref::<nodes::Broadcast>() {
                edge = bc.input;
                continue;
            }
            if let Some(scan) = producer.as_any().downcast_ref::<nodes::Scan>() {
                if scan.chunk_factor > 1 {
                    if let Some(prev) = found {
                        assert_eq!(
                            prev, scan.chunk_factor,
                            "chunked finals taps disagree on chunk_factor ({prev} vs {}); \
                             visit_accum's derived rank assumes one chunked scan region",
                            scan.chunk_factor
                        );
                    }
                    found = Some(scan.chunk_factor);
                }
            }
            break;
        }
    }
    found.unwrap_or(1)
}

/// Ids of the `Accum` nodes that reduce over a CHUNKED scan's finals axis
/// (flash-decoding's merge epilogue: `m_glob`, `l_glob`, `o_glob`).
///
/// Why this set exists: `visit_accum` hardcodes its partial-sum Bufferize to
/// rank 2 and derives `accum_rank = rank + 2 = 4`, DISCARDING the frontend's
/// `Accum.rank` (proto field 7, carried correctly into `nodes::Accum::rank`).
/// `accum_rank` is the `t_st` level at which the PMU flushes its partial sum;
/// too deep and it never reaches a boundary, so it never flushes, the
/// downstream `RepeatStatic` never fires, the merge zips never fire, and the
/// scan ring wedges once the finals fill the credit depth. The decode layer's
/// merge Accums all declare `accum_rank=1`, which under the same `+2`
/// convention gives 3 -- exactly the value an independent sweep found optimal
/// (5 -> 3 invocations, 4 -> 4, 3 -> ~10). So honouring `node.rank` is not a
/// fitted constant, it is the derivation the constant's own comment asks for.
///
/// Restricted to chunked-finals Accums on purpose: an UNCHUNKED graph yields
/// no chunked taps, hence an empty set, hence byte-identical behaviour to the
/// hardcoded 2. That keeps the C=1 reference untouched BY CONSTRUCTION -- the
/// same discipline as the derived `TakeLast` tap rank.
///
/// Must run pre-downtile, alongside [`chunked_takelast_indices`], while the
/// `TakeLast -> ... -> Accum` chain is intact. Elementwise/matmul `Map` nodes
/// are traversed because they preserve the stream's outer nesting (only the
/// innermost tile dims change), which is what `accum_rank` indexes -- that is
/// how `l_glob`/`o_glob` are reached, since each sits behind a weighting
/// `Mul`. The walk STOPS at an `Accum` (its output is the reduced stream, no
/// longer per-chunk finals) and at a `Bufferize`.
pub(crate) fn chunked_finals_accum_ids(
    nodes: &[Box<dyn Node>],
    tap_idxs: &[usize],
) -> HashSet<usize> {
    let mut found = HashSet::new();
    if tap_idxs.is_empty() {
        return found;
    }
    let mut consumers_of: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for c in n.get_inputs() {
            consumers_of.entry(c).or_default().push(i);
        }
    }
    let transparent = |n: &dyn Node| -> bool {
        let a = n.as_any();
        a.downcast_ref::<nodes::Broadcast>().is_some()
            || a.downcast_ref::<nodes::Flatten>().is_some()
            || a.downcast_ref::<nodes::Promote>().is_some()
            || a.downcast_ref::<nodes::PromoteOuter>().is_some()
            || a.downcast_ref::<nodes::Reshape>().is_some()
            || a.downcast_ref::<nodes::TiledReshape>().is_some()
            || a.downcast_ref::<nodes::RepeatStatic>().is_some()
            || a.downcast_ref::<nodes::RepeatRef>().is_some()
            || a.downcast_ref::<nodes::Map>().is_some()
    };
    let mut visited: HashSet<ChannelID> = HashSet::new();
    let mut queue: Vec<ChannelID> = tap_idxs
        .iter()
        .flat_map(|&i| nodes[i].get_outputs())
        .collect();
    while let Some(ch) = queue.pop() {
        if !visited.insert(ch) {
            continue;
        }
        let Some(cons) = consumers_of.get(&ch) else { continue };
        for &ci in cons.iter() {
            if let Some(acc) = nodes[ci].as_any().downcast_ref::<nodes::Accum>() {
found.insert(acc.id);
                // Do NOT walk past it: the reduced stream is no longer per-chunk
                // finals. MEASURED (walk trace, colours): the merge's three
                // reductions are plain `Accum` at colour 12 and there is NO
                // `AccumRetile` in the merge colour at all -- the retiles are
                // colour 9 (o_proj), 2/3/5 (qkv/attention). Extending the walk past
                // the Accums adds nothing on this graph, so the earlier hypothesis
                // that the merge had a hardcoded-rank retiled accumulator is WRONG.
                continue;
            }
            // `AccumRetile` is the same reduction for a logical tile that spans
            // several physical tiles (the decode layer's `o_glob`, [rows, head_dim]).
            // It carries the frontend `Accum.rank` too, but its lowering hardcodes
            // `accum_rank = 4` as a LITERAL, so `HWSIM_ACCUM_RANK` never reaches
            // it -- measured asymmetry: the layer's m_glob/l_glob flush at 3 while
            // o_glob flushes at 4, from one frontend `accum_rank=1`.
            if let Some(ar) = nodes[ci].as_any().downcast_ref::<nodes::AccumRetile>() {
                found.insert(ar.id);
                continue;
            }
            if transparent(nodes[ci].as_ref()) {
                queue.extend(nodes[ci].get_outputs());
            }
        }
    }
    found
}

/// Ids of the `RepeatStatic` nodes that re-expand a CHUNKED scan's reduced
/// finals stream back over the chunk axis (flash-decoding's `m_glob_rep`).
///
/// `visit_repeat_static` lowers a `RepeatStatic` to a chunk-and-replay
/// `Bufferize` whose `rank` is hardcoded 2 -- the REPLAY UNIT. Rank 2 is right
/// when one logical tile folds into several physical tiles, but on the merge's
/// reduced finals stream (one tile per invocation) it makes the replay unit the
/// ENTIRE per-invocation stream. Two measured consequences on the decode layer
/// (C=2, 256 invocations):
///   - capacity: the Bufferize must hold all 256 reduced tiles against its
///     `storage_limit` of 5, so it wedges after a handful and no channel-open
///     request ever reaches the merge units downstream (activation is
///     demand-driven, Scheduler.bsv `handle_request`) -- the ~20-invocation
///     plateau, with PMU 40 never activated behind an ACTIVE PMU 39.
///   - order: replaying the whole stream xC emits
///     [m0, m1, .., m0, m1, ..] where the zip needs [m0 xC, m1 xC, ..]. The
///     tile COUNT is B*C either way, which is why a channel-count oracle
///     cannot see this and the B=2 fixture drains regardless.
/// Rank 1 would make the replay unit one tile: replay-in-place, O(C) storage.
///
/// REFUTED BY MEASUREMENT: rank 1 makes the fixture DEADLOCK (6,170) where
/// rank 2 drains (2,189), at both B=2 and the same structure the layer has. So
/// the reasoning above is wrong somewhere -- 2 is the right replay unit here --
/// and this set now exists only to scope the `HWSIM_CHUNKED_REPEAT_RANK`
/// sweep knob. Do not re-derive a rank-1 default from the argument above
/// without re-running that fixture arm.
///
/// Unlike [`chunked_finals_accum_ids`] this walk DOES traverse `Accum`: the
/// re-expanding `RepeatStatic` sits downstream of the reducing `Accum` by
/// construction (`Accum(chunk axis) -> RepeatStatic(C)`).
///
/// Unchunked graphs yield no chunked taps, hence an empty set, hence the
/// legacy hardcoded 2 everywhere -- the C=1 reference is untouched.
pub(crate) fn chunked_finals_repeat_ids(
    nodes: &[Box<dyn Node>],
    tap_idxs: &[usize],
) -> HashSet<usize> {
    let mut found = HashSet::new();
    if tap_idxs.is_empty() {
        return found;
    }
    let mut consumers_of: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for c in n.get_inputs() {
            consumers_of.entry(c).or_default().push(i);
        }
    }
    let transparent = |n: &dyn Node| -> bool {
        let a = n.as_any();
        a.downcast_ref::<nodes::Broadcast>().is_some()
            || a.downcast_ref::<nodes::Flatten>().is_some()
            || a.downcast_ref::<nodes::Promote>().is_some()
            || a.downcast_ref::<nodes::PromoteOuter>().is_some()
            || a.downcast_ref::<nodes::Reshape>().is_some()
            || a.downcast_ref::<nodes::TiledReshape>().is_some()
            || a.downcast_ref::<nodes::Map>().is_some()
            || a.downcast_ref::<nodes::Accum>().is_some()
    };
    let mut visited: HashSet<ChannelID> = HashSet::new();
    let mut queue: Vec<ChannelID> = tap_idxs
        .iter()
        .flat_map(|&i| nodes[i].get_outputs())
        .collect();
    while let Some(ch) = queue.pop() {
        if !visited.insert(ch) {
            continue;
        }
        let Some(cons) = consumers_of.get(&ch) else { continue };
        for &ci in cons.iter() {
            if let Some(r) = nodes[ci].as_any().downcast_ref::<nodes::RepeatStatic>() {
                found.insert(r.id);
                continue;
            }
            if transparent(nodes[ci].as_ref()) {
                queue.extend(nodes[ci].get_outputs());
            }
        }
    }
    found
}

/// Per-final release for flash-decoding finals paths (plan section 4b,
/// blocker 1). A chunked Scan's TakeLast tap emits each per-chunk final at
/// `t_st = 1` (the Select stamps each context's loop-end one level
/// shallower -- the same fact behind the tap's own derived rank in the
/// parser). But the spill Bufferizes inserted on the merge path (zip
/// feeders, RepeatStatic chunk-and-replay) hardcode rank 2, so their chunk
/// only closes when the WHOLE finals stream ends -- at end of workload.
/// Measured consequence (decode layer, session 8 `l2_earlyres`): the head
/// feeder absorbs every final and releases NOTHING, so no channel-open
/// request ever reaches the merge units (scheduler activation is
/// demand-driven, Scheduler.bsv `handle_request`), the merge never runs,
/// and the fabric deadlocks in a circular wait. Rank 1 closes a chunk per
/// final, releasing each one as it arrives -- the O(C)-storage streaming
/// schedule that scales to large C, unlike absorbing a whole phase's
/// finals at a boundary (O(invocations x C), > PMU capacity at C >= 8).
///
/// Walks FORWARD from each chunked tap output through
/// stream-shape-transparent nodes, lowering every `Bufferize` reached via
/// a DATA input to rank 1 and continuing through its data outputs (the
/// merge path is a chain of them). Stops at compute nodes. Graphs with no
/// chunked scans are untouched by construction.
pub(crate) fn derive_chunked_finals_bufferize_ranks(
    graph: &mut [Box<dyn Node>],
    roots: &[ChannelID],
) {
    if roots.is_empty() {
        return;
    }
    let mut consumers_of: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (i, n) in graph.iter().enumerate() {
        for c in n.get_inputs() {
            consumers_of.entry(c).or_default().push(i);
        }
    }
    // DEEP mode (`HWSIM_CHUNKED_FINALS_DEEP=1`) additionally traverses the
    // merge's COMPUTE nodes. Why it exists: on the real decode layer the shallow
    // walk below is completely INERT -- it finds all three chunked taps, but the
    // layer's taps fan straight into an `Accum` and a `BinaryMap`, so the walk
    // dead-ends before reaching any plain Bufferize and the pass prints nothing.
    // The spill Bufferizes that actually hold the finals (measured in session 8
    // as the merge-epilogue feeders that release nothing until end-of-workload)
    // sit DOWNSTREAM of those compute nodes. Elementwise Maps preserve the
    // stream's outer nesting, which is what `rank` indexes, so traversing them
    // is sound for this purpose; `Accum` is traversed too because the
    // re-expanding path continues through it.
    let deep = std::env::var("HWSIM_CHUNKED_FINALS_DEEP").is_ok();
    let transparent = move |n: &dyn Node| -> bool {
        let a = n.as_any();
        a.downcast_ref::<nodes::Broadcast>().is_some()
            || a.downcast_ref::<nodes::Flatten>().is_some()
            || a.downcast_ref::<nodes::Promote>().is_some()
            || a.downcast_ref::<nodes::PromoteOuter>().is_some()
            || a.downcast_ref::<nodes::Reshape>().is_some()
            || a.downcast_ref::<nodes::TiledReshape>().is_some()
            || a.downcast_ref::<nodes::RepeatStatic>().is_some()
            || a.downcast_ref::<nodes::RepeatRef>().is_some()
            || a.downcast_ref::<nodes::TakeLast>().is_some()
            || (deep
                && (a.downcast_ref::<nodes::Map>().is_some()
                    || a.downcast_ref::<nodes::Accum>().is_some()))
    };

    let mut visited: HashSet<ChannelID> = HashSet::new();
    let mut queue: Vec<ChannelID> = roots.to_vec();
    while let Some(ch) = queue.pop() {
        if !visited.insert(ch) {
            continue;
        }
        let Some(cons) = consumers_of.get(&ch) else { continue };
        for &ci in cons.iter() {
            let reached_buf_data_in = graph[ci]
                .as_any()
                .downcast_ref::<nodes::Bufferize>()
                .map(|b| b.data_inputs.contains(&ch))
                .unwrap_or(false);
            if reached_buf_data_in {
                let b = graph[ci]
                    .as_any_mut()
                    .downcast_mut::<nodes::Bufferize>()
                    .unwrap();
                // Only plain spill/feeder Bufferizes get per-final release.
                // Measured on the chunked cascade fixture (first Bluesim
                // run): blanket rank-1 also rewrote (a) the merge's
                // ACCUMULATOR Bufferize (accum_rank set), which then drained
                // per-tile running partials instead of one reduced final per
                // group, and (b) the chunk-and-replay Bufferize backing a
                // frontend RepeatStatic (self_loop_repeat > 1), whose rank
                // is the REPLAY unit -- it re-emitted every partial x count,
                // flooding the merge zip (8 tiles where its other side had
                // 4) and wedging the PMU with an undrained load_buf, so its
                // data end token never followed and the output writer
                // starved. Accumulators also END the walk: their output is
                // the reduced stream, no longer per-chunk finals.
                let is_accum = b.accum_rank.is_some() || b.accum_fn.is_some();
                let is_replay = b.self_loop_repeat > 1;
                if is_accum {
                    continue;
                }
                if !is_replay && b.rank > 1 {
                    println!(
                        "chunked-finals Bufferize (node {}): rank {} -> 1 (per-final release)",
                        b.id, b.rank
                    );
                    b.rank = 1;
                    b.size_hint = None;
                    // Keep the feeder convention `evict_priority = rank + 2`.
                    b.evict_priority = Some(3);
                }
                queue.extend(b.data_outputs.iter().copied());
            } else if transparent(graph[ci].as_ref()) {
                queue.extend(graph[ci].get_outputs());
            }
        }
    }
}

/// A `Scan`'s `output_prior` tap carries the loop-carried value *before*
/// this step's fold -- structurally `next[j-1]`'s stop-token, one position
/// behind `output`/a real per-step operand's *current* step. A `Map`
/// (`BinaryMap`) combining a `output_prior`-derived operand with a
/// non-`output_prior` operand (either the same `Scan`'s `output`/`next`
/// tap, or an independent real per-step source like an `AddressReader`)
/// therefore legitimately mixes two different positions of the real
/// stop-token sequence -- `Map`'s default strict `st1==st2` requirement
/// (see `Map::st_from_input`'s own doc) will spuriously `$fatal` in real
/// BSV once the underlying source's stop-token actually varies step to
/// step, even though the dataflow itself is perfectly well-formed (this
/// was found by actually running a compiled 3-Scan FlashAttention cascade
/// on real Bluesim -- see `parses_real_python_flash_attention_cascade_to_bsv`).
///
/// The same reasoning applies to a `Scan`'s `output`/`next` tap when its
/// other operand is a real per-step source rather than another tap of the
/// same `Scan`. `next`'s stop tokens are the ones `Select` emits per loop
/// step; they do not reproduce the *level* structure of the stream that
/// originally fed the fold. So a `Map` combining `next` with a real source
/// agrees only as long as that source's stop token never varies -- true in
/// every standalone cascade fixture (their score operand is a flat reader,
/// which is why `fa_runs/sweep.sh` drains 9/9) and false in the decode
/// layer, where the score operand is a `Matmul` output that closes a level
/// at every KV-tile boundary. There the strict check fires and the run dies
/// with `BinaryMap received inputs with different stop tokens`. The real
/// source is the operand that knows the true level structure, so it is the
/// one to trust -- exactly the choice `flash_attention_numeric_test.rs`
/// makes by hand for `expterm_sub = Sub(score, m_next)`.
///
/// This pass runs once, before downtiling, over every `Map` with exactly
/// two inputs and no explicit `st_from_input` choice already made (hand-built
/// IR tests that already call `Map::new_with_st_from_input` are left alone):
/// - if exactly one input traces back to a `Scan`'s `output_prior`, the
///   OTHER input is trusted;
/// - otherwise, if one input traces to a `Scan`'s `output`/`next` tap and
///   the other does not come from a `Scan` at all, the non-`Scan` input is
///   trusted;
/// - otherwise, if neither input is a `Scan` tap but exactly one *descends*
///   from a `TakeLast`, the other is trusted. `TakeLast` forwards `st`
///   untouched while selecting on `t_st`, so everything downstream of one
///   carries a physical rollover count where its peer may carry real
///   logical levels (see `descends_from_take_last`). This is what the
///   FlashAttention decode layer's `o_proj` matmul needs, and it is why
///   `MMUCfg::BinaryMap` has to carry the choice too rather than hardcoding
///   the flags off.
/// If both inputs arrive via the same kind of tap, or neither is implicated
/// at all, nothing is changed -- the existing strict-match behavior applies.
///
/// Graphs with no `Scan` and no `TakeLast` -- the single-shot decode layer,
/// every pre-FlashAttention fixture -- are therefore untouched by
/// construction.
pub fn resolve_binarymap_st_provenance(nodes: &mut [Box<dyn Node>]) {
    let mut producer_of: HashMap<ChannelID, usize> = HashMap::with_capacity(nodes.len());
    for (idx, n) in nodes.iter().enumerate() {
        for out in n.get_outputs() {
            producer_of.insert(out, idx);
        }
    }
    let take_last_reachable = edges_descending_from_take_last(nodes);

    let mut updates: Vec<(usize, usize)> = Vec::new();
    for (i, n) in nodes.iter().enumerate() {
        let Some(m) = n.as_any().downcast_ref::<nodes::Map>() else { continue };
        if m.st_from_input.is_some() || m.inputs.len() != 2 {
            continue;
        }
        let trusted = match (
            traces_to_scan_tap_with_map(nodes, &producer_of, m.inputs[0]),
            traces_to_scan_tap_with_map(nodes, &producer_of, m.inputs[1]),
        ) {
            // Exactly one operand is a `prior` tap -- trust the other, which
            // sits at the real current position.
            (Some(ScanTap::Prior), t1) if t1 != Some(ScanTap::Prior) => Some(1),
            (t0, Some(ScanTap::Prior)) if t0 != Some(ScanTap::Prior) => Some(0),
            // One operand is a `next` tap and the other is a real per-step
            // source -- trust the real source, which carries the stream's
            // genuine level structure.
            (Some(ScanTap::Next), None) => Some(1),
            (None, Some(ScanTap::Next)) => Some(0),
            // Neither operand is a `Scan` tap directly. If exactly one of
            // them descends from a `TakeLast`, its `st` is a physical
            // rollover count with no logical meaning -- trust the other.
            //
            // MATMULS ONLY, and deliberately so. A matmul's operands come
            // from unrelated sources (Scan-derived data on one side, a
            // weight reader on the other), so their `st` are different kinds
            // of quantity and comparing them is meaningless. An elementwise
            // node downstream of the matmul is a different story: the
            // matmul's `Accum` re-derives tokens, so its output already
            // carries a proper logical structure -- measured identical to
            // the single-shot layer's -- and everything after it should use
            // the ordinary strict check exactly as that layer does.
            //
            // Applying this to non-matmuls silently disabled the strict
            // check on the post-attention residual `ADD`, which corrupted
            // the downstream Bufferize/Accum reduction boundaries and
            // starved the MLP path (1-2 tiles where 16 were due).
            (None, None) if crate::compiler::passes::config_gen::config::map_is_matmul(m) => {
                match (
                    take_last_reachable.contains(&m.inputs[0]),
                    take_last_reachable.contains(&m.inputs[1]),
                ) {
                    (true, false) => Some(1),
                    (false, true) => Some(0),
                    // Both or neither: symmetric, so the strict check is
                    // still the right default.
                    _ => None,
                }
            }
            // Both operands arrive via the same kind of tap: leave the
            // existing strict `st1 == st2` behavior.
            _ => None,
        };
        if let Some(trusted_idx) = trusted {
            updates.push((i, trusted_idx));
        }
    }
    for (i, trusted_idx) in updates {
        if let Some(m) = nodes[i].as_any_mut().downcast_mut::<nodes::Map>() {
            m.st_from_input = Some(trusted_idx);
        }
    }
}

pub struct Downtiler<'a> {
    physical_tile_size: usize,
    #[allow(dead_code)]
    nodes: &'a Vec<Box<dyn Node>>,
    /// Maps original channel ID -> vec of parallel replicated channel IDs.
    /// Vec length = parallel_factor of the producing node.
    channel_map: HashMap<ChannelID, Vec<ChannelID>>,
    /// Maps original channel ID -> parallel factor of the producing node.
    channel_par: HashMap<ChannelID, usize>,
    /// Pre-computed map: output ChannelID -> original tile size of the producing node.
    /// Captured before any downtiling so visitors can look up pre-retile shapes.
    original_tile_sizes: HashMap<ChannelID, [SymTileDim; 2]>,
    /// Channels that carry tokens (Bufferize token_outputs / token_requests).
    token_channels: HashSet<ChannelID>,
    /// Channels that carry select/index streams (from EagerMerge index_output, etc.).
    select_channels: HashSet<ChannelID>,
    /// `Scan` ctr channel -> post-downtile loop invocation count; see
    /// [`compute_scan_invocations`]. Read by both `visit_scan` (trigger
    /// `Counter`'s max) and `visit_literal` (the `ctr` `Literal`'s count),
    /// which must agree.
    scan_invocations: HashMap<ChannelID, usize>,
    /// Output channels of `Literal` nodes (pre-downtile). `visit_scan` uses
    /// this to tell a Literal-fed `ctr` stream (whose burst count
    /// `visit_literal` already scales by the state's physical tile fold) apart
    /// from a dynamic one, which needs an explicit `RepeatStatic` xS so
    /// each of the S control contexts gets its own `ctr_max` tile.
    literal_outputs: HashSet<ChannelID>,
    /// Ids of `Accum` nodes reducing over a chunked scan's finals axis; see
    /// [`chunked_finals_accum_ids`]. `visit_accum` honours the frontend's
    /// `Accum.rank` for these and keeps the legacy hardcoded 2 for all
    /// others, so unchunked graphs are unaffected.
    chunked_finals_accums: HashSet<usize>,
    /// `chunk_factor` of the chunked scan feeding the finals taps, or 1 if none.
    /// See [`chunked_finals_chunk_factor`] and `visit_accum`'s rank derivation.
    chunked_chunk_factor: usize,
    /// Ids of `RepeatStatic` nodes re-expanding a chunked scan's reduced finals
    /// stream; see [`chunked_finals_repeat_ids`]. `visit_repeat_static` uses a
    /// replay unit of one tile (rank 1) for these, the legacy 2 otherwise.
    chunked_finals_repeats: HashSet<usize>,
}

/// Context for visitor-level replication. Created by `Downtiler::begin_visit`,
/// holds pre-computed adapted input channels and fresh output channels for all
/// parallel copies. Adapter nodes are returned separately to avoid partial-move
/// issues.
pub struct VisitContext {
    pub pf: usize,
    pub adapted_inputs: Vec<Vec<ChannelID>>,
    pub output_channels: Vec<Vec<ChannelID>>,
    pub orig_inputs: Vec<ChannelID>,
    pub orig_outputs: Vec<ChannelID>,
}

impl VisitContext {
    /// Rewrite a cloned node's inputs/outputs to the channels for `par_idx`.
    pub fn wire_copy(&self, node: &mut dyn Node, par_idx: usize) {
        for (j, orig_in) in self.orig_inputs.iter().enumerate() {
            node.rewrite_source(*orig_in, vec![self.adapted_inputs[j][par_idx]]);
        }
        for (k, orig_out) in self.orig_outputs.iter().enumerate() {
            node.rewrite_target(*orig_out, vec![self.output_channels[k][par_idx]]);
        }
    }
}

/// Detect all channels carrying a "reference" stream (originating from
/// Bufferize token_outputs) using type-aware forward propagation.
///
/// Propagation rules:
/// - Bufferize: token_output seeds reference.  token_request *consumes*
///   reference (stops propagation).  data_input → data_output propagates
///   reference type.
/// - EagerMerge: `index_output` (selector / per-block index stream) is seeded
///   as token-type like Bufferize tokens.  Selector inputs propagate reference
///   only to `index_output`; data inputs do **not** propagate reference to
///   either output (merged data is not a token stream).
/// - RepeatRef: only the data input (`input`) propagates its type to
///   `output`.  The ref/count input type does NOT propagate.
/// - All other nodes: any reference input propagates to all outputs.
pub fn compute_token_channels(nodes: &[Box<dyn Node>]) -> HashSet<ChannelID> {
    let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::with_capacity(nodes.len());
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_to_consumer.insert(ch, i);
        }
    }
    compute_token_channels_with_consumers(nodes, &ch_to_consumer)
}

fn compute_token_channels_with_consumers(
    nodes: &[Box<dyn Node>],
    ch_to_consumer: &HashMap<ChannelID, usize>,
) -> HashSet<ChannelID> {
    let mut ref_chs: HashSet<ChannelID> = HashSet::new();
    let mut queue: Vec<ChannelID> = Vec::new();

    // Seed: every Bufferize token_output and EagerMerge index_output is a reference channel.
    for n in nodes.iter() {
        if let Some(b) = n.as_any().downcast_ref::<Bufferize>() {
            for ch in &b.token_outputs {
                if ref_chs.insert(*ch) {
                    queue.push(*ch);
                }
            }
        } else if let Some(em) = n.as_any().downcast_ref::<EagerMerge>() {
            if ref_chs.insert(em.index_output) {
                queue.push(em.index_output);
            }
        }
    }

    while let Some(ch) = queue.pop() {
        let Some(&cidx) = ch_to_consumer.get(&ch) else {
            continue;
        };
        let consumer = &nodes[cidx];

        if let Some(buf) = consumer.as_any().downcast_ref::<Bufferize>() {
            if buf.token_requests.contains(&ch) {
                // Token input consumed — stop propagation.
                continue;
            }
            if buf.data_inputs.contains(&ch) {
                // Reference type propagates through data path.
                for out_ch in &buf.data_outputs {
                    if ref_chs.insert(*out_ch) {
                        queue.push(*out_ch);
                    }
                }
            }
        } else if let Some(sh) = consumer.as_any().downcast_ref::<nodes::Shuffle>() {
            if ch == sh.input && ref_chs.insert(sh.output) { queue.push(sh.output); }
        } else if let Some(rr) = consumer.as_any().downcast_ref::<nodes::RepeatRef>() {
            // Only the data input propagates its type to the output.
            if ch == rr.input {
                if ref_chs.insert(rr.output) {
                    queue.push(rr.output);
                }
            }
            // count (ref) input type does NOT propagate.
        } else if let Some(em) = consumer.as_any().downcast_ref::<EagerMerge>() {
            let is_data = em.inputs.iter().any(|e| *e == ch);
            let is_selector = em
                .selector_inputs
                .iter()
                .any(|si| si.as_ref() == Some(&ch));
            if is_selector {
                if ref_chs.insert(em.index_output) {
                    queue.push(em.index_output);
                }
            } else if !is_data {
                // Unrecognized port: fall back to generic propagation.
                for out_ch in consumer.get_outputs() {
                    if ref_chs.insert(out_ch) {
                        queue.push(out_ch);
                    }
                }
            }
            // Data inputs: merged tensor output is not token-carrying; do not propagate.
        } else {
            // All other nodes: propagate to every output.
            for out_ch in consumer.get_outputs() {
                if ref_chs.insert(out_ch) {
                    queue.push(out_ch);
                }
            }
        }
    }

    eprintln!(
        "Reference channel detection: {} reference channels",
        ref_chs.len()
    );
    ref_chs
}

/// Detect all channels carrying a "select/index" stream using forward
/// propagation from known select-stream sources.
///
/// Seeds: EagerMerge `index_output`, non-metadata SelectGen `output`.
///
/// Propagation rules:
/// - Bufferize: data_input → data_output (propagate). token_request stops.
/// - Broadcast: input → all outputs.
/// - RepeatStatic: input → output.
/// - Flatten: input → output.
/// - Partition: STOP (sel is consumed here).
/// - Reassemble: STOP (sel is consumed here).
/// - EagerMerge: STOP at selector_inputs (consumed).
/// - AddressReader / AddressReaderRef: STOP — ref/trigger input may be select-adjacent but
///   the read **data** output is not select-carrying; do not mark downstream Flatten etc. as select-skip.
/// - Default: propagate to all outputs.
/// Per-`Scan` loop **invocation** count (how many times the loop restarts),
/// keyed by that `Scan`'s own `ctr` channel, for the graph as it will look
/// AFTER downtiling.
///
/// `Select` consumes one trigger AND one `ctr_max` tile per invocation, and
/// the two arrive from different nodes -- the trigger `Counter` this pass
/// synthesizes in [`Downtiler::visit_scan`], and the `Literal` on the `ctr`
/// edge (whose [`nodes::Literal::count`] is set by the `OpType::Scan` branch
/// of `step_perf_parser.rs` and refined here in
/// [`Downtiler::visit_literal`]). If those two cardinalities disagree,
/// `Select` blocks forever on whichever side runs short, so the number is
/// computed once, here, and both visitors read this one map.
///
/// Two independent factors multiply into it:
///
/// * **Declared outer stream axes** — every axis of the `Scan`'s
///   `meta.out_shape` except the innermost (scanned) one, e.g. a decode layer
///   scanning per (batch, query-tile) restarts `B * n/tile_n` times. Dynamic
///   axes count as 1: a genuinely dynamic invocation count would need a real
///   trigger stream instead of a compile-time-constant `Counter`.
/// * **The scan state's own tile fold** — [`Downtiler::scale_shape`] splits
///   each logical tile into `fold_r * fold_c` physical tiles and appends
///   those axes *inside* the scanned one (`downtile`'s `extended` stamps
///   `pre_shape ++ fold_dims` as the post-downtile `out_shape`). Each
///   physical tile of the running state is its own independent loop
///   carry -- a `[32,1]` running-max column split into two `[16,1]` hardware
///   tiles covers two disjoint row ranges -- so each needs its own
///   invocation. Skipping this factor is what made a `Scan`'s output stream
///   come out `fold` times too short for the strict 1:1 zip that consumes it
///   downstream (the flash-attention decode cascade's
///   `qkt - m_next` `BinaryMap`).
///
/// A `Scan` with no `out_shape` at all (hand-built IR graphs, e.g.
/// `test/prepack_df_sim_graph_examples.rs`, which the parser's shape
/// propagation never touches) gets 1: nothing there declares a stream to
/// derive either factor from, and those graphs are all single-invocation.
pub fn compute_scan_invocations(
    nodes: &[Box<dyn Node>], physical_tile_size: usize,
) -> HashMap<ChannelID, usize> {
    let fold = |dim: &SymTileDim| -> usize {
        match dim {
            SymTileDim::Static(v) => (*v + physical_tile_size - 1) / physical_tile_size,
            SymTileDim::Dynamic(_) => 1,
        }
    };
    let mut m = HashMap::new();
    for n in nodes.iter() {
        let scan = match n.as_any().downcast_ref::<nodes::Scan>() {
            Some(s) => s,
            None => continue,
        };
        let ctr = match scan.ctr {
            Some(c) => c,
            None => continue,
        };
        let invocations = match scan.meta.out_shape.as_ref() {
            None => 1,
            Some(shape) => {
                let outer: usize = shape
                    .iter()
                    .rev()
                    .skip(1)
                    .map(|d| match d {
                        SymTileDim::Static(v) => *v,
                        SymTileDim::Dynamic(_) => 1,
                    })
                    .product();
                let tile_fold = match n.get_tile_size() {
                    Some([r, c]) => fold(&r) * fold(&c),
                    None => 1,
                };
                // Flash-decoding chunks are extra independent loop carries,
                // exactly like state physical tile folds: each consumes one
                // trigger + one `ctr_max` per outer invocation. Must match
                // `visit_scan`'s `num_contexts` product.
                (outer * tile_fold * scan.chunk_factor.max(1)).max(1)
            }
        };
        m.insert(ctr, invocations);
    }
    m
}

/// Detect scalar control streams originating at selector-producing nodes.
///
/// SelectGen emits logical scalar values even when it reads metadata. Those
/// streams retain their logical ranks through scalar-only operators until a
/// tensor consumer or an explicit scalar-to-physical boundary consumes them.
pub fn compute_select_channels(nodes: &[Box<dyn Node>]) -> HashSet<ChannelID> {
    let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::with_capacity(nodes.len());
    for (i, n) in nodes.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_to_consumer.insert(ch, i);
        }
    }
    compute_select_channels_with_consumers(nodes, &ch_to_consumer)
}

fn compute_select_channels_with_consumers(
    nodes: &[Box<dyn Node>],
    ch_to_consumer: &HashMap<ChannelID, usize>,
) -> HashSet<ChannelID> {

    let mut sel_chs: HashSet<ChannelID> = HashSet::new();
    let mut queue: Vec<ChannelID> = Vec::new();

    for n in nodes.iter() {
        if let Some(map) = n.as_any().downcast_ref::<nodes::Map>() {
            if matches!(map.func.operations.first().map(|(op, _)| op), Some(Operation::TopKMultihot { .. })) {
                if sel_chs.insert(map.output) { queue.push(map.output); }
            }
        }
        if let Some(sh) = n.as_any().downcast_ref::<nodes::Shuffle>() {
            for ch in [sh.index, sh.index_output] { if sel_chs.insert(ch) { queue.push(ch); } }
        }
        if let Some(em) = n.as_any().downcast_ref::<EagerMerge>() {
            if sel_chs.insert(em.index_output) {
                queue.push(em.index_output);
            }
        }
        if let Some(sg) = n.as_any().downcast_ref::<nodes::SelectGen>() {
            if sel_chs.insert(sg.output) {
                queue.push(sg.output);
            }
        }
    }

    while let Some(ch) = queue.pop() {
        let Some(&cidx) = ch_to_consumer.get(&ch) else {
            continue;
        };
        let consumer = &nodes[cidx];

        if let Some(buf) = consumer.as_any().downcast_ref::<Bufferize>() {
            if buf.token_requests.contains(&ch) {
                continue;
            }
            if buf.data_inputs.contains(&ch) {
                for out_ch in &buf.data_outputs {
                    if sel_chs.insert(*out_ch) {
                        queue.push(*out_ch);
                    }
                }
            }
        } else if let Some(rr) = consumer.as_any().downcast_ref::<nodes::RepeatRef>() {
            // A reference decides how often to repeat; only the data input
            // determines whether the repeated payload is scalar metadata.
            if ch == rr.input && sel_chs.insert(rr.output) { queue.push(rr.output); }
        } else if consumer.as_any().downcast_ref::<nodes::Scan>().is_some() {
            // A scalar trip count controls the recurrence; it does not turn
            // the recurrence's data outputs into selector/control streams.
            continue;
        } else if let Some(sh) = consumer.as_any().downcast_ref::<nodes::Shuffle>() {
            // Scalar data remains scalar after reordering. The index input never
            // turns a tensor data output into a selector stream.
            if ch == sh.input && sel_chs.insert(sh.output) { queue.push(sh.output); }
        } else if consumer.as_any().downcast_ref::<nodes::Partition>().is_some() {
            // Partition consumes select at `sel` — stop propagation.
            continue;
        } else if consumer.as_any().downcast_ref::<nodes::Reassemble>().is_some() {
            // Reassemble consumes select at `sel` — stop propagation.
            continue;
        } else if consumer.as_any().downcast_ref::<nodes::RowWiseAppend>().is_some()
            || consumer.as_any().downcast_ref::<nodes::ColWiseAppend>().is_some()
        {
            // Append consumes select-derived control/index streams, but emits tensor data.
            continue;
        } else if consumer.as_any().downcast_ref::<nodes::IndexedRangeReader>().is_some()
            || consumer.as_any().downcast_ref::<nodes::AddressReader>().is_some()
            || consumer.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some()
            || consumer.as_any().downcast_ref::<nodes::RandomAddressReader>().is_some()
            || consumer.as_any().downcast_ref::<nodes::AddressWriter>().is_some()
            || consumer.as_any().downcast_ref::<nodes::RandomAddressWriter>().is_some()
            || consumer.as_any().downcast_ref::<nodes::IndexedRangeWriter>().is_some()
        {
            // Reader/writer control can share a channel graph with select tokens, but tensor
            // data beyond the I/O boundary is not select-carrying for downtiler skip logic.
            continue;
        } else if let Some(em) = consumer.as_any().downcast_ref::<EagerMerge>() {
            // selector_inputs are consumed — stop propagation.
            let is_selector = em.selector_inputs.iter().any(|si| si.as_ref() == Some(&ch));
            if is_selector {
                continue;
            }
            for out_ch in consumer.get_outputs() {
                if sel_chs.insert(out_ch) {
                    queue.push(out_ch);
                }
            }
        } else {
            // Mixed scalar/tensor operators produce tensor data. Wait until
            // every input is classified before propagating scalar control.
            if !consumer.get_inputs().iter().all(|input| sel_chs.contains(input)) {
                continue;
            }
            for out_ch in consumer.get_outputs() {
                if sel_chs.insert(out_ch) {
                    queue.push(out_ch);
                }
            }
        }
    }

    eprintln!(
        "Select channel detection: {} select channels",
        sel_chs.len()
    );
    sel_chs
}

impl<'a> Downtiler<'a> {
    pub fn new(
        physical_tile_size: usize,
        nodes: &'a Vec<Box<dyn Node>>,
    ) -> Self {
        let chunked_taps = chunked_takelast_indices(nodes);
        Self::new_with_taps(physical_tile_size, nodes, &chunked_taps)
    }

    fn new_with_taps(
        physical_tile_size: usize,
        nodes: &'a Vec<Box<dyn Node>>,
        chunked_taps: &[usize],
    ) -> Self {
        let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::with_capacity(nodes.len());
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_inputs() {
                ch_to_consumer.insert(ch, i);
            }
        }
        let token_channels = compute_token_channels_with_consumers(nodes, &ch_to_consumer);
        let select_channels = compute_select_channels_with_consumers(nodes, &ch_to_consumer);
        let scan_invocations = compute_scan_invocations(nodes, physical_tile_size);
        let literal_outputs = nodes
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<nodes::Literal>())
            .map(|lit| lit.output)
            .collect();
        // Computed here (pre-downtile) because the walk needs the intact
        // `TakeLast -> ... -> Accum` chain; `visit_accum` consults it.
        let chunked_finals_accums = chunked_finals_accum_ids(nodes, chunked_taps);
        if std::env::var("HWSIM_CHUNKED_WALK_TRACE").is_ok() {
            use crate::compiler::graph::nodes as N;
            println!("[walk] chunked taps: {} -> node ids {:?}", chunked_taps.len(),
                     chunked_taps.iter().map(|&i| nodes[i].get_id()).collect::<Vec<_>>());
            println!("[walk] chunked chunk_factor: {}",
                     chunked_finals_chunk_factor(nodes, chunked_taps));
            println!("[walk] chunked_finals_accums: {:?}", {
                let mut v: Vec<_> = chunked_finals_accums.iter().copied().collect();
                v.sort(); v
            });
            for n in nodes.iter() {
                if let Some(a) = n.as_any().downcast_ref::<N::AccumRetile>() {
                    println!("[walk]   AccumRetile node {} rank={} axis={:?} colour={:?} in_set={}",
                             a.id, a.rank, a.axis, n.get_meta().context,
                             chunked_finals_accums.contains(&a.id));
                }
                if let Some(a) = n.as_any().downcast_ref::<N::Accum>() {
                    println!("[walk]   Accum       node {} rank={} colour={:?} in_set={}",
                             a.id, a.rank, n.get_meta().context,
                             chunked_finals_accums.contains(&a.id));
                }
            }
        }
        let chunked_chunk_factor = chunked_finals_chunk_factor(nodes, chunked_taps);
        let chunked_finals_repeats = chunked_finals_repeat_ids(nodes, chunked_taps);

        Self {
            physical_tile_size,
            nodes,
            channel_map: HashMap::with_capacity(nodes.len()),
            channel_par: HashMap::with_capacity(nodes.len()),
            original_tile_sizes: HashMap::with_capacity(nodes.len()),
            token_channels,
            select_channels,
            scan_invocations,
            literal_outputs,
            chunked_finals_accums,
            chunked_chunk_factor,
            chunked_finals_repeats,
        }
    }

    /// accum_rank for a retiled accumulator. Legacy behaviour is the literal 4.
    /// For an `AccumRetile` on a chunked scan's finals path, `HWSIM_CHUNKED_RETILE_ACCUM_RANK`
    /// opts into honouring the frontend `Accum.rank` (`rank + 2`), so the merge's
    /// retiled `o_glob` flushes at the same level as its un-retiled siblings
    /// `m_glob`/`l_glob` instead of two levels deeper.
    fn retile_accum_rank(&self, node: &nodes::AccumRetile) -> u8 {
        // Honour the node's OWN declared rank instead of the literal 4. This is
        // self-targeting: the decode layer's `m_glob` declares `accum_rank=1` and
        // so gets 3, matching its siblings `l_glob`/`o_glob` (which go through
        // `visit_accum` and are already 3), while a matmul/retile accumulator
        // that declares 2 keeps 4 and is untouched. That is the difference from
        // `HWSIM_ACCUM_RANK_CAP`, which forced ALL of them to 3 and wrecked the
        // attention rings (15,169 -> 7,382).
        //
        // WHY THIS NODE MATTERS: dead-edge analysis of the C=2 B=32 run points at
        // exactly one frontier -- `PMU76 [Bufferize, TiledReshape, Reshape,
        // Flatten]`, accum_rank=4, ACTIVE and fed with data, whose declared hop to
        // `PMU39` (the merge's RepeatStatic(C) replay, repeat_cfg count 2) carries
        // NO flits at all. m_glob never flushes -> the replay never fires -> the
        // merge zips never fire -> the rings back up at ~20 of 256 invocations.
        // `HWSIM_ACCUM_RANK` never reached it because it only patches
        // `visit_accum`, and a row-vector accumulator is lowered by
        // `visit_accum_retile_row_vector`, which hardcodes `Some(4)`.
        // MEASURED USELESS on the decode layer: there is no `AccumRetile` in the
        // merge colour (12) -- the merge's reductions are plain `Accum`, which
        // `HWSIM_ACCUM_RANK` already reaches. Forcing this on all AccumRetile nodes
        // hits colours 2/3/5/9 (qkv, attention, o_proj) and is CATASTROPHIC
        // (0 invocations). Kept only so the knob is not silently re-invented.
        if std::env::var("HWSIM_CHUNKED_RETILE_ACCUM_RANK").is_ok() {
            let ar = (node.rank as u8).max(1) + 2;
            println!(
                "chunked-finals AccumRetile (node {}): accum_rank {} (derived from frontend rank {}, was 4)",
                node.id, ar, node.rank
            );
            ar
        } else {
            4
        }
    }

    /// Downtile all nodes in `graph` to `physical_tile_size`.
    /// Parallelism is represented explicitly in STeP rather than via a per-node factor.
    pub fn downtile(
        graph: Vec<Box<dyn Node>>,
        physical_tile_size: usize,
    ) -> Vec<Box<dyn Node>> {
        Self::downtile_with_mapping(graph, physical_tile_size).0
    }

    pub fn downtile_with_mapping(
        mut graph: Vec<Box<dyn Node>>,
        physical_tile_size: usize,
    ) -> (Vec<Box<dyn Node>>, Vec<Vec<usize>>) {
        resolve_binarymap_st_provenance(&mut graph);
        graph = lower_shuffle_retile_boundaries(graph, physical_tile_size);
        // Chunked-finals taps must be found BEFORE lowering: the walk needs
        // the intact `TakeLast -> Broadcast -> Scan` chain.
        let chunked_tl_idxs = chunked_takelast_indices(&graph);
        let mut downtiler = Downtiler::new_with_taps(physical_tile_size, &graph, &chunked_tl_idxs);

        for node in graph.iter() {
            if let Some(tile_size) = node.get_tile_size() {
                for output in node.get_outputs() {
                    downtiler.original_tile_sizes.insert(output, tile_size.clone());
                }
            }
        }

        let mut retiled_graph: Vec<Box<dyn Node>> = Vec::new();
        let mut mapping: Vec<Vec<usize>> = Vec::with_capacity(graph.len());

        for n in graph.iter() {
            let must_downtile =
                n.as_any().downcast_ref::<nodes::Scan>().is_some()
                || n.as_any().downcast_ref::<nodes::PromoteOuter>().is_some()
                || n.as_any().downcast_ref::<nodes::InlineOuterEnd>().is_some()
                || n.as_any().downcast_ref::<nodes::Partition>().is_some()
                || n.as_any().downcast_ref::<nodes::Shuffle>().is_some()
                || n.as_any().downcast_ref::<nodes::Reassemble>().is_some()
                || n.as_any().downcast_ref::<nodes::AddressReader>().is_some()
                || n.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some()
                || n.as_any().downcast_ref::<nodes::RandomAddressReader>().is_some()
                || n.as_any().downcast_ref::<nodes::AddressWriter>().is_some()
                || n.as_any().downcast_ref::<nodes::RandomAddressWriter>().is_some()
                || n.as_any().downcast_ref::<nodes::IndexedRangeReader>().is_some()
                || n.as_any().downcast_ref::<nodes::IndexedRangeWriter>().is_some()
                || n.as_any().downcast_ref::<nodes::RowWiseAppend>().is_some()
                || n.as_any().downcast_ref::<nodes::ColWiseAppend>().is_some()
                || n.as_any().downcast_ref::<nodes::FilterLastTile>().is_some();
            let select_inputs = if let Some(buf) = n.as_any().downcast_ref::<Bufferize>() {
                buf.data_inputs.clone()
            } else {
                n.get_inputs()
            };
            let is_select_node = !must_downtile
                && !select_inputs.is_empty()
                && select_inputs.iter().all(|ch| downtiler.select_channels.contains(ch));

            if is_select_node {
                let desc = format!("{:?}", n).split('{').next().unwrap_or("?").trim().to_string();
                eprintln!("SKIP-DOWNTILE (select): {}", desc);
            }

            let result = if is_select_node {
                let ts = n.get_tile_size()
                    .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
                let (ctx, mut out_nodes) = downtiler.begin_visit(n.as_ref(), ts);
                for par_idx in 0..ctx.pf {
                    let mut copy = n.clone_box();
                    ctx.wire_copy(copy.as_mut(), par_idx);
                    out_nodes.push(copy);
                }
                Box::new(out_nodes) as Box<dyn std::any::Any>
            } else {
                n.accept(&mut downtiler)
            };

            let mut nodes_vec = *result
                .downcast::<Vec<Box<dyn Node>>>()
                .unwrap_or_else(|e| {
                    panic!("Retiler did not return a Vec<Box<dyn Node>>: {e:?}");
                });

            // Propagate context/placement_group metadata.
            let orig_meta = n.get_meta();
            let downtiled_out_shape: Option<Vec<SymTileDim>> = orig_meta.out_shape.as_ref().map(|pre_shape| {
                let is_accum = n.as_any().downcast_ref::<nodes::Accum>().is_some();
                let is_topk = n.as_any().downcast_ref::<nodes::Map>().is_some_and(|m|
                    matches!(m.func.operations.first().map(|(op, _)| op), Some(Operation::TopKMultihot { .. })));
                if is_accum || is_topk {
                    pre_shape.clone()
                } else if let Some(ts) = n.get_tile_size() {
                    let new_dim = downtiler.scale_shape(&ts);
                    let fold_dims = &new_dim[..new_dim.len() - 2];
                    let mut extended = pre_shape.clone();
                    extended.extend_from_slice(fold_dims);
                    extended
                } else {
                    pre_shape.clone()
                }
            });

            for (sub_idx, node) in nodes_vec.iter_mut().enumerate() {
                let meta = node.get_meta_mut();
                meta.context = orig_meta.context;
                meta.chiplet_placement = orig_meta.chiplet_placement;
                if let Some(pg) = orig_meta.placement_group {
                    meta.placement_group = Some(pg * 1000 + sub_idx);
                }
            }
            if let Some(ref shape) = downtiled_out_shape {
                if let Some(last) = nodes_vec.last_mut() {
                    let mut shape = shape.clone();
                    if last
                        .as_any()
                        .downcast_ref::<nodes::AddressReader>()
                        .is_some_and(|r| r.transposed_read)
                    {
                        let slen = shape.len();
                        if slen >= 2 {
                            shape.swap(slen - 2, slen - 1);
                        }
                    }
                    last.get_meta_mut().out_shape = Some(shape);
                }
            }

            // Propagate original tile sizes to newly created output channels.
            if let Some(ts) = n.get_tile_size() {
                for &orig_out in &n.get_outputs() {
                    if let Some(chs) = downtiler.channel_map.get(&orig_out) {
                        for &ch in chs {
                            downtiler.original_tile_sizes.entry(ch).or_insert(ts.clone());
                        }
                    }
                }
            }

            let start = retiled_graph.len();
            retiled_graph.extend(nodes_vec);
            mapping.push((start..retiled_graph.len()).collect());
        }

        // Translate the pre-downtile tap indices to post-downtile output
        // channels via `mapping` (channel IDs are rewired by the visitor).
        let chunked_finals_roots: Vec<ChannelID> = chunked_tl_idxs
            .iter()
            .flat_map(|&oi| mapping[oi].iter().copied())
            .filter_map(|ri| {
                retiled_graph[ri]
                    .as_any()
                    .downcast_ref::<nodes::TakeLast>()
                    .map(|tl| tl.output)
            })
            .collect();
        derive_chunked_finals_bufferize_ranks(&mut retiled_graph, &chunked_finals_roots);

        (retiled_graph, mapping)
    }

    /// Tiled input stream shape: \[Dn, ..., D0, LR, LC\] => \[Dn, ..., D0, LR // PR, LC // PC, PR, PC\]
    /// - LR means logical row, PR means physical row
    /// - The inner two dimensions are the physical tiling dimensions (=self.physical_tile_size)
    ///
    /// Scalar input stream shape: [Dn, ..., D0, 1, 1] => [Dn, ..., D0, 1, 1, 1, 1]
    /// - The inner two dimensions are not the physical tile size as this can be processed through the scalar pipeline
    fn scale_shape(&self, shape: &[SymTileDim]) -> Vec<SymTileDim> {
        let row_size = &shape[shape.len() - 1];
        let col_size = &shape[shape.len() - 2];

        // Helper function to calculate fold for a dimension and the new inner dimension
        let calculate_fold = |dim: &SymTileDim| -> (SymTileDim, usize) {
            match dim {
                SymTileDim::Static(val) => {
                    // Check constraints only for static dimensions
                    // assert!(
                    //     *val >= self.physical_tile_size && *val % self.physical_tile_size == 0
                    //         || *val == 1,
                    //     "val: {} physical_tile_size: {}",
                    //     val,
                    //     self.physical_tile_size
                    // );

                    let fold_dim = (*val + self.physical_tile_size - 1) / self.physical_tile_size;
                    (SymTileDim::Static(fold_dim), self.physical_tile_size)
                }
                SymTileDim::Dynamic(atom) => {
                    // If the tile is a dynamic size, we require the dynamic size will
                    // satisfy the conditions we checked for static dimensions
                    let numerator = atom.clone() + self.physical_tile_size - 1;
                    (
                        SymTileDim::Dynamic(numerator / self.physical_tile_size),
                        self.physical_tile_size,
                    )
                }
            }
        };

        let (row_outer, row_inner) = calculate_fold(row_size);
        let (col_outer, col_inner) = calculate_fold(col_size);

        let mut new_dim = shape[..shape.len() - 2].to_vec();
        new_dim.extend([
            col_outer,
            row_outer,
            SymTileDim::Static(col_inner),
            SymTileDim::Static(row_inner),
        ]);

        new_dim
    }

    /// Exact PMU chunk length in physical tile entries. The two axes introduced
    /// by downtiling close a row at rank 1 and the logical tile at rank 2.
    /// Never infer from the cropped physical tile size or truncate an oversized
    /// count: zero is reserved for "unknown" in the hardware configuration.
    fn bufferize_size_hint(&self, rank: usize, logical_tile: &[SymTileDim; 2]) -> Option<u16> {
        let [Static(rows), Static(cols)] = logical_tile else { return None };
        let hw = self.physical_tile_size;
        if hw == 0 || *rows == 0 || *cols == 0 { return None; }
        let tile_rows = rows / hw + usize::from(rows % hw != 0);
        let tile_cols = cols / hw + usize::from(cols % hw != 0);
        let count = match rank {
            1 => tile_cols,
            2 => tile_rows.checked_mul(tile_cols)?,
            _ => return None,
        };
        u16::try_from(count).ok()
    }

    /// Apply [`Self::scale_shape`] to the last two entries of `shape` (logical LR/LC in
    /// tile units), preserving any outer stream / memory prefix.
    fn scale_shape_last_two(&self, shape: &[SymTileDim]) -> Vec<SymTileDim> {
        if shape.len() < 2 {
            return shape.to_vec();
        }
        let prefix = &shape[..shape.len() - 2];
        let scaled_tail = self.scale_shape(&shape[shape.len() - 2..]);
        let mut out = prefix.to_vec();
        out.extend(scaled_tail);
        out
    }

    /// step_perf: `tensor_shape_tiled` / `out_shape_tiled` trailing axes are **tile counts**
    /// (e.g. `[1, 1]` for one 64×64 tile), not element extents.  Physical fold comes from
    /// [`Self::scale_shape`] on the node's logical [`TileSizeable::get_tile_size`], same as
    /// [`Self::visit_address_writer`]: append the `[LR//PR, LC//PC]` prefix to both shapes and
    /// keep `tile_size = [PR, PC]`.
    fn downtile_address_reader_shapes(
        &self,
        out_shape: &[SymTileDim],
        tensor_shape: &[SymTileDim],
        logical_tile: &[SymTileDim; 2],
    ) -> (Vec<SymTileDim>, Vec<SymTileDim>) {
        let scaled_tile = self.scale_shape(logical_tile);
        let grid_fold = &scaled_tile[..scaled_tile.len().saturating_sub(2)];

        let mut new_tensor = tensor_shape.to_vec();
        new_tensor.extend_from_slice(grid_fold);

        let mut new_out = out_shape.to_vec();
        new_out.extend_from_slice(grid_fold);
        (new_out, new_tensor)
    }

    fn get_original_shape_of_input(&self, channel_id: ChannelID) -> Option<[SymTileDim; 2]> {
        self.original_tile_sizes.get(&channel_id).cloned()
    }

    fn get_scaled_shape_of_input(&self, channel_id: ChannelID) -> Option<Vec<SymTileDim>> {
        self.original_tile_sizes
            .get(&channel_id)
            .map(|s| self.scale_shape(s))
    }

    /// Crop the shape to the last two dimensions
    pub fn crop_shape(shape: &[SymTileDim]) -> [SymTileDim; 2] {
        [
            shape[shape.len() - 2].clone(),
            shape[shape.len() - 1].clone(),
        ]
    }

    /// Resolve a static [`SymTileDim`] to a `u16`, returning `None` (with a skip
    /// log) for dynamic dims or values that overflow `u16`. Used to capture the
    /// retile tile-grid extents (`Bufferize::retile_tile_dims`) for parallel
    /// ParallelConfig codegen.
    fn outer_dim_u16(dim: &SymTileDim, what: &str) -> Option<u16> {
        Self::outer_dim_div_u16(dim, 1, what)
    }

    /// Like [`Self::outer_dim_u16`] but first divides the extent by `div` (the
    /// parallel factor `p` for axes the upstream `Parallelize` splits across
    /// lanes — each lane only sees `extent/p` tiles along that axis). Returns
    /// `None` (with a skip log) for dynamic dims, non-divisible extents, or u16
    /// overflow.
    fn outer_dim_div_u16(dim: &SymTileDim, div: usize, what: &str) -> Option<u16> {
        let v = match dim {
            SymTileDim::Static(v) => *v,
            SymTileDim::Dynamic(_) => {
                eprintln!("downtiler: retile {what} extent is dynamic, skipping parallel cfg");
                return None;
            }
        };
        if div == 0 || v % div != 0 {
            eprintln!("downtiler: retile {what} extent {v} not divisible by parallel factor {div}, skipping parallel cfg");
            return None;
        }
        let q = v / div;
        if q > u16::MAX as usize {
            eprintln!("downtiler: retile {what} extent {q} overflows u16, skipping parallel cfg");
            return None;
        }
        Some(q as u16)
    }

    /// Per-axis ceil division of logical tile `L` (pre-downtile, from [`Self::original_tile_sizes`])
    /// by physical inner tile `P` (cropped `tile_size`).
    fn adapter_logical_over_physical_tile(
        logical: &[SymTileDim; 2],
        physical: &[SymTileDim; 2],
    ) -> [SymTileDim; 2] {
        [
            Self::sym_tile_dim_div_ceil(&logical[0], &physical[0]),
            Self::sym_tile_dim_div_ceil(&logical[1], &physical[1]),
        ]
    }

    fn sym_tile_dim_div_ceil(num: &SymTileDim, den: &SymTileDim) -> SymTileDim {
        match (num, den) {
            (SymTileDim::Static(n), SymTileDim::Static(d)) if *d > 0 => {
                SymTileDim::Static(((*n + d - 1) / d).max(1))
            }
            (SymTileDim::Dynamic(a), SymTileDim::Static(d)) if *d > 0 => {
                let numerator = a.clone() + *d - 1;
                SymTileDim::Dynamic(numerator / *d)
            }
            _ => SymTileDim::Static(1),
        }
    }

    fn get_node_par_factor(&self, _node: &dyn Node) -> usize {
        1
    }

    /// Accept full physical tiles and physical tiles that divide a physical tile.
    /// Physical tile lanes are padded by scale_shape; retiling retains the logical extent. Panics with a descriptive error if validation fails.
    fn validate_tile_size(&self, tile_size: &[SymTileDim; 2], transformation_name: &str, source: &str) {
        for (dim_idx, dim) in tile_size.iter().enumerate() {
            if let SymTileDim::Static(size) = dim {
                if *size == 0 || (*size % self.physical_tile_size != 0 && self.physical_tile_size % *size != 0) {
                    let dim_name = if dim_idx == 0 { "x" } else { "y" };
                    panic!(
                        "downtiler does not support transformation {} for {} tile size {:?}: {} dimension {} neither divides nor is a multiple of physical tile size {}",
                        transformation_name, source, tile_size, dim_name, size, self.physical_tile_size
                    );
                }
            }
        }
    }

    /// Validate tile sizes for a node: checks the node's own output tile size and all input tile sizes.
    fn validate_node_tile_sizes(&self, node: &dyn Node, transformation_name: &str) {
        if let Some(tile_size) = node.get_tile_size() {
            self.validate_tile_size(&tile_size, transformation_name, "node output");
        }
        for (input_idx, input_ch) in node.get_inputs().iter().enumerate() {
            if let Some(input_tile) = self.original_tile_sizes.get(input_ch) {
                self.validate_tile_size(input_tile, transformation_name, &format!("input {}", input_idx));
            }
        }
    }

    /// Find the producer node's `parallel_factor` for an output channel.
    /// Returns `None` if no node in the input graph produces this channel
    /// (e.g. a top-level external input).
    fn find_producer_par(&self, ch: ChannelID) -> Option<usize> {
        self.nodes
            .iter()
            .find(|n| n.get_outputs().contains(&ch))
            .map(|_| 1usize)
    }

    /// Look up the per-partition channel IDs for `input` in `channel_map`,
    /// lazily pre-allocating them if the producer has not yet been visited.
    ///
    /// This is what makes feedback edges through cycles (e.g. Bufferize
    /// `token_request` fed by a downstream RepeatStatic / RepeatRef whose
    /// input is the same Bufferize's `token_output`) survive downtiling:
    /// when we visit the consumer side of the cycle first, we still allocate
    /// the producer's per-partition channels at the producer's own par_factor
    /// and register them so the producer's later visit picks them up.
    fn get_or_alloc_channels(&mut self, input: ChannelID) -> Vec<ChannelID> {
        if let Some(chs) = self.channel_map.get(&input) {
            return chs.clone();
        }
        let Some(producer_par) = self.find_producer_par(input) else {
            return vec![input];
        };
        let pre_alloc: Vec<ChannelID> = (0..producer_par).map(|_| ChannelID::new()).collect();
        self.channel_map.insert(input, pre_alloc.clone());
        self.channel_par.insert(input, producer_par);
        if let Some(ts) = self.original_tile_sizes.get(&input).cloned() {
            for &ch in &pre_alloc {
                self.original_tile_sizes.entry(ch).or_insert(ts.clone());
            }
        }
        for &ch in &pre_alloc {
            crate::compiler::graph::channel_provenance::inherit(input, ch);
        }
        pre_alloc
    }

    /// Adapt one input channel from its producer's par_factor to `target_par`.
    fn adapt_one_input(
        &mut self,
        input: ChannelID,
        target_par: usize,
        tile_size: [SymTileDim; 2],
        adapter_nodes: &mut Vec<Box<dyn Node>>,
    ) -> Vec<ChannelID> {
        let from_channels = self.get_or_alloc_channels(input);
        let from_par = from_channels.len();

        if from_par == target_par {
            from_channels
        } else if from_par < target_par {
            assert!(
                target_par % from_par == 0,
                "Cannot scale par {} -> {}: not divisible",
                from_par,
                target_par
            );
            let factor = target_par / from_par;
            let mut scattered: Vec<Vec<ChannelID>> = Vec::new();
            for &ch in &from_channels {
                let outputs: Vec<ChannelID> = (0..factor).map(|_| ChannelID::new()).collect();
                let logical_ratio = self
                    .get_original_shape_of_input(ch)
                    .map(|orig| Self::adapter_logical_over_physical_tile(&orig, &tile_size));
                adapter_nodes.push(Box::new(Parallelize::new_with_tile_size(
                    ch,
                    outputs.clone(),
                    factor,
                    0,
                    tile_size.clone(),
                    logical_ratio,
                )) as Box<dyn Node>);
                if let Some(ts) = self.original_tile_sizes.get(&ch).cloned() {
                    for &o in &outputs {
                        self.original_tile_sizes.entry(o).or_insert(ts.clone());
                    }
                }
                for &o in &outputs {
                    crate::compiler::graph::channel_provenance::inherit(ch, o);
                }
                scattered.push(outputs);
            }
            let mut interleaved = Vec::with_capacity(target_par);
            for j in 0..factor {
                for i in 0..from_par {
                    interleaved.push(scattered[i][j]);
                }
            }
            interleaved
        } else {
            assert!(
                from_par % target_par == 0,
                "Cannot scale par {} -> {}: not divisible",
                from_par,
                target_par
            );
            let factor = from_par / target_par;
            let mut result = Vec::with_capacity(target_par);
            for i in 0..target_par {
                let group: Vec<ChannelID> = (0..factor)
                    .map(|j| from_channels[i + j * target_par])
                    .collect();
                let out = ChannelID::new();
                let logical_ratio = self
                    .get_original_shape_of_input(from_channels[i])
                    .map(|orig| Self::adapter_logical_over_physical_tile(&orig, &tile_size));
                adapter_nodes.push(Box::new(Deparallelize::new_with_tile_size(
                    group,
                    out,
                    tile_size.clone(),
                    logical_ratio,
                )) as Box<dyn Node>);
                if let Some(ts) = self.original_tile_sizes.get(&from_channels[i]).cloned() {
                    self.original_tile_sizes.entry(out).or_insert(ts);
                }
                crate::compiler::graph::channel_provenance::inherit(from_channels[i], out);
                result.push(out);
            }
            result
        }
    }

    /// Adapt input channels from their producer's par_factor to `target_par`.
    /// Returns `(adapted_per_input, adapter_nodes)` where `adapted_per_input[i]`
    /// has exactly `target_par` channel IDs for the i-th original input.
    fn adapt_inputs(
        &mut self,
        original_inputs: &[ChannelID],
        target_par: usize,
        tile_size: [SymTileDim; 2],
    ) -> (Vec<Vec<ChannelID>>, Vec<Box<dyn Node>>) {
        let mut adapted = Vec::new();
        let mut adapter_nodes: Vec<Box<dyn Node>> = Vec::new();

        for &input in original_inputs {
            adapted.push(self.adapt_one_input(input, target_par, tile_size.clone(), &mut adapter_nodes));
        }

        (adapted, adapter_nodes)
    }

    /// Adapt a control/selector channel to `target_par` copies by literal repetition
    /// ([`nodes::Broadcast`]), instead of the physical-scatter ([`Parallelize`]) semantics
    /// [`Downtiler::adapt_one_input`] uses for tiled data inputs. Used for the `index` input of
    /// [`nodes::RowWiseAppend`]/[`nodes::ColWiseAppend`]: downtiling splits the base tensor and
    /// appended row/column across `target_par` parallel copies, but every copy must see the
    /// *same* index value, not a physically-scattered slice of it.
    fn adapt_index_input_by_repeat(
        &mut self,
        input: ChannelID,
        target_par: usize,
        adapter_nodes: &mut Vec<Box<dyn Node>>,
    ) -> Vec<ChannelID> {
        let from_channels = self.get_or_alloc_channels(input);
        let from_par = from_channels.len();

        if from_par == target_par {
            return from_channels;
        }
        assert_eq!(
            from_par, 1,
            "RowWiseAppend/ColWiseAppend index repeat expects a single producer copy (got {from_par} -> {target_par})"
        );

        let outputs: Vec<ChannelID> = (0..target_par).map(|_| ChannelID::new()).collect();
        if let Some(ts) = self.original_tile_sizes.get(&from_channels[0]).cloned() {
            for &o in &outputs {
                self.original_tile_sizes.entry(o).or_insert(ts.clone());
            }
        }
        for &o in &outputs {
            crate::compiler::graph::channel_provenance::inherit(from_channels[0], o);
        }
        adapter_nodes.push(Box::new(nodes::Broadcast::new(from_channels[0], outputs.clone())) as Box<dyn Node>);
        outputs
    }

    /// Allocate per-partition output channels for `node`, reusing any entries
    /// already in `channel_map` (pre-allocated by an earlier consumer that sat
    /// on a back-edge), and register them in `channel_map` / `channel_par` /
    /// `original_tile_sizes`.
    fn alloc_outputs_for(
        &mut self,
        node: &dyn Node,
        pf: usize,
    ) -> Vec<Vec<ChannelID>> {
        let orig_outputs = node.get_outputs();
        let output_channels: Vec<Vec<ChannelID>> = orig_outputs
            .iter()
            .map(|out_ch| {
                self.channel_map
                    .get(out_ch)
                    .cloned()
                    .unwrap_or_else(|| (0..pf).map(|_| ChannelID::new()).collect())
            })
            .collect();

        for (k, orig_out) in orig_outputs.iter().enumerate() {
            assert!(
                output_channels[k].len() == pf,
                "Pre-allocated channel count {} for {:?} disagrees with par_factor {} of producer {:?}",
                output_channels[k].len(), orig_out, pf, node,
            );
            self.channel_map.insert(*orig_out, output_channels[k].clone());
            self.channel_par.insert(*orig_out, pf);
            for &ch in &output_channels[k] {
                crate::compiler::graph::channel_provenance::inherit(*orig_out, ch);
            }
        }

        if let Some(ts) = node.get_tile_size() {
            for out_chs in &output_channels {
                for &ch in out_chs {
                    self.original_tile_sizes.entry(ch).or_insert(ts.clone());
                }
            }
        }

        output_channels
    }

    /// Set up replication context: pre-allocate (or pick up pre-allocated)
    /// output channels, adapt inputs, and register mappings in `channel_map` /
    /// `channel_par`.
    ///
    /// Two flavors of feedback edge are handled implicitly:
    ///
    /// - **Self-loop on one node** (e.g. Bufferize where `token_outputs[i]` ==
    ///   `token_requests[j]`, the same `ChannelID`): outputs are allocated and
    ///   registered first, so when we adapt the matching input, `channel_map`
    ///   already returns the node's own per-partition output channels and the
    ///   loop survives.
    /// - **Cycle through another node** (e.g. Bufferize.token_output →
    ///   RepeatStatic.input, RepeatStatic.output → Bufferize.token_request):
    ///   when the consumer (Bufferize) is visited before the producer
    ///   (RepeatStatic), `adapt_one_input` lazily pre-allocates the producer's
    ///   per-partition channels at the producer's true `parallel_factor` and
    ///   registers them. When the producer is later visited, it picks those
    ///   channels back up here.
    ///
    /// Returns `(ctx, adapter_nodes)` so adapter nodes can be consumed without
    /// partially moving the context.
    fn begin_visit(
        &mut self,
        node: &dyn Node,
        tile_size: [SymTileDim; 2],
    ) -> (VisitContext, Vec<Box<dyn Node>>) {
        let pf = self.get_node_par_factor(node);
        let orig_inputs = node.get_inputs();
        let orig_outputs = node.get_outputs();

        let output_channels = self.alloc_outputs_for(node, pf);

        let (adapted_inputs, adapter_nodes) =
            self.adapt_inputs(&orig_inputs, pf, tile_size.clone());

        (VisitContext {
            pf,
            adapted_inputs,
            output_channels,
            orig_inputs,
            orig_outputs,
        }, adapter_nodes)
    }

    /// Per-copy retile helper for implicit-broadcast binary elementwise Map.
    /// Returns retiled nodes for a single parallel copy (already wired).
    fn handle_implicit_broadcast_map_elementwise(
        &self,
        node: &nodes::Map,
    ) -> Vec<Box<dyn Node>> {
        assert_eq!(
            node.inputs.len(),
            2,
            "We only support implicit broadcast for binary elementwise operations for now. {:?}",
            node
        );
        let lhs = node.get_inputs()[0];
        let rhs = node.get_inputs()[1];

        let lhs_shape = self.get_original_shape_of_input(lhs).unwrap();
        let rhs_shape = self.get_original_shape_of_input(rhs).unwrap();

        let mut nodes = vec![];


        // [LR // PR, 1] => [LR // PR, 1, LC // PC] => [LR // PR, LC // PC]
        if lhs_shape[1] == SymTileDim::Static(1)
            && rhs_shape[1] != SymTileDim::Static(1)
            && lhs_shape[0] == rhs_shape[0]
        {
            // LHS is broadcasted along columns
            // We need to insert a RepeatStatic or ExpandRef before the Map node for LHS
            match rhs_shape[1] {
                SymTileDim::Static(_n) => {
                    let rhs_downtiled = self.scale_shape(&rhs_shape);

                    let n = match &rhs_downtiled[1] {
                        SymTileDim::Static(val) => *val,
                        SymTileDim::Dynamic(_) => panic!("Something went wrong while tiling the Map node with implicit broadcast: {:?}", node),
                    };
                    // Insert RepeatStatic
                    let repeated_lhs = ChannelID::new();
                    let flatten_lhs = ChannelID::new();
                    let rpt = nodes::RepeatStatic::new_with_tile_size(
                        lhs,
                        n,
                        repeated_lhs,
                        Downtiler::crop_shape(&self.scale_shape(&lhs_shape)),
                    );
                    let flatten = nodes::Flatten::new_with_tile_size(
                        repeated_lhs,
                        flatten_lhs,
                        vec![1],
                        Downtiler::crop_shape(&self.scale_shape(&lhs_shape)),
                    );
                    let mut my_map = node.clone();
                    my_map.inputs = vec![flatten_lhs, rhs];
                    my_map.tile_size = Some(Downtiler::crop_shape(&self.scale_shape(&rhs_shape)));
                    nodes.push(Box::new(rpt) as Box<dyn Node>);
                    nodes.push(Box::new(flatten) as Box<dyn Node>);
                    nodes.push(Box::new(my_map) as Box<dyn Node>);
                }
                SymTileDim::Dynamic(_) => {
                    // Insert ExpandRef
                    todo!()
                }
            }
        } else if rhs_shape[1] == SymTileDim::Static(1)
            && lhs_shape[1] != SymTileDim::Static(1)
            && lhs_shape[0] == rhs_shape[0]
        {
            // RHS is broadcasted along columns
            // We need to insert a RepeatStatic or ExpandRef before the Map node for RHS
            match lhs_shape[1] {
                SymTileDim::Static(_n) => {
                    let lhs_downtiled = self.scale_shape(&lhs_shape);

                    let n = match &lhs_downtiled[1] {
                        SymTileDim::Static(val) => *val,
                        SymTileDim::Dynamic(_) => panic!("Something went wrong while tiling the Map node with implicit broadcast: {:?}", node),
                    };
                    // Insert RepeatStatic
                    let repeated_rhs = ChannelID::new();
                    let flatten_rhs = ChannelID::new();
                    let rpt = nodes::RepeatStatic::new_with_tile_size(
                        rhs,
                        n,
                        repeated_rhs,
                        Downtiler::crop_shape(&self.scale_shape(&rhs_shape)),
                    );
                    let flatten = nodes::Flatten::new_with_tile_size(
                        repeated_rhs,
                        flatten_rhs,
                        vec![1],
                        Downtiler::crop_shape(&self.scale_shape(&lhs_shape)),
                    );
                    let mut my_map = node.clone();
                    my_map.inputs = vec![lhs, flatten_rhs];
                    my_map.tile_size = Some(Downtiler::crop_shape(&self.scale_shape(&lhs_shape)));
                    nodes.push(Box::new(rpt) as Box<dyn Node>);
                    nodes.push(Box::new(flatten) as Box<dyn Node>);
                    nodes.push(Box::new(my_map) as Box<dyn Node>);
                }
                SymTileDim::Dynamic(_) => {
                    // Insert ExpandRef
                    todo!()
                }
            }
        } else if lhs_shape[1] == rhs_shape[1]
            && ((lhs_shape[0] == SymTileDim::Static(1) && rhs_shape[0] != SymTileDim::Static(1))
                || (rhs_shape[0] == SymTileDim::Static(1) && lhs_shape[0] != SymTileDim::Static(1)))
        {
            let broadcast_lhs = lhs_shape[0] == SymTileDim::Static(1);
            let (row, full_shape) = if broadcast_lhs { (lhs, rhs_shape) } else { (rhs, lhs_shape) };
            let scaled = self.scale_shape(&full_shape);
            let n = match scaled[0] {
                SymTileDim::Static(n) => n,
                SymTileDim::Dynamic(_) => todo!("dynamic row broadcast"),
            };
            let tile = Downtiler::crop_shape(&scaled);
            if n == 1 {
                // No physical row replay is needed when GQA fits in one tile.
                // Scalar-generated masks lack tensor stop axes: buffering at
                // rank 1 collects the whole mask sequence before its first
                // reference. Forward tiles and retain the map's token source.
                let mut map = node.clone();
                map.tile_size = Some(tile);
                return vec![Box::new(map)];
            }
            // Replay the entire row (all column tiles), not each tile n times.
            // Buffer rank 1 preserves column boundaries. Repeating its reference
            // adds the new row axis; flatten rank 2 removes the old singleton row.
            let token = ChannelID::new();
            let request = ChannelID::new();
            let replayed = ChannelID::new();
            let expanded = ChannelID::new();
            let mut buffer = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                vec![row], vec![token], vec![request], vec![replayed],
                1, vec![], false, None, next_id(), tile.clone(),
            );
            buffer.size_hint = self.bufferize_size_hint(1, &full_shape);
            buffer.evict_priority = Some(3);
            let repeat = nodes::RepeatStatic::new_with_tile_size(token, n, request, tile.clone());
            let flatten = nodes::Flatten::new_with_tile_size(replayed, expanded, vec![2], tile.clone());
            let mut map = node.clone();
            map.inputs = if broadcast_lhs { vec![expanded, rhs] } else { vec![lhs, expanded] };
            map.tile_size = Some(tile);
            nodes.push(Box::new(buffer));
            nodes.push(Box::new(repeat));
            nodes.push(Box::new(flatten));
            nodes.push(Box::new(map));
        } else if (lhs_shape[1] == SymTileDim::Static(1)
            && rhs_shape[0] == SymTileDim::Static(1)
            && lhs_shape[0] != SymTileDim::Static(1)
            && rhs_shape[1] != SymTileDim::Static(1))
            || (rhs_shape[1] == SymTileDim::Static(1)
                && lhs_shape[0] == SymTileDim::Static(1)
                && rhs_shape[0] != SymTileDim::Static(1)
                && lhs_shape[1] != SymTileDim::Static(1))
        {
            // Outer-product broadcast: [M, 1] x [1, N] or [1, N] x [M, 1] -> [M, N].
            let lhs_is_col = lhs_shape[1] == SymTileDim::Static(1);
            let (col_edge, col_shape, row_edge, row_shape) = if lhs_is_col {
                (lhs, lhs_shape, rhs, rhs_shape)
            } else {
                (rhs, rhs_shape, lhs, lhs_shape)
            };
            let full_shape = [col_shape[0].clone(), row_shape[1].clone()];
            let scaled = self.scale_shape(&full_shape);
            let row_tiles = match scaled[0] {
                SymTileDim::Static(n) => n,
                SymTileDim::Dynamic(_) => todo!("dynamic outer-product row broadcast"),
            };
            let col_tiles = match scaled[1] {
                SymTileDim::Static(n) => n,
                SymTileDim::Dynamic(_) => todo!("dynamic outer-product col broadcast"),
            };
            let tile = Downtiler::crop_shape(&scaled);
            let col_tile = Downtiler::crop_shape(&self.scale_shape(&col_shape));

            let col_in = if col_tiles > 1 {
                let repeated = ChannelID::new();
                let flattened = ChannelID::new();
                nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                    col_edge, col_tiles, repeated, col_tile.clone(),
                )));
                nodes.push(Box::new(nodes::Flatten::new_with_tile_size(
                    repeated, flattened, vec![1], col_tile,
                )));
                flattened
            } else {
                col_edge
            };

            let row_in = if row_tiles > 1 {
                let token = ChannelID::new();
                let request = ChannelID::new();
                let replayed = ChannelID::new();
                let expanded = ChannelID::new();
                let mut buffer = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![row_edge], vec![token], vec![request], vec![replayed],
                    1, vec![], false, None, next_id(), tile.clone(),
                );
                buffer.size_hint = self.bufferize_size_hint(1, &full_shape);
                buffer.evict_priority = Some(3);
                nodes.push(Box::new(buffer));
                nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                    token, row_tiles, request, tile.clone(),
                )));
                nodes.push(Box::new(nodes::Flatten::new_with_tile_size(
                    replayed, expanded, vec![2], tile.clone(),
                )));
                expanded
            } else {
                row_edge
            };

            let mut map = node.clone();
            map.inputs = if lhs_is_col { vec![col_in, row_in] } else { vec![row_in, col_in] };
            map.tile_size = Some(tile);
            nodes.push(Box::new(map));
        } else {
            panic!(
                "Unsupported implicit broadcast case for Map node: {:?}\nlhs_shape={:?} rhs_shape={:?}",
                node, lhs_shape, rhs_shape
            );
        }
        return nodes;
    }

    /// Broadcast-adapt one streamed operand of a `Scan`'s fold `Map`
    /// against the carried state's tile shape (design doc §6, "also needed
    /// for the cascade"): `visit_scan` builds its fold `Map`s directly, so
    /// they never pass through `visit_map`'s
    /// `handle_implicit_broadcast_map_elementwise` adapter -- yet exactly
    /// the same mismatch arises. The state tile folds into
    /// `fold(d0) * fold(d1)` physical tiles per step (arriving
    /// d0-fold-major, d1-fold innermost -- `scale_shape` appends
    /// `[fold(d0), fold(d1)]` in that order), while a broadcast operand
    /// like a per-row `[R, 1]` rescale folds into fewer; zipping them raw
    /// pairs physical tiles by arrival order and computes garbage (this is the
    /// "o-scan fold zipped 8 against 32" failure at `[32,64]`).
    ///
    /// Same `RepeatStatic(n) + Flatten` recipe as the `visit_map` adapter:
    /// - `[R, 1]` against `[R, C]`: repeat each operand physical tile
    ///   `fold(C)` times consecutively (d1 folds are innermost, so
    ///   consecutive repetition lands each copy on the right state
    ///   physical tile); `Flatten` on axis 1.
    /// - `[1, C]` against `[R, C]`: repeat by `fold(R)`; `Flatten` axis 0.
    /// - `[1, 1]` scalar: repeat by the full `fold(R) * fold(C)`.
    ///
    /// In-tile broadcast (e.g. a folded `[16,1]` physical tile zipped against a
    /// `[16,16]` one) stays the compute unit's own elementwise-broadcast
    /// job, as everywhere else -- this only fixes the physical tile
    /// *multiplicity*. Returns the channel to feed the fold `Map` (the
    /// operand itself when no adaptation is needed).
    fn adapt_scan_fold_operand(
        &mut self,
        operand: ChannelID,
        state_shape: &[SymTileDim; 2],
        result: &mut Vec<Box<dyn Node>>,
    ) -> ChannelID {
        let Some(op_shape) = self.get_original_shape_of_input(operand) else {
            return operand;
        };
        if op_shape == *state_shape {
            return operand;
        }
        let fold = |dim: &SymTileDim| -> usize {
            match dim {
                SymTileDim::Static(v) => (*v + self.physical_tile_size - 1) / self.physical_tile_size,
                SymTileDim::Dynamic(_) => 1,
            }
        };
        let one = SymTileDim::Static(1);
        let (n, flatten_axis) = if op_shape[1] == one
            && state_shape[1] != one
            && op_shape[0] == state_shape[0]
        {
            (fold(&state_shape[1]), 1usize)
        } else if op_shape[0] == one
            && state_shape[0] != one
            && op_shape[1] == state_shape[1]
        {
            (fold(&state_shape[0]), 0usize)
        } else if op_shape[0] == one && op_shape[1] == one {
            (fold(&state_shape[0]) * fold(&state_shape[1]), 1usize)
        } else {
            panic!(
                "Scan fold operand shape {:?} is not broadcastable against the \
                 carried state's tile {:?}",
                op_shape, state_shape
            );
        };
        if n <= 1 {
            // The state doesn't fold along the broadcast axis, so the
            // physical tile cardinalities already agree.
            return operand;
        }
        let op_tile = Downtiler::crop_shape(&self.scale_shape(&op_shape));
        let repeated = ChannelID::new();
        let flattened = ChannelID::new();
        result.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
            operand,
            n,
            repeated,
            op_tile.clone(),
        )));
        result.push(Box::new(nodes::Flatten::new_with_tile_size(
            repeated,
            flattened,
            vec![flatten_axis],
            op_tile,
        )));
        // The adapted stream now matches the state's physical tile multiplicity.
        self.original_tile_sizes.insert(flattened, state_shape.clone());
        flattened
    }
}

impl<'a> NodeVisitor for Downtiler<'a> {
    fn visit_address_reader(&mut self, node: &nodes::AddressReader) -> Box<dyn std::any::Any> {
        let pf = self.get_node_par_factor(node);
        let logical_tile = node.get_tile_size().unwrap();
        let physical_scaled = self.scale_shape(&logical_tile);
        let logical_physical_scale = physical_scaled[0].clone() * physical_scaled[1].clone();
        let cropped = Downtiler::crop_shape(&physical_scaled);

        let orig_outputs = node.get_outputs();
        let output_channels = self.alloc_outputs_for(node, pf);

        let mut result: Vec<Box<dyn Node>> = Vec::new();
        for par_idx in 0..pf {
            let mut my_reader = node.clone();
            my_reader.tile_size = Some(cropped.clone());
            (my_reader.out_shape_tiled, my_reader.tensor_shape_tiled) =
                self.downtile_address_reader_shapes(
                    &my_reader.out_shape_tiled,
                    &my_reader.tensor_shape_tiled,
                    &logical_tile,
                );
            my_reader.stride_tiled = my_reader
                .stride_tiled
                .iter()
                .map(|dim| dim.clone() * logical_physical_scale.clone())
                .collect();
            my_reader.stride_tiled.extend(vec![
                // Strides are in physical tiles, not scalar lanes.
                physical_scaled[1].clone(),
                SymTileDim::Static(1),
            ]);

            if my_reader.transposed_read {
                let len = my_reader.stride_tiled.len();
                if len >= 2 { my_reader.stride_tiled.swap(len - 2, len - 1); }
                let len = my_reader.out_shape_tiled.len();
                if len >= 2 { my_reader.out_shape_tiled.swap(len - 2, len - 1); }
                let len = my_reader.tensor_shape_tiled.len();
                if len >= 2 { my_reader.tensor_shape_tiled.swap(len - 2, len - 1); }
                if let Some(os) = my_reader.meta.out_shape.as_mut() {
                    let olen = os.len();
                    if olen >= 2 { os.swap(olen - 2, olen - 1); }
                }
            }

            if pf > 1 {
                let par_dim = my_reader.out_shape_tiled.len() - 1;
                my_reader.out_shape_tiled[par_dim] =
                    my_reader.out_shape_tiled[par_dim].clone() / pf;
                my_reader.stride_tiled[par_dim] =
                    my_reader.stride_tiled[par_dim].clone() * pf;
                my_reader.par_offset = par_idx;
                if par_idx > 0 {
                    // my_reader.input = ChannelID::new();
                }
            }

            // Normalize linear AddressReader shapes once in the compiler IR so
            // both BSV codegen and rustsim dfsim consume the exact same shape
            // without any backend-specific leading-singleton fixups.
            (
                my_reader.tensor_shape_tiled,
                my_reader.out_shape_tiled,
                my_reader.stride_tiled,
            ) = crate::compiler::passes::config_gen::config::normalize_ar_linear_shapes(
                my_reader.tensor_shape_tiled,
                my_reader.out_shape_tiled,
                my_reader.stride_tiled,
            );

            for (k, orig_out) in orig_outputs.iter().enumerate() {
                my_reader.rewrite_target(*orig_out, vec![output_channels[k][par_idx]]);
            }
            result.push(Box::new(my_reader) as Box<dyn Node>);
        }
        Box::new(result)
    }

    /// [`nodes::IndexedRangeReader`]: same shape/stride downtile math as [`Downtiler::visit_address_reader`]
    /// (the "linear" address reader) — `downtile_address_reader_shapes` + stride rescale +
    /// transposed-read axis swap + per-lane `par_offset` slicing. Unlike `AddressReader`, this
    /// node has real `idx`/`seq_len` inputs, so channel adaptation goes through the standard
    /// `begin_visit`/`wire_copy` path instead of `AddressReader`'s input-less manual wiring.
    fn visit_indexed_range_reader(&mut self, node: &nodes::IndexedRangeReader) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "IndexedRangeReader");
        let logical_tile = node.get_tile_size().unwrap();
        let physical_scaled = self.scale_shape(&logical_tile);
        let logical_physical_scale = physical_scaled[0].clone() * physical_scaled[1].clone();
        let cropped = Downtiler::crop_shape(&physical_scaled);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..ctx.pf {
            let mut my_reader = node.clone();
            my_reader.tile_size = Some(cropped.clone());
            (my_reader.out_shape_tiled, my_reader.tensor_shape_tiled) =
                self.downtile_address_reader_shapes(
                    &my_reader.out_shape_tiled,
                    &my_reader.tensor_shape_tiled,
                    &logical_tile,
                );
            my_reader.stride_tiled = my_reader
                .stride_tiled
                .iter()
                .map(|dim| dim.clone() * logical_physical_scale.clone())
                .collect();
            my_reader.stride_tiled.extend(vec![
                // Strides are in physical tiles, not scalar lanes.
                physical_scaled[1].clone(),
                SymTileDim::Static(1),
            ]);

            if my_reader.transposed_read {
                let len = my_reader.stride_tiled.len();
                if len >= 2 { my_reader.stride_tiled.swap(len - 2, len - 1); }
                let len = my_reader.out_shape_tiled.len();
                if len >= 2 { my_reader.out_shape_tiled.swap(len - 2, len - 1); }
                let len = my_reader.tensor_shape_tiled.len();
                if len >= 2 { my_reader.tensor_shape_tiled.swap(len - 2, len - 1); }
                if let Some(os) = my_reader.meta.out_shape.as_mut() {
                    let olen = os.len();
                    if olen >= 2 { os.swap(olen - 2, olen - 1); }
                }
            }

            if ctx.pf > 1 {
                let par_dim = my_reader.out_shape_tiled.len() - 1;
                my_reader.out_shape_tiled[par_dim] =
                    my_reader.out_shape_tiled[par_dim].clone() / ctx.pf;
                my_reader.stride_tiled[par_dim] =
                    my_reader.stride_tiled[par_dim].clone() * ctx.pf;
                my_reader.par_offset = par_idx;
            }

            ctx.wire_copy(&mut my_reader, par_idx);
            result.push(Box::new(my_reader) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn std::any::Any> {
        let ts = node.get_tile_size()
            .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
        let (ctx, mut result) = self.begin_visit(node, ts);
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    /// `Filter` is normally only ever produced BY `visit_scan`'s own
    /// lowering (`result.push`-ed directly, already at the downtiled
    /// shape, never re-visited). This handles it as a standalone
    /// pre-downtile node too -- e.g. for keeping an external stream
    /// aligned with a `Scan`'s own filtered `prior`/`next` outputs when
    /// cascading a second computation off of them. The keep/drop
    /// predicate itself (`scan_predicate`) doesn't depend on tile shape,
    /// so this is a plain pass-through/retile, identical in shape to
    /// `visit_broadcast`.
    fn visit_filter(&mut self, node: &nodes::Filter) -> Box<dyn std::any::Any> {
        let ts = node.get_tile_size()
            .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
        let (ctx, mut result) = self.begin_visit(node, ts);
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    /// Plain pass-through/retile, identical in shape to `visit_filter` --
    /// `Literal`'s one chosen constant value doesn't depend on tile shape
    /// either.
    fn visit_literal(&mut self, node: &nodes::Literal) -> Box<dyn std::any::Any> {
        let ts = node.get_tile_size()
            .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
        // A `Literal` feeding a `Scan`'s `ctr` port is `Select`'s `ctr_max`
        // source and must answer once per loop invocation. The parser set
        // `count` from the *declared* (pre-downtile) stream shape; downtiling
        // adds the state tile's own fold axes inside the scanned one, each of
        // which is an independent loop carry and so an extra invocation, so
        // the post-downtile count is taken from `compute_scan_invocations`
        // (see its doc) -- the same map `visit_scan` uses for the matching
        // trigger `Counter`, so the two can't drift apart. Every other
        // `Literal` keeps whatever count it was built with.
        let invocations = self
            .scan_invocations
            .get(&node.output)
            .copied();
        let (ctx, mut result) = self.begin_visit(node, ts);
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            if let Some(n) = invocations {
                copy.count = n;
            }
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    /// Plain pass-through/retile, identical in shape to `visit_filter`.
    ///
    /// Note the absence of a `rank` adjustment, unlike `visit_bufferize` and
    /// `visit_promote` just below: `TakeLast`'s rank is compared against
    /// `t_st`, which closes logical levels only and so is untouched by the
    /// two physical dims downtiling appends here. Shifting it would push the
    /// test past every level the stream actually closes and drop the final
    /// tile entirely. The `node.clone()` carries the rank through unchanged.
    fn visit_take_last(&mut self, node: &nodes::TakeLast) -> Box<dyn std::any::Any> {
        let ts = node.get_tile_size()
            .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
        let (ctx, mut result) = self.begin_visit(node, ts);
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_bufferize(&mut self, node: &nodes::Bufferize) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "Bufferize");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);
        let (ctx, mut result) = self.begin_visit(node, cropped.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(cropped.clone());
            copy.rank += 2;
            copy.size_hint = self.bufferize_size_hint(copy.rank, &node.get_tile_size().unwrap());
            ctx.wire_copy(&mut copy, par_idx);
            // The hardware passthrough FIFO preserves st/t_st. Unlike a
            // storing Bufferize, it cannot introduce Streamify's singleton
            // replay axis. Materialize that axis explicitly so the frontend
            // Bufferize -> Streamify([1]) -> Flatten idiom stays an identity.
            if copy.passthrough && copy.token_promotes_t_st_level {
                assert_eq!(copy.data_outputs.len(), 1);
                let output = copy.data_outputs[0];
                let raw = ChannelID::new();
                copy.data_outputs[0] = raw;
                let promote = nodes::Promote::new_with_tile_size(
                    raw, output, copy.rank, cropped.clone());
                result.push(Box::new(copy) as Box<dyn Node>);
                result.push(Box::new(promote) as Box<dyn Node>);
                continue;
            }
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn std::any::Any> {
        println!("Visiting map {:?}", node);
        assert!(node.func.operations.len() == 1);

        let old_dim = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&old_dim);
        let cropped = Downtiler::crop_shape(&new_dim);
        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        match &node.func.operations[0].0 {
            Operation::TopKMultihot { k, width, columns, rank, serial_stream, mock_file, .. } => {
                assert_eq!(node.inputs.len(), 1, "TopKMultihot is unary");
                assert!(mock_file.is_none() || ctx.pf==1, "Mock TopK currently requires parallel factor 1; use per-lane files for replicated operators");
                if *serial_stream {
                    assert!(*k > 0 && *k <= 65535, "TopK serial_stream k must be in 1..=65535");
                    let phys_rank = if *rank > 0 { *rank + 2 } else { 0 };
                    assert!(phys_rank <= 7, "TopK serial_stream physical rank {phys_rank} exceeds 3-bit limit");
                    for par_idx in 0..ctx.pf {
                        let mut copy = node.clone();
                        ctx.wire_copy(&mut copy, par_idx);
                        copy.tile_size = Some([SymTileDim::Static(1), SymTileDim::Static(1)]);
                        copy.func.operations[0].0 = Operation::TopKMultihot {
                            k: *k,
                            width: *width,
                            columns: *columns,
                            lanes: 0,
                            rank: phys_rank,
                            serial_stream: true,
                            mock_file: *mock_file,
                        };
                        result.push(Box::new(copy) as Box<dyn Node>);
                    }
                    return Box::new(result);
                }
                assert!(self.physical_tile_size == 16, "TopKMultihot currently targets 16-column hardware rows");
                assert!(*width > 0 && *width <= *columns && *columns <= 256 && *k <= *width);
                let input_shape = self.get_original_shape_of_input(node.inputs[0]).expect("TopKMultihot input shape");
                let already_dense=input_shape[0]!=SymTileDim::Static(1);
                if already_dense {assert_eq!(input_shape[1],SymTileDim::Static(16));}
                for par_idx in 0..ctx.pf {
                    let mut copy = node.clone();
                    ctx.wire_copy(&mut copy, par_idx);
                    copy.tile_size = Some([SymTileDim::Static(1), SymTileDim::Static(1)]);
                    copy.func.operations[0].0 = Operation::TopKMultihot {
                        k: *k, width: *width, columns: *columns, lanes: 256, rank: 0, serial_stream: false, mock_file: *mock_file,
                    };
                    // Pack low physical rows into one dense 16x16 tile. The
                    // gather removes the two physical subdivision ranks.
                    let packed = ChannelID::new();
                    if already_dense {
                        let middle=ChannelID::new();
                        result.push(Box::new(nodes::Flatten::new_with_tile_size(copy.inputs[0],middle,vec![1],input_shape.clone())) as Box<dyn Node>);
                        result.push(Box::new(nodes::Flatten::new_with_tile_size(middle,packed,vec![1],input_shape.clone())) as Box<dyn Node>);
                    } else {
                        let mut gather = nodes::AccumRetile::new_with_tile_size(
                            copy.inputs[0], packed, 2, 16, nodes::AccumRetileAxis::Row,
                            [SymTileDim::Static(16), SymTileDim::Static(16)]);
                        gather.bf16_rows = true;
                        result.push(Box::new(gather) as Box<dyn Node>);
                    }
                    copy.inputs[0] = packed;
                    result.push(Box::new(copy) as Box<dyn Node>);
                }
                Box::new(result)
            }
            Operation::Add(_, _)
            | Operation::Sub(_, _)
            | Operation::Mul(_, _)
            | Operation::Div(_, _)
            | Operation::Max(_, _)
            | Operation::Min(_, _)
            | Operation::Lt(_, _)
            | Operation::Leq(_, _)
            | Operation::Negate(_)
            | Operation::ScaleAdd(_, _, _)
            | Operation::Exp(_)
            | Operation::Square(_)
            | Operation::Pow(_, _)
            | Operation::Sin(_)
            | Operation::Cos(_)
            | Operation::Tanh(_)
            | Operation::Silu(_)
            | Operation::Softplus(_)
            | Operation::Log(_)
            | Operation::Rsqrt(_)
            | Operation::IsEqual(_, _)
            | Operation::ToConstInt(_)
            | Operation::MultihotToU64(_)
            | Operation::U64ToMultihot(_)
            | Operation::Identity(_)
            | Operation::MaskRow(_)
            | Operation::MaskCol(_)
            | Operation::Modulo(_, _)
            | Operation::RowWiseAppend(_, _)
            | Operation::ColWiseAppend(_, _)
            | Operation::SetOffset(_, _)
            | Operation::CacheWriteAddrGen(_, _)
            | Operation::CacheReadAddrGen(_, _)
            | Operation::FilterLastTile(_)
            | Operation::SignalReqAllRead(_) => {
                for par_idx in 0..ctx.pf {
                    let mut par_node = node.clone();
                    ctx.wire_copy(&mut par_node, par_idx);

                    let (scalar_inputs, tiled_inputs): (Vec<_>, Vec<_>) =
                        par_node.get_inputs().into_iter().partition(|input| {
                            self.get_original_shape_of_input(*input)
                                == Some([SymTileDim::Static(1), SymTileDim::Static(1)])
                        });

                    let first_tiled = tiled_inputs.first().cloned();
                    if let Some(first) = first_tiled {
                        let first_shape = self.get_original_shape_of_input(first);
                        if !(tiled_inputs
                            .iter()
                            .all(|x| self.get_original_shape_of_input(*x) == first_shape))
                        {
                            result.extend(self.handle_implicit_broadcast_map_elementwise(&par_node));
                            continue;
                        }
                    }

                    let mut my_map = par_node.clone();
                    my_map.tile_size = Some(cropped.clone());

                    let mut new_nodes: Vec<Box<dyn Node>> = vec![];
                    for i in 0..par_node.inputs.len() {
                        // GH#3 [T5]: `MaskCol`/`MaskRow` are the only ops here
                        // with NO tiled input -- a scalar COUNT in, a whole
                        // tile out. Downtiling turns their [1, tileN] output
                        // into `fold` physical tiles, but the count stays
                        // one message, so without an adapter the output stream
                        // is short by `fold - 1` per logical tile and the zip
                        // that consumes it mismatches. (At the decode layer
                        // tileN=32 against a 16-wide physical tile, so fold=2
                        // and HALF the mask never arrives.) Replicating the
                        // count gives the stream the right CARDINALITY.
                        //
                        // The per-physical-tile column OFFSET -- physical tile k masks
                        // columns [16k, 16k+16) and so wants `count - 16k` --
                        // is deliberately NOT carried as data. It is derived
                        // from position inside the mask op itself (`st` counts
                        // physical rollovers within a logical tile, which is
                        // exactly the physical tile index). Carrying it as a stream
                        // would cost an extra arithmetic node per mask on a
                        // fabric that is already at capacity. If that decision
                        // is ever reversed, the ramp belongs HERE, beside this
                        // replication -- and the graph's node count changes,
                        // so cycle counts measured before the change do not
                        // carry over.
                        let scalar_only = tiled_inputs.is_empty();
                        if scalar_inputs.contains(&par_node.inputs[i]) && scalar_only {
                            let (repeat_row, repeat_col) = match (
                                &node.get_tile_size().unwrap()[0],
                                &node.get_tile_size().unwrap()[1],
                            ) {
                                (SymTileDim::Static(r), SymTileDim::Static(c)) => (
                                    1.max(*r / self.physical_tile_size),
                                    1.max(*c / self.physical_tile_size),
                                ),
                                _ => panic!(
                                    "Map (fn: {:?}, id: {}) has only scalar inputs and a \
                                     DYNAMIC output tile; the physical tile fan-out factor is not \
                                     statically known, so the count cannot be replicated",
                                    &node.func.operations[0].0, my_map.id
                                ),
                            };
                            if repeat_row * repeat_col > 1 {
                                let internal_a = ChannelID::new();
                                let internal_b = ChannelID::new();
                                new_nodes.push(Box::new(nodes::Flatten::new_with_tile_size(
                                    par_node.inputs[i], internal_a, vec![1],
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                new_nodes.push(Box::new(nodes::Flatten::new_with_tile_size(
                                    internal_a, internal_b, vec![1],
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                let internal_c = ChannelID::new();
                                new_nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                                    internal_b, repeat_row, internal_c,
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                let internal_d = ChannelID::new();
                                new_nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                                    internal_c, repeat_col, internal_d,
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                my_map.inputs[i] = internal_d;
                            }
                        } else if scalar_inputs.contains(&par_node.inputs[i]) && !scalar_only {
                            if new_dim
                                .iter()
                                .any(|dim| matches!(dim, SymTileDim::Dynamic(_)))
                            {
                                let ref_stream = first_tiled.unwrap();
                                let internal_a = ChannelID::new();
                                new_nodes.push(Box::new(nodes::ExpandRef::new_with_tile_size(
                                    par_node.inputs[i],
                                    ref_stream,
                                    2,
                                    internal_a,
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                my_map.inputs[i] = internal_a;
                            } else {
                                let (repeat_row, repeat_col) = match (&node.get_tile_size().unwrap()[0], &node.get_tile_size().unwrap()[1]) {
                                    (SymTileDim::Static(r), SymTileDim::Static(c)) => (*r / self.physical_tile_size, *c / self.physical_tile_size),
                                    _ => panic!(
                                        "Something went wrong while tiling the Map (fn: {:?}) (id: {})",
                                        &node.func.operations[0].0, my_map.id
                                    ),
                                };
                                let repeat_row = 1.max(repeat_row);
                                let repeat_col = 1.max(repeat_col);
                                println!("We have a static tile size for the Map node {:?} with scalar input, so we will insert a Flatten + RepeatStatic to adapt the scalar input to the tiled input. Tile size: {:?}", my_map, &new_dim);
                                println!("Our repeat row is {:?} and repeat col is {:?}", repeat_row, repeat_col);

                                let internal_a = ChannelID::new();
                                let internal_b = ChannelID::new();
                                new_nodes.push(Box::new(nodes::Flatten::new_with_tile_size(
                                    par_node.inputs[i], internal_a, vec![1],
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                new_nodes.push(Box::new(nodes::Flatten::new_with_tile_size(
                                    internal_a, internal_b, vec![1],
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                let internal_c = ChannelID::new();
                                new_nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                                    internal_b, repeat_row, internal_c,
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                let internal_d = ChannelID::new();
                                new_nodes.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                                    internal_c, repeat_col, internal_d,
                                    [SymTileDim::Static(1), SymTileDim::Static(1)],
                                )));
                                my_map.inputs[i] = internal_d;
                            }
                        }
                    }
                    new_nodes.push(Box::new(my_map));
                    result.extend(new_nodes);
                }
                return Box::new(result);
            }
            Operation::Matmul(_base_op, _base_op1) => {
                panic!("Cannot tile a matmul without transposing things")
            }
            Operation::RowWiseSum(_) => {
                for par_idx in 0..ctx.pf {
                    let mut par_node = node.clone();
                    ctx.wire_copy(&mut par_node, par_idx);
                    let par_new_dim = self.scale_shape(&par_node.get_tile_size().unwrap());

                    let reduce_tiles = ChannelID::new();
                    let accum_tiles = nodes::Accum::new_with_tile_size(
                        vec![par_node.inputs[0]],
                        reduce_tiles,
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
                        Downtiler::crop_shape(&par_new_dim),
                    );

                    let row_outer = &par_new_dim[par_new_dim.len() - 3];
                    let row_repeat = match row_outer {
                        SymTileDim::Static(v) => *v,
                        SymTileDim::Dynamic(_) => panic!(
                            "RowWiseSum downtiling requires static row_outer, got {:?}",
                            row_outer
                        ),
                    };
                    let repeat_tiles_out = ChannelID::new();
                    let repeat_1_tiles = nodes::RepeatStatic::new_with_tile_size(
                        reduce_tiles, row_repeat, repeat_tiles_out,
                        Downtiler::crop_shape(&par_new_dim),
                    );

                    let accum_within_tile = nodes::Map::new_with_tile_size(
                        vec![repeat_tiles_out],
                        par_node.output,
                        TypelessFunction {
                            operations: vec![(
                                Operation::RowWiseSum(BaseOp::Variable(0, ValueType::Float)),
                                vec![0],
                            )],
                            n_inputs: 1,
                            n_outputs: 1,
                        },
                        Downtiler::crop_shape(&par_new_dim),
                    );

                    result.push(Box::new(accum_tiles) as Box<dyn Node>);
                    result.push(Box::new(repeat_1_tiles) as Box<dyn Node>);
                    result.push(Box::new(accum_within_tile) as Box<dyn Node>);
                }
                return Box::new(result);
            }
            // Mirrors `Operation::RowWiseSum` exactly (same multi-physical-tile
            // splitting: reduce across row-tiles via `Accum`, then reduce within
            // the last tile via a `Map`) with `Add` replaced by `Max` -- this is
            // the rowwise-max online-softmax needs (`m_ij = rowmax(S_ij)`).
            Operation::RowWiseMax(_) => {
                for par_idx in 0..ctx.pf {
                    let mut par_node = node.clone();
                    ctx.wire_copy(&mut par_node, par_idx);
                    let par_new_dim = self.scale_shape(&par_node.get_tile_size().unwrap());

                    let reduce_tiles = ChannelID::new();
                    let accum_tiles = nodes::Accum::new_with_tile_size(
                        vec![par_node.inputs[0]],
                        reduce_tiles,
                        TypelessFunction {
                            operations: vec![(
                                Operation::Max(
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
                        Downtiler::crop_shape(&par_new_dim),
                    );

                    let row_outer = &par_new_dim[par_new_dim.len() - 3];
                    let row_repeat = match row_outer {
                        SymTileDim::Static(v) => *v,
                        SymTileDim::Dynamic(_) => panic!(
                            "RowWiseMax downtiling requires static row_outer, got {:?}",
                            row_outer
                        ),
                    };
                    let repeat_tiles_out = ChannelID::new();
                    let repeat_1_tiles = nodes::RepeatStatic::new_with_tile_size(
                        reduce_tiles, row_repeat, repeat_tiles_out,
                        Downtiler::crop_shape(&par_new_dim),
                    );

                    let accum_within_tile = nodes::Map::new_with_tile_size(
                        vec![repeat_tiles_out],
                        par_node.output,
                        TypelessFunction {
                            operations: vec![(
                                Operation::RowWiseMax(BaseOp::Variable(0, ValueType::Float)),
                                vec![0],
                            )],
                            n_inputs: 1,
                            n_outputs: 1,
                        },
                        Downtiler::crop_shape(&par_new_dim),
                    );

                    result.push(Box::new(accum_tiles) as Box<dyn Node>);
                    result.push(Box::new(repeat_1_tiles) as Box<dyn Node>);
                    result.push(Box::new(accum_within_tile) as Box<dyn Node>);
                }
                return Box::new(result);
            }
            Operation::MatmulT(_base_op, _base_op1) => {
                /*
                Tiling logic for matmul operations:
                - Input stream tile size (L means logical and I use M,K,N to identify the dimensions):
                    - Input: [LM, LK]
                    - Weight: [LN, LK]

                - Stream shape and tile size after tiling (P means physical)
                  (Note that this is a shape of the substream that corresponds to one tile not the entire stream)
                    - Input:  [LM // PM, LK // PK] (tile size: [PM, PK])
                    - Weight: [LN // PN, LK // PK] (tile size: [PN, PK])

                - Final stream shape and tile size we need:
                    - Input:  [LM // PM, LN // PN, LK // PK] (tile size: [PM, PK])
                    - Weight: [LM // PM, LN // PN, LK // PK] (tile size: [PN, PK])

                - To match the input stream shape:
                    - Input:          [LM // PM, LK // PK] (tile size: [PM, PK])
                    - Bufferize (1D): [LM // PM]           (buffer shape: [LK // PK], tile size: [PM, PK])
                    - Bufferize self-loop repeat or (Reshape + ExpandRef):
                                      [LM // PM, LN // PN] (buffer shape: [LK // PK], tile size: [PM, PK])
                    - Streamify:      [LM // PM, LN // PN, LK // PK] (tile size: [PM, PK])

                - To match the weight stream shape:
                    - Weight:         [LN // PN, LK // PK] (tile size: [PN, PK])
                    - Bufferize (2D): []                   (buffer shape: [LM // PM, LN // PN], tile size: [PN, PK])
                    - Bufferize self-loop repeat or (Reshape + ExpandRef):
                                      [1] (if we do reshape)
                                      [LM // PM]           (buffer shape: [LM // PM, LN // PN], tile size: [PN, PK])
                                                           (for the Ref stream for ExpandRef, we will use the output of Bufferize for the input (a))
                    - Streamify:      [LM // PM, LN // PN, LK // PK] (tile size: [PN, PK])
                 */

                // par == 1: single-copy MatmulT (run per par_idx, which is just 0)
                for par_idx in 0..ctx.pf {
                    let mut par_node = node.clone();
                    ctx.wire_copy(&mut par_node, par_idx);

                    let a_shape = self.get_scaled_shape_of_input(node.inputs[0]).unwrap();
                    let b_shape = self.get_scaled_shape_of_input(node.inputs[1]).unwrap();
                    let a_tile = self.get_original_shape_of_input(node.inputs[0]).unwrap();
                    let b_tile = self.get_original_shape_of_input(node.inputs[1]).unwrap();
                    let b_transposed = b_tile[1] != a_tile[1];

                    let mut a_formatting_nodes: Vec<Box<dyn Node>> = vec![];

                    let a_in = par_node.inputs[0];
                    let a_buf_tok_out = ChannelID::new();
                    let a_buf_tok_rcv = ChannelID::new();
                    let a_rpt_out = ChannelID::new();
                    let mut a_buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                        vec![a_in], vec![a_buf_tok_out], vec![a_buf_tok_rcv], vec![a_rpt_out],
                        1, vec![], false, None, next_id(), Downtiler::crop_shape(&a_shape),
                    );
                    a_buf.size_hint = self.bufferize_size_hint(a_buf.rank, &a_tile);
                    a_buf.evict_priority = Some(a_buf.rank as u8 + 2);


                    let repeat_n = if b_transposed {
                        &b_shape[b_shape.len() - 3]
                    } else {
                        &b_shape[b_shape.len() - 4]
                    };
                    let repeat_m = &a_shape[a_shape.len() - 4];
                    // A static token loop is PMU controller state, not a
                    // pipeline operator. Keep dynamic/oversized loops explicit.
                    let static_replays = match (repeat_n, repeat_m) {
                        (SymTileDim::Static(n), SymTileDim::Static(m))
                            if (1..=255).contains(n) && (1..=255).contains(m) =>
                                Some((*n as u8, *m as u8)),
                        _ => None,
                    };
                    if let Some((n, _)) = static_replays {
                        a_buf.token_requests = vec![a_buf_tok_out];
                        a_buf.self_loop_repeat = u16::from(n);
                    }
                    a_formatting_nodes.push(Box::new(a_buf) as Box<dyn Node>);


                    let (a_buf_tok_out1, a_buf_tok_out2) = match repeat_m {
                        SymTileDim::Static(_m) => (a_buf_tok_out, None),
                        SymTileDim::Dynamic(_) => {
                            let bc1 = ChannelID::new();
                            let bc2 = ChannelID::new();
                            let a_bc = nodes::Broadcast::new_with_tile_size(
                                a_buf_tok_out, vec![bc1, bc2], Downtiler::crop_shape(&a_shape),
                            );
                            a_formatting_nodes.push(Box::new(a_bc) as Box<dyn Node>);
                            (bc1, Some(bc2))
                        }
                    };

                    let b_in = par_node.inputs[1];
                    let b_tkn_out = ChannelID::new();
                    let b_tkn_in = ChannelID::new();
                    let b_rpt: ChannelID = ChannelID::new();

                    let b_tkn_for_repeat = match repeat_n {
                        SymTileDim::Static(n) => {
                            let a_rpt = nodes::RepeatStatic::new_with_tile_size(
                                a_buf_tok_out1, *n, a_buf_tok_rcv, Downtiler::crop_shape(&a_shape),
                            );
                            if static_replays.is_none() {
                                a_formatting_nodes.push(Box::new(a_rpt) as Box<dyn Node>);
                            }
                            b_tkn_out
                        }
                        SymTileDim::Dynamic(_) => {
                            let b_bc_for_rpt = ChannelID::new();
                            let b_bc_for_a_ref = ChannelID::new();
                            let b_bc = nodes::Broadcast::new_with_tile_size(
                                b_tkn_out, vec![b_bc_for_rpt, b_bc_for_a_ref],
                                Downtiler::crop_shape(&b_shape),
                            );
                            a_formatting_nodes.push(Box::new(b_bc) as Box<dyn Node>);
                            let a_rr = nodes::RepeatRef::new_with_tile_size(
                                a_buf_tok_out1, b_bc_for_a_ref, a_buf_tok_rcv, 0,
                                Downtiler::crop_shape(&a_shape),
                            );
                            a_formatting_nodes.push(Box::new(a_rr) as Box<dyn Node>);
                            b_bc_for_rpt
                        }
                    };

                    let mut b_formatting_nodes: Vec<Box<dyn Node>> = vec![];
                    let mut b_buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                        vec![b_in], vec![b_tkn_out], vec![b_tkn_in], vec![b_rpt],
                        2, vec![], false, None, next_id(), Downtiler::crop_shape(&b_shape),
                    );
                    b_buf.size_hint = self.bufferize_size_hint(b_buf.rank, &b_tile);
                    b_buf.evict_priority = Some(b_buf.rank as u8 + 2);
                    if let Some((_, m)) = static_replays {
                        b_buf.token_requests = vec![b_tkn_out];
                        b_buf.self_loop_repeat = u16::from(m);
                    }
                    b_formatting_nodes.push(Box::new(b_buf) as Box<dyn Node>);

                    match repeat_m {
                        SymTileDim::Static(m) => {
                            let b_buf_rpt = nodes::RepeatStatic::new_with_tile_size(
                                b_tkn_for_repeat, *m, b_tkn_in, Downtiler::crop_shape(&b_shape),
                            );
                            if static_replays.is_none() {
                                b_formatting_nodes.push(Box::new(b_buf_rpt) as Box<dyn Node>);
                            }
                        }
                        SymTileDim::Dynamic(_) => {
                            let b_rr = nodes::RepeatRef::new_with_tile_size(
                                b_tkn_for_repeat, a_buf_tok_out2.unwrap(), b_tkn_in, 1,
                                Downtiler::crop_shape(&b_shape),
                            );
                            b_formatting_nodes.push(Box::new(b_rr) as Box<dyn Node>);
                        }
                    }

                    // A one-pass operand replay preserves tile order and payloads.
                    // Its explicit RepeatStatic(1) only promotes the closing st
                    // at the buffer rank; t_st is unchanged. Keep that metadata
                    // operation without allocating a PMU. Both extents must be
                    // static: a dynamic peer consumes this buffer's reference
                    // stream to drive RepeatRef and cannot lose that stream.
                    if std::env::var_os("HWSIM_MATMUL_KEEP_SINGLETON_BUFFERS").is_none()
                        && matches!((repeat_m, repeat_n),
                        (SymTileDim::Static(_), SymTileDim::Static(_))) {
                        if matches!(repeat_n, SymTileDim::Static(1)) {
                            a_formatting_nodes = vec![Box::new(nodes::Promote::new_with_tile_size(
                                a_in, a_rpt_out, 1, Downtiler::crop_shape(&a_shape),
                            ))];
                        }
                        if matches!(repeat_m, SymTileDim::Static(1)) {
                            b_formatting_nodes = vec![Box::new(nodes::Promote::new_with_tile_size(
                                b_in, b_rpt, 2, Downtiler::crop_shape(&b_shape),
                            ))];
                        }
                    }

                    let matmul_to_acc = ChannelID::new();
                    let mut matmul = par_node.clone();
                    matmul.tile_size = Some(cropped.clone());
                    matmul.inputs = vec![a_rpt_out, b_rpt];
                    let out = matmul.output;
                    matmul.output = matmul_to_acc;

                    let acc = nodes::Accum::new_with_tile_size(
                        vec![matmul_to_acc], out,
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
                        1, Scalar::FP32(0.0), cropped.clone(),
                    );

                    result.extend(a_formatting_nodes);
                    result.extend(b_formatting_nodes);
                    result.push(Box::new(matmul) as Box<dyn Node>);
                    result.push(Box::new(acc) as Box<dyn Node>);
                }
                return Box::new(result);
            }
            Operation::RepeatStatic(..) => todo!(),
            Operation::ExpandStatic(..) => todo!(),
            Operation::Permute { .. } => todo!(),
            Operation::RetileRow(_base_op) => panic!("RetileRow is not supported"),
            Operation::RetileCol(_base_op) => panic!("RetileCol is not supported"),
        }
    }

    fn visit_expand_ref(&mut self, _node: &nodes::ExpandRef) -> Box<dyn std::any::Any> {
        todo!()
    }


    fn visit_accum_retile(&mut self, node: &nodes::AccumRetile) -> Box<dyn std::any::Any> {
        let input_tile_size = self.original_tile_sizes.get(&node.input).cloned();
        println!("AccumRetile: node = {:?}", node);
        println!("AccumRetile: input_tile_size = {:?}", input_tile_size);
        let retile_until = match input_tile_size {
            Some(tile_size) => {
                if node.axis == AccumRetileAxis::Row {
                    println!("AccumRetileAxis::Row: tile_size = {:?}", tile_size);
                    match tile_size[0] {
                        SymTileDim::Static(1) => {
                            node.retile_until
                        }
                        SymTileDim::Static(n) => {
                            if (self.physical_tile_size % n) == 0 {
                                // n divides physical_tile_size but is neither 1 nor a multiple
                                // of it, so AccumRetile can't gather directly from this
                                // granularity. Decompose into RetileStreamify(this axis -> 1) +
                                // AccumRetile(1 -> n), mirroring visit_retile_streamify's own
                                // RetileStreamify(N) -> RetileStreamify(1) + AccumRetile(N)
                                // decomposition (index 0 is the Row-axis dimension, matching
                                // the tile_size[0] match above).
                                let out_tile_size = node.get_tile_size().unwrap();
                                let interm = ChannelID::new();
                                let row_shape = [SymTileDim::Static(1), out_tile_size[1].clone()];
                                let new_retile_streamify = nodes::RetileStreamify::new_with_tile_size(
                                    node.input, interm, true, None, row_shape.clone(),
                                );
                                let new_accum_retile = nodes::AccumRetile::new_with_tile_size(
                                    interm, node.output, node.rank, node.retile_until, node.axis, out_tile_size,
                                );

                                // `interm` is synthetic, not part of the original graph, so it
                                // was never seeded into original_tile_sizes by the pass-wide
                                // upfront seed loop. Seed it now (same convention as that loop)
                                // so the recursive AccumRetile visit below can look it up.
                                self.original_tile_sizes.insert(interm, row_shape);

                                // Recurse through `self` (not a fresh Downtiler::downtile()
                                // call) so channel_map, channel_par and original_tile_sizes
                                // all carry over, and node.output keeps its identity for the
                                // outer graph - see visit_retile_streamify's own decomposition
                                // for why an isolated Downtiler is wrong here.
                                let mut result = Vec::new();
                                result.extend(
                                    *self
                                        .visit_retile_streamify(&new_retile_streamify)
                                        .downcast::<Vec<Box<dyn Node>>>()
                                        .unwrap(),
                                );
                                result.extend(
                                    *self
                                        .visit_accum_retile(&new_accum_retile)
                                        .downcast::<Vec<Box<dyn Node>>>()
                                        .unwrap(),
                                );
                                return Box::new(result);
                            }
                            else if (n % self.physical_tile_size) != 0 {
                                panic!("Accum Retile only works with multiples of the physical tile size, or with vectors.");
                            } else {
                                return self.visit_accum_retile_full_physical_tiles(node);
                            }
                        }
                        _ => {
                            panic!("Accum Retile cannot tile from a set of columns to a single row");
                        }
                    }
                } else {
                    match tile_size[1] {
                        SymTileDim::Static(1) =>  {
                            node.retile_until
                        }
                        SymTileDim::Static(n) => {
                            if (n % self.physical_tile_size) == 0 {
                                return self.visit_accum_retile_full_physical_tiles(node);
                            } else if (self.physical_tile_size % n) == 0 {
                                // Mirror of the Row-axis case above: index 1 is the Col-axis
                                // dimension (matching the tile_size[1] match above), so it's
                                // the one collapsed to 1 for the intermediate RetileStreamify.
                                let out_tile_size = node.get_tile_size().unwrap();
                                let interm = ChannelID::new();
                                let col_shape = [out_tile_size[0].clone(), SymTileDim::Static(1)];
                                let new_retile_streamify = nodes::RetileStreamify::new_with_tile_size(
                                    node.input, interm, false, None, col_shape.clone(),
                                );
                                let to_flatten = ChannelID::new();
                                let new_accum_retile = nodes::AccumRetile::new_with_tile_size(
                                    interm, to_flatten, node.rank, node.retile_until, node.axis, out_tile_size.clone(),
                                );

                                self.original_tile_sizes.insert(interm, col_shape);
                                
                                let flatten = nodes::Flatten::new_with_tile_size(to_flatten, node.output, vec![0], out_tile_size);

                                let mut result = Vec::new();
                                result.extend(
                                    *self
                                        .visit_retile_streamify(&new_retile_streamify)
                                        .downcast::<Vec<Box<dyn Node>>>()
                                        .unwrap(),
                                );
                                result.extend(
                                    *self
                                        .visit_accum_retile(&new_accum_retile)
                                        .downcast::<Vec<Box<dyn Node>>>()
                                        .unwrap(),
                                );
                                result.extend(
                                        *self
                                        .visit_flatten(&flatten)
                                        .downcast::<Vec<Box<dyn Node>>>()
                                        .unwrap(),
                                );
                                return Box::new(result);
                            } else {
                                panic!("Accum Retile only works with multiples of the physical tile size, or with vectors.");
                            }
                        }
                        _ => {
                            panic!("Accum Retile cannot tile from a set of rows to a single column");
                        }
                    }
                }
            }
            _ => panic!("AccumRetile: Tile size for input channel {:?} not found in original_tile_sizes", node.input)
        };
        println!("AccumRetile: retile_until = {}", retile_until);
        return self.visit_accum_retile_vector(node, retile_until);
    }

    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "Accum");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);
        assert_eq!(new_dim.len(), node.get_tile_size().unwrap().len() + 2);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..ctx.pf {
            let mut par_node = node.clone();
            ctx.wire_copy(&mut par_node, par_idx);

            // PMU accumulation is add-only. A scalar/tile-sized maximum must
            // retain its opcode on the CU accumulator instead of becoming a
            // PMU sum (the FlashDecode chunk merge depends on this).
            if matches!(node.fold.operations.first(), Some((Operation::Max(..), _))) {
                assert!(node.tile_size.as_ref().unwrap().iter().all(|dim|
                    matches!(dim, SymTileDim::Static(n) if *n <= self.physical_tile_size)),
                    "Max accumulation spanning multiple physical tiles is not supported");
                let reduced = ChannelID::new();
                let promoted = ChannelID::new();
                let output = par_node.output;
                par_node.output = reduced;
                par_node.rank = node.rank + 2;
                par_node.tile_size = Some(cropped.clone());
                result.push(Box::new(par_node) as Box<dyn Node>);
                // Accum removes the reduced axis and the two physical tile
                // axes. Restore the latter without changing logical t_st.
                result.push(Box::new(nodes::Promote::new_with_tile_size(
                    reduced, promoted, 0, cropped.clone())) as Box<dyn Node>);
                result.push(Box::new(nodes::Promote::new_with_tile_size(
                    promoted, output, 0, cropped.clone())) as Box<dyn Node>);
                continue;
            }

            let bufferize_loop = ChannelID::new();
            // The Bufferize rank is the REDUCTION BOUNDARY: how many innermost
            // stream axes get folded into one buffered value. For an Accum that
            // reduces over a CHUNKED scan's finals axis, the legacy hardcoded 2
            // is WRONG, and wrong in a way that deadlocks the fabric.
            //
            // THE BUG IT CAUSED. Measured on the L4 standalone flash-decode
            // region (`scripts/flash_decode_drivers/l4.sh`, C=2), the merge's
            // reconvergent zip saw:
            //     Sub#80: fast=12  slow=24  MISMATCH  out_End=NO
            // `m_final` carries 12 tiles. `m_glob`'s Accum emitted 12 -- it
            // reduced NOTHING, where C=2 demands 6 -- while the downstream
            // `RepeatStatic(C)` still multiplied by C, giving 24. The 12 surplus
            // tiles stranded on the zip's deep input, its End token sat behind
            // them forever, so the zip forwarded NO End, `Scheduler.bsv
            // put_done()` never fired, `resource_busy` never cleared, and every
            // later slot on that tile starved. On the full C=2 decode layer that
            // is the stall at 20 of 256 invocations.
            //
            // Note the failure signature is C-independent and diagnostic:
            // slow/fast == C means the reduce did not happen at all.
            //
            // WHY 2 IS WRONG. `visit_bufferize` (a few hundred lines up) lowers
            // an ordinary Bufferize with `copy.rank += 2`, because `scale_shape`
            // adds two axes and `crop_shape` pushes them into the stream (this
            // function asserts that: `new_dim.len() == tile_size.len() + 2`).
            // `visit_accum` ignored that convention and its own input's rank
            // entirely -- its old comment admitted as much:
            //     "NOTE the frontend's own `Accum.rank` ... is DISCARDED here"
            // A chunked scan's finals stream carries ONE MORE level than the
            // unchunked case (the per-chunk axis), the same shift that forces
            // `TakeLast`'s hardcoded rank 2 to become 1 under chunking (see
            // `HWSIM_TAKELAST_RANK`). Hence `rank + 2` for the downtile axes,
            // plus 1 for the chunk level.
            //
            // MEASURED at C=2 (L4, `node.rank == 1`):
            //     buf_rank 1 -> zip 12 vs 24  MISMATCH  (no reduction)
            //     buf_rank 2 -> zip 12 vs 24  MISMATCH  (the old default)
            //     buf_rank 3 -> zip 12 vs 16  MISMATCH
            //     buf_rank 4 -> zip 12 vs 12  MATCH, End propagates, and no
            //                                 channel anywhere is left holding
            //                                 tiles without an End
            //
            // INCOMPLETE -- DO NOT TRUST `+ 3` AS THE GENERAL ANSWER. The zip
            // ratio `slow/fast` measures `C / reduce_factor`, and at buf_rank 4
            // the fold extent is exactly 2 no matter what C is:
            //     C=2, 2 tiles/chunk -> ratio 1  PASS
            //     C=2, 4 tiles/chunk -> ratio 1  PASS   (so it is NOT folding
            //                                           the per-chunk steps axis)
            //     C=4, 2 tiles/chunk -> ratio 2  FAIL
            //     C=8, 2 tiles/chunk -> ratio 4  FAIL
            // C=2 passes only because C happens to equal that fixed extent of 2.
            // The expand side is right (`RepeatStatic` knows C); the reduce side
            // has to fold an extent of C, and a constant rank cannot express
            // that. `self.chunked_chunk_factor` is plumbed in for the derivation
            // (see `chunked_finals_chunk_factor`); the remaining question is the
            // rank-to-fold-extent relation, since a rank that grows like log2(C)
            // would only work for power-of-two C.
            //
            // DEFAULT ON anyway, because it is a strict improvement over the old
            // 2 (which reduced NOTHING at every C) and it is safe: 
            // `chunked_finals_accums` is EMPTY unless the graph contains a
            // chunked scan, so every unchunked graph takes the legacy 2 and is
            // bit-identical. C=1 measured clean.
            // `HWSIM_CHUNKED_ACCUM_BUF_RANK` force-overrides it for sweeps;
            // `HWSIM_LEGACY_CHUNKED_ACCUM_BUF_RANK=1` restores the old broken 2.
            const CHUNK_LEVEL_ADJ: usize = 3;
            let _ = self.chunked_chunk_factor; // used once the relation is pinned
            let buf_rank = match std::env::var("HWSIM_CHUNKED_ACCUM_BUF_RANK")
                .ok()
                .and_then(|v| v.parse::<usize>().ok())
            {
                Some(r) if self.chunked_finals_accums.contains(&node.id) => r.max(1),
                // REVERTED TO OPT-IN. This defaulted to `node.rank + 3` on the
                // strength of a C=2 measurement that has since been RETRACTED:
                // the C=2 "pass" it produced violated the finals invariant by
                // 2.5x, and the same setting fails at C=4 and C=8. The measured
                // reduction factor is 2 regardless of this value, so there is no
                // evidence it helps. Opt in with
                // HWSIM_CHUNKED_ACCUM_BUF_RANK=<n> instead of shipping an
                // unjustified default.
                _ if self.chunked_finals_accums.contains(&node.id)
                    && std::env::var("HWSIM_DERIVED_CHUNKED_ACCUM_BUF_RANK").is_ok() =>
                {
                    node.rank + CHUNK_LEVEL_ADJ
                }
                _ => 2,
            };
            let mut partial_sum = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                vec![par_node.inputs[0]],
                vec![bufferize_loop],
                vec![bufferize_loop],
                vec![par_node.output],
                buf_rank,
                vec![],
                false,
                None,
                next_id(),
                [
                    new_dim[new_dim.len() - 2].clone() * new_dim[new_dim.len() - 1].clone(),
                    SymTileDim::Static(self.physical_tile_size),
                ],
            );
            partial_sum.size_hint = self.bufferize_size_hint(partial_sum.rank, &node.get_tile_size().unwrap());
            partial_sum.evict_priority = Some(partial_sum.rank as u8 + 2);
            // `accum_rank` is the t_st level at which the PMU flushes its
            // partial sum. The `rank + 2` constant assumes the UNCHUNKED
            // stream's logical nesting; a chunked (num_contexts > 1) stream
            // puts the per-invocation boundary at a different level, exactly
            // as it does for `TakeLast` (whose hardcoded rank 2 has to become
            // 1 when chunking is on -- see `HWSIM_TAKELAST_RANK`).
            //
            // If this is too DEEP the Accum never reaches a boundary, so it
            // never flushes: the downstream RepeatStatic never fires, the
            // merge zips never fire, and the scan ring wedges once the finals
            // fill the FIFO/credit depth. Measured on the C=2 decode layer:
            // exactly 4 invocations of work (~8 finals) and then a deadlock.
            //
            // The frontend's `Accum.rank` (proto field 7, carried to
            // `nodes::Accum::rank`) IS honoured now for chunked-finals Accums --
            // see the `buf_rank` derivation above. `HWSIM_ACCUM_RANK` still
            // overrides the emitted value.
            //
            // CAUTION for recipes: `accum_rank` is derived as `buf_rank + 2`, so
            // fixing `buf_rank` to 4 makes the correct `accum_rank` 6. Any recipe
            // still pinning `HWSIM_ACCUM_RANK=3` (which was load-bearing while
            // `buf_rank` was the broken 2) now FIGHTS the fix and must drop it.
            let accum_rank_default = partial_sum.rank as u8 + 2;
            if buf_rank != 2 {
                println!(
                    "chunked-finals Accum (node {}): frontend rank {} -> bufferize rank {}, \
                     accum_rank {} (derived, was 4)",
                    node.id, node.rank, buf_rank, accum_rank_default
                );
            }
            partial_sum.accum_rank = Some(
                std::env::var("HWSIM_ACCUM_RANK")
                    .ok()
                    .and_then(|v| v.parse::<u8>().ok())
                    .unwrap_or(accum_rank_default),
            );
            partial_sum.storage_limit = Some(10);
            partial_sum.accum_reduces_t_st_level = true;

            result.push(Box::new(partial_sum) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_promote(&mut self, node: &nodes::Promote) -> Box<dyn std::any::Any> {
        let num_old_dims = node.get_tile_size().unwrap().len();
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);
        let num_added_dims = new_dim.len() - num_old_dims;

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.rank = node.rank + num_added_dims;
            copy.tile_size = Some(cropped.clone());
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_promote_outer(&mut self, node: &nodes::PromoteOuter) -> Box<dyn std::any::Any> {
        assert!(node.inputs.len() == 1, "PromoteOuter should have exactly one input at this point");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());
        for par_idx in 0..ctx.pf {
            let i1 = ChannelID::new();
            let i2 = ChannelID::new();
            let rotate = nodes::Rotate::new_with_tile_size(
                ctx.adapted_inputs[0][par_idx], vec![i1, i2], None, cropped.clone(),
            );
            let promote = nodes::PromoteOuter::new_with_tile_size(
                vec![i1, i2], ctx.output_channels[0][par_idx], cropped.clone(),
            );
            result.push(Box::new(rotate) as Box<dyn Node>);
            result.push(Box::new(promote) as Box<dyn Node>);
        }
        Box::new(result)
    }

    /// Expands one `Scan` node into `Select`/`Map`/`Broadcast`/`Filter`,
    /// producing **two** output ports (`output` = `next`, `output_prior` =
    /// `prior`). Every step produces a tuple — `prior` (`Select`'s own
    /// output, the running value *before* this step's fold) and `next`
    /// (`Map`'s output, *after* folding) — each broadcast to its own
    /// `Filter`. `ctr` (the real loop-index stream) is broadcast to both
    /// `Filter`s too — `Select` still doesn't need it (`ctr_max` is static
    /// config, `node.rank`), but `Filter` does: both `Filter`s share the
    /// exact same `(inclusive, rank)` predicate (`scan_tuple_predicate`),
    /// evaluated against `ctr`'s real per-element value: keep `ctr > 0`
    /// when exclusive, `ctr < rank - 1` when inclusive — so both ports end
    /// up length `rank - 1` regardless of `inclusive`. `inclusive` does
    /// *not* choose which port is "the" output — both are always produced;
    /// the caller decides which port(s) to consume downstream. `Map`'s
    /// inputs are `Select`'s own output plus the streamed operand(s), so
    /// `Map` can never race ahead of `Select` — the only extra/unwanted
    /// value in the whole loop is the final in-flight feedback value, which
    /// `Select` discards internally. Parallelization isn't supported yet —
    /// a real loop doesn't trivially split across lanes the way elementwise
    /// ops do, so this only handles `parallel_factor == 1`.
    /// `Counter` is a pure (typically input-less) source — resolve its
    /// output channel through the normal `channel_map` mechanism, same as
    /// every other visitor, and pass it straight through otherwise.
    fn visit_counter(&mut self, node: &nodes::Counter) -> Box<dyn std::any::Any> {
        assert!(
            self.get_node_par_factor(node) == 1,
            "Counter does not support parallelization yet"
        );
        let tile_size = node.get_tile_size().expect("Counter: tile_size is required");
        let (ctx, mut result) = self.begin_visit(node, tile_size.clone());
        let input = if node.input.is_some() {
            Some(ctx.adapted_inputs[0][0])
        } else {
            None
        };
        let output = ctx.output_channels[0][0];
        result.push(Box::new(nodes::Counter::new_with_tile_size(
            input, output, node.max, tile_size,
        )));
        Box::new(result)
    }

    /// Pass-through/retile, in the shape of `visit_broadcast` rather than
    /// `visit_counter`: the emitted values are logical-tile *indices*, which
    /// are scalars, so there is no tile geometry to recompute and `[1,1]` is
    /// the right default (matching what a mask consumer's index port expects).
    ///
    /// Both ports are rewired by `ctx.wire_copy`, which walks `get_outputs()`
    /// in order -- `[row_output, col_output]` -- and calls `rewrite_target`
    /// once per port. `Counter2D::rewrite_target` checks the two
    /// independently, so a rewrite naming one cannot disturb the other.
    fn visit_counter_2d(&mut self, node: &nodes::Counter2D) -> Box<dyn std::any::Any> {
        assert!(
            self.get_node_par_factor(node) == 1,
            "Counter2D does not support parallelization yet"
        );
        let ts = node
            .get_tile_size()
            .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
        let (ctx, mut result) = self.begin_visit(node, ts);
        let mut copy = node.clone();
        ctx.wire_copy(&mut copy, 0);
        result.push(Box::new(copy) as Box<dyn Node>);
        Box::new(result)
    }

    fn visit_scan(&mut self, node: &nodes::Scan) -> Box<dyn std::any::Any> {
        assert!(
            self.get_node_par_factor(node) == 1,
            "Scan does not support parallelization yet"
        );
        let tile_size = node
            .get_tile_size()
            .expect("Scan: tile_size is required for loop-based lowering");

        assert!(
            node.ctr.is_some(),
            "Scan: ctr edge is required for loop-based lowering"
        );
        // `begin_visit` resolves `node`'s inputs/output through `channel_map`,
        // same as every other visitor — required so this correctly picks up
        // channels that were re-registered (or pre-allocated on a back-edge)
        // by another node's own visit, rather than trusting the pre-downtile
        // `ChannelID`s on `node` directly. `node.get_inputs()` only includes
        // `input2` when it's `Some`, so its position in `adapted_inputs`
        // shifts depending on whether it's present.
        let (ctx, mut result) = self.begin_visit(node, tile_size.clone());
        let adapted_input1 = ctx.adapted_inputs[0][0];
        let adapted_ctr = ctx.adapted_inputs[1][0];
        let adapted_input2 = if node.input2.is_some() {
            Some(ctx.adapted_inputs[2][0])
        } else {
            None
        };
        assert!(
            node.output_prior.is_some(),
            "Scan: output_prior is required for loop-based lowering"
        );
        let final_out_next = ctx.output_channels[0][0];
        let final_out_prior = ctx.output_channels[1][0];

        // `adapted_ctr` is `Select`'s real per-invocation trip count --
        // one real tile per invocation (real metadata, e.g. a request's
        // sequence length), delivered up front alongside the trigger,
        // never a per-step index stream and never derived from
        // `adapted_input1`'s own payload (see
        // `hwsim-df/operators/select.rs`'s module doc for why that
        // doesn't require reading real data twice or holding anything
        // back). It previously also drove a `Filter` step on both
        // `prior`/`next` -- see the long comment below on why that was
        // removed; that's unrelated to `ctr`'s own role here.

        // Select's own step-0 trigger (see Select.bsv / hwsim-df's
        // select.rs module docs for the full design): one tile per loop
        // *invocation*, End on the last one (that's how `Select` learns
        // which invocation is final). A single `Scan` node does NOT imply a
        // single invocation: the loop restarts once per point of every
        // stream axis outside the innermost (scanned) one -- e.g. a decode
        // layer scanning per (batch, query-tile) restarts `B * n/tile_n`
        // times -- so this is an internally-synthesized `Counter` with
        // `max = invocations`, reusing its existing pure-source mode.
        //
        // The count comes from `compute_scan_invocations` (see its doc for
        // both factors that go into it) rather than being recomputed here,
        // because `visit_literal` needs the identical number for the `ctr`
        // `Literal`'s own `count`: `Select` consumes one trigger AND one
        // `ctr_max` per invocation, so if the two cardinalities disagree it
        // blocks forever on whichever side runs short.
        let invocations: usize = node
            .ctr
            .and_then(|ctr| self.scan_invocations.get(&ctr).copied())
            .unwrap_or(1);

        let select_trigger = ChannelID::new();
        result.push(Box::new(nodes::Counter::new_with_tile_size(
            None,
            select_trigger,
            invocations,
            tile_size.clone(),
        )));

        // S independent control contexts, one per physical tile of the
        // carried state (`docs/scan-multi-physical-tile-state-design.md` §6): the
        // fold axes land *inside* the scanned axis, so physical tiles arrive
        // interleaved per step and each is an independent loop carry.
        // Same fold arithmetic as `compute_scan_invocations`' tile-fold
        // factor -- the two must agree, since each context consumes one
        // trigger + one `ctr_max` per outer invocation and the totals are
        // `outer x fold` on both sides.
        let fold = |dim: &SymTileDim| -> usize {
            match dim {
                SymTileDim::Static(v) => (*v + self.physical_tile_size - 1) / self.physical_tile_size,
                SymTileDim::Dynamic(_) => 1,
            }
        };
        // Flash-decoding chunks (`node.chunk_factor`, default 1) multiply
        // the contexts: each of the C chunks is an independent recurrence
        // over stream elements `j ≡ c (mod C)` (strided dealing), and under
        // strided dealing the natural stream order IS the (step, context)
        // round-robin order `Select` expects — so chunks compose with the
        // state's physical tile fold contexts with no stream restructuring. The
        // `ctr` edge carries the PER-CHUNK trip count by contract (see
        // `nodes::Scan::chunk_factor`), so no trip-count math here; the
        // dynamic-ctr replication below and the trigger/literal counts
        // (both from `compute_scan_invocations`, which includes the same
        // factor) hold for the full context product automatically.
        let num_contexts =
            (fold(&tile_size[0]) * fold(&tile_size[1])).max(1) * node.chunk_factor.max(1);
        // Strictly `<`, not `<=`: `codegen_config`'s `MetaCfg::SelectMeta` carries
        // `num_contexts` as a `u8`, so exactly MAX_SCAN_CONTEXTS (256) wraps to 0
        // there and `packed_codegen`'s `.max(1)` then silently emits
        // `num_contexts: 1` -- a numerically wrong config with no error anywhere.
        // 255 contexts is already far past any real state fold, so bounding here
        // is cheaper than widening the field.
        assert!(
            num_contexts < crate::compiler::elasticy::params::MAX_SCAN_CONTEXTS,
            "Scan state tile {:?} folds into {} physical tiles, which does not fit \
             below MAX_SCAN_CONTEXTS = {} (Select's hardware context bound, and the \
             u8 the config field uses); shrink the state tile or raise the fabric parameter",
            tile_size,
            num_contexts,
            crate::compiler::elasticy::params::MAX_SCAN_CONTEXTS,
        );

        // `Select` consumes one `ctr_max` tile per invocation PER CONTEXT
        // (S x outer total, matching the trigger `Counter` above). A
        // Literal-fed ctr already bursts that total (`visit_literal` sizes
        // it from the same `compute_scan_invocations`), but a dynamic ctr
        // stream carries one tile per LOGICAL invocation, so replicate it
        // xS here -- every context of one invocation shares the same real
        // trip count.
        let adapted_ctr = if num_contexts > 1
            && node.ctr.is_some_and(|c| !self.literal_outputs.contains(&c))
        {
            // Size these from the CTR STREAM's own tile rather than
            // `tile_size` (the carried state's). Both happen to agree while the
            // state's logical tile is unit-sized -- a logical [1,1] IS the
            // 16x16 physical tile -- but they diverge as soon as the state
            // folds, and the ctr is a scalar trip count per invocation either
            // way. `adapt_scan_fold_operand` already sizes from `op_shape` for
            // the same reason. NOTE: this is a correctness-of-intent fix, not
            // the cause of the multi-context decode deadlock -- it is a no-op
            // at num_contexts=2, which still wedges.
            let ctr_tile = node
                .ctr
                .and_then(|c| self.get_original_shape_of_input(c))
                .map(|s| Downtiler::crop_shape(&self.scale_shape(&s)))
                .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
            let repeated = ChannelID::new();
            let flattened = ChannelID::new();
            result.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
                adapted_ctr,
                num_contexts,
                repeated,
                ctr_tile.clone(),
            )));
            result.push(Box::new(nodes::Flatten::new_with_tile_size(
                repeated,
                flattened,
                vec![1],
                ctr_tile,
            )));
            flattened
        } else {
            adapted_ctr
        };

        let select_out = ChannelID::new();
        let feedback = ChannelID::new();
        let mut select = nodes::Select::new_with_tile_size(
            node.loop_init.clone(),
            select_trigger,
            feedback,
            select_out,
            adapted_ctr,
            tile_size.clone(),
        );
        select.num_contexts = num_contexts;
        // GH#3: forward the Scan's optional index port. Resolve it through
        // `ctx.output_channels` like every other output -- `begin_visit` maps
        // the node's declared channels to the lowered ones, and using the RAW
        // `node.output_index` here leaves the consumer wired to a channel the
        // Select never produces. That shows up far downstream as
        // `port missing` in codegen, not as a wiring error here.
        select.index_output = node
            .output_index
            .map(|_| ctx.output_channels[2][0]);
        // GH#3: forward the Scan's optional index port straight through. The
        // edge is created by whoever built the Scan, so a graph that wants no
        // mask produces a Select with no index port and pays nothing.
        result.push(Box::new(select));

        // `select_out` ("prior" — the running value *before* this step's
        // fold) feeds both the fold itself and `output_prior` directly.
        // `select_out` is already exactly `rank` real tiles long (`Select`'s
        // own `ctr_max`), correctly terminated by its own trigger-driven
        // end-token design -- no `Filter`-based length adjustment needed
        // (see the long comment below `loop_value`'s own broadcast for why
        // one used to be applied here, and why that was wrong).
        let map_input = ChannelID::new();
        result.push(Box::new(nodes::Broadcast::new_with_tile_size(
            select_out,
            vec![map_input, final_out_prior],
            tile_size.clone(),
        )));

        // fold(state, input1) via func1, then optionally fold(that, input2) via func2.
        // `st_from_input: 1` — the loop-carried state (`map_input`, index 0)
        // doesn't have meaningful stop tokens of its own; only the real
        // streamed operand (`adapted_input1`, index 1) should drive them.
        // Each streamed operand is broadcast-adapted against the state's
        // physical tile fold first (see `adapt_scan_fold_operand`); the state
        // side (`map_input` / `map1_out`) IS the reference multiplicity
        // and never needs adapting.
        let fold_input1 =
            self.adapt_scan_fold_operand(adapted_input1, &tile_size, &mut result);
        let map1_out = ChannelID::new();
        result.push(Box::new(nodes::Map::new_with_st_from_input(
            vec![map_input, fold_input1],
            map1_out,
            node.scan_fn.clone(),
            tile_size.clone(),
            1,
        )));

        // `st_from_input: 1` on the second fold too: `map1_out` (index 0) is
        // still loop-state-derived (its st came from operand 1 of the FIRST
        // fold, which in a cascade can itself be another Scan's loop-derived
        // stream and thus flat), while `fold_input2` is a real streamed
        // operand carrying the scanned stream's own per-invocation closes.
        // Those closes are what the fold output -- the `output`/`next` tap a
        // `TakeLast` reads -- must preserve for multi-invocation Scans:
        // the invocation-final fold tile is exactly the one `TakeLast` keeps.
        let loop_value = if let (Some(input2), Some(scan_fn2)) =
            (adapted_input2, node.scan_fn2.clone())
        {
            let fold_input2 =
                self.adapt_scan_fold_operand(input2, &tile_size, &mut result);
            let map2_out = ChannelID::new();
            result.push(Box::new(nodes::Map::new_with_st_from_input(
                vec![map1_out, fold_input2],
                map2_out,
                scan_fn2,
                tile_size.clone(),
                1,
            )));
            map2_out
        } else {
            map1_out
        };

        // `loop_value` ("next" — the value *after* folding) feeds both the
        // feedback loop and `output_next` directly.
        //
        // A `Filter` used to sit here (and on `output_prior` above),
        // dropping one boundary element (`ctr=0` for exclusive, `ctr=tc-1`
        // for inclusive) based on `node.inclusive`/`node.rank` -- correct
        // for `Scan`'s ORIGINAL single-canonical-output design (consuming
        // only ONE of `prior`/`next`, where either is already a valid
        // `rank`-length prefix-scan result on its own and doesn't actually
        // need trimming either, in hindsight -- the trim was a leftover
        // from the PRE-trigger-driven-redesign version of `Select`, back
        // when a phantom index could appear at the boundary; that's fixed
        // at the source now). It becomes actively WRONG once a consumer
        // reads prior AND next TOGETHER (e.g. a cascade computing
        // `rescale_j = exp(prior_j - next_j)`): `Filter` pairs each tap
        // with `ctr` values by ARRIVAL ORDER, not by shared meaning, so
        // dropping the same boundary position from each independently
        // shifts them out of sync with each other by one step. Confirmed
        // empirically wrong, not just by this reasoning -- see
        // `hwsim-df/flash_attention_numeric_test.rs`'s
        // `flash_attention_line9_cascade_with_scans_own_filter_gives_wrong_answer`,
        // which reproduces exactly this `Filter` step and gets a
        // numerically incorrect result (1.3679 vs the correct 1.5032).
        // `select_out`/`loop_value` are already both exactly `rank` tiles
        // long and correctly position-aligned (`prior[j] = m^(j-1)`,
        // `next[j] = m^(j)`, matching the real input's own `s[j]`) --
        // removing the `Filter` step fixes the misalignment for dual-tap
        // consumers and is a no-op for single-tap consumers (who now just
        // see one more, still-meaningful, boundary element than before).
        // Select emits one round of initial states before it consumes
        // feedback, so the loop must hold a full round; network credits
        // alone deadlock once the round exceeds their finite capacity
        // (Mamba's 96 contexts stalled after 43). The carry PMU costs every
        // iteration a round trip through it, so a frontend that knows its
        // round drains without storage opts out (`feedback_buffer`).
        let carry_buffer = num_contexts > 1 && node.feedback_buffer != Some(false);
        let feedback_write = if carry_buffer { ChannelID::new() } else { feedback };
        result.push(Box::new(nodes::Broadcast::new_with_tile_size(
            loop_value,
            vec![feedback_write, final_out_next],
            tile_size,
        )));
        if carry_buffer {
            // Cut-through storage preserves all tags and never waits for a
            // logical stop token from this cyclic stream.
            let token = ChannelID::new();
            let mut carry = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                vec![feedback_write], vec![token], vec![token], vec![feedback],
                1, vec![], false, None, next_id(),
                [SymTileDim::Static(self.physical_tile_size),
                 SymTileDim::Static(self.physical_tile_size)],
            );
            carry.passthrough = true;
            carry.size_hint = Some(num_contexts.try_into().expect("bounded Scan contexts"));
            result.push(Box::new(carry));
        }

        Box::new(result)
    }

    fn visit_inline_outer_end(&mut self, node: &nodes::InlineOuterEnd) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "InlineOuterEnd");
        assert!(node.inputs.len() == 1, "InlineOuterEnd should have exactly one input at this point");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());
        for par_idx in 0..ctx.pf {
            let i1 = ChannelID::new();
            let i2 = ChannelID::new();
            let rotate = nodes::Rotate::new_with_tile_size(
                ctx.adapted_inputs[0][par_idx], vec![i1, i2], None, cropped.clone(),
            );
            let inline = nodes::InlineOuterEnd::new_with_tile_size(
                vec![i1, i2], ctx.output_channels[0][par_idx], cropped.clone(),
            );
            result.push(Box::new(rotate) as Box<dyn Node>);
            result.push(Box::new(inline) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_address_writer(&mut self, node: &nodes::AddressWriter) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "AddressWriter");
        let pf = self.get_node_par_factor(node);
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..pf {
            let mut my_writer = node.clone();
            my_writer.tile_size = Some(cropped.clone());
            my_writer.tensor_shape_tiled.extend(new_dim[0..new_dim.len() - 2].to_vec());

            if pf > 1 {
                let par_dim = my_writer.tensor_shape_tiled.len() - 1;
                my_writer.tensor_shape_tiled[par_dim] =
                    my_writer.tensor_shape_tiled[par_dim].clone() / pf;
                my_writer.par_offset = par_idx;
            }

            ctx.wire_copy(&mut my_writer, par_idx);
            result.push(Box::new(my_writer) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_random_address_writer(&mut self, node: &nodes::RandomAddressWriter) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "RandomAddressWriter");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        let scale_row = match &new_dim[0] {
            SymTileDim::Static(val) => *val,
            SymTileDim::Dynamic(_) => panic!("Dynamic scaling not supported for RandomAddressWriter"),
        };
        let scale_col = match &new_dim[1] {
            SymTileDim::Static(val) => *val,
            SymTileDim::Dynamic(_) => panic!("Dynamic scaling not supported for RandomAddressWriter"),
        };

        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(cropped.clone());
            copy.tensor_shape_tiled.extend(new_dim[0..new_dim.len() - 2].to_vec());
            copy.scale_col = Some(scale_col);
            copy.scale_row = Some(scale_row);
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    /// [`nodes::IndexedRangeWriter`]: same downtile math as [`Downtiler::visit_address_writer`] (the
    /// "linear" address writer) — crop tile_size, extend `tensor_shape_tiled` by the physical
    /// tiling dims, `begin_visit`/`wire_copy` per parallel lane. `IndexedRangeWriter` carries
    /// `scale_row`/`scale_col` (like [`nodes::RandomAddressWriter`], not a `par_offset` field),
    /// so those are set from the scaled tile dims instead.
    fn visit_indexed_range_writer(&mut self, node: &nodes::IndexedRangeWriter) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "IndexedRangeWriter");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let scale_row = match &new_dim[0] {
            SymTileDim::Static(val) => *val,
            SymTileDim::Dynamic(_) => panic!("Dynamic scaling not supported for IndexedRangeWriter"),
        };
        let scale_col = match &new_dim[1] {
            SymTileDim::Static(val) => *val,
            SymTileDim::Dynamic(_) => panic!("Dynamic scaling not supported for IndexedRangeWriter"),
        };

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..ctx.pf {
            let mut my_writer = node.clone();
            my_writer.tile_size = Some(cropped.clone());
            my_writer.tensor_shape_tiled.extend(new_dim[0..new_dim.len() - 2].to_vec());
            my_writer.scale_row = Some(scale_row);
            my_writer.scale_col = Some(scale_col);

            if ctx.pf > 1 {
                let par_dim = my_writer.tensor_shape_tiled.len() - 1;
                my_writer.tensor_shape_tiled[par_dim] =
                    my_writer.tensor_shape_tiled[par_dim].clone() / ctx.pf;
            }

            ctx.wire_copy(&mut my_writer, par_idx);
            result.push(Box::new(my_writer) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_flatten(&mut self, node: &nodes::Flatten) -> Box<dyn std::any::Any> {
        let tile_size = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&tile_size);
        let cropped = Downtiler::crop_shape(&new_dim);
        let added_dims = new_dim.len() - tile_size.len();
        assert!(added_dims == 2, "Flatten should add exactly 2 dimensions, but got {} for node {:?}", added_dims, node);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            println!("Old flatten: {:?}", copy);
            copy.tile_size = Some(cropped.clone());
            copy.ranks = copy.ranks.iter().map(|d| d + added_dims).collect();
            ctx.wire_copy(&mut copy, par_idx);
            println!("New flatten: {:?}", copy);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_flatmap_counter(&mut self, node: &nodes::FlatmapCounter) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "FlatmapCounter");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(cropped.clone());
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_reshape(&mut self, node: &nodes::Reshape) -> Box<dyn std::any::Any> {

        println!("Downtiler::visit_reshape: node = {:?}", node);
        assert!(node.split_dims.len() == 1);
        assert!(node.chunk_sizes.len() == 1);
        assert!(node.split_dims[0] == 0, "We don't support higher-rank reshapes yet.");

        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        // assert_eq!(self.get_scaled_shape_of_input(node.input).unwrap(), new_dim, "Reshape input shape does not match scaled shape");
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());
        for par_idx in 0..ctx.pf {
            let mut par_node = node.clone();
            ctx.wire_copy(&mut par_node, par_idx);

            let rank_2_elements = new_dim[0].clone();
            let rank_1_elements = new_dim[1].clone();
            let tiled_reshape = nodes::TiledReshape::new_with_tile_size(
                par_node.input, par_node.pad_stream, par_node.output,
                par_node.chunk_sizes[0], par_node.elem,
                rank_1_elements, rank_2_elements, cropped.clone(),
            );
            result.push(Box::new(tiled_reshape) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_shuffle(&mut self, node: &nodes::Shuffle) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "Shuffle");
        let old = node.get_tile_size().unwrap();
        let scalar_data = self.select_channels.contains(&node.input);
        let hw = self.physical_tile_size;
        let hw_elems = hw * hw;
        let has_retile_boundary = self.nodes.iter().any(|n| {
            n.as_any()
                .downcast_ref::<nodes::RetileUnblock>()
                .is_some_and(|u| u.output == node.input)
                || n.as_any()
                    .downcast_ref::<nodes::RetileReblock>()
                    .is_some_and(|r| r.input == node.output)
        });
        let packed_1xn = !scalar_data
            && hw_elems > 1
            && has_retile_boundary
            && matches!(
                old.as_slice(),
                [SymTileDim::Static(1), SymTileDim::Static(cols)]
                    if *cols >= hw_elems && *cols % hw_elems == 0
            );
        let (tile, added) = if scalar_data {
            (old.clone(), 0)
        } else if packed_1xn {
            let cols = match old[1] {
                SymTileDim::Static(c) => c,
                _ => unreachable!(),
            };
            let b_hidden = cols / hw_elems;
            ([SymTileDim::Static(hw), SymTileDim::Static(hw)], if b_hidden > 1 { 1 } else { 0 })
        } else {
            let scaled = self.scale_shape(&old);
            (Downtiler::crop_shape(&scaled), scaled.len() - old.len())
        };
        assert!(node.rank + added < 15, "Shuffle physical rank must leave room for its output bucket dimension");
        let (ctx, mut result) = self.begin_visit(node, tile.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone(); copy.tile_size = Some(tile.clone()); copy.rank += added;
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_retile_reblock(&mut self, node: &nodes::RetileReblock) -> Box<dyn std::any::Any> {
        let hw = self.physical_tile_size;
        let tile = [SymTileDim::Static(hw), SymTileDim::Static(hw)];
        let (ctx, mut result) = self.begin_visit(node, tile.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(tile.clone());
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_retile_unblock(&mut self, node: &nodes::RetileUnblock) -> Box<dyn std::any::Any> {
        let hw = self.physical_tile_size;
        let tile = [SymTileDim::Static(hw), SymTileDim::Static(hw)];
        let (ctx, mut result) = self.begin_visit(node, tile.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(tile.clone());
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_partition(&mut self, node: &nodes::Partition) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "Partition");
        let old_tile_size = node.get_tile_size().unwrap();
        let scaled = self.scale_shape(&old_tile_size);
        let new_tile_size = Downtiler::crop_shape(&scaled);
        let num_added_dims = scaled.len() - old_tile_size.len();

        let (ctx, mut result) = self.begin_visit(node, new_tile_size.clone());

        for par_idx in 0..ctx.pf {
            let mut my_partition = node.clone();
            my_partition.tile_size = Some(new_tile_size.clone());
            my_partition.rank = my_partition.rank + num_added_dims;
            ctx.wire_copy(&mut my_partition, par_idx);
            result.push(Box::new(my_partition) as Box<dyn Node>);
        }
        Box::new(result)
    }

    /// STeP-level `Parallelize`: same downtile skeleton as [`Downtiler::visit_partition`]
    /// (crop tile_size, bump `rank` by the physical dims downtiling adds, `wire_copy` per
    /// parallel lane) but *without* Partition's Rotate/InlineOuterEnd fix-up. The DF
    /// [`nodes::StepParallelize`] operator switches output lanes on `st >= rank`; `num_added_dims`
    /// (physical dims the downtiler adds) is 2 here, giving the `+2` bias other stop-rank
    /// consumers use to distinguish "true final" tiles from ordinary row/column boundaries.
    fn visit_step_parallelize(&mut self, node: &nodes::StepParallelize) -> Box<dyn std::any::Any> {
        let old_tile_size = node.get_tile_size().unwrap();
        let scaled = self.scale_shape(&old_tile_size);
        let new_tile_size = Downtiler::crop_shape(&scaled);
        let num_added_dims = scaled.len() - old_tile_size.len();
        let logical_tile_size =
            Some(Self::adapter_logical_over_physical_tile(&old_tile_size, &new_tile_size));

        let (ctx, mut result) = self.begin_visit(node, new_tile_size.clone());

        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(new_tile_size.clone());
            copy.rank = copy.rank + num_added_dims;
            copy.logical_tile_size = logical_tile_size.clone();
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_step_deparallelize(&mut self,node: &nodes::StepDeparallelize) -> Box<dyn std::any::Any> {
        let old_tile_size = node.get_tile_size().unwrap();
        let scaled = self.scale_shape(&old_tile_size);
        let new_tile_size = Downtiler::crop_shape(&scaled);
        let logical_tile_size =
            Some(Self::adapter_logical_over_physical_tile(&old_tile_size, &new_tile_size));

        let (ctx, mut result) = self.begin_visit(node, new_tile_size.clone());
        for par_idx in 0..ctx.pf {
            let mut deparallelize = node.clone();
            deparallelize.tile_size = Some(new_tile_size.clone());
            deparallelize.logical_tile_size = logical_tile_size.clone();
            deparallelize.rank = deparallelize.rank + 2;

            deparallelize.input.clear();
            for i in 0..node.input.len() {
                let input = ctx.adapted_inputs[i][par_idx];
                deparallelize.input.push(input);
            }
            deparallelize.outputs = ctx.output_channels[0][par_idx];
            
            result.push(Box::new(deparallelize) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_select_gen(&mut self, node: &nodes::SelectGen) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "SelectGen");
        let scalar_tile_size = node
            .get_tile_size()
            .unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);
        let (ctx, mut result) = self.begin_visit(node, scalar_tile_size.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(scalar_tile_size.clone());
            copy.tensor_shape_tiled = node.tensor_shape_tiled.clone();
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_repeat_ref(&mut self, node: &nodes::RepeatRef) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "RepeatRef");
        if self.select_channels.contains(&node.input) {
            let scalar_tile = node.get_tile_size().unwrap();
            let count_is_scalar = self.select_channels.contains(&node.count)
                || self.token_channels.contains(&node.count);
            let (ctx, mut result) = self.begin_visit(node, scalar_tile.clone());
            for par_idx in 0..ctx.pf {
                let mut copy = node.clone();
                if !count_is_scalar { copy.rank += 2; }
                ctx.wire_copy(&mut copy, par_idx);
                result.push(Box::new(copy) as Box<dyn Node>);
            }
            return Box::new(result);
        }
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        let data_is_ref = self.token_channels.contains(&node.input);
        let count_is_ref = self.token_channels.contains(&node.count);

        for par_idx in 0..ctx.pf {
            let mut par_node = node.clone();
            ctx.wire_copy(&mut par_node, par_idx);

            match (count_is_ref, data_is_ref) {
                (false, true) => {
                    let rpt = nodes::RepeatRef::new_with_tile_size(
                        par_node.input, par_node.count, par_node.output,
                        par_node.rank + 2, cropped.clone(),
                    );
                    result.push(Box::new(rpt) as Box<dyn Node>);
                }
                (true, true) => {
                    let rpt = nodes::RepeatRef::new_with_tile_size(
                        par_node.input, par_node.count, par_node.output,
                        par_node.rank, cropped.clone(),
                    );
                    result.push(Box::new(rpt) as Box<dyn Node>);
                }
                (true, false) => {
                    let buf_to_rpt = ChannelID::new();
                    let rpt_to_buf = ChannelID::new();
                    let mut buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                        vec![par_node.input], vec![buf_to_rpt], vec![rpt_to_buf],
                        vec![par_node.output], 2, vec![], false, None,
                        next_id(), cropped.clone(),
                    );
                    buf.size_hint = self.bufferize_size_hint(buf.rank, &node.get_tile_size().unwrap());
                    buf.evict_priority = Some(buf.rank as u8 + 2);
                    // Replaying data adds a logical loop: suppress the stored
                    // tile boundary until the reference deallocates it.
                    buf.token_promotes_t_st_level = true;
                    let rpt = nodes::RepeatRef::new_with_tile_size(
                        buf_to_rpt, par_node.count, rpt_to_buf,
                        par_node.rank, cropped.clone(),
                    );
                    result.push(Box::new(buf) as Box<dyn Node>);
                    result.push(Box::new(rpt) as Box<dyn Node>);
                }
                (false, false) => {
                    let buf_to_rpt = ChannelID::new();
                    let rpt_to_buf = ChannelID::new();
                    let mut buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                        vec![par_node.input], vec![buf_to_rpt], vec![rpt_to_buf],
                        vec![par_node.output], 2, vec![], false, None,
                        next_id(), cropped.clone(),
                    );
                    buf.size_hint = self.bufferize_size_hint(buf.rank, &node.get_tile_size().unwrap());
                    buf.evict_priority = Some(buf.rank as u8 + 2);
                    // Replaying data adds a logical loop: suppress the stored
                    // tile boundary until the reference deallocates it.
                    buf.token_promotes_t_st_level = true;
                    let rpt = nodes::RepeatRef::new_with_tile_size(
                        buf_to_rpt, par_node.count, rpt_to_buf,
                        par_node.rank + 2, cropped.clone(),
                    );
                    result.push(Box::new(buf) as Box<dyn Node>);
                    result.push(Box::new(rpt) as Box<dyn Node>);
                }
            }
        }
        Box::new(result)
    }

    fn visit_repeat_static(&mut self, node: &nodes::RepeatStatic) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "RepeatStatic");
        let new_dim = self.scale_shape(&node.get_tile_size().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..ctx.pf {
            let mut par_node = node.clone();
            ctx.wire_copy(&mut par_node, par_idx);

            
            if self.token_channels.contains(&node.input) {
                let rpt = nodes::RepeatStatic::new_with_tile_size(
                    par_node.input, par_node.count, par_node.output, cropped.clone(),
                );
                result.push(Box::new(rpt) as Box<dyn Node>);
            } else {
                let fb = ChannelID::new();
                // Replay unit. 2 = one logical tile's physical tile fold,
                // the right unit for a folded stream. On a chunked scan's
                // REDUCED finals stream (one tile per invocation) it instead
                // makes the unit the whole stream: O(invocations) storage and
                // the wrong interleave. See [`chunked_finals_repeat_ids`].
                // `HWSIM_CHUNKED_REPEAT_RANK` overrides it for sweeping.
                // MEASURED AND REFUTED: rank 1 here is WRONG. On the chunked
                // cascade fixture (full merge, unbuffered fast path, B=2) rank 2
                // drains at cycle 2,189 while rank 1 DEADLOCKS at 6,170. So 2 is
                // the correct replay unit even on a chunked finals stream, and
                // the O(invocations)-storage story below is not what limits the
                // decode layer. Default stays 2; the knob remains for sweeping.
                let replay_rank: usize = if self.chunked_finals_repeats.contains(&node.id) {
                    std::env::var("HWSIM_CHUNKED_REPEAT_RANK")
                        .ok()
                        .and_then(|v| v.parse().ok())
                        .unwrap_or(2)
                } else {
                    2
                };
                if replay_rank != 2 {
                    println!(
                        "chunked-finals RepeatStatic (node {}): replay unit rank {} \
                         (derived, was 2), count {}",
                        node.id, replay_rank, par_node.count
                    );
                }
                let mut buf = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![par_node.input], vec![fb], vec![fb],
                    vec![par_node.output], replay_rank, vec![], false, None,
                    next_id(), cropped.clone(),
                );
                buf.size_hint = self.bufferize_size_hint(buf.rank, &node.get_tile_size().unwrap());
                buf.evict_priority = Some(buf.rank as u8 + 2);
                buf.token_promotes_t_st_level = true;
                buf.self_loop_repeat = u16::try_from(par_node.count).expect("PMU repeat count exceeds u16");
                result.push(Box::new(buf) as Box<dyn Node>);
            }
        }
        Box::new(result)
    }

    fn visit_address_reader_ref(&mut self, node: &nodes::AddressReaderRef) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "AddressReaderRef");
        let pf = self.get_node_par_factor(node);
        let logical_tile = node.get_tile_size().unwrap();
        let physical_scaled = self.scale_shape(&logical_tile);
        let logical_physical_scale = physical_scaled[0].clone() * physical_scaled[1].clone();
        let cropped = Downtiler::crop_shape(&physical_scaled);

        let orig_outputs = node.get_outputs();
        let output_channels = self.alloc_outputs_for(node, pf);

        // Also adapt the trigger input
        let (adapted_inputs, mut result) = self.adapt_inputs(
            &node.get_inputs(), pf, cropped.clone(),
        );

        for par_idx in 0..pf {
            let mut r = node.clone();
            r.tile_size = Some(cropped.clone());
            (r.out_shape_tiled, r.tensor_shape_tiled) = self.downtile_address_reader_shapes(
                &r.out_shape_tiled,
                &r.tensor_shape_tiled,
                &logical_tile,
            );
            r.stride_tiled = r.stride_tiled.iter()
                .map(|dim| dim.clone() * logical_physical_scale.clone())
                .collect();
            r.stride_tiled.extend(vec![
                // Strides are in physical tiles, not scalar lanes.
                physical_scaled[1].clone(),
                SymTileDim::Static(1),
            ]);

            // Match the ordinary reader: transpose both physical walk axes
            // and their strides, so MatmulT receives K as its inner dimension.
            if r.transposed_read {
                let len = r.stride_tiled.len();
                if len >= 2 { r.stride_tiled.swap(len - 2, len - 1); }
                let len = r.out_shape_tiled.len();
                if len >= 2 { r.out_shape_tiled.swap(len - 2, len - 1); }
                let len = r.tensor_shape_tiled.len();
                if len >= 2 { r.tensor_shape_tiled.swap(len - 2, len - 1); }
            }

            // Scalar addresses retain their logical stop ranks. They do not
            // acquire the two physical axes added to tensor data streams.
            if !self.token_channels.contains(&node.input)
                && !self.select_channels.contains(&node.input) {
                r.trigger_rank += 2;
            }

            if pf > 1 {
                let par_dim = r.out_shape_tiled.len() - 1;
                r.out_shape_tiled[par_dim] = r.out_shape_tiled[par_dim].clone() / pf;
                r.stride_tiled[par_dim] = r.stride_tiled[par_dim].clone() * pf;
                r.par_offset = par_idx;
            }

            // Wire trigger input
            for (j, orig_in) in node.get_inputs().iter().enumerate() {
                r.rewrite_source(*orig_in, vec![adapted_inputs[j][par_idx]]);
            }
            // Wire outputs
            for (k, orig_out) in orig_outputs.iter().enumerate() {
                r.rewrite_target(*orig_out, vec![output_channels[k][par_idx]]);
            }
            result.push(Box::new(r) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_random_address_reader(&mut self, node: &nodes::RandomAddressReader) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "RandomAddressReader");
        let pf = self.get_node_par_factor(node);
        let new_dim = self.scale_shape(&node.tile_size.clone().unwrap());
        let cropped = Downtiler::crop_shape(&new_dim);

        let scale_row = match &new_dim[0] {
            SymTileDim::Static(val) => *val,
            SymTileDim::Dynamic(_) => panic!("Dynamic scaling not supported for RandomAddressReader"),
        };
        let scale_col = match &new_dim[1] {
            SymTileDim::Static(val) => *val,
            SymTileDim::Dynamic(_) => panic!("Dynamic scaling not supported for RandomAddressReader"),
        };

        let orig_outputs = node.get_outputs();
        let output_channels = self.alloc_outputs_for(node, pf);

        let mut result: Vec<Box<dyn Node>> = Vec::new();
        for par_idx in 0..pf {
            let mut r = node.clone();
            r.tile_size = Some(cropped.clone());
            r.tensor_shape_tiled.extend(new_dim[0..new_dim.len() - 2].to_vec());

            if r.transposed_read {
                let len = r.tensor_shape_tiled.len();
                if len >= 2 { r.tensor_shape_tiled.swap(len - 2, len - 1); }
            }

            r.scale_row = Some(scale_row);
            r.scale_col = Some(scale_col);

            if pf > 1 && par_idx > 0 {
                r.input = ChannelID::new();
            }

            for (k, orig_out) in orig_outputs.iter().enumerate() {
                r.rewrite_target(*orig_out, vec![output_channels[k][par_idx]]);
            }
            result.push(Box::new(r) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_retile_streamify(&mut self, node: &nodes::RetileStreamify) -> Box<dyn std::any::Any> {
        println!("RetileStreamify: Visiting node {:?}", node);

        let tile_size = &node.tile_size.clone().unwrap();
        let scaled = self.scale_shape(tile_size);

        let input_tile_size = self.original_tile_sizes.get(&node.input).cloned().unwrap_or_else(|| {
            panic!("RetileStreamify: Tile size for input channel {:?} not found in original_tile_sizes", node.input)
        }).map(|dim| {
            match dim {
                SymTileDim::Static(n) => n,
                SymTileDim::Dynamic(_) => panic!("RetileStreamify: Dynamic tile sizes not supported for input channel {:?}", node.input),
            }
        });

        println!("RetileStreamify: tile_size = {:?}, scaled = {:?}", tile_size, scaled);
        let cropped = Downtiler::crop_shape(&scaled);

        if self.get_original_shape_of_input(node.input) == node.tile_size {
            // The input already arrives in exactly the shape this node would produce,
            // so retiling moves zero data - elide the node entirely and alias its
            // output directly onto its (parallel-adapted) input, the same pattern as
            // the narrower physical_tile_size identity check below.
            println!(
                "RetileStreamify: input shape already matches tile_size {:?}; node is an identity op, eliding",
                node.tile_size
            );
            let pf = self.get_node_par_factor(node);
            assert!(
                !self.channel_map.contains_key(&node.output),
                "RetileStreamify: output channel {:?} already pre-allocated by a back-edge consumer; identity elision does not support this",
                node.output,
            );
            let (mut adapted_inputs, adapter_nodes) =
                self.adapt_inputs(&[node.input], pf, cropped.clone());
            let source_channels = adapted_inputs.remove(0);
            self.channel_map.insert(node.output, source_channels);
            self.channel_par.insert(node.output, pf);
            return Box::new(adapter_nodes);
        }

        let (output_dimension_to_tile, other_output_dimension, input_dimension_to_tile) = {
            let dimension = match node.split_row {
                true => (&tile_size[0], &tile_size[1], &input_tile_size[0]),
                false => (&tile_size[1], &tile_size[0], &input_tile_size[1]),
                _ => panic!("RetileStreamify: invalid dimension"),
            };
            println!("RetileStreamify: split_row={}, dimension={:?}", node.split_row, dimension);
            match (dimension.0, dimension.1) {
                (SymTileDim::Static(n), SymTileDim::Static(m)) => Some((*n, m, dimension.2)),
                _ => None,
            }
        }.unwrap();
        println!("RetileStreamify: output_dimension_to_tile={}, other_output_dimension={}, input_dimension_to_tile={}", output_dimension_to_tile, other_output_dimension, input_dimension_to_tile);
        let input_dimension_to_tile_per_tile = 
            if *input_dimension_to_tile > self.physical_tile_size  && input_dimension_to_tile % self.physical_tile_size == 0 {
            self.physical_tile_size
        } else if *input_dimension_to_tile <= self.physical_tile_size {
            *input_dimension_to_tile
        } else {
            panic!("RetileStreamify: input dimension to tile ({}) is not a multiple or 1/2^nth of physical tile size ({})", input_dimension_to_tile, self.physical_tile_size);
        };

        if node.split_row && output_dimension_to_tile % self.physical_tile_size == 0
            && input_dimension_to_tile % self.physical_tile_size == 0 {
            // Whole-row partitioning never changes row-major payload order.
            // Merge the old matrix boundary into the row axis, then split
            // that axis at the target row count. Preserve all column stops.
            let (ctx, mut result) = self.begin_visit(node, cropped.clone());
            for par_idx in 0..ctx.pf {
                let mut copy = node.clone();
                ctx.wire_copy(&mut copy, par_idx);
                let rows = ChannelID::new();
                result.push(Box::new(nodes::Flatten::new_with_tile_size(
                    copy.input, rows, vec![2], cropped.clone())) as Box<dyn Node>);
                result.push(Box::new(nodes::Reshape::new_with_tile_size(
                    rows, copy.output, None, vec![1],
                    vec![output_dimension_to_tile / self.physical_tile_size], None,
                    cropped.clone())) as Box<dyn Node>);
            }
            return Box::new(result);
        }

        // A column partition of several physical rows must shuffle complete
        // tiles into chunk-major order. The scalar path cannot retain each
        // row boundary. Use the PMU's existing forward block permutation.
        let physical_rows = *other_output_dimension / self.physical_tile_size;
        let physical_cols = *input_dimension_to_tile / self.physical_tile_size;
        let chunk_cols = output_dimension_to_tile / self.physical_tile_size;
        // A whole-tile column partition must preserve each physical row's
        // boundaries. The scalar fallback does not support multi-row shapes
        // outside the PMU permutation limits: fail before emitting that graph.
        if !node.split_row && physical_rows >= 2
            && *other_output_dimension % self.physical_tile_size == 0
            && output_dimension_to_tile % self.physical_tile_size == 0
            && input_dimension_to_tile % self.physical_tile_size == 0 {
            assert!(physical_rows <= 128,
                "column RetileStreamify requires {} PMU row heads, exceeding the supported 128; split the matrix into smaller row groups (node {})",
                physical_rows, node.get_id());
            assert!(physical_cols <= 255,
                "column RetileStreamify requires {} physical columns, exceeding the 8-bit PMU layout limit 255 (node {})",
                physical_cols, node.get_id());
        }
        if !node.split_row && *other_output_dimension % self.physical_tile_size == 0
            && output_dimension_to_tile % self.physical_tile_size == 0
            && input_dimension_to_tile % self.physical_tile_size == 0
            && (2..=128).contains(&physical_rows) && physical_cols <= 255
            && chunk_cols > 0 && physical_cols % chunk_cols == 0 {
            let (ctx, mut result) = self.begin_visit(node, cropped.clone());
            for par_idx in 0..ctx.pf {
                let mut copy = node.clone();
                ctx.wire_copy(&mut copy, par_idx);
                let reordered = ChannelID::new();
                let grouped = ChannelID::new();
                let token = ChannelID::new();
                let mut buffer = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                    vec![copy.input], vec![token], vec![token], vec![reordered],
                    1, vec![], false, None, next_id(), cropped.clone());
                buffer.retile = Some(RetileConfig {
                    n_heads: physical_rows as u16, burst: chunk_cols as u16,
                    source_tile: 1, target_tile: physical_rows as u16,
                    inverse: false, rank: 1,
                });
                buffer.parallel_reorder = Some(nodes::ParallelReorder {
                    rows_per_mgroup: physical_rows as u16,
                    cols_per_chunk: chunk_cols as u16, linear_to_blocked: true,
                });
                buffer.retile_tile_dims = Some([physical_rows as u16, physical_cols as u16]);
                buffer.size_hint = Some(physical_cols as u16);
                // All row heads are needed before the first column chunk.
                buffer.storage_limit = Some(physical_rows as u32);
                buffer.evict_priority = Some(3);
                result.push(Box::new(buffer) as Box<dyn Node>);
                // Remove the singleton row-group axis and merge the old
                // innermost stream axis with the new column-chunk axis.
                result.push(Box::new(nodes::Flatten::new_with_tile_size(
                    reordered, grouped, vec![4], cropped.clone())) as Box<dyn Node>);
                result.push(Box::new(nodes::Flatten::new_with_tile_size(
                    grouped, copy.output, vec![3], cropped.clone())) as Box<dyn Node>);
            }
            return Box::new(result);
        }

        let direct_split_subtile = output_dimension_to_tile < self.physical_tile_size
            && *input_dimension_to_tile <= self.physical_tile_size
            && *other_output_dimension <= self.physical_tile_size
            && (*input_dimension_to_tile % output_dimension_to_tile) == 0
            && node.filter_mask.is_none();

        if output_dimension_to_tile == 1 || direct_split_subtile {
            let (ctx, mut result) = self.begin_visit(node, cropped.clone());

            for par_idx in 0..ctx.pf {
                let mut par_node = node.clone();
                ctx.wire_copy(&mut par_node, par_idx);

                if par_node.filter_mask.is_none() {
                    let in_gran = if direct_split_subtile {
                        *input_dimension_to_tile
                    } else {
                        input_dimension_to_tile_per_tile
                    };
                    let num_entries = in_gran / output_dimension_to_tile;
                    let mut tiled_retile_streamify = nodes::TiledRetileStreamify::new_with_tile_size(
                        par_node.input,
                        par_node.output,
                        par_node.split_row,
                        num_entries,
                        par_node.filter_mask,
                        cropped.clone(),
                    );
                    tiled_retile_streamify.in_granularity = in_gran;
                    tiled_retile_streamify.out_granularity = output_dimension_to_tile;
                    result.push(Box::new(tiled_retile_streamify) as Box<dyn Node>);
                } else {
                    let buf_to_flatten = ChannelID::new();
                    let flatten_to_retile = ChannelID::new();
                    let self_loop = ChannelID::new();

                    let mut bufferize = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                        vec![par_node.input], vec![self_loop], vec![self_loop],
                        vec![buf_to_flatten], {if node.split_row { 3 } else { 2 }}, vec![], false, None, next_id(), cropped.clone(),
                    );
                    bufferize.size_hint = self.bufferize_size_hint(bufferize.rank, &input_tile_size.map(Static));
                    bufferize.self_loop_repeat = u16::try_from(input_dimension_to_tile_per_tile).expect("PMU repeat count exceeds u16");

                    let flatten = nodes::Flatten::new(buf_to_flatten, flatten_to_retile, vec![2]);
                    let tiled_retile_streamify = nodes::TiledRetileStreamify::new_with_tile_size(
                        flatten_to_retile, par_node.output, par_node.split_row,
                        input_dimension_to_tile_per_tile,
                        par_node.filter_mask,
                        cropped.clone(),
                    );

                    result.push(Box::new(tiled_retile_streamify) as Box<dyn Node>);
                    result.push(Box::new(flatten) as Box<dyn Node>);
                    result.push(Box::new(bufferize) as Box<dyn Node>);
                }
            }
            Box::new(result)
        } else if output_dimension_to_tile == self.physical_tile_size && *input_dimension_to_tile == self.physical_tile_size {
            // The retile target already matches the physical tile size, so after
            // downtiling this node moves zero data: the incoming stream already arrives
            // chunked exactly the way this node would produce it. It's an identity op -
            // elide it entirely and alias its output directly onto its (parallel-adapted)
            // input instead of emitting a RetileStreamify(1) + AccumRetile chain (the
            // AccumRetile would be a no-op accumulation of exactly one physical tile).
            println!(
                "RetileStreamify: tile_dim=({}) matches physical_tile_size; node is an identity op, eliding",
                output_dimension_to_tile
            );
            let pf = self.get_node_par_factor(node);
            assert!(
                !self.channel_map.contains_key(&node.output),
                "RetileStreamify: output channel {:?} already pre-allocated by a back-edge consumer; identity elision does not support this",
                node.output,
            );
            let (mut adapted_inputs, adapter_nodes) =
                self.adapt_inputs(&[node.input], pf, cropped.clone());
            let source_channels = adapted_inputs.remove(0);
            self.channel_map.insert(node.output, source_channels);
            self.channel_par.insert(node.output, pf);
            return Box::new(adapter_nodes);
        } else if *other_output_dimension <= self.physical_tile_size && output_dimension_to_tile % self.physical_tile_size == 0 && *input_dimension_to_tile % self.physical_tile_size == 0 {
                // In this case we just have to reshape a vector which we can do using promote and flatten operations
                let (ctx, mut result) = self.begin_visit(node, cropped.clone());

                for par_idx in 0..ctx.pf {
                    let mut par_node = node.clone();
                    ctx.wire_copy(&mut par_node, par_idx);

                    let interm_1 = ChannelID::new();
                    let interm_2 = ChannelID::new();
                    let interm_3 = ChannelID::new();

                    let flatten_1 = nodes::Flatten::new(par_node.input, interm_1, vec![1]);
                    let flatten_2 = nodes::Flatten::new(interm_1, interm_2, vec![1]);
                    println!("Output dimension to tile: {}, input dimension to tile: {}", output_dimension_to_tile, input_dimension_to_tile);
                    let retile = nodes::Reshape::new(interm_2, interm_3, None, vec![0], vec![output_dimension_to_tile / self.physical_tile_size], None);
                    // Restore the singleton physical axis removed above. Row
                    // partitioning leaves a column vector (one column), so
                    // every tile closes that innermost axis. Column partitioning
                    // leaves a row vector (one row), closed only after its cols.
                    let singleton_rank = if node.split_row { 0 } else { 1 };
                    let promote_2 = nodes::Promote::new(interm_3, par_node.output, singleton_rank);

                    result.push(Box::new(flatten_1) as Box<dyn Node>);
                    result.push(Box::new(flatten_2) as Box<dyn Node>);
                    result.push(Box::new(retile) as Box<dyn Node>);
                    result.push(Box::new(promote_2) as Box<dyn Node>);
                }
                Box::new(result)
        } else {
            println!("RetileStreamify: Decomposing RetileStreamify with split_row=({}), tile_dim=({}) into RetileStreamify(1) + AccumRetile({})", node.split_row, output_dimension_to_tile, output_dimension_to_tile);
            // Decompose by creating RetileStreamify(1) + AccumRetile chain.
            // If dimension_to_tile > physical_tile_size, we'll recursively decompose through AccumRetile.
            // split_row selects which index holds the dimension being tiled (index 0 for
            // rows, index 1 for cols - matching the output_dimension_to_tile selection
            // above and AccumRetile's own axis check in visit_accum_retile). The recursive
            // RetileStreamify(1) must collapse THAT dimension to 1, keeping the other
            // dimension's original size, or the recursive visit re-derives the same
            // output_dimension_to_tile forever and never reaches the base case.
            let new_shape = if node.split_row {
                [SymTileDim::Static(1), tile_size[1].clone()]
            } else {
                [tile_size[0].clone(), SymTileDim::Static(1)]
            };
            let new_intermediary = ChannelID::new();
            // Separate into RetileStreamify(1) and a AccumRetile(n) for now
            let new_retile_streamify = nodes::RetileStreamify::new_with_tile_size(
                node.input, new_intermediary, node.split_row, node.filter_mask, new_shape.clone()
            );

            println!("Output dimension to tile: {}, input dimension to tile: {}", output_dimension_to_tile, input_dimension_to_tile);
            let new_accum_retile = nodes::AccumRetile::new_with_tile_size(
                new_intermediary, node.output, 1, output_dimension_to_tile,
                if node.split_row { AccumRetileAxis::Row } else { AccumRetileAxis::Col }, node.tile_size.clone().unwrap()
            );

            // `new_intermediary` is a synthetic channel invented by this decomposition, not
            // part of the original graph, so it was never seeded into original_tile_sizes by
            // the pass-wide upfront seed loop. Seed it now (original channel -> its own
            // declared tile size, same convention as that seed loop) so the recursive
            // AccumRetile visit below can look it up.
            self.original_tile_sizes.insert(new_intermediary, new_shape);

            // Recurse through `self` rather than spinning up an isolated `Downtiler` via the
            // static `downtile()` entry point: that would start with empty channel_map /
            // channel_par / original_tile_sizes and a `nodes` slice containing only these two
            // synthetic nodes, so it can neither see node.input's pre-existing shape nor find
            // its real producer (for parallel-factor adaptation), and it would mint a fresh
            // channel id for AccumRetile's output instead of preserving node.output's identity
            // for the outer graph.
            let mut result = Vec::new();
            result.extend(
                *self
                    .visit_retile_streamify(&new_retile_streamify)
                    .downcast::<Vec<Box<dyn Node>>>()
                    .unwrap(),
            );
            result.extend(
                *self
                    .visit_accum_retile(&new_accum_retile)
                    .downcast::<Vec<Box<dyn Node>>>()
                    .unwrap(),
            );
            Box::new(result)
        }
    }

    fn visit_reassemble(&mut self, node: &nodes::Reassemble) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "Reassemble");
        let old_tile_size = node.get_tile_size().unwrap();
        let scaled = self.scale_shape(&old_tile_size);
        let new_tile_size = Downtiler::crop_shape(&scaled);
        let num_added_dims = scaled.len() - old_tile_size.len();

        let (ctx, mut result) = self.begin_visit(node, new_tile_size.clone());

        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(new_tile_size.clone());
            copy.in_stream_rank = copy.in_stream_rank + num_added_dims;
            ctx.wire_copy(&mut copy, par_idx);
            // let interm = ChannelID::new();
            // let interm_2 = ChannelID::new();
            // let interm_3 = ChannelID::new();
            //let rotate = nodes::Rotate::new_with_tile_size(
            //    interm, vec![interm_2, interm_3], None, new_tile_size.clone(),
            //);
            //let prom_outer = nodes::PromoteOuter::new_with_tile_size(
            //    vec![interm_2, interm_3], copy.output, new_tile_size.clone(),
            //);
            // copy.output = interm;
            // result.push(Box::new(rotate) as Box<dyn Node>);
            // result.push(Box::new(prom_outer) as Box<dyn Node>);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_eager_merge(&mut self, node: &EagerMerge) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "EagerMerge");
        let old_tile_size = node.get_tile_size().unwrap();
        let scaled = self.scale_shape(&old_tile_size);
        let new_tile_size = Downtiler::crop_shape(&scaled);

        let (ctx, mut result) = self.begin_visit(node, new_tile_size.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            copy.tile_size = Some(new_tile_size.clone());
            copy.index_tile_size = Some(new_tile_size.clone());
            copy.input_rank += 2;
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_row_wise_append(&mut self, node: &nodes::RowWiseAppend) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "RowWiseAppend");
        let old_dim = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&old_dim);
        let cropped = Downtiler::crop_shape(&new_dim);
        let num_added_dims = new_dim.len() - old_dim.len();
        let pf = self.get_node_par_factor(node);

        // Downtiling appends `num_added_dims` physical tile-grid axes
        // (`[grid_rows, grid_cols]`, see `scale_shape`) as the innermost loops of the
        // tensor stream, so one *row* of that grid completes whenever its innermost axis
        // (`grid_cols`) closes -- stop-token rank `num_added_dims - 1` (1 for the usual
        // 2-axis fold). Same "re-base the rank on the axes downtiling inserts" move as
        // `visit_partition` / `visit_promote` / `visit_step_parallelize`, except a row
        // ends one level *below* the whole logical tile, not at it.
        //
        // Emitting `tile_size[0]` here instead (the physical tile width, always 16) would
        // overflow `RowWiseAppendConfig.row_rank`'s `StopToken` (`UInt#(4)`) type.
        let row_rank = num_added_dims.saturating_sub(1);

        let output_channels = self.alloc_outputs_for(node, pf);
        let (adapted, mut result) = self.adapt_inputs(&[node.tensor, node.vector], pf, cropped.clone());
        let index_channels = self.adapt_index_input_by_repeat(node.index, pf, &mut result);

        for par_idx in 0..pf {
            let mut new_node = nodes::RowWiseAppend::new_with_tile_size(
                adapted[0][par_idx],
                adapted[1][par_idx],
                index_channels[par_idx],
                output_channels[0][par_idx],
                cropped.clone(),
            );
            new_node.row_rank = row_rank;
            result.push(Box::new(new_node) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_col_wise_append(&mut self, node: &nodes::ColWiseAppend) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "ColWiseAppend");
        let old_dim = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&old_dim);
        let cropped = Downtiler::crop_shape(&new_dim);
        let pf = self.get_node_par_factor(node);

        // `[grid_rows, grid_cols]` of the physical tile grid downtiling inserts as the
        // innermost (row-major) axes of the tensor stream. `grid_cols` is the period the
        // hardware needs for `ColWiseAppendConfig.num_cols` ("a column recurs every
        // num_cols elements of the row-major tensor stream") -- NOT the physical tile
        // width `cropped[1]`, which is always the physical tile size.
        let logical_tile_size =
            Some(Self::adapter_logical_over_physical_tile(&old_dim, &cropped));

        let output_channels = self.alloc_outputs_for(node, pf);
        let (adapted, mut result) = self.adapt_inputs(&[node.tensor, node.vector], pf, cropped.clone());
        let index_channels = self.adapt_index_input_by_repeat(node.index, pf, &mut result);

        for par_idx in 0..pf {
            let mut new_node = nodes::ColWiseAppend::new_with_tile_size(
                adapted[0][par_idx],
                adapted[1][par_idx],
                index_channels[par_idx],
                output_channels[0][par_idx],
                cropped.clone(),
            );
            new_node.logical_tile_size = logical_tile_size.clone();
            result.push(Box::new(new_node) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_printer(&mut self, node: &nodes::Printer) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "Printer");
        let ts = node.tile_size.as_ref().map(|old| {
            let scaled = self.scale_shape(old);
            Downtiler::crop_shape(&scaled)
        }).unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);

        let (ctx, mut result) = self.begin_visit(node, ts.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            if node.tile_size.is_some() {
                copy.tile_size = Some(ts.clone());
            }
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_parallelism_rescale(&mut self, node: &nodes::ParallelismRescale) -> Box<dyn std::any::Any> {
        self.validate_node_tile_sizes(node, "ParallelismRescale");
        let ts = node.physical_tile_size.as_ref().map(|old| {
            let scaled = self.scale_shape(old);
            Downtiler::crop_shape(&scaled)
        }).unwrap_or([SymTileDim::Static(1), SymTileDim::Static(1)]);

        let (ctx, mut result) = self.begin_visit(node, ts.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            if let Some(old) = &node.physical_tile_size {
                let scaled = self.scale_shape(old);
                copy.physical_tile_size = Some(Downtiler::crop_shape(&scaled));
            }
            if let Some(old) = &node.logical_tile_size {
                let scaled = self.scale_shape(old);
                copy.logical_tile_size = Some(Downtiler::crop_shape(&scaled));
            }
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn visit_filter_last_tile(&mut self, node: &nodes::FilterLastTile) -> Box<dyn std::any::Any> {
        println!("FilterLastTile: Visiting node {:?}", node);
        let ts = node.get_tile_size().unwrap();
        let (ctx, mut result) = self.begin_visit(node, ts.clone());
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            ctx.wire_copy(&mut copy, par_idx);
            let scalar_input = copy.input;
            let promoted_once = ChannelID::new();
            let promoted_twice = ChannelID::new();
            result.push(Box::new(nodes::Promote::new_with_tile_size(
                scalar_input,
                promoted_once,
                0,
                ts.clone(),
            )) as Box<dyn Node>);
            result.push(Box::new(nodes::Promote::new_with_tile_size(
                promoted_once,
                promoted_twice,
                0,
                ts.clone(),
            )) as Box<dyn Node>);
            copy.input = promoted_twice;
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    // GH#3 [T5]: pass through unchanged, same as FilterLastTile. Emits [1,1]
    // index scalars, so there is nothing to retile; it only reaches the
    // downtiler at all when the pre-scan ragged mask consumes the step index
    // inside the downtiled attention context (the K/V address generators sit
    // in the cache contexts and never get here).
    fn visit_cache_read_addr_gen(&mut self, node: &nodes::CacheReadAddrGen) -> Box<dyn std::any::Any> {
        let ts = node.get_tile_size().unwrap();
        let (ctx, mut result) = self.begin_visit(node, ts);
        for par_idx in 0..ctx.pf {
            let mut copy = node.clone();
            ctx.wire_copy(&mut copy, par_idx);
            result.push(Box::new(copy) as Box<dyn Node>);
        }
        Box::new(result)
    }

    fn default(&mut self, _node: &dyn Node) -> Box<dyn std::any::Any> {
        panic!("Downtiler does not support node: {:?}", _node);
    }
}

/*
#[cfg(test)]
mod tests {
    use dam::{channel::ChannelID, simulation::ProgramBuilder};
    use ndarray::ArrayD;

    use crate::{
        compiler::{
            dot::graph_dot::DotGenerator,
            graph::{
                function::{BaseOp, Operation, TypelessFunction, ValueType},
                nodes::{Accum, AddressReader, AddressWriter, Map, Node},
                tile::SymTileDim,
            },
            passes::{downtiler::Downtiler, to_hardware_and_simulate},
            scalar::Scalar,
        },
        run_sim,
    };

    #[test]
    fn test_matmul_t() {
        let tile_size = 1;

        let arr_a = ArrayD::from_shape_fn(vec![1, 512, 1, 2 * tile_size, tile_size], |indices| {
            let i = indices[0];
            let j = indices[1];
            Scalar::FP32(1.0)
        });
        let arr_a_shape = arr_a.shape().to_vec();
        let arr_b = ArrayD::from_shape_fn(vec![1, 512, 1, 4 * tile_size, tile_size], |indices| {
            let i = indices[0];
            let j = indices[1];
            Scalar::FP32(1.0)
        });
        let arr_b_shape = arr_b.shape().to_vec();

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_data_and_tile_size(
            in_a,
            vec![out_a],
            arr_a,
            [
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 2]),
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 1]),
            ],
            arr_a_shape[0..arr_a_shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // Dummy dtype
        );

        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_data_and_tile_size(
            in_b,
            vec![out_b],
            arr_b,
            [
                SymTileDim::Static(arr_b_shape[arr_b_shape.len() - 2]),
                SymTileDim::Static(arr_b_shape[arr_b_shape.len() - 1]),
            ],
            arr_b_shape[0..arr_b_shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // Dummy dtype
        );

        let out_c = ChannelID::new();
        let mut out_c_shape = arr_a_shape.clone();
        let out_c_shape_len = out_c_shape.len();
        out_c_shape[out_c_shape_len - 1] = arr_b_shape[arr_b_shape.len() - 1];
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
            [
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 2]),
                SymTileDim::Static(arr_a_shape[arr_a_shape.len() - 1]),
            ],
        );

        let out = ChannelID::new();
        let output = AddressWriter::new_with_tile_size(
            vec![out_c],
            out,
            [SymTileDim::Static(tile_size), SymTileDim::Static(tile_size)],
        );

        let nodes = vec![
            Box::new(a) as Box<dyn Node>,
            Box::new(b) as Box<dyn Node>,
            Box::new(matmul) as Box<dyn Node>,
            Box::new(output) as Box<dyn Node>,
        ];

        let graph = Downtiler::downtile(nodes, tile_size);

        let mut dot_gen_after = DotGenerator::new(false);
        dot_gen_after.generate_dot_graph(&graph, None);
        std::fs::write("matmul_t_downtiled.dot", dot_gen_after.to_string()).unwrap();

        let program_builder = ProgramBuilder::default();
        let (program_builder, instructions, senders, receivers) =
            to_hardware_and_simulate(program_builder, graph, tile_size);

        println!("instructions: {:?}", instructions);
        println!("senders: {:?}", senders.len());
        println!("receivers: {:?}", receivers.len());

        run_sim!(program_builder);
    }

    #[test]
    fn test_tile_accum() {
        let tile_size = 2;

        let shape = vec![1, 1, 10, 4, 1, 2, 1 * tile_size, 2 * tile_size];
        let arr_a = ArrayD::from_shape_fn(shape.clone(), |indices| {
            let _i = indices[0];
            let _j = indices[1];
            Scalar::FP32(1.0)
        });

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let gen_a = AddressReader::new_with_data_and_tile_size(
            in_a,
            vec![out_a],
            arr_a,
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
            shape[0..shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // Dummy dtype
        );

        let accum_out = ChannelID::new();
        let accum = Accum::new_with_tile_size(
            vec![out_a],
            accum_out,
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
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let output = AddressWriter::new_with_tile_size(
            vec![accum_out],
            ChannelID::new(),
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let nodes = vec![
            Box::new(gen_a) as Box<dyn Node>,
            Box::new(accum) as Box<dyn Node>,
            Box::new(output) as Box<dyn Node>,
        ];

        let graph = Downtiler::downtile(nodes, tile_size);

        let mut dot_gen_after = DotGenerator::new(false);
        dot_gen_after.generate_dot_graph(&graph, None);
        std::fs::write("tile_accum_downtiled.dot", dot_gen_after.to_string()).unwrap();

        let program_builder = ProgramBuilder::default();
        let (program_builder, instructions, senders, receivers) =
            to_hardware_and_simulate(program_builder, graph, tile_size);

        run_sim!(program_builder);
    }

    #[test]
    fn regular_accum() {
        let tile_size = 4;

        let shape = vec![1, 1, 1, 4, 1, 2, tile_size, tile_size];
        let arr_a = ArrayD::from_shape_fn(shape.clone(), |indices| {
            let _i = indices[0];
            let _j = indices[1];
            Scalar::FP32(1.0)
        });

        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let gen_a = AddressReader::new_with_data_and_tile_size(
            in_a,
            vec![out_a],
            arr_a,
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
            shape[0..shape.len() - 2]
                .iter()
                .map(|&x| SymTileDim::Static(x))
                .collect(),
            Scalar::FP32(0.0), // dtype
        );

        let accum_out = ChannelID::new();
        let accum = Accum::new_with_tile_size(
            vec![out_a],
            accum_out,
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
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let output = AddressWriter::new_with_tile_size(
            vec![accum_out],
            ChannelID::new(),
            [
                SymTileDim::Static(shape[shape.len() - 2]),
                SymTileDim::Static(shape[shape.len() - 1]),
            ],
        );

        let graph = vec![
            Box::new(gen_a) as Box<dyn Node>,
            Box::new(accum) as Box<dyn Node>,
            Box::new(output) as Box<dyn Node>,
        ];

        let program_builder = ProgramBuilder::default();
        let (program_builder, instructions, senders, receivers) =
            to_hardware_and_simulate(program_builder, graph, tile_size);

        run_sim!(program_builder);
    }
}
*/

impl<'a> Downtiler<'a> {
    fn visit_accum_retile_full_physical_tiles(&mut self, node: &nodes::AccumRetile) -> Box<dyn std::any::Any> {
        
        let tile_size = node.get_tile_size().unwrap();
        self.validate_node_tile_sizes(node, "Retile_full_tile");

        let tile_size = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&tile_size);
        let cropped = Downtiler::crop_shape(&new_dim);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..ctx.pf {
            let mut par_node = node.clone();
            ctx.wire_copy(&mut par_node, par_idx);

            // Whole row tiles are already in concatenation order. Remove
            // the consumed chunk axis while keeping each physical row's
            // column boundary. An inverse retile would strip two inner
            // levels from a stream that was never block-shuffled.
            if node.axis == AccumRetileAxis::Row && node.rank == 1 {
                result.push(Box::new(nodes::Flatten::new_with_tile_size(
                    par_node.input, par_node.output, vec![2], cropped.clone())) as Box<dyn Node>);
                continue;
            }

            let promote_to_buf = ChannelID::new();

            let rank = match node.axis {
                AccumRetileAxis::Row => 3,
                AccumRetileAxis::Col => 3,
            };

            let buf_loop = ChannelID::new();
            let promote: nodes::Promote = nodes::Promote::new_with_tile_size(par_node.input, promote_to_buf, rank, cropped.clone());
            let mut buf_pmu = Bufferize::new_inlined_streamify_with_tile_size(
                vec![promote_to_buf], vec![buf_loop], vec![buf_loop], vec![par_node.output],
                2, vec![], false, None, next_id(), cropped.clone(),
            );

            let length = match node.axis {
                AccumRetileAxis::Row => match &node.get_tile_size().unwrap()[1] {
                    SymTileDim::Static(v) => v / self.physical_tile_size,
                    SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                },
                AccumRetileAxis::Col => match &node.get_tile_size().unwrap()[0] {
                    SymTileDim::Static(v) => v / self.physical_tile_size,
                    SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                },
            };


            if length == 0 {
                // The other dimension is a singleton, so there's nothing to
                // retile in parallel across (n_heads would be 0). Flatten
                // instead: one flatten collapses the row for RetileRow, two
                // flattens + a promote collapse both inner dims for RetileCol.
                let mode_is_retile_row = node.axis == AccumRetileAxis::Row;

                if mode_is_retile_row {
                    let flatten = nodes::Flatten::new(par_node.input, par_node.output, vec![1]);
                    result.push(Box::new(flatten) as Box<dyn Node>);
                } else {
                    let interm_1 = ChannelID::new();
                    let interm_2 = ChannelID::new();
                    let flatten_1 = nodes::Flatten::new(par_node.input, interm_1, vec![0]);
                    let flatten_2 = nodes::Flatten::new(interm_1, interm_2, vec![0]);
                    let promote = nodes::Promote::new(interm_2, par_node.output, 1);
                    result.push(Box::new(flatten_1) as Box<dyn Node>);
                    result.push(Box::new(flatten_2) as Box<dyn Node>);
                    result.push(Box::new(promote) as Box<dyn Node>);
                }
            } else {

                assert!(
                    length > 0,
                    "AccumRetile ({:?} axis): tile dim is smaller than physical_tile_size ({}), so \
                    n_heads would truncate to 0 via integer division. A RetileConfig with n_heads=0 \
                    makes BufferNode::try_retile_emit_pending_into spin forever without making \
                    progress (silent deadlock, not a panic). This tile shape ({:?}) should route \
                    through visit_accum_retile_vector / visit_accum_retile_row_vector instead of \
                    visit_accum_retile_full_physical_tiles — check the axis dispatch in visit_accum_retile.",
                    node.axis, self.physical_tile_size, node.get_tile_size().unwrap(),
                );

                let target_tile_length = match node.axis {
                    AccumRetileAxis::Row => match &self.get_original_shape_of_input(node.input).unwrap()[0] {
                        SymTileDim::Static(v) => v / self.physical_tile_size,
                        SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                    },
                    AccumRetileAxis::Col => match &self.get_original_shape_of_input(node.input).unwrap()[1] {
                        SymTileDim::Static(v) => v / self.physical_tile_size,
                        SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                    },
                };
                assert!(
                    target_tile_length > 0,
                    "AccumRetile ({:?} axis): original input shape dim is smaller than \
                    physical_tile_size ({}), so RetileConfig.target_tile would truncate to 0. This \
                    tile shape ({:?}) should route through the vector/row_vector path instead of \
                    visit_accum_retile_full_physical_tiles.",
                    node.axis, self.physical_tile_size, self.get_original_shape_of_input(node.input).unwrap(),
                );

                let other_col_length = match node.axis {
                    AccumRetileAxis::Row => match &node.get_tile_size().unwrap()[0] {
                        SymTileDim::Static(v) => v / self.physical_tile_size,
                        SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                    },
                    AccumRetileAxis::Col => match &node.get_tile_size().unwrap()[1] {
                        SymTileDim::Static(v) => v / self.physical_tile_size,
                        SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                    },
                };
                assert!(
                    other_col_length > 0,
                    "AccumRetile ({:?} axis): tile dim is smaller than physical_tile_size ({}), so \
                    RetileConfig.burst/source_tile would truncate to 0 (burst=0 also panics inside \
                    Iterator::step_by). This tile shape ({:?}) should route through the \
                    vector/row_vector path instead of visit_accum_retile_full_physical_tiles.",
                    node.axis, self.physical_tile_size, node.get_tile_size().unwrap(),
                );

                buf_pmu.retile = Some(RetileConfig {
                    n_heads: length as u16,
                    burst: other_col_length as u16,
                    source_tile: other_col_length as u16,
                    target_tile: target_tile_length as u16,
                    inverse: true,
                    rank: 4
                });
                let input_tile_size = self.get_scaled_shape_of_input(node.input).unwrap();
                let input_tile_row = match input_tile_size[0] {
                    SymTileDim::Static(v) => v,
                    SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                };
                let input_tile_col = match input_tile_size[1] {
                    SymTileDim::Static(v) => v,
                    SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
                };
                buf_pmu.parallel_reorder = Some(nodes::ParallelReorder {
                    rows_per_mgroup: input_tile_row as u16,
                    cols_per_chunk: input_tile_col as u16,
                    linear_to_blocked: false,
                });
                
                let (out_x, out_y) = match node.get_tile_size().unwrap() {
                    [SymTileDim::Static(x), SymTileDim::Static(y)] => (x / self.physical_tile_size, y / self.physical_tile_size),
                    _ => panic!("Dynamic tile dims not supported in AccumRetile"),
                };
                println!("AccumRetile: output tile size: ({}, {})", out_x, out_y);

                buf_pmu.retile_tile_dims = Some([(out_x) as u16, (out_y) as u16]);
                
                buf_pmu.size_hint = self.bufferize_size_hint(
                    buf_pmu.rank, &self.get_original_shape_of_input(node.input).unwrap());
                buf_pmu.evict_priority = Some(buf_pmu.rank as u8 + 2);
                buf_pmu.storage_limit = Some(8);

                result.push(Box::new(promote) as Box<dyn Node>);
                result.push(Box::new(buf_pmu) as Box<dyn Node>);
            }

        }

        Box::new(result)
    }

    fn visit_accum_retile_vector(&mut self, node: &nodes::AccumRetile, retile_until: usize) -> Box<dyn std::any::Any> {
        println!("AccumRetile: Visiting node {:?} with retile_until={}", node, retile_until);
        if node.axis == AccumRetileAxis::Row { return self.visit_accum_retile_row_vector(node, retile_until) };
        
        let tile_size = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&tile_size);
        let cropped = Downtiler::crop_shape(&new_dim);
        assert_eq!(new_dim.len(), tile_size.len() + 2);
        let output_tile_size = match node.get_tile_size().unwrap()[1] {
            SymTileDim::Static(v) => v,
            SymTileDim::Dynamic(_) => panic!("Dynamic tile dims not supported in AccumRetile"),
        };
        assert!(output_tile_size < self.physical_tile_size || output_tile_size % self.physical_tile_size == 0, "AccumRetile: retile_until must be less than or equal to physical_tile_size or a multiple of physical_tile_size");
        let output_tile_size = *[output_tile_size, self.physical_tile_size].iter().min().unwrap();

        println!("AccumRetile: Visiting node {:?} with retile_until={} and output_tile_size={}", node, retile_until, output_tile_size);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..ctx.pf {
            let mut par_node = node.clone();
            ctx.wire_copy(&mut par_node, par_idx);

            let reshape_out = ChannelID::new();
            let r1 = Reshape::new_with_tile_size(
                par_node.input, 
                reshape_out, 
                None, 
                vec![2], 
                vec![output_tile_size], 
                None, 
                [SymTileDim::Static(self.physical_tile_size), SymTileDim::Static(self.physical_tile_size)],);

            let feedback_loop = ChannelID::new();

            let mut accum_bufferize = Bufferize::new_with_tile_size(
                reshape_out,
                feedback_loop,
                2,
                [SymTileDim::Static(self.physical_tile_size), SymTileDim::Static(self.physical_tile_size)]);
            accum_bufferize.size_hint = self.get_original_shape_of_input(node.input)
                .and_then(|tile| self.bufferize_size_hint(accum_bufferize.rank, &tile));
            accum_bufferize.token_requests = vec![feedback_loop];
            accum_bufferize.data_outputs = vec![par_node.output];
            // accum_bufferize.data_outputs = vec![buf_out];
            accum_bufferize.accum_rank = Some(self.retile_accum_rank(node));
            accum_bufferize.accum_reduces_t_st_level = true;
            accum_bufferize.accum_fn = Some(BufferizeAccumFn::RetileCol);
            accum_bufferize.self_loop_repeat = 0;
            accum_bufferize.token_promotes_t_st_level = true;

            // let flatten = nodes::Flatten::new(buf_out, par_node.output, vec![2]);

            result.push(Box::new(r1) as Box<dyn Node>);
            result.push(Box::new(accum_bufferize) as Box<dyn Node>);
            // result.push(Box::new(flatten) as Box<dyn Node>);
        }

        Box::new(result)
    }

    fn visit_accum_retile_row_vector(&mut self, node: &nodes::AccumRetile, retile_until: usize) -> Box<dyn std::any::Any> {
        
        let tile_size = node.get_tile_size().unwrap();
        let new_dim = self.scale_shape(&tile_size);
        let cropped = Downtiler::crop_shape(&new_dim);
        assert_eq!(new_dim.len(), tile_size.len() + 2);

        let (ctx, mut result) = self.begin_visit(node, cropped.clone());

        for par_idx in 0..ctx.pf {
            let mut par_node = node.clone();
            ctx.wire_copy(&mut par_node, par_idx);

            let reshape_out = ChannelID::new();
            let chunk_size = retile_until.min(self.physical_tile_size);
            println!("AccumRetileRowVector: Visiting node {:?} with retile_until={} and output_tile_size={}", node, retile_until, retile_until);
            let r1 = Reshape::new_with_tile_size(
                par_node.input, 
                reshape_out, 
                None, 
                vec![2], 
                vec![chunk_size], 
                None, 
                [SymTileDim::Static(self.physical_tile_size), SymTileDim::Static(self.physical_tile_size)],);

            let feedback_loop = ChannelID::new();
            let pmu_data_output = ChannelID::new();

            let mut accum_bufferize = Bufferize::new_with_tile_size(
                reshape_out, 
                feedback_loop, 
                2, 
                [SymTileDim::Static(self.physical_tile_size), SymTileDim::Static(self.physical_tile_size)]);
            accum_bufferize.size_hint = self.get_original_shape_of_input(node.input)
                .and_then(|tile| self.bufferize_size_hint(accum_bufferize.rank, &tile));
            accum_bufferize.token_requests = vec![feedback_loop];
            accum_bufferize.data_outputs = vec![pmu_data_output];
            accum_bufferize.accum_rank = Some(self.retile_accum_rank(node));
            accum_bufferize.accum_reduces_t_st_level = true;
            accum_bufferize.accum_fn = Some(BufferizeAccumFn::RetileRow);
            accum_bufferize.self_loop_repeat = 0;

            let flatten = nodes::Flatten::new(pmu_data_output, par_node.output, vec![2]);
            
            result.push(Box::new(r1) as Box<dyn Node>);
            result.push(Box::new(accum_bufferize) as Box<dyn Node>);
            result.push(Box::new(flatten) as Box<dyn Node>);
        }
        Box::new(result)

    }
}

#[cfg(test)]
mod par_tests {
    use dam::channel::ChannelID;

    use crate::compiler::{
        dot::graph_dot::DotGenerator,
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::{
                AddressReader, AddressWriter, ColWiseAppend, FilterLastTile, Map, Node,
                RetileStreamify, RowWiseAppend,
            },
            tile::SymTileDim,
        },
        passes::downtiler::Downtiler,
        scalar::Scalar,
    };

    #[test]
    fn test_matmul_t_par2() {
        let tile_size = 16;
        let par_factor = 2;

        // A: [2, 32, 16] logical tile = [32, 16] (M=32, K=16)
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

        // B: [2, 64, 16] logical tile = [64, 16] (N=64, K=16)
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            out_b,
            1,
            [SymTileDim::Static(64), SymTileDim::Static(16)],
            vec![SymTileDim::Static(2)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(2)],
            false,
            Scalar::FP32(0.0),
        );

        // MatmulT: A x B^T => C with logical tile [32, 64]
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
            [SymTileDim::Static(32), SymTileDim::Static(64)],
        );

        // Writer for C
        let writer = AddressWriter::new_with_tile_size(
            out_c,
            2,
            [SymTileDim::Static(32), SymTileDim::Static(64)],
            vec![SymTileDim::Static(2)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(a),
            Box::new(b),
            Box::new(matmul),
            Box::new(writer),
        ];

        // Generate DOT for the original graph
        let mut dot_before = DotGenerator::new(false);
        dot_before.generate_dot_graph(&nodes, None);
        std::fs::write("matmul_before_par_downtile.dot", dot_before.to_string()).unwrap();

        // Downtile with par_factor=2
        let graph = Downtiler::downtile(nodes, tile_size);
        let chunks: Vec<_> = graph.iter()
            .filter_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::Bufferize>())
            .filter(|b| b.rank == 2).collect();
        assert_eq!(chunks.len(), 2);
        assert!(chunks.iter().all(|b| b.size_hint == Some(2)),
            "systolic accumulator chunks follow the gather's two-tile chains");


        // Generate DOT for the downtiled graph
        let mut dot_after = DotGenerator::new(false);
        dot_after.generate_dot_graph(&graph, None);
        std::fs::write("matmul_after_par2_downtile.dot", dot_after.to_string()).unwrap();

        println!("Downtiled graph has {} nodes (par_factor={})", graph.len(), par_factor);
        for (i, node) in graph.iter().enumerate() {
            println!("  [{}] {:?}", i, node);
        }
    }

    #[test]
    fn test_matmul_t_par3() {
        let tile_size = 16;
        let par_factor = 3;

        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            out_a,
            0,
            [SymTileDim::Static(48), SymTileDim::Static(16)],
            vec![SymTileDim::Static(3)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(3)],
            false,
            Scalar::FP32(0.0),
        );

        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            out_b,
            1,
            [SymTileDim::Static(48), SymTileDim::Static(16)],
            vec![SymTileDim::Static(3)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(3)],
            false,
            Scalar::FP32(0.0),
        );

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
            [SymTileDim::Static(48), SymTileDim::Static(48)],
        );

        let out_final = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            out_final,
            2,
            [SymTileDim::Static(48), SymTileDim::Static(48)],
            vec![SymTileDim::Static(3)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(a),
            Box::new(b),
            Box::new(matmul),
            Box::new(writer),
        ];

        let graph = Downtiler::downtile(nodes, tile_size);

        let mut dot_after = DotGenerator::new(false);
        dot_after.generate_dot_graph(&graph, None);
        std::fs::write("matmul_after_par3_downtile.dot", dot_after.to_string()).unwrap();

        println!("Downtiled graph has {} nodes (par_factor={})", graph.len(), par_factor);
        for (i, node) in graph.iter().enumerate() {
            println!("  [{}] {:?}", i, node);
        }
    }

    #[test]
    #[should_panic(expected = "column RetileStreamify requires 129 PMU row heads")]
    fn test_column_retile_over_128_heads_is_flow_error() {
        let input = ChannelID::new();
        let output = ChannelID::new();
        let reader = AddressReader::new_with_tile_size(
            input, 0, [SymTileDim::Static(2064), SymTileDim::Static(512)],
            vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)], false, Scalar::FP32(0.0));
        let retile = RetileStreamify::new_with_tile_size(
            input, output, false, None,
            [SymTileDim::Static(2064), SymTileDim::Static(128)]);
        Downtiler::downtile(vec![Box::new(reader), Box::new(retile)]);
    }

    #[test]
    fn test_column_retile_supports_128_row_heads() {
        for heads in [33usize, 96, 128] {
            let input = ChannelID::new();
            let output = ChannelID::new();
            let reader = AddressReader::new_with_tile_size(
                input, 0, [SymTileDim::Static(heads * 16), SymTileDim::Static(512)],
                vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)], false, Scalar::FP32(0.0));
            let retile = RetileStreamify::new_with_tile_size(
                input, output, false, None,
                [SymTileDim::Static(heads * 16), SymTileDim::Static(128)]);
            let graph = Downtiler::downtile(
                vec![Box::new(reader), Box::new(retile)]);
            let buffer = graph.iter().filter_map(|n|
                n.as_any().downcast_ref::<crate::compiler::graph::nodes::Bufferize>())
                .find(|b| b.parallel_reorder.is_some())
                .expect("large column partition must use the supported PMU permutation");
            let layout = buffer.parallel_reorder.as_ref().unwrap();
            assert_eq!(usize::from(layout.rows_per_mgroup), heads);
            assert_eq!(layout.cols_per_chunk, 8);
            assert_eq!(buffer.storage_limit, Some(heads as u32));
        }
    }

    #[test]
    fn test_retile_streamify_trivial_identity_elided() {
        // Row dim (32) is a multiple of physical_tile_size but not equal to it, so
        // only the fully-general "input shape already equals output tile_size"
        // trivial case (not the narrower physical_tile_size == input_dimension_to_tile
        // elision at output_dimension_to_tile == physical_tile_size) can explain a
        // no-op result; without it the visitor needlessly decomposes into a
        // RetileStreamify(1) + AccumRetile(32) chain.
        let physical_tile_size = 16;
        let par_factor = 1;

        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            out_a,
            0,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            false,
            Scalar::FP32(0.0),
        );

        let out_retile = ChannelID::new();
        let retile = RetileStreamify::new_with_tile_size(
            out_a,
            out_retile,
            true,
            None,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
        );

        let writer = AddressWriter::new_with_tile_size(
            out_retile,
            1,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(1)],
            Scalar::FP32(0.0),
        );

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(a), Box::new(retile), Box::new(writer)];

        let graph = Downtiler::downtile(nodes, physical_tile_size);

        println!("Downtiled graph has {} nodes", graph.len());
        for (i, node) in graph.iter().enumerate() {
            println!("  [{}] {:?}", i, node);
        }

        assert_eq!(
            graph.len(),
            2,
            "RetileStreamify with input shape == tile_size should be elided as a pure \
             identity (only the AddressReader and AddressWriter should remain), got: {:?}",
            graph
        );
    }

    /// A 64x64 logical tile downtiled onto 16x16 physical tiles inserts a 4x4 physical
    /// tile grid as the two innermost stream axes. The append operators must record that
    /// grid for codegen: `RowWiseAppend.row_rank` = the rank at which one row of the grid
    /// closes (1), and `ColWiseAppend.logical_tile_size` = `[grid_rows, grid_cols]` =
    /// `[4, 4]`, whose column count is the hardware's `num_cols` period. Neither may be
    /// re-derived from the post-downtile `tile_size` (always `[16, 16]`).
    #[test]
    fn test_append_ops_record_tile_grid_for_codegen() {
        let physical_tile_size = 16;
        let logical_tile = [SymTileDim::Static(64), SymTileDim::Static(64)];

        let tensor = ChannelID::new();
        let vector = ChannelID::new();
        let index = ChannelID::new();
        let row_out = ChannelID::new();
        let col_out = ChannelID::new();

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(RowWiseAppend::new_with_tile_size(
                tensor,
                vector,
                index,
                row_out,
                logical_tile.clone(),
            )),
            Box::new(ColWiseAppend::new_with_tile_size(
                tensor,
                vector,
                index,
                col_out,
                logical_tile.clone(),
            )),
        ];

        let graph = Downtiler::downtile(nodes, physical_tile_size);

        let rw = graph
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<RowWiseAppend>())
            .expect("downtiled graph should still contain a RowWiseAppend");
        assert_eq!(
            rw.tile_size,
            Some([
                SymTileDim::Static(physical_tile_size),
                SymTileDim::Static(physical_tile_size)
            ]),
            "downtiling should crop tile_size to the physical tile"
        );
        assert_eq!(
            rw.row_rank, 1,
            "a row of the 4x4 physical tile grid closes one stop-token level below the \
             whole logical tile"
        );

        let cw = graph
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<ColWiseAppend>())
            .expect("downtiled graph should still contain a ColWiseAppend");
        assert_eq!(
            cw.logical_tile_size,
            Some([SymTileDim::Static(4), SymTileDim::Static(4)]),
            "ColWiseAppend must carry the [grid_rows, grid_cols] tile grid, not the \
             physical tile size"
        );
    }

    #[test]
    fn test_retile_streamify_unmasked_emits_no_replay_bufferize() {
        let out_a = ChannelID::new();
        let out_retile = ChannelID::new();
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
        let retile = crate::compiler::graph::nodes::RetileStreamify::new_with_tile_size(
            out_a,
            out_retile,
            true,
            None,
            [SymTileDim::Static(1), SymTileDim::Static(16)],
        );
        let graph = Downtiler::downtile(vec![Box::new(a), Box::new(retile)], 16);
        assert!(
            graph.iter().all(|n| !n.as_any().is::<crate::compiler::graph::nodes::Bufferize>()),
            "unmasked RetileStreamify must not emit a replay Bufferize wrapper"
        );
        let ar = graph
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<AddressReader>())
            .expect("expected AddressReader in downtiled graph");
        let trs = graph
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::TiledRetileStreamify>())
            .expect("expected TiledRetileStreamify in downtiled graph");
        assert_eq!(trs.num_entries, 16);
        assert_eq!(trs.input, ar.output);
    }

    #[test]
    fn test_retile_streamify_subtile_16_to_8_avoids_vector_roundtrip() {
        let out_a = ChannelID::new();
        let out_retile = ChannelID::new();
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
        let retile = crate::compiler::graph::nodes::RetileStreamify::new_with_tile_size(
            out_a,
            out_retile,
            true,
            None,
            [SymTileDim::Static(8), SymTileDim::Static(16)],
        );
        let graph = Downtiler::downtile(vec![Box::new(a), Box::new(retile)], 16);
        assert!(
            graph.iter().all(|n| !n.as_any().is::<crate::compiler::graph::nodes::Bufferize>()),
            "16->8 RetileStreamify must not roundtrip through Bufferize"
        );
        let trs = graph
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<crate::compiler::graph::nodes::TiledRetileStreamify>())
            .expect("expected direct TiledRetileStreamify for 16->8");
        assert_eq!(trs.in_granularity, 16);
        assert_eq!(trs.out_granularity, 8);
        assert_eq!(trs.num_entries, 2);
    }
}

fn is_batched_matmul_node(n: &dyn Node) -> bool {
    if n.as_any().is::<nodes::MatmulT>() {
        return true;
    }
    if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() {
        return m
            .func
            .operations
            .iter()
            .any(|(op, _)| matches!(op, Operation::Matmul(..) | Operation::MatmulT(..)));
    }
    false
}

/// Inserts [`nodes::RetileReblock`] / [`nodes::RetileUnblock`] at `Shuffle` boundaries when
/// tensor-data `Shuffle`s run in packed `1×(hw*hw)` vector mode alongside batched `[hw, hw]` GEMMs,
/// folding any intermediate `RepeatStatic` directly into `RetileReblock.repeat_count`.
pub fn lower_shuffle_retile_boundaries(
    mut graph: Vec<Box<dyn Node>>,
    hardware_tile_size: usize,
) -> Vec<Box<dyn Node>> {
    let hw = hardware_tile_size;
    let hw_elems = hw * hw;
    if hw_elems <= 1 {
        return graph;
    }
    let select_chs = compute_select_channels(&graph);

    let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
    let mut ch_consumers: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (idx, n) in graph.iter().enumerate() {
        for out in n.get_outputs() {
            ch_producer.insert(out, idx);
        }
        for inp in n.get_inputs() {
            ch_consumers.entry(inp).or_default().push(idx);
        }
    }

    let mut extra_nodes: Vec<Box<dyn Node>> = Vec::new();
    let mut skip_indices: HashSet<usize> = HashSet::new();

    for sh_idx in 0..graph.len() {
        let Some(sh) = graph[sh_idx].as_any().downcast_ref::<nodes::Shuffle>() else {
            continue;
        };
        if select_chs.contains(&sh.input) {
            continue;
        }
        let Some([SymTileDim::Static(1), SymTileDim::Static(cols)]) = sh.get_tile_size() else {
            continue;
        };
        if cols < hw_elems || cols % hw_elems != 0 {
            continue;
        }
        let b_hidden = cols / hw_elems;
        let rt_rank = if b_hidden > 1 { 2 } else { 1 };
        let sh_in = sh.input;
        let sh_out = sh.output;
        let hw_tile = [SymTileDim::Static(hw), SymTileDim::Static(hw)];

        // Upstream: batched GEMM -> Shuffle => insert RetileUnblock
        if let Some(&prod_idx) = ch_producer.get(&sh_in) {
            if is_batched_matmul_node(graph[prod_idx].as_ref()) {
                let unblock_in = ChannelID::new();
                graph[prod_idx].rewrite_target(sh_in, vec![unblock_in]);
                extra_nodes.push(Box::new(nodes::RetileUnblock::new_with_tile_size(
                    unblock_in,
                    sh_in,
                    rt_rank,
                    hw,
                    hw_tile.clone(),
                )));
            }
        }

        // Downstream: Shuffle -> (RepeatStatic ->) GEMM => insert RetileReblock (+ repeat_count)
        let Some(consumers) = ch_consumers.get(&sh_out).cloned() else {
            continue;
        };
        if consumers.len() == 1 {
            let c_idx = consumers[0];
            if let Some(rs) = graph[c_idx].as_any().downcast_ref::<nodes::RepeatStatic>() {
                let rs_out = rs.output;
                let rs_count = rs.count.max(1);
                let rs_consumers = ch_consumers.get(&rs_out).cloned().unwrap_or_default();
                if rs_consumers.iter().any(|&ci| is_batched_matmul_node(graph[ci].as_ref())) {
                    skip_indices.insert(c_idx);
                    extra_nodes.push(Box::new(nodes::RetileReblock::new_with_tile_size(
                        sh_out,
                        rs_out,
                        rt_rank,
                        hw,
                        rs_count,
                        hw_tile.clone(),
                    )));
                    continue;
                }
            }
            if is_batched_matmul_node(graph[c_idx].as_ref()) {
                let rb_out = ChannelID::new();
                graph[c_idx].rewrite_source(sh_out, vec![rb_out]);
                extra_nodes.push(Box::new(nodes::RetileReblock::new_with_tile_size(
                    sh_out,
                    rb_out,
                    rt_rank,
                    hw,
                    1,
                    hw_tile,
                )));
            }
        }
    }

    if extra_nodes.is_empty() && skip_indices.is_empty() {
        return graph;
    }
    let mut out: Vec<Box<dyn Node>> = graph
        .into_iter()
        .enumerate()
        .filter_map(|(i, n)| (!skip_indices.contains(&i)).then_some(n))
        .collect();
    out.extend(extra_nodes);
    out
}

#[cfg(test)]
mod shuffle_retile_tests {
    use super::*;
    use crate::compiler::elasticy::configs::RetileOpMode;
    use crate::compiler::passes::config_gen::config::{collect_pmu_cfg_for_group, PMUCfg};
    use crate::compiler::graph::nodetype::{NodeType, NodeTypeVisitor};

    #[test]
    fn shuffle_packed_moe_inserts_reblock_with_repeat_and_unblock() {
        let c_x = ChannelID::new();
        let c_idx1 = ChannelID::new();
        let c_sh1_out = ChannelID::new();
        let c_sh1_idx_out = ChannelID::new();
        let c_rpt_out = ChannelID::new();
        let c_w = ChannelID::new();
        let c_gemm_out = ChannelID::new();
        let c_idx2 = ChannelID::new();
        let c_sh2_out = ChannelID::new();
        let c_sh2_idx_out = ChannelID::new();

        let rd_x = nodes::AddressReader::new_with_tile_size(
            c_x,
            0,
            [SymTileDim::Static(1), SymTileDim::Static(2048)],
            vec![SymTileDim::Static(16), SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            false,
            Scalar::FP32(0.0),
        );
        let rd_w = nodes::AddressReader::new_with_tile_size(
            c_w,
            1,
            [SymTileDim::Static(16), SymTileDim::Static(2048)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            false,
            Scalar::FP32(0.0),
        );
        let sg1 = nodes::SelectGen::new_with_tile_size(
            c_idx1,
            2,
            [SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![SymTileDim::Static(16)],
            true,
        );
        let sg2 = nodes::SelectGen::new_with_tile_size(
            c_idx2,
            3,
            [SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![SymTileDim::Static(16)],
            true,
        );

        // T=2048 (1x2048 packed => B_hidden=8), Shuffle 1 -> RepeatStatic(2) -> MatmulT -> Shuffle 2
        let sh1 = nodes::Shuffle::new(
            c_x,
            c_idx1,
            c_sh1_out,
            c_sh1_idx_out,
            1,
            8,
            [SymTileDim::Static(1), SymTileDim::Static(2048)],
        );
        let rpt = nodes::RepeatStatic::new_with_tile_size(
            c_sh1_out,
            2,
            c_rpt_out,
            [SymTileDim::Static(1), SymTileDim::Static(2048)],
        );
        let gemm = nodes::Map::new_with_tile_size(
            vec![c_rpt_out, c_w],
            c_gemm_out,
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
        let sh2 = nodes::Shuffle::new(
            c_gemm_out,
            c_idx2,
            c_sh2_out,
            c_sh2_idx_out,
            1,
            16,
            [SymTileDim::Static(1), SymTileDim::Static(2048)],
        );

        let lowered = Downtiler::downtile(
            vec![
                Box::new(rd_x),
                Box::new(rd_w),
                Box::new(sg1),
                Box::new(sg2),
                Box::new(sh1),
                Box::new(rpt),
                Box::new(gemm),
                Box::new(sh2),
            ],
            16,
        );

        // RepeatStatic must be folded into RetileReblock (no RepeatStatic node left)
        assert!(lowered.iter().all(|n| !n.as_any().is::<nodes::RepeatStatic>()));

        let reblock = lowered
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<nodes::RetileReblock>())
            .expect("expected RetileReblock");
        assert_eq!((reblock.rank, reblock.block_tiles, reblock.repeat_count), (2, 16, 2));

        let unblock = lowered
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<nodes::RetileUnblock>())
            .expect("expected RetileUnblock");
        assert_eq!((unblock.rank, unblock.block_tiles), (2, 16));

        // Shuffle nodes must stay in packed 1x256 mode with rank = 1 + 1 = 2 (for B_hidden=8)
        let shuffles: Vec<_> = lowered
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<nodes::Shuffle>())
            .collect();
        assert_eq!(shuffles.len(), 2);
        for s in &shuffles {
            assert_eq!(s.rank, 2);
            assert_eq!(s.get_tile_size(), Some([SymTileDim::Static(16), SymTileDim::Static(16)]));
        }

        // Verify NodeType::PMU and PMUCfg::RetileTranspose emission
        let mut nt = NodeTypeVisitor {};
        assert_eq!(*reblock.accept(&mut nt).downcast_ref::<NodeType>().unwrap(), NodeType::PMU);
        assert_eq!(*unblock.accept(&mut nt).downcast_ref::<NodeType>().unwrap(), NodeType::PMU);

        let mut in_lane = HashMap::new();
        in_lane.insert(reblock.input, 0);
        in_lane.insert(unblock.input, 1);
        let mut ch_k = HashMap::new();
        ch_k.insert(reblock.output, 1);
        ch_k.insert(unblock.output, 2);
        let idxs: Vec<usize> = lowered
            .iter()
            .enumerate()
            .filter_map(|(i, n)| {
                (n.as_any().is::<nodes::RetileReblock>() || n.as_any().is::<nodes::RetileUnblock>())
                    .then_some(i)
            })
            .collect();
        let cfgs = collect_pmu_cfg_for_group(&lowered, &idxs, &ch_k, &in_lane, 0);
        assert!(matches!(
            cfgs.get(&reblock.id),
            Some(PMUCfg::RetileTranspose { mode: RetileOpMode::RetileReblock, rank: 2, block_tiles: 16, repeat_count: 2, .. })
        ));
        assert!(matches!(
            cfgs.get(&unblock.id),
            Some(PMUCfg::RetileTranspose { mode: RetileOpMode::RetileUnblock, rank: 2, block_tiles: 16, repeat_count: 1, .. })
        ));
    }

    #[test]
    fn shuffle_unpacked_1x2048_without_retile_boundary_scales_rank_by_2() {
        let c_x = ChannelID::new();
        let c_split = ChannelID::new();
        let c_idx = ChannelID::new();
        let c_sh_out = ChannelID::new();
        let c_sh_idx_out = ChannelID::new();

        let rd_x = nodes::AddressReader::new_with_tile_size(
            c_x,
            0,
            [SymTileDim::Static(16), SymTileDim::Static(2048)],
            vec![SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)],
            false,
            Scalar::FP32(0.0),
        );
        let split = nodes::RetileStreamify::new_with_tile_size(
            c_x,
            c_split,
            true,
            None,
            [SymTileDim::Static(1), SymTileDim::Static(2048)],
        );
        let sg = nodes::SelectGen::new_with_tile_size(
            c_idx,
            1,
            [SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![SymTileDim::Static(16)],
            true,
        );
        let sh = nodes::Shuffle::new(
            c_split,
            c_idx,
            c_sh_out,
            c_sh_idx_out,
            1,
            60,
            [SymTileDim::Static(1), SymTileDim::Static(2048)],
        );
        let pr_data = nodes::Printer::new_with_tile_size(
            c_sh_out,
            [SymTileDim::Static(1), SymTileDim::Static(2048)],
        );
        let pr_idx = nodes::Printer::new_with_tile_size(
            c_sh_idx_out,
            [SymTileDim::Static(1), SymTileDim::Static(1)],
        );

        let lowered = Downtiler::downtile(
            vec![
                Box::new(rd_x),
                Box::new(split),
                Box::new(sg),
                Box::new(sh),
                Box::new(pr_data),
                Box::new(pr_idx),
            ],
            16,
        );

        assert!(lowered.iter().all(|n| !n.as_any().is::<nodes::RetileReblock>()));
        assert!(lowered.iter().all(|n| !n.as_any().is::<nodes::RetileUnblock>()));
        let sh_low = lowered
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<nodes::Shuffle>())
            .expect("expected lowered Shuffle");
        // Unpacked [1, 2048] stream splits into [1, 128] tiles of [16, 16] (+2 axes -> rank 1 + 2 = 3).
        assert_eq!(sh_low.rank, 3);
        assert_eq!(sh_low.logical_rank, 1);
    }
}
