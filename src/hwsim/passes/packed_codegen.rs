// packed_codegen.rs
// Runs AFTER templates exist.
// Emits ONLY: ./PackedConfigs.bsv
// Assumes:    ./templates/Reconfigurable_*.bsv and Reconfigurable_Any.bsv exist.

use std::path::Path;
use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::hwsim::graph::function::TypelessFunction;
use crate::hwsim::{
    graph::tile::{to_usize_vec, SymTileDim},
    graph::{nodes, nodes::Node},
    passes::nodetype::NodeType,
    passes::port_assignment,
};

const MAX_PORTS: u32 = 4;

// -------------------- Meta CFG --------------------
#[derive(Clone, Debug)]
pub enum MetaCfg {
    AccumRetile { rank: u32, input_idx: i32, output_idx: i32 },
    Broadcast   { input_idx: i32, output_idx: Vec<Option<u32>> },
    Flatten     { input_idx: i32, output_idx: i32, rank: u32 },
    Partition   { input_idx: u32, sel_idx: u32, output_idx: Vec<Option<u32>>, hold_rank: u32, min_sel_idx: i32 },
    Promote     { input_idx: i32, output_idx: i32, rank: u32 },
    Reassemble  { input_idx: Vec<Option<u32>>, output_idx: u32, num_inputs: u32,
                  sel_fifo_idx: u32, idx_lo: u32, idx_hi: u32, partition_indices: Vec<i32> },
    /// Matches hardware `EagerMerge2`: 2 data inputs, optional selector inputs,
    /// merged data output + selector output, merge rank, per-port input offsets.
    EagerMerge {
        data_inputs: Vec<Option<u32>>,
        selector_inputs: Vec<Option<u32>>,
        output_idx: u32,
        selector_output_idx: Option<u32>,
        merge_rank: u32,
        input_offsets: [u8; 2],
    },
    RepeatStatic{ input_idx: i32, output_idx: i32, num_repeats: i32 },
    TiledReshape{ chunk_size: i32, num_cols: i32, num_rows: i32, pad_value: Option<i64>, input_idx: i32, output_idx: i32 },
    RetileStreamify{ filter_mask: bool, split_row: bool, input_idx: i32, output_idx: i32 },
    FlatMapCounter{ input_idx: i32, output_idx: i32 },
    Concatenate { input_idx: Vec<Option<u32>>, output_idx: i32, rank: u32 },
    Enumerate   { input_idx: Vec<Option<u32>>, output_idx: Vec<Option<u32>>, rank: u32 },
    ExpandRefMeta { input_idx: i32, ref_idx: i32, output_idx: i32, expand_rank: u32 },
    FlatMapMeta { input_idx: Vec<Option<u32>>, output_idx: Vec<Option<u32>>, rank: u32 },
    FilterMeta  { input_idx: Vec<Option<u32>>, output_idx: i32 },
    RotateMeta  { input_idx: i32, output_idx: Vec<Option<u32>>, reset_rank: Option<u32> },
    StreamifyMeta { input_idx: i32, output_idx: i32 },
    ParallelizeMeta { input_idx: i32, output_idx: Vec<Option<u32>>, par_factor: u32, grid_rows: u32, grid_cols: u32 },
    PromoteOuterMeta { input_idx: [i32; 2], output_idx: i32 },
    /// Same port wiring as [`MetaCfg::PromoteOuterMeta`]; no Bluespec `Tag_*` yet — emit panics.
    InlineOuterEndMeta { input_idx: [i32; 2], output_idx: i32 },
    ReshapeMeta { input_idx: i32, output_idx: i32 },
    RepeatDynamic { input_idx: i32, count_idx: i32, output_idx: i32 },
    RepeatRefMeta { input_data: i32, input_ref: i32, output_idx: i32, rank: u32 },
    ParallelHelperMeta { input_idx: i32, output_idx: [i32; 2] },
    ParallelSyncMeta { input_idx: [i32; 2], output_idx: [i32; 2] },
    DeparallelizeMeta { input_idx: Vec<i32>, output_idx: i32 },
    ThresholdMeta { input_idx: i32, data_output_idx: i32, pred_output_idx: i32, rank: u32, threshold: u32 },
    // These are for debugging in hardware, don't exist in STEP
    Counter{ input_idx: Option<i32>, output_idx: i32, max: u32 }, 
    Printer{ input_idx: i32 },
}

/// True if `rs` is the RepeatStatic that closes some Bufferize's PMU token loop
/// (`token_out → repeat → token_request`) within the same packed group.
///
/// Such a RepeatStatic is folded into the Bufferize's internal `repeat_cfg`
/// (see [`token_loop_repeat_static_count`]), so it must NOT *also* be emitted as
/// a meta-unit. If it were, the Bufferize repeats internally and never drives the
/// token loop, leaving the meta-unit input-starved: it never reaches
/// `all_outputs_end_token_dequeued`, so the PMU group's `detect_done` never fires,
/// the tile is never freed via `put_done`, and any stream time-multiplexed onto
/// the same tile (higher `order_index`) is never scheduled — a deadlock.
fn closes_bufferize_token_loop(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
    rs: &nodes::RepeatStatic,
) -> bool {
    for &idx in node_ids {
        if let Some(b) = nodes[idx].as_any().downcast_ref::<nodes::Bufferize>() {
            if b.token_outputs.len() == 1 && b.token_requests.len() == 1
                && rs.input == b.token_outputs[0] && rs.output == b.token_requests[0] {
                return true;
            }
        }
    }
    false
}

pub fn collect_meta_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes (producer output ports)
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes (consumer arrival ports)
) -> HashMap<usize, MetaCfg> {
    let mut m = HashMap::new();
    for &idx in node_ids {
        let n  = &nodes[idx];
        let id = n.get_id();

        if let Some(rt) = n.as_any().downcast_ref::<nodes::RepeatStatic>() {
            // Folded into a Bufferize's repeat_cfg — emitting it as a meta-unit
            // too would hang the PMU group's done signal (see fn docs).
            if closes_bufferize_token_loop(nodes, node_ids, rt) {
                eprintln!("  RepeatStatic node {}: folded into Bufferize repeat_cfg (PMU token loop) — not emitting redundant meta-unit", id);
                continue;
            }
            let ii = *in_lane.get(&rt.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rt.get_outputs()[0]).expect("port missing") as i32;
            eprintln!("  RepeatStatic node {}: input {:?}->port {}, output {:?}->port {}",
                id, rt.get_inputs()[0], ii, rt.get_outputs()[0], oo);
            m.insert(id, MetaCfg::RepeatStatic{ input_idx: ii as i32, output_idx: oo as i32, num_repeats: rt.count as i32 });
            continue;
        }
        if let Some(bc) = n.as_any().downcast_ref::<nodes::Broadcast>() {
            let ii = *in_lane.get(&bc.get_inputs()[0]).unwrap_or(&0) as i32;
            let outs = bc.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Broadcast{ input_idx: ii as i32, output_idx: outs });
            continue;
        }
        if let Some(fl) = n.as_any().downcast_ref::<nodes::Flatten>() {
            let ii = *in_lane.get(&fl.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&fl.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::Flatten{ input_idx: ii as i32, output_idx: oo as i32, rank: fl.ranks[0] as u32 });
            continue;
        }
        if let Some(pm) = n.as_any().downcast_ref::<nodes::Promote>() {
            let ii = *in_lane.get(&pm.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&pm.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::Promote{ input_idx: ii as i32, output_idx: oo as i32, rank: pm.rank as u32 });
            continue;
        }
        if let Some(pt) = n.as_any().downcast_ref::<nodes::Partition>() {
            let ii = *in_lane.get(&pt.get_inputs()[0]).expect("port missing") as u32;
            let ss = *in_lane.get(&pt.get_inputs()[1]).expect("port missing") as u32;
            let outs = pt.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Partition{ input_idx: ii, sel_idx: ss, output_idx: outs, hold_rank: pt.rank as u32, min_sel_idx: pt.min_sel_idx as i32 });
            continue;
        }
        if let Some(pt) = n.as_any().downcast_ref::<nodes::FlatmapCounter>() {
            let ii = *in_lane.get(&pt.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&pt.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::FlatMapCounter{ input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(ct) = n.as_any().downcast_ref::<nodes::Counter>() {
            let input_idx = ct.input.map(|ch| *in_lane.get(&ch).expect("port missing") as i32);
            let oo = *ch_k.get(&ct.output).expect("port missing") as i32;
            m.insert(id, MetaCfg::Counter{ input_idx, output_idx: oo, max: ct.max as u32 });
            continue;
        }
        if let Some(pr) = n.as_any().downcast_ref::<nodes::Printer>() {
            let ii = *in_lane.get(&pr.input).expect("port missing") as i32;
            m.insert(id, MetaCfg::Printer{ input_idx: ii });
            continue;
        }
        if let Some(ra) = n.as_any().downcast_ref::<nodes::Reassemble>() {
            let inputs  = ra.inputs.iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let out_idx = *ch_k.get(&ra.get_outputs()[0]).unwrap_or(&0) as u32;
            let sel_idx = *in_lane.get(&ra.sel).unwrap_or(&0) as u32;
            m.insert(id, MetaCfg::Reassemble{
                input_idx: inputs,
                output_idx: out_idx,
                num_inputs: ra.inputs.len() as u32,
                sel_fifo_idx: sel_idx,
                idx_lo: ra.idx_lo as u32,
                idx_hi: ra.idx_hi as u32,
                partition_indices: ra.partition_indices.iter().map(|&x| x as i32).collect(),
            });
            continue;
        }
        if let Some(em) = n.as_any().downcast_ref::<nodes::EagerMerge>() {
            assert!(em.inputs.len() <= 2,
                "EagerMerge node {} has {} inputs but hardware EagerMerge2 supports at most 2; \
                 run EagerMergeToTreePass with max_fanout=2 first", em.id, em.inputs.len());
            let data_inputs: Vec<Option<u32>> = em.inputs
                .iter()
                .map(|ch| in_lane.get(ch).cloned().map(|v| v as u32))
                .collect();
            let selector_inputs: Vec<Option<u32>> = em.selector_inputs
                .iter()
                .map(|si| si.and_then(|ch| in_lane.get(&ch).cloned().map(|v| v as u32)))
                .collect();
            let output_idx = *ch_k.get(&em.output).expect("EagerMerge data output port missing") as u32;
            let selector_output_idx = ch_k.get(&em.index_output).map(|&v| v as u32);
            let offsets = em.input_offsets.unwrap_or([0, 0]);
            m.insert(
                id,
                MetaCfg::EagerMerge {
                    data_inputs,
                    selector_inputs,
                    output_idx,
                    selector_output_idx,
                    merge_rank: em.input_rank as u32,
                    input_offsets: offsets,
                },
            );
            continue;
        }
        if let Some(tr) = n.as_any().downcast_ref::<nodes::TiledReshape>() {
            let ii = *in_lane.get(&tr.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&tr.get_outputs()[0]).expect("port missing") as i32;
            let pad = match tr.elem { Some(crate::hwsim::scalar::Scalar::I32(v)) => Some(v as i64), _ => None };
            m.insert(id, MetaCfg::TiledReshape{
                chunk_size: tr.chunk_size as i32,
                num_cols: (i32::from(tr.rank_1_elements.clone())),
                num_rows: (i32::from(tr.rank_2_elements.clone())),
                pad_value: pad, input_idx: ii as i32, output_idx: oo as i32
            });
            continue;
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::TiledRetileStreamify>() {
            let ii = *in_lane.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RetileStreamify{ filter_mask: rs.filter_mask.is_some(), split_row: rs.split_row, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::RetileStreamify>() {
            let ii = *in_lane.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RetileStreamify{ filter_mask: rs.filter_mask.is_some(), split_row: rs.split_row, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(ar) = n.as_any().downcast_ref::<nodes::AccumRetile>() {
            let ii = *in_lane.get(&ar.get_inputs()[0]).expect("port missing") as u32;
            let oo = *ch_k.get(&ar.get_outputs()[0]).expect("port missing") as u32;
            m.insert(
                id,
                MetaCfg::AccumRetile {
                    rank: ar.rank as u32,
                    input_idx: ii as i32,
                    output_idx: oo as i32,
                },
            );
            continue;
        }
        if let Some(ar) = n.as_any().downcast_ref::<nodes::AccumBigTile>() {
            let ii = *in_lane.get(&ar.get_inputs()[0]).expect("port missing") as u32;
            let oo = *ch_k.get(&ar.get_outputs()[0]).expect("port missing") as u32;
            m.insert(id, MetaCfg::AccumRetile{ rank: ar.rank as u32, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(bar) = n.as_any().downcast_ref::<nodes::BigAccumRetile>() {
            let ii = *in_lane.get(&bar.get_inputs()[0]).expect("port missing") as u32;
            let oo = *ch_k.get(&bar.get_outputs()[1]).expect("port missing") as u32;
            m.insert(id, MetaCfg::AccumRetile{ rank: bar.rank as u32, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(cc) = n.as_any().downcast_ref::<nodes::Concatenate>() {
            let ins = cc.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let oo = *ch_k.get(&cc.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::Concatenate{ input_idx: ins, output_idx: oo, rank: cc.rank as u32 });
            continue;
        }
        if let Some(en) = n.as_any().downcast_ref::<nodes::Enumerate>() {
            let ins = en.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let outs = en.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Enumerate{ input_idx: ins, output_idx: outs, rank: en.rank as u32 });
            continue;
        }
        if let Some(er) = n.as_any().downcast_ref::<nodes::ExpandRef>() {
            let ii = *in_lane.get(&er.get_inputs()[0]).expect("port missing") as i32;
            let ri = *in_lane.get(&er.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&er.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::ExpandRefMeta{ input_idx: ii, ref_idx: ri, output_idx: oo, expand_rank: er.expand_rank as u32 });
            continue;
        }
        if let Some(fm) = n.as_any().downcast_ref::<nodes::FlatMap>() {
            let ins = fm.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let outs = fm.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::FlatMapMeta{ input_idx: ins, output_idx: outs, rank: fm.rank as u32 });
            continue;
        }
        if let Some(fi) = n.as_any().downcast_ref::<nodes::Filter>() {
            let ins = fi.get_inputs().iter().map(|ch| in_lane.get(ch).cloned().map(|v| v as u32)).collect();
            let oo = *ch_k.get(&fi.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::FilterMeta{ input_idx: ins, output_idx: oo });
            continue;
        }
        if let Some(ro) = n.as_any().downcast_ref::<nodes::Rotate>() {
            let ii = *in_lane.get(&ro.get_inputs()[0]).unwrap_or_else(||
                panic!("port missing for Rotate node {} input {:?} in group", id, ro.get_inputs()[0])) as i32;
            let outs = ro.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::RotateMeta{ input_idx: ii, output_idx: outs, reset_rank: ro.reset_rank.map(|v| v as u32) });
            continue;
        }
        if let Some(st) = n.as_any().downcast_ref::<nodes::Streamify>() {
            let ii = *in_lane.get(&st.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&st.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::StreamifyMeta{ input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(pa) = n.as_any().downcast_ref::<nodes::Parallelize>() {
            let ii = *in_lane.get(&pa.get_inputs()[0]).expect("port missing") as i32;
            let outs = pa.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            let grid = pa.logical_tile_size.as_ref().unwrap_or_else(|| panic!(
                "Parallelize node {} has no logical_tile_size; packed codegen needs a static [rows, cols] odometer grid", id));
            let static_dim = |d: &crate::hwsim::graph::tile::SymTileDim, axis: &str| -> u32 {
                match d {
                    crate::hwsim::graph::tile::SymTileDim::Static(v) => *v as u32,
                    other => panic!(
                        "Parallelize node {} logical_tile_size {} is dynamic ({}); packed codegen needs static grid dims", id, axis, other),
                }
            };
            let grid_rows = static_dim(&grid[0], "rows");
            let grid_cols = static_dim(&grid[1], "cols");
            m.insert(id, MetaCfg::ParallelizeMeta{ input_idx: ii, output_idx: outs, par_factor: pa.par_factor as u32, grid_rows, grid_cols });
            continue;
        }
        if let Some(po) = n.as_any().downcast_ref::<nodes::PromoteOuter>() {
            let ii = *in_lane.get(&po.get_inputs()[0]).expect("port missing") as i32;
            let di = *in_lane.get(&po.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&po.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::PromoteOuterMeta{ input_idx: [ii, di], output_idx: oo });
            continue;
        }
        if let Some(ioe) = n.as_any().downcast_ref::<nodes::InlineOuterEnd>() {
            let ii = *in_lane.get(&ioe.get_inputs()[0]).expect("port missing") as i32;
            let di = *in_lane.get(&ioe.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&ioe.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::InlineOuterEndMeta{ input_idx: [ii, di], output_idx: oo });
            continue;
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::Reshape>() {
            let ii = *in_lane.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::ReshapeMeta{ input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(rp) = n.as_any().downcast_ref::<nodes::Repeat>() {
            let ii = *in_lane.get(&rp.get_inputs()[0]).expect("port missing") as i32;
            let ci = *in_lane.get(&rp.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&rp.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RepeatDynamic{ input_idx: ii, count_idx: ci, output_idx: oo });
            continue;
        }
        if let Some(rr) = n.as_any().downcast_ref::<nodes::RepeatRef>() {
            let ii = *in_lane.get(&rr.get_inputs()[0]).expect("port missing") as i32;
            let ci = *in_lane.get(&rr.get_inputs()[1]).expect("port missing") as i32;
            let oo = *ch_k.get(&rr.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RepeatRefMeta{ input_data: ii, input_ref: ci, output_idx: oo, rank: rr.rank as u32 });
            continue;
        }
        if let Some(ph) = n.as_any().downcast_ref::<nodes::ParallelHelper>() {
            let ii = *in_lane.get(&ph.input).expect("port missing") as i32;
            let oa = *ch_k.get(&ph.output_a).expect("port missing") as i32;
            let ob = *ch_k.get(&ph.output_b).expect("port missing") as i32;
            m.insert(id, MetaCfg::ParallelHelperMeta{ input_idx: ii, output_idx: [oa, ob] });
            continue;
        }
        if let Some(ps) = n.as_any().downcast_ref::<nodes::ParallelSync>() {
            let ia = *in_lane.get(&ps.input_a).expect("port missing") as i32;
            let ib = *in_lane.get(&ps.input_b).expect("port missing") as i32;
            let oa = *ch_k.get(&ps.output_a).expect("port missing") as i32;
            let ob = *ch_k.get(&ps.output_b).expect("port missing") as i32;
            m.insert(id, MetaCfg::ParallelSyncMeta{ input_idx: [ia, ib], output_idx: [oa, ob] });
            continue;
        }
        if let Some(dp) = n.as_any().downcast_ref::<nodes::Deparallelize>() {
            let input_idx: Vec<i32> = dp.inputs.iter()
                .map(|ch| *in_lane.get(ch).expect("port missing") as i32)
                .collect();
            let oo = *ch_k.get(&dp.output).expect("port missing") as i32;
            m.insert(id, MetaCfg::DeparallelizeMeta{ input_idx, output_idx: oo });
            continue;
        }
        if let Some(th) = n.as_any().downcast_ref::<nodes::Threshold>() {
            let ii = *in_lane.get(&th.input).expect("port missing") as i32;
            let do_ = *ch_k.get(&th.output).expect("port missing") as i32;
            let po = *ch_k.get(&th.threshold_output).expect("port missing") as i32;
            m.insert(id, MetaCfg::ThresholdMeta{ input_idx: ii, data_output_idx: do_, pred_output_idx: po, rank: th.rank as u32, threshold: th.threshold as u32 });
            continue;
        }
    }
    m
}

/// Mirror dfsim `normalize_reader_out_shape` for the BSV linear address reader:
/// when the last tiled axis has extent > 1, prepend a leading singleton dim so
/// the BSV stop-token walk (`mkAR_Linear` derive_meta / stopOf) matches dfsim's
/// `LinearAddressReader`. dfsim only touches out_shape; the BSV reader indexes
/// out_shape / stride / tensor_shape / ragged together, so all four are shifted
/// (leading dim: out_shape=1, tensor_shape=1, stride=0, ragged=false).
fn normalize_ar_linear_shapes(
    tensor_shape: Vec<SymTileDim>,
    out_shape: Vec<SymTileDim>,
    stride: Vec<SymTileDim>,
    ragged: Vec<bool>,
) -> (Vec<SymTileDim>, Vec<SymTileDim>, Vec<SymTileDim>, Vec<bool>) {
    let last_extent_gt_1 = match out_shape.last() {
        Some(SymTileDim::Static(0)) | None => false,
        Some(SymTileDim::Static(n)) => *n > 1,
        Some(SymTileDim::Dynamic(_)) => true, // dynamic extent treated as >1 (matches dfsim default)
    };
    if !last_extent_gt_1 {
        return (tensor_shape, out_shape, stride, ragged);
    }
    let prepend = |v: Vec<SymTileDim>, head: SymTileDim| {
        let mut nv = Vec::with_capacity(v.len() + 1);
        nv.push(head);
        nv.extend(v);
        nv
    };
    let mut new_ragged = Vec::with_capacity(ragged.len() + 1);
    new_ragged.push(false);
    new_ragged.extend(ragged);
    (
        prepend(tensor_shape, SymTileDim::Static(1)),
        prepend(out_shape, SymTileDim::Static(1)),
        prepend(stride, SymTileDim::Static(0)),
        new_ragged,
    )
}

// -------------------- IO CFG --------------------
#[derive(Clone, Debug)]
pub enum IOCfg {
    ARLinear   { output_idx: i32, tensor_shape: Vec<SymTileDim>, out_shape: Vec<SymTileDim>, stride: Vec<SymTileDim>, transposed: bool, file_path_id: i32, ragged: Vec<bool>, ragged_file_path_id: i32 },
    ARDynamic  { output_idx: i32, pulse_in_idx: i32, tensor_shape: Vec<SymTileDim>, out_shape: Vec<SymTileDim>, stride: Vec<SymTileDim>, transposed: bool, file_path_id: i32, trigger_rank: i32 },
    ARRandom   { output_idx: i32, addr_in_idx: i32, transposed: bool, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 },

    // Writers
    AWLinear   { input_idx: i32, tensor_shape: Vec<SymTileDim>, file_path_id: i32 },
    AWRandom   { input_data_idx: i32, input_addr_idx: i32, tensor_shape: Vec<usize>, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 },

    // SelectGen / MetaDataGen
    SG          { output_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 },
    MetaDataGen { output_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 },
}

pub fn collect_io_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes (producer output ports)
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes (consumer arrival ports)
    ch_to_dst: &HashMap<dam::channel::ChannelID,(usize,u32)>,   // (group_sid, port)
    this_sid: usize,
) -> HashMap<usize, IOCfg> {
    let mut m = HashMap::new();
    // Output ports (values this node produces).
    let port_or = |ch: &ChannelID| -> i32 {
        ch_k.get(ch).copied().unwrap_or(MAX_PORTS) as i32
    };
    // Input ports (values this node consumes) -- the consumer's arrival lane,
    // which may differ from the producer's output lane after decoupling.
    let in_port_or = |ch: &ChannelID| -> i32 {
        in_lane.get(ch).copied().unwrap_or(MAX_PORTS) as i32
    };

    let pick_target = |n: &Box<dyn Node>| -> (u32,u32) {
        let outs = n.get_outputs();
        if outs.is_empty() { return (this_sid as u32, 0); }
        if let Some(&(sid, pid)) = ch_to_dst.get(&outs[0]) {
            (sid as u32, pid)
        } else {
            (this_sid as u32, 0)
        }
    };

    for &ix in node_ids {
        let n  = &nodes[ix];
        let id = n.get_id();

        if let Some(ar) = n.as_any().downcast_ref::<nodes::AddressReader>() {
            let oo = port_or(&ar.get_outputs()[0]);
            // Match dfsim's `normalize_reader_out_shape` (applied inside
            // `LinearAddressReader::new`): when the last tiled axis has extent
            // > 1, prepend a leading singleton so the stop-token walk matches.
            // dfsim only touches out_shape (it never uses stride); the BSV
            // reader indexes out_shape / stride / tensor_shape / ragged
            // together, so shift all four to keep them aligned (leading dim is
            // extent 1, stride 0, not ragged).
            let (tensor_shape, out_shape, stride, ragged) = normalize_ar_linear_shapes(
                ar.tensor_shape_tiled.clone(),
                ar.out_shape_tiled.clone(),
                ar.stride_tiled.clone(),
                ar.ragged.clone(),
            );
            m.insert(id, IOCfg::ARLinear{
                output_idx: oo,
                tensor_shape,
                out_shape,
                stride,
                transposed:  ar.transposed_read,
                file_path_id: ar.file_path_id as i32,
                ragged,
                ragged_file_path_id: ar.ragged_file_path_id,
            });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::AddressReaderRef>() {
            let oo = port_or(&dl.get_outputs()[0]);
            let pulse_i = in_port_or(&dl.get_inputs()[0]);
            m.insert(id, IOCfg::ARDynamic{
                output_idx: oo, pulse_in_idx: pulse_i,
                tensor_shape: dl.tensor_shape_tiled.clone(),
                out_shape:   dl.out_shape_tiled.clone(),
                stride:      dl.stride_tiled.clone(),
                transposed:  dl.transposed_read,
                file_path_id: dl.file_path_id as i32,
                trigger_rank: dl.trigger_rank as i32,
            });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::RandomAddressReader>() {
            let oo = port_or(&dl.get_outputs()[0]);
            let address_i = in_port_or(&dl.get_inputs()[0]);
            m.insert(id, IOCfg::ARRandom{
                output_idx: oo, addr_in_idx: address_i,
                transposed:  dl.transposed_read,
                base_addr:   dl.base_addr_byte_offset as i32,
                file_path_id: dl.file_path_id as i32,
                scale_row: (dl.scale_row).unwrap() as i32,
                scale_col: dl.scale_col.unwrap() as i32
            });
            continue;
        }
        if let Some(aw) = n.as_any().downcast_ref::<nodes::AddressWriter>() {
            let i1 = in_port_or(&aw.get_inputs()[0]);
            m.insert(id, IOCfg::AWLinear{
                input_idx: i1,
                tensor_shape: aw.tensor_shape_tiled.clone(),
                file_path_id: aw.file_path_id as i32
            });
            continue;
        }
        if let Some(aw) = n.as_any().downcast_ref::<nodes::RandomAddressWriter>() {
            let i0 = in_port_or(&aw.get_inputs()[0]);
            let i1 = in_port_or(&aw.get_inputs()[1]);
            m.insert(id, IOCfg::AWRandom{
                input_data_idx: i0, input_addr_idx: i1,
                tensor_shape: to_usize_vec(&aw.tensor_shape_tiled).unwrap(),
                base_addr: aw.base_addr_byte as i32,
                file_path_id: aw.file_path_id as i32,
                scale_row: aw.scale_row.unwrap() as i32,
                scale_col: aw.scale_col.unwrap() as i32
            });
            continue;
        }
        if let Some(sg) = n.as_any().downcast_ref::<nodes::SelectGen>() {
            let oo = port_or(&sg.get_outputs()[0]);
            let (_sid,_tp) = pick_target(n);
            m.insert(id, IOCfg::SG{
                output_idx: oo,
                tensor_shape: to_usize_vec(&sg.tensor_shape_tiled.clone().unwrap()).unwrap(),
                file_path_id: sg.file_path_id as i32
            });
            continue; 
        }
        if let Some(md) = n.as_any().downcast_ref::<nodes::MetaDataGen>() {
            let oo = port_or(&md.get_outputs()[0]);
            let (_sid,_tp) = pick_target(n);
            m.insert(id, IOCfg::MetaDataGen{
                output_idx: oo,
                tensor_shape: to_usize_vec(&md.tensor_shape_tiled.clone().unwrap()).unwrap(),
                file_path_id: md.file_path_id as i32
            });
            continue;
        }
    }
    m
}

// -------------------- Compute CFG --------------------
#[derive(Clone, Debug)]
pub enum ComputeCfg {
    UnaryMap { opc_tok: String, input_idx: i32, output_idx: i32, constant: f32 },
    BinaryMap { opc_tok: String, input_idx: [i32;2], output_idx: i32 },
    Accum    { opc_tok: String, rank: u32, input_idx: i32, output_idx: i32 },
    AccumBigTile { opc_tok: String, rank: u32, input_idx: i32, partial_input_idx: i32, partial_output_idx: i32, output_idx: i32 },
}

fn opcode_tok(op: &crate::hwsim::graph::function::Operation) -> &'static str {
    use crate::hwsim::graph::function::{Operation::*, BaseOp};
    match op {
        // binary arithmetic: choose CONST variant if either operand is a Constant
        Add(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "ADD_CONST_BF16",
            _ => "ADD_BF16",
        },
        Sub(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "SUB_CONST_BF16",
            _ => "SUB_BF16",
        },
        Mul(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "MUL_CONST_BF16",
            _ => "MUL_BF16",
        },
        Div(a, b) => match (a, b) {
            (BaseOp::Constant(_), _) | (_, BaseOp::Constant(_)) => "DIV_CONST_BF16",
            _ => "DIV_BF16",
        },

        // other ops unchanged
        Exp(..) => "EXP_BF16",
        Silu(..) => "SILU_BF16",
        RowWiseSum(..) => "ROWWISE_SUM_BF16",
        IsEqual(..) => "ISEQUAL_BF16",
        MatmulT(..) => "MATMUL_T_BF16",
        MaskRow(..) => "MASK_ROW_BF16",
        RetileRow(..) => "RETILE_ROW_BF16",
        _ => "UNKNOWN_OP",
    }
}

fn op_is_matmul(op: &crate::hwsim::graph::function::Operation) -> bool {
    matches!(op, crate::hwsim::graph::function::Operation::Matmul(..)
                | crate::hwsim::graph::function::Operation::MatmulT(..))
}

fn map_is_matmul(m: &nodes::Map) -> bool {
    !m.func.operations.is_empty() && op_is_matmul(&m.func.operations[0].0)
}

fn extract_constant_from_typeless(f: &TypelessFunction) -> f32 {
    use crate::hwsim::graph::function::{Operation, BaseOp, Value};
    if let Some((op, _)) = f.operations.get(0) {
        match op {
            // unsigned / integer constants
            Operation::Mul(_, BaseOp::Constant(Value::UInt(v)))
            | Operation::Sub(_, BaseOp::Constant(Value::UInt(v)))
            | Operation::Add(_, BaseOp::Constant(Value::UInt(v)))
            | Operation::Div(_, BaseOp::Constant(Value::UInt(v))) => *v as f32,

            // signed 32-bit constant (if your Value enum has this variant)
            Operation::Mul(_, BaseOp::Constant(Value::Int(v)))
            | Operation::Sub(_, BaseOp::Constant(Value::Int(v)))
            | Operation::Add(_, BaseOp::Constant(Value::Int(v)))
            | Operation::Div(_, BaseOp::Constant(Value::Int(v))) => *v as f32,

             Operation::Mul(_, BaseOp::Constant(Value::Float(v)))
            | Operation::Sub(_, BaseOp::Constant(Value::Float(v)))
            | Operation::Add(_, BaseOp::Constant(Value::Float(v)))
            | Operation::Div(_, BaseOp::Constant(Value::Float(v))) => *v as f32,

            // fallback: no constant in the matched op
            _ => 0.0,
        }
    } else {
        0.0
    }
}

pub fn collect_compute_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes
) -> HashMap<usize, ComputeCfg> {
    let mut m = HashMap::new();
    for &idx in node_ids {
        let n  = &nodes[idx];
        let id = n.get_id();

        if let Some(u) = n.as_any().downcast_ref::<nodes::Map>() {
            if map_is_matmul(u) { continue; }
            let opc = opcode_tok(&u.func.operations[0].0).to_string();
            if n.get_inputs().len() == 1 {   
                let ii = *in_lane.get(&u.get_inputs()[0]).expect("port missing") as i32;
                let oo = *ch_k.get(&u.get_outputs()[0]).expect("port missing") as i32;
                let constant = extract_constant_from_typeless(&u.func);
                m.insert(id, ComputeCfg::UnaryMap{ opc_tok: opc, input_idx: ii, output_idx: oo, constant: constant });
                continue;
            } else if n.get_inputs().len() == 2 {
                let i0 = *in_lane.get(&u.get_inputs()[0]).expect("port missing") as i32;
                let i1 = *in_lane.get(&u.get_inputs()[1]).expect("port missing") as i32;
                let oo = *ch_k.get(&u.get_outputs()[0]).expect("port missing") as i32;
                m.insert(id, ComputeCfg::BinaryMap{ opc_tok: opc, input_idx: [i0,i1], output_idx: oo });
                continue;
            }
        }
        if let Some(a) = n.as_any().downcast_ref::<nodes::Accum>() {
            let ii = *in_lane.get(&a.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&a.get_outputs()[0]).expect("port missing") as i32;
            let opc = opcode_tok(&a.fold.operations[0].0).to_string();
            m.insert(id, ComputeCfg::Accum{ opc_tok: opc, rank: a.rank as u32, input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(abt) = n.as_any().downcast_ref::<nodes::AccumBigTile>() {
            let main_i = *in_lane.get(&abt.get_inputs()[0]).expect("port missing") as i32;
            let part_i = *in_lane.get(&abt.get_inputs()[1]).expect("port missing") as i32;
            let part_o = *ch_k.get(&abt.get_outputs()[0]).expect("port missing") as i32;
            let sum_o  = *ch_k.get(&abt.get_outputs()[1]).expect("port missing") as i32;
            let opc = opcode_tok(&abt.fold.operations[0].0).to_string();
            m.insert(id, ComputeCfg::AccumBigTile{
                opc_tok: opc, rank: abt.rank as u32,
                input_idx: main_i, partial_input_idx: part_i,
                partial_output_idx: part_o, output_idx: sum_o
            });
            continue;
        }
    }
    m
}

// -------------------- PMU CFG --------------------

/// BSV ParallelConfig fields derived from a Bufferize node's RetileConfig + tile_size.
/// Maps to `ParallelConfig` in `elasticy/src/SCU/Configs.bsv`.
#[derive(Clone, Debug)]
pub struct ParallelCfg {
    pub n:               u8,   // number of column chunks  (= cols / cols_per_chunk)
    pub m:               u8,   // number of mgroups        (= rows / rows_per_mgroup)
    pub rows_per_mgroup: u8,   // = RetileConfig::n_heads  (rows per mgroup = rows/m)
    pub cols_per_chunk:  u8,   // = RetileConfig::burst    (cols per chunk  = cols/n)
    pub is_l2b:          bool, // true → Linear_To_Blocked (gather), false → Blocked_To_Linear (scatter)
}

#[derive(Clone, Debug)]
pub enum PMUCfg {
    Bufferize {
        data_input_idx:  i32,
        data_output_idx: i32,
        token_input_idx: i32,
        token_output_idx:i32,
        rank:            u32,
        storage_limit: u32,
        evict_priority: u8,
        accum_rank: Option<u32>,
        repeat_count: u8,
        // Stop-token level the self-loop repeat replays at. A token-loop repeat
        // replays the buffered *chunk* (closed at `rank`), so it must loop at the
        // chunk/token level — i.e. the bufferize's own `rank` — not element level
        // 0. The downstream `RepeatStatic` we fold carries no rank, and codegen
        // used to hardcode 0, making the PMU replay individual elements instead
        // of token groups.
        repeat_rank: u32,
        repeat_promotes: bool,
        accum_reduces_t_st_level: bool,
        token_promotes_t_st_level: bool,
        /// Set when the Bufferize IR node carries a RetileConfig (SystolicArray gather/scatter).
        /// Drives `BufferizeConfig.parallel` in the emitted BSV.
        parallel: Option<ParallelCfg>,
    },
}

/// If `Bufferize.self_loop_repeat` is zero, match a [`RepeatStatic`] that closes the PMU token
/// loop (`token_out` → repeat → `token_request`) inside the same packed group.
fn token_loop_repeat_static_count(
    nodes: &[Box<dyn Node>],
    node_ids: &[usize],
    b: &nodes::Bufferize,
) -> u8 {
    if b.token_outputs.len() != 1 || b.token_requests.len() != 1 {
        return 0;
    }
    let t_out = &b.token_outputs[0];
    let t_in = &b.token_requests[0];
    for &idx in node_ids {
        if let Some(rs) = nodes[idx].as_any().downcast_ref::<nodes::RepeatStatic>() {
            if &rs.input == t_out && &rs.output == t_in {
                return rs.count.min(255) as u8;
            }
        }
    }
    0
}

pub fn collect_pmu_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,      // node OUTPUT lanes
    in_lane: &HashMap<ChannelID,u32>,   // node INPUT lanes
    sid: usize,
) -> HashMap<usize, PMUCfg> {
    let mut m = HashMap::new();
    // Use the same reserved neighbor port index as port assignment: highest valid port
    let reserved_neighbor_port: i32 = MAX_PORTS as i32;
    for &idx in node_ids {
        let n = &nodes[idx];
        let id = n.get_id();
        if let Some(b) = n.as_any().downcast_ref::<nodes::Bufferize>() {
            let di = in_lane.get(&b.get_inputs()[0]).copied().unwrap_or(reserved_neighbor_port as u32) as i32;
            let do_ = ch_k.get(&b.get_outputs()[1]).copied().unwrap_or(reserved_neighbor_port as u32) as i32;

            let ti = in_lane.get(&b.get_inputs()[1]).copied().unwrap_or(reserved_neighbor_port as u32) as i32;
            let to = ch_k.get(&b.get_outputs()[0]).copied().unwrap_or(reserved_neighbor_port as u32) as i32;
            let rk = b.rank as u32;
            let ep = b.evict_priority.unwrap_or(b.rank as u8);
            let token_repeat = token_loop_repeat_static_count(nodes, node_ids, b);
            let repeat_count = if b.self_loop_repeat > 0 {
                b.self_loop_repeat
            } else {
                token_repeat
            };
            let storage_limit = b.storage_limit.unwrap_or(5);
            // accum_rank convention mismatch: dfsim's BufferNode drains the
            // accumulator at `st >= accum_rank - 1` (buffer.rs: eff = ar-1,
            // with the ar==1 edge case clamped to 1), but the BSV PMU drains at
            // `st >= accum_rank`. Forwarding the IR value verbatim makes the
            // PMU accumulate one stop-token level too deep (collapsing an extra
            // dimension). Emit `ar-1` (clamped like dfsim's eff==0 case) so the
            // PMU drain threshold and drained-tile st match dfsim.
            let accum_rank = b.accum_rank.map(|v| if v <= 1 { 1u32 } else { (v as u32) - 1 });

            // Emit the BSV ParallelConfig verbatim from the resolved geometry the
            // downtiler captured: `retile_tile_dims` ([tile_rows, tile_cols], in
            // hw-tile units — NOT the physical inner `tile_size`) and
            // `parallel_reorder` (rows_per_mgroup, cols_per_chunk, direction).
            // codegen does no geometry inference; it only divides to get n/m.
            let parallel: Option<ParallelCfg> =
                match (b.parallel_reorder, b.retile_tile_dims) {
                    (Some(pr), Some([tile_rows, tile_cols])) => {
                        let rpm  = pr.rows_per_mgroup as usize;
                        let cpc  = pr.cols_per_chunk  as usize;
                        let rows = tile_rows as usize;
                        let cols = tile_cols as usize;
                        if rpm == 0 || cpc == 0 || rows % rpm != 0 || cols % cpc != 0 {
                            eprintln!("packed_codegen: Bufferize {} parallel dims not evenly divisible (rows={rows}, cols={cols}, rows_per_mgroup={rpm}, cols_per_chunk={cpc}), skipping parallel cfg", id);
                            None
                        } else {
                            Some(ParallelCfg {
                                n:               (cols / cpc) as u8,
                                m:               (rows / rpm) as u8,
                                rows_per_mgroup: pr.rows_per_mgroup,
                                cols_per_chunk:  pr.cols_per_chunk,
                                is_l2b:          pr.linear_to_blocked,
                            })
                        }
                    }
                    _ => None,
                };

            eprintln!("Group {} Bufferize node {}: data_in={:?}->port {}, data_out={:?}->port {}, token_in={:?}->port {}, token_out={:?}->port {}, evict_priority={}, storage_limit={}, accum_rank={:?}, repeat_count={} (token_repeat_static={}), accum_reduces_t_st={}, token_promotes_t_st={}, parallel={:?}",
                sid, id, b.get_inputs()[0], di, b.get_outputs()[1], do_, b.get_inputs()[1], ti, b.get_outputs()[0], to, ep, storage_limit, accum_rank, repeat_count, token_repeat, b.accum_reduces_t_st_level, b.token_promotes_t_st_level, parallel);

            m.insert(id, PMUCfg::Bufferize{
                data_input_idx: di,
                data_output_idx: do_,
                token_input_idx: ti,
                token_output_idx: to,
                rank: rk,
                storage_limit,
                evict_priority: ep,
                accum_rank,
                repeat_count,
                // The self-loop repeat replays whole chunks (closed at the
                // bufferize rank), so it loops at the chunk/token level == `rk`,
                // the bufferize's own rank. (dfsim repeats the tokens, not the
                // elements; emitting 0 here made the PMU repeat at element level.)
                repeat_rank: rk,
                // A token-loop replay (self_loop_repeat / RepeatStatic) promotes the
                // physical st by +1 on its last copy in dfsim (BufferNode
                // `ref_message_for_repeat` and `RepeatStatic`, both unconditional).
                // This is distinct from the t_st (logical) promotion below.
                // Promote whenever a repeat exists: a `RepeatStatic` emits its last
                // (only) copy at `st+1` even for count==1 (`c==0==num_repeats-1`),
                // so the inlined buffer must promote too — `> 0`, not `> 1`.
                repeat_promotes: repeat_count > 0,
                accum_reduces_t_st_level: b.accum_reduces_t_st_level,
                token_promotes_t_st_level: b.token_promotes_t_st_level,
                parallel,
            });
        }
    }
    m
}

// -------------------- MMU (Matmul) CFG --------------------
#[derive(Clone, Debug)]
pub enum MMUCfg {
    BinaryMap { lhs_idx: i32, rhs_idx: i32, out_idx: i32 },
    GemmNode {
        a_input_idx: i32,
        b_input_idx: i32,
        c_input_idx: i32,
        a_output_idx: i32,
        b_output_idx: i32,
        c_output_idx: i32,
        num_weight_loads: i32,
        size: i32,
        is_left: bool,
        is_top: bool,
    },
}

pub fn collect_mmu_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>, ch_to_dst: &HashMap<ChannelID, (usize, u32)>, _sid: usize,
) -> HashMap<usize, MMUCfg> {
    let mut m = HashMap::new();

    for &idx in node_ids {
        let n = &nodes[idx];
        let id = n.get_id();

        if let Some(mm) = n.as_any().downcast_ref::<nodes::MatmulT>() {
            let a_input_idx = ch_to_dst.get(&mm.a_in).expect("a_in port missing").1 as i32;
            let b_input_idx = ch_to_dst.get(&mm.b_in).expect("b_in port missing").1 as i32;
            let c_input_idx = mm.psum_in
                .and_then(|ch| ch_to_dst.get(&ch))
                .map(|&(_, p)| p as i32);
            let a_output_idx = mm.a_out
                .and_then(|ch| ch_k.get(&ch))
                .map(|&p| p as i32);
            let b_output_idx = mm.b_out
                .and_then(|ch| ch_k.get(&ch))
                .map(|&p| p as i32);
            let c_output_idx = *ch_k.get(&mm.psum_out).expect("psum_out port missing") as i32;

            let is_left = mm.psum_in.is_none();
            let is_top = mm.row_position == 0;

            // Assign distinct port indices for unused optional outputs.
            // sel_inverse in the hardware is a 1-to-1 map from physical port
            // to logical output (send_a=0, send_b=1, send_c=2), so all three
            // output indices must be distinct even when an output is inactive.
            let mut used_outputs: Vec<i32> = vec![c_output_idx];
            if let Some(p) = a_output_idx { used_outputs.push(p); }
            if let Some(p) = b_output_idx { used_outputs.push(p); }

            let mut free_outputs = (0..MAX_PORTS as i32)
                .filter(|p| !used_outputs.contains(p));

            let final_a_output = a_output_idx.unwrap_or_else(|| free_outputs.next().unwrap());
            if a_output_idx.is_none() { used_outputs.push(final_a_output); }

            let final_b_output = b_output_idx.unwrap_or_else(|| {
                (0..MAX_PORTS as i32)
                    .find(|p| !used_outputs.contains(p))
                    .unwrap()
            });

            // Same for unused input: c_input on is_left nodes
            let mut used_inputs: Vec<i32> = vec![a_input_idx, b_input_idx];
            if let Some(p) = c_input_idx { used_inputs.push(p); }
            let final_c_input = c_input_idx.unwrap_or_else(|| {
                (0..MAX_PORTS as i32)
                    .find(|p| !used_inputs.contains(p))
                    .unwrap()
            });

            m.insert(id, MMUCfg::GemmNode {
                a_input_idx,
                b_input_idx,
                c_input_idx: final_c_input,
                a_output_idx: final_a_output,
                b_output_idx: final_b_output,
                c_output_idx,
                num_weight_loads: (mm.num_rows - mm.row_position) as i32,
                size: mm.num_rows as i32,
                is_left,
                is_top,
            });
            continue;
        }

        if let Some(map) = n.as_any().downcast_ref::<nodes::Map>() {
            if map_is_matmul(map) && map.func.n_inputs == 2 && !map.func.operations.is_empty() {
                let lhs = ch_to_dst.get(&map.get_inputs()[0]).expect("port missing").1 as i32;
                let rhs = ch_to_dst.get(&map.get_inputs()[1]).expect("port missing").1 as i32;
                let out = *ch_k.get(&map.get_outputs()[0]).expect("port missing") as i32;
                m.insert(id, MMUCfg::BinaryMap { lhs_idx: lhs, rhs_idx: rhs, out_idx: out });
                continue;
            }
        }
    }
    m
}

// -------------------- BSV HELPERS FOR CODEGEN --------------------

fn bsv_i32(x: i32) -> String { format!("{}", x) }
fn bsv_bf16(x: f32) -> String {
    let bits = x.to_bits();
    // handle NaN/Inf somewhat sanely: if FP32 exponent all 1s, map to BF16 inf/NaN by truncation
    let exp = (bits >> 23) & 0xff;
    let mant = bits & 0x7fffff;
    if exp == 0xff {
        // preserve sign + set BF16 exponent=all ones; make a quiet NaN if mant!=0
        let sign = ((bits >> 31) as u16) << 15;
        let bf16 = if mant != 0 { sign | 0x7fc0u16 } else { sign | 0x7f80u16 };
        return format!("16'h{:04x}", bf16);
    }
    // round-to-nearest-even: add 0x00008000 then truncate low 16 bits
    let rounded = ((bits as u32).wrapping_add(0x00008000) >> 16) as u16;
    format!("16'h{:04x}", rounded)
}
fn bsv_u32(x: u32) -> String { format!("{}", x) }
fn bsv_bool(b: bool) -> String { if b { "True".into() } else { "False".into() } }
fn bsv_maybe_u32(x: Option<u32>) -> String { match x { Some(v)=>format!("tagged Valid {}", bsv_u32(v)), None=>"tagged Invalid".into() } }
fn bsv_list(items: &[String]) -> String { items.iter().rev().fold("Nil".to_string(), |acc,s| format!("Cons({}, {})", s, acc)) }

fn emit_vec_from_list_pad_helper(pkg: &mut String) {
    pkg.push_str(
        "function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)\n\
        \x20 provisos (Bits#(t, _));\n\
        \n\
        \x20 function Vector#(n, t) fill(Integer i, List#(t) lst, Vector#(n, t) acc);\n\
        \x20   Vector#(n, t) out;\n\
        \x20   if (i >= valueOf(n)) begin\n\
        \x20     out = acc;\n\
        \x20   end else begin\n\
        \x20     case (lst) matches\n\
        \x20       tagged Nil: begin\n\
        \x20         out = acc;\n\
        \x20       end\n\
        \x20       default: begin\n\
        \x20         let h    = List::head(lst);\n\
        \x20         let rest = List::tail(lst);\n\
        \x20         Vector#(n, t) tmp = acc;\n\
        \x20         tmp[i] = h;\n\
        \x20         out = fill(i + 1, rest, tmp);\n\
        \x20       end\n\
        \x20     endcase\n\
        \x20   end\n\
        \x20   return out;\n\
        \x20 endfunction\n\
        \n\
        \x20 return fill(0, xs, replicate(pad));\n\
        endfunction\n\n",
    );
}
fn bsv_vec_i32(items: &[usize]) -> String {
    let list = bsv_list(&items.iter().map(|v| bsv_i32(*v as i32)).collect::<Vec<_>>());
    format!("vecFromListPad({}, {})", list, bsv_i32(0))
}

fn bsv_sym_dim(dim: &SymTileDim) -> String {
    match dim {
        SymTileDim::Static(v) => bsv_i32(*v as i32),
        SymTileDim::Dynamic(_) => bsv_i32(1),
    }
}

fn bsv_vec_sym(items: &[SymTileDim]) -> String {
    let list = bsv_list(&items.iter().map(bsv_sym_dim).collect::<Vec<_>>());
    format!("vecFromListPad({}, {})", list, bsv_i32(0))
}

fn bsv_ragged(flags: &[bool]) -> String {
    let list = bsv_list(&flags.iter().map(|&r| bsv_bool(r)).collect::<Vec<_>>());
    format!("vecFromListPad({}, {})", list, bsv_bool(false))
}

// -------------------- EMITTERS FOR UNIONS (CODEGEN) --------------------

fn emit_meta_union(meta: &MetaCfg) -> (String, bool) {
    let cfg = match meta {
        MetaCfg::AccumRetile{rank,input_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_AccumRetile AccumRetileConfig {{ rank: {}, input_idx: {}, output_idx: {} }})", bsv_u32(*rank), bsv_i32(*input_idx), bsv_i32(*output_idx)),
        MetaCfg::Broadcast{input_idx,output_idx} => {
            let lst = bsv_list(&output_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Broadcast BroadcastConfig {{ input_idx: {}, output_idx: vecFromListPad({}, tagged Invalid) }})", bsv_i32(*input_idx), lst)
        }
        MetaCfg::Flatten{input_idx,output_idx,rank} =>
            format!("tagged Valid (tagged Tag_Flatten FlattenConfig {{ input_idx: {}, output_idx: {}, rank: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_u32(*rank)),
        MetaCfg::Partition{input_idx, sel_idx, output_idx, hold_rank, min_sel_idx} => {
            let lst = bsv_list(&output_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Partition PartitionConfig {{ input_idx: {}, sel_idx: {}, output_idx: vecFromListPad({}, tagged Invalid), hold_rank: {}, min_sel_idx: {} }})",
                bsv_u32(*input_idx), bsv_u32(*sel_idx), lst, bsv_u32(*hold_rank), bsv_i32(*min_sel_idx))
        }
        MetaCfg::Promote{input_idx,output_idx,rank} =>
            format!("tagged Valid (tagged Tag_Promote PromoteConfig {{ input_idx: {}, output_idx: {}, rank: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_u32(*rank)),
        MetaCfg::Reassemble{input_idx, output_idx, num_inputs, sel_fifo_idx, idx_lo, idx_hi, partition_indices} => {
            let in_lst = bsv_list(&input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            let part_lst= bsv_list(&partition_indices.iter().map(|v| bsv_i32(*v)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Reassemble ReassembleConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {}, num_inputs: {}, sel_fifo_idx: {}, idx_lo: {}, idx_hi: {}, partition_indices: vecFromListPad({}, 0) }})",
                in_lst, bsv_u32(*output_idx), bsv_u32(*num_inputs), bsv_u32(*sel_fifo_idx), bsv_u32(*idx_lo), bsv_u32(*idx_hi), part_lst)
        }
        MetaCfg::EagerMerge {
            data_inputs,
            selector_inputs,
            output_idx,
            selector_output_idx,
            merge_rank,
            input_offsets,
        } => {
            let data_lst = bsv_list(&data_inputs.iter().map(|o| match o {
                Some(v) => bsv_u32(*v),
                None => "0".to_string(),
            }).collect::<Vec<_>>());
            let sel_lst = bsv_list(&selector_inputs.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            let sel_out = match selector_output_idx {
                Some(v) => bsv_u32(*v),
                None => "0".to_string(),
            };
            let off_lst = bsv_list(&input_offsets.iter().map(|&v| format!("fromInteger({})", v)).collect::<Vec<_>>());
            format!(
                "tagged Valid (tagged Tag_EagerMerge EagerMerge2 {{ data_inputs: vecFromListPad({}, 0), selector_inputs: vecFromListPad({}, tagged Invalid), output_idx: {}, selector_output_idx: {}, merge_rank: {}, input_offsets: vecFromListPad({}, 0) }})",
                data_lst,
                sel_lst,
                bsv_u32(*output_idx),
                sel_out,
                bsv_u32(*merge_rank),
                off_lst,
            )
        }
        MetaCfg::RepeatStatic{input_idx,output_idx,num_repeats} =>
            format!("tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig {{ input_idx: {}, output_idx: {}, num_repeats: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_i32(*num_repeats)),
        MetaCfg::TiledReshape{chunk_size, num_cols, num_rows, pad_value, input_idx, output_idx} => {
            let pad = match pad_value { Some(v)=>format!("tagged Valid {}", v), None=>"tagged Invalid".into() };
            format!("tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig {{ chunk_size: {}, num_cols: {}, num_rows: {}, pad_value: {}, input_idx: {}, output_idx: {} }})",
                bsv_i32(*chunk_size), bsv_i32(*num_cols), bsv_i32(*num_rows), pad, bsv_i32(*input_idx), bsv_i32(*output_idx))
        }
        MetaCfg::RetileStreamify{filter_mask, split_row, input_idx, output_idx} =>
            format!("tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig {{ filter_mask: {}, split_row: {}, input_idx: {}, output_idx: {} }})", bsv_bool(*filter_mask), bsv_bool(*split_row), bsv_i32(*input_idx), bsv_i32(*output_idx)),
        MetaCfg::FlatMapCounter{input_idx, output_idx} => {
            format!("tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig {{ input_idx: {}, output_idx: {} }})",
                bsv_i32(*input_idx), bsv_i32(*output_idx))
        }
        MetaCfg::Concatenate{input_idx, output_idx, rank} => {
            let in_lst = bsv_list(&input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Concatenate ConcatenateConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {}, rank: {} }})",
                in_lst, bsv_i32(*output_idx), bsv_u32(*rank))
        }
        MetaCfg::Enumerate{input_idx, output_idx, rank} => {
            let in_lst = bsv_list(&input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            let out_lst = bsv_list(&output_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Enumerate EnumerateConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: vecFromListPad({}, tagged Invalid), rank: {} }})",
                in_lst, out_lst, bsv_u32(*rank))
        }
        MetaCfg::ExpandRefMeta{input_idx, ref_idx, output_idx, expand_rank} =>
            format!("tagged Valid (tagged Tag_ExpandRef ExpandRefConfig {{ input_data: {}, input_ref: {}, output_idx: {}, rank: {} }})",
                bsv_i32(*input_idx), bsv_i32(*ref_idx), bsv_i32(*output_idx), bsv_u32(*expand_rank)),
        MetaCfg::FlatMapMeta{input_idx, output_idx, rank} => {
            let in_lst = bsv_list(&input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            let out_lst = bsv_list(&output_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_FlatMap FlatMapConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: vecFromListPad({}, tagged Invalid), rank: {} }})",
                in_lst, out_lst, bsv_u32(*rank))
        }
        MetaCfg::FilterMeta{input_idx, output_idx} => {
            let in_lst = bsv_list(&input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Filter FilterConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {} }})",
                in_lst, bsv_i32(*output_idx))
        }
        MetaCfg::RotateMeta{input_idx, output_idx, reset_rank: _} => {
            let out_lst = bsv_list(&output_idx.iter().map(|o| bsv_u32(o.unwrap_or(0))).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Rotate RotateConfig {{ input_idx: {}, output_idx: vecFromListPad({}, 0) }})",
                bsv_i32(*input_idx), out_lst)
        }
        MetaCfg::StreamifyMeta{input_idx, output_idx} =>
            format!("tagged Valid (tagged Tag_Streamify StreamifyConfig {{ input_idx: {}, output_idx: {} }})",
                bsv_i32(*input_idx), bsv_i32(*output_idx)),
        MetaCfg::ParallelizeMeta{input_idx, output_idx, par_factor, grid_rows, grid_cols} => {
            let out_lst = bsv_list(&output_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Parallelize ParallelizeConfig {{ input_idx: {}, output_idx: vecFromListPad({}, tagged Invalid), par_factor: {}, grid_rows: {}, grid_cols: {} }})",
                bsv_i32(*input_idx), out_lst, bsv_u32(*par_factor), bsv_u32(*grid_rows), bsv_u32(*grid_cols))
        }
        MetaCfg::PromoteOuterMeta{input_idx, output_idx} => {
            let in_lst = bsv_list(&[bsv_i32(input_idx[0]), bsv_i32(input_idx[1])]);
            format!("tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig {{ input_idx: vecFromListPad({}, 0), output_idx: {} }})",
                in_lst, bsv_i32(*output_idx))
        }
        MetaCfg::InlineOuterEndMeta { .. } => {
            panic!(
                "PackedConfigs.bsv: InlineOuterEnd has no hardware Tag_* yet; use df_sim or add BSV support"
            )
        }
        MetaCfg::ReshapeMeta{input_idx, output_idx} =>
            format!("tagged Valid (tagged Tag_Reshape ReshapeConfig {{ input_idx: {}, output_idx: {} }})",
                bsv_i32(*input_idx), bsv_i32(*output_idx)),
        MetaCfg::RepeatDynamic{input_idx, count_idx, output_idx} =>
            format!("tagged Valid (tagged Tag_RepeatDynamic RepeatDynamicConfig {{ input_idx: {}, count_idx: {}, output_idx: {} }})",
                bsv_i32(*input_idx), bsv_i32(*count_idx), bsv_i32(*output_idx)),
        MetaCfg::RepeatRefMeta{input_data, input_ref, output_idx, rank} =>
            format!("tagged Valid (tagged Tag_RepeatRef RepeatRefConfig {{ input_data: {}, input_ref: {}, output_idx: {}, rank: {} }})",
                bsv_i32(*input_data), bsv_i32(*input_ref), bsv_i32(*output_idx), bsv_u32(*rank)),
        MetaCfg::ParallelHelperMeta{input_idx, output_idx} => {
            let out_lst = bsv_list(&[bsv_i32(output_idx[0]), bsv_i32(output_idx[1])]);
            format!("tagged Valid (tagged Tag_ParallelHelper ParallelHelperConfig {{ input_idx: {}, output_idx: vecFromListPad({}, 0), num_left: 1, num_right: 1 }})",
                bsv_i32(*input_idx), out_lst)
        }
        MetaCfg::ParallelSyncMeta{input_idx, output_idx} => {
            let in_lst = bsv_list(&[bsv_i32(input_idx[0]), bsv_i32(input_idx[1])]);
            let out_lst = bsv_list(&[bsv_i32(output_idx[0]), bsv_i32(output_idx[1])]);
            format!("tagged Valid (tagged Tag_ParallelSync ParallelSyncConfig {{ input_idx: vecFromListPad({}, 0), output_idx: vecFromListPad({}, 0) }})",
                in_lst, out_lst)
        }
        MetaCfg::DeparallelizeMeta{input_idx, output_idx} => {
            let in_items: Vec<String> = input_idx.iter().map(|i| bsv_i32(*i)).collect();
            let in_lst = bsv_list(&in_items);
            format!("tagged Valid (tagged Tag_Deparallelize DeparallelizeConfig {{ input_idx: vecFromListPad({}, 0), output_idx: {} }})",
                in_lst, bsv_i32(*output_idx))
        }
        MetaCfg::ThresholdMeta{input_idx, data_output_idx, pred_output_idx, rank, threshold} =>
            format!("tagged Valid (tagged Tag_Threshold ThresholdConfig {{ input_idx: {}, data_output_idx: {}, pred_output_idx: {}, rank: {}, threshold: {} }})",
                bsv_i32(*input_idx), bsv_i32(*data_output_idx), bsv_i32(*pred_output_idx), bsv_u32(*rank), bsv_u32(*threshold)),
        MetaCfg::Counter { input_idx, output_idx, max } => {
            let inp = match input_idx {
                Some(i) => format!("tagged Valid {}", bsv_i32(*i)),
                None => "tagged Invalid".to_string(),
            };
            format!("tagged Valid (tagged Tag_Counter CounterConfig {{ input_idx: {}, output_idx: {}, max: {} }})",
                inp, bsv_i32(*output_idx), max)
        }
        MetaCfg::Printer { input_idx }=>
            format!("tagged Valid (tagged Tag_Printer PrinterConfig {{ input_idx: {} }})", bsv_i32(*input_idx)),
    };
    let out_bool = matches!(meta, MetaCfg::Counter { .. });
    (cfg, out_bool)
}

fn emit_compute_union(c: &ComputeCfg) -> String {
    match c {
        ComputeCfg::UnaryMap{opc_tok,input_idx,output_idx, constant} =>
            format!("tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ input_idx: {}, output_idx: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx)),
        ComputeCfg::BinaryMap{opc_tok,input_idx,output_idx} => {
            let lst = bsv_list(&[bsv_i32(input_idx[0]), bsv_i32(input_idx[1])]);
            format!("tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ opc: {}, input_idx: vecFromListPad({}, 0), output_idx: {} }})", opc_tok, lst, bsv_i32(*output_idx))
        }
        ComputeCfg::Accum{opc_tok,rank,input_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_Accum AccumulateConfig {{ opc: {}, rank: {}, init: 0, input_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), bsv_u32((*input_idx).try_into().unwrap()), bsv_u32((*output_idx).try_into().unwrap())),
        ComputeCfg::AccumBigTile{opc_tok,rank,input_idx,partial_input_idx,partial_output_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig {{ opc: {}, rank: {}, input_idx: {}, partial_input_idx: {}, partial_output_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), bsv_i32(*input_idx), bsv_i32(*partial_input_idx), bsv_i32(*partial_output_idx), bsv_i32(*output_idx)),
    }
}

fn emit_io_union(c: &IOCfg) -> (String, bool) {
    let result = match c {
        IOCfg::ARLinear{output_idx, tensor_shape, out_shape, stride, transposed, file_path_id, ragged, ragged_file_path_id} =>
            format!("tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{{ output_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: False, file_path_id: {}, ragged: {}, ragged_file_path_id: {}}})",
                bsv_i32(*output_idx), bsv_vec_sym(&tensor_shape), bsv_vec_sym(&out_shape), bsv_vec_sym(&stride), bsv_i32(*file_path_id), bsv_ragged(&ragged), bsv_i32(*ragged_file_path_id)),
        IOCfg::ARDynamic{output_idx, pulse_in_idx, tensor_shape, out_shape, stride, transposed, file_path_id, trigger_rank} =>
            format!("tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{{output_idx: {}, pulse_in_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: False, file_path_id: {}, trigger_rank: {}}})",
                bsv_i32(*output_idx), bsv_i32(*pulse_in_idx), bsv_vec_sym(&tensor_shape), bsv_vec_sym(&out_shape), bsv_vec_sym(&stride), bsv_i32(*file_path_id), bsv_i32(*trigger_rank)),
        IOCfg::ARRandom{output_idx, addr_in_idx, transposed, base_addr, file_path_id, scale_row, scale_col} =>
            format!("tagged Valid (tagged Tag_AR_Random AR_RandCfg{{output_idx: {}, addr_in_idx: {}, transposed: False, base_addr: {}, file_path_id: {}, scale_row: {}, scale_col: {}}})",
                bsv_i32(*output_idx), bsv_i32(*addr_in_idx), bsv_i32(*base_addr), bsv_i32(*file_path_id), bsv_i32(*scale_row), bsv_i32(*scale_col)),
        IOCfg::AWLinear{input_idx, tensor_shape, file_path_id} =>
            format!("tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{{input_idx: {}, tensor_shape: {}, file_path_id: {}}})",
                bsv_i32(*input_idx), bsv_vec_sym(&tensor_shape), bsv_i32(*file_path_id)),
        IOCfg::AWRandom{input_data_idx, input_addr_idx, tensor_shape, base_addr, file_path_id, scale_row, scale_col} =>
            format!("tagged Valid (tagged Tag_AW_Random AW_RandomCfg{{input_data_idx: {}, input_addr_idx: {}, tensor_shape: {}, base_addr: {}, file_path_id: {}, scale_row: {}, scale_col: {}}})",
                bsv_i32(*input_data_idx), bsv_i32(*input_addr_idx), bsv_vec_i32(&tensor_shape), bsv_i32(*base_addr), bsv_i32(*file_path_id), bsv_i32(*scale_row), bsv_i32(*scale_col)),
        IOCfg::SG{output_idx,tensor_shape, file_path_id} =>
            format!("tagged Valid (tagged Tag_SelectGen SelectGenCfg {{ output_idx: {}, tensor_shape: {}, file_path_id: {} }})",
                bsv_i32(*output_idx), bsv_vec_i32(&tensor_shape), bsv_i32(*file_path_id)),
        IOCfg::MetaDataGen{output_idx, tensor_shape, file_path_id} =>
            format!("tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig {{ output_idx: {}, tensor_shape: {}, file_path_id: {} }})",
                bsv_i32(*output_idx), bsv_vec_i32(&tensor_shape), bsv_i32(*file_path_id)),
    };
    let out_bool = match c {
        IOCfg::ARLinear{..} => true,
        IOCfg::SG{..} => true,
        IOCfg::MetaDataGen{..} => true,
        _ => false,
    };
    (result, out_bool)
}

fn emit_pmu_union(c: &PMUCfg) -> String {
    match c {
        PMUCfg::Bufferize{ data_input_idx, data_output_idx, token_input_idx, token_output_idx, rank , storage_limit, evict_priority, accum_rank, repeat_count, repeat_rank, repeat_promotes, accum_reduces_t_st_level, token_promotes_t_st_level, parallel} => {
            let par_str = match parallel {
                Some(pc) => format!(
                    "tagged Valid ParallelConfig {{ n: {}, m: {}, rows_per_mgroup: {}, \
                     cols_per_chunk: {}, mode: {} }}",
                    pc.n, pc.m, pc.rows_per_mgroup, pc.cols_per_chunk,
                    if pc.is_l2b { "Linear_To_Blocked" } else { "Blocked_To_Linear" }
                ),
                None => "tagged Invalid".to_string(),
            };
            format!("tagged Valid (tagged Tag_Bufferize BufferizeConfig {{ \
                rank: {rk}, data_input_idx: {di}, token_output_idx: {to}, \
                token_input_idx: {ti}, data_output_idx: {do_}, \
                storage_limit: {sl}, evict_priority: {ep}, \
                accum_rank: {ar}, \
                repeat_cfg: RepeatConfig {{ count: {rc}, rank: {rrk}, promotes: {rp} }}, \
                parallel: {par}, \
                accum_reduces_t_st_level: {art}, token_promotes_t_st_level: {tpt}, \
                passthrough: False }})",
                rk  = bsv_u32(*rank),
                rrk = bsv_u32(*repeat_rank),
                di  = bsv_i32(*data_input_idx),
                to  = bsv_i32(*token_output_idx),
                ti  = bsv_i32(*token_input_idx),
                do_ = bsv_i32(*data_output_idx),
                sl  = bsv_u32(*storage_limit),
                ep  = format!("tagged Valid {}", bsv_u32(*evict_priority as u32)),
                ar  = bsv_maybe_u32(*accum_rank),
                rc  = *repeat_count,
                rp  = bsv_bool(*repeat_promotes),
                par = par_str,
                art = bsv_bool(*accum_reduces_t_st_level),
                tpt = bsv_bool(*token_promotes_t_st_level))
        },
    }
}

fn typename_from_template(t: &str) -> String {
    let mut s = t.replace('-', "_");
    if s.is_empty() || !s.chars().next().unwrap().is_ascii_alphabetic() { s.insert(0, 'T'); }
    s.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '_' }).collect::<String>()
}
fn tag_from_template(t: &str) -> String { format!("Tag_{}", typename_from_template(t)) }

// -------------------- PASS STRUCT --------------------

pub struct ConvertPackedToDynamicBluespecPass {
    pub bluespec_code: String,
    pub tile_size: usize,
    pub name: String,
    pub channel_map: HashMap<ChannelID, i32>,
}

impl ConvertPackedToDynamicBluespecPass {
    pub fn new(tile_size: usize, name: String) -> Self {
        let gen_bsv_path = Path::new(&name);
        if !gen_bsv_path.exists() { std::fs::create_dir(gen_bsv_path).unwrap(); }
        Self { bluespec_code: String::new(), tile_size, name, channel_map: HashMap::new() }
    }

    fn ensure_templates_exist(&self, templates: &[String]) {
        let dir = Path::new("examples/templates");
        for t in templates {
            let f = dir.join(format!("Reconfigurable_{}.bsv", t));
            if !f.exists() {
                panic!("Missing template {} — Reconfigurable_*.bsv templates are hand-maintained and must exist.", f.display());
            }
        }
        let any = dir.join("Reconfigurable_Any.bsv");
        if !any.exists() {
            panic!("Missing Reconfigurable_Any.bsv — the hand-maintained template files must exist.");
        }
    }

    // --------- node classifiers (for slot queues) ---------
    fn is_meta(n:&Box<dyn Node>)->bool{
        n.as_any().downcast_ref::<nodes::RepeatStatic>().is_some()
        || n.as_any().downcast_ref::<nodes::Broadcast>().is_some()
        || n.as_any().downcast_ref::<nodes::Flatten>().is_some()
        || n.as_any().downcast_ref::<nodes::Partition>().is_some()
        || n.as_any().downcast_ref::<nodes::Promote>().is_some()
        || n.as_any().downcast_ref::<nodes::Reassemble>().is_some()
        || n.as_any().downcast_ref::<nodes::EagerMerge>().is_some()
        || n.as_any().downcast_ref::<nodes::TiledReshape>().is_some()
        || n.as_any().downcast_ref::<nodes::TiledRetileStreamify>().is_some()
        || n.as_any().downcast_ref::<nodes::RetileStreamify>().is_some()
        || n.as_any().downcast_ref::<nodes::FlatmapCounter>().is_some()
        || n.as_any().downcast_ref::<nodes::Counter>().is_some()
        || n.as_any().downcast_ref::<nodes::Printer>().is_some()
        || n.as_any().downcast_ref::<nodes::Concatenate>().is_some()
        || n.as_any().downcast_ref::<nodes::Enumerate>().is_some()
        || n.as_any().downcast_ref::<nodes::ExpandRef>().is_some()
        || n.as_any().downcast_ref::<nodes::FlatMap>().is_some()
        || n.as_any().downcast_ref::<nodes::Filter>().is_some()
        || n.as_any().downcast_ref::<nodes::Rotate>().is_some()
        || n.as_any().downcast_ref::<nodes::Streamify>().is_some()
        || n.as_any().downcast_ref::<nodes::Parallelize>().is_some()
        || n.as_any().downcast_ref::<nodes::ParallelismRescale>().is_some()
        || n.as_any().downcast_ref::<nodes::ParallelHelper>().is_some()
        || n.as_any().downcast_ref::<nodes::ParallelSync>().is_some()
        || n.as_any().downcast_ref::<nodes::Deparallelize>().is_some()
        || n.as_any().downcast_ref::<nodes::Threshold>().is_some()
        || n.as_any().downcast_ref::<nodes::PromoteOuter>().is_some()
        || n.as_any().downcast_ref::<nodes::InlineOuterEnd>().is_some()
        || n.as_any().downcast_ref::<nodes::Reshape>().is_some()
        || n.as_any().downcast_ref::<nodes::Repeat>().is_some()
        || n.as_any().downcast_ref::<nodes::RepeatRef>().is_some()
        || n.as_any().downcast_ref::<nodes::AccumRetile>().is_some()
        || n.as_any().downcast_ref::<nodes::BigAccumRetile>().is_some()
    }
    fn is_compute(n:&Box<dyn Node>)->bool{
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() {
            return !map_is_matmul(m);
        }
        n.as_any().downcast_ref::<nodes::Accum>().is_some()
            || n.as_any().downcast_ref::<nodes::AccumBigTile>().is_some()
    }
    fn is_io(n:&Box<dyn Node>)->bool{
        n.as_any().downcast_ref::<nodes::AddressReader>().is_some()
        || n.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some()
        || n.as_any().downcast_ref::<nodes::RandomAddressReader>().is_some()
        || n.as_any().downcast_ref::<nodes::AddressWriter>().is_some()
        || n.as_any().downcast_ref::<nodes::RandomAddressWriter>().is_some()
        || n.as_any().downcast_ref::<nodes::MetaDataGen>().is_some()
        || n.as_any().downcast_ref::<nodes::SelectGen>().is_some()
    }
    fn is_pmu(n:&Box<dyn Node>)->bool{ n.as_any().downcast_ref::<nodes::Bufferize>().is_some() }
    fn is_matmul(n:&Box<dyn Node>)->bool{
        if n.as_any().downcast_ref::<nodes::MatmulT>().is_some() { return true; }
        if n.as_any().downcast_ref::<nodes::SystolicArray>().is_some() { return true; }
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() { return map_is_matmul(m); }
        false
    }

    pub fn convert_to_bluespec(&mut self, nodes: &Vec<Box<dyn Node>>, groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>, placement: &HashMap<usize, (usize, usize)>) {
        self.convert_to_bluespec_with_phases(nodes, groups, placement, None)
    }

    /// Like [`Self::convert_to_bluespec`], but ranks `order_index` by each
    /// group's derived phase index (`phase_of_context`, mapping context ->
    /// phase index) instead of its raw context number when one is given.
    /// Raw-context ranking only coincides with true phase execution order
    /// when contexts happen to be numbered in phase order already; a real
    /// topological reorder, or two contexts merged into one phase by cycle
    /// contraction (which must share a single order_index at any tile they
    /// both land on), need the actual derived mapping.
    pub fn convert_to_bluespec_with_phases(
        &mut self,
        nodes: &Vec<Box<dyn Node>>,
        groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
        placement: &HashMap<usize, (usize, usize)>,
        phase_of_context: Option<&HashMap<usize, usize>>,
    ) {
        // Normalize every group to one of the 4 canonical hardware tile templates:
        //   PMU  = PMU_3META_COMPUTE  [PMU, Meta, Meta, Meta, ElementWise]
        //   IO   = IO_3META           [IO, Meta, Meta, Meta]
        //   MMU  = MATMUL_0PRE_0POST  [Matmul]
        //   CU   = COMPUTE_DIRECT     [ElementWise, ElementWise, Meta]
        let groups: Vec<(String, Vec<usize>, Vec<NodeType>)> = groups.iter().map(|(gname, node_ids, nts)| {
            let canonical = if nts.iter().any(|n| matches!(n, NodeType::IO)) {
                Some(("IO_3META".to_string(),
                      vec![NodeType::IO, NodeType::Meta, NodeType::Meta, NodeType::Meta]))
            } else if nts.iter().any(|n| matches!(n, NodeType::Matmul)) {
                Some(("MATMUL_0PRE_0POST".to_string(),
                      vec![NodeType::Matmul, NodeType::ElementWise]))
            } else if nts.iter().any(|n| matches!(n, NodeType::PMU)) {
                Some(("PMU_3META_COMPUTE".to_string(),
                      vec![NodeType::PMU, NodeType::Meta, NodeType::Meta, NodeType::Meta, NodeType::ElementWise]))
            } else if nts.iter().any(|n| matches!(n, NodeType::ElementWise)) {
                Some(("COMPUTE_DIRECT".to_string(),
                      vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta]))
            } else if nts.iter().any(|n| matches!(n, NodeType::Meta)) {
                Some(("COMPUTE_DIRECT".to_string(),
                      vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta]))
            } else {
                None
            };
            match canonical {
                Some((new_name, new_nts)) => {
                    if &new_name != gname {
                        eprintln!("Normalizing group '{}' -> '{}' (canonical tile type)", gname, new_name);
                    }
                    (new_name, node_ids.clone(), new_nts)
                }
                _ => (gname.clone(), node_ids.clone(), nts.clone()),
            }
        }).collect();
        let groups = &groups;

        // Collect template idents & ensure they exist
        let mut seen = HashSet::new();
        let mut to_import: Vec<String> = Vec::new();
        for (gname, _, _) in groups.iter() {
            let ident = gname.replace('-', "_");
            if seen.insert(ident.clone()) { to_import.push(ident); }
        }
        self.ensure_templates_exist(&to_import);

        // Port assignment - delegates to port_assignment module
        let port_assignment = port_assignment::assign_ports(nodes, groups, MAX_PORTS);
        let ch_k = port_assignment.ch_to_port;
        let ch_to_dst = port_assignment.ch_to_dst;

        // Per-channel INPUT lane (the port a consumer reads from). Since source
        // output ports and destination input ports are now assigned
        // independently (see `port_assignment`), a cross-group channel's input
        // lane (`ch_to_dst`.1) may differ from its producer's output lane
        // (`ch_k`). Config builders therefore look up a node's *output*
        // channels in `ch_k` and its *input* channels in `in_lane`. Start from
        // `ch_k` and override every consumed channel with its arrival lane;
        // internal (same-tile) channels are identical in both maps.
        let in_lane: HashMap<ChannelID, u32> = {
            let mut m = ch_k.clone();
            for (ch, &(_, port)) in ch_to_dst.iter() {
                m.insert(ch.clone(), port);
            }
            m
        };

        // Diagnose orphaned input channels (inputs with no producer)
        {
            let mut all_outputs: HashSet<ChannelID> = HashSet::new();
            for n in nodes.iter() {
                for ch in n.get_outputs() { all_outputs.insert(ch); }
            }
            for (gi, (_, nids, _)) in groups.iter().enumerate() {
                for &nid in nids {
                    for ch in nodes[nid].get_inputs() {
                        if !all_outputs.contains(&ch) && !ch_k.contains_key(&ch) {
                            let desc = format!("{:?}", nodes[nid]).split('{').next().unwrap_or("?").trim().to_string();
                            eprintln!("WARNING: node {} ({}) in group {} has input {:?} with no producer in graph",
                                nid, desc, gi, ch);
                        }
                    }
                }
            }
        }

        // Compute primary compute type token for each group (for InstructionIdx.compute_type)
        let group_ctoks: Vec<String> = groups.iter().map(|(_, _, nts)| {
            if nts.iter().any(|n| matches!(n, NodeType::IO)) {
                "ComputeType_IO"
            } else if nts.iter().any(|n| matches!(n, NodeType::Matmul)) {
                "ComputeType_MMU"
            } else if nts.iter().any(|n| matches!(n, NodeType::PMU)) {
                "ComputeType_PMU"
            } else if nts.iter().any(|n| matches!(n, NodeType::ElementWise)) {
                "ComputeType_CU"
            } else {
                eprintln!("Warning: group with no IO/MMU/PMU/CU nodes, defaulting to ComputeType_PMU");
                "ComputeType_PMU"
            }.to_string()
        }).collect();

        // Build mapping from global group index to per-type stream ID
        // Each compute type has its own counter starting from 0
        let mut type_counters: HashMap<String, u32> = HashMap::new();
        let mut global_to_typed_sid: HashMap<usize, u32> = HashMap::new();
        
        for (sid, ctok) in group_ctoks.iter().enumerate() {
            let counter = type_counters.entry(ctok.clone()).or_insert(0);
            global_to_typed_sid.insert(sid, *counter);
            *counter += 1;
        }

        // Per-location order_index: at each (row,col), rank groups by their
        // derived phase index ascending when known (phase_of_context),
        // falling back to raw context ascending otherwise.
        match phase_of_context {
            Some(m) => println!(
                "order_index: ranking by derived phase_of_context ({} contexts mapped)",
                m.len()
            ),
            None => println!("order_index: no phase_of_context given, ranking by raw context number"),
        }
        let order_index_map: HashMap<usize, usize> = {
            let mut loc_groups: HashMap<(usize, usize), Vec<(usize, usize)>> = HashMap::new();
            for (sid, (_, node_ids, _)) in groups.iter().enumerate() {
                if let Some(&pos) = placement.get(&sid) {
                    let ctx = node_ids.iter()
                        .filter_map(|&nid| nodes[nid].get_meta().context)
                        .next()
                        .unwrap_or(0);
                    let rank_key = phase_of_context
                        .and_then(|m| m.get(&ctx))
                        .copied()
                        .unwrap_or(ctx);
                    loc_groups.entry(pos).or_default().push((rank_key, sid));
                }
            }
            let mut map = HashMap::new();
            for entries in loc_groups.values_mut() {
                entries.sort();
                // Entries sharing the same rank_key (i.e. contexts merged
                // into one phase by cycle contraction) get the same
                // order_index — they run together, as one phase — instead
                // of being split further by insertion order.
                let mut rank = 0usize;
                let mut last_key: Option<usize> = None;
                for &(key, sid) in entries.iter() {
                    if let Some(lk) = last_key {
                        if key != lk {
                            rank += 1;
                        }
                    }
                    map.insert(sid, rank);
                    last_key = Some(key);
                }
            }
            map
        };

        // Header — import Any + all template packages from ./templates path (add -p +:<name>/templates to bsc)
        let mut pkg = String::new();
        pkg.push_str("package PackedConfigs;\n");
        pkg.push_str("import Reconfigurable_Any::*;\n");
        // for t in &to_import { pkg.push_str(&format!("import Reconfigurable_{}::*;\n", t)); }
        pkg.push_str(
            "import SerDesInstruction::*;\n\
             import Types::*; import Parameters::*; import Configs::*; import Operation::*;\n\
             import Vector::*; import List::*; import StmtFSM::*;\n"
        );

        emit_vec_from_list_pad_helper(&mut pkg);

        // channels universe (channel_map retained for caller)
        let outs: HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_outputs()).collect();
        let ins:  HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_inputs()).collect();
        let all: HashSet<ChannelID> = ins.union(&outs).cloned().collect();
        self.channel_map = all.iter().enumerate().map(|(i, ch)| (ch.clone(), i as i32)).collect();
        
        // Group Configurations
        pkg.push_str("\n// Group Configurations\n");
        // Sidecar: map each group-external interconnect edge's destination
        // GlobalPortID (sid, compute_type, pid) back to its cross-simulator
        // correlation tag. Written to bluesim_channel_map.json below.
        let mut channel_map_entries: Vec<serde_json::Value> = Vec::new();
        for (sid, (gname, node_ids, nts)) in groups.iter().enumerate() {
            let mut ready_signal = false;
            let meta_by = collect_meta_cfg_for_group(nodes, node_ids, &ch_k, &in_lane);
            let comp_by = collect_compute_cfg_for_group(nodes, node_ids, &ch_k, &in_lane);
            let io_by   = collect_io_cfg_for_group(nodes, node_ids, &ch_k, &in_lane, &ch_to_dst, sid);
            let pmu_by  = collect_pmu_cfg_for_group(nodes, node_ids, &ch_k, &in_lane, sid);
            let mmu_by  = collect_mmu_cfg_for_group(nodes, node_ids, &ch_k, &ch_to_dst, sid);

            // queues by type
            let q_io: Vec<usize> = node_ids.iter().copied().filter(|&ix| Self::is_io(&nodes[ix])).collect();
            let q_meta: Vec<usize> = node_ids.iter().copied().filter(|&ix| Self::is_meta(&nodes[ix])).collect();
            let q_cu: Vec<usize> = node_ids.iter().copied().filter(|&ix| Self::is_compute(&nodes[ix])).collect();
            let q_pmu: Vec<usize> = node_ids.iter().copied().filter(|&ix| Self::is_pmu(&nodes[ix])).collect();
            let q_mmu: Vec<usize> = node_ids.iter().copied().filter(|&ix| Self::is_matmul(&nodes[ix])).collect();

            let (mut i_meta, mut i_cu, mut i_io, mut i_pmu, mut i_mmu) = (0usize, 0usize, 0usize, 0usize, 0usize);

            let mut fields: Vec<String> = Vec::new();
            let (mut cu_ctr, mut mu_ctr, mut io_ctr, mut pmu_ctr, mut mmu_ctr) = (1, 1, 1, 1, 1);

            // Emit fields IN THE ORDER of the template's NodeType list
            for nt in nts {
                match nt {
                    NodeType::Meta => {
                        let name = format!("mu{}", mu_ctr); mu_ctr += 1;
                        if i_meta < q_meta.len() {
                            let idx = q_meta[i_meta]; i_meta += 1;
                            let id  = nodes[idx].get_id();
                            
                            let cfg = if let Some(meta) = meta_by.get(&id) {
                                emit_meta_union(meta)
                            } else {
                                (format!("tagged Invalid /* missing meta cfg id {} */", id), false)
                            };
                            fields.push(format!("    {}: {},", name, cfg.0));
                            ready_signal = ready_signal || cfg.1;
                            // if i_io == 0 && i_pmu == 0 && i_mmu == 0 && i_cu == 0 && i_meta == 1 {
                            //     fields.push(format!("    ready: {},", bsv_bool(cfg.1)));
                            // }
                        } else {
                            fields.push(format!("    {}: tagged Invalid /* no meta node in group */,", name));
                        }
                    }
                    NodeType::ElementWise => {
                        let name = format!("cu{}", cu_ctr); cu_ctr += 1;
                        if i_cu < q_cu.len() {
                            let idx = q_cu[i_cu]; i_cu += 1;
                            let id  = nodes[idx].get_id();
                            let cfg = if let Some(cc) = comp_by.get(&id) {
                                emit_compute_union(cc)
                            } else {
                                format!("tagged Invalid /* missing compute cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
                            // if i_io == 0 && i_pmu == 0 && i_mmu == 0 && i_cu == 1 && i_meta == 0 {
                            //     fields.push(format!("    ready: False,"));
                            // }
                        } else {
                            fields.push(format!("    {}: tagged Invalid /* no compute node in group */,", name));
                        }
                    }
                    NodeType::PMU => {
                        let name = format!("pmu{}", pmu_ctr); pmu_ctr += 1;
                        if i_pmu < q_pmu.len() {
                            let idx = q_pmu[i_pmu]; i_pmu += 1;
                            let id  = nodes[idx].get_id();
                            let cfg = if let Some(cc) = pmu_by.get(&id) {
                                emit_pmu_union(cc)
                            } else {
                                format!("tagged Invalid /* missing pmu cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
                            // fields.push(format!("    ready: False,"));
                        } else {
                            fields.push(format!("    {}: tagged Invalid /* no pmu node in group */,", name));
                        }
                    }
                    NodeType::Matmul => {
                        let name = format!("mmu{}", mmu_ctr); mmu_ctr += 1;
                        if i_mmu < q_mmu.len() {
                            let idx = q_mmu[i_mmu]; i_mmu += 1;
                            let id  = nodes[idx].get_id();
                            let cfg = if let Some(cc) = mmu_by.get(&id) {
                                match cc {
                                    MMUCfg::BinaryMap{lhs_idx, rhs_idx, out_idx} => {
                                        let ins = bsv_list(&[bsv_i32(*lhs_idx), bsv_i32(*rhs_idx)]);
                                        format!("tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ opc: ADD_BF16, input_idx: vecFromListPad({}, 0), output_idx: {} }})",
                                                ins, bsv_i32(*out_idx))
                                    }
                                    MMUCfg::GemmNode {
                                        a_input_idx, b_input_idx, c_input_idx,
                                        a_output_idx, b_output_idx, c_output_idx,
                                        num_weight_loads, size, is_left, is_top,
                                    } => {
                                        format!("tagged Valid (tagged Tag_GemmNode GemmNodeConfig {{ a_input_idx: {}, b_input_idx: {}, c_input_idx: {}, a_output_idx: {}, b_output_idx: {}, c_output_idx: {}, num_weight_loads: {}, size: {}, is_left: {}, is_top: {} }})",
                                            bsv_i32(*a_input_idx), bsv_i32(*b_input_idx), bsv_i32(*c_input_idx),
                                            bsv_i32(*a_output_idx), bsv_i32(*b_output_idx), bsv_i32(*c_output_idx),
                                            bsv_i32(*num_weight_loads), bsv_i32(*size),
                                            bsv_bool(*is_left), bsv_bool(*is_top))
                                    }
                                }
                            } else {
                                format!("tagged Invalid /* missing mmu cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
                        } else {
                            fields.push(format!("    {}: tagged Invalid /* no mmu node in group */,", name));
                        }
                    }
                    NodeType::IO => {
                        let name = format!("io{}", io_ctr); io_ctr += 1;
                        if i_io < q_io.len() {
                            let idx = q_io[i_io]; i_io += 1;
                            let id  = nodes[idx].get_id();
                            let cfg = if let Some(ic) = io_by.get(&id) {
                                emit_io_union(ic)
                            } else {
                                (format!("tagged Invalid /* missing IO cfg id {} */", id), false)
                            };
                            fields.push(format!("    {}: {},", name, cfg.0));
                            ready_signal = ready_signal || cfg.1;
                            // fields.push(format!("    ready: {},", bsv_bool(cfg.1)));
                        } else {
                            fields.push(format!("    {}: tagged Invalid /* no IO node in group */,", name));
                        }
                    }
                }
            }

            // targets vector of size MAX_PORTS, indexed by this group's OUTPUT port id (k)
            // Include: (1) edges to other groups (dg != sid)
            //          (2) back-edges: edges where dg == sid BUT the edge crosses group boundary
            // Exclude: purely internal edges (both nodes in same group, edge stays internal)
            // node index -> group id
            let mut node_to_group: HashMap<usize, usize> = HashMap::new();
            for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
                for &nid in node_ids {
                    node_to_group.insert(nid, gid);
                }
            }

            // node index -> position within its group. MUST use the same
            // canonical hardware-stage order as port_assignment::assign_ports
            // (raw node_ids reflects packing-time insertion order, not the
            // template's fixed role sequence -- see canonical_stage_order),
            // or a same-group self-loop/backedge can be misclassified as a
            // purely-internal edge and silently dropped from `targets`.
            let mut node_to_pos: HashMap<usize, usize> = HashMap::new();
            for (_gid, (_, node_ids, group_nts)) in groups.iter().enumerate() {
                for (pos, &nid) in port_assignment::canonical_stage_order(nodes, node_ids, group_nts).iter().enumerate() {
                    node_to_pos.insert(nid, pos);
                }
            }

            // channel -> consumer node index (single-consumer)
            let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
            for (i, n) in nodes.iter().enumerate() {
                for ch in n.get_inputs() {
                    if ch_consumer.insert(ch.clone(), i).is_some() {
                        panic!("Channel {:?} has multiple consumers", ch);
                    }
                }
            }
            let mut targets_slots: Vec<String> = vec!["tagged Invalid".to_string(); MAX_PORTS as usize];

            for &pidx in node_ids {
                for ch in nodes[pidx].get_outputs() {
                    // only edges that actually have a consumer can be routed
                    let Some(&cidx) = ch_consumer.get(&ch) else { continue; };

                    let Some(&dg) = node_to_group.get(&cidx) else { continue; };

                    // include if cross-group OR same-group backedge/self-loop
                    let include = if dg != sid {
                        true
                    } else {
                        // same group: backedge iff producer pos >= consumer pos
                        let ppos = *node_to_pos.get(&pidx).expect("missing producer pos");
                        let cpos = *node_to_pos.get(&cidx).expect("missing consumer pos");
                        ppos >= cpos
                    };

                    if !include { continue; }

                    // group-port edges MUST have a port/color from port_assignment
                    let k = *ch_k.get(&ch).expect("missing port for group edge");
                    assert!(k < MAX_PORTS, "port_assignment produced out-of-range port {}", k);

                    let &(dst_gid, dst_pid) = ch_to_dst.get(&ch).expect("missing dst for group edge");
                    debug_assert_eq!(dst_gid, dg);

                    let slot = &mut targets_slots[k as usize];
                    if *slot != "tagged Invalid" {
                        panic!("two group edges share output port {} in group {}", k, sid);
                    }

                    let typed_sid = global_to_typed_sid[&dg];
                    // Embed the target's physical location so the scheduler no longer needs a
                    // sid->location table; placement maps group id -> (row, col).
                    let &(drow, dcol) = placement.get(&dg)
                        .unwrap_or_else(|| panic!("target group {} (from group {}) has no placement", dg, sid));
                    *slot = format!(
                        "tagged Valid TargetLoc{{ gpid: GlobalPortID{{ sid: StreamID{{ id:{}, compute_type:{} }}, pid: {} }}, location: Location{{ x: fromInteger({}), y: fromInteger({}) }} }}",
                        typed_sid, group_ctoks[dg], dst_pid, dcol, drow
                    );

                    // Record the destination GlobalPortID -> correlation tag so
                    // bluesim interconnect flits (which carry dst sid/ct/pid) can
                    // be matched back to dfsim edges by corr_key.
                    channel_map_entries.push(serde_json::json!({
                        "dst_sid": typed_sid,
                        "dst_ct": group_ctoks[dg],
                        "dst_pid": dst_pid,
                        "corr_key": crate::hwsim::graph::channel_provenance::corr_key(&ch),
                        "channel_id": format!("{:?}", ch),
                        "src_gid": sid,
                        "dst_gid": dg,
                    }));
                }
            }

            let targets_list = bsv_list(&targets_slots);

            let typed_sid = global_to_typed_sid[&sid];
            fields.push(format!("    id: StreamID{{ id:{}, compute_type: {} }},", typed_sid, group_ctoks[sid]));
            fields.push(format!("    targets: vecFromListPad({}, tagged Invalid),", targets_list));
            fields.push(format!("    ready: {},", bsv_bool(ready_signal)));
            if let Some(&(row, col)) = placement.get(&sid) {
                fields.push(format!(
                    "    placement: tagged Valid Location{{ x: fromInteger({}), y: fromInteger({}) }},",
                    col, row
                ));
            } else {
                fields.push("    placement: tagged Invalid,".to_string());
            }
            let oi = order_index_map.get(&sid).copied().unwrap_or(0);
            fields.push(format!("    order_index: {}", oi));

            pkg.push_str(&format!(
                "Reconfigurable{}_Config config_{} = Reconfigurable{}_Config {{\n{}\n }};\n",
                gname.replace('-', "_"), sid, gname.replace('-', "_"), fields.join("\n")
            ));
        }

        // Build emission order: sorted by context ascending (lowest first),
        // then by original index for stability within the same context.
        let mut emit_order: Vec<usize> = (0..groups.len()).collect();
        emit_order.sort_by(|&a, &b| {
            let ctx_a = groups[a].1.iter()
                .filter_map(|&nid| nodes[nid].get_meta().context)
                .next().unwrap_or(0);
            let ctx_b = groups[b].1.iter()
                .filter_map(|&nid| nodes[nid].get_meta().context)
                .next().unwrap_or(0);
            ctx_a.cmp(&ctx_b).then_with(|| a.cmp(&b))
        });

        // Smoke encoder (block in chunks of 16 to keep case stmts small)
        let num = groups.len() as u32;
        let block: u32 = 16;
        let nblocks = (num + block - 1) / block;

        let mut outer = String::new();
        for b in 0..nblocks {
            let start = (b * block) as usize;
            let end = ((b + 1) * block).min(num) as usize;

            let mut inner = String::new();
            for (i, &k) in emit_order[start..end].iter().enumerate() {
                inner.push_str(&format!(
                    "  {}: encoder.writeInstruction(tagged {} config_{});\n",
                    i,
                    tag_from_template(&groups[k].0),
                    k
                ));
            }

            outer.push_str(&format!(
                "  {}: case (j)\n{}  default: noAction;\n  endcase\n",
                b, inner
            ));
        }

        let smoke = format!(r#"
(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / {block}; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % {block}; endfunction
  mkAutoFSM(seq
    while (idx < {num})
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
{outer}        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..{num})"); $finish(0); endaction
  endseq);
endmodule
endpackage
"#, block=block, num=num, outer=outer);
        pkg.push_str(&smoke);

        std::fs::write(format!("{}/PackedConfigs.bsv", self.name), pkg).unwrap();

        // Cross-simulator correlation sidecar: destination GlobalPortID ->
        // corr_key for every group-external interconnect edge.
        let channel_map_doc = serde_json::json!({ "edges": channel_map_entries });
        if let Ok(s) = serde_json::to_string_pretty(&channel_map_doc) {
            let _ = std::fs::write(format!("{}/bluesim_channel_map.json", self.name), s);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn emit_promote_outer_meta_uses_two_input_vector() {
        let (cfg, out_bool) = emit_meta_union(&MetaCfg::PromoteOuterMeta {
            input_idx: [0, 3],
            output_idx: 2,
        });

        assert_eq!(
            cfg,
            "tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(3, Nil)), 0), output_idx: 2 })"
        );
        assert!(!cfg.contains("delayed_input_idx"));
        assert!(!out_bool);
    }
}
