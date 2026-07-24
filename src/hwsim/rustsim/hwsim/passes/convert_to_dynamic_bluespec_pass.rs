use std::{any, collections::{BTreeSet, HashMap, HashSet}};

use dam::channel::ChannelID;
// use graphviz_rust::dot_structures::Edge;
use itertools::Itertools;

use crate::{hwsim::{graph::{function::{Operation, TypelessFunction}, node_visitor::NodeVisitor, nodes::{self, Node}}, passes::nodetype::{NodeType, NodeTypeVisitor}, scalar::Scalar}, test::tensor_to_step::tiled_tensor_to_step};

#[derive(Clone, Debug)]
pub enum MetaCfg {
    AccumRetile { rank: u32, input_idx: i32, output_idx: i32 },
    Broadcast { input_idx: i32, output_idx: Vec<Option<u32>> },
    Flatten { input_idx: i32, output_idx: i32, rank: u32 },
    Partition { input_idx: u32, sel_idx: u32, output_idx: Vec<Option<u32>>, min_sel_idx: i32 },
    Promote { input_idx: i32, output_idx: i32, rank: u32 },
    Reassemble { input_idx: Vec<Option<u32>>, output_idx: u32, num_inputs: u32,
    sel_fifo_idx: u32, idx_lo: u32, idx_hi: u32, partition_indices: Vec<i32> },
    RepeatStatic{ input_idx: i32, output_idx: i32, num_repeats: i32 },
    TiledReshape{ chunk_size: i32, num_cols: i32, num_rows: i32, pad_value: Option<i64>, input_idx: i32, output_idx: i32 },
    RetileStreamify{ filter_mask: bool, split_row: bool, input_idx: i32, output_idx: i32 },
}

#[derive(Clone, Debug)]
pub enum ComputeCfg {
    UnaryMap { opc_tok: String, input_idx: i32, output_idx: i32 },
    BinaryMap { opc_tok: String, input_idx: [i32; 2], output_idx: i32 },
    Accum    { opc_tok: String, rank: u32, init_scalar_zero: bool, input_idx: i32, output_idx: i32 },
    AccumBigTile {
        opc_tok: String, rank: u32,
        input_idx: i32, partial_input_idx: i32,
        partial_output_idx: i32, output_idx: i32,
    },
}

fn opcode_tok(op: &Operation) -> &'static str {
    use Operation::*;
    match op {
        Add(..)      => "ADD_FP32",
        Sub(..)      => "SUB_FP32",
        Mul(..)      => "MUL_FP32",
        Div(..)      => "DIV_FP32",
        Lt(..)       => "LT_FP32",
        Leq(..)      => "LEQ_FP32",
        Max(..)      => "MAX_FP32",
        Min(..)      => "MIN_FP32",
        Exp(..)      => "EXP_FP32",
        Pow(..)      => "POW_FP32",
        Cos(..)      => "COS_FP32",
        Sin(..)      => "SIN_FP32",
        Tanh(..)     => "TANH_FP32",
        Silu(..)     => "SILU_FP32",
        Identity(..) => "ID",
        Square(..)   => "SQUARE_FP32",
        Matmul(..)   => "MATMUL_FP32",
        MatmulT(..)  => "MATMUL_T_FP32",
        ScaleAdd(..) => "SCALE_ADD_FP32",
        _ => "ID",
    }
}

pub fn collect_meta_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>,
    node_ids: &[usize],
    group_local_in: &HashMap<ChannelID,u32>,
    group_local_out: &HashMap<ChannelID,u32>,
) -> HashMap<usize, MetaCfg> {
    let want: std::collections::HashSet<_> = node_ids.iter().cloned().collect();
    let mut m = HashMap::new();
    for n in nodes.iter() {
        let id = n.get_id();
        if !want.contains(&id) { continue; }

        // RepeatStatic
        if let Some(rt) = n.as_any().downcast_ref::<nodes::RepeatStatic>() {
            let inp  = rt.get_inputs()[0];
            let outp = rt.get_outputs()[0];
            let ii = *group_local_in.get(&inp).unwrap_or(&0);
            let oo = *group_local_out.get(&outp).unwrap_or(&0);
            m.insert(id, MetaCfg::RepeatStatic{
                input_idx: ii as i32, output_idx: oo as i32, num_repeats: rt.count as i32
            });
            continue;
        }

        // Broadcast
        if let Some(bc) = n.as_any().downcast_ref::<nodes::Broadcast>() {
            let inp = bc.get_inputs()[0];
            let ii = *group_local_in.get(&inp).unwrap_or(&0);
            let outs = bc.get_outputs()
                .iter()
                .map(|ch| group_local_out.get(ch).cloned().map(|v| v as u32))
                .collect::<Vec<_>>();
            m.insert(id, MetaCfg::Broadcast{ input_idx: ii as i32, output_idx: outs });
            continue;
        }

        // Flatten
        if let Some(fl) = n.as_any().downcast_ref::<nodes::Flatten>() {
            let ii = *group_local_in.get(&fl.get_inputs()[0]).unwrap_or(&0);
            let oo = *group_local_out.get(&fl.get_outputs()[0]).unwrap_or(&0);
            m.insert(id, MetaCfg::Flatten{
                input_idx: ii as i32, output_idx: oo as i32, rank: fl.ranks[0] as u32
            });
            continue;
        }

        // Promote
        if let Some(pm) = n.as_any().downcast_ref::<nodes::Promote>() {
            let ii = *group_local_in.get(&pm.get_inputs()[0]).unwrap_or(&0);
            let oo = *group_local_out.get(&pm.get_outputs()[0]).unwrap_or(&0);
            m.insert(id, MetaCfg::Promote{
                input_idx: ii as i32, output_idx: oo as i32, rank: pm.rank as u32
            });
            continue;
        }

        // Partition (assumes data on inputs[0], selector on inputs[1]; adjust if needed)
        if let Some(pt) = n.as_any().downcast_ref::<nodes::Partition>() {
            let data_in = pt.get_inputs()[0];
            let sel_in  = pt.get_inputs()[1];
            let ii = *group_local_in.get(&data_in).unwrap_or(&0) as u32;
            let ss = *group_local_in.get(&sel_in).unwrap_or(&0) as u32;
            let outs = pt.get_outputs()
                .iter()
                .map(|ch| group_local_out.get(ch).cloned().map(|v| v as u32))
                .collect::<Vec<_>>();
            m.insert(id, MetaCfg::Partition{
                input_idx: ii, sel_idx: ss, output_idx: outs, min_sel_idx: pt.min_sel_idx as i32
            });
            continue;
        }

        // Reassemble (example; align with your concrete fields)
        if let Some(ra) = n.as_any().downcast_ref::<nodes::Reassemble>() {
            let in_maybe = ra.get_inputs().iter()
                .map(|ch| group_local_in.get(ch).cloned().map(|v| v as u32))
                .collect::<Vec<_>>();
            let out_idx = *group_local_out.get(&ra.get_outputs()[0]).unwrap_or(&0) as u32;
            m.insert(id, MetaCfg::Reassemble{
                input_idx: in_maybe,
                output_idx: out_idx,
                num_inputs: ra.inputs.len() as u32,
                sel_fifo_idx: (ra.inputs.len() - 1) as u32,
                idx_lo: ra.idx_lo as u32,
                idx_hi: ra.idx_hi as u32,
                partition_indices: ra.partition_indices.iter().map(|&x| x as i32).collect(),
            });
            continue;
        }

        // TiledReshape
        if let Some(tr) = n.as_any().downcast_ref::<nodes::TiledReshape>() {
            let ii = *group_local_in.get(&tr.get_inputs()[0]).unwrap_or(&0);
            let oo = *group_local_out.get(&tr.get_outputs()[0]).unwrap_or(&0);
            let pad = match tr.elem { Some(crate::hwsim::scalar::Scalar::I32(v)) => Some(v as i64), _ => None };
            m.insert(id, MetaCfg::TiledReshape{
                chunk_size: tr.chunk_size as i32,
                num_cols: tr.rank_1_elements as i32,
                num_rows: tr.rank_2_elements as i32,
                pad_value: pad,
                input_idx: ii as i32,
                output_idx: oo as i32
            });
            continue;
        }

        // RetileStreamify
        if let Some(rs) = n.as_any().downcast_ref::<nodes::TiledRetileStreamify>() {
            let ii = *group_local_in.get(&rs.get_inputs()[0]).unwrap_or(&0);
            let oo = *group_local_out.get(&rs.get_outputs()[0]).unwrap_or(&0);
            m.insert(id, MetaCfg::RetileStreamify{
                filter_mask: rs.filter_mask.is_some(),
                split_row: rs.split_row,
                input_idx: ii as i32,
                output_idx: oo as i32
            });
            continue;
        }

        if let Some(ar) = n.as_any().downcast_ref::<nodes::AccumRetile>() {
            let ii = *group_local_in.get(&ar.get_inputs()[0]).unwrap_or(&0);
            let oo = *group_local_out.get(&ar.get_outputs()[0]).unwrap_or(&0);
            m.insert(id, MetaCfg::AccumRetile {
                rank: ar.rank as u32,
                input_idx: ii as i32,
                output_idx: oo as i32,
            });
            continue;
        }

        // AccumBigTile uses the same meta tag as hardware AccumRetile gather.
        if let Some(ar) = n.as_any().downcast_ref::<nodes::AccumBigTile>() {
            let ii = *group_local_in.get(&ar.get_inputs()[0]).unwrap_or(&0);
            let oo = *group_local_out.get(&ar.get_outputs()[0]).unwrap_or(&0);
            m.insert(id, MetaCfg::AccumRetile{
                rank: ar.rank as u32,
                input_idx: ii as i32,
                output_idx: oo as i32
            });
            continue;
        }

        if let Some(bar) = n.as_any().downcast_ref::<nodes::BigAccumRetile>() {
            let ii = *group_local_in.get(&bar.get_inputs()[0]).unwrap_or(&0);
            let oo = *group_local_out.get(&bar.get_outputs()[1]).unwrap_or(&0);
            m.insert(id, MetaCfg::AccumRetile{
                rank: bar.rank as u32,
                input_idx: ii as i32,
                output_idx: oo as i32
            });
            continue;
        }
    }
    m
}

pub fn collect_compute_cfg_for_group(
    nodes: &Vec<Box<dyn Node>>,
    node_ids: &[usize],
    in_idx:  &HashMap<ChannelID,u32>,
    out_idx: &HashMap<ChannelID,u32>,
) -> HashMap<usize, ComputeCfg> {
    let want: std::collections::HashSet<_> = node_ids.iter().cloned().collect();
    let mut m = HashMap::new();

    for n in nodes {
        let id = n.get_id();
        if !want.contains(&id) { continue; }

        // UnaryMap
        if let Some(u) = n.as_any().downcast_ref::<nodes::Map>() {
            if u.func.n_inputs == 1 {
                let ii = *in_idx.get(&u.get_inputs()[0]).unwrap_or(&0) as i32;
                let oo = *out_idx.get(&u.get_outputs()[0]).unwrap_or(&0) as i32;
                m.insert(id, ComputeCfg::UnaryMap {
                    opc_tok: opcode_tok(&u.func.operations[0].0).to_string(),
                    input_idx: ii, output_idx: oo,
                });
                continue;
            }
        }

        // BinaryMap
        if let Some(b) = n.as_any().downcast_ref::<nodes::Map>() {
            if b.func.n_inputs == 2 {
                let i0 = *in_idx.get(&b.get_inputs()[0]).unwrap_or(&0) as i32;
                let i1 = *in_idx.get(&b.get_inputs()[1]).unwrap_or(&0) as i32;
                let oo = *out_idx.get(&b.get_outputs()[0]).unwrap_or(&0) as i32;
                m.insert(id, ComputeCfg::BinaryMap {
                    opc_tok: opcode_tok(&b.func.operations[0].0).to_string(),
                    input_idx: [i0, i1], output_idx: oo,
                });
                continue;
            }
        }

        // Accum
        if let Some(a) = n.as_any().downcast_ref::<nodes::Accum>() {
            let ii = *in_idx.get(&a.get_inputs()[0]).unwrap_or(&0) as i32;
            let oo = *out_idx.get(&a.get_outputs()[0]).unwrap_or(&0) as i32;
            m.insert(id, ComputeCfg::Accum {
                opc_tok: opcode_tok(&a.fold.operations[0].0).to_string(),
                rank: a.rank as u32,
                init_scalar_zero: true, // emit 0; adjust if you carry a real init
                input_idx: ii, output_idx: oo,
            });
            continue;
        }

        // AccumBigTile
        if let Some(abt) = n.as_any().downcast_ref::<nodes::AccumBigTile>() {
            // inputs: [main, partial], outputs: [partial_out, final_out]
            let main_i   = *in_idx.get(&abt.get_inputs()[0]).unwrap_or(&0) as i32;
            let part_i   = *in_idx.get(&abt.get_inputs()[1]).unwrap_or(&0) as i32;
            let part_o   = 0; // by convention in your RTL
            let final_o  = 1;
            m.insert(id, ComputeCfg::AccumBigTile {
                opc_tok: opcode_tok(&abt.fold.operations[0].0).to_string(),
                rank: abt.rank as u32,
                input_idx: main_i, partial_input_idx: part_i,
                partial_output_idx: part_o, output_idx: final_o,
            });
            continue;
        }
    }
    m
}


pub struct ConvertPackedToDynamicBluespecPass {
    bluespec_code: String,
    name: String,
    channel_map: HashMap<ChannelID, i32>,
}

impl ConvertPackedToDynamicBluespecPass {
    pub fn new(name: String) -> Self {
        // Create (or empty) the "gen_bsv" folder at the start of the pass.
        let gen_bsv_path = std::path::Path::new(&name);
        if gen_bsv_path.exists() {
            // Remove all files in the directory from previous runs.
            for entry in std::fs::read_dir(gen_bsv_path).unwrap() {
                let entry = entry.unwrap();
                let path = entry.path();
                if path.is_file() {
                    std::fs::remove_file(path).unwrap();
                } else if path.is_dir() {
                    std::fs::remove_dir_all(path).unwrap();
                }
            }
        } else {
            std::fs::create_dir(gen_bsv_path).unwrap();
        }

        Self {
            channel_map: HashMap::new(),
            bluespec_code: String::new(),
            name: name,
        }
    }

    // ---------- BSV literal helpers ----------
    fn bsv_i32(x: i32) -> String { format!("{}", x) }
    fn bsv_u32(x: u32) -> String { format!("{}", x) }
    fn bsv_bool(b: bool) -> String { if b { "True".into() } else { "False".into() } }
    fn bsv_maybe_u32(x: Option<u32>) -> String {
        match x { Some(v) => format!("tagged Valid {}", Self::bsv_u32(v)), None => "tagged Invalid".into() }
    }
    fn bsv_list(items: &[String]) -> String {
        items.iter().rev().fold("nil".to_string(), |acc, s| format!("cons({}, {})", s, acc))
    }
    fn bsv_gp_list(items: &[(usize,u32)]) -> String {
        items.iter().rev().fold("nil".to_string(), |acc,(sid,pid)| {
            format!("cons(GlobalPortID{{sid:{}, pid:{}}}, {})", sid, pid, acc)
        })
    }

    // Emits the helper into package once (call before instances)
    fn emit_vec_from_list_pad_helper(&mut self) {
        self.bluespec_code.push_str(
        "function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)\n provisos (Add#(a,b,n));\n Vector#(n, t) v = replicate(pad);\n Integer i = 0;\n List#(t) y = xs;\n while (i < valueOf(n) && y != Nil) begin\n v[i] = head(y); y = tail(y); i = i + 1;\n end\n return v;\nendfunction\n\n"
        );
    }

    // fn is_meta(n: &Box<dyn Node>) -> bool {
    //     n.as_any().downcast_ref::<nodes::RepeatStatic>().is_some()
    //     || n.as_any().downcast_ref::<nodes::Broadcast>().is_some()
    //     || n.as_any().downcast_ref::<nodes::Flatten>().is_some()
    //     || n.as_any().downcast_ref::<nodes::Partition>().is_some()
    //     || n.as_any().downcast_ref::<nodes::Promote>().is_some()
    //     || n.as_any().downcast_ref::<nodes::Reassemble>().is_some()
    //     || n.as_any().downcast_ref::<nodes::TiledReshape>().is_some()
    //     || n.as_any().downcast_ref::<nodes::TiledRetileStreamify>().is_some()
    //     || n.as_any().downcast_ref::<nodes::RetileStreamify>().is_some()
    // }
    // fn is_compute(n: &Box<dyn Node>) -> bool {
    //     n.as_any().downcast_ref::<nodes::Map>().is_some()
    //     || n.as_any().downcast_ref::<nodes::Accum>().is_some()
    //     || n.as_any().downcast_ref::<nodes::AccumBigTile>().is_some()
    // }
    // fn is_io(n: &Box<dyn Node>) -> bool {
    //     n.as_any().downcast_ref::<nodes::AddressReader>().is_some()
    //     || n.as_any().downcast_ref::<nodes::AddressWriter>().is_some()
    //     || n.as_any().downcast_ref::<nodes::DynOffChipLoad>().is_some()
    // }

    pub fn emit_typedef_for_template(&self, template_name: &str, node_types: &[NodeType]) -> String {
        let mut config_fields = Vec::new();
        let mut state_fields = Vec::new();
        
        // Generate numbered fields based on node types
        let mut cu_counter = 1;
        let mut mu_counter = 1;
        let mut mmu_counter = 1;
        let mut pmu_counter = 1;
        
        for nt in node_types {
            let (field_name, config_type, state_type) = match nt {
                NodeType::PMU => {
                    let name = format!("pmu{}", pmu_counter);
                    pmu_counter += 1;
                    (name, 
                     "Maybe#(ReconfigurablePMUConfig)".to_string(),
                     "Maybe#(ReconfigurablePMUState)".to_string())
                },
                NodeType::ElementWise => {
                    let name = format!("cu{}", cu_counter);
                    cu_counter += 1;
                    (name, 
                     "Maybe#(ReconfigurableComputeUnitConfig)".to_string(),
                     "Maybe#(ReconfigurableComputeUnitState)".to_string())
                },
                NodeType::Meta => {
                    let name = format!("mu{}", mu_counter);
                    mu_counter += 1;
                    (name,
                     "Maybe#(ReconfigurableMetaUnitConfig)".to_string(),
                     "Maybe#(ReconfigurableMetaUnitState)".to_string())
                },
                NodeType::IO => {
                    let name = format!("io{}", cu_counter);
                    cu_counter += 1;
                    (name,
                     "Maybe#(ReconfigurableIOUnitConfig)".to_string(),
                     "Maybe#(ReconfigurableIOUnitState)".to_string())
                },
                NodeType::Matmul => {
                    let name = format!("mm{}", mmu_counter);
                    mmu_counter += 1;
                    (name,
                     "Maybe#(ReconfigurableMMUConfig)".to_string(),
                     "Maybe#(ReconfigurableMMUState)".to_string())
                },
            };
            
            config_fields.push(format!("    {} {};", config_type, field_name));
            state_fields.push(format!("    {} {};", state_type, field_name));
        }
        
        // Add common fields
        config_fields.push("    StreamID id;".to_string());
        config_fields.push("    Vector#(NUM_OUTPUTS, GlobalPortID) targets;".to_string());
        
        state_fields.push("    Vector#(NUM_STAGES, Vector#(NUM_INPUTS, Maybe#(ChannelMessage))) fifo_state;".to_string());
        state_fields.push("    Vector#(NUM_INPUTS, MessageCtr) input_counters;".to_string());
        state_fields.push("    Vector#(NUM_OUTPUTS, MessageCtr) output_counters;".to_string());
        
        format!(
            "// Configuration for {}\n\
             typedef struct {{\n\
             {}\n\
             }} Reconfigurable{}_Config deriving (Bits, FShow);\n\
             \n\
             typedef struct {{\n\
             {}\n\
             }} Reconfigurable{}_State deriving (Bits, FShow);\n",
            template_name,
            config_fields.join("\n"),
            template_name.replace("-", "_"),
            state_fields.join("\n"),
            template_name.replace("-", "_")
        )
    }

    fn build_group_local_io(nodes: &[Box<dyn Node>], node_ids: &[usize]) -> (HashMap<ChannelID,u32>, HashMap<ChannelID,u32>) {
        let mut in_map = HashMap::new();
        let mut out_map = HashMap::new();
        let mut ins: Vec<ChannelID> = Vec::new();
        let mut outs: Vec<ChannelID> = Vec::new();
        for &nid in node_ids {
            for ch in nodes[nid].get_inputs() { if !ins.contains(&ch) { ins.push(ch.clone()); } }
            for ch in nodes[nid].get_outputs() { if !outs.contains(&ch) { outs.push(ch.clone()); } }
        }
        for (i,ch) in ins.into_iter().enumerate() { in_map.insert(ch, i as u32); }
        for (i,ch) in outs.into_iter().enumerate() { out_map.insert(ch, i as u32); }
        (in_map, out_map)
    }

    fn build_ch_to_dst(nodes: &[Box<dyn Node>], groups: &[(String, Vec<usize>, Vec<NodeType>)]) -> HashMap<ChannelID,(usize,u32)> {
        let mut m = HashMap::new();
        for (gid, (_gname, node_ids, _)) in groups.iter().enumerate() {
            let mut order: Vec<ChannelID> = Vec::new();
            for &nid in node_ids { for ch in nodes[nid].get_inputs() { if !order.contains(&ch) { order.push(ch.clone()); } } }
            for (i, ch) in order.into_iter().enumerate() { m.insert(ch, (gid, i as u32)); }
        }
        m
    }

    // ---------- Emit meta union ----------
    fn emit_meta_union(&self, meta: &MetaCfg, stream_id: usize) -> String {
        let sid = Self::bsv_u32(stream_id as u32);
        match meta {
            MetaCfg::AccumRetile{rank,input_idx,output_idx} =>
                format!(
                "tagged Valid (tagged Tag_AccumRetile AccumRetileConfig {{ id: {}, rank: {}, input_idx: {}, output_idx: {} }})",
                sid, Self::bsv_u32(*rank), Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx)
                ),
            MetaCfg::Broadcast{input_idx,output_idx} => {
                let lst = Self::bsv_list(&output_idx.iter().map(|o| Self::bsv_maybe_u32(*o)).collect::<Vec<_>>());
                format!(
                "tagged Valid (tagged Tag_Broadcast BroadcastConfig {{ input_idx: {}, output_idx: vecFromListPad({}, tagged Invalid), id: {} }})",
                Self::bsv_i32(*input_idx), lst, sid)
                }
            MetaCfg::Flatten{input_idx,output_idx,rank} =>
                format!(
                "tagged Valid (tagged Tag_Flatten FlattenConfig {{ input_idx: {}, output_idx: {}, id: {}, rank: {} }})",
                Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx), sid, Self::bsv_u32(*rank)
                ),
            MetaCfg::Partition{input_idx, sel_idx, output_idx, min_sel_idx} => {
                let lst = Self::bsv_list(&output_idx.iter().map(|o| Self::bsv_maybe_u32(*o)).collect::<Vec<_>>());
                format!(
                "tagged Valid (tagged Tag_Partition PartitionConfig {{ id: {}, input_idx: {}, sel_idx: {}, output_idx: vecFromListPad({}, tagged Invalid), min_sel_idx: {} }})",
                sid, Self::bsv_u32(*input_idx), Self::bsv_u32(*sel_idx), lst, Self::bsv_i32(*min_sel_idx)
                )
                }
            MetaCfg::Promote{input_idx,output_idx,rank} =>
                format!(
                "tagged Valid (tagged Tag_Promote PromoteConfig {{ input_idx: {}, output_idx: {}, id: {}, rank: {} }})",
                Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx), sid, Self::bsv_u32(*rank)
                ),
            MetaCfg::Reassemble{input_idx, output_idx, num_inputs, sel_fifo_idx, idx_lo, idx_hi, partition_indices} => {
                let in_lst = Self::bsv_list(&input_idx.iter().map(|o| Self::bsv_maybe_u32(*o)).collect::<Vec<_>>());
                let part_lst= Self::bsv_list(&partition_indices.iter().map(|v| Self::bsv_i32(*v)).collect::<Vec<_>>());
                format!(
                "tagged Valid (tagged Tag_Reassemble ReassembleConfig {{ \
                input_idx: vecFromListPad({}, tagged Invalid), output_idx: {}, id: {}, num_inputs: {}, sel_fifo_idx: {}, \
                idx_lo: {}, idx_hi: {}, partition_indices: vecFromListPad({}, 0) }})",
                in_lst, Self::bsv_u32(*output_idx), sid, Self::bsv_u32(*num_inputs), Self::bsv_u32(*sel_fifo_idx),
                Self::bsv_u32(*idx_lo), Self::bsv_u32(*idx_hi), part_lst
                )
                }
            MetaCfg::RepeatStatic{input_idx,output_idx,num_repeats} =>
                format!(
                "tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig {{ input_idx: {}, output_idx: {}, id: {}, num_repeats: {} }})",
                Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx), sid, Self::bsv_i32(*num_repeats)
                ),
            MetaCfg::TiledReshape{chunk_size, num_cols, num_rows, pad_value, input_idx, output_idx} => {
                let pad = match pad_value { Some(v) => format!("tagged Valid fromInteger({})", v), None => "tagged Invalid".into() };
                format!(
                "tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig {{ id: {}, chunk_size: {}, num_cols: {}, num_rows: {}, pad_value: {}, input_idx: {}, output_idx: {} }})",
                sid, Self::bsv_i32(*chunk_size), Self::bsv_i32(*num_cols), Self::bsv_i32(*num_rows), pad,
                Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx)
                )
                }
            MetaCfg::RetileStreamify{filter_mask, split_row, input_idx, output_idx} =>
                format!(
                "tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig {{ id: {}, filter_mask: {}, split_row: {}, input_idx: {}, output_idx: {} }})",
                sid, Self::bsv_bool(*filter_mask), Self::bsv_bool(*split_row), Self::bsv_i32(*input_idx), Self::bsv_i32(*output_idx)
                ),
        }
    }

    fn emit_compute_union(&self, c: &ComputeCfg, stream_id: usize) -> String {
        let sid = Self::bsv_u32(stream_id as u32);
        match c {
            ComputeCfg::UnaryMap { opc_tok, input_idx, output_idx } => format!(
                "tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ \
                opc: {tok}, id: {sid}, input_idx: {ii}, output_idx: {oo} }})",
                tok = opc_tok, sid = sid, ii = Self::bsv_i32(*input_idx), oo = Self::bsv_i32(*output_idx)
            ),
            ComputeCfg::BinaryMap { opc_tok, input_idx, output_idx } => {
                let lst = Self::bsv_list(&[Self::bsv_i32(input_idx[0]), Self::bsv_i32(input_idx[1])]);
                format!(
                "tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ \
                opc: {tok}, id: {sid}, input_idx: vecFromListPad({lst}, 0), output_idx: {oo} }})",
                tok = opc_tok, sid = sid, lst = lst, oo = Self::bsv_i32(*output_idx))
            }
            ComputeCfg::Accum { opc_tok, rank, init_scalar_zero, input_idx, output_idx } => {
                let init_scalar = if *init_scalar_zero { "fromInteger(0)" } else { "fromInteger(0)" };
                format!(
                "tagged Valid (tagged Tag_Accum AccumulateConfig {{ \
                opc: {tok}, rank: {rk}, init: {init}, id: {sid}, input_idx: {ii}, output_idx: {oo} }})",
                tok = opc_tok, rk = Self::bsv_u32(*rank), init = init_scalar, sid = sid,
                ii = Self::bsv_i32(*input_idx), oo = Self::bsv_i32(*output_idx))
            }
            ComputeCfg::AccumBigTile { opc_tok, rank, input_idx, partial_input_idx, partial_output_idx, output_idx } => format!(
                "tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig {{ \
                opc: {tok}, rank: {rk}, id: {sid}, input_idx: {ii}, partial_input_idx: {pi}, partial_output_idx: {po}, output_idx: {oo} }})",
                tok = opc_tok, rk = Self::bsv_u32(*rank), sid = sid,
                ii = Self::bsv_i32(*input_idx), pi = Self::bsv_i32(*partial_input_idx),
                po = Self::bsv_i32(*partial_output_idx), oo = Self::bsv_i32(*output_idx)
            ),
        }
    }


    pub fn convert_to_bluespec(&mut self, nodes: &Vec<Box<dyn Node>>, groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>) {
        let mut typedefs = HashSet::new();
        
        // Header + helpers
        let mut pkg = String::new();
        pkg.push_str("package PackedConfigs;
import Types::*;
import Operation::*;
import Vector::*;
import List::*;
import ReconfigurableMU::*;
import ReconfigurableIO::*;
import ReconfigurableMMU::*;
import ReconfigurableCU::*;
import ReconfigurablePMU::*;
import ReconfigurableTileUnit::*;\n");
        self.emit_vec_from_list_pad_helper();
        pkg.push_str(&self.bluespec_code);
        self.bluespec_code.clear();
        
        // Typedefs per unique template
        for (group_name, _, node_types) in groups {
                if typedefs.insert(group_name.clone()) {
                    pkg.push_str(&self.emit_typedef_for_template(group_name, node_types));
            pkg.push_str("\n");
            }
        }

        // Channel universe (for optional global maps)
        let outputs: HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_outputs()).collect();
        let inputs: HashSet<ChannelID> = nodes.iter().flat_map(|n| n.get_inputs()).collect();
        let all_channels: HashSet<ChannelID> = inputs.union(&outputs).cloned().collect();
        self.channel_map = all_channels.iter().enumerate().map(|(i,ch)| (ch.clone(), i as i32)).collect();
        
        // Cross-group dst lookup for targets
        let ch_to_dst = Self::build_ch_to_dst(nodes, groups);

        // Instances
        pkg.push_str("\n// Group Configurations\n");
        for (sid, (group_name, node_ids, node_types)) in groups.iter().enumerate() {
            // Per-group local IO indexing (for meta cfg fields)
            let (local_in_idx, local_out_idx) = Self::build_group_local_io(nodes, node_ids);

            // build meta cfg just for nodes in this group
            let meta_by_node_group = collect_meta_cfg_for_group(nodes, node_ids, &local_in_idx, &local_out_idx);
            let compute_by_node_group = collect_compute_cfg_for_group(nodes, node_ids, &local_in_idx, &local_out_idx);

            // Collect targets: set of (dst_gid, dst_pid)
            let mut target_groups: BTreeSet<(usize,u32)> = BTreeSet::new();
            for &nid in node_ids {
                for ch in nodes[nid].get_outputs() {
                    if let Some(&(dg, dp)) = ch_to_dst.get(&ch) { if dg != sid { target_groups.insert((dg, dp)); } }
                }
            }
            let targets: Vec<(usize,u32)> = target_groups.into_iter().collect();

            // Emit fields according to template
            let mut fields: Vec<String> = Vec::new();
            let mut cu_counter = 1; let mut mu_counter = 1; let mut io_counter = 1; let mut mmu_counter = 1; let mut pmu_counter = 1; let mut actual_idx = 0;

            for nt in node_types.iter() {
                let (field_name, is_valid) = match nt {
                    NodeType::ElementWise => { let n = format!("cu{}", cu_counter); cu_counter+=1; (n, actual_idx < node_ids.len()) }
                    NodeType::PMU => { let n = format!("pmu{}", pmu_counter); pmu_counter+=1; (n, actual_idx < node_ids.len()) }
                    NodeType::Meta => { let n = format!("mu{}", mu_counter); mu_counter+=1; (n, actual_idx < node_ids.len()) }
                    NodeType::Matmul => { let n = format!("mmu{}", mmu_counter); mmu_counter+=1; (n, actual_idx < node_ids.len()) }
                    NodeType::IO => { let n = format!("io{}", io_counter); io_counter+=1; (n, actual_idx < node_ids.len()) }
                };
                if is_valid && actual_idx < node_ids.len() {
                    let node_id = node_ids[actual_idx];
                    let cfg_str = match nt {
                    NodeType::ElementWise => {
                        if let Some(cc) = compute_by_node_group.get(&node_id) {
                            self.emit_compute_union(cc, sid)
                        } else { "tagged Invalid".into() }
                    }
                    NodeType::PMU => format!("tagged Valid ReconfigurablePMUConfig {{ operation: Op_PMU, node_id: {} }}", node_id),
                    NodeType::Matmul => format!("tagged Valid ReconfigurableMMUConfig {{ operation: Op_Matmul, node_id: {} }}", node_id),
                    NodeType::Meta => {
                        let node_id = node_ids[actual_idx];
                        let meta = meta_by_node_group.get(&node_id);
                            // .expect("missing meta cfg for node");
                        if meta.is_some() {
                            self.emit_meta_union(meta.unwrap(), sid)
                        } else {
                            // Fallback if no meta cfg found
                            println!("Warning: No meta cfg found for node ID {} in group '{}'", node_id, group_name);
                            "tagged Invalid".into()
                        }
                        // self.emit_meta_union(meta, sid)
                    }
                    NodeType::IO => "tagged Invalid".into(), // fill if you have concrete IO cfgs
                    };
                    fields.push(format!("    {}: {},", field_name, cfg_str));
                    actual_idx += 1;
                } else {
                    fields.push(format!("    {}: tagged Invalid,", field_name));
                }
            }

            // id + targets
            fields.push(format!("    id: {},", sid));
            let lst = Self::bsv_gp_list(&targets);
            fields.push(format!("    targets: vecFromListPad({}, GlobalPortID{{sid:0, pid:0}})", lst));

            let inst = format!(
            "Reconfigurable{}_Config config_{} = Reconfigurable{}_Config {{\n{}\n }};\n",
            group_name.replace('-', "_"), sid, group_name.replace('-', "_"), fields.join("\n")
            );
            pkg.push_str(&inst);
        }

        // Touch-all smoke module
        let mut smoke = String::from(
        r#"(* synthesize *)
module mkPackedConfigsSmoke(Empty);
        "#);

        // one line per config_i
        for i in 0..groups.len() {
            smoke.push_str(&format!("    let _c{i} = config_{i};\n"));
        }

        smoke.push_str(
            &format!(
                "    rule done;
        $display(\"PackedConfigs: touched all configs (0..{})\");
        $finish(0);
    endrule
    endmodule
        ",
                groups.len()
            )
        );
        // append and close package
        pkg.push_str(&smoke);

        pkg.push_str("\nendpackage\n");
        std::fs::write(format!("{}/PackedConfigs.bsv", self.name), pkg).unwrap();
    }

    pub fn node_type_to_field(&self, nt: &NodeType, idx: usize) -> (String, String) {
        match nt {
            NodeType::ElementWise => (format!("cu{}", idx+1), "Maybe#(ReconfigurableComputeUnitConfig)".to_string()),
            NodeType::PMU => (format!("pmu{}", idx+1), "Maybe#(ReconfigurablePMUConfig)".to_string()),
            NodeType::Matmul => (format!("mmu{}", idx+1), "Maybe#(ReconfigurableMMUConfig)".to_string()),
            NodeType::Meta => (format!("mu{}", idx+1), "Maybe#(ReconfigurableMetaUnitConfig)".to_string()),
            // Add more as needed
            _ => (format!("unknown{}", idx+1), "UnknownType".to_string()),
        }
    }
    
    
    pub fn emit_tile_unit_config(&self, 
        group_name: &str,
        node_types: &[NodeType],
        node_ids: &[usize],
        stream_id: usize,
        targets: &[usize],
    ) -> String {
        let mut fields = Vec::new();
        
        // Generate fields with proper numbering
        let mut cu_counter = 1;
        let mut mu_counter = 1;
        let mut mmu_counter = 1;
        let mut pmu_counter = 1;
        let mut actual_idx = 0;
        
        for (_template_idx, nt) in node_types.iter().enumerate() {
            let (field_name, is_valid) = match nt {
                NodeType::ElementWise => {
                    let name = format!("cu{}", cu_counter);
                    cu_counter += 1;
                    (name, actual_idx < node_ids.len())
                },
                NodeType::PMU => {
                    let name = format!("cu{}", pmu_counter);
                    pmu_counter += 1;
                    (name, actual_idx < node_ids.len())
                },
                NodeType::Matmul => {
                    let name = format!("mmu{}", mmu_counter);
                    mmu_counter += 1;
                    (name, actual_idx < node_ids.len())
                },
                NodeType::Meta => {
                    let name = format!("mu{}", mu_counter);
                    mu_counter += 1;
                    (name, actual_idx < node_ids.len())
                },
                NodeType::IO => {
                    let name = format!("io{}", cu_counter);
                    cu_counter += 1;
                    (name, actual_idx < node_ids.len())
                },
            };
            
            if is_valid && actual_idx < node_ids.len() {
                let node_id = node_ids[actual_idx];
                // Generate the actual config based on node type
                let config = match nt {
                    NodeType::PMU => format!("tagged Valid ReconfigurablePMUConfig {{ \
                        operation: Op_PMU, \
                        node_id: {} \
                    }}", node_id),
                    NodeType::ElementWise => format!("tagged Valid ReconfigurableComputeUnitConfig {{ \
                        operation: Op_ElementWise, \
                        node_id: {} \
                    }}", node_id),
                    NodeType::Matmul => format!("tagged Valid ReconfigurableMMUConfig {{ \
                        operation: Op_Matmul, \
                        node_id: {} \
                    }}", node_id),
                    NodeType::Meta => format!("tagged Valid ReconfigurableMetaUnitConfig {{ \
                        node_id: {} \
                    }}", node_id),
                    _ => "tagged Invalid".to_string(),
                };
                fields.push(format!("        {}: {},", field_name, config));
                actual_idx += 1;
            } else {
                fields.push(format!("        {}: tagged Invalid,", field_name));
            }
        }
        
        // Add stream ID
        fields.push(format!("        id: {},", stream_id));
        
        // Build targets vector
        let targets_str = if targets.is_empty() {
            "nil".to_string()
        } else {
            let mut s = "nil".to_string();
            for target in targets.iter().rev() {
                s = format!("cons({}, {})", target, s);
            }
            s
        };
        fields.push(format!("        targets: {}", targets_str));
        
        format!(
            "    Reconfigurable{}_Config config_{} = Reconfigurable{}_Config {{\n{}\n    }};\n",
            group_name.replace("-", "_"),
            stream_id,
            group_name.replace("-", "_"),
            fields.join("\n")
        )
    }
}

pub struct ConvertToDynamicBluespecPass {
    hypernodes: String,
    bluespec_code: String,
    node_id_to_module_name: HashMap<usize, String>,
    tile_size: usize,
    name: String,
    num_tile_readers: usize,
    channel_map: HashMap<ChannelID, i32>,
    node_id_to_node_type: HashMap<usize, NodeType>
}

impl ConvertToDynamicBluespecPass {
    pub fn new(tile_size: usize, name: String) -> Self {
        // Create (or empty) the "gen_bsv" folder at the start of the pass.
        let gen_bsv_path = std::path::Path::new(&name);
        if gen_bsv_path.exists() {
            // Remove all files in the directory from previous runs.
            for entry in std::fs::read_dir(gen_bsv_path).unwrap() {
                let entry = entry.unwrap();
                let path = entry.path();
                if path.is_file() {
                    std::fs::remove_file(path).unwrap();
                } else if path.is_dir() {
                    std::fs::remove_dir_all(path).unwrap();
                }
            }
        } else {
            std::fs::create_dir(gen_bsv_path).unwrap();
        }

        Self {
            channel_map: HashMap::new(),
            bluespec_code: String::new(),
            node_id_to_module_name: HashMap::new(),
            tile_size: tile_size,
            name: name,
            num_tile_readers: 0,
            hypernodes: String::new(),
            node_id_to_node_type: HashMap::new()
        }
    }

    pub fn convert_to_bluespec(&mut self, nodes: &Vec<Box<dyn Node>>) {
        // Build node type map
        let mut node_visitor = NodeTypeVisitor {};
        nodes.iter().for_each(|n| {
            let nodetype = n.accept(&mut node_visitor)
                    .downcast_ref::<NodeType>()
                    .unwrap()
                    .clone();
            self.node_id_to_node_type.insert(n.get_id(), nodetype);
        });

        // Build channel map
        let outputs: HashSet<ChannelID> = nodes
            .iter()
            .flat_map(|x| {
                x.get_outputs().into_iter().map(move |output| (output))
            })
            .collect::<HashSet<_>>();
        let inputs: HashSet<ChannelID> = nodes
            .iter()
            .flat_map(|x| {
                x.get_inputs().into_iter().map(move |output| output)
            })
            .collect::<HashSet<_>>();
        let all_channels = inputs.union(&outputs)
            .cloned()
            .collect::<HashSet<_>>();

        self.channel_map = all_channels.iter()
            .enumerate()
            .map(|(i, channel)| (channel.clone(), i as i32))
            .collect::<HashMap<_, _>>();

        // Build fifos
        let fifo_code = format!("    Vector#({}, FIFO#(ChannelMessage)) fifos <- replicateM(mkFIFO);\n", all_channels.len());
        let inner_fifo_code = format!("    Vector#({}, FIFO#(ChannelMessage)) fifo_inner <- replicateM(mkFIFO);\n", inputs.len() + outputs.len());
        
        let elements_per_type = self.node_id_to_node_type.iter().fold(
            HashMap::new(),
            |mut map, (_, node_type)| {
                *map.entry(*node_type).or_insert(0) += 1;
                map
            },
        );

        let _allocation_table_fifos = elements_per_type.iter().map(|(t, no_els)| {
format!("
    Vector#({no_els}, FIFOF#(Bool)) preempt_{x} <- replicateM(mkFIFOF);
    Vector#({no_els}, Reg#(Maybe#(CNodeID))) deallocate_{x} <- replicateM(mkReg(tagged Invalid));
    Vector#({no_els}, Reg#(Maybe#(CNodeID))) mark_active_{x} <- replicateM(mkDReg(tagged Invalid));
    Vector#({no_els}, FIFOF#(Bool)) allocate_{x} <- replicateM(mkFIFOF);
    Vector#({no_els}, FIFOF#(CNodeID)) activate_{x} <- replicateM(mkFIFOF);
", no_els=no_els, x=t.name())});

        let _allocation_table = elements_per_type.iter().map(|(t, no_els)| {
            format!(
"    AllocationTable#({no_els}, {no_els}) allocator_{x} <- mkLRUAllocationTable(\
preempt_{x},\
deallocate_{x},\
mark_active_{x},\
allocate_{x},\
activate_{x}\
);", x=t.name())}).join("\n");

        self.bluespec_code.push_str(format!("\nmodule mkStep(Empty);\n").as_str());
        self.bluespec_code.push_str(fifo_code.as_str());
        self.bluespec_code.push_str(inner_fifo_code.as_str());
        for node in nodes {
            node.accept(self);
        }
        self.bluespec_code.push_str("endmodule\n");
        let code = self.get_bluespec_code();
        std::fs::write(format!("{}/Step.bsv", self.name), code).unwrap();
    }

    fn get_bluespec_code(&self) -> String {
        let ramulator_string = "";
        // let ramulator_string = if self.num_tile_readers > 0 {
        //     format!("    RamulatorArbiter_IFC#({}) ramulator_arbiter <- mkRamulatorArbiter({});\n", self.num_tile_readers, self.num_tile_readers)
        // } else {
        //     "".to_string()
        // };

        format!(
            concat!(
                "package Step;\n",
                "import Operation::*;\n",
                "import List::*;\n",
                "import FIFO::*;\n",
                "import Types::*;\n",
                "import Vector::*;\n",
                "import FShow::*;\n",
                "import Debug::*;\n",
                "import PMU::*;\n",
                "import Decoupled::*;\n",
                "import GetPut::*;\n",
                // "import RamulatorArbiter::*;\n",
                "import RandomLoad::*;\n",
                "\n",
                "{}\n",
                // "module mkStep(Empty);\n",
                "{}",
                "{}\n",
                // "endmodule\n",
                "endpackage\n"
            ),
            self.hypernodes,
            ramulator_string,
            self.bluespec_code
        )
    }

    fn get_next_module_name_and_id(&mut self, node_id: usize) -> (String, usize) {
        let name = format!("mod_{}", node_id);
        (name.clone(), node_id)
    }

    fn match_function_to_bluespec_function(&self, function: &TypelessFunction) -> String {
        assert!(function.operations.len() == 1, "We only support single operation accumulators for now.");
        match &function.operations[0].0 {
            Operation::Add(_base_op, _base_op1) => "add_tile",
            Operation::Sub(_base_op, _base_op1) => "sub_tile",
            Operation::Mul(_base_op, _base_op1) => "mul_tile",
            Operation::Div(_base_op, _base_op1) => "div_tile",
            Operation::Max(_base_op, _base_op1) => "max_tile",
            Operation::Min(_base_op, _base_op1) => "min_tile",
            Operation::Lt(_base_op, _base_op1) => "lt_tile",
            Operation::Leq(_base_op, _base_op1) => "leq_tile",
            Operation::ScaleAdd(_base_op, _base_op1, _base_op2) => "scale_add_tile",
            Operation::Negate(_base_op) => "neg_tile",
            Operation::Exp(_base_op) => "exp_tile",
            Operation::Square(_base_op) => "square_tile",
            Operation::Pow(_base_op, _base_op1) => "pow_tile",
            Operation::Sin(_base_op) => "sin_tile",
            Operation::Cos(_base_op) => "cos_tile",
            Operation::Tanh(_base_op) => "tanh_tile",
            Operation::Silu(_base_op) => "silu_tile",
            Operation::Identity(_base_op) => "identity_tile",
            Operation::Modulo(_base_op, _base_op1) => "modulo_tile",
            Operation::Matmul(_base_op, _base_op1) => "matmul_tile",
            Operation::MatmulT(_base_op, _base_op1) => "matmul_t_tile",
            Operation::RepeatStatic(_repeat_static) => "repeat_static_tile",
            Operation::ExpandStatic(_base_op, _hash_map) => "expand_static_tile",
            Operation::Permute { op: _, permute: _, transpose: _ } => "permute_tile",
            Operation::RetileRow(_base_op) => "retile_row_tile",
            Operation::RetileCol(_base_op) => "retile_col_tile",
            Operation::Rsqrt(_base_op) => "rsqrt_tile",
            Operation::RowWiseSum(_base_op) => "row_wise_sum_tile",
            Operation::IsEqual(_base_op, _base_op1) => "is_equal_tile",
            Operation::MaskRow(_base_op) => "mask_row_tile",
        }.to_string()
    }

    fn handle_hypernode(&mut self, node_id: usize, node: &nodes::Hypernode) {
        // Idea: Essentially, do everything we're doing at the higher level, but also include interfaces for inputs & outputs
        let other_code = std::mem::take(&mut self.bluespec_code);
        let other_map = std::mem::take(&mut self.channel_map);

        let all_inputs = node.get_inputs();
        let all_outputs = node.get_outputs();

        self.bluespec_code.push_str(format!(
            "(* synthesize *)\nmodule mkHypernode_{id} (Empty);\n",
            id = node_id,
        ).as_str());

        for node in &node.nodes {
            node.accept(self);
        }

        let mut input_body = String::new();
        let mut output_body = String::new();

        // Problem now: Match i/o to inner module names. hmm.
        for node in &node.nodes {
            for (mod_idx, input) in node.get_inputs().iter().enumerate() {
                if let Some(matching_input_idx) = all_inputs.iter().position(|x| x == input) {
                    let module_name = self.node_id_to_module_name.get(&node.get_id()).unwrap();
                    let str = format!("        if (i == {matching_input_idx}) begin\n            {module_name}.put({mod_idx}, t);\n        end\n");
                    input_body.push_str(str.as_str());
                }
            }
            for (mod_idx, output) in node.get_outputs().iter().enumerate() {
                if let Some(matching_output_idx) = all_outputs.iter().position(|x| x == output) {
                    let module_name = self.node_id_to_module_name.get(&node.get_id()).unwrap();
                    let str = format!("        if (i == {matching_output_idx}) begin\n            t <- {module_name}.get({mod_idx});\n        end\n");
                    output_body.push_str(str.as_str());
                }
            }
        }

        let output_block = format!(
            "    method ActionValue#(ChannelMessage) get(Int#(32) i);\n        ChannelMessage t = unpack(0);\n{output_body}\n        return t;\n    endmethod\n",
            output_body = output_body,
        );

        let input_block = format!(
            "    method Action put(Int#(32) i, ChannelMessage t);\n{input_body}\n    endmethod\n",
            input_body = input_body
        );

        self.bluespec_code.push_str(&input_block);
        self.bluespec_code.push_str(&output_block);
        self.bluespec_code.push_str("endmodule\n");

        println!("Hypernode is {:?}", self.bluespec_code);
        self.hypernodes.push_str(std::mem::take(&mut self.bluespec_code).as_str());
        self.bluespec_code.push_str(&other_code);
        self.channel_map = other_map;
    }

    fn make_port_code(&mut self, _node_id: usize, inputs: &Vec<ChannelID>, outputs: &Vec<ChannelID>) -> (String, String) {
        // Convert the inputs and outputs into Cons(x0, Cons(x1, Nil)) form
        fn to_cons_form<T: std::fmt::Display>(items: &[T], is_list: bool) -> String {
            let mut s = if is_list {String::from("Nil")} else {String::from("nil")};
            let cons = if is_list { "Cons" } else { "cons" };
            for item in items.iter().rev() {
                s = format!("{cons}({}, {})", item, s);
            }
            s
        }

        let mut instantiations = String::new();
        for port in inputs.iter().chain(outputs.iter()).unique() {
            let channel_id = self.channel_map.get(port).unwrap();
            instantiations.push_str(format!("    FIFO#(ChannelMessage) fifos[{}] <- mkFIFO;\n", channel_id).as_str());
        }

        let external_inputs: HashSet<_> = inputs.iter().collect::<HashSet<_>>().difference(&outputs.iter().collect::<HashSet<_>>()).cloned().collect();
        let external_outputs: HashSet<_> = outputs.iter().collect::<HashSet<_>>().difference(&inputs.iter().collect::<HashSet<_>>()).cloned().collect();

        let input_ports = inputs.iter().map(|channel| {
            let channel_id = self.channel_map.get(channel).unwrap();
            if external_inputs.contains(channel) {
                // instantiations.push_str(format!("    Initializable receiver_{channel_id} <- mkReceiveFromPipe(toPut(fifo_{channel_id}), {channel_id});\n").as_str());
            }
            format!("fifoToGetS(fifos[{}])", channel_id)
        }).collect::<Vec<_>>();

        let output_ports = outputs.iter().map(|channel| {
            let channel_id = self.channel_map.get(channel).unwrap();
            if external_outputs.contains(channel) {
                // instantiations.push_str(format!("    Initializable sender_{channel_id} <- mkSendIntoPipe(toGet(fifo_{channel_id}), {channel_id});\n").as_str());
            }
            format!("toPut(fifos[{}])", channel_id)
        }).collect::<Vec<_>>();

        // let init_receivers = external_inputs
        //     .iter()
        //     .map(|channel| {
        //         let channel_id = self.channel_map.get(channel).unwrap();
        //         format!("        receiver_{channel_id}.init();")
        //     })
        //     .collect::<Vec<_>>()
        //     .join("\n");
// 
        // let init_senders = external_outputs
        //     .iter()
        //     .map(|channel| {
        //         let channel_id = self.channel_map.get(channel).unwrap();
        //         format!("        sender_{channel_id}.init();")
        //     })
        //     .collect::<Vec<_>>()
        //     .join("\n");

        // let init_code = format!("    rule init;\n{init_senders}\n{init_receivers}\n    endrule\n");
        // let _xi = todo!(); // self.get_next_group_id;
        let _xi = 0;
        let init_code = String::new();

        // let init_code = format!("AllocationWrapper_IFC#({num_inputs}, {num_outputs}) wrap_mod_{x}_{xi:?} <- mkAllocationWrapper ({module_id},
        //             preempt_{x}[{xi:?}],
        //             deallocate_{x}[{xi:?}], 
        //             mark_active_{x}[{xi:?}],
        //             allocate_{x}[{xi:?}],
        //             activate_{x}[{xi:?}],
        //             False, 
        //             {input_in_cons}, 
        //             {input_out_cons}, 
        //             {output_in_cons}, 
        //             {output_out_cons}
        //         );", 
        //         num_inputs = inputs.len(),
        //         num_outputs = outputs.len(),
        //         x = self.node_id_to_node_type.get(&node_id).unwrap().name(),
        //         xi = xi,
        //         module_id = node_id,
        //         input_in_cons = todo!(), 
        //         input_out_cons = todo!(), 
        //         output_in_cons = todo!(), 
        //         output_out_cons = todo!()
        //     );

        // self.bluespec_code.push_str(&instantiations);

        let joined = format!(
            "{}, {}",
            to_cons_form(&input_ports, false),
            to_cons_form(&output_ports, false),            
        );

        return (joined, init_code);
    }
}

impl NodeVisitor for ConvertToDynamicBluespecPass {
    fn default(&mut self, _node: &dyn Node) -> Box<dyn any::Any> {
        panic!("Not implemented for {:?}", _node);
    }

    fn visit_address_reader(&mut self, node: &nodes::AddressReader) -> Box<dyn any::Any> {
        // This here becomes (a) a binary file, (b) a context to push the file into the datapath.
        if node.data.is_none() {
            let (name, id) = self.get_next_module_name_and_id(node.get_id());
            let shape = {
                let mut s = String::from("Nil");
                for dim in node.shape.iter() {
                    s = format!("Cons({}, {})", dim, s);
                }
                s
            };
            println!("Shape: {} for input: {:?}", shape, node.shape);
            let (ports, rules) = self.make_port_code(node.get_id(), &vec![], &node.get_outputs());
            self.bluespec_code.push_str(format!(
                "    Empty {name} <- mkRandomOffChipLoad({id}, {shape},{ports});\n"
            ).as_str());
            self.bluespec_code.push_str(rules.as_str());
            return Box::new(());
        }

        let file_name;
        let tile_reader_id;
        let num_elements;

        tile_reader_id = self.num_tile_readers;
        self.num_tile_readers += 1;

        if node.data.is_some() {
            let data = tiled_tensor_to_step(node.data.as_ref().unwrap().view(), node.get_id().to_string());
            // Unpack each element in data into a tile, and write the tile content into a hex file in form tile_element tile_element tile_element stop_token_value

            // We'll write to a file named after the node id, e.g., "address_reader_<id>.hex"
            use std::fs::File;
            use std::io::{BufWriter, Write};

            num_elements = node.data.as_ref().unwrap().len();
            file_name = format!("{}/address_reader_{}.hex", self.name, node.get_id());
            let file = File::create(&file_name).expect("Unable to create hex file");
            let mut writer = BufWriter::new(file);

            for msg in data {
                if let crate::hwsim::types::ChannelMessage::Data(crate::hwsim::types::Data::Tile(tile), stop_token) = &msg {
                    let stop_token_value = format!("{:08X}", stop_token);

                    // Write each element in the tile (row-major order)
                    for row in &tile.data {
                        for elem in row {
                            // Convert Scalar to hex string
                            let hex_str = match elem {
                                crate::hwsim::scalar::Scalar::FP32(f) => {
                                    // Convert f32 to u32 bits, then to hex
                                    format!("{:08X}", f.to_bits())
                                }
                                crate::hwsim::scalar::Scalar::I32(i) => {
                                    format!("{:08X}", *i as u32)
                                }
                                crate::hwsim::scalar::Scalar::U32(u) => {
                                    format!("{:08X}", *u)
                                }
                            };
                            write!(writer, "{hex_str}").expect("Failed to write tile element");
                        }
                    }
                    // Write the stop token after each tile
                    writeln!(writer, "{stop_token_value}").expect("Failed to write stop token");
                }
            }
        } else {
            file_name = "TODOFILLOUTTODO".to_string();
            num_elements = 0;
        }

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        self.bluespec_code.push_str(format!(
            "    Operation_IFC {name}_inner <- mkTileReader({id}, {num_lines}, \"{file_name}\", {tile_reader_id}, ramulator_arbiter.ports);\n    Operation_IFC {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            num_lines = num_elements / self.tile_size / self.tile_size,
        ).as_str());
        
        return Box::new(name);
    }

    fn visit_address_writer(&mut self, node: &nodes::AddressWriter) -> Box<dyn any::Any> {
        let _tile_reader_id = self.num_tile_readers;
        self.num_tile_readers += 1;

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        // TODO: Don't just emit a printer, but this here: 
        // self.bluespec_code.push_str(format!(
        //     "    Operation_IFC {name}_inner <- mkTileWriter({tile_reader_id}, ramulator_arbiter.ports, {ports});\n",
        //     ports = self.make_port_code(&node.get_inputs(), &node.get_outputs())
        // ).as_str());

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &vec![]);
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkPrinter({id}, \"Output\", {ports});\n"
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        return Box::new(name);
    }

    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.fold);

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkAccum({id}, {function}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_accum_big_tile(&mut self, node: &nodes::AccumBigTile) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.fold);

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkAccumBigTile({id}, {function}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_accum_retile(&mut self, node: &nodes::AccumRetile) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) =
            self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkAccumRetile({id}, {rank}, {col_limit}, {ports});\n",
            rank = node.rank,
            col_limit = node.col_limit
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Broadcast_IFC#({len}) {name} <- mkBroadcast({id}, {len}, {ports});\n",
            len = node.get_outputs().len()
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_bufferize(&mut self, node: &nodes::Bufferize) -> Box<dyn any::Any> {
        assert!(node.data_inputs.len() == 1, "We only support single data input bufferizes for now.");
        assert!(node.token_requests.len() == 1, "We only support single token input bufferizes for now.");
        assert!(node.token_outputs.len() == 1, "We only support single token output bufferizes for now.");
        assert!(node.data_outputs.len() == 1, "We only support single data output bufferizes for now.");

        let (name, id) = self.get_next_module_name_and_id(node.get_id());

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_bufferize <- mkPMU({id}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_concatenate(&mut self, _node: &nodes::Concatenate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_dyn_off_chip_load(&mut self, node: &nodes::DynOffChipLoad) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let shape = {
            let mut s = String::from("Nil");
            let shape = node.shape.clone();
            for dim in shape.iter() {
                s = format!("Cons({}, {})", dim, s);
            }
            s
        };

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkDynamicRandomLoad({id}, {shape}, {ports}, {trigger_rank});\n",
            trigger_rank = node.trigger_rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_enumerate(&mut self, _node: &nodes::Enumerate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_filter(&mut self, _node: &nodes::Filter) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_flatmap(&mut self, _node: &nodes::FlatMap) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_flatten(&mut self, node: &nodes::Flatten) -> Box<dyn any::Any> {
        assert!(node.ranks.len() == 1, "We only support single rank flatten for now, but got {} ranks. ({:?})", node.ranks.len(), node.ranks);
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkFlatten({id}, {rank}, {ports});\n",
            rank = node.ranks[0]
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_fnblock(&mut self, _node: &nodes::FnBlock) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_hypernode(&mut self, node: &nodes::Hypernode) -> Box<dyn any::Any> {
        let (name, id_) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- mkHypernode_{id}({id_}, {ports});\n",
            id = node.get_id()
        ).as_str());
        self.handle_hypernode(node.get_id(), node);
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.func);

        let (name, id_) = self.get_next_module_name_and_id(node.get_id());
        let interface_name = match node.func.n_inputs {
            1 => "mkUnaryMap",
            2 => "mkBinaryMap",
            3 => "mkTernaryMap",
            _ => panic!("Map with {} inputs not supported.", node.func.n_inputs),
        };

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- {interface_name}({id_}, {function}, {ports});\n",
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_matmul_t(&mut self, _node: &nodes::MatmulT) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_parallelize(&mut self, _node: &nodes::Parallelize) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_partition(&mut self, node: &nodes::Partition) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Partition_IFC#({num_partitions}) {name} <- mkPartition({id}, {rank}, {num_partitions}, {ports});\n",
            rank = node.rank,
            num_partitions = node.outputs.len()
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_promote(&mut self, node: &nodes::Promote) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkPromote({id}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_reassemble(&mut self, node: &nodes::Reassemble) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Reassemble_IFC#({num_inputs}) {name} <- mkReassemble({id}, {num_inputs}, {ports});\n",
            num_inputs = node.inputs.len()
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_repeat(&mut self, _node: &nodes::Repeat) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_repeat_ref(&mut self, _node: &nodes::RepeatRef) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_repeat_static(&mut self, node: &nodes::RepeatStatic) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkRepeatStatic({id}, {count}, {ports});\n",
            count = node.count
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_reshape(&mut self, node: &nodes::Reshape) -> Box<dyn any::Any> {
        panic!("Non-tiled reshape {:?} does not have a backend defined yet. Are you sure you don't want a tiledReshape in your graph?", node);

        // assert!(node.split_dims.len() == 1, "We only support single split dimension reshapes for now.");
        // assert!(node.chunk_sizes.len() == 1, "We only support single chunk size reshapes for now.");
        // let (name, id) = self.get_next_module_name_and_id(node.get_id());
        // let (ports, rules) = self.make_port_code(&node.get_inputs(), &node.get_outputs());
        // self.bluespec_code.push_str(format!(
        //     "    Empty {name} <- mkReshape({id}, {split_dim}, {chunk_size}, {pad_elem}, {ports});\n",
        //     split_dim = node.split_dims[0],
        //     chunk_size = node.chunk_sizes[0],
        //     pad_elem = {if node.elem == Some(Scalar::I32(0)) {"tagged Valid 0"} else if node.elem == None {"tagged Invalid"} else {panic!("Unexpected element type")}}
        // ).as_str());
        // self.bluespec_code.push_str(rules.as_str());
        // Box::new(())
    }

    fn visit_tiled_reshape(&mut self,node: &nodes::TiledReshape) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkTiledReshape({id}, {chunk_size}, {num_cols}, {num_rows}, {pad_elem}, {ports});\n",
            chunk_size = node.chunk_size,
            num_cols = node.rank_1_elements,
            num_rows = node.rank_2_elements,
            pad_elem = {if node.elem == Some(Scalar::I32(0)) {"tagged Valid 0"} else if node.elem == None {"tagged Invalid"} else {panic!("Unexpected element type")}}
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_retile_streamify(&mut self, node: &nodes::RetileStreamify) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());

        assert!(node.split_row);
        assert!(node.filter_mask.is_some());

        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- mkRetileStreamify({id}, {split_row}, {ports});\n",
            split_row = node.split_row,
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_rotate(&mut self, _node: &nodes::Rotate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_select_gen(&mut self, node: &nodes::SelectGen) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());

        let (ports, rules) = self.make_port_code(node.get_id(), &vec![], &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkRandomSelectGen({id}, {fanout}, {ports});\n",
            fanout = "8 /*TODOFILLOUTTODO*/"
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_scan(&mut self, _node: &nodes::Scan) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_streamify(&mut self, _node: &nodes::Streamify) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_tiled_retile_streamify(&mut self,node: &nodes::TiledRetileStreamify) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- mkTiledRetileStreamify({id}, {split_row}, {ports});\n",
            split_row = if node.split_row {"True"} else {"False"}
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_unzip(&mut self, _node: &nodes::Unzip) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_zip(&mut self, _node: &nodes::Zip) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

}