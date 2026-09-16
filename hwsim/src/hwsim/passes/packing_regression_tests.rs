use super::*;
fn optimize(nodes: &NodeVec, fabric: &crate::hwsim::passes::fabric::CgraFabric) -> PackedGroups {
    annealer::pack(nodes, fabric, &[], &annealer::PackingConfig::default())
        .unwrap()
        .groups
}
use crate::hwsim::graph::nodes::{ChipletPlacement, Flatten};

fn chain(tags: &[Option<ChipletPlacement>]) -> NodeVec {
    let channels: Vec<_> = (0..=tags.len()).map(|_| ChannelID::new()).collect();
    tags.iter()
        .enumerate()
        .map(|(i, &tag)| {
            let mut n = Flatten::new(channels[i], channels[i + 1], vec![0]);
            n.meta.chiplet_placement = tag;
            Box::new(n) as Box<dyn Node>
        })
        .collect()
}

#[test]
fn chiplet_packing_declines_incompatible_tags_including_untagged_bridge() {
    let a = ChipletPlacement {
        domain: 0,
        shard: 0,
    };
    for b in [
        ChipletPlacement {
            domain: 0,
            shard: 1,
        },
        ChipletPlacement {
            domain: 1,
            shard: 0,
        },
    ] {
        let nodes = chain(&[Some(a), None, Some(b)]);
        let packed = optimize(&nodes, &crate::hwsim::passes::fabric::default_fabric());
        for (_, nids, _) in &packed {
            assert!(
                !(nids.contains(&0) && nids.contains(&2)),
                "incompatible owners packed together"
            );
        }
    }
}

#[test]
fn chiplet_packing_keeps_unowned_groups_free_to_float() {
    let a = ChipletPlacement {
        domain: 0,
        shard: 0,
    };
    let nodes = chain(&[Some(a), None]);
    let packed = optimize(&nodes, &crate::hwsim::passes::fabric::default_fabric());
    assert_eq!(packed.len(), 2);
    let (groups, _) = crate::hwsim::passes::placer::extract_problem(&nodes, &packed);
    assert!(groups.iter().any(|g| g.chiplet_placement == Some(a)));
    assert!(groups.iter().any(|g| g.chiplet_placement.is_none()));
}

#[test]
fn packing_tries_another_host_when_first_exceeds_live_lanes() {
    use crate::hwsim::graph::nodes::{Bufferize, StepDeparallelize};
    use crate::hwsim::graph::tile::SymTileDim::Static;
    let ch: Vec<_> = (0..16).map(|_| ChannelID::new()).collect();
    let tile = [Static(16), Static(16)];
    let mut nodes: NodeVec = vec![
        Box::new(Bufferize::new_with_tile_size(ch[0], ch[1], 0, tile.clone())),
        Box::new(Bufferize::new_with_tile_size(ch[2], ch[3], 0, tile)),
        Box::new(Flatten::new(ch[4], ch[5], vec![0])),
        Box::new(Flatten::new(ch[6], ch[7], vec![0])),
        Box::new(Flatten::new(ch[8], ch[9], vec![0])),
        Box::new(StepDeparallelize::new(
            vec![ch[3], ch[5], ch[7], ch[9]],
            ch[10],
            0,
            vec![1; 4],
        )),
        Box::new(Flatten::new(ch[1], ch[11], vec![0])),
        Box::new(Flatten::new(ch[10], ch[12], vec![0])),
    ];
    for (i, node) in nodes.iter_mut().enumerate() {
        node.get_meta_mut().chiplet_placement = Some(ChipletPlacement {
            domain: 0,
            shard: if [0, 1, 5].contains(&i) { 0 } else { i as u32 },
        });
    }
    let packed = optimize(&nodes, &crate::hwsim::passes::fabric::default_fabric());
    let host = packed.iter().find(|g| g.1.contains(&5)).unwrap();
    assert!(
        host.1.contains(&1),
        "four-input reassembly must use its producer's spare slots, not an unrelated busy host"
    );
    assert!(!host.1.contains(&0));
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn standalone_metadata_uses_smallest_compatible_template_not_a_pmu() {
    for (count, primary) in [(1, NodeType::ElementWise), (2, NodeType::IO)] {
        let nodes = chain(&vec![None; count]);
        let packed = optimize(&nodes, &crate::hwsim::passes::fabric::default_fabric());
        assert_eq!(packed.len(), 1);
        assert_eq!(packed[0].2[0], primary);
        assert_eq!(packed[0].1.len(), count);
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }
}

#[test]
fn metadata_only_groups_can_share_a_tile_without_an_active_host() {
    let nodes = chain(&[None, None]);
    let packed = optimize(&nodes, &crate::hwsim::passes::fabric::default_fabric());
    assert_eq!(packed.len(), 1);
    assert_eq!(packed[0].1.len(), 2);
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn packing_moves_metadata_off_full_io_and_cu_pools() {
    use crate::hwsim::passes::fabric::CgraFabric;
    let nodes = chain(&[None; 4]);
    let fabric = CgraFabric::new(vec![vec![TileType::PMU, TileType::PMU, TileType::CU]]);
    let packed = optimize(&nodes, &fabric);
    let types: Vec<_> = packed
        .iter()
        .map(|g| node_type_to_tile_type(&g.2))
        .collect();
    assert!(types.iter().filter(|&&t| t == TileType::PMU).count() <= 2);
    assert!(types.iter().filter(|&&t| t == TileType::CU).count() <= 1);
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn packing_respects_per_owner_capacity_and_keeps_tags() {
    use crate::hwsim::passes::fabric::chiplet_fabric;
    let owner = ChipletPlacement {
        domain: 0,
        shard: 0,
    };
    let nodes = chain(&[Some(owner), Some(owner)]);
    // Four CUs globally, but just one CU on any owner's chiplet.
    let packed = optimize(&nodes, &chiplet_fabric(2, 2, 1, 0.0));
    assert!(
        packed
            .iter()
            .filter(|g| node_type_to_tile_type(&g.2) == TileType::CU)
            .count()
            <= 1
    );
    assert!(nodes
        .iter()
        .all(|n| n.get_meta().chiplet_placement == Some(owner)));
    assert_eq!(
        packed
            .iter()
            .flat_map(|g| g.1.iter())
            .copied()
            .collect::<Vec<_>>(),
        vec![0, 1]
    );
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn packing_does_not_overfill_an_alternative_pool() {
    use crate::hwsim::passes::fabric::CgraFabric;
    let nodes = chain(&[None; 2]);
    let packed = optimize(&nodes, &CgraFabric::new(vec![vec![TileType::CU]]));
    assert!(packed
        .iter()
        .all(|g| node_type_to_tile_type(&g.2) == TileType::CU));
}

#[test]
fn packing_counts_execution_contexts_separately() {
    use crate::hwsim::passes::fabric::CgraFabric;
    let mut nodes = chain(&[None; 2]);
    nodes[0].get_meta_mut().context = Some(7);
    nodes[1].get_meta_mut().context = Some(8);
    let packed = optimize(
        &nodes,
        &CgraFabric::new(vec![vec![TileType::CU, TileType::PMU]]),
    );
    assert!(packed
        .iter()
        .all(|g| node_type_to_tile_type(&g.2) == TileType::CU));
}

#[test]
fn packing_moves_compute_with_metadata_only_if_all_slots_fit() {
    use crate::hwsim::{
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::Map,
        },
        passes::fabric::CgraFabric,
    };
    let mid = ChannelID::new();
    let nodes: NodeVec = vec![
        Box::new(Map::new(
            vec![ChannelID::new()],
            mid,
            TypelessFunction {
                operations: vec![(
                    Operation::Exp(BaseOp::Variable(0, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 1,
                n_outputs: 1,
            },
        )),
        Box::new(Flatten::new(mid, ChannelID::new(), vec![0])),
    ];
    // MMU's EW slot alone cannot also hold Flatten. Keep the whole group
    // and select PMU, whose EW and Meta slots both exist.
    let packed = optimize(
        &nodes,
        &CgraFabric::new(vec![vec![TileType::MMU, TileType::PMU]]),
    );
    let mut ids: Vec<_> = packed.iter().flat_map(|g| g.1.iter().copied()).collect();
    ids.sort_unstable();
    assert_eq!(ids, vec![0, 1]);
    assert_eq!(
        packed.len(),
        2,
        "EW -> Meta cannot run backwards through PMU's Meta -> EW stages"
    );
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn meta_chain_can_be_distributed_over_spare_slots() {
    use crate::hwsim::graph::{nodes::Bufferize, tile::SymTileDim::Static};
    let ch: Vec<_> = (0..10).map(|_| ChannelID::new()).collect();
    let mut nodes: NodeVec = Vec::new();
    for i in 0..8 {
        nodes.push(if i == 0 || i == 5 {
            Box::new(Bufferize::new_with_tile_size(
                ch[i],
                ch[i + 1],
                0,
                [Static(16), Static(16)],
            ))
        } else {
            Box::new(Flatten::new(ch[i], ch[i + 1], vec![0]))
        });
    }
    let packed = optimize(&nodes, &crate::hwsim::passes::fabric::default_fabric());
    assert_eq!(
        packed.len(),
        3,
        "the middle metadata cannot move behind its downstream PMU"
    );
    let mut assigned: Vec<_> = packed.iter().flat_map(|g| g.1.clone()).collect();
    assigned.sort_unstable();
    assert_eq!(assigned, (0..8).collect::<Vec<_>>());
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}
