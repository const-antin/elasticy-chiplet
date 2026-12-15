//! A PMU followed by a four-way fanout uses all four output lanes. An internal
//! token loop must not create a fifth lane or force packing to split it.
use super::*;
use crate::compiler::graph::{nodes, tile::SymTileDim};
use crate::compiler::passes::config_gen::config::{
    collect_meta_cfg_for_group, collect_pmu_cfg_for_group,
    DISABLED_PMU_TOKEN_PORT, PMUCfg, internal_pmu_token_channels,
};
use crate::compiler::passes::config_gen::bsv::ConvertPackedToDynamicBluespecPass;

fn fixture(repeats: u16, folded: bool, passthrough: bool) -> (NodeVec, PackedGroups, Vec<ChannelID>) {
    let input = ChannelID::new();
    let data = ChannelID::new();
    let token_out = ChannelID::new();
    let token_in = if folded { ChannelID::new() } else { token_out };
    let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
    let mut pmu = nodes::Bufferize::new_inlined_streamify_with_tile_size(
        vec![input], vec![token_out], vec![token_in], vec![data],
        1, vec![], false, None, nodes::next_id(), tile.clone(),
    );
    pmu.self_loop_repeat = if folded { 0 } else { repeats };
    pmu.passthrough = passthrough;
    let outputs: Vec<_> = (0..4).map(|_| ChannelID::new()).collect();
    let mut graph: NodeVec = vec![
        Box::new(pmu),
        Box::new(nodes::Rotate::new_with_tile_size(data, outputs.clone(), None, tile.clone())),
        Box::new(nodes::AddressReader::new_with_tile_size(input, 0, tile.clone(),
            vec![SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![SymTileDim::Static(1), SymTileDim::Static(1)],
            false, crate::compiler::scalar::Scalar::FP32(0.0))),
    ];
    let mut ids = vec![0, 1];
    if folded {
        ids.push(graph.len());
        graph.push(Box::new(nodes::RepeatStatic::new_with_tile_size(
            token_out, repeats as usize, token_in, tile,
        )));
    }
    let pmu_template = hardware_groups().into_iter()
        .find(|t| t.name == "PMU_SCAN").unwrap();
    let meta_template = hardware_groups().into_iter()
        .find(|t| t.name == "IO_3META").unwrap();
    let mut groups = vec![
        (pmu_template.name, ids, pmu_template.types),
        (meta_template.name.clone(), vec![2], meta_template.types.clone()),
    ];
    for output in outputs {
        let id = graph.len();
        graph.push(Box::new(nodes::Printer::new(output)));
        groups.push((meta_template.name.clone(), vec![id], meta_template.types.clone()));
    }
    (graph, groups, vec![token_out, token_in])
}

#[test]
fn passthrough_singleton_reference_loop_is_removed_before_packing() {
    let (graph, _, _) = fixture(1, true, true);
    let count = graph.len();
    let folded = crate::compiler::passes::rewrites::fold_static_token_loops::fold_static_token_loops(graph);
    assert_eq!(folded.len(), count - 1);
    assert!(!folded.iter().any(|n| n.as_any().is::<nodes::RepeatStatic>()),
        "a passthrough PMU cannot retire an external reference consumer");
    let buffer = folded.iter().find_map(|n| n.as_any().downcast_ref::<nodes::Bufferize>()).unwrap();
    assert!(buffer.passthrough);
    assert_eq!(buffer.self_loop_repeat, 0, "passthrough does not replay payloads");
    assert_eq!(buffer.token_requests, buffer.token_outputs);
}

#[test]
fn internal_pmu_loop_releases_ports_through_packing_and_codegen() {
    for (repeats, folded) in [(1, false), (3, false), (1, true), (3, true)] {
        let (graph, groups, tokens) = fixture(repeats, folded, false);
        assert!(port_assignment::group_fits_ports(&graph, &groups[0].1, &groups[0].2, 4));

        let ports = port_assignment::assign_ports(&graph, &groups, 4);
        for ch in &tokens {
            assert!(!ports.ch_to_port.contains_key(ch));
            assert!(!ports.ch_to_dst.contains_key(ch));
        }
        let layout = port_assignment::scan_layout(&graph, &groups[0].1, &[]).unwrap();
        let in_lane = &layout.local_inputs;
        let cfgs = collect_pmu_cfg_for_group(&graph, &groups[0].1, &layout.local_outputs, in_lane, 0);
        let PMUCfg::Bufferize { token_input_idx, token_output_idx, repeat_count, repeat_promotes, .. } =
            &cfgs[&graph[0].get_id()] else { panic!("expected Bufferize config") };
        assert_eq!((*token_input_idx, *token_output_idx), (DISABLED_PMU_TOKEN_PORT, DISABLED_PMU_TOKEN_PORT));
        assert_eq!(*repeat_count, repeats);
        assert!(*repeat_promotes);
        if folded {
            let meta = collect_meta_cfg_for_group(&graph, &groups[0].1, &layout.local_outputs, in_lane);
            assert!(!meta.contains_key(&graph[3].get_id()), "folded repeat must not be emitted twice");
        }

        // Exercise the actual BSV target emitter, including same-group loops.
        let dir = std::env::temp_dir().join(format!("hwsim-internal-pmu-{}-{repeats}-{folded}", std::process::id()));
        let mut codegen = ConvertPackedToDynamicBluespecPass::new(16, dir.to_string_lossy().into_owned());
        let placement = (0..groups.len()).map(|g| (g, (0, g))).collect();
        codegen.convert_to_bluespec(&graph, &groups, &placement);
        let bsv = std::fs::read_to_string(dir.join("PackedConfigs.bsv")).unwrap();
        assert!(bsv.contains("token_input_idx: 0 /* internal PMU token loop; no physical port */"));
        assert!(bsv.contains("token_output_idx: 0 /* internal PMU token loop; no physical port */"));
        let routes: serde_json::Value = serde_json::from_str(
            &std::fs::read_to_string(dir.join("bluesim_channel_map.json")).unwrap(),
        ).unwrap();
        for ch in &tokens {
            assert!(!routes.to_string().contains(&format!("{:?}", ch)), "internal token must have no mesh route");
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn annealing_keeps_supported_internal_pmu_credit_loops() {
    let (graph, _, tokens) = fixture(3, true, false);
    let result = annealer::pack(&graph, &crate::compiler::fabric::default_fabric(),
        &[], &annealer::PackingConfig::default()).unwrap();
    let pmu_group = result.groups.iter().find(|g| g.1.contains(&0)).unwrap();
    let internal = internal_pmu_token_channels(&graph, &pmu_group.1);
    assert!(tokens.iter().all(|ch| internal.contains(ch)),
        "the forward-pipeline constraint must preserve controller-folded feedback");
}

#[test]
fn external_pmu_feedback_still_consumes_ports() {
    // A transformed reference stream still needs its physical round trip.
    for (repeats, folded, passthrough) in [(0, true, false)] {
        let (mut graph, mut groups, _) = fixture(repeats, folded, passthrough);
        assert!(internal_pmu_token_channels(&graph, &groups[0].1).is_empty());
        assert!(!port_assignment::group_fits_ports(&graph, &groups[0].1, &groups[0].2, 4));
        // A fifth physical lane does not exist. Reduce data fanout to three:
        // the fourth lane must then remain available to the external token.
        graph[1].as_any_mut().downcast_mut::<nodes::Rotate>().unwrap().outputs.pop();
        graph.pop(); groups.pop();
        assert!(port_assignment::group_fits_ports(&graph, &groups[0].1, &groups[0].2, 4));
        let ports = port_assignment::assign_ports(&graph, &groups, 4);
        let b = graph[0].as_any().downcast_ref::<nodes::Bufferize>().unwrap();
        // PMU -> Repeat is a forward local lane. Repeat -> PMU is the
        // one feedback stream that must consume an external output/input.
        let layout = port_assignment::scan_layout(&graph, &groups[0].1, &[]).unwrap();
        assert!(layout.local_outputs.contains_key(&b.token_outputs[0]));
        assert!(ports.ch_to_port.contains_key(&b.token_requests[0]));
        assert!(ports.ch_to_dst.contains_key(&b.token_requests[0]));
        assert_eq!(layout.output_lanes.len(), 4);
    }
}

#[test]
fn repeat_in_another_group_is_not_internal() {
    let (mut graph, mut groups, tokens) = fixture(3, true, false);
    graph[1].as_any_mut().downcast_mut::<nodes::Rotate>().unwrap().outputs.pop();
    graph.pop(); groups.pop();
    let repeat_id = groups[0].1.pop().unwrap();
    let template = hardware_groups().into_iter().find(|t| t.name == "IO_3META").unwrap();
    groups.push((template.name, vec![repeat_id], template.types));
    assert!(internal_pmu_token_channels(&graph, &groups[0].1).is_empty());
    let ports = port_assignment::assign_ports(&graph, &groups, 4);
    for ch in tokens {
        assert!(ports.ch_to_port.contains_key(&ch));
        assert!(ports.ch_to_dst.contains_key(&ch));
    }
}

#[test]
fn passthrough_has_no_reference_feedback_ports_or_targets() {
    for repeats in [0, 3] {
        let (graph, groups, tokens) = fixture(repeats, false, true);
        let internal = internal_pmu_token_channels(&graph, &groups[0].1);
        assert!(tokens.iter().all(|ch| internal.contains(ch)));
        assert!(port_assignment::group_fits_ports(&graph, &groups[0].1, &groups[0].2, 4));
        let ports = port_assignment::assign_ports(&graph, &groups, 4);
        for ch in &tokens {
            assert!(!ports.ch_to_port.contains_key(ch));
            assert!(!ports.ch_to_dst.contains_key(ch));
        }
        let layout = port_assignment::scan_layout(&graph, &groups[0].1, &[]).unwrap();
        let in_lane = &layout.local_inputs;
        let cfgs = collect_pmu_cfg_for_group(&graph, &groups[0].1, &layout.local_outputs, in_lane, 0);
        let PMUCfg::Bufferize { token_input_idx, token_output_idx, passthrough, .. } =
            &cfgs[&graph[0].get_id()] else { panic!("expected Bufferize") };
        assert!(*passthrough);
        assert_eq!((*token_input_idx,*token_output_idx),(DISABLED_PMU_TOKEN_PORT,DISABLED_PMU_TOKEN_PORT));
        let dir=std::env::temp_dir().join(format!("hwsim-passthrough-no-ref-{}-{repeats}",std::process::id()));
        let mut codegen=ConvertPackedToDynamicBluespecPass::new(16,dir.to_string_lossy().into_owned());
        let placement=(0..groups.len()).map(|g|(g,(0,g))).collect();
        codegen.convert_to_bluespec(&graph,&groups,&placement);
        let routes=std::fs::read_to_string(dir.join("bluesim_channel_map.json")).unwrap();
        for ch in &tokens { assert!(!routes.contains(&format!("{:?}",ch))); }
        let bsv=std::fs::read_to_string(dir.join("PackedConfigs.bsv")).unwrap();
        assert!(bsv.contains("token_output_idx: 0 /* internal PMU token loop; no physical port */"));
        std::fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
#[should_panic(expected="passthrough PMU cannot expose a reference stream")]
fn passthrough_rejects_observed_reference_output() {
    let (mut graph,groups,tokens)=fixture(0,false,true);
    graph.push(Box::new(nodes::Printer::new(tokens[0])));
    internal_pmu_token_channels(&graph,&groups[0].1);
}

#[test]
fn passthrough_without_token_ports_is_accepted_and_disables_token_ports() {
    let (mut graph, groups, _) = fixture(0, false, true);
    let pmu = graph[0].as_any_mut().downcast_mut::<nodes::Bufferize>().unwrap();
    pmu.token_outputs.clear();
    pmu.token_requests.clear();

    assert!(internal_pmu_token_channels(&graph, &groups[0].1).is_empty());
    let ports = port_assignment::assign_ports(&graph, &groups, 4);
    let in_lane = ports.ch_to_dst.iter().map(|(&ch, &(_, lane))| (ch, lane)).collect();
    let cfgs = collect_pmu_cfg_for_group(&graph, &groups[0].1, &ports.ch_to_port, &in_lane, 0);
    let PMUCfg::Bufferize {
        passthrough,
        token_input_idx,
        token_output_idx,
        ..
    } = &cfgs[&graph[0].get_id()]
    else {
        panic!("expected PMU");
    };
    assert!(*passthrough);
    assert_eq!(
        (*token_input_idx, *token_output_idx),
        (DISABLED_PMU_TOKEN_PORT, DISABLED_PMU_TOKEN_PORT)
    );
}

#[test]
fn direct_identity_ref_loop_uses_internal_nonpromoting_replay() {
    for accum in [None, Some(4)] {
        let (mut graph, groups, tokens) = fixture(0, false, false);
        let pmu=graph[0].as_any_mut().downcast_mut::<nodes::Bufferize>().unwrap();
        pmu.storage_limit=Some(5);
        pmu.accum_rank=accum;
        pmu.accum_reduces_t_st_level=accum.is_some();
        pmu.token_promotes_t_st_level=true;
        let internal=internal_pmu_token_channels(&graph,&groups[0].1);
        assert!(tokens.iter().all(|ch|internal.contains(ch)));
        assert!(port_assignment::group_fits_ports(&graph,&groups[0].1,&groups[0].2,4));
        let ports=port_assignment::assign_ports(&graph,&groups,4);
        let in_lane=ports.ch_to_dst.iter().map(|(&ch,&(_,lane))|(ch,lane)).collect();
        let cfgs=collect_pmu_cfg_for_group(&graph,&groups[0].1,&ports.ch_to_port,&in_lane,0);
        let PMUCfg::Bufferize {repeat_count,repeat_promotes,storage_limit,accum_rank,
            accum_reduces_t_st_level,token_promotes_t_st_level,token_input_idx,token_output_idx,..}=
            &cfgs[&graph[0].get_id()] else {panic!("expected PMU")};
        assert_eq!((*repeat_count,*repeat_promotes),(1,false));
        assert_eq!(*storage_limit,5);
        assert_eq!(*accum_rank,accum.map(u32::from));
        assert_eq!(*accum_reduces_t_st_level,accum.is_some());
        assert!(*token_promotes_t_st_level);
        assert_eq!((*token_input_idx,*token_output_idx),(DISABLED_PMU_TOKEN_PORT,DISABLED_PMU_TOKEN_PORT));
        assert_eq!(graph[0].as_any().downcast_ref::<nodes::Bufferize>().unwrap().self_loop_repeat,0,
            "logical DFSIM stream must not gain a singleton axis");
        let dir=std::env::temp_dir().join(format!("hwsim-identity-ref-{}-{accum:?}",std::process::id()));
        let mut codegen=ConvertPackedToDynamicBluespecPass::new(16,dir.to_string_lossy().into_owned());
        let placement=(0..groups.len()).map(|g|(g,(0,g))).collect();
        codegen.convert_to_bluespec(&graph,&groups,&placement);
        let bsv=std::fs::read_to_string(dir.join("PackedConfigs.bsv")).unwrap();
        assert!(bsv.contains("RepeatConfig { count: 1, rank: 1, promotes: False }"));
        let routes=std::fs::read_to_string(dir.join("bluesim_channel_map.json")).unwrap();
        for ch in tokens {assert!(!routes.contains(&format!("{:?}",ch)));}
        std::fs::remove_dir_all(dir).unwrap();
    }
}

#[test]
fn observed_direct_reference_loop_is_not_internal() {
    for count in [0,1,3] {
        let (mut graph,groups,tokens)=fixture(count,false,false);
        graph.push(Box::new(nodes::Printer::new(tokens[0])));
        assert!(internal_pmu_token_channels(&graph,&groups[0].1).is_empty());
    }
}

#[test]
fn chiplet_io_has_a_pmu_before_metadata_and_codegen_emits_it() {
    let (graph, _, _) = fixture(1, false, false);
    let template = hardware_groups_for_chiplets(true).remove(0);
    assert_eq!(template.name, "IO_3META_PMU");
    assert_eq!(template.types, vec![NodeType::IO, NodeType::PMU, NodeType::Meta, NodeType::Meta, NodeType::Meta]);
    assert_eq!(hardware_groups_for_chiplets(false)[0].name, "IO_3META");
    // AddressReader -> PMU: metadata stages are bypassed. The token loop
    // stays local; neither its reference nor its credit consumes a mesh lane.
    let groups = vec![(template.name, vec![2, 0], template.types)];
    let mut graph = graph;
    // Remove the fanout consumer: this fixture tests the IO group's output.
    graph.remove(1);
    let groups = vec![(groups[0].0.clone(), vec![1, 0], groups[0].2.clone())];
    assert!(port_assignment::group_fits_ports(&graph, &groups[0].1, &groups[0].2, 4));
    let dir = std::env::temp_dir().join(format!("hwsim-chiplet-io-pmu-{}", std::process::id()));
    let mut codegen = ConvertPackedToDynamicBluespecPass::new(16, dir.to_string_lossy().into_owned());
    codegen.convert_to_bluespec(&graph, &groups, &[(0, (0, 1))].into_iter().collect());
    let bsv = std::fs::read_to_string(dir.join("PackedConfigs.bsv")).unwrap();
    assert!(bsv.contains("ReconfigurableIO_3META_PMU_Config"));
    assert!(bsv.contains("pmu1: tagged Valid"));
    assert!(bsv.contains("compute_type: ComputeType_IO"));
    std::fs::remove_dir_all(dir).unwrap();
}
