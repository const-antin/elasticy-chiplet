use super::*;
fn optimize(nodes: &NodeVec, fabric: &crate::compiler::passes::fabric::CgraFabric) -> PackedGroups {
    annealer::pack(nodes, fabric, &[], &annealer::PackingConfig::default())
        .unwrap()
        .groups
}
use crate::compiler::graph::nodes::{ChipletPlacement, Flatten};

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
        shard: 0, grid_rows: 0, grid_cols: 0 };
    for b in [
        ChipletPlacement {
            domain: 0,
            shard: 1, grid_rows: 0, grid_cols: 0 },
        ChipletPlacement {
            domain: 1,
            shard: 0, grid_rows: 0, grid_cols: 0 },
    ] {
        let nodes = chain(&[Some(a), None, Some(b)]);
        let packed = optimize(&nodes, &crate::compiler::passes::fabric::default_fabric());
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
        shard: 0, grid_rows: 0, grid_cols: 0 };
    let nodes = chain(&[Some(a), None]);
    let packed = optimize(&nodes, &crate::compiler::passes::fabric::default_fabric());
    assert_eq!(packed.len(), 2);
    let (groups, _) = crate::compiler::passes::placer::extract_problem(&nodes, &packed);
    assert!(groups.iter().any(|g| g.chiplet_placement == Some(a)));
    assert!(groups.iter().any(|g| g.chiplet_placement.is_none()));
}

#[test]
fn packing_tries_another_host_when_first_exceeds_live_lanes() {
    use crate::compiler::graph::nodes::{Bufferize, StepDeparallelize};
    use crate::compiler::graph::tile::SymTileDim::Static;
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
            grid_rows: 0, grid_cols: 0,
        });
    }
    let packed = optimize(&nodes, &crate::compiler::passes::fabric::default_fabric());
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
        let packed = optimize(&nodes, &crate::compiler::passes::fabric::default_fabric());
        assert_eq!(packed.len(), 1);
        assert_eq!(packed[0].2[0], primary);
        assert_eq!(packed[0].1.len(), count);
        port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
    }
}

#[test]
fn metadata_only_groups_can_share_a_tile_without_an_active_host() {
    let nodes = chain(&[None, None]);
    let packed = optimize(&nodes, &crate::compiler::passes::fabric::default_fabric());
    assert_eq!(packed.len(), 1);
    assert_eq!(packed[0].1.len(), 2);
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn packing_moves_metadata_off_full_io_and_cu_pools() {
    use crate::compiler::passes::fabric::CgraFabric;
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
    use crate::compiler::passes::fabric::chiplet_fabric;
    let owner = ChipletPlacement {
        domain: 0,
        shard: 0, grid_rows: 0, grid_cols: 0 };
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
    use crate::compiler::passes::fabric::CgraFabric;
    let nodes = chain(&[None; 2]);
    let packed = optimize(&nodes, &CgraFabric::new(vec![vec![TileType::CU]]));
    assert!(packed
        .iter()
        .all(|g| node_type_to_tile_type(&g.2) == TileType::CU));
}

#[test]
fn packing_counts_execution_contexts_separately() {
    use crate::compiler::passes::fabric::CgraFabric;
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
    use crate::compiler::{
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
        1,
        "Scan-PMU has physical Meta stages after arithmetic; EW -> Meta fits forward"
    );
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn meta_chain_can_be_distributed_over_spare_slots() {
    use crate::compiler::graph::{nodes::Bufferize, tile::SymTileDim::Static};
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
    let packed = optimize(&nodes, &crate::compiler::passes::fabric::default_fabric());
    assert_eq!(
        packed.len(),
        2,
        "each PMU owns its following metadata; the longer Scan-PMU fits both chains"
    );
    let mut assigned: Vec<_> = packed.iter().flat_map(|g| g.1.clone()).collect();
    assigned.sort_unstable();
    assert_eq!(assigned, (0..8).collect::<Vec<_>>());
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn three_buffers_share_the_matmul_accum_group() {
    use crate::compiler::{
        graph::{nodes::{Bufferize, Map, Accum}, tile::SymTileDim::Static,
            function::{BaseOp, Operation, TypelessFunction, ValueType}},
        scalar::Scalar, passes::fabric::CgraFabric,
    };
    let ch: Vec<_> = (0..8).map(|_| ChannelID::new()).collect();
    let tile = [Static(16), Static(16)];
    let f = |op| TypelessFunction { operations: vec![(op, vec![0])], n_inputs: 2, n_outputs: 1 };
    let var = |i| BaseOp::Variable(i, ValueType::Float);
    let nodes: NodeVec = vec![
        Box::new(Bufferize::new_with_tile_size(ch[0], ch[2], 0, tile.clone())),
        Box::new(Bufferize::new_with_tile_size(ch[1], ch[3], 0, tile.clone())),
        Box::new(Map::new_with_tile_size(vec![ch[2], ch[3]], ch[4], f(Operation::MatmulT(var(0), var(1))), tile.clone())),
        Box::new(Accum::new_with_tile_size(vec![ch[4]], ch[5], f(Operation::Add(var(0), var(1))), 1, Scalar::FP32(0.0), tile.clone())),
        Box::new(Bufferize::new_with_tile_size(ch[5], ch[6], 0, tile)),
    ];
    let fabric = CgraFabric::new(vec![vec![TileType::MMU, TileType::PMU, TileType::PMU, TileType::PMU]]);
    let packed = optimize(&nodes, &fabric);
    assert_eq!(packed.len(), 1, "all three buffers must share the MMU group: {packed:?}");
    assert_eq!(packed[0].1, vec![0, 1, 2, 3, 4]);
    assert_eq!(packed[0].2, vec![NodeType::PMU, NodeType::PMU, NodeType::Matmul, NodeType::ElementWise, NodeType::PMU]);
    port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
}

#[test]
fn lowered_gemm_core_is_seeded_and_codegen_keeps_all_five_slots() {
    use crate::compiler::{
        graph::{nodes::{AddressReader, Bufferize, Map, Accum, Promote}, tile::SymTileDim::Static,
            function::{BaseOp, Operation, TypelessFunction, ValueType}},
        scalar::Scalar, passes::{downtiler::Downtiler, fabric::CgraFabric, config_gen::config::*},
    };
    // At 16x16 both operand replays are one pass, so the downtiler lowers them
    // to Promote instead of operand PMUs (HWSIM_MATMUL_KEEP_SINGLETON_BUFFERS
    // restores the buffers). Only the output PMU remains; there is no
    // five-slot core to seed.
    for size in [16, 32, 64] {
        let ch: Vec<_> = (0..8).map(|_| ChannelID::new()).collect();
        let tile = [Static(size), Static(size)];
        let f = |op| TypelessFunction { operations: vec![(op, vec![0])], n_inputs: 2, n_outputs: 1 };
        let var = |i| BaseOp::Variable(i, ValueType::Float);
        let reader = |_input: ChannelID, output| AddressReader::new_with_tile_size(output, 0, tile.clone(),
            vec![Static(1), Static(1), Static(1)], vec![Static(1); 3], vec![Static(1); 3], false, Scalar::FP32(0.0));
        let graph: NodeVec = vec![
            Box::new(reader(ch[0], ch[2])), Box::new(reader(ch[1], ch[3])),
            Box::new(Map::new_with_tile_size(vec![ch[2], ch[3]], ch[4], f(Operation::MatmulT(var(0), var(1))), tile.clone())),
            // A logical reduction after GEMM lowers to its own output PMU.
            Box::new(Accum::new_with_tile_size(vec![ch[4]], ch[5], f(Operation::Add(var(0), var(1))), 1, Scalar::FP32(0.0), tile.clone())),
        ];
        let nodes = Downtiler::downtile_uniform(graph, 16, 1);
        if size == 16 && std::env::var_os("HWSIM_MATMUL_KEEP_SINGLETON_BUFFERS").is_none() {
            let count = |is: fn(&dyn std::any::Any) -> bool| nodes.iter().filter(|n| is(n.as_any())).count();
            assert_eq!(count(|n| n.is::<Promote>()), 2, "one-pass operand replays lower to Promote");
            assert_eq!(count(|n| n.is::<Bufferize>()), 1, "only the output PMU remains");
            continue;
        }
        let fabric = CgraFabric::new(vec![vec![TileType::MMU, TileType::IO, TileType::IO, TileType::PMU, TileType::CU]]);
        for iterations in [0, 1000] {
            let packed = annealer::pack(&nodes, &fabric, &[], &annealer::PackingConfig { seed: 7, iterations }).unwrap().groups;
            let core = packed.iter().find(|g| g.0 == "MATMUL_2BUF_1BUF" && g.1.len() == 5).expect("complete lowered core, even with no search budget");
            let ports = port_assignment::assign_ports(&nodes, &packed, MAX_PORTS);
            let in_lane = ports.ch_to_dst.iter().map(|(&ch, &(_, lane))| (ch, lane)).collect();
            let cfgs = collect_pmu_cfg_for_group(&nodes, &core.1, &ports.ch_to_port, &in_lane, 0);
            assert_eq!(cfgs.len(), 3);
            for &id in &core.1[..2] {
                let b = nodes[id].as_any().downcast_ref::<Bufferize>().unwrap();
                assert_eq!(b.token_outputs, b.token_requests);
                assert_eq!(b.self_loop_repeat, (size / 16) as u16);
                let PMUCfg::Bufferize { repeat_count, repeat_promotes, token_input_idx, token_output_idx, .. } = cfgs[&nodes[id].get_id()] else { panic!("buffer config") };
                assert_eq!(repeat_count, (size / 16) as u16);
                assert!(repeat_promotes, "count-one replay must promote physical stop level");
                assert_eq!((token_input_idx, token_output_idx), (DISABLED_PMU_TOKEN_PORT, DISABLED_PMU_TOKEN_PORT));
            }
            assert_eq!(collect_compute_cfg_for_group(&nodes, &core.1, &ports.ch_to_port, &in_lane).len(), 1);
            assert_eq!(collect_mmu_cfg_for_group(&nodes, &core.1, &ports.ch_to_port, &ports.ch_to_dst, 0).len(), 1);
        }
    }
}
