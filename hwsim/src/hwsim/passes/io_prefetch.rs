//! Bounded read-ahead in the otherwise unused PMU of a chiplet IO group.
//!
//! Insert after packing so the storage is guaranteed to be in the IO tile,
//! after its metadata stages. No extra physical group or network connection
//! is needed. A direct identity reference loop preserves the stream's ranks.
//! Storage is returned by replay retirement, never just by token acceptance.
use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;
use crate::hwsim::graph::{nodes::{self, AddressReader, Bufferize, Node}, tile::SymTileDim};
use crate::simple_step_perf_parser::{NodeVec, PackedGroups};

pub fn insert(nodes: &mut NodeVec, groups: &mut PackedGroups, tile_budget: usize) -> Vec<serde_json::Value> {
    insert_with_context_budgets(nodes, groups, tile_budget, &HashMap::new())
}

/// Per-phase budgets keep attention block read-ahead small while large weight
/// readers in other phases can still use their original prefetch allocation.
pub fn insert_with_context_budgets(nodes: &mut NodeVec, groups: &mut PackedGroups,
    tile_budget: usize, context_budgets: &HashMap<usize, usize>) -> Vec<serde_json::Value> {
    assert!((1..=512).contains(&tile_budget), "IO prefetch budget must be 1..512 physical tiles");
    assert!(context_budgets.values().all(|v| (1..=512).contains(v)), "context IO prefetch budget must be 1..512 physical tiles");
    let mut report = Vec::new();
    for (gid, group) in groups.iter_mut().enumerate() {
        if group.0 != "IO_3META_PMU" || group.1.iter().any(|&i| nodes[i].as_any().is::<Bufferize>()) { continue; }
        let readers: Vec<_> = group.1.iter().copied().filter(|&i|
            nodes[i].as_any().is::<AddressReader>() ||
            nodes[i].as_any().downcast_ref::<nodes::AddressReaderRef>()
                .is_some_and(|r| r.bsv_random_base_byte.is_some())).collect();
        if readers.len() != 1 { continue; }
        let reader_index = readers[0];
        let tile_budget = nodes[reader_index].get_meta().context
            .and_then(|c| context_budgets.get(&c)).copied().unwrap_or(tile_budget);
        let (reader_id, file_id, shape) = if let Some(reader) = nodes[reader_index].as_any().downcast_ref::<AddressReader>() {
            (reader.id, reader.file_path_id, Some(&reader.out_shape_tiled))
        } else {
            let reader = nodes[reader_index].as_any().downcast_ref::<nodes::AddressReaderRef>().unwrap();
            // Dynamic expert choice, fixed output geometry. The trigger-reader
            // descriptor uses a sentinel shape; use the inferred stream shape.
            (reader.id, reader.file_path_id, reader.meta.out_shape.as_ref())
        };
        let Some(shape) = shape else { continue; };
        let triggered = nodes[reader_index].as_any().is::<nodes::AddressReaderRef>();
        let Some(shape): Option<Vec<usize>> = shape.iter().map(|d| match d {
            SymTileDim::Static(n) if *n > 0 => Some(*n),
            // Legacy random-read timing uses zero for the outer trigger axis.
            // Bound read-ahead using one fixed block, independent of how many
            // expert indices will arrive. No dynamic row extent is inferred.
            SymTileDim::Static(0) if triggered => Some(1), _ => None,
        }).collect() else { continue; };
        let Some(total) = shape.iter().try_fold(1usize, |a,b| a.checked_mul(*b)) else { continue; };
        if total < 128 { continue; }
        let inputs: HashSet<_> = group.1.iter().flat_map(|&i| nodes[i].get_inputs()).collect();
        let exits: Vec<_> = group.1.iter().flat_map(|&i| nodes[i].get_outputs().into_iter().map(move |ch| (i,ch)))
            .filter(|(_,ch)| !inputs.contains(ch)).collect();
        // Fanouts would need several independent stored streams. Leave those
        // unchanged instead of silently buffering only one branch.
        if exits.len() != 1 { continue; }
        let (producer, output) = exits[0];
        let meta = nodes[producer].get_meta().clone();
        let Some(last) = meta.out_shape.as_ref().and_then(|s| s.last()) else { continue; };
        let SymTileDim::Static(chunk_tiles) = last else { continue; };
        let chunk_tiles = *chunk_tiles;
        if chunk_tiles == 0 || chunk_tiles > tile_budget { continue; }
        // Cap references too, leaving room in the 64-entry compact queue.
        // At most one extra filling/transport reservation is permitted by
        // the native PMU; the half-SRAM budget leaves room for that and pages.
        let slots = (tile_budget / chunk_tiles).min(32) as u32;
        let data = ChannelID::new();
        let token = ChannelID::new();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let mut buffer = Bufferize::new_inlined_streamify_with_tile_size(
            vec![data], vec![token], vec![token], vec![output],
            1, vec![], false, None, nodes::next_id(), tile);
        buffer.meta = meta;
        buffer.storage_limit = Some(slots);
        buffer.size_hint = Some(chunk_tiles.try_into().expect("bounded IO row"));
        // Do not set self_loop_repeat: codegen's identity-loop encoding uses
        // repeat_count=1, promotes=False, preserving physical and logical Ends.
        assert!(nodes[producer].rewrite_target(output, vec![data]));
        let index = nodes.len();
        nodes.push(Box::new(buffer));
        group.1.push(index);
        assert!(crate::hwsim::passes::port_assignment::group_fits_ports(nodes, &group.1, &group.2, 4),
            "IO prefetch changed physical port requirements for group {gid}");
        report.push(serde_json::json!({"group":gid,"reader_id":reader_id,"file_path_id":file_id,
            "buffer_id":nodes[index].get_id(),"context":nodes[index].get_meta().context,
            "tile_budget":tile_budget,"chunk_tiles":chunk_tiles,"storage_limit":slots,"prefetch_tiles":chunk_tiles*slots as usize,
            "backend":"regular PMU","internal_identity_replay":true}));
    }
    report
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hwsim::passes::{packed_packing::hardware_groups_for_chiplets, codegen_config::{collect_pmu_cfg_for_group, PMUCfg, DISABLED_PMU_TOKEN_PORT}, port_assignment};
    fn fixture() -> (NodeVec, PackedGroups) {
        let ch=ChannelID::new();
        let mut reader=AddressReader::new_with_tile_size(ch, 0,
            [SymTileDim::Static(16),SymTileDim::Static(16)],
            vec![SymTileDim::Static(4),SymTileDim::Static(180)],
            vec![SymTileDim::Static(180),SymTileDim::Static(1)],
            vec![SymTileDim::Static(4),SymTileDim::Static(180)],false,
            crate::hwsim::scalar::Scalar::FP32(0.0));
        reader.meta.out_shape=Some(reader.out_shape_tiled.clone());
        reader.meta.context=Some(20);
        let template=hardware_groups_for_chiplets(true).remove(0);
        (vec![Box::new(reader),Box::new(nodes::Printer::new(ch))],
         vec![(template.name.clone(),vec![0],template.types.clone()),(template.name,vec![1],template.types)])
    }
    #[test]
    fn bounds_read_ahead_and_keeps_replay_internal() {
        let (mut nodes,mut groups)=fixture();
        let old_output=nodes[0].get_outputs()[0];
        let report=insert(&mut nodes,&mut groups,512);
        assert_eq!(report.len(),1);
        assert_eq!(report[0]["storage_limit"],2);
        assert_eq!(report[0]["prefetch_tiles"],360);
        assert_eq!(nodes[1].get_inputs(),vec![old_output]);
        let b=nodes[2].as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(b.meta.context,Some(20));
        assert_eq!(b.token_outputs,b.token_requests);
        let ports=port_assignment::assign_ports(&nodes,&groups,4);
        let inputs=ports.ch_to_dst.iter().map(|(&ch,&(_,lane))|(ch,lane)).collect();
        let configs=collect_pmu_cfg_for_group(&nodes,&groups[0].1,&ports.ch_to_port,&inputs,0);
        let PMUCfg::Bufferize {repeat_count,repeat_promotes,storage_limit,token_input_idx,token_output_idx,..}=&configs[&b.id] else {panic!("expected buffer")};
        assert_eq!((*repeat_count,*repeat_promotes,*storage_limit),(1,false,2));
        assert_eq!((*token_input_idx,*token_output_idx),(DISABLED_PMU_TOKEN_PORT,DISABLED_PMU_TOKEN_PORT));
        assert!(insert(&mut nodes,&mut groups,512).is_empty());
    }
    #[test]
    fn attention_context_uses_a_small_budget_without_changing_other_phases() {
        let (mut nodes, mut groups) = fixture();
        let reader = nodes[0].as_any_mut().downcast_mut::<AddressReader>().unwrap();
        reader.out_shape_tiled = vec![SymTileDim::Static(1024), SymTileDim::Static(4)];
        reader.meta.out_shape = Some(reader.out_shape_tiled.clone());
        let overrides = HashMap::from([(20, 8)]);
        let report = insert_with_context_budgets(&mut nodes, &mut groups, 512, &overrides);
        assert_eq!(report[0]["prefetch_tiles"], 8);
        assert_eq!(report[0]["storage_limit"], 2);
        let (mut nodes, mut groups) = fixture();
        let report = insert_with_context_budgets(&mut nodes, &mut groups, 512, &HashMap::from([(2, 8)]));
        assert_eq!(report[0]["prefetch_tiles"], 360);
    }

    #[test]
    fn triggered_expert_blocks_use_fixed_geometry() {
        let (mut nodes,mut groups)=fixture();
        let output=nodes[0].get_outputs()[0];
        let tile=[SymTileDim::Static(16),SymTileDim::Static(16)];
        let shape=vec![SymTileDim::Static(0),SymTileDim::Static(3),SymTileDim::Static(180)];
        let mut reader=nodes::AddressReaderRef::new_with_tile_size(ChannelID::new(),output,0,
            tile,false,shape.clone(),shape.clone(),shape.clone(),0,crate::hwsim::scalar::Scalar::FP32(0.0));
        reader.bsv_random_base_byte=Some(0);
        reader.meta.out_shape=Some(shape);
        nodes[0]=Box::new(reader);
        let report=insert(&mut nodes,&mut groups,512);
        assert_eq!(report.len(),1);
        assert_eq!(report[0]["prefetch_tiles"],360);
    }
    #[test]
    fn too_large_rows_are_not_silently_spilled() {
        let (mut nodes,mut groups)=fixture();
        assert!(insert(&mut nodes,&mut groups,128).is_empty());
        assert_eq!(nodes.len(),2);
    }
}
