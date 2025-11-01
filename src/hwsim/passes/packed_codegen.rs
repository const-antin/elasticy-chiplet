//! Packed→Dynamic Bluespec codegen, end-to-end.
//! Drop this in your pass module; call `convert_to_bluespec(&nodes, &groups)`.
//! It emits PackedConfigs.bsv with:
//! - typedefs for templates
//! - per-group config_N with real Meta + Compute union values
//! - targets as Vector#(NUM_PORTS, GlobalPortID)
//! - mkPackedConfigsSmoke that touches all configs

const MAX_PORTS: u32 = 4;

use std::collections::{HashMap, HashSet};
use std::path::Path;

use dam::channel::ChannelID;
use crate::hwsim::{
    graph::tile::to_usize_vec,
    graph::{nodes, nodes::Node},
    passes::nodetype::NodeType,
};

#[derive(Clone, Copy)] enum SK { CU, MU, IO, MMU, PMU }
#[derive(Clone)] struct Stage { name: String, field: String, kind: SK, must_valid: bool }

fn build_stages(node_types: &[NodeType]) -> Vec<Stage> {
    let (mut cu, mut mu, mut io, mut mmu, mut pmu) = (1,1,1,1,1);
    let mut v = Vec::new();
    for nt in node_types {
        match nt {
            NodeType::PMU => {
                let n = format!("pmu{}", pmu); pmu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::PMU, must_valid:false });
            }
            NodeType::ElementWise => {
                let n = format!("cu{}", cu); cu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::CU, must_valid:false });
            }
            NodeType::Matmul => {
                let n = format!("mmu{}", mmu); mmu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::MMU, must_valid:false });
            }
            NodeType::Meta => {
                let n = format!("mu{}", mu); mu += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::MU, must_valid:false });
            }
            NodeType::IO => {
                let n = format!("io{}", io); io += 1;
                v.push(Stage{ name:n.clone(), field:n, kind:SK::IO, must_valid:false });
            }
        }
    }
    if let Some(first) = v.first_mut() { first.must_valid = true; } // stage 0 must be used
    v
}

fn emit_unit_module_for_template(template: &str, node_types: &[NodeType]) -> (String, u32) {
    let t = template.replace('-', "_");
    let stages = build_stages(node_types);
    let nst = stages.len().max(1);

    let io_stage_total = stages.iter().filter(|s| matches!(s.kind, SK::IO)).count() as u32;

    // detect if any PMU stage exists -> we need extra Int#(32) x,y params
    let has_pmu = stages.iter().any(|st| matches!(st.kind, SK::PMU));
    let extra_params_sig = if has_pmu { ",\n  Int#(32) x,\n  Int#(32) y" } else { "" };
    let extra_params_inst = if has_pmu { ", x, y" } else { "" };

    // instantiate stage modules: inputs = stage_in[s]; outputs = stage_out[s]
    let stage_insts = stages.iter().enumerate().map(|(s, st)| {
        let call = match st.kind {
            SK::CU => "mkReconfigurableComputeUnit",
            SK::MU => "mkReconfigurableMetaUnit",
            SK::IO => "mkReconfigurableIOUnit",
            SK::MMU => "mkReconfigurableMatmulUnit",
            SK::PMU => "mkReconfigurableMemoryUnit",
        };
        let id = s;
        let cu_input = if s == 0 {
            format!("map(inputAdapterToFIFOF, inputs)")
        } else {
            format!("map(reconfigurationFIFOToFIFOF, pipe[{sq}])", sq=s-1)
        };

        let cu_output = if s == stages.len() - 1 {
            format!("map(outputUnitToFIFOF, output_units)")
        } else {
            format!("map(reconfigurationFIFOToFIFOF, pipe[{s}])", s=s)
        };

        format!("let {n} <- {call}({cu_input}, {cu_output}, {id}{extra});", n=st.name, call=call, id=id, extra=if matches!(st.kind, SK::PMU) { extra_params_inst } else { "".into() })

    }).collect::<Vec<_>>().join("\n  ");

    let active_concat = stages.iter().map(|st| {
        format!("{}.active", st.name)
    }).collect::<Vec<_>>().join(" && ");

    // configure lines & use_stage bits
    let cfg_apply = stages.iter().map(|st|
        format!("st.{f} <- {n}.configure(tuple2(tpl_1(ns).{f}, tpl_2(ns).{f}));",
                f=&st.field, n=&st.name)
    ).collect::<Vec<_>>().join("\n    ");
    // let set_use = stages.iter().enumerate().map(|(s, st)| {
    //     if st.must_valid {
    //         format!(r#"if (!isValid(tpl_1(ns).{f})) $fatal(1, "{f} must be Valid");
    // use_stage[{s}] <= True;"#, f=&st.field, s=s)
    //     } else {
    //         format!(r#"use_stage[{s}] <= isValid(tpl_1(ns).{f});"#, s=s, f=&st.field)
    //     }
    // }).collect::<Vec<_>>().join("\n    ");

    let module_src = format!(r#"
typedef {NST} NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface {t}_IFC;
  method ActionValue#(Tuple2#(Reconfigurable{t}_State, Bool))
    reconfigure(Tuple2#(Reconfigurable{t}_Config, Reconfigurable{t}_State) ns);
endinterface

module mk{t}#(
  Vector#(NUM_PORTS,  InputAdapter_IFC) inputs,
  Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs{extra_sig}, 
  Wire#(NodeState) activity
) ({t}_IFC);

  Wire#(StreamID) set_new_state <- mkWire;

  // Banks between stages (edge outputs)
  Vector#(NUM_PIPE, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage)))
    pipe <- replicateM(replicateM(mkReconfigurationFIFO));
  Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, outputs);

  function FIFOF#(ChannelMessage) inputAdapterToFIFOF(InputAdapter_IFC x) = x.fifof;
  function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
  function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

  // Stages (always instantiated)
  {stage_insts}

  function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
  function ActionValue#(MessageCtr) configure_input(StreamID id, Tuple2#(MessageCtr, InputAdapter_IFC) x) = tpl_2(x).configure(id, tpl_1(x));
  function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

  function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

  let active = {active_concat}; // something like cu1.active && mu2.active && mu3.active && cu4.active && mu5.active && mu6.active;
  Vector#(NUM_PORTS, Bool) full_units = map(isFull, outputs);
  Bool blocked = pack(full_units) > 0;
  Wire#(Bool) blocked_wire <- mkDWire(False);

  (* no_implicit_conditions *)
  rule get_blocked;
      blocked_wire <= blocked;
  endrule     

  (* no_implicit_conditions *)
  rule set_activity;
      activity <= blocked_wire ? Blocked : active ? Active : Idle;
  endrule 


  method ActionValue#(Tuple2#(Reconfigurable{t}_State, Bool)) reconfigure(Reconfigurable{t}_Snapshot ns);
    // Reconfigurable{t}_State state;
    Reconfigurable{t}_State st = unpack(0);

    // configure stages (state + cfg)
    {cfg_apply}

    // snapshot main inter-stage banks (pipe)
    for (Integer i = 0; i < valueOf(NUM_PIPE); i = i + 1)
      for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1)
        st.fifo_state[i][j] <- pipe[i][j].get_reconfigure(tpl_2(ns).fifo_state[i][j]);

    let in_counters <- mapM(configure_input(tpl_1(ns).id), zip(tpl_2(ns).input_counters, inputs));
    let out_counters <- mapM(configure_output(tpl_1(ns).id), zip3(tpl_2(ns).output_counters, tpl_1(ns).targets, output_units));
    st.input_counters = in_counters;
    st.output_counters = map(tpl_1, out_counters);
    return tuple2(st, blocked);
  endmethod
endmodule
"#,
        t=t, NST=nst,
        stage_insts=stage_insts,
        active_concat=active_concat,
        cfg_apply=cfg_apply, 
        extra_sig = extra_params_sig);

    (module_src, io_stage_total)
}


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
    ARLinear   { output_idx: i32, tensor_shape: Vec<usize>, out_shape: Vec<usize>, stride: Vec<usize>, transposed: bool, file_path_id: i32 }, // transposed means I need to transpose elements within a hw tile
    ARDynamic  { output_idx: i32, pulse_in_idx: i32, tensor_shape: Vec<usize>, out_shape: Vec<usize>, stride: Vec<usize>, transposed: bool, file_path_id: i32 },
    // Reads just copy stop token that comes with the address
    ARRandom   { output_idx: i32, addr_in_idx: i32, transposed: bool, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 },

    // Writers
    AWLinear   { input_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 }, // Use tensor shape to automatically fill out metadata file, rank is length of tensor shape list
    AWRandom   { input_data_idx: i32, input_addr_idx: i32, tensor_shape: Vec<usize>, base_addr: i32, file_path_id: i32, scale_row: i32, scale_col: i32 }, // Use tensor shape to automatically fill out metadata file, rank is length of tensor shape list

    // SelectGen
    SG          { output_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 },

    // MetaDataGen
    MetaDataGen { output_idx: i32, tensor_shape: Vec<usize>, file_path_id: i32 },
}

pub fn collect_io_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>,
    ch_to_dst: &HashMap<dam::channel::ChannelID,(usize,u32)>,   // (group_sid, port)
    this_sid: usize,
) -> HashMap<usize, IOCfg> {
    let mut m = HashMap::new();

    // helper: choose a cross-group target for the node's 0-th output (fallback to self:0)
    let pick_target = |n: &Box<dyn Node>| -> (u32,u32) {
        let outs = n.get_outputs();
        if outs.is_empty() { return (this_sid as u32, 0); }
        if let Some(&(sid, pid)) = ch_to_dst.get(&outs[0]) {
            // if it points inside same group, still OK to send there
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
            // Default linear read
            m.insert(id, IOCfg::ARLinear{ output_idx: oo, tensor_shape: to_usize_vec(&ar.tensor_shape_tiled).unwrap(), out_shape: to_usize_vec(&ar.out_shape_tiled).unwrap(), stride: to_usize_vec(&ar.stride_tiled).unwrap(), transposed: ar.transposed_read, file_path_id: ar.file_path_id as i32 });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::AddressReaderRef>() {
            let oo = *ch_k.get(&dl.get_outputs()[0]).unwrap() as i32;
            let pulse_i = *ch_k.get(&dl.get_inputs()[0]).unwrap() as i32;
            // Use pulse on input port 0, stride=1 by default
            m.insert(id, IOCfg::ARDynamic{
                output_idx: oo, pulse_in_idx: pulse_i, tensor_shape: to_usize_vec(&dl.tensor_shape_tiled).unwrap(), out_shape: to_usize_vec(&dl.out_shape_tiled).unwrap(), stride: to_usize_vec(&dl.stride_tiled).unwrap(), transposed: dl.transposed_read, file_path_id: dl.file_path_id as i32
            });
            continue;
        }
        if let Some(dl) = n.as_any().downcast_ref::<nodes::RandomAddressReader>() {
            let oo = *ch_k.get(&dl.get_outputs()[0]).unwrap() as i32;
            let address_i = *ch_k.get(&dl.get_outputs()[0]).unwrap() as i32;
            // Use pulse on input port 0, stride=1 by default
            m.insert(id, IOCfg::ARRandom{
                output_idx: oo, addr_in_idx: address_i, transposed: dl.transposed_read, base_addr: dl.base_addr_byte_offset as i32, file_path_id: dl.file_path_id as i32, scale_row: (dl.scale_row).unwrap() as i32, scale_col: dl.scale_col.unwrap() as i32
            });
            continue;
        }
        if let Some(aw) = n.as_any().downcast_ref::<nodes::AddressWriter>() {
            let i1 = *ch_k.get(&aw.get_inputs()[0]).unwrap() as i32;
            m.insert(id, IOCfg::AWLinear{ input_idx: i1, tensor_shape: to_usize_vec(&aw.tensor_shape_tiled).unwrap(), file_path_id: aw.file_path_id as i32 });
            continue;
        }
        if let Some(aw) = n.as_any().downcast_ref::<nodes::RandomAddressWriter>() {
            let i0 = *ch_k.get(&aw.get_inputs()[0]).unwrap() as i32;
            let i1 = *ch_k.get(&aw.get_inputs()[1]).unwrap() as i32;
            m.insert(id, IOCfg::AWRandom{ input_data_idx: i0, input_addr_idx: i1, tensor_shape: to_usize_vec(&aw.tensor_shape_tiled).unwrap(), base_addr: aw.base_addr_byte as i32, file_path_id: aw.file_path_id as i32, scale_row: aw.scale_row.unwrap() as i32, scale_col: aw.scale_col.unwrap() as i32 });
            continue;
        }
        if let Some(sg) = n.as_any().downcast_ref::<nodes::SelectGen>() {
            let oo = *ch_k.get(&sg.get_outputs()[0]).unwrap() as i32;
            let (_sid,_tp) = pick_target(n);
            m.insert(id, IOCfg::SG{ output_idx: oo, tensor_shape: to_usize_vec(&sg.tensor_shape_tiled.clone().unwrap()).unwrap(), file_path_id: sg.file_path_id as i32});
            continue; 
        }
        if let Some(md) = n.as_any().downcast_ref::<nodes::MetaDataGen>() {
            let oo = *ch_k.get(&md.get_outputs()[0]).unwrap() as i32;
            let (_sid,_tp) = pick_target(n);
            m.insert(id, IOCfg::MetaDataGen{ output_idx: oo, tensor_shape: to_usize_vec(&md.tensor_shape_tiled.clone().unwrap()).unwrap(), file_path_id: md.file_path_id as i32 });
            continue;
        }
    }
    m
}

// -------------------- Compute CFG --------------------
#[derive(Clone, Debug)]
pub enum ComputeCfg {
    UnaryMap { opc_tok: String, input_idx: i32, output_idx: i32 },
    BinaryMap { opc_tok: String, input_idx: [i32;2], output_idx: i32 },
    Accum    { opc_tok: String, rank: u32, input_idx: i32, output_idx: i32 },
    AccumBigTile { opc_tok: String, rank: u32, input_idx: i32, partial_input_idx: i32, partial_output_idx: i32, output_idx: i32 },
}

fn opcode_tok(op: &crate::hwsim::graph::function::Operation) -> &'static str {
    use crate::hwsim::graph::function::Operation::*;
    match op {
        Add(..) => "ADD_FP32", Sub(..)=>"SUB_FP32", Mul(..)=>"MUL_FP32", Div(..)=>"DIV_FP32",
        Lt(..)=>"LT_FP32", Leq(..)=>"LEQ_FP32", Max(..)=>"MAX_FP32", Min(..)=>"MIN_FP32",
        Exp(..)=>"EXP_FP32", Pow(..)=>"POW_FP32", Cos(..)=>"COS_FP32", Sin(..)=>"SIN_FP32",
        Tanh(..)=>"TANH_FP32", Silu(..)=>"SILU_FP32", Identity(..)=>"ID", Square(..)=>"SQUARE_FP32",
        Matmul(..)=>"MATMUL_FP32", MatmulT(..)=>"MATMUL_T_FP32", ScaleAdd(..)=>"SCALE_ADD_FP32",
        _ => "ID",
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
            if u.func.n_inputs == 1 {   
                let ii = *ch_k.get(&u.get_inputs()[0]).expect("port missing") as i32;
                let oo = *ch_k.get(&u.get_outputs()[0]).expect("port missing") as i32;
                m.insert(id, ComputeCfg::UnaryMap{ opc_tok: opc, input_idx: ii, output_idx: oo });
                continue;
            } else if u.func.n_inputs == 2 {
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

// -------------------- MMU (Matmul) CFG --------------------
#[derive(Clone, Debug)]
pub enum MMUCfg {
    // Generic matmul; support transpose flags (cover Matmul / MatmulT)
    Matmul { lhs_idx: i32, rhs_idx: i32, out_idx: i32 },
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
            let do_ = *ch_k.get(&b.get_outputs()[0]).expect("port missing") as i32;

            // TODO: derive these properly from your IR when available
            let ti = 1;                 // token input fifo index (placeholder)
            let to = 1;                 // token output fifo index (placeholder)
            let rk = b.rank as u32;              // StopToken rank (placeholder)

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

#[derive(Clone, Copy, Debug)]
struct End { prod: Option<usize>, cons: Option<usize> }

/// Build channel endpoints (producer, consumer), preserving self-loops and single-ended edges.
fn build_ends(
    nodes: &[Box<dyn Node>],
    node_ids_all: &[usize],
) -> HashMap<ChannelID, End> {
    let mut ends: HashMap<ChannelID, End> = HashMap::new();

    for &nid in node_ids_all {
        let n = &nodes[nid];
        // producers
        for ch in n.get_outputs() {
            ends.entry(ch.clone())
                .and_modify(|e| e.prod = Some(nid))
                .or_insert(End { prod: Some(nid), cons: None });
        }
        // consumers
        for ch in n.get_inputs() {
            ends.entry(ch.clone())
                .and_modify(|e| e.cons = Some(nid))
                .or_insert(End { prod: None, cons: Some(nid) });
        }
    }
    // keep all: self-loop => (Some(x), Some(x)); single-ended => one None
    ends
}

/// Assign ports for Reassemble inputs first, then Partition outputs.
/// Uses bitmask per node for speed.
fn seed_specials(
    nodes: &[Box<dyn Node>],
    node_ids_all: &[usize],
    ends: &HashMap<ChannelID, End>,
    max_ports: u32,
    used_out: &mut HashMap<usize,u32>,
    used_in:  &mut HashMap<usize,u32>,
    ch_k: &mut HashMap<ChannelID,u32>,
) {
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
                    // last-resort: free lowest reserved k on RA input side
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
                    // last-resort: free lowest reserved k on PT node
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
}
/// Assign ports to channels that have only one endpoint inside node_ids_all.
fn finalize_single_ended(
    ends: &HashMap<ChannelID, End>,
    max_ports: u32,
    used_out: &mut HashMap<usize,u32>,
    used_in:  &mut HashMap<usize,u32>,
    ch_k: &mut HashMap<ChannelID,u32>,
) {
    for (ch, e) in ends {
        if ch_k.contains_key(ch) { continue; }
        match (e.prod, e.cons) {
            (Some(p), None) => {
                // try assigning a free output port on producer 'p'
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
                // try assigning a free input port on consumer 'c'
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
            _ => { /* bi-ended handled elsewhere; (None,None) should not happen */ }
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
            // minimal local reassignment near producer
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

    // C) single-ended edges (one endpoint inside the set)
    finalize_single_ended(&ends, max_ports, &mut used_out, &mut used_in, &mut ch_k);

    // D) guarantee: every end has a port
    debug_assert_eq!(ch_k.len(), ends.len(), "Every channel end must be assigned a port");
    if ch_k.len() != ends.len() {
        // find first missing and panic with details
        for ch in ends.keys() {
            if !ch_k.contains_key(ch) {
                let e = ends.get(ch).unwrap();
                panic!("Unassigned channel {:?} with endpoints prod={:?} cons={:?}", ch, e.prod, e.cons);
            }
        }
    }

    ch_k
}

fn op_is_matmul(op: &crate::hwsim::graph::function::Operation) -> bool {
    matches!(op, crate::hwsim::graph::function::Operation::Matmul(..) | crate::hwsim::graph::function::Operation::MatmulT(..))
}

fn map_is_matmul(m: &nodes::Map) -> bool {
    !m.func.operations.is_empty() && op_is_matmul(&m.func.operations[0].0)
}

pub fn collect_mmu_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>, node_ids: &[usize],
    ch_k: &HashMap<ChannelID,u32>, _sid: usize,
) -> HashMap<usize, MMUCfg> {
    let mut m = HashMap::new();

    for &idx in node_ids {
        let n = &nodes[idx];
        let id = n.get_id();

        // Direct MatmulT node
        if let Some(mm) = n.as_any().downcast_ref::<nodes::MatmulT>() {
            let lhs = *ch_k.get(&mm.get_inputs()[0]).expect("port missing") as i32;
            let rhs = *ch_k.get(&mm.get_inputs()[1]).expect("port missing") as i32;
            let out = *ch_k.get(&mm.get_outputs()[0]).expect("port missing") as i32;
            // If your MatmulT means RHS^T, set flags accordingly (tweak if your IR says LHS^T).
            m.insert(id, MMUCfg::Matmul { lhs_idx: lhs, rhs_idx: rhs, out_idx: out });
            continue;
        }

        // Map wrapping a Matmul / MatmulT op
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



// -------------------- Pass --------------------
pub struct ConvertPackedToDynamicBluespecPass {
    pub bluespec_code: String,
    pub tile_size: usize,
    pub name: String,
    pub channel_map: HashMap<ChannelID, i32>,
}

impl ConvertPackedToDynamicBluespecPass {
    
    pub fn new(tile_size: usize, name: String) -> Self {
        let gen_bsv_path = Path::new(&name);
        if gen_bsv_path.exists() {
            for entry in std::fs::read_dir(gen_bsv_path).unwrap() {
                let entry = entry.unwrap(); let path = entry.path();
                if path.is_file() { let _ = std::fs::remove_file(path); } else if path.is_dir() { let _ = std::fs::remove_dir_all(path); }
            }
        } else { std::fs::create_dir(gen_bsv_path).unwrap(); }
        Self { bluespec_code: String::new(), tile_size, name, channel_map: HashMap::new() }
    }

    fn build_ch_to_dst(nodes: &[Box<dyn Node>], groups: &[(String, Vec<usize>, Vec<NodeType>)]) -> HashMap<ChannelID,(usize,u32)> {
        // map node id -> (group id)
        let mut node_to_gid = HashMap::new();
        for (gid, (_gname, node_ids, _)) in groups.iter().enumerate() {
            for &nid in node_ids {
                node_to_gid.insert(nid, gid);
            }
        }

        let mut m = HashMap::new();
        // For every consumer input (edge), record (dest_group, input_port_idx)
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

    // --------- BSV literal helpers ---------
    fn bsv_i32(x: i32) -> String { format!("fromInteger({})", x) }
    fn bsv_u32(x: u32) -> String { format!("fromInteger({})", x) }
    fn bsv_bool(b: bool) -> String { if b { "True".into() } else { "False".into() } }
    fn bsv_maybe_u32(x: Option<u32>) -> String { match x { Some(v)=>format!("tagged Valid {}", Self::bsv_u32(v)), None=>"tagged Invalid".into() } }
    fn bsv_list(items: &[String]) -> String { items.iter().rev().fold("Nil".to_string(), |acc,s| format!("Cons({}, {})", s, acc)) }
    // fn bsv_gp_list(items: &[(usize,u32)]) -> String { items.iter().rev().fold("Nil".to_string(), |acc,(sid,pid)| format!("Cons(GlobalPortID{{sid:{}, pid:{}}}, {})", sid, pid, acc)) }
    fn emit_vec_from_list_pad_helper(&mut self, pkg: &mut String) {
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
        let list = Self::bsv_list(&items.iter().map(|v| Self::bsv_i32(*v as i32)).collect::<Vec<_>>());
        format!("vecFromListPad({}, {})", list, Self::bsv_i32(0))
    }

    // --------- emit unions ---------
    fn emit_meta_union(&self, meta: &MetaCfg) -> String {
        match meta {
            MetaCfg::AccumRetile{rank,input_idx,output_idx} => format!("tagged Valid (tagged Tag_AccumRetile AccumRetileConfig {{ rank: {}, input_idx: {}, output_idx: {} }})", Self::bsv_u32(*rank), Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx)),
            MetaCfg::Broadcast{input_idx,output_idx} => { let lst = Self::bsv_list(&output_idx.iter().map(|o| Self::bsv_maybe_u32(*o)).collect::<Vec<_>>()); format!("tagged Valid (tagged Tag_Broadcast BroadcastConfig {{ input_idx: {}, output_idx: vecFromListPad({}, tagged Invalid) }})", Self::bsv_i32(*input_idx), lst) }
            MetaCfg::Flatten{input_idx,output_idx,rank} => format!("tagged Valid (tagged Tag_Flatten FlattenConfig {{ input_idx: {}, output_idx: {}, rank: {} }})", Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx), Self::bsv_u32(*rank)),
            MetaCfg::Partition{input_idx, sel_idx, output_idx, min_sel_idx} => { let lst = Self::bsv_list(&output_idx.iter().map(|o| Self::bsv_maybe_u32(*o)).collect::<Vec<_>>()); format!("tagged Valid (tagged Tag_Partition PartitionConfig {{ input_idx: {}, sel_idx: {}, output_idx: vecFromListPad({}, tagged Invalid), min_sel_idx: {} }})", Self::bsv_u32(*input_idx), Self::bsv_u32(*sel_idx), lst, Self::bsv_i32(*min_sel_idx)) }
            MetaCfg::Promote{input_idx,output_idx,rank} => format!("tagged Valid (tagged Tag_Promote PromoteConfig {{ input_idx: {}, output_idx: {}, rank: {} }})", Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx), Self::bsv_u32(*rank)),
            MetaCfg::Reassemble{input_idx, output_idx, num_inputs, sel_fifo_idx, idx_lo, idx_hi, partition_indices} => { let in_lst = Self::bsv_list(&input_idx.iter().map(|o| Self::bsv_maybe_u32(*o)).collect::<Vec<_>>()); let part_lst= Self::bsv_list(&partition_indices.iter().map(|v| Self::bsv_i32(*v)).collect::<Vec<_>>()); format!("tagged Valid (tagged Tag_Reassemble ReassembleConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {}, num_inputs: {}, sel_fifo_idx: {}, idx_lo: {}, idx_hi: {}, partition_indices: vecFromListPad({}, 0) }})", in_lst, Self::bsv_u32(*output_idx), Self::bsv_u32(*num_inputs), Self::bsv_u32(*sel_fifo_idx), Self::bsv_u32(*idx_lo), Self::bsv_u32(*idx_hi), part_lst) }
            MetaCfg::RepeatStatic{input_idx,output_idx,num_repeats} => format!("tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig {{ input_idx: {}, output_idx: {}, num_repeats: {} }})", Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx), Self::bsv_i32(*num_repeats)),
            MetaCfg::TiledReshape{chunk_size, num_cols, num_rows, pad_value, input_idx, output_idx} => { let pad = match pad_value { Some(v)=>format!("tagged Valid fromInteger({})", v), None=>"tagged Invalid".into() }; format!("tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig {{ chunk_size: {}, num_cols: {}, num_rows: {}, pad_value: {}, input_idx: {}, output_idx: {} }})", Self::bsv_i32(*chunk_size), Self::bsv_i32(*num_cols), Self::bsv_i32(*num_rows), pad, Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx)) }
            MetaCfg::RetileStreamify{filter_mask, split_row, input_idx, output_idx} => format!("tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig {{ filter_mask: {}, split_row: {}, input_idx: {}, output_idx: {} }})", Self::bsv_bool(*filter_mask), Self::bsv_bool(*split_row), Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx)),
        }
    }
    fn emit_compute_union(&self, c: &ComputeCfg) -> String {
        match c {
            ComputeCfg::UnaryMap{opc_tok,input_idx,output_idx} => format!("tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ opc: {}, input_idx: {}, output_idx: {} }})", opc_tok, Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx)),
            ComputeCfg::BinaryMap{opc_tok,input_idx,output_idx} => { let lst = Self::bsv_list(&[Self::bsv_i32(input_idx[0]), Self::bsv_i32(input_idx[1])]); format!("tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ opc: {}, input_idx: vecFromListPad({}, 0), output_idx: {} }})", opc_tok, lst, Self::bsv_i32(*output_idx)) }
            ComputeCfg::Accum{opc_tok,rank,input_idx,output_idx} => format!("tagged Valid (tagged Tag_Accum AccumulateConfig {{ opc: {}, rank: {}, init: fromInteger(0), input_idx: {}, output_idx: {} }})", opc_tok, Self::bsv_u32(*rank), Self::bsv_u32((*input_idx).try_into().unwrap()), Self::bsv_u32((*output_idx).try_into().unwrap())),
            ComputeCfg::AccumBigTile{opc_tok,rank,input_idx,partial_input_idx,partial_output_idx,output_idx} => format!("tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig {{ opc: {}, rank: {}, input_idx: {}, partial_input_idx: {}, partial_output_idx: {}, output_idx: {} }})", opc_tok, Self::bsv_u32(*rank), Self::bsv_i32(*input_idx), Self::bsv_i32(*partial_input_idx), Self::bsv_i32(*partial_output_idx), Self::bsv_i32(*output_idx)),
        }
    }
    fn emit_io_union(&self, c: &IOCfg) -> String {
        match c {
            IOCfg::ARLinear{output_idx, tensor_shape, out_shape, stride, transposed, file_path_id} => format!(
                "tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{{output_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: {}, file_path_id: {}}})",
                Self::bsv_i32(*output_idx), Self::bsv_vec_i32(&tensor_shape), Self::bsv_vec_i32(&out_shape), Self::bsv_vec_i32(&stride), Self::bsv_bool(*transposed), Self::bsv_i32(*file_path_id)
            ),
            IOCfg::ARDynamic{output_idx, pulse_in_idx, tensor_shape, out_shape, stride, transposed, file_path_id} => format!(
                "tagged Valid (tagged Tag_AR_Dynamic AR_DynamicCfg{{output_idx: {}, pulse_in_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: {}, file_path_id: {}}})",
                Self::bsv_i32(*output_idx), Self::bsv_i32(*pulse_in_idx), Self::bsv_vec_i32(&tensor_shape),
                Self::bsv_vec_i32(&out_shape), Self::bsv_vec_i32(&stride), Self::bsv_bool(*transposed), Self::bsv_i32(*file_path_id)
            ),
            IOCfg::ARRandom{output_idx, addr_in_idx, transposed, base_addr, file_path_id, scale_row, scale_col} => format!(
                "tagged Valid (tagged Tag_AR_Random AR_RandomCfg{{output_idx: {}, addr_in_idx: {}, transposed: {}, base_addr: {}, file_path_id: {}, scale_row: {}, scale_col: {}}})",
                Self::bsv_i32(*output_idx), Self::bsv_i32(*addr_in_idx), Self::bsv_bool(*transposed),
                Self::bsv_i32(*base_addr), Self::bsv_i32(*file_path_id), Self::bsv_i32(*scale_row), Self::bsv_i32(*scale_col)
            ),

            IOCfg::AWLinear{input_idx, tensor_shape, file_path_id} => format!(
                "tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{{input_idx: {}, tensor_shape: {}, file_path_id: {}}})",
                Self::bsv_i32(*input_idx), Self::bsv_vec_i32(&tensor_shape), Self::bsv_i32(*file_path_id)
            ),
            IOCfg::AWRandom{input_data_idx, input_addr_idx, tensor_shape, base_addr, file_path_id, scale_row, scale_col} => format!(
                "tagged Valid (tagged Tag_AW_Random AW_RandomCfg{{input_data_idx: {}, input_addr_idx: {}, tensor_shape: {}, base_addr: {}, file_path_id: {}, scale_row: {}, scale_col: {}}})",
                Self::bsv_i32(*input_data_idx), Self::bsv_i32(*input_addr_idx), Self::bsv_vec_i32(&tensor_shape), Self::bsv_i32(*base_addr),
                Self::bsv_i32(*file_path_id), Self::bsv_i32(*scale_row), Self::bsv_i32(*scale_col)
            ),
            IOCfg::SG{output_idx,tensor_shape, file_path_id} => format!(
                "tagged Valid (tagged Tag_SG SelectGenConfig {{ \
                    output_idx: {}, tensor_shape: {}, file_path_id: {} \
                }})",
                Self::bsv_i32(*output_idx), Self::bsv_vec_i32(&tensor_shape), Self::bsv_i32(*file_path_id)
            ),
            IOCfg::MetaDataGen{output_idx, tensor_shape, file_path_id} => format!(
                "tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig {{ \
                    output_idx: {}, tensor_shape: {}, file_path_id: {} \
                }})",
                Self::bsv_i32(*output_idx), Self::bsv_vec_i32(&tensor_shape), Self::bsv_i32(*file_path_id)
            ),
        }
    }

    fn emit_pmu_union(&self, c: &PMUCfg) -> String {
        match c {
            PMUCfg::Bufferize{ data_input_idx, data_output_idx, token_input_idx, token_output_idx, rank } =>
                format!(
                    "tagged Valid (tagged Tag_Bufferize BufferizeConfig {{ \
                    rank: {rk}, \
                    data_input_idx: {di}, token_output_idx: {to}, \
                    token_input_idx: {ti}, data_output_idx: {do_} }})",
                    rk  = Self::bsv_u32(*rank),
                    di  = Self::bsv_i32(*data_input_idx),
                    to  = Self::bsv_i32(*token_output_idx),
                    ti  = Self::bsv_i32(*token_input_idx),
                    do_ = Self::bsv_i32(*data_output_idx)
                ),
        }
    }

    fn emit_mmu_union(&self, c: &MMUCfg) -> String {
        match c {
            MMUCfg::Matmul { lhs_idx, rhs_idx, out_idx } => {
                let ins = Self::bsv_list(&[Self::bsv_i32(*lhs_idx), Self::bsv_i32(*rhs_idx)]);
                format!(
                    "tagged Valid (BinaryMapConfig {{ \
                    input_idx: vecFromListPad({}, 0), output_idx: {} }})",
                    ins, Self::bsv_i32(*out_idx)
                )
            }
        }
    }


    // --------- template typedef ---------
    pub fn emit_typedef_for_template(&self, template_name: &str, node_types: &[NodeType]) -> String {
        let mut config_fields = Vec::new(); let mut state_fields = Vec::new();
        let (mut cu_counter, mut mu_counter, mut io_counter, mut pmu_counter, mut mmu_counter) = (1,1,1,1,1);
        for nt in node_types { let (name, cfg, st) = match nt { 
            NodeType::ElementWise => { let n=format!("cu{}", cu_counter); cu_counter+=1; (n, "Maybe#(ReconfigurableComputeUnitConfig)", "Maybe#(ReconfigurableComputeUnitState)") } 
            NodeType::PMU => { let n=format!("pmu{}", pmu_counter); pmu_counter+=1; (n, "Maybe#(ReconfigurableMemoryUnitConfig)", "Maybe#(ReconfigurableMemoryUnitState)") } 
            NodeType::Matmul => { let n=format!("mmu{}", mmu_counter); mmu_counter+=1; (n, "Maybe#(ReconfigurableMatmulUnitConfig)", "Maybe#(ReconfigurableMatmulUnitState)") } 
            NodeType::Meta => { let n=format!("mu{}", mu_counter); mu_counter+=1; (n, "Maybe#(ReconfigurableMetaUnitConfig)", "Maybe#(ReconfigurableMetaUnitState)") } 
            NodeType::IO => { let n=format!("io{}", io_counter); io_counter+=1; (n, "Maybe#(ReconfigurableIOUnitConfig)", "Maybe#(ReconfigurableIOUnitState)") }
        }; 
        config_fields.push(format!("    {} {};", cfg, name)); state_fields.push(format!("    {} {};", st, name)); }
        config_fields.push("    StreamID id;\n    Bool ready;".into()); config_fields.push("    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;".into());
        state_fields.push("    Vector#(NUM_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;".into());
        state_fields.push("    Vector#(NUM_PORTS, MessageCtr) input_counters;".into());
        state_fields.push("    Vector#(NUM_PORTS, MessageCtr) output_counters;".into());
        format!("// Configuration for {}\ntypedef struct {{\n{}\n}} Reconfigurable{}_Config deriving (Bits, FShow);\n\ntypedef struct {{\n{}\n}} Reconfigurable{}_State deriving (Bits, FShow);\n\ntypedef Tuple2#(Reconfigurable{}_Config, Reconfigurable{}_State) Reconfigurable{}_Snapshot;", template_name, config_fields.join("\n"), template_name.replace('-', "_"), state_fields.join("\n"), template_name.replace('-', "_"), template_name.replace('-', "_"), template_name.replace('-', "_"), template_name.replace('-', "_"))
    }

    pub fn emit_package_for_template(&mut self, template: &str, nts: &[NodeType]) -> String {
        let t = template.replace('-', "_");

        // Reuse your existing typedef emitter, but give it NUM_STAGES inside this package.
        let typedefs = format!("{}",
            self.emit_typedef_for_template(template, nts)
        );
        
        // Your existing “unit module” emitter (with explicit bypass FIFOs if you chose that version)
        let (unit_src, _confirmed) = emit_unit_module_for_template(template, nts); // <- from earlier message

        format!(
            "package Reconfigurable_{T};\n\n\
            import Types::*;\nimport ActivityTypes::*;\nimport Parameters::*;\nimport Operation::*;\nimport Vector::*;\nimport List::*;\n\
            import ReconfigurableMetaUnit::*;\nimport ReconfigurableScalarUnit::*;\nimport ReconfigurableIOUnit::*;\nimport ReconfigurableMatmulUnit::*;\nimport ReconfigurableMemoryUnit::*;\n\
            import InputAdapter::*;\nimport ReconfigurationFIFO::*;\nimport Configs::*; import OutputUnit::*;\nimport FIFO::*; import FIFOF::*; import GetPut::*;\n\n\
            {typedefs}\n\
            {unit}\n\
            endpackage\n",
            T=t, typedefs=typedefs, unit=unit_src
        )
    }

    // --------- node classifiers for per-type slots ---------
    fn is_meta(n:&Box<dyn Node>)->bool{ n.as_any().downcast_ref::<nodes::RepeatStatic>().is_some() || n.as_any().downcast_ref::<nodes::Broadcast>().is_some() || n.as_any().downcast_ref::<nodes::Flatten>().is_some() || n.as_any().downcast_ref::<nodes::Partition>().is_some() || n.as_any().downcast_ref::<nodes::Promote>().is_some() || n.as_any().downcast_ref::<nodes::Reassemble>().is_some() || n.as_any().downcast_ref::<nodes::TiledReshape>().is_some() || n.as_any().downcast_ref::<nodes::TiledRetileStreamify>().is_some() || n.as_any().downcast_ref::<nodes::RetileStreamify>().is_some() }
    fn is_compute(n:&Box<dyn Node>)->bool{
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() {
            // Map wrapping matmul is NOT compute
            return !map_is_matmul(m);
        }
        n.as_any().downcast_ref::<nodes::Accum>().is_some()
            || n.as_any().downcast_ref::<nodes::AccumBigTile>().is_some()
    }
    fn is_io(n:&Box<dyn Node>)->bool{ n.as_any().downcast_ref::<nodes::AddressReader>().is_some() || n.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some() || n.as_any().downcast_ref::<nodes::RandomAddressReader>().is_some() || n.as_any().downcast_ref::<nodes::AddressWriter>().is_some() || n.as_any().downcast_ref::<nodes::RandomAddressWriter>().is_some() || n.as_any().downcast_ref::<nodes::MetaDataGen>().is_some() || n.as_any().downcast_ref::<nodes::SelectGen>().is_some() }
    fn is_pmu(n:&Box<dyn Node>)->bool{ n.as_any().downcast_ref::<nodes::Bufferize>().is_some() }
    fn is_matmul(n:&Box<dyn Node>)->bool{
        if n.as_any().downcast_ref::<nodes::MatmulT>().is_some() { return true; }
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() {
            return map_is_matmul(m);
        }
        false
    }

    // --------- main entry ---------
    pub fn convert_to_bluespec(&mut self, nodes: &Vec<Box<dyn Node>>, groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>) {
        let all_node_ids: Vec<usize> = groups.iter().flat_map(|(_, ids, _)| ids.clone()).collect();
        let ch_k = assign_edge_ports(nodes, &all_node_ids, MAX_PORTS);

        // Compute primary compute type token for each group (for InstructionIdx.compute_type)
        let group_ctoks: Vec<String> = groups.iter().map(|(_, _, nts)| {
            let ct = if nts.iter().any(|n| matches!(n, NodeType::IO)) {
                "ComputeType_IO"
            } else if nts.iter().any(|n| matches!(n, NodeType::Matmul)) {
                "ComputeType_MMU"
            } else if nts.iter().any(|n| matches!(n, NodeType::PMU)) {
                "ComputeType_PMU"
            } else if nts.iter().any(|n| matches!(n, NodeType::ElementWise)) {
                "ComputeType_CU"
            } else {
                "ComputeType_MU"
            };
            ct.to_string()
        }).collect();

        // header
        let mut pkg = String::new();
        pkg.push_str("package PackedConfigs;\nimport Reconfigurable_Any::*;\nimport SerDesInstruction::*;\nimport Types::*;\nimport Parameters::*;\nimport Configs::*;\nimport Operation::*;\nimport Vector::*;\nimport List::*;\nimport StmtFSM::*;\nimport ReconfigurableMemoryUnit::*;\nimport ReconfigurableMatmulUnit::*;\nimport ReconfigurableMetaUnit::*;\nimport ReconfigurableScalarUnit::*;\nimport ReconfigurableIOUnit::*;\n");

        // let mut template_nts: HashMap<String, Vec<NodeType>> = HashMap::new();
        
        // typedefs
        let mut seen = HashSet::new();
        let mut to_import: Vec<String> = Vec::new();
        for (gname, _, nts) in groups { 
            if seen.insert(gname.clone()) { 
                // pkg.push_str(&self.emit_typedef_for_template(gname, nts)); 
                let pkg_src = self.emit_package_for_template(gname, nts);
                std::fs::write(
                    format!("{}/Reconfigurable_{}.bsv", self.name, gname.replace('-', "_")),
                    pkg_src
                ).unwrap();
                to_import.push(gname.replace('-', "_"));
            } 
        }

        for t in &to_import {
            pkg.push_str(&format!("import Reconfigurable_{}::*;\n", t));
        }
        
        self.emit_vec_from_list_pad_helper(&mut pkg);

        // channels universe
        let outs: HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_outputs()).collect();
        let ins:  HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_inputs()).collect();
        let all: HashSet<ChannelID> = ins.union(&outs).cloned().collect();
        self.channel_map = all.iter().enumerate().map(|(i,ch)| (ch.clone(), i as i32)).collect();
        let ch_to_dst = Self::build_ch_to_dst(nodes, groups);

        // configs
        pkg.push_str("\n// Group Configurations\n");
        for (sid, (gname, node_ids, nts)) in groups.iter().enumerate() {
            let meta_by = collect_meta_cfg_for_group(nodes, node_ids, &ch_k);
            let comp_by = collect_compute_cfg_for_group(nodes, node_ids, &ch_k);
            let io_by = collect_io_cfg_for_group(nodes, node_ids, &ch_k, &ch_to_dst, sid);
            let pmu_by = collect_pmu_cfg_for_group(nodes, node_ids, &ch_k, sid);
            let mmu_by = collect_mmu_cfg_for_group(nodes, node_ids, &ch_k, sid);

            // per-type id streams
            let mut ids_meta = Vec::new(); let mut ids_cu = Vec::new(); let mut ids_io = Vec::new();
            for &nid in node_ids { let n=&nodes[nid]; if Self::is_meta(n){ids_meta.push(n.get_id());} else if Self::is_compute(n){ids_cu.push(n.get_id());} else if Self::is_io(n){ids_io.push(n.get_id());} }
            
            // targets
            // let mut tg: BTreeSet<(usize,u32)> = BTreeSet::new();
            // let mut targets_slots = vec![format!("InstructionIdx{{ id:0, compute_type:{} }}", group_ctoks[sid]); MAX_PORTS as usize];
            let mut targets_elems: Vec<(usize, String)> = Vec::new();
            for &nid in node_ids {
                for ch in nodes[nid].get_outputs() {
                    if let Some(&(dg, _dp)) = ch_to_dst.get(&ch) {
                        if dg != sid {
                            let k = *ch_k.get(&ch).expect("missing k") as usize;
                            targets_elems.push((
                                k,
                                format!("tagged Valid GlobalPortID{{ sid: InstructionIdx{{ id:{}, compute_type:{} }}, pid: {} }}", dg, group_ctoks[dg], k)
                            ));
                        }
                    }
                }
            }
            // emit only actual elems, sorted by port index
            targets_elems.sort_by_key(|(k, _)| *k);
            let targets_list = targets_elems.iter().rev()
                .fold("Nil".to_string(), |acc, (_k, s)| format!("Cons({}, {})", s, acc));
            // fields.push(format!(
            //     "    targets: vecFromListPad({}, GlobalPortID{{sid:0, pid:0}})",
            //     targets_list
            // ));
            // let targets: Vec<(usize,u32)> = tg.into_iter().collect();
            
            // queues built from THIS group's indices
            let q_io: Vec<usize> = node_ids.iter().copied()
                .filter(|&ix| Self::is_io(&nodes[ix])).collect();
            let q_meta: Vec<usize> = node_ids.iter().copied()
                .filter(|&ix| Self::is_meta(&nodes[ix])).collect();
            let q_cu: Vec<usize> = node_ids.iter().copied()
                .filter(|&ix| Self::is_compute(&nodes[ix])).collect();
            let q_pmu: Vec<usize> = node_ids.iter().copied()
                .filter(|&ix| Self::is_pmu(&nodes[ix])).collect();
            let q_mmu: Vec<usize> = node_ids.iter().copied()
                .filter(|&ix| Self::is_matmul(&nodes[ix])).collect();

            let (mut i_meta, mut i_cu, mut i_io, mut i_pmu, mut i_mmu) = (0usize, 0usize, 0usize, 0usize, 0usize);

            let mut fields: Vec<String> = Vec::new();
            let (mut cu_ctr, mut mu_ctr, mut io_ctr, mut pmu_ctr, mut mmu_ctr) = (1, 1, 1, 1, 1);

            for nt in nts {
                match nt {
                    NodeType::Meta => {
                        let name = format!("mu{}", mu_ctr); mu_ctr += 1;
                        if i_meta < q_meta.len() {
                            let idx = q_meta[i_meta]; i_meta += 1;
                            let id  = nodes[idx].get_id();
                            let cfg = if let Some(meta) = meta_by.get(&id) {
                                let __cfg = self.emit_meta_union(meta);
                                __cfg
                            } else {
                                format!("tagged Invalid /* missing meta cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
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
                                let __cfg = self.emit_compute_union(cc);
                                __cfg
                            } else {
                                format!("tagged Invalid /* missing compute cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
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
                                let __cfg = self.emit_pmu_union(cc);
                                __cfg
                            } else {
                                format!("tagged Invalid /* missing pmu cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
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
                                let __cfg = self.emit_mmu_union(cc);
                                __cfg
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
                                let __cfg = self.emit_io_union(ic);
                                __cfg
                            } else {
                                format!("tagged Invalid /* missing IO cfg id {} */", id)
                            };
                            fields.push(format!("    {}: {},", name, cfg));
                        } else {
                            fields.push(format!("    {}: tagged Invalid /* no IO node in group */,", name));
                        }
                    }
                }
            }
            fields.push(format!("    id: InstructionIdx{{ id:{}, compute_type: {} }},", sid, group_ctoks[sid]));
            // fields.push(format!("    targets: vecFromListPad({}, GlobalPortID{{sid:0, pid:0}})", Self::bsv_gp_list(&targets)));
            fields.push(format!("    targets: vecFromListPad({}, tagged Invalid)", targets_list));
            pkg.push_str(&format!("Reconfigurable{}_Config config_{} = Reconfigurable{}_Config {{\n{}\n }};\n", gname.replace('-', "_"), sid, gname.replace('-', "_"), fields.join("\n")));
        }

        // smoke
        // pkg.push_str("\n(* synthesize *)\nmodule mkPackedConfigsSmoke(Empty);\n");
        // pkg.push_str("    InstructionEncoder#(AnyReconfigurableConfig) encoder <- mkInstructionEncoder;\n");
        // pkg.push_str("    mkAutoFSM (\n        seq\n");
        // for i in 0..groups.len() { pkg.push_str(&format!("            let _c{} = config_{};\n", i, i)); } \\ TODO: replace with "scheduler_type.add(config)" -> gotta get type info for group
        // pkg.push_str("            par\n                scheduler_type.start();\n            endpar\n        endseq\n    );\n");
        // let mut sched_calls = String::new();
        // for (sid, (_gname, _node_ids, nts)) in groups.iter().enumerate() {
        //     let sched = if nts.iter().any(|nt| *nt == NodeType::IO) {
        //         "scheduler_io"
        //     } else if nts.iter().any(|nt| *nt == NodeType::Matmul) {
        //         "scheduler_matmul"
        //     } else if nts.iter().any(|nt| *nt == NodeType::PMU) {
        //         "scheduler_pmu"
        //     } else if nts.iter().any(|nt| *nt == NodeType::ElementWise) {
        //         "scheduler_compute"
        //     } else {
        //         "scheduler_meta"
        //     };

        //     let cfg_name = format!("config_{}", sid);
        //     sched_calls.push_str(&format!("            {}.write_config({});\n", sched, cfg_name));
        // }
        // pkg.push_str(&format!(
        //     "{calls}            par\n                scheduler_io.start();\n                scheduler_meta.start();\n                scheduler_pmu.start();\n                scheduler_matmul.start();\n                scheduler_compute.start();\n            endpar\n        endseq\n    );\n",
        //     calls = sched_calls
        // ));

        // let mut enc_calls = String::new();
        // for (sid, (gname, _node_ids, _nts)) in groups.iter().enumerate() {
        //     let tag  = tag_from_template(gname);         // e.g., Tag_META_CHAIN_1
        //     let cfgn = format!("config_{}", sid);        // e.g., config_12
        //     enc_calls.push_str(&format!(
        //         "            encoder.writeInstruction(tagged {} {});\n",
        //         tag, cfgn
        //     ));
        // }
        // // pkg.push_str(&format!(
        // //     "{calls}            par\n                encoder.start();\n            endpar\n        endseq\n    );\n",
        // //     calls = enc_calls
        // // ));
        // pkg.push_str(&format!(
        //     "{calls}            action\n                $display(\"PackedConfigs: touched all configs (0..{})\"); $finish(0);\n            endaction\n        endseq\n    );\n",
        //     groups.len(), calls = enc_calls
        // ));

        // // pkg.push_str(&format!("    rule done; $display(\"PackedConfigs: touched all configs (0..{})\"); $finish(0); endrule\nendmodule\n", groups.len()));
        // pkg.push_str("\nendmodule\n\nendpackage\n");

//         let num = groups.len();
//         let mut arms = String::new();
//         for (sid, (gname, _, _)) in groups.iter().enumerate() {
//             let tag  = tag_from_template(gname);
//             arms.push_str(&format!(
//                 "          {sid}: encoder.writeInstruction(tagged {tag} config_{sid});\n"
//             ));
//         }

//         pkg.push_str(&format!(r#"
// (* synthesize *)
// module mkPackedConfigsSmoke(Empty);
//     InstructionEncoder#(AnyReconfigurableConfig) encoder <- mkInstructionEncoder;
//     Reg#(UInt#(32)) idx <- mkReg(0);

//     mkAutoFSM (
//     seq
//         while (idx < fromInteger({num}))
//             action
//                 case (idx)
//         {arms}          default: noAction;
//                 endcase
//                 idx <= idx + 1;
//             endaction
//             action
//                 $display("PackedConfigs: touched all configs (0..{num})");
//                 $finish(0);
//             endaction
//         endseq
//     );
// endmodule
// endpackage
//         "#));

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
  InstructionEncoder#(AnyReconfigurableConfig) encoder <- mkInstructionEncoder;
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
    action $display("PackedConfigs: touched all configs (0..{num})"); $finish(0); endaction
  endseq);
endmodule
endpackage
"#, block=block, num=num, outer=outer);
        pkg.push_str(&smoke);

        std::fs::write(format!("{}/PackedConfigs.bsv", self.name), pkg).unwrap(); 

        // ---- emit a tiny union file for all generated config types
        fn bsv_ident_from_template(t: &str) -> String {
            let mut s = t.replace('-', "_");
            if s.is_empty() || !s.chars().next().unwrap().is_ascii_alphabetic() { s.insert(0, 'T'); }
            s.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '_' }).collect()
        }
        fn tag_from_template(t: &str) -> String { format!("Tag_{}", bsv_ident_from_template(t)) }
        fn typename_from_template(t: &str) -> String { format!("Reconfigurable{}_Config", bsv_ident_from_template(t)) }

        let mut any = String::new();
        any.push_str("package Reconfigurable_Any;\n");
        for t in &to_import { any.push_str(&format!("import Reconfigurable_{}::*;\n", t)); }
        any.push_str("\ntypedef union tagged {\n");
        for t in &to_import {
            let ty  = typename_from_template(t);
            let tag = tag_from_template(t);
            any.push_str(&format!("  {} {};\n", ty, tag));
        }
        any.push_str("} AnyReconfigurableConfig deriving (Bits, FShow);\nendpackage\n");
        std::fs::write(format!("{}/Reconfigurable_Any.bsv", self.name), any).unwrap();
    }
}
