//! Export pre-pack graph nodes as independent real BSV operators. No placement.
use super::{address_stream, bsv::*, config::*};
use crate::compiler::graph::nodes::{self, Node};
use serde_json::json;
use std::{collections::HashMap, path::Path};

pub fn export(
    graph: &[Box<dyn Node>],
    directory: &Path,
    physical_tile: usize,
) -> Result<(), String> {
    let nodes = graph.to_vec();
    let mut encoder = String::from("package OperatorConfigs;\nimport Configs::*; import Parameters::*; import Types::*; import Vector::*; import List::*;\n");
    emit_vec_from_list_pad_helper(&mut encoder);
    let mut rules = String::new();
    let mut records = Vec::new();
    let mut producers = HashMap::new();
    let mut consumers = HashMap::new();
    let mut files = Vec::new();
    let channel = |ch: &dam::channel::ChannelID| {
        crate::compiler::df::operators::trace::dam_channel_index(*ch) as usize
    };
    for (index, node) in nodes.iter().enumerate() {
        let mut metadata_io = false;
        let id = node.get_id();
        let mut ins = node.get_inputs();
        let mut outs = node.get_outputs();
        if ins.len() > 4 || outs.len() > 4 {
            return Err(format!(
                "operator node {id} exceeds four ports; no software fallback"
            ));
        }
        let input_map = ins
            .iter()
            .enumerate()
            .map(|(i, &ch)| (ch, i as u32))
            .collect();
        let output_map = outs
            .iter()
            .enumerate()
            .map(|(i, &ch)| (ch, i as u32))
            .collect();
        let destination_map = ins
            .iter()
            .enumerate()
            .map(|(i, &ch)| (ch, (0, i as u32)))
            .collect();
        let ids = [index];
        let mut input_ports: Vec<Option<usize>> = ins.iter().map(|c| Some(channel(c))).collect();
        let mut output_ports: Vec<Option<usize>> = outs.iter().map(|c| Some(channel(c))).collect();
        let is_unmasked_retile_streamify = node
            .as_any()
            .downcast_ref::<nodes::RetileStreamify>()
            .is_some_and(|rs| rs.filter_mask.is_none())
            || node
                .as_any()
                .downcast_ref::<nodes::TiledRetileStreamify>()
                .is_some_and(|rs| rs.filter_mask.is_none());
        let (kind, ty, expression) = if let Some(b) =
            node.as_any().downcast_ref::<nodes::Bufferize>()
        {
            if b.token_requests.len() != 1
                || b.token_outputs.len() != 1
                || ins.len() != 2
                || outs.len() != 2
            {
                return Err(format!(
                    "Bufferize node {id} requires one data and one token port in each direction"
                ));
            }
            let configs = collect_pmu_cfg_for_group(&nodes, &ids, &output_map, &input_map, 0);
            let cfg = configs
                .get(&id)
                .ok_or_else(|| format!("No PMU config for node {id}"))?;
            if matches!(cfg, PMUCfg::RetileTranspose { .. })
                || matches!(cfg, PMUCfg::Bufferize { repeat_count, .. } if *repeat_count > 0)
            {
                input_ports[1] = None;
                output_ports[0] = None;
                ins.retain(|c| *c != b.token_requests[0]);
                outs.retain(|c| *c != b.token_outputs[0]);
            }
            (
                "Bufferize",
                "ReconfigurableMemoryUnitConfig",
                emit_pmu_union(cfg),
            )
        } else if node.as_any().is::<nodes::Shuffle>()
            || node.as_any().is::<nodes::AccumRetile>()
            || node.as_any().is::<nodes::RetileReblock>()
            || node.as_any().is::<nodes::RetileUnblock>()
            || is_unmasked_retile_streamify
        {
            let configs = collect_pmu_cfg_for_group(&nodes, &ids, &output_map, &input_map, 0);
            let cfg = configs
                .get(&id)
                .ok_or_else(|| format!("No PMU config for node {id}"))?;
            (
                "Bufferize",
                "ReconfigurableMemoryUnitConfig",
                emit_pmu_union(cfg),
            )
        } else if node.as_any().is::<nodes::AddressReader>()
            || node.as_any().is::<nodes::AddressReaderRef>()
            || node.as_any().is::<nodes::RandomAddressReader>()
            || node.as_any().is::<nodes::AddressWriter>()
            || node.as_any().is::<nodes::RandomAddressWriter>()
            || node.as_any().is::<nodes::IndexedRangeReader>()
            || node.as_any().is::<nodes::IndexedRangeWriter>()
            || node.as_any().is::<nodes::SelectGen>()
            || node.as_any().is::<nodes::Literal>()
        {
            let configs = address_stream::collect(
                &nodes,
                &ids,
                &output_map,
                &input_map,
                &destination_map,
                0,
                physical_tile,
            );
            let cfg = configs
                .get(&id)
                .ok_or_else(|| format!("No IO config for node {id}"))?;
            if let address_stream::BsvIo::Stream(c) = cfg {
                metadata_io = c.scalar_metadata;
                if c.file < 0 {
                    return Err(format!("IO node {id} has no real input/output file"));
                }
                let tile = node
                    .get_tile_size()
                    .ok_or_else(|| format!("IO node {id} lacks tile size"))?;
                let dims: Vec<_> = tile
                    .iter()
                    .map(|d| match d {
                        crate::compiler::graph::tile::SymTileDim::Static(n) => *n,
                        _ => 0,
                    })
                    .collect();
                if dims.contains(&0) {
                    return Err(format!("IO node {id} has dynamic physical tile dimensions"));
                }
                let tensor_grid = if let Some(ar) =
                    node.as_any().downcast_ref::<nodes::AddressReader>()
                {
                    Some(&ar.tensor_shape_tiled)
                } else if let Some(ar) = node.as_any().downcast_ref::<nodes::AddressReaderRef>() {
                    Some(&ar.tensor_shape_tiled)
                } else {
                    None
                };
                let tensor_grid: Option<Vec<usize>> = tensor_grid.map(|shape| {
                    shape
                        .iter()
                        .map(|d| match d {
                            crate::compiler::graph::tile::SymTileDim::Static(n) => *n,
                            _ => 0,
                        })
                        .collect()
                });
                let is_write = node.as_any().is::<nodes::AddressWriter>()
                    || node.as_any().is::<nodes::RandomAddressWriter>()
                    || node.as_any().is::<nodes::IndexedRangeWriter>();
                files.push(json!({"tensor_grid":tensor_grid,"id":c.file,"write":is_write,"tile_shape":dims,"metadata":c.scalar_metadata}));
            }
            if node.as_any().is::<nodes::AddressWriter>() {
                if ins.len() != 1 {
                    return Err(format!(
                        "AddressWriter node {id} has unsupported control ports"
                    ));
                }
                input_ports = vec![None, None, Some(channel(&ins[0]))];
            } else if node.as_any().is::<nodes::RandomAddressWriter>() {
                if ins.len() != 2 {
                    return Err(format!(
                        "RandomAddressWriter node {id} requires [addr, data] inputs"
                    ));
                }
                input_ports = vec![Some(channel(&ins[0])), None, Some(channel(&ins[1]))];
            }
            (
                if matches!(cfg, address_stream::BsvIo::Literal { .. }) {
                    "Literal"
                } else {
                    "AddressStream"
                },
                "ReconfigurableIOUnitConfig",
                emit_io_union(cfg).0,
            )
        } else if node.as_any().is::<nodes::Printer>() {
            (
                "Printer",
                "ReconfigurableMetaUnitConfig",
                "tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 0 })".into(),
            )
        } else if node.as_any().is::<nodes::Map>()
            || node.as_any().is::<nodes::Accum>()
            || node.as_any().is::<nodes::AccumLogicalTile>()
            || node.as_any().is::<nodes::RetileStreamify>()
            || node.as_any().is::<nodes::TiledRetileStreamify>()
            || node.as_any().is::<nodes::RowWiseAppend>()
            || node.as_any().is::<nodes::ColWiseAppend>()
        {
            let mut configs = collect_compute_cfg_for_group(&nodes, &ids, &output_map, &input_map);
            if let Some(map) = node.as_any().downcast_ref::<nodes::Map>() {
                if map.func.operations.len() != 1 {
                    return Err(format!(
                        "Map node {id} needs exactly one hardware operation"
                    ));
                }
                if map_is_matmul(map) {
                    configs.insert(
                        id,
                        ComputeCfg::BinaryMap {
                            opc_tok: "MUL_BF16".into(),
                            input_idx: [0, 1],
                            output_idx: 0,
                            tokens_from_input_1: map.st_from_input == Some(1),
                            skip_stop_token_check: map.st_from_input.is_some(),
                        },
                    );
                }
            }
            let cfg = configs
                .get(&id)
                .ok_or_else(|| format!("Unsupported compute node {id}: {node:?}"))?;
            let kind = match cfg {
                ComputeCfg::UnaryMap { .. } => "UnaryMap",
                ComputeCfg::BinaryMap { .. } => {
                    if node
                        .as_any()
                        .downcast_ref::<nodes::Map>()
                        .is_some_and(map_is_matmul)
                    {
                        "Matmul"
                    } else {
                        "BinaryMap"
                    }
                }
                ComputeCfg::Accum { .. } => "Accum",
                ComputeCfg::AccumRetile { .. } => "AccumRetile",
                ComputeCfg::RowWiseAppend { .. } => "RowWiseAppend",
                ComputeCfg::ColWiseAppend { .. } => "ColWiseAppend",
                ComputeCfg::RetileStreamify { .. } => "RetileStreamify",
                ComputeCfg::AccumLogicalTile { .. } => "AccumLogicalTile",
                ComputeCfg::TopK { .. } => "UnaryMap",
            };
            let input = |i: i32| ins.get(i as usize).map(&channel);
            let output = |i: i32| outs.get(i as usize).map(&channel);
            match cfg {
                ComputeCfg::RowWiseAppend {
                    tensor_idx,
                    vector_idx,
                    index_idx,
                    ..
                }
                | ComputeCfg::ColWiseAppend {
                    tensor_idx,
                    vector_idx,
                    index_idx,
                    ..
                } => input_ports = vec![input(*tensor_idx), input(*vector_idx), input(*index_idx)],
                ComputeCfg::AccumLogicalTile {
                    input_idx,
                    partial_input_idx,
                    output_idx,
                    partial_output_idx,
                    ..
                } => {
                    input_ports = vec![input(*input_idx), input(*partial_input_idx)];
                    output_ports = vec![output(*output_idx), output(*partial_output_idx)];
                }
                _ => {}
            }
            (
                kind,
                "ReconfigurableComputeUnitConfig",
                emit_compute_union(cfg),
            )
        } else {
            if let Some(f) = node.as_any().downcast_ref::<nodes::Flatten>() {
                if f.ranks.len() != 1 {
                    return Err(format!("Flatten node {id} has multiple ranks; unsupported"));
                }
            }
            let configs = collect_meta_cfg_for_group(&nodes, &ids, &output_map, &input_map);
            let cfg = configs.get(&id).ok_or_else(|| {
                format!("Unsupported operator node {id}: {node:?}; no software fallback")
            })?;
            let kind=match cfg {
                MetaCfg::Flatten{..}=>"Flatten", MetaCfg::Promote{..}=>"Promote",
                MetaCfg::Broadcast{..}=>"Broadcast", MetaCfg::RepeatStatic{..}=>"RepeatStatic",
                MetaCfg::TiledReshape{..}=>"TiledReshape", MetaCfg::StepParallelize{..}=>"StepParallelize",
                MetaCfg::RepeatRefMeta{..}=>"RepeatRef", MetaCfg::ExpandRefMeta{..}=>"ExpandRef",
                MetaCfg::FilterLastTile{..}=>"FilterLastTile",
                MetaCfg::Partition{..}=>"Partition", MetaCfg::Reassemble{..}=>"Reassemble",
                MetaCfg::EagerMerge{..}=>"EagerMerge", MetaCfg::SelectMeta{..}=>"Select",
                MetaCfg::Counter{..} | MetaCfg::FlatMapCounter{..}=>"Counter",
                MetaCfg::FilterMeta{scan_predicate:Some(_),..}=>"Filter",
                MetaCfg::TakeLastMeta{..}=>"TakeLast", MetaCfg::RotateMeta{..}=>"Rotate",
                MetaCfg::PromoteOuterMeta{..}=>"PromoteOuter", MetaCfg::ReshapeMeta{..}=>"Reshape",
                MetaCfg::ParallelizeMeta{..}=>"Parallelize", MetaCfg::ParallelHelperMeta{..}=>"ParallelHelper",
                MetaCfg::ParallelSyncMeta{..}=>"ParallelSync", MetaCfg::DeparallelizeMeta{..}=>"Deparallelize",
                MetaCfg::StepDeparallelize{..}=>"StepDeparallelize",
                _=>return Err(format!("Unsupported hardware meta operator at node {id}: {cfg:?}; no software fallback")),
            };
            (kind, "ReconfigurableMetaUnitConfig", emit_meta_union(cfg).0)
        };
        for (port, ch) in input_ports.iter().enumerate() {
            if let Some(ch) = ch {
                if consumers.insert(*ch, (index, port)).is_some() {
                    return Err(format!(
                        "channel {ch} has multiple consumers; insert a hardware Broadcast"
                    ));
                }
            }
        }
        for (port, ch) in output_ports.iter().enumerate() {
            if let Some(ch) = ch {
                if producers.insert(*ch, (index, port)).is_some() {
                    return Err(format!("channel {ch} has multiple producers"));
                }
            }
        }
        rules.push_str(&format!("  Maybe#({ty}) cfg_{index} = {expression};\n  Bit#(16384) bits_{index} = zeroExtend(pack(cfg_{index}));\n  $display(\"OPCONFIG {index} %h\", bits_{index});\n"));
        records.push(json!({"id":id,"kind":kind,"inputs":input_ports,"outputs":output_ports,"metadata_io":metadata_io}));
    }
    let mut links = Vec::new();
    let mut channel_ids: Vec<_> = consumers.keys().copied().collect();
    channel_ids.sort_unstable();
    for ch in channel_ids {
        let (dst, dp) = consumers[&ch];
        let &(src, sp) = producers.get(&ch).ok_or_else(|| {
            format!(
                "channel {ch} at node {} has no producer; refusing synthetic input",
                records[dst]["id"]
            )
        })?;
        links.push(
            json!({"channel":ch,"source":src,"source_port":sp,"target":dst,"target_port":dp}),
        );
    }
    encoder.push_str("(* synthesize *) module mkOperatorConfigs(Empty);\nrule emit;\n");
    encoder.push_str(&rules);
    encoder.push_str("$finish(0);\nendrule\nendmodule\nendpackage\n");
    std::fs::create_dir_all(directory).map_err(|e| e.to_string())?;
    std::fs::write(directory.join("OperatorConfigs.bsv"), encoder).map_err(|e| e.to_string())?;
    std::fs::write(
        directory.join("graph.json"),
        serde_json::to_string_pretty(
            &json!({"schema_version":1,"nodes":records,"links":links,"files":files}),
        )
        .unwrap(),
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}
