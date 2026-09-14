use dam::channel::ChannelID;
use hwsim::hwsim::{
    graph::nodes::{Bufferize, Flatten},
    passes::{nodetype::NodeType, placer::detect_consumer_side_backward_blocking},
};
use hwsim::simple_step_perf_parser::{NodeVec, PackedGroups};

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
        Box::new(Bufferize::new(crossing, ChannelID::new(), 2)),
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
