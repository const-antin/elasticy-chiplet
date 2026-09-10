// packed_codegen.rs
// Runs AFTER templates exist.
// Emits ONLY: ./PackedConfigs.bsv
// Assumes:    ./templates/Reconfigurable_*.bsv and Reconfigurable_Any.bsv exist.

use std::path::Path;
use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::hwsim::{
    graph::tile::SymTileDim,
    graph::{nodes, nodes::Node},
    passes::nodetype::NodeType,
    passes::port_assignment,
    passes::codegen_config::*,
};

const MAX_PORTS: u32 = 4;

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
        MetaCfg::Reassemble{input_idx, output_idx, num_inputs, sel_fifo_idx, idx_lo, idx_hi, partition_indices, hold_rank} => {
            let in_lst = bsv_list(&input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            let part_lst= bsv_list(&partition_indices.iter().map(|v| bsv_i32(*v)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_Reassemble ReassembleConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {}, num_inputs: {}, sel_fifo_idx: {}, idx_lo: {}, idx_hi: {}, partition_indices: vecFromListPad({}, 0), hold_rank: {} }})",
                in_lst, bsv_u32(*output_idx), bsv_u32(*num_inputs), bsv_u32(*sel_fifo_idx), bsv_u32(*idx_lo), bsv_u32(*idx_hi), part_lst, bsv_u32(*hold_rank))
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
        MetaCfg::FilterMeta{input_idx, output_idx, scan_predicate} => {
            let (inclusive, tc) = scan_predicate.unwrap_or_else(|| panic!(
                "PackedConfigs.bsv: generic (non-Scan) Filter has no real BSV FilterConfig \
                 shape yet -- only the Scan-loop keep/drop predicate (nodes::Filter::\
                 new_with_scan_predicate) is supported"
            ));
            let data_idx = input_idx.get(0).copied().flatten().unwrap_or(0);
            let ctr_idx = input_idx.get(1).copied().flatten().unwrap_or(0);
            format!("tagged Valid (tagged Tag_Filter FilterConfig {{ data_input_idx: {}, ctr_input_idx: {}, output_idx: {}, inclusive: {}, tc: {} }})",
                bsv_u32(data_idx), bsv_u32(ctr_idx), bsv_i32(*output_idx), bsv_bool(inclusive), bsv_u32(tc as u32))
        }
        MetaCfg::SelectMeta{trigger_input_idx, ctr_max_input_idx, feedback_input_idx, output_idx, init_value, init_st, init_t_st, num_contexts, index_output_idx} => {
            format!("tagged Valid (tagged Tag_Select SelectConfig {{ trigger_input_idx: {}, ctr_max_input_idx: {}, feedback_input_idx: {}, output_idx: {}, init_data: 16'h{:04x}, init_st: {}, init_t_st: {}, num_contexts: {}, index_output_idx: {} }})",
                bsv_i32(*trigger_input_idx), bsv_i32(*ctr_max_input_idx), bsv_i32(*feedback_input_idx), bsv_i32(*output_idx),
                init_value, bsv_u32(*init_st as u32), bsv_u32(*init_t_st as u32), bsv_u32((*num_contexts).max(1) as u32),
                bsv_maybe_u32(index_output_idx.map(|v| v as u32)))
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
        MetaCfg::InlineOuterEndMeta { input_idx, output_idx } => {
            let in_lst = bsv_list(&[bsv_i32(input_idx[0]), bsv_i32(input_idx[1])]);
            format!("tagged Valid (tagged Tag_InlineOuterEnd InlineOuterEndConfig {{ input_idx: vecFromListPad({}, 0), output_idx: {} }})",
                in_lst, bsv_i32(*output_idx))
        }
        MetaCfg::ReshapeMeta{input_idx, output_idx, chunk_size, split_dim} =>
            format!("tagged Valid (tagged Tag_Reshape ReshapeConfig {{ input_idx: {}, output_idx: {}, chunk_size: {}, split_dim: {}, pad_stream: ?, pad_value: tagged Invalid }})",
                bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_u32(*chunk_size), bsv_u32(*split_dim)),
        MetaCfg::TakeLastMeta{input_idx, output_idx, rank} =>
            format!("tagged Valid (tagged Tag_TakeLast TakeLastConfig {{ input_idx: {}, output_idx: {}, rank: {} }})",
                bsv_i32(*input_idx), bsv_i32(*output_idx), bsv_u32(*rank)),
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
            // N-lane merge: BSV's DeparallelizeConfig takes NUM_PORTS Maybe
            // lanes; the par factor is the number of Valid entries. Emitting
            // every lane (instead of the old fixed-2 truncation) is what
            // makes par_factor > 2 merges forward all their lanes.
            let in_items: Vec<String> = input_idx.iter()
                .map(|i| format!("tagged Valid {}", bsv_i32(*i)))
                .collect();
            let in_lst = bsv_list(&in_items);
            format!("tagged Valid (tagged Tag_Deparallelize DeparallelizeConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {} }})",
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
        MetaCfg::FilterLastTile{input_idx, output_idx} =>
            format!("tagged Valid (tagged Tag_FilterLastTile FilterLastTileConfig {{ input_idx: {}, output_idx: {} }})",
                bsv_i32(*input_idx), bsv_i32(*output_idx)),


        MetaCfg::StepParallelize{input_idx, output_idx, par_factor, rank, switch_cycles} => {
            let out_lst = bsv_list(&output_idx.iter().map(|o| bsv_maybe_u32(*o)).collect::<Vec<_>>());
            let sc_lst = bsv_list(&switch_cycles.iter().map(|&v| format!("fromInteger({})", v)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig {{ input_idx: {}, output_idx: vecFromListPad({}, tagged Invalid), par_factor: {}, rank: {}, switch_cycles: vecFromListPad({}, 1) }})",
                bsv_i32(*input_idx), out_lst, bsv_u32(*par_factor), bsv_u32(*rank), sc_lst)
        }
        MetaCfg::StepDeparallelize{input_idx, output_idx, par_factor, rank, switch_cycles} => {
            let in_items: Vec<String> = input_idx.iter().map(|o| bsv_maybe_u32(*o)).collect();
            let in_lst = bsv_list(&in_items);
            let sc_lst = bsv_list(&switch_cycles.iter().map(|&v| format!("fromInteger({})", v)).collect::<Vec<_>>());
            format!("tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig {{ input_idx: vecFromListPad({}, tagged Invalid), output_idx: {}, par_factor: {}, rank: {}, switch_cycles: vecFromListPad({}, 1) }})",
                in_lst, bsv_i32(*output_idx), bsv_u32(*par_factor), bsv_u32(*rank), sc_lst)
        }
    };
    let out_bool = matches!(meta, MetaCfg::Counter { .. });
    (cfg, out_bool)
}

fn emit_compute_union(c: &ComputeCfg) -> String {
    match c {
        ComputeCfg::AccumRetile{rank,input_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_AccumRetile AccumRetileConfig {{ rank: {}, input_idx: {}, output_idx: {} }})", bsv_u32(*rank), bsv_i32(*input_idx), bsv_i32(*output_idx)),
        ComputeCfg::RetileStreamify{filter_mask, split_row, input_idx, output_idx} =>
            format!("tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig {{ filter_mask: {}, split_row: {}, input_idx: {}, output_idx: {} }})", bsv_bool(*filter_mask), bsv_bool(*split_row), bsv_i32(*input_idx), bsv_i32(*output_idx)),
        ComputeCfg::RowWiseAppend{tensor_idx, vector_idx, index_idx, output_idx, row_rank} =>
            format!("tagged Valid (tagged Tag_RowWiseAppend RowWiseAppendConfig {{ tensor_idx: {}, vector_idx: {}, index_idx: {}, output_idx: {}, row_rank: {} }})",
                bsv_i32(*tensor_idx), bsv_i32(*vector_idx), bsv_i32(*index_idx), bsv_i32(*output_idx), bsv_u32(*row_rank)),
        ComputeCfg::ColWiseAppend{tensor_idx, vector_idx, index_idx, output_idx, num_cols} =>
            format!("tagged Valid (tagged Tag_ColWiseAppend ColWiseAppendConfig {{ tensor_idx: {}, vector_idx: {}, index_idx: {}, output_idx: {}, num_cols: {} }})",
                bsv_i32(*tensor_idx), bsv_i32(*vector_idx), bsv_i32(*index_idx), bsv_i32(*output_idx), bsv_u32(*num_cols)),

        ComputeCfg::UnaryMap{opc_tok,input_idx,output_idx, constant} =>
            format!("tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ input_idx: {}, output_idx: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx)),
        ComputeCfg::BinaryMap{opc_tok,input_idx,output_idx,tokens_from_input_1,skip_stop_token_check} => {
            let lst = bsv_list(&[bsv_i32(input_idx[0]), bsv_i32(input_idx[1])]);
            format!("tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ opc: {}, input_idx: vecFromListPad({}, 0), output_idx: {}, tokens_from_input_1: {}, skip_stop_token_check: {} }})",
                opc_tok, lst, bsv_i32(*output_idx), bsv_bool(*tokens_from_input_1), bsv_bool(*skip_stop_token_check))
        }
        ComputeCfg::Accum{opc_tok,rank,input_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_Accum AccumulateConfig {{ opc: {}, rank: {}, init: 0, input_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), bsv_u32((*input_idx).try_into().unwrap()), bsv_u32((*output_idx).try_into().unwrap())),
        ComputeCfg::AccumBigTile{opc_tok,rank,input_idx,partial_input_idx,partial_output_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig {{ opc: {}, rank: {}, input_idx: {}, partial_input_idx: {}, partial_output_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), bsv_i32(*input_idx), bsv_i32(*partial_input_idx), bsv_i32(*partial_output_idx), bsv_i32(*output_idx)),
    }
}

fn cut_leading_one(shape: &[SymTileDim]) -> Vec<SymTileDim> {
    let s = if shape.len() > 0 && shape[0] == SymTileDim::Static(1) {
        shape[1..shape.len()].to_vec()
    } else {
        shape.to_vec()
    };
    s
}

/// `cut_leading_one` restricted to the case it was written for: undoing the
/// singleton that `normalize_ar_linear_shapes` prepended. See
/// `ar_linear_prepended_leading_dim`.
fn cut_ar_linear_leading_one(shape: &[SymTileDim]) -> Vec<SymTileDim> {
    if ar_linear_prepended_leading_dim(shape) {
        cut_leading_one(shape)
    } else {
        shape.to_vec()
    }
}

fn emit_io_union(c: &IOCfg) -> (String, bool) {
    let result = match c {
        IOCfg::ARLinear{output_idx, tensor_shape, out_shape, stride, transposed, file_path_id, ragged, ragged_file_path_id} =>
            format!("tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{{ output_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: False, file_path_id: {}, ragged: {}, ragged_file_path_id: {}}})",
                bsv_i32(*output_idx), bsv_vec_sym(&tensor_shape), bsv_vec_sym(&cut_ar_linear_leading_one(&out_shape)), bsv_vec_sym(&stride), bsv_i32(*file_path_id), bsv_ragged(&ragged), bsv_i32(*ragged_file_path_id)),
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
        IOCfg::KVRead{output_idx, idx_in_idx, seq_len_in_idx, tensor_shape, out_shape, stride, transposed: _, file_path_id, trigger_rank, row_offset} =>
            format!("tagged Valid (tagged Tag_KVRead KVReadCfg{{ output_idx: {}, idx_in_idx: {}, seq_len_in_idx: {}, tensor_shape: {}, out_shape: {}, stride: {}, transposed: False, file_path_id: {}, trigger_rank: {}, row_offset: {} }})",
                bsv_i32(*output_idx), bsv_i32(*idx_in_idx), bsv_i32(*seq_len_in_idx),
                bsv_vec_sym(&tensor_shape), bsv_vec_sym(&cut_leading_one(&out_shape)), bsv_vec_sym(&stride),
                bsv_i32(*file_path_id), bsv_i32(*trigger_rank), row_offset),
        IOCfg::KVWrite{idx_in_idx, seq_len_in_idx, wdata_in_idx, row_offset, repeat_count, file_path_id, base_addr_byte, per_head_stride_byte} =>
            format!("tagged Valid (tagged Tag_KVWrite KVWriteCfg{{ idx_in_idx: {}, seq_len_in_idx: {}, wdata_in_idx: {}, row_offset: {}, repeat_count: {}, file_path_id: {}, base_addr_byte: {}, per_head_stride_byte: {} }})",
                bsv_i32(*idx_in_idx), bsv_i32(*seq_len_in_idx), bsv_i32(*wdata_in_idx),
                row_offset, bsv_u32(*repeat_count), bsv_i32(*file_path_id), bsv_u32(*base_addr_byte), bsv_u32(*per_head_stride_byte)),
        // `count` (how many times the value is answered) IS emitted: `Select`
        // dequeues one `ctr_max` message per invocation per control context,
        // so `mkAR_Const` must burst exactly that many copies -- a single
        // emission starves every context after the first (found the hard way
        // on the first S=4 multi-subtile-state fixture).
        IOCfg::ARConst{output_idx, value, count} =>
            // Raw value in the LOW 16 bits (60 zero hex digits + the 4-digit
            // value) -- matches Select.bsv's `unpack(truncate(ctr_max_tile))`
            // reading the low bits, not a per-lane broadcast.
            format!("tagged Valid (tagged Tag_AR_Const AR_ConstCfg{{ output_idx: {}, value: 256'h{}{:04x}, count: {} }})",
                bsv_i32(*output_idx), "0".repeat(60), value, count.max(&1)),
    };
    let out_bool = match c {
        IOCfg::ARLinear{..} => true,
        IOCfg::SG{..} => true,
        IOCfg::KVRead{..} => true,
        IOCfg::ARConst{..} => true,
        _ => false,
    };
    (result, out_bool)
}

fn emit_pmu_union(c: &PMUCfg) -> String {
    match c {
        PMUCfg::Bufferize{ data_input_idx, data_output_idx, token_input_idx, token_output_idx, rank , storage_limit, evict_priority, accum_rank, repeat_count, repeat_rank, repeat_promotes, accum_reduces_t_st_level, token_promotes_t_st_level, parallel, passthrough} => {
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
                passthrough: {pt} }})",
                rk  = bsv_u32(*rank),
                rrk = bsv_u32(*repeat_rank),
                di  = bsv_i32(*data_input_idx),
                to  = bsv_i32(*token_output_idx),
                ti  = bsv_i32(*token_input_idx),
                do_ = bsv_i32(*data_output_idx),
                // HWSIM_MIN_STORAGE_LIMIT raises every Bufferize's
                // storage_limit to at least N. Diagnostic for the
                // ForwardBuffered-reservation hole: when a phase crossing is
                // classified ForwardBuffered (the producer's group already owns
                // a buffer) it gets a RESERVATION rather than a spliced
                // barrier -- and the [T1] capacity check only validates
                // SPLICED barriers, so nothing ever checks that the producer's
                // buffer can hold the crossing volume. Measured on C=2: the
                // merge's Div sits in a storage_limit=10 Bufferize feeding a
                // later-phase PMU, so it wedges after ~10 tiles.
                sl  = bsv_u32(std::cmp::max(
                        *storage_limit,
                        std::env::var("HWSIM_MIN_STORAGE_LIMIT").ok()
                            .and_then(|v| v.parse::<u32>().ok()).unwrap_or(0))),
                ep  = format!("tagged Valid {}", bsv_u32(*evict_priority as u32)),
                ar  = bsv_maybe_u32(*accum_rank),
                rc  = *repeat_count,
                rp  = bsv_bool(*repeat_promotes),
                par = par_str,
                art = bsv_bool(*accum_reduces_t_st_level),
                tpt = bsv_bool(*token_promotes_t_st_level),
                pt  = bsv_bool(*passthrough))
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
        || n.as_any().downcast_ref::<nodes::FlatmapCounter>().is_some()
        || n.as_any().downcast_ref::<nodes::Counter>().is_some()
        || n.as_any().downcast_ref::<nodes::Printer>().is_some()
        || n.as_any().downcast_ref::<nodes::Concatenate>().is_some()
        || n.as_any().downcast_ref::<nodes::Enumerate>().is_some()
        || n.as_any().downcast_ref::<nodes::ExpandRef>().is_some()
        || n.as_any().downcast_ref::<nodes::FlatMap>().is_some()
        || n.as_any().downcast_ref::<nodes::Filter>().is_some()
        || n.as_any().downcast_ref::<nodes::Select>().is_some()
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
        || n.as_any().downcast_ref::<nodes::FilterLastTile>().is_some()
        || n.as_any().downcast_ref::<nodes::StepParallelize>().is_some()
        || n.as_any().downcast_ref::<nodes::StepDeparallelize>().is_some()
        || n.as_any().downcast_ref::<nodes::TakeLast>().is_some()
    }
    fn is_compute(n:&Box<dyn Node>)->bool{
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() {
            return !map_is_matmul(m);
        }
        n.as_any().downcast_ref::<nodes::Accum>().is_some()
            || n.as_any().downcast_ref::<nodes::AccumBigTile>().is_some()
            || n.as_any().is::<nodes::AccumRetile>()
            || n.as_any().is::<nodes::RetileStreamify>()
            || n.as_any().is::<nodes::TiledRetileStreamify>()
            || n.as_any().is::<nodes::RowWiseAppend>()
            || n.as_any().is::<nodes::ColWiseAppend>()
            || n.as_any().is::<nodes::BigAccumRetile>()

    }
    fn is_io(n:&Box<dyn Node>)->bool{
        n.as_any().downcast_ref::<nodes::AddressReader>().is_some()
        || n.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some()
        || n.as_any().downcast_ref::<nodes::RandomAddressReader>().is_some()
        || n.as_any().downcast_ref::<nodes::AddressWriter>().is_some()
        || n.as_any().downcast_ref::<nodes::RandomAddressWriter>().is_some()
        || n.as_any().downcast_ref::<nodes::SelectGen>().is_some()
        || n.as_any().downcast_ref::<nodes::KvCacheRead>().is_some()
        || n.as_any().downcast_ref::<nodes::KvCacheWrite>().is_some()
        || n.as_any().downcast_ref::<nodes::Literal>().is_some()
    }
    fn is_pmu(n:&Box<dyn Node>)->bool{ n.as_any().downcast_ref::<nodes::Bufferize>().is_some() }
    fn is_matmul(n:&Box<dyn Node>)->bool{
        if n.as_any().downcast_ref::<nodes::MatmulT>().is_some() { return true; }
        if n.as_any().downcast_ref::<nodes::SystolicArray>().is_some() { return true; }
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() { return map_is_matmul(m); }
        false
    }

    pub fn convert_to_bluespec(
        &mut self,
        nodes: &Vec<Box<dyn Node>>,
        groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
        placement: &HashMap<usize, (usize, usize)>,
    ) {
        // Every group arrives already tagged with a canonical hardware tile
        // template name/type-composition (see `packed_packing::hardware_groups()`,
        // the single source of truth, mirrored in Reconfigurable_Any.bsv) --
        // both `pack_graph_with_templates_ctx` and `ensure_port_safe` build
        // groups exclusively from that template set, so no re-classification
        // is needed here.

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
                            // Full debug, not just the type name: an orphaned
                            // input is almost always a wiring bug, and the op
                            // (which Map? which func?) is what identifies it.
                            let full = format!("{:?}", nodes[nid]);
                            let desc: String = full.chars().take(320).collect();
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

        // Schedulers are local to physical resources, so stream slots are
        // dense per location, not per compute type across the whole fabric.
        // Graph/config-map keys remain global group/node IDs.
        let chiplet_mode = std::env::var("HWSIM_CHIPLET_MODE").is_ok_and(|v| v == "1")
            || ["HWSIM_CHIPLET_GRID_X", "HWSIM_CHIPLET_GRID_Y", "HWSIM_CHIPLET_GRID_N"]
                .iter().any(|key| std::env::var_os(key).is_some());
        let stream_capacity = std::env::var("HWSIM_STREAM_SLOTS")
            .map(|s| s.parse::<u32>().expect("HWSIM_STREAM_SLOTS must be a positive integer"))
            .unwrap_or(if chiplet_mode { 10 } else { 105 });
        let local_sids = super::local_stream_ids::allocate_local_stream_ids(
            groups.len(), placement, stream_capacity)
            .unwrap_or_else(|error| panic!("cannot emit scheduler stream IDs: {error}"));
        let global_to_typed_sid: HashMap<usize, u32> = local_sids.into_iter().enumerate().collect();

        // [T2] sid -> node mapping. The `sid` in interconnect flit traces is the
        // group's index WITHIN its physical location, so a trace alone cannot tell
        // you which operator a stream belongs to. Without this, identifying
        // e.g. the three FlashAttention Scan streams in a log is guesswork --
        // and guessing node identity from traffic has produced several wrong
        // conclusions. Emit the mapping so per-stream measurements can be
        // attributed. `HWSIM_SID_MAP=1` to enable.
        if std::env::var("HWSIM_SID_MAP").is_ok() {
            for (gid, ctok) in group_ctoks.iter().enumerate() {
                let kinds: Vec<String> = groups[gid].1.iter().map(|&nid| {
                    let dbg = format!("{:?}", nodes[nid]);
                    let kind = dbg.split([' ', '{']).next().unwrap_or("?").to_string();
                    format!("{}#{}", kind, nodes[nid].get_id())
                }).collect();
                let ctx = groups[gid].1.iter()
                    .filter_map(|&nid| nodes[nid].get_meta().context)
                    .next();
                let (row, col) = placement[&gid];
                eprintln!("[SID_MAP] {} sid={} gid={} ctx={:?} loc=({},{}) nodes=[{}]",
                          ctok.replace("ComputeType_", ""),
                          global_to_typed_sid[&gid], gid, ctx, col, row, kinds.join(","));
            }
        }

        let order_index_map: HashMap<usize, usize> = {
            let mut loc_groups: HashMap<(usize, usize), Vec<(usize, usize)>> = HashMap::new();
            for (sid, (_, node_ids, _)) in groups.iter().enumerate() {
                if let Some(&pos) = placement.get(&sid) {
                    let rank_key = node_ids.iter()
                        .filter_map(|&nid| nodes[nid].get_meta().context)
                        .next()
                        .unwrap_or(0);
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
                                    MMUCfg::BinaryMap{lhs_idx, rhs_idx, out_idx, tokens_from_input_1, skip_stop_token_check} => {
                                        let ins = bsv_list(&[bsv_i32(*lhs_idx), bsv_i32(*rhs_idx)]);
                                        format!("tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ opc: ADD_BF16, input_idx: vecFromListPad({}, 0), output_idx: {}, tokens_from_input_1: {}, skip_stop_token_check: {} }})",
                                                ins, bsv_i32(*out_idx), bsv_bool(*tokens_from_input_1), bsv_bool(*skip_stop_token_check))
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
                        "dst_x": dcol,
                        "dst_y": drow,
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

    /// Run via elasticy/res/test_generated_meta_cu.sh. Emits the complete package,
    /// including placement, routes and serializer, from graph nodes rather than
    /// constructing config strings in the BSV regression.
    #[test]
    #[ignore = "cross-repository BSV integration fixture; use test_generated_meta_cu.sh"]
    fn emit_shared_meta_cu_integration_graph() {
        let dir = std::env::var("HWSIM_GENERATED_META_CU_DIR")
            .expect("set HWSIM_GENERATED_META_CU_DIR to the integration build directory");
        let channels: Vec<_> = (0..10).map(|_| ChannelID::new()).collect();
        let mut row = nodes::RowWiseAppend::new(channels[2], channels[5], channels[6], channels[3]);
        row.row_rank = 1;
        let mut col = nodes::ColWiseAppend::new(channels[3], channels[7], channels[8], channels[4]);
        col.logical_tile_size = Some([SymTileDim::Static(16), SymTileDim::Static(16)]);
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::Counter::new(None, channels[0], 16)),
            Box::new(nodes::AccumRetile::new(channels[0], channels[1], 1, 16, nodes::AccumRetileAxis::Col)),
            Box::new(nodes::RetileStreamify::new(channels[1], channels[2], true, None)),
            Box::new(row), Box::new(col),
            Box::new(nodes::Counter::new(None, channels[5], 1)),
            Box::new(nodes::Counter::new(None, channels[6], 1)),
            Box::new(nodes::Counter::new(None, channels[7], 1)),
            Box::new(nodes::Counter::new(None, channels[8], 1)),
            Box::new(nodes::TiledRetileStreamify::new(channels[4], channels[9], false, 16, None)),
            Box::new(nodes::Printer::new(channels[9])),
        ];
        let groups = (0..nodes.len()).map(|i| ("COMPUTE_DIRECT".to_owned(), vec![i],
            vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta])).collect();
        let placement = (0..nodes.len()).map(|i| (i, (0, 0))).collect();
        let mut pass = ConvertPackedToDynamicBluespecPass::new(16, dir.clone());
        pass.convert_to_bluespec(&nodes, &groups, &placement);
        let emitted = std::fs::read_to_string(format!("{dir}/PackedConfigs.bsv")).unwrap();
        for tag in ["Tag_Counter", "Tag_AccumRetile", "Tag_RetileStreamify", "Tag_RowWiseAppend", "Tag_ColWiseAppend"] {
            assert!(emitted.contains(tag), "missing {tag}");
        }
    }

    #[test]
    fn migrated_payload_operators_only_emit_compute_configs() {
        use super::super::packed_packing::node_to_nodetype;
        let input = ChannelID::new();
        let vector = ChannelID::new();
        let index = ChannelID::new();
        let output = ChannelID::new();
        let mut col = nodes::ColWiseAppend::new(input, vector, index, output);
        col.logical_tile_size = Some([SymTileDim::Static(2), SymTileDim::Static(3)]);
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::AccumRetile::new(input, output, 2, 16, nodes::AccumRetileAxis::Col)),
            Box::new(nodes::RetileStreamify::new(input, output, true, None)),
            Box::new(nodes::TiledRetileStreamify::new(input, output, false, 16, None)),
            Box::new(nodes::RowWiseAppend::new(input, vector, index, output)),
            Box::new(col),
        ];
        let ch_k = HashMap::from([(output, 3)]);
        let in_lane = HashMap::from([(input, 0), (vector, 1), (index, 2)]);
        let indices: Vec<_> = (0..nodes.len()).collect();
        assert!(collect_meta_cfg_for_group(&nodes, &indices, &ch_k, &in_lane).is_empty());
        let cfgs = collect_compute_cfg_for_group(&nodes, &indices, &ch_k, &in_lane);
        assert_eq!(cfgs.len(), nodes.len());
        let tags = ["Tag_AccumRetile", "Tag_RetileStreamify", "Tag_RetileStreamify", "Tag_RowWiseAppend", "Tag_ColWiseAppend"];
        for (node, tag) in nodes.iter().zip(tags) {
            assert_eq!(node_to_nodetype(node), NodeType::ElementWise);
            assert!(ConvertPackedToDynamicBluespecPass::is_compute(node));
            assert!(!ConvertPackedToDynamicBluespecPass::is_meta(node));
            let emitted = emit_compute_union(&cfgs[&node.get_id()]);
            assert!(emitted.contains(tag), "{emitted}");
            assert!(emitted.contains("output_idx: 3"), "{emitted}");
        }
    }

    /// GH#3: the optional index port must emit `tagged Invalid` when absent,
    /// so every existing Scan's generated config is unchanged in meaning and
    /// the meta unit routes no second output.
    #[test]
    fn emit_select_meta_without_index_port_is_invalid() {
        let (cfg, _) = emit_meta_union(&MetaCfg::SelectMeta {
            trigger_input_idx: 2, ctr_max_input_idx: 1, feedback_input_idx: 0,
            output_idx: 0, init_value: 0, init_st: 1, init_t_st: 0,
            num_contexts: 2, index_output_idx: None,
        });
        assert!(
            cfg.contains("index_output_idx: tagged Invalid"),
            "absent index port must emit tagged Invalid, got: {cfg}"
        );
    }

    #[test]
    fn emit_select_meta_with_index_port_emits_valid_lane() {
        let (cfg, _) = emit_meta_union(&MetaCfg::SelectMeta {
            trigger_input_idx: 2, ctr_max_input_idx: 1, feedback_input_idx: 0,
            output_idx: 0, init_value: 0, init_st: 1, init_t_st: 0,
            num_contexts: 2, index_output_idx: Some(3),
        });
        assert!(
            cfg.contains("index_output_idx: tagged Valid 3"),
            "index port on lane 3 must emit tagged Valid 3, got: {cfg}"
        );
        // The rest of the config must be untouched -- this field is additive.
        assert!(cfg.contains("num_contexts: 2"), "got: {cfg}");
        assert!(cfg.contains("output_idx: 0"), "got: {cfg}");
    }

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

    #[test]
    fn emit_reassemble_meta_includes_hold_rank() {
        let (cfg, out_bool) = emit_meta_union(&MetaCfg::Reassemble {
            input_idx: vec![Some(0), Some(1)],
            output_idx: 2,
            num_inputs: 2,
            sel_fifo_idx: 3,
            idx_lo: 0,
            idx_hi: 3,
            partition_indices: vec![2],
            hold_rank: 1,
        });
        assert_eq!(
            cfg,
            "tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 2, num_inputs: 2, sel_fifo_idx: 3, idx_lo: 0, idx_hi: 3, partition_indices: vecFromListPad(Cons(2, Nil), 0), hold_rank: 1 })"
        );
        assert!(!out_bool);
    }

    #[test]
    fn emit_filter_last_tile_meta() {
        let (cfg, out_bool) = emit_meta_union(&MetaCfg::FilterLastTile {
            input_idx: 0,
            output_idx: 1,
        });
        assert_eq!(
            cfg,
            "tagged Valid (tagged Tag_FilterLastTile FilterLastTileConfig { input_idx: 0, output_idx: 1 })"
        );
        assert!(!out_bool);
    }

    #[test]
    fn emit_step_parallelize_meta_pads_output_vector() {
        let (cfg, out_bool) = emit_meta_union(&MetaCfg::StepParallelize {
            input_idx: 0,
            output_idx: vec![Some(1), Some(2)],
            par_factor: 2,
            rank: 1,
            switch_cycles: vec![2, 1],
        });
        assert_eq!(
            cfg,
            "tagged Valid (tagged Tag_StepParallelize StepParallelizeConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid), par_factor: 2, rank: 1, switch_cycles: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Nil)), 1) })"
        );
        assert!(!out_bool);
    }

    #[test]
    fn emit_step_deparallelize_meta_pads_input_vector() {
        let (cfg, out_bool) = emit_meta_union(&MetaCfg::StepDeparallelize {
            input_idx: vec![Some(0), Some(1)],
            output_idx: 2,
            par_factor: 2,
            rank: 1,
            switch_cycles: vec![1, 1],
        });
        assert_eq!(
            cfg,
            "tagged Valid (tagged Tag_StepDeparallelize StepDeparallelizeConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 2, par_factor: 2, rank: 1, switch_cycles: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 1) })"
        );
        assert!(!out_bool);
    }

    #[test]
    fn emit_row_wise_append_compute() {
        let cfg = emit_compute_union(&ComputeCfg::RowWiseAppend {
            tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 0, row_rank: 1,
        });
        assert_eq!(
            cfg,
            "tagged Valid (tagged Tag_RowWiseAppend RowWiseAppendConfig { tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 0, row_rank: 1 })"
        );

    }

    #[test]
    fn emit_col_wise_append_compute() {
        let cfg = emit_compute_union(&ComputeCfg::ColWiseAppend {
            tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 0, num_cols: 3,
        });
        assert_eq!(
            cfg,
            "tagged Valid (tagged Tag_ColWiseAppend ColWiseAppendConfig { tensor_idx: 0, vector_idx: 1, index_idx: 2, output_idx: 0, num_cols: 3 })"
        );

    }

    #[test]
    fn emit_kv_read_io() {
        let (cfg, out_bool) = emit_io_union(&IOCfg::KVRead {
            output_idx: 0, idx_in_idx: 1, seq_len_in_idx: 2,
            tensor_shape: vec![SymTileDim::Static(4)],
            out_shape: vec![SymTileDim::Static(4)],
            stride: vec![SymTileDim::Static(1)],
            transposed: false, file_path_id: 0, trigger_rank: 1, row_offset: 8,
        });
        assert!(cfg.starts_with("tagged Valid (tagged Tag_KVRead KVReadCfg{"));
        assert!(cfg.contains("row_offset: 8"));
        assert!(out_bool);
    }

    #[test]
    fn emit_kv_write_io() {
        let (cfg, out_bool) = emit_io_union(&IOCfg::KVWrite {
            idx_in_idx: 0, seq_len_in_idx: 1, wdata_in_idx: 2,
            row_offset: 8, repeat_count: 4, file_path_id: 0,
            base_addr_byte: 0, per_head_stride_byte: 128,
        });
        assert!(cfg.starts_with("tagged Valid (tagged Tag_KVWrite KVWriteCfg{"));
        assert!(cfg.contains("per_head_stride_byte: 128"));
        assert!(!out_bool);
    }
}
