// packed_codegen.rs
// Runs AFTER templates exist.
// Emits ONLY: ./PackedConfigs.bsv
// Assumes:    ./templates/Reconfigurable_*.bsv and Reconfigurable_Any.bsv exist.

use std::path::Path;
use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::hwsim::graph::function::TypelessFunction;
use crate::hwsim::{
    graph::tile::to_usize_vec,
    graph::{nodes, nodes::Node},
    passes::nodetype::NodeType,
};

const MAX_PORTS: u32 = 4;

// -------------------- Meta CFG --------------------
#[derive(Clone, Debug)]
pub enum MetaCfg {
    AccumRetile { rank: u32, input_idx: i32, output_idx: i32 },
    Broadcast   { input_idx: i32, output_idx: Vec<Option<u32>> },
    Flatten     { input_idx: i32, output_idx: i32, rank: u32 },
    Partition   { input_idx: u32, sel_idx: u32, output_idx: Vec<Option<u32>>, min_sel_idx: i32 },
    Promote     { input_idx: i32, output_idx: i32, rank: u32 },
    Reassemble  { input_idx: Vec<Option<u32>>, output_idx: u32, num_inputs: u32,
                  sel_fifo_idx: u32, idx_lo: u32, idx_hi: u32, partition_indices: Vec<i32> },
    RepeatStatic{ input_idx: i32, output_idx: i32, num_repeats: i32 },
    TiledReshape{ chunk_size: i32, num_cols: i32, num_rows: i32, pad_value: Option<i64>, input_idx: i32, output_idx: i32 },
    RetileStreamify{ filter_mask: bool, split_row: bool, input_idx: i32, output_idx: i32 },
    FlatMapCounter{ input_idx: i32, output_idx: i32 },
    // These are for debugging in hardware, don't exist in STEP
    Counter{}, 
    Printer{},
}

pub fn collect_meta_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,
) -> HashMap<usize, MetaCfg> {
    let mut m = HashMap::new();
    for &idx in node_ids {
        let n  = &nodes[idx];
        let id = n.get_id();

        if let Some(rt) = n.as_any().downcast_ref::<nodes::RepeatStatic>() {
            let ii = *ch_k.get(&rt.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rt.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RepeatStatic{ input_idx: ii as i32, output_idx: oo as i32, num_repeats: rt.count as i32 });
            continue;
        }
        if let Some(bc) = n.as_any().downcast_ref::<nodes::Broadcast>() {
            let ii = *ch_k.get(&bc.get_inputs()[0]).unwrap_or(&0) as i32;
            let outs = bc.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Broadcast{ input_idx: ii as i32, output_idx: outs });
            continue;
        }
        if let Some(fl) = n.as_any().downcast_ref::<nodes::Flatten>() {
            let ii = *ch_k.get(&fl.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&fl.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::Flatten{ input_idx: ii as i32, output_idx: oo as i32, rank: fl.ranks[0] as u32 });
            continue;
        }
        if let Some(pm) = n.as_any().downcast_ref::<nodes::Promote>() {
            let ii = *ch_k.get(&pm.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&pm.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::Promote{ input_idx: ii as i32, output_idx: oo as i32, rank: pm.rank as u32 });
            continue;
        }
        if let Some(pt) = n.as_any().downcast_ref::<nodes::Partition>() {
            let ii = *ch_k.get(&pt.get_inputs()[0]).expect("port missing") as u32;
            let ss = *ch_k.get(&pt.get_inputs()[1]).expect("port missing") as u32;
            let outs = pt.get_outputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            m.insert(id, MetaCfg::Partition{ input_idx: ii, sel_idx: ss, output_idx: outs, min_sel_idx: pt.min_sel_idx as i32 });
            continue;
        }
        if let Some(pt) = n.as_any().downcast_ref::<nodes::FlatmapCounter>() {
            let ii = *ch_k.get(&pt.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&pt.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::FlatMapCounter{ input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(ra) = n.as_any().downcast_ref::<nodes::Reassemble>() {
            let inputs  = ra.get_inputs().iter().map(|ch| ch_k.get(ch).cloned().map(|v| v as u32)).collect();
            let out_idx = *ch_k.get(&ra.get_outputs()[0]).unwrap_or(&0) as u32;
            m.insert(id, MetaCfg::Reassemble{
                input_idx: inputs,
                output_idx: out_idx,
                num_inputs: ra.inputs.len() as u32,
                sel_fifo_idx: (ra.inputs.len()-1) as u32,
                idx_lo: ra.idx_lo as u32,
                idx_hi: ra.idx_hi as u32,
                partition_indices: ra.partition_indices.iter().map(|&x| x as i32).collect(),
            });
            continue;
        }
        if let Some(tr) = n.as_any().downcast_ref::<nodes::TiledReshape>() {
            let ii = *ch_k.get(&tr.get_inputs()[0]).expect("port missing") as i32;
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
            let ii = *ch_k.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RetileStreamify{ filter_mask: rs.filter_mask.is_some(), split_row: rs.split_row, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(rs) = n.as_any().downcast_ref::<nodes::RetileStreamify>() {
            let ii = *ch_k.get(&rs.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&rs.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MetaCfg::RetileStreamify{ filter_mask: rs.filter_mask.is_some(), split_row: rs.split_row, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
        if let Some(ar) = n.as_any().downcast_ref::<nodes::AccumBigTile>() {
            let ii = *ch_k.get(&ar.get_inputs()[0]).expect("port missing") as u32;
            let oo = *ch_k.get(&ar.get_outputs()[0]).expect("port missing") as u32;
            m.insert(id, MetaCfg::AccumRetile{ rank: ar.rank as u32, input_idx: ii as i32, output_idx: oo as i32 });
            continue;
        }
    }
    m
}

// -------------------- IO CFG --------------------
#[derive(Clone, Debug)]
pub enum IOCfg {
    ARLinear   { output_idx: i32, tensor_shape: Vec<usize>, out_shape: Vec<usize>, stride: Vec<usize>, transposed: bool, file_path_id: i32 },
    ARDynamic  { output_idx: i32, pulse_in_idx: i32, tensor_shape: Vec<usize>, out_shape: Vec<usize>, stride: Vec<usize>, transposed: bool, file_path_id: i32 },
    ARRandom   { output_idx: i32, addr_in_idx: i32, transposed: bool, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 },

    // Writers
    AWLinear   { input_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 },
    AWRandom   { input_data_idx: i32, input_addr_idx: i32, tensor_shape: Vec<usize>, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 },

    // SelectGen / MetaDataGen
    SG          { output_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 },
    MetaDataGen { output_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 },
}

pub fn collect_io_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,
    ch_to_dst: &HashMap<dam::channel::ChannelID,(usize,u32)>,   // (group_sid, port)
    this_sid: usize,
) -> HashMap<usize, IOCfg> {
    let mut m = HashMap::new();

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
            let oo = *ch_k.get(&ar.get_outputs()[0]).unwrap() as i32;
            m.insert(id, IOCfg::ARLinear{
                output_idx: oo,
                tensor_shape: to_usize_vec(&ar.tensor_shape_tiled).unwrap(),
                out_shape:   to_usize_vec(&ar.out_shape_tiled).unwrap(),
                stride:      to_usize_vec(&ar.stride_tiled).unwrap(),
                transposed:  ar.transposed_read,
                file_path_id: ar.file_path_id as i32
            });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::AddressReaderRef>() {
            let oo = *ch_k.get(&dl.get_outputs()[0]).unwrap() as i32;
            let pulse_i = *ch_k.get(&dl.get_inputs()[0]).unwrap() as i32;
            m.insert(id, IOCfg::ARDynamic{
                output_idx: oo, pulse_in_idx: pulse_i,
                tensor_shape: to_usize_vec(&dl.tensor_shape_tiled).unwrap(),
                out_shape:   to_usize_vec(&dl.out_shape_tiled).unwrap(),
                stride:      to_usize_vec(&dl.stride_tiled).unwrap(),
                transposed:  dl.transposed_read,
                file_path_id: dl.file_path_id as i32
            });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::RandomAddressReader>() {
            let oo = *ch_k.get(&dl.get_outputs()[0]).unwrap() as i32;
            let address_i = *ch_k.get(&dl.get_inputs()[0]).unwrap() as i32;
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
            let i1 = *ch_k.get(&aw.get_inputs()[0]).unwrap() as i32;
            m.insert(id, IOCfg::AWLinear{
                input_idx: i1,
                tensor_shape: to_usize_vec(&aw.tensor_shape_tiled).unwrap(),
                file_path_id: aw.file_path_id as i32
            });
            continue;
        }
        if let Some(aw) = n.as_any().downcast_ref::<nodes::RandomAddressWriter>() {
            let i0 = *ch_k.get(&aw.get_inputs()[0]).unwrap() as i32;
            let i1 = *ch_k.get(&aw.get_inputs()[1]).unwrap() as i32;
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
            let oo = *ch_k.get(&sg.get_outputs()[0]).unwrap() as i32;
            let (_sid,_tp) = pick_target(n);
            m.insert(id, IOCfg::SG{
                output_idx: oo,
                tensor_shape: to_usize_vec(&sg.tensor_shape_tiled.clone().unwrap()).unwrap(),
                file_path_id: sg.file_path_id as i32
            });
            continue; 
        }
        if let Some(md) = n.as_any().downcast_ref::<nodes::MetaDataGen>() {
            let oo = *ch_k.get(&md.get_outputs()[0]).unwrap() as i32;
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
    ch_k: &HashMap<ChannelID,u32>,
) -> HashMap<usize, ComputeCfg> {
    let mut m = HashMap::new();
    for &idx in node_ids {
        let n  = &nodes[idx];
        let id = n.get_id();

        if let Some(u) = n.as_any().downcast_ref::<nodes::Map>() {
            if map_is_matmul(u) { continue; }
            let opc = opcode_tok(&u.func.operations[0].0).to_string();
            if n.get_inputs().len() == 1 {   
                let ii = *ch_k.get(&u.get_inputs()[0]).expect("port missing") as i32;
                let oo = *ch_k.get(&u.get_outputs()[0]).expect("port missing") as i32;
                let constant = extract_constant_from_typeless(&u.func);
                m.insert(id, ComputeCfg::UnaryMap{ opc_tok: opc, input_idx: ii, output_idx: oo, constant: constant });
                continue;
            } else if n.get_inputs().len() == 2 {
                let i0 = *ch_k.get(&u.get_inputs()[0]).expect("port missing") as i32;
                let i1 = *ch_k.get(&u.get_inputs()[1]).expect("port missing") as i32;
                let oo = *ch_k.get(&u.get_outputs()[0]).expect("port missing") as i32;
                m.insert(id, ComputeCfg::BinaryMap{ opc_tok: opc, input_idx: [i0,i1], output_idx: oo });
                continue;
            }
        }
        if let Some(a) = n.as_any().downcast_ref::<nodes::Accum>() {
            let ii = *ch_k.get(&a.get_inputs()[0]).expect("port missing") as i32;
            let oo = *ch_k.get(&a.get_outputs()[0]).expect("port missing") as i32;
            let opc = opcode_tok(&a.fold.operations[0].0).to_string();
            m.insert(id, ComputeCfg::Accum{ opc_tok: opc, rank: a.rank as u32, input_idx: ii, output_idx: oo });
            continue;
        }
        if let Some(abt) = n.as_any().downcast_ref::<nodes::AccumBigTile>() {
            let main_i = *ch_k.get(&abt.get_inputs()[0]).expect("port missing") as i32;
            let part_i = *ch_k.get(&abt.get_inputs()[1]).expect("port missing") as i32;
            let opc = opcode_tok(&abt.fold.operations[0].0).to_string();
            m.insert(id, ComputeCfg::AccumBigTile{
                opc_tok: opc, rank: abt.rank as u32,
                input_idx: main_i, partial_input_idx: part_i,
                partial_output_idx: 0, output_idx: 1
            });
            continue;
        }
    }
    m
}

// -------------------- PMU CFG --------------------
#[derive(Clone, Debug)]
pub enum PMUCfg {
    Bufferize {
        data_input_idx:  i32,
        data_output_idx: i32,
        token_input_idx: i32,
        token_output_idx:i32,
        rank:            u32,
    },
}

pub fn collect_pmu_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>, _sid: usize,
) -> HashMap<usize, PMUCfg> {
    let mut m = HashMap::new();
    for &idx in node_ids {
        let n = &nodes[idx];
        let id = n.get_id();
        if let Some(b) = n.as_any().downcast_ref::<nodes::Bufferize>() {
            let di = *ch_k.get(&b.get_inputs()[0]).expect("port missing") as i32;
            let do_ = *ch_k.get(&b.get_outputs()[1]).expect("port missing") as i32;

            let ti = *ch_k.get(&b.get_inputs()[1]).expect("port missing") as i32;
            let to = *ch_k.get(&b.get_outputs()[0]).expect("port missing") as i32;
            let rk = b.rank as u32;

            m.insert(id, PMUCfg::Bufferize{
                data_input_idx: di,
                data_output_idx: do_,
                token_input_idx: ti,
                token_output_idx: to,
                rank: rk,
            });
        }
    }
    m
}

// -------------------- MMU (Matmul) CFG --------------------
#[derive(Clone, Debug)]
pub enum MMUCfg {
    Matmul { lhs_idx: i32, rhs_idx: i32, out_idx: i32 },
}

pub fn collect_mmu_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>, _sid: usize,
) -> HashMap<usize, MMUCfg> {
    let mut m = HashMap::new();

    for &idx in node_ids {
        let n = &nodes[idx];
        let id = n.get_id();

        if let Some(mm) = n.as_any().downcast_ref::<nodes::MatmulT>() {
            let lhs = *ch_k.get(&mm.get_inputs()[0]).expect("port missing") as i32;
            let rhs = *ch_k.get(&mm.get_inputs()[1]).expect("port missing") as i32;
            let out = *ch_k.get(&mm.get_outputs()[0]).expect("port missing") as i32;
            m.insert(id, MMUCfg::Matmul { lhs_idx: lhs, rhs_idx: rhs, out_idx: out });
            continue;
        }

        if let Some(map) = n.as_any().downcast_ref::<nodes::Map>() {
            if map_is_matmul(map) && map.func.n_inputs == 2 && !map.func.operations.is_empty() {
                let lhs = *ch_k.get(&map.get_inputs()[0]).expect("port missing") as i32;
                let rhs = *ch_k.get(&map.get_inputs()[1]).expect("port missing") as i32;
                let out = *ch_k.get(&map.get_outputs()[0]).expect("port missing") as i32;
                m.insert(id, MMUCfg::Matmul { lhs_idx: lhs, rhs_idx: rhs, out_idx: out });
                continue;
            }
        }
    }
    m
}

// -------------------- EDGE/PORT ASSIGNMENT --------------------

#[derive(Clone, Copy, Debug)]
struct End { prod: Option<usize>, cons: Option<usize> }

fn build_ends(
    nodes: &[Box<dyn Node>],
    node_ids_all: &[usize],
) -> HashMap<ChannelID, End> {
    let mut ends: HashMap<ChannelID, End> = HashMap::new();

    for &nid in node_ids_all {
        let n = &nodes[nid];
        for ch in n.get_outputs() {
            ends.entry(ch.clone())
                .and_modify(|e| e.prod = Some(nid))
                .or_insert(End { prod: Some(nid), cons: None });
        }
        for ch in n.get_inputs() {
            ends.entry(ch.clone())
                .and_modify(|e| e.cons = Some(nid))
                .or_insert(End { prod: None, cons: Some(nid) });
        }
    }
    ends
}

fn seed_specials(
    nodes: &[Box<dyn Node>],
    node_ids_all: &[usize],
    ends: &HashMap<ChannelID, End>,
    max_ports: u32,
    used_out: &mut HashMap<usize,u32>,
    used_in:  &mut HashMap<usize,u32>,
    ch_k: &mut HashMap<ChannelID,u32>,
) {
    // Partition: reserve [0..m-1] on PT output/consumer side
    for &nid in node_ids_all {
        if let Some(pt) = nodes[nid].as_any().downcast_ref::<nodes::Partition>() {
            let m = pt.get_outputs().len() as u32;
            assert!(m <= max_ports, "Partition needs {} ports (> MAX_PORTS={})", m, max_ports);
            let reserved: Vec<u32> = (0..m).collect();
            for ch in pt.get_outputs() {
                let other = ends.get(&ch).and_then(|e| e.cons).expect("Partition output must have a consumer inside set");
                let mut chosen = None;
                for &k in &reserved {
                    let bit = 1u32 << k;
                    let out_m = used_out.entry(nid ).or_insert(0);
                    let in_m  = used_in .entry(other).or_insert(0);
                    if (*out_m & bit)==0 && (*in_m & bit)==0 {
                        *out_m |= bit; *in_m |= bit; chosen = Some(k); break;
                    }
                }
                if let Some(k) = chosen {
                    ch_k.insert(ch.clone(), k);
                } else {
                    let k0 = reserved[0];
                    let bit0 = 1u32 << k0;
                    *used_out.entry(nid).or_insert(0) &= !bit0;
                    let in_m = used_in.entry(other).or_insert(0);
                    if (*in_m & bit0)==0 {
                        *used_out.entry(nid).or_insert(0) |= bit0; *in_m |= bit0;
                        ch_k.insert(ch.clone(), k0);
                    } else {
                        panic!("Partition seeding failed to free a reserved port");
                    }
                }
            }
        }
    }

    // Reassemble: reserve [0..m-1] on producer/RA-input side
    for &nid in node_ids_all {
        if let Some(ra) = nodes[nid].as_any().downcast_ref::<nodes::Reassemble>() {
            let m = ra.get_inputs().len() as u32;
            assert!(m <= max_ports, "Reassemble needs {} ports (> MAX_PORTS={})", m, max_ports);
            let reserved: Vec<u32> = (0..m).collect();
            for ch in ra.get_inputs() {
                let other = ends.get(&ch).and_then(|e| e.prod).expect("Reassemble input must have a producer inside set");
                let mut chosen = None;
                for &k in &reserved {
                    let bit = 1u32 << k;
                    let out_m = used_out.entry(other).or_insert(0);
                    let in_m  = used_in .entry(nid  ).or_insert(0);
                    if (*out_m & bit)==0 && (*in_m & bit)==0 {
                        *out_m |= bit; *in_m |= bit; chosen = Some(k); break;
                    }
                }
                if let Some(k) = chosen {
                    ch_k.insert(ch.clone(), k);
                } else {
                    let k0 = reserved[0];
                    let bit0 = 1u32 << k0;
                    *used_in.entry(nid).or_insert(0) &= !bit0;
                    let out_m = used_out.entry(other).or_insert(0);
                    if (*out_m & bit0)==0 {
                        *out_m |= bit0; *used_in.entry(nid).or_insert(0) |= bit0;
                        ch_k.insert(ch.clone(), k0);
                    } else {
                        panic!("Reassemble seeding failed to free a reserved port");
                    }
                }
            }
        }
    }

    
}

fn finalize_single_ended(
    ends: &HashMap<ChannelID, End>,
    max_ports: u32,
    used_out: &mut HashMap<usize,u32>,
    used_in:  &mut HashMap<usize,u32>,
    ch_k: &mut HashMap<ChannelID,u32>,
) {
    for (ch, _e) in ends {
        if ch_k.contains_key(ch) { continue; } // NOTE: Rust: contains_key
    }
    // Fix: rewrite loop with contains_key
    for (ch, e) in ends {
        if ch_k.contains_key(ch) { continue; }
        match (e.prod, e.cons) {
            (Some(p), None) => {
                let mut assigned = false;
                for k in 0..max_ports {
                    let bit = 1u32 << k;
                    let out_mask = *used_out.get(&p).unwrap_or(&0);
                    if (out_mask & bit) != 0 { continue; }
                    used_out.entry(p).and_modify(|m| *m |= bit).or_insert(bit);
                    ch_k.insert(ch.clone(), k);
                    assigned = true;
                    break;
                }
                if !assigned {
                    panic!("No free port on single-ended producer node {} for {:?}", p, ch);
                }
            }
            (None, Some(c)) => {
                let mut assigned = false;
                for k in 0..max_ports {
                    let bit = 1u32 << k;
                    let in_mask = *used_in.get(&c).unwrap_or(&0);
                    if (in_mask & bit) != 0 { continue; }
                    used_in.entry(c).and_modify(|m| *m |= bit).or_insert(bit);
                    ch_k.insert(ch.clone(), k);
                    assigned = true;
                    break;
                }
                if !assigned {
                    panic!("No free port on single-ended consumer node {} for {:?}", c, ch);
                }
            }
            _ => { }
        }
    }
}

pub fn assign_edge_ports(
    nodes: &[Box<dyn Node>],
    node_ids_all: &[usize],
    max_ports: u32,
) -> HashMap<ChannelID,u32> {
    use std::cmp::Reverse;

    let ends = build_ends(nodes, node_ids_all);

    let mut used_out: HashMap<usize,u32> = HashMap::new(); // bitmasks
    let mut used_in : HashMap<usize,u32> = HashMap::new();
    let mut ch_k: HashMap<ChannelID,u32> = HashMap::new();

    // A) seed hard nodes (Reassemble / Partition)
    seed_specials(nodes, node_ids_all, &ends, max_ports, &mut used_out, &mut used_in, &mut ch_k);

    // B) greedy for remaining bi-ended edges (incl. self-loops), high-degree-first
    let mut bi_edges: Vec<_> = ends.iter()
        .filter_map(|(ch, e)| if e.prod.is_some() && e.cons.is_some() && !ch_k.contains_key(ch) { Some(ch.clone()) } else { None })
        .collect();

    bi_edges.sort_by_key(|ch| {
        let e = &ends[ch];
        let p = e.prod.unwrap();
        let c = e.cons.unwrap();
        Reverse(
            nodes[p].get_inputs().len() + nodes[p].get_outputs().len()
          + nodes[c].get_inputs().len() + nodes[c].get_outputs().len()
        )
    });

    for ch in bi_edges {
        let e = ends.get(&ch).unwrap();
        let p = e.prod.unwrap();
        let c = e.cons.unwrap();

        let out_m = used_out.entry(p).or_insert(0);
        let in_m  = used_in .entry(c).or_insert(0);

        let mut placed = None;
        for k in 0..max_ports {
            let bit = 1u32 << k;
            if (*out_m & bit)==0 && (*in_m & bit)==0 { *out_m|=bit; *in_m|=bit; placed=Some(k); break; }
        }
        if let Some(k)=placed { ch_k.insert(ch, k); }
        else {
            let k0 = 0u32;
            let bit0 = 1u32 << k0;
            *out_m &= !bit0;
            if (*in_m & bit0)==0 {
                *out_m |= bit0; *in_m |= bit0; ch_k.insert(ch, k0);
            } else {
                panic!("Need > {} ports at (prod={}, cons={})", max_ports, p, c);
            }
        }
    }

    // C) single-ended edges
    finalize_single_ended(&ends, max_ports, &mut used_out, &mut used_in, &mut ch_k);

    // D) guarantee coverage
    debug_assert_eq!(ch_k.len(), ends.len(), "Every channel end must be assigned a port");
    if ch_k.len() != ends.len() {
        for ch in ends.keys() {
            if !ch_k.contains_key(ch) {
                let e = ends.get(ch).unwrap();
                panic!("Unassigned channel {:?} with endpoints prod={:?} cons={:?}", ch, e.prod, e.cons);
            }
        }
    }

    ch_k
}

// -------------------- BSV HELPERS FOR CODEGEN --------------------

fn bsv_i32(x: i32) -> String { format!("fromInteger({})", x) }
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
fn bsv_u32(x: u32) -> String { format!("fromInteger({})", x) }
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
        MetaCfg::Partition{input_idx, sel_idx, output_idx, min_sel_idx} => {
            let lst = bsv_list(&output_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Partition PartitionConfig {{ input_idx: {}, sel_idx: {}, output_idx: vecFromListPad({}, tagged Invalid), min_sel_idx: {} }})",
                bsv_u32(*input_idx), bsv_u32(*sel_idx), lst, bsv_i32(*min_sel_idx))
        }
        MetaCfg::Promote{input_idx,output_idx,rank} =>
            format!("tagged Valid (tagged Tag_Promote PromoteConfig {{ input_idx: {}, output_idx: {}, rank: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_u32(*rank)),
        MetaCfg::Reassemble{input_idx, output_idx, num_inputs, sel_fifo_idx, idx_lo, idx_hi, partition_indices} => {
            let in_lst = bsv_list(&input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            let part_lst= bsv_list(&partition_indices.iter().map(|v| bsv_i32(*v)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Reassemble ReassembleConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {}, num_inputs: {}, sel_fifo_idx: {}, idx_lo: {}, idx_hi: {}, partition_indices: vecFromListPad({}, 0) }})",
                in_lst, bsv_u32(*output_idx), bsv_u32(*num_inputs), bsv_u32(*sel_fifo_idx), bsv_u32(*idx_lo), bsv_u32(*idx_hi), part_lst)
        }
        MetaCfg::RepeatStatic{input_idx,output_idx,num_repeats} =>
            format!("tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig {{ input_idx: {}, output_idx: {}, num_repeats: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_i32(*num_repeats)),
        MetaCfg::TiledReshape{chunk_size, num_cols, num_rows, pad_value, input_idx, output_idx} => {
            let pad = match pad_value { Some(v)=>format!("tagged Valid fromInteger({})", v), None=>"tagged Invalid".into() };
            format!("tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig {{ chunk_size: {}, num_cols: {}, num_rows: {}, pad_value: {}, input_idx: {}, output_idx: {} }})",
                bsv_i32(*chunk_size), bsv_i32(*num_cols), bsv_i32(*num_rows), pad, bsv_i32(*input_idx), bsv_i32(*output_idx))
        }
        MetaCfg::RetileStreamify{filter_mask, split_row, input_idx, output_idx} =>
            format!("tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig {{ filter_mask: {}, split_row: {}, input_idx: {}, output_idx: {} }})", bsv_bool(*filter_mask), bsv_bool(*split_row), bsv_i32(*input_idx), bsv_i32(*output_idx)),
        MetaCfg::FlatMapCounter{input_idx, output_idx} => {
            format!("tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig {{ input_idx: {}, output_idx: {} }})",
                bsv_i32(*input_idx), bsv_i32(*output_idx))
        }
        MetaCfg::Counter {  }=>
            "ERROR: COUNTER DOESNT EXIST IN STEP".to_string(),
        MetaCfg::Printer {  }=>
            "ERROR: PRINTER DOESNT EXIST IN STEP".to_string(),
    };
    let out_bool = matches!(meta, MetaCfg::Counter { });
    (cfg, out_bool)
}

fn emit_compute_union(c: &ComputeCfg) -> String {
    match c {
        ComputeCfg::UnaryMap{opc_tok,input_idx,output_idx, constant} =>
            format!("tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ opc: {}, input_idx: {}, output_idx: {}, constant: {} }})", opc_tok, bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_bf16(*constant)),
        ComputeCfg::BinaryMap{opc_tok,input_idx,output_idx} => {
            let lst = bsv_list(&[bsv_i32(input_idx[0]), bsv_i32(input_idx[1])]);
            format!("tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ opc: {}, input_idx: vecFromListPad({}, 0), output_idx: {} }})", opc_tok, lst, bsv_i32(*output_idx))
        }
        ComputeCfg::Accum{opc_tok,rank,input_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_Accum AccumulateConfig {{ opc: {}, rank: {}, init: fromInteger(0), input_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), bsv_u32((*input_idx).try_into().unwrap()), bsv_u32((*output_idx).try_into().unwrap())),
        ComputeCfg::AccumBigTile{opc_tok,rank,input_idx,partial_input_idx,partial_output_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig {{ opc: {}, rank: {}, input_idx: {}, partial_input_idx: {}, partial_output_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), bsv_i32(*input_idx), bsv_i32(*partial_input_idx), bsv_i32(*partial_output_idx), bsv_i32(*output_idx)),
    }
}

fn emit_io_union(c: &IOCfg) -> (String, bool) {
    let result = match c {
        IOCfg::ARLinear{output_idx, tensor_shape, out_shape, stride, transposed, file_path_id} =>
            format!("tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{{ output_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: {}, file_path_id: {}}})",
                bsv_i32(*output_idx), bsv_vec_i32(&tensor_shape), bsv_vec_i32(&out_shape), bsv_vec_i32(&stride), bsv_bool(*transposed), bsv_i32(*file_path_id)),
        IOCfg::ARDynamic{output_idx, pulse_in_idx, tensor_shape, out_shape, stride, transposed, file_path_id} =>
            format!("tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{{output_idx: {}, pulse_in_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: {}, file_path_id: {}}})",
                bsv_i32(*output_idx), bsv_i32(*pulse_in_idx), bsv_vec_i32(&tensor_shape), bsv_vec_i32(&out_shape), bsv_vec_i32(&stride), bsv_bool(*transposed), bsv_i32(*file_path_id)),
        IOCfg::ARRandom{output_idx, addr_in_idx, transposed, base_addr, file_path_id, scale_row, scale_col} =>
            format!("tagged Valid (tagged Tag_AR_Random AR_RandCfg{{output_idx: {}, addr_in_idx: {}, transposed: {}, base_addr: {}, file_path_id: {}, scale_row: {}, scale_col: {}}})",
                bsv_i32(*output_idx), bsv_i32(*addr_in_idx), bsv_bool(*transposed), bsv_i32(*base_addr), bsv_i32(*file_path_id), bsv_i32(*scale_row), bsv_i32(*scale_col)),
        IOCfg::AWLinear{input_idx, tensor_shape, file_path_id} =>
            format!("tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{{input_idx: {}, tensor_shape: {}, file_path_id: {}}})",
                bsv_i32(*input_idx), bsv_vec_i32(&tensor_shape), bsv_i32(*file_path_id)),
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
        _ => false,
    };
    (result, out_bool)
}

fn emit_pmu_union(c: &PMUCfg) -> String {
    match c {
        PMUCfg::Bufferize{ data_input_idx, data_output_idx, token_input_idx, token_output_idx, rank } =>
            format!("tagged Valid (tagged Tag_Bufferize BufferizeConfig {{ \
                rank: {rk}, data_input_idx: {di}, token_output_idx: {to}, \
                token_input_idx: {ti}, data_output_idx: {do_} }})",
                rk  = bsv_u32(*rank),
                di  = bsv_i32(*data_input_idx),
                to  = bsv_i32(*token_output_idx),
                ti  = bsv_i32(*token_input_idx),
                do_ = bsv_i32(*data_output_idx)),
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
                panic!("Missing template {} — run GenerateTemplatesPass first.", f.display());
            }
        }
        let any = dir.join("Reconfigurable_Any.bsv");
        if !any.exists() {
            panic!("Missing Reconfigurable_Any.bsv — run GenerateTemplatesPass first.");
        }
    }

    fn build_ch_to_dst(nodes: &[Box<dyn Node>], groups: &[(String, Vec<usize>, Vec<NodeType>)]) -> HashMap<ChannelID,(usize,u32)> {
        let mut node_to_gid = HashMap::new();
        for (gid, (_gname, node_ids, _)) in groups.iter().enumerate() {
            for &nid in node_ids {
                node_to_gid.insert(nid, gid);
            }
        }
        let mut m = HashMap::new();
        for (gid, (_gname, node_ids, _)) in groups.iter().enumerate() {
            for &nid in node_ids {
                let n = &nodes[nid];
                for (i, ch) in n.get_inputs().iter().enumerate() {
                    m.insert(ch.clone(), (gid, i as u32));
                }
            }
        }
        m
    }

    // --------- node classifiers (for slot queues) ---------
    fn is_meta(n:&Box<dyn Node>)->bool{
        n.as_any().downcast_ref::<nodes::RepeatStatic>().is_some()
        || n.as_any().downcast_ref::<nodes::Broadcast>().is_some()
        || n.as_any().downcast_ref::<nodes::Flatten>().is_some()
        || n.as_any().downcast_ref::<nodes::Partition>().is_some()
        || n.as_any().downcast_ref::<nodes::Promote>().is_some()
        || n.as_any().downcast_ref::<nodes::Reassemble>().is_some()
        || n.as_any().downcast_ref::<nodes::TiledReshape>().is_some()
        || n.as_any().downcast_ref::<nodes::TiledRetileStreamify>().is_some()
        || n.as_any().downcast_ref::<nodes::RetileStreamify>().is_some()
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
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() { return map_is_matmul(m); }
        false
    }

    pub fn convert_to_bluespec(&mut self, nodes: &Vec<Box<dyn Node>>, groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>) {
        // Collect template idents & ensure they exist
        let mut seen = HashSet::new();
        let mut to_import: Vec<String> = Vec::new();
        for (gname, _, _) in groups {
            let ident = gname.replace('-', "_");
            if seen.insert(ident.clone()) { to_import.push(ident); }
        }
        self.ensure_templates_exist(&to_import);

        // Channel ports
        let all_node_ids: Vec<usize> = groups.iter().flat_map(|(_, ids, _)| ids.clone()).collect();
        let ch_k = assign_edge_ports(nodes, &all_node_ids, MAX_PORTS);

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
                "ComputeType_MU"
            }.to_string()
        }).collect();

        // Header — import Any + all template packages from ./templates path (add -p +:<name>/templates to bsc)
        let mut pkg = String::new();
        pkg.push_str("package PackedConfigs;\n");
        pkg.push_str("import Reconfigurable_Any::*;\n");
        for t in &to_import { pkg.push_str(&format!("import Reconfigurable_{}::*;\n", t)); }
        pkg.push_str(
            "import SerDesInstruction::*;\n\
             import Types::*; import Parameters::*; import Configs::*; import Operation::*;\n\
             import Vector::*; import List::*; import StmtFSM::*;\n\
             import ReconfigurableMemoryUnit::*; import ReconfigurableMatmulUnit::*;\n\
             import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*; import ReconfigurableIOUnit::*;\n"
        );

        emit_vec_from_list_pad_helper(&mut pkg);

        // channels universe (channel_map retained for caller)
        let outs: HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_outputs()).collect();
        let ins:  HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_inputs()).collect();
        let all: HashSet<ChannelID> = ins.union(&outs).cloned().collect();
        self.channel_map = all.iter().enumerate().map(|(i,ch)| (ch.clone(), i as i32)).collect();
        let ch_to_dst = Self::build_ch_to_dst(nodes, groups);
        
        // Group Configurations
        pkg.push_str("\n// Group Configurations\n");
        for (sid, (gname, node_ids, nts)) in groups.iter().enumerate() {
            let mut ready_signal = false;
            let meta_by = collect_meta_cfg_for_group(nodes, node_ids, &ch_k);
            let comp_by = collect_compute_cfg_for_group(nodes, node_ids, &ch_k);
            let io_by   = collect_io_cfg_for_group(nodes, node_ids, &ch_k, &ch_to_dst, sid);
            let pmu_by  = collect_pmu_cfg_for_group(nodes, node_ids, &ch_k, sid);
            let mmu_by  = collect_mmu_cfg_for_group(nodes, node_ids, &ch_k, sid);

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
                                // MMU uses BinaryMapConfig in your encoding
                                match cc {
                                    MMUCfg::Matmul{lhs_idx, rhs_idx, out_idx} => {
                                        let ins = bsv_list(&[bsv_i32(*lhs_idx), bsv_i32(*rhs_idx)]);
                                        format!("tagged Valid (BinaryMapConfig {{ input_idx: vecFromListPad({}, 0), output_idx: {} }})",
                                                ins, bsv_i32(*out_idx))
                                    }
                                }
                            } else {
                                format!("tagged Invalid /* missing mmu cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
                            // fields.push(format!("    ready: False,"));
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
            // Fill with tagged Invalid by default. We MUST include back-edges (dg == sid)
            // and count them as using output ports as well.
            let mut targets_slots: Vec<String> = vec!["tagged Invalid".to_string(); MAX_PORTS as usize];
            let mut slot_filled: Vec<bool> = vec![false; MAX_PORTS as usize];
            for &nid in node_ids {
                for ch in nodes[nid].get_outputs() {
                    if let Some(&(dg, _dp)) = ch_to_dst.get(&ch) {
                        // Use the assigned channel port 'k' for BOTH ends; back-edges (dg == sid)
                        // consume an output port on this group just like any other edge.
                        let k = *ch_k.get(&ch).expect("missing k") as usize;
                        if !slot_filled[k] {
                            targets_slots[k] = format!(
                                "tagged Valid GlobalPortID{{ sid: InstructionIdx{{ id:{}, compute_type:{} }}, pid: {} }}",
                                dg, group_ctoks[dg], k
                            );
                            slot_filled[k] = true;
                        }
                        // If multiple channels map to the same group output port 'k', keep the first
                        // assignment deterministically; additional ones will share that port/target.
                    }
                }
            }
            // Build list in port order (0..MAX_PORTS-1); vecFromListPad will see full length so pad is unused
            let targets_list = bsv_list(&targets_slots);

            fields.push(format!("    id: InstructionIdx{{ id:{}, compute_type: {} }},", sid, group_ctoks[sid]));
            fields.push(format!("    targets: vecFromListPad({}, tagged Invalid),", targets_list));
            fields.push(format!("    ready: {}", bsv_bool(ready_signal)));

            pkg.push_str(&format!(
                "Reconfigurable{}_Config config_{} = Reconfigurable{}_Config {{\n{}\n }};\n",
                gname.replace('-', "_"), sid, gname.replace('-', "_"), fields.join("\n")
            ));
        }

        // Smoke encoder (block in chunks of 16 to keep case stmts small)
        let num = groups.len() as u32;
        let block: u32 = 16;
        let nblocks = (num + block - 1) / block;

        let mut outer = String::new();
        for b in 0..nblocks {
            let start = b * block;
            let end = (start + block).min(num);

            let mut inner = String::new();
            for (i, k) in (start..end).enumerate() {
                inner.push_str(&format!(
                    "  {}: encoder.writeInstruction(tagged {} config_{});\n",
                    i,
                    tag_from_template(&groups[k as usize].0),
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
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger({block}); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger({block}); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger({num}))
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
    }
}
