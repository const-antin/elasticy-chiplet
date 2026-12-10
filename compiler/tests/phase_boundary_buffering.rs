use dam::channel::ChannelID;
use compiler::compiler::{
    graph::nodes::{Bufferize, Flatten},
    passes::{nodetype::NodeType, placer::detect_consumer_side_backward_blocking},
};
use compiler::simple_step_perf_parser::{NodeVec, PackedGroups};

#[test]
fn crossing_into_pmu_group_bypass_needs_actual_boundary_storage() {
    let crossing = ChannelID::new();
    let nodes: NodeVec = vec![
        Box::new(Flatten::new(ChannelID::new(), crossing, vec![0])),
        Box::new(Flatten::new(crossing, ChannelID::new(), vec![0])),
        Box::new(Bufferize::new(ChannelID::new(), ChannelID::new(), 2)),
    ];
    let packed: PackedGroups = vec![
        ("meta".into(), vec![0], vec![NodeType::Meta]),
        (
            "pmu_meta".into(),
            vec![2, 1],
            vec![NodeType::PMU, NodeType::Meta],
        ),
    ];
    let contexts = [(0, 0), (1, 1)].into_iter().collect();
    let reserved = detect_consumer_side_backward_blocking(&nodes, &packed, &contexts);
    assert!(
        reserved.is_empty(),
        "bypass must not be treated as PMU storage: {reserved:?}"
    );
}

#[test]
fn crossing_into_actual_pmu_keeps_backward_reservation() {
    let crossing = ChannelID::new();
    let nodes: NodeVec = vec![
        Box::new(Flatten::new(ChannelID::new(), crossing, vec![0])),
        Box::new(Bufferize::new(crossing, ChannelID::new(), 15)),
    ];
    let packed: PackedGroups = vec![
        ("meta".into(), vec![0], vec![NodeType::Meta]),
        ("pmu".into(), vec![1], vec![NodeType::PMU]),
    ];
    let contexts = [(0, 0), (1, 1)].into_iter().collect();
    let reserved = detect_consumer_side_backward_blocking(&nodes, &packed, &contexts);
    assert!(reserved
        .get(&1)
        .is_some_and(|contexts| contexts.contains(&0)));
}

#[test]
fn ordinary_buffer_reuse_requires_proven_whole_stream_framing() {
    use compiler::compiler::{graph::{nodes::{AddressReader, Broadcast}, tile::SymTileDim},
        passes::placer::pmu_holds_whole_stream, scalar::Scalar};
    let reader_out = ChannelID::new();
    let data = ChannelID::new();
    let token = ChannelID::new();
    let mut reader = AddressReader::new(ChannelID::new(), reader_out, 0, Scalar::I32(0));
    // These are actual reader loop extents, not potentially stale metadata.
    reader.out_shape_tiled = vec![SymTileDim::Static(8), SymTileDim::Static(5), SymTileDim::Static(8)];
    reader.meta.out_shape = Some(vec![SymTileDim::Static(1)]);
    let mut buffer = Bufferize::new_inlined_streamify(vec![data], vec![token], vec![token],
        vec![ChannelID::new()], 2, vec![], false, None, 999);
    buffer.self_loop_repeat = 4;
    buffer.size_hint = Some(40);
    let mut nodes: NodeVec = vec![Box::new(reader), Box::new(Broadcast::new(reader_out, vec![data])), Box::new(buffer)];
    assert!(!pmu_holds_whole_stream(&nodes, 2), "eight chunks do not fit storage_limit5");
    nodes[2].as_any_mut().downcast_mut::<Bufferize>().unwrap().storage_limit = Some(8);
    assert!(!pmu_holds_whole_stream(&nodes, 2), "storage alone does not certify reference queue capacity");
    let b = nodes[2].as_any_mut().downcast_mut::<Bufferize>().unwrap();
    b.rank = 3;
    b.size_hint = Some(320);
    b.storage_limit = Some(1);
    assert!(pmu_holds_whole_stream(&nodes, 2), "one proven full-stream chunk reuses ordinary PMU");
    nodes[2].as_any_mut().downcast_mut::<Bufferize>().unwrap().size_hint = Some(40);
    assert!(!pmu_holds_whole_stream(&nodes, 2), "contradictory chunk size is not proof");
    nodes[2].as_any_mut().downcast_mut::<Bufferize>().unwrap().size_hint = Some(320);
    nodes[0].as_any_mut().downcast_mut::<AddressReader>().unwrap().ragged = vec![true, false, false];
    assert!(!pmu_holds_whole_stream(&nodes, 2), "dynamic reader framing is not proof");
    let reader = nodes[0].as_any_mut().downcast_mut::<AddressReader>().unwrap();
    reader.ragged.clear();
    reader.out_shape_tiled = vec![SymTileDim::Static(32), SymTileDim::Static(32)];
    nodes[2].as_any_mut().downcast_mut::<Bufferize>().unwrap().size_hint = Some(1024);
    assert!(!pmu_holds_whole_stream(&nodes, 2), "whole-stream chunk leaves no allocator slack");
    nodes[0].as_any_mut().downcast_mut::<AddressReader>().unwrap().out_shape_tiled.clear();
    assert!(!pmu_holds_whole_stream(&nodes, 2), "missing executable bounds must not use metadata");
}
