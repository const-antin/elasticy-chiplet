// packed_codegen.rs
// Runs AFTER templates exist.
// Emits ONLY: ./PackedConfigs.bsv
// Assumes:    ./templates/Reconfigurable_*.bsv and Reconfigurable_Any.bsv exist.

use std::path::Path;
use std::collections::{HashMap, HashSet};
use std::fmt::Write as _;

use dam::channel::ChannelID;
use crate::compiler::{
    graph::{nodes, nodes::Node},
    graph::nodetype::NodeType,
    passes::port_assignment,
    passes::config_gen::config::*,
};

const MAX_PORTS: u32 = 4;

// -------------------- BSV HELPERS FOR CODEGEN --------------------

fn bsv_i32(x: i32) -> String { format!("{}", x) }
fn bsv_pmu_token_port(x: i32) -> String {
    if x == DISABLED_PMU_TOKEN_PORT {
        // Internal replay ignores the physical token indices in the RMU.
        // All two-bit values are valid lanes, so an out-of-range value would
        // truncate. Use a legal placeholder, never a fabricated extra port.
        "0 /* internal PMU token loop; no physical port */".to_string()
    } else {
        bsv_i32(x)
    }
}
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


pub(crate) fn emit_vec_from_list_pad_helper(pkg: &mut String) {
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

// -------------------- EMITTERS FOR UNIONS (CODEGEN) --------------------

pub(crate) fn emit_meta_union(meta: &MetaCfg) -> (String, bool) {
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
        // Preserve BF16 bits on the 16-bit datapath; the narrow integer timing
        // model intentionally keeps only the low Scalar-width bits. A sized
        // literal directly assigned to Scalar rejects the 4-bit timing build.
        MetaCfg::SelectMeta{static_scan, trigger_input_idx, ctr_max_input_idx, feedback_input_idx, output_idx, init_value, init_st, init_t_st, num_contexts, index_output_idx} => {
            format!("tagged Valid (tagged Tag_Select SelectConfig {{\n autonomous: {}, invocation_count: {}, trip_count: {},\n trigger_input_idx: {}, ctr_max_input_idx: {}, feedback_input_idx: {}, output_idx: {}, init_data: unpack(truncate(16'h{:04x})), init_st: {}, init_t_st: {}, num_contexts: {}, index_output_idx: {} }})",
                bsv_bool(static_scan.is_some()), static_scan.map_or(0, |s|s.0), static_scan.map_or(0, |s|s.1),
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

pub fn emit_compute_union(c: &ComputeCfg) -> String {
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

        ComputeCfg::TopK {input_idx,output_idx,k,width,rank,serial_stream,mock_file} => {
            let mut bits: u32 = if *serial_stream {
                assert!(*k > 0 && *k <= 65535);
                assert!(*rank <= 7);
                (1u32 << 31) | ((*rank as u32) << 28) | (1u32 << 16) | (*k as u32)
            } else {
                ((*width as u32) << 9) | (*k as u32)
            };
            if let Some(id)=mock_file {assert!(*id<512);bits |= (1<<27)|((*id as u32)<<18);}
            format!("tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ opc: TOPK_MULTIHOT, input_idx: {}, output_idx: {}, constant: 32'h{:08x} }})",bsv_i32(*input_idx),bsv_i32(*output_idx),bits)
        },
        ComputeCfg::UnaryMap{opc_tok,input_idx,output_idx, constant} => {
            if matches!(opc_tok.as_str(), "MULTIHOT_TO_U64" | "U64_TO_MULTIHOT" | "MUL_CONST_U64" | "TO_CONST_U64" | "TOPK_MULTIHOT") {
                assert!(constant.is_finite() && *constant >= 0.0 && *constant <= 65535.0 && constant.fract() == 0.0,
                    "Scalar routing immediate must fit an unsigned 16-bit integer");
                format!("tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ opc: {}, input_idx: {}, output_idx: {}, constant: 32'h{:08x} }})", opc_tok, bsv_i32(*input_idx), bsv_i32(*output_idx), *constant as u16)
            } else {
                // Numerical ALUs intentionally remain stubs. Only routing
                // metadata needs executable opcodes and integer immediates.
                format!("tagged Valid (tagged Tag_UnaryMap UnaryMapConfig {{ input_idx: {}, output_idx: {} }})", bsv_i32(*input_idx), bsv_i32(*output_idx))
            }
        },
        ComputeCfg::BinaryMap{opc_tok,input_idx,output_idx,tokens_from_input_1,skip_stop_token_check} => {
            let lst = bsv_list(&[bsv_i32(input_idx[0]), bsv_i32(input_idx[1])]);
            format!("tagged Valid (tagged Tag_BinaryMap BinaryMapConfig {{ opc: {}, input_idx: vecFromListPad({}, 0), output_idx: {}, tokens_from_input_1: {}, skip_stop_token_check: {} }})",
                opc_tok, lst, bsv_i32(*output_idx), bsv_bool(*tokens_from_input_1), bsv_bool(*skip_stop_token_check))
        }
        ComputeCfg::Accum{opc_tok,rank,init_value,input_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_Accum AccumulateConfig {{ opc: {}, rank: {}, init: unpack(truncate(16'h{:04x})), input_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), init_value, bsv_u32((*input_idx).try_into().unwrap()), bsv_u32((*output_idx).try_into().unwrap())),
        ComputeCfg::AccumLogicalTile{opc_tok,rank,input_idx,partial_input_idx,partial_output_idx,output_idx} =>
            format!("tagged Valid (tagged Tag_AccumLogicalTile AccumulateLogicalTileConfig {{ opc: {}, rank: {}, input_idx: {}, partial_input_idx: {}, partial_output_idx: {}, output_idx: {} }})",
                opc_tok, bsv_u32(*rank), bsv_i32(*input_idx), bsv_i32(*partial_input_idx), bsv_i32(*partial_output_idx), bsv_i32(*output_idx)),
    }
}


pub(crate) fn emit_io_union(c: &super::address_stream::BsvIo) -> (String, bool) {
    use super::address_stream::BsvIo;
    match c {
        BsvIo::Literal { output, value, count } => (
            format!("tagged Valid (tagged Tag_AR_Const AR_ConstCfg{{ output_idx: {}, value: fromInteger({}), count: {} }})",
                output, value, count.max(&1)), true),
        BsvIo::Stream(c) => {
            // Pad all dimensions together: inactive axes precede graph axes.
            // Hardware dimension 7 is fastest, and the last two active axes
            // describe physical tiles. Never remove graph singleton axes.
            let pad = |items: Vec<String>, zero: &str| {
                let mut full = vec![zero.to_string(); 8 - items.len()];
                full.extend(items);
                format!("vecFromListPad({}, {})", bsv_list(&full), zero)
            };
            let rank = c.write_advance_rank.map(|r| format!("tagged Valid {r}"))
                .unwrap_or_else(|| "tagged Invalid".into());
            (format!("tagged Valid (tagged Tag_AddressStream AddressStreamCfg{{ direction: {}, start: {}, shape: {}, stride: {}, base: {}, bits_per_beat: {}, transposed: {}, file_path_id: {}, scalar_metadata: {}, write_advance_rank: {} }})",
                c.direction, c.start, pad(c.shape.iter().map(|d| d.to_string()).collect(), "0"),
                pad(c.stride.clone(), "0"), c.base, c.bits, bsv_bool(c.transposed), c.file, bsv_bool(c.scalar_metadata), rank),
             c.start == "tagged Self" && c.direction.starts_with("tagged Read"))
        }
    }
}

pub(crate) fn emit_pmu_union(c: &PMUCfg) -> String {
    let min_storage_limit = std::env::var("HWSIM_MIN_STORAGE_LIMIT")
        .ok()
        .and_then(|v| v.parse::<u32>().ok())
        .unwrap_or(0);
    emit_pmu_union_with_min_storage(c, min_storage_limit)
}

fn emit_pmu_union_with_min_storage(c: &PMUCfg, min_storage_limit: u32) -> String {
    match c {
        PMUCfg::Shuffle { data_input_idx, index_input_idx, data_output_idx, index_output_idx, rank, logical_rank, num_buckets } => {
            format!("tagged Valid (tagged Tag_Shuffle ShuffleConfig {{ data_input_idx: {}, index_input_idx: {}, data_output_idx: {}, index_output_idx: {}, num_buckets: {}, rank: {}, logical_rank: {}, index_offset: 0, evict_priority: tagged Valid 0 }})", data_input_idx, index_input_idx, data_output_idx, index_output_idx, num_buckets, rank, logical_rank)
        }
        PMUCfg::RetileTranspose { data_input_idx, data_output_idx, mode, in_granularity, out_granularity, rank, block_tiles, repeat_count } => {
            let mode_str = match mode {
                crate::compiler::elasticy::configs::RetileOpMode::RetileSplitRows => "Retile_SplitRows",
                crate::compiler::elasticy::configs::RetileOpMode::RetileSplitCols => "Retile_SplitCols",
                crate::compiler::elasticy::configs::RetileOpMode::RetileAccumRows => "Retile_AccumRows",
                crate::compiler::elasticy::configs::RetileOpMode::RetileAccumCols => "Retile_AccumCols",
                crate::compiler::elasticy::configs::RetileOpMode::RetileReblock => "Retile_Reblock",
                crate::compiler::elasticy::configs::RetileOpMode::RetileUnblock => "Retile_Unblock",
            };
            format!("tagged Valid (tagged Tag_RetileTranspose RetileTransposeConfig {{ data_input_idx: {}, data_output_idx: {}, mode: {}, in_granularity: {}, out_granularity: {}, rank: {}, block_tiles: {}, repeat_count: {} }})",
                data_input_idx, data_output_idx, mode_str, in_granularity, out_granularity, rank, block_tiles, repeat_count)
        }
        PMUCfg::Bufferize{ data_input_idx, data_output_idx, token_input_idx, token_output_idx, rank , storage_limit, size_hint, evict_priority, accum_rank, repeat_count, repeat_rank, repeat_promotes, accum_reduces_t_st_level, token_promotes_t_st_level, parallel, passthrough} => {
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
                storage_limit: {sl}, size_hint: {sh}, evict_priority: {ep}, \
                accum_rank: {ar}, \
                repeat_cfg: RepeatConfig {{ count: {rc}, rank: {rrk}, promotes: {rp} }}, \
                parallel: {par}, \
                accum_reduces_t_st_level: {art}, token_promotes_t_st_level: {tpt}, \
                passthrough: {pt} }})",
                sh  = size_hint.unwrap_or(0),
                rk  = bsv_u32(*rank),
                rrk = bsv_u32(*repeat_rank),
                di  = bsv_i32(*data_input_idx),
                to  = bsv_pmu_token_port(*token_output_idx),
                ti  = bsv_pmu_token_port(*token_input_idx),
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
                sl  = bsv_u32(std::cmp::max(*storage_limit, min_storage_limit)),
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
    let t=if t=="PMU_SCAN" {"PMU_3META_COMPUTE"} else {t};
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
        // Validate against the hardware the flow actually compiles, not legacy snapshots.
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../hardware/src/SCU/Groups");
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
            || n.as_any().downcast_ref::<nodes::AccumLogicalTile>().is_some()
            || n.as_any().downcast_ref::<nodes::RetileStreamify>().is_some_and(|r| r.filter_mask.is_some())
            || n.as_any().downcast_ref::<nodes::TiledRetileStreamify>().is_some_and(|r| r.filter_mask.is_some())
            || n.as_any().is::<nodes::RowWiseAppend>()
            || n.as_any().is::<nodes::ColWiseAppend>()
            || n.as_any().is::<nodes::LogicalTileAccumRetile>()

    }
    fn is_io(n:&Box<dyn Node>)->bool{
        n.as_any().downcast_ref::<nodes::AddressReader>().is_some()
        || n.as_any().downcast_ref::<nodes::AddressReaderRef>().is_some()
        || n.as_any().downcast_ref::<nodes::RandomAddressReader>().is_some()
        || n.as_any().downcast_ref::<nodes::AddressWriter>().is_some()
        || n.as_any().downcast_ref::<nodes::RandomAddressWriter>().is_some()
        || n.as_any().downcast_ref::<nodes::SelectGen>().is_some()
        || n.as_any().downcast_ref::<nodes::IndexedRangeReader>().is_some()
        || n.as_any().downcast_ref::<nodes::IndexedRangeWriter>().is_some()
        || n.as_any().downcast_ref::<nodes::Literal>().is_some()
    }
    fn is_pmu(n:&Box<dyn Node>)->bool{
        n.as_any().downcast_ref::<nodes::Bufferize>().is_some()
            || n.as_any().downcast_ref::<nodes::Shuffle>().is_some()
            || n.as_any().is::<nodes::AccumRetile>()
            || n.as_any().downcast_ref::<nodes::RetileStreamify>().is_some_and(|r| r.filter_mask.is_none())
            || n.as_any().downcast_ref::<nodes::TiledRetileStreamify>().is_some_and(|r| r.filter_mask.is_none())
            || n.as_any().is::<nodes::RetileReblock>()
            || n.as_any().is::<nodes::RetileUnblock>()
    }
    fn is_matmul(n:&Box<dyn Node>)->bool{
        if n.as_any().downcast_ref::<nodes::MatmulT>().is_some() { return true; }
        if let Some(m) = n.as_any().downcast_ref::<nodes::Map>() { return map_is_matmul(m); }
        false
    }

    pub fn convert_to_bluespec(
        &mut self,
        nodes: &Vec<Box<dyn Node>>,
        groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
        placement: &HashMap<usize, (usize, usize)>,
    ) {
        for node in nodes {
            assert!(!node.as_any().is::<nodes::Scan>(),
                "PackedConfigs.bsv: Scan {} was not lowered into hardware operators", node.get_id());
        }
        // Every group arrives already tagged with a canonical physical tile
        // template name/type-composition (see `packing::hardware_groups()`,
        // the single source of truth, mirrored in Reconfigurable_Any.bsv) --
        // the packing annealer builds groups exclusively from that template set, so no re-classification
        // is needed here.

        // Collect template idents & ensure they exist
        let mut seen = HashSet::new();
        let mut to_import: Vec<String> = Vec::new();
        for (gname, _, _) in groups.iter() {
            let ident = typename_from_template(gname);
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

        // Single pass over `nodes`: collect all outputs (for orphan check),
        // single-consumer map (`ch_consumer`), and channel universe (`self.channel_map`).
        let mut all_outputs: HashSet<ChannelID> = HashSet::with_capacity(nodes.len());
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::with_capacity(nodes.len());
        let mut all_channels: HashSet<ChannelID> = HashSet::with_capacity(nodes.len() * 2);
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_outputs() {
                all_outputs.insert(ch);
                all_channels.insert(ch);
            }
            for ch in n.get_inputs() {
                all_channels.insert(ch);
                if ch_consumer.insert(ch, i).is_some() {
                    panic!("Channel {:?} has multiple consumers", ch);
                }
            }
        }
        self.channel_map = all_channels
            .into_iter()
            .enumerate()
            .map(|(i, ch)| (ch, i as i32))
            .collect();

        // Diagnose orphaned input channels (inputs with no producer)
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

        // Compute primary compute type token for each group (for InstructionIdx.compute_type)
        let group_ctoks: Vec<String> = groups.iter().map(|(name, _, nts)| {
            if name=="COMM" { "ComputeType_COMM" } else if nts.iter().any(|n| matches!(n, NodeType::IO)) {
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
        // Stream slots follow the hardware build, not the fabric's semantics:
        // DAM node models compile with CHIPLET_SYSTEM, whose
        // MAX_STREAM_IDS_PER_TYPE defaults to 16; explicit overrides must
        // also be supplied to the hardware build as CHIPLET_STREAM_SLOTS.
        let chiplet_mode = crate::compiler::fabric::chiplet_mode_enabled()
            || crate::compiler::fabric::design_path().is_some();
        let stream_capacity = std::env::var("HWSIM_STREAM_SLOTS")
            .map(|s| s.parse::<u32>().expect("HWSIM_STREAM_SLOTS must be a positive integer"))
            .unwrap_or(if chiplet_mode { crate::compiler::elasticy::params::MAX_STREAM_IDS_PER_TYPE as u32 } else { 105 });
        let local_sids = super::super::local_stream_ids::allocate_local_stream_ids(
            groups.len(), placement, stream_capacity)
            .unwrap_or_else(|error| panic!("cannot emit scheduler stream IDs: {error}"));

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
                          local_sids[gid], gid, ctx, col, row, kinds.join(","));
            }
        }

        let group_ctxs: Vec<usize> = groups
            .iter()
            .map(|(_, node_ids, _)| {
                node_ids
                    .iter()
                    .filter_map(|&nid| nodes[nid].get_meta().context)
                    .next()
                    .unwrap_or(0)
            })
            .collect();

        let order_index_vec: Vec<usize> = {
            let mut loc_groups: HashMap<(usize, usize), Vec<(usize, usize)>> = HashMap::new();
            for (sid, _) in groups.iter().enumerate() {
                if let Some(&pos) = placement.get(&sid) {
                    loc_groups.entry(pos).or_default().push((group_ctxs[sid], sid));
                }
            }
            let mut vec = vec![0usize; groups.len()];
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
                    if chiplet_mode {
                        assert!(rank < stream_capacity as usize,
                            "scheduler order index {} exceeds {} configuration slots", rank, stream_capacity);
                    }
                    vec[sid] = rank;
                    last_key = Some(key);
                }
            }
            vec
        };

        // Header — import Any + all template packages from ./templates path (add -p +:<name>/templates to bsc)
        let mut pkg = String::with_capacity(groups.len() * 1024 + 4096);
        pkg.push_str("package PackedConfigs;\n");
        pkg.push_str("import Reconfigurable_Any::*;\n");
        // for t in &to_import { pkg.push_str(&format!("import Reconfigurable_{}::*;\n", t)); }
        pkg.push_str(
            "import SerDesInstruction::*;\n\
             import Types::*; import Parameters::*; import Configs::*; import Operation::*;\n\
             import Vector::*; import List::*; import StmtFSM::*;\n"
        );

        emit_vec_from_list_pad_helper(&mut pkg);
        
        // Group Configurations
        pkg.push_str("\n// Group Configurations\n");
        // Sidecar: map each group-external interconnect edge's destination
        // GlobalPortID (sid, compute_type, pid) back to its cross-simulator
        // correlation tag. Written to bluesim_channel_map.json below.
        // Fields are in exact alphabetical order to match `serde_json::json!` output bit-for-bit.
        #[derive(serde::Serialize)]
        struct ChannelMapEntry<'a> {
            channel_id: String,
            corr_key: Option<String>,
            dst_ct: &'a str,
            dst_gid: usize,
            dst_pid: u32,
            dst_sid: u32,
            dst_x: usize,
            dst_y: usize,
            src_gid: usize,
        }
        #[derive(serde::Serialize)]
        struct ChannelMapDoc<'a> {
            edges: Vec<ChannelMapEntry<'a>>,
        }
        let mut channel_map_entries: Vec<ChannelMapEntry<'_>> = Vec::with_capacity(groups.len() * 2);
        // Layout each fixed pipeline once. Re-solving every scan for every
        // emitted group makes whole-layer codegen needlessly quadratic.
        let local_layouts:Vec<_>=groups.iter().map(|(_,ids,types)| {
            if port_assignment::is_routed(types) {Some(port_assignment::routed_layout(nodes,ids,types,&[]).expect("invalid local layout"))}else{None}
        }).collect();
        // Dense node index -> group id and node index -> position within its group.
        let mut node_to_group: Vec<Option<usize>> = vec![None; nodes.len()];
        for (gid, (_, node_ids, _)) in groups.iter().enumerate() {
            for &nid in node_ids {
                node_to_group[nid] = Some(gid);
            }
        }

        // node index -> position within its group. MUST use the same
        // canonical hardware-stage order as port_assignment::assign_ports
        // (raw node_ids reflects packing-time insertion order, not the
        // template's fixed role sequence -- see canonical_stage_order),
        // or a same-group self-loop/backedge can be misclassified as a
        // purely-internal edge and silently dropped from `targets`.
        let mut node_to_pos: Vec<Option<usize>> = vec![None; nodes.len()];
        for (gid, (_, node_ids, group_nts)) in groups.iter().enumerate() {
            if port_assignment::is_scan(group_nts) {
                for (pos, nid) in local_layouts[gid].as_ref().unwrap().slots.iter().flatten().copied().enumerate() {
                    node_to_pos[nid] = Some(pos);
                }
            } else {
                for (pos, nid) in port_assignment::canonical_stage_order(nodes, node_ids, group_nts).into_iter().enumerate() {
                    node_to_pos[nid] = Some(pos);
                }
            }
        }

        let mock_tensor_readers = std::env::var("HWSIM_BSV_MOCK_TENSOR_READERS").as_deref() == Ok("1");
        let min_storage_limit: u32 = std::env::var("HWSIM_MIN_STORAGE_LIMIT")
            .ok()
            .and_then(|v| v.parse::<u32>().ok())
            .unwrap_or(0);
        let pmu_env_cfg = PmuEnvConfig::from_env();
        let empty_internal_tokens: HashSet<ChannelID> = HashSet::new();

        for (sid, (gname, node_ids, nts)) in groups.iter().enumerate() {
            let mut ready_signal = false;
            let scan=gname=="PMU_SCAN";
            let comm=&local_layouts[sid];
            let op_out=comm.as_ref().map(|c| &c.local_outputs).unwrap_or(&ch_k);
            let op_in=comm.as_ref().map(|c| &c.local_inputs).unwrap_or(&in_lane);

            // Classify nodes into queues in a single pass (mutually exclusive categories).
            let mut q_io: Vec<usize> = Vec::new();
            let mut q_meta: Vec<usize> = Vec::new();
            let mut q_cu: Vec<usize> = Vec::new();
            let mut q_pmu: Vec<usize> = Vec::new();
            let mut q_mmu: Vec<usize> = Vec::new();
            for &ix in node_ids {
                let n = &nodes[ix];
                if Self::is_pmu(n) {
                    q_pmu.push(ix);
                } else if Self::is_matmul(n) {
                    q_mmu.push(ix);
                } else if Self::is_io(n) {
                    q_io.push(ix);
                } else if Self::is_compute(n) {
                    q_cu.push(ix);
                } else if Self::is_meta(n) {
                    q_meta.push(ix);
                }
            }

            let owned_internal_tokens;
            let internal_tokens: &HashSet<ChannelID> = if !q_pmu.is_empty() {
                owned_internal_tokens = internal_pmu_token_channels_with_consumers(nodes, node_ids, &ch_consumer);
                &owned_internal_tokens
            } else {
                &empty_internal_tokens
            };

            let meta_by = if !q_meta.is_empty() {
                collect_meta_cfg_for_group_with_internal(nodes, node_ids, op_out, op_in, internal_tokens)
            } else {
                HashMap::new()
            };
            let comp_by = if !q_cu.is_empty() {
                collect_compute_cfg_for_group(nodes, node_ids, op_out, op_in)
            } else {
                HashMap::new()
            };
            let mut io_by = if !q_io.is_empty() {
                super::address_stream::collect(nodes, node_ids, &ch_k, &in_lane, &ch_to_dst, sid, self.tile_size)
            } else {
                HashMap::new()
            };
            if mock_tensor_readers {
                for io in io_by.values_mut() { super::address_stream::mock_tensor_reader(io); }
            }
            let pmu_by = if !q_pmu.is_empty() {
                collect_pmu_cfg_for_group_fast(nodes, node_ids, op_out, op_in, sid, internal_tokens, &ch_consumer, &pmu_env_cfg)
            } else {
                HashMap::new()
            };
            let mmu_by = if !q_mmu.is_empty() {
                collect_mmu_cfg_for_group(nodes, node_ids, &ch_k, &ch_to_dst, sid)
            } else {
                HashMap::new()
            };

            let (mut i_meta, mut i_cu, mut i_io, mut i_pmu, mut i_mmu) = (0usize, 0usize, 0usize, 0usize, 0usize);

            let mut fields: Vec<String> = Vec::new();
            let (mut cu_ctr, mut mu_ctr, mut io_ctr, mut pmu_ctr, mut mmu_ctr) = (1, 1, 1, 1, 1);

            // Emit fields IN THE ORDER of the template's NodeType list
            for (stage,nt) in nts.iter().enumerate() {
                let scan_node=if scan {comm.as_ref().unwrap().slots[stage]} else {None};
                match nt {
                    NodeType::Meta | NodeType::Collective => {
                        let name = format!("mu{}", mu_ctr); mu_ctr += 1;
                        if (scan && scan_node.is_some()) || (!scan && i_meta < q_meta.len()) {
                            let idx = if scan {scan_node.unwrap()} else {let n=q_meta[i_meta]; i_meta += 1;n};
                            let id  = nodes[idx].get_id();
                            
                            let cfg = if let Some(meta) = meta_by.get(&id) {
                                emit_meta_union(meta)
                            } else {
                                (format!("tagged Invalid /* missing meta cfg id {} */", id), false)
                            };
                            fields.push(format!("    {}: {},", name, cfg.0));
                            ready_signal = ready_signal || cfg.1 || nodes[idx].as_any().downcast_ref::<crate::compiler::graph::nodes::Select>().is_some_and(|s|s.static_scan.is_some());
                            // if i_io == 0 && i_pmu == 0 && i_mmu == 0 && i_cu == 0 && i_meta == 1 {
                            //     fields.push(format!("    ready: {},", bsv_bool(cfg.1)));
                            // }
                        } else {
                            fields.push(format!("    {}: tagged Invalid /* no meta node in group */,", name));
                        }
                    }
                    NodeType::ElementWise => {
                        let name = format!("cu{}", cu_ctr); cu_ctr += 1;
                        if (scan && scan_node.is_some()) || (!scan && i_cu < q_cu.len()) {
                            let idx = if scan {scan_node.unwrap()} else {let n=q_cu[i_cu]; i_cu += 1;n};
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
                        if (scan && scan_node.is_some()) || (!scan && i_pmu < q_pmu.len()) {
                            let idx = if scan {scan_node.unwrap()} else {let n=q_pmu[i_pmu]; i_pmu += 1;n};
                            let id  = nodes[idx].get_id();
                            let cfg = if let Some(cc) = pmu_by.get(&id) {
                                emit_pmu_union_with_min_storage(cc, min_storage_limit)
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
            if let Some(c)=comm.as_ref().filter(|_|!scan) {
                let mut metadata=Vec::new(); let mut arithmetic=Vec::new();
                for field in &fields {
                    let (name,value)=field.trim().split_once(": ").expect("COMM slot field");
                    let value=value.strip_suffix(',').unwrap_or(value).to_string();
                    if name.starts_with("mu") {metadata.push(value);} else if name.starts_with("cu") {arithmetic.push(value);}
                    else {panic!("unexpected COMM field {name}");}
                }
                assert_eq!(metadata.len(),10); assert_eq!(arithmetic.len(),2);
                let routes:Vec<String>=c.routes.iter().map(|s|s.map(|s|format!("tagged Valid {s}")).unwrap_or("tagged Invalid".into())).collect();
                fields=vec![format!("    metadata: vecFromListPad({}, tagged Invalid),",bsv_list(&metadata)),
                    format!("    arithmetic: vecFromListPad({}, tagged Invalid),",bsv_list(&arithmetic)),
                    format!("    routes: vecFromListPad({}, tagged Invalid),",bsv_list(&routes))];
            }
            if scan {
                let mut extension=Vec::new();
                fields.retain(|field| {
                    if ["mu4:","mu5:","mu6:","mu7:","mu8:","cu2:","cu3:","cu4:","cu5:","cu6:"].iter().any(|p|field.trim_start().starts_with(p)) {extension.push(field.clone());false} else {true}
                });
                fields.push(format!("scan: tagged Valid ScanPMUConfig {{ {} }},",extension.join("\n").trim_end().trim_end_matches(',')));
            } else if gname=="PMU_3META_COMPUTE" {
                fields.push("scan: tagged Invalid,".into());
            }
            let group_ports=if gname=="COMM" {12} else {MAX_PORTS};
            let gname=if scan {"PMU_3META_COMPUTE"} else {gname.as_str()};
            let mut targets_slots: Vec<String> = vec!["tagged Invalid".to_string(); group_ports as usize];

            for &pidx in node_ids {
                for ch in nodes[pidx].get_outputs() {
                    if internal_tokens.contains(&ch) { continue; }
                    // only edges that actually have a consumer can be routed
                    let Some(&cidx) = ch_consumer.get(&ch) else { continue; };

                    let Some(dg) = node_to_group[cidx] else { continue; };

                    // include if cross-group OR same-group backedge/self-loop
                    let include = if dg != sid {
                        true
                    } else {
                        // same group: backedge iff producer pos >= consumer pos
                        let ppos = node_to_pos[pidx].expect("missing producer pos");
                        let cpos = node_to_pos[cidx].expect("missing consumer pos");
                        (comm.is_none() || scan) && ppos >= cpos
                    };

                    if !include { continue; }

                    // group-port edges MUST have a port/color from port_assignment
                    let k = *ch_k.get(&ch).expect("missing port for group edge");
                    assert!(k < group_ports, "port_assignment produced out-of-range port {}", k);

                    let &(dst_gid, dst_pid) = ch_to_dst.get(&ch).expect("missing dst for group edge");
                    debug_assert_eq!(dst_gid, dg);

                    let slot = &mut targets_slots[k as usize];
                    if *slot != "tagged Invalid" {
                        panic!("two group edges share output port {} in group {}", k, sid);
                    }

                    let typed_sid = local_sids[dg];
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
                    channel_map_entries.push(ChannelMapEntry {
                        channel_id: format!("{:?}", ch),
                        corr_key: crate::compiler::graph::channel_provenance::corr_key(&ch),
                        dst_ct: group_ctoks[dg].as_str(),
                        dst_gid: dg,
                        dst_pid,
                        dst_sid: typed_sid,
                        dst_x: dcol,
                        dst_y: drow,
                        src_gid: sid,
                    });
                }
            }

            let targets_list = bsv_list(&targets_slots);

            let typed_sid = local_sids[sid];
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
            let oi = order_index_vec[sid];
            fields.push(format!("    order_index: {}", oi));

            let gname_clean = gname.replace('-', "_");
            let _ = writeln!(
                pkg,
                "Reconfigurable{gname_clean}_Config config_{sid} = Reconfigurable{gname_clean}_Config {{\n{}\n }};",
                fields.join("\n")
            );
        }

        // Build emission order: sorted by context ascending (lowest first),
        // then by original index for stability within the same context.
        let mut emit_order: Vec<usize> = (0..groups.len()).collect();
        emit_order.sort_by(|&a, &b| group_ctxs[a].cmp(&group_ctxs[b]).then_with(|| a.cmp(&b)));

        // Smoke encoder (block in chunks of 16 to keep case stmts small)
        let num = groups.len() as u32;
        let block: u32 = 16;
        let nblocks = (num + block - 1) / block;

        let mut outer = String::with_capacity(groups.len() * 80);
        for b in 0..nblocks {
            let start = (b * block) as usize;
            let end = ((b + 1) * block).min(num) as usize;

            let _ = writeln!(outer, "  {b}: case (j)");
            for (i, &k) in emit_order[start..end].iter().enumerate() {
                let _ = writeln!(
                    outer,
                    "  {i}: encoder.writeInstruction(tagged {} config_{k});",
                    tag_from_template(&groups[k].0)
                );
            }
            outer.push_str("  default: noAction;\n  endcase\n");
        }

        let _ = write!(pkg, r#"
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
"#);

        std::fs::write(format!("{}/PackedConfigs.bsv", self.name), pkg).unwrap();

        // Cross-simulator correlation sidecar: destination GlobalPortID ->
        // corr_key for every group-external interconnect edge.
        let channel_map_doc = ChannelMapDoc { edges: channel_map_entries };
        if let Ok(s) = serde_json::to_string_pretty(&channel_map_doc) {
            let _ = std::fs::write(format!("{}/bluesim_channel_map.json", self.name), s);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn topk_emits_real_unary_opcode_and_raw_width_k_immediate() {
        let cfg=ComputeCfg::TopK {input_idx:0,output_idx:1,k:4,width:60,rank:0,serial_stream:false,mock_file:Some(499)};
        let emitted=emit_compute_union(&cfg);
        assert!(emitted.contains("opc: TOPK_MULTIHOT"),"{emitted}");
        assert!(emitted.contains("32'h0fcc7804"),"{emitted}");
    }

    #[test]
    fn topk_serial_stream_emits_bit31_rank_and_16bit_k() {
        let cfg=ComputeCfg::TopK {input_idx:0,output_idx:1,k:2048,width:0,rank:3,serial_stream:true,mock_file:Some(7)};
        let emitted=emit_compute_union(&cfg);
        assert!(emitted.contains("opc: TOPK_MULTIHOT"),"{emitted}");
        // bit31=1, rank=3 (0x3<<28), enable_mock=1 (1<<27), mock_file=7 (7<<18), min_st=1 (1<<16), k=2048 (0x0800)
        // = 0xb81d0800
        assert!(emitted.contains("32'hb81d0800"),"{emitted}");
    }

    #[test]
    fn constant_accum_initializer_survives_parser_and_packed_codegen() {
        use crate::proto_driver::proto_headers::step_perf_ir_proto::{self, operation::OpType, accum_func::AccumFn, init_func::InitFn};
        use crate::step_perf_parser::parse_to_nodes_graph;
        use prost::Message;
        use crate::compiler::scalar::Scalar;
        for (value, bits) in [(-1000.0f32, "c47a"), (f32::from_bits(0xff7f0000), "ff7f")] {
            let bytes = std::fs::read("examples/attention_layernorm.pb").unwrap();
            let mut proto = step_perf_ir_proto::ProgramGraph::decode(bytes.as_slice()).unwrap();
            let op = proto.operators.iter_mut().find_map(|op| match op.op_type.as_mut() {
                Some(OpType::Accum(a)) => Some(a), _ => None,
            }).unwrap();
            op.func = Some(step_perf_ir_proto::AccumFunc {
                accum_fn: Some(AccumFn::Max(step_perf_ir_proto::Max {})),
            });
            op.init_func = Some(step_perf_ir_proto::InitFunc {
                init_fn: Some(InitFn::Constant(step_perf_ir_proto::Constant { value })),
            });
            let parsed = parse_to_nodes_graph(&proto);
            let accum = parsed.iter().filter_map(|n| n.as_any().downcast_ref::<nodes::Accum>())
                .find(|a| a.init == Scalar::FP32(value)).expect("constant initializer lost in parser");
            let input = accum.inputs[0];
            let output = accum.output;
            let graph: Vec<Box<dyn crate::compiler::graph::nodes::Node>> = vec![Box::new(accum.clone())];
            let configs = collect_compute_cfg_for_group(&graph, &[0],
                &HashMap::from([(output, 1)]), &HashMap::from([(input, 0)]));
            let emitted = emit_compute_union(configs.values().next().unwrap());
            assert!(emitted.contains("opc: MAX_BF16"), "{emitted}");
            assert!(emitted.contains(&format!("init: unpack(truncate(16'h{bits}))")), "{emitted}");
        }
    }

    #[test]
    fn routing_unary_codegen_emits_raw_integer_immediates_only() {
        for (opcode, constant, bits) in [
            ("MULTIHOT_TO_U64", 0.0, "32'h00000000"),
            ("U64_TO_MULTIHOT", 0.0, "32'h00000000"),
            ("MUL_CONST_U64", 2.0, "32'h00000002"),
            ("TO_CONST_U64", 65535.0, "32'h0000ffff"),
        ] {
            let rendered = super::emit_compute_union(&super::ComputeCfg::UnaryMap {
                opc_tok: opcode.into(), input_idx: 1, output_idx: 3, constant,
            });
            assert!(rendered.contains(&format!("opc: {opcode}")), "{rendered}");
            assert!(rendered.contains(&format!("constant: {bits}")), "{rendered}");
            assert!(rendered.contains("input_idx: 1"), "{rendered}");
            assert!(rendered.contains("output_idx: 3"), "{rendered}");
        }
    }

    #[test]
    fn pmu_size_hint_matmul_uses_each_operands_logical_shape() {
        use crate::compiler::{passes::downtiler::Downtiler, scalar::Scalar};
        use crate::compiler::graph::function::{BaseOp, Operation, TypelessFunction, ValueType};
        let a = ChannelID::new();
        let b = ChannelID::new();
        let output = ChannelID::new();
        let tile_a = [SymTileDim::Static(32), SymTileDim::Static(48)];
        let tile_b = [SymTileDim::Static(64), SymTileDim::Static(48)];
        let reader = |ch, id, tile| nodes::AddressReader::new_with_tile_size(ch, id, tile,
            vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(1)], false, Scalar::FP32(0.0));
        let matmul = nodes::Map::new_with_tile_size(vec![a, b], output, TypelessFunction {
            operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float),
                BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1,
        }, tile_a.clone());
        let graph = Downtiler::downtile(vec![Box::new(reader(a, 0)),
            Box::new(reader(b, 1, tile_b)), Box::new(matmul)], 16, 1);
        let ids: Vec<_> = (0..graph.len()).collect();
        let configs = collect_pmu_cfg_for_group(&graph, &ids, &HashMap::new(), &HashMap::new(), 0);
        assert_eq!(configs.len(), 2);
        for cfg in configs.values() {
            let PMUCfg::Bufferize { rank, .. } = cfg else {
                panic!("expected a matmul buffer config");
            };
            let expected = match rank { 1 => 3, 2 => 12, other => panic!("unexpected rank {other}") };
            let emitted = emit_pmu_union(cfg);
            assert!(emitted.contains(&format!("size_hint: {expected},")), "{emitted}");
        }
    }

    // A lost downtiler hint must be observable in the generated hardware config.
    #[test]
    fn pmu_size_hint_survives_downtiling_and_bsv_codegen() {
        use crate::compiler::passes::downtiler::Downtiler;
        use crate::compiler::scalar::Scalar;
        for (rows, cols, rank, expected) in [
            (32, 48, 0, 6), (1, 1, 0, 1),
            (32, 48, 1, 0), (4096, 4096, 0, 0),
        ] {
            let input = ChannelID::new();
            let output = ChannelID::new();
            let feedback = ChannelID::new();
            let tile = [SymTileDim::Static(rows), SymTileDim::Static(cols)];
            let reader = nodes::AddressReader::new_with_tile_size(input, 0, tile.clone(),
                vec![SymTileDim::Static(1)], vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)], false, Scalar::FP32(0.0));
            let buffer = nodes::Bufferize::new_inlined_streamify_with_tile_size(
                vec![input], vec![feedback], vec![feedback], vec![output], rank,
                vec![], false, None, nodes::next_id(), tile);
            let graph = Downtiler::downtile(vec![Box::new(reader), Box::new(buffer)]);
            let ids: Vec<_> = (0..graph.len()).collect();
            let configs = collect_pmu_cfg_for_group(&graph, &ids, &HashMap::new(), &HashMap::new(), 0);
            assert_eq!(configs.len(), 1);
            let emitted = emit_pmu_union(configs.values().next().unwrap());
            assert!(emitted.contains(&format!("size_hint: {expected},")),
                "logical {rows}x{cols}, original rank {rank}: {emitted}");
        }
    }

    #[test]
    #[should_panic(expected = "must fit an unsigned 16-bit integer")]
    fn routing_unary_codegen_rejects_truncated_immediate() {
        super::emit_compute_union(&super::ComputeCfg::UnaryMap {
            opc_tok: "TO_CONST_U64".into(), input_idx: 0, output_idx: 1, constant: 65536.0,
        });
    }

    #[test]
    fn numerical_unary_codegen_preserves_alu_stub_configuration() {
        let rendered = super::emit_compute_union(&super::ComputeCfg::UnaryMap {
            opc_tok: "MUL_CONST_BF16".into(), input_idx: 1, output_idx: 3, constant: 1.5,
        });
        assert!(!rendered.contains("opc:"));
        assert!(!rendered.contains("constant:"));
    }

    #[test]
    fn shuffle_emits_both_routes_and_distinct_physical_logical_ranks() {
        let cfg = super::PMUCfg::Shuffle { data_input_idx: 0, index_input_idx: 1, data_output_idx: 2, index_output_idx: 3, rank: 4, logical_rank: 2, num_buckets: 8 };
        let out = super::emit_pmu_union(&cfg);
        assert!(out.contains("Tag_Shuffle ShuffleConfig"));
        assert!(out.contains("index_offset: 0"));
        for field in ["data_input_idx: 0", "index_input_idx: 1", "data_output_idx: 2", "index_output_idx: 3", "rank: 4", "logical_rank: 2", "num_buckets: 8"] { assert!(out.contains(field), "missing {field}: {out}"); }
    }

    #[test]
    #[should_panic(expected = "was not lowered into hardware operators")]
    fn rejects_unlowered_scan_instead_of_omitting_its_compute_slot() {
        use super::*;
        let graph: Vec<Box<dyn Node>> = vec![Box::new(nodes::Scan::new(
            ChannelID::new(), ChannelID::new(),
            crate::compiler::graph::function::TypelessFunction {
                operations: vec![], n_inputs: 2, n_outputs: 1,
            }, None, 4,
        ))];
        let mut codegen = ConvertPackedToDynamicBluespecPass::new(16, ".".into());
        codegen.convert_to_bluespec(&graph, &vec![], &HashMap::new());
    }

    #[test]
    fn scalar_metadata_and_selector_masks_share_unified_codegen() {
        for is_meta in [false, true] {
            let output = ChannelID::new();
            let node = nodes::SelectGen::new_with_tile_size(output, 99,
                [SymTileDim::Static(1), SymTileDim::Static(1)],
                vec![SymTileDim::Static(32)], is_meta);
            let nodes: Vec<Box<dyn Node>> = vec![Box::new(node)];
            let lanes = HashMap::from([(output, 2)]);
            let cfgs = collect_io_cfg_for_group(&nodes, &[0], &lanes,
                &HashMap::new(), &HashMap::new(), 0);
            assert!(matches!(&cfgs[&nodes[0].get_id()], IOCfg::SG { is_meta: m, output_idx: 2, .. } if *m == is_meta));
            let bsv_cfgs = super::super::address_stream::collect(&nodes, &[0], &lanes,
                &HashMap::new(), &HashMap::new(), 0, 16);
            let (bsv, is_source) = emit_io_union(&bsv_cfgs[&nodes[0].get_id()]);
            assert!(is_source);
            assert!(bsv.contains("Tag_AddressStream AddressStreamCfg"));
            assert!(bsv.contains(if is_meta { "bits_per_beat: 32" } else { "bits_per_beat: 128" }));
            assert!(bsv.contains("scalar_metadata: True"));
            assert!(bsv.contains("file_path_id: 99"));
        }
    }

    use super::*;
    use crate::compiler::graph::tile::SymTileDim;

    /// Run via hardware/res/test_generated_meta_cu.sh. Emits the complete package,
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
        let groups = (0..nodes.len()).map(|i| {
            let nt = crate::compiler::passes::packing::node_to_nodetype(&nodes[i]);
            if nt == NodeType::PMU {
                ("PMU_DIRECT".to_owned(), vec![i], vec![NodeType::PMU])
            } else {
                ("COMPUTE_DIRECT".to_owned(), vec![i], vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta])
            }
        }).collect();
        let placement = (0..nodes.len()).map(|i| (i, (0, 0))).collect();
        let mut pass = ConvertPackedToDynamicBluespecPass::new(16, dir.clone());
        pass.convert_to_bluespec(&nodes, &groups, &placement);
        let emitted = std::fs::read_to_string(format!("{dir}/PackedConfigs.bsv")).unwrap();
        for tag in ["Tag_Counter", "Tag_RetileTranspose", "Tag_RowWiseAppend", "Tag_ColWiseAppend"] {
            assert!(emitted.contains(tag), "missing {tag}");
        }
    }

    #[test]
    fn migrated_payload_operators_only_emit_compute_configs() {
        use crate::compiler::passes::packing::node_to_nodetype;
        let input = ChannelID::new();
        let vector = ChannelID::new();
        let index = ChannelID::new();
        let output = ChannelID::new();
        let mut col = nodes::ColWiseAppend::new(input, vector, index, output);
        col.logical_tile_size = Some([SymTileDim::Static(2), SymTileDim::Static(3)]);
        let pmu_nodes: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::AccumRetile::new(input, output, 2, 16, nodes::AccumRetileAxis::Col)),
            Box::new(nodes::RetileStreamify::new(input, output, true, None)),
            Box::new(nodes::TiledRetileStreamify::new(input, output, false, 16, None)),
        ];
        let compute_nodes: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::RowWiseAppend::new(input, vector, index, output)),
            Box::new(col),
        ];
        let ch_k = HashMap::from([(output, 3)]);
        let in_lane = HashMap::from([(input, 0), (vector, 1), (index, 2)]);
        let pmu_indices: Vec<_> = (0..pmu_nodes.len()).collect();
        let pmu_cfgs = collect_pmu_cfg_for_group(&pmu_nodes, &pmu_indices, &ch_k, &in_lane, 0);
        assert_eq!(pmu_cfgs.len(), pmu_nodes.len());
        for node in &pmu_nodes {
            assert_eq!(node_to_nodetype(node), NodeType::PMU);
            assert!(ConvertPackedToDynamicBluespecPass::is_pmu(node));
            assert!(!ConvertPackedToDynamicBluespecPass::is_compute(node));
            let emitted = emit_pmu_union(&pmu_cfgs[&node.get_id()]);
            assert!(emitted.contains("Tag_RetileTranspose"), "{emitted}");
            assert!(emitted.contains("data_output_idx: 3"), "{emitted}");
        }
        let compute_indices: Vec<_> = (0..compute_nodes.len()).collect();
        assert!(collect_meta_cfg_for_group(&compute_nodes, &compute_indices, &ch_k, &in_lane).is_empty());
        let cfgs = collect_compute_cfg_for_group(&compute_nodes, &compute_indices, &ch_k, &in_lane);
        assert_eq!(cfgs.len(), compute_nodes.len());
        let tags = ["Tag_RowWiseAppend", "Tag_ColWiseAppend"];
        for (node, tag) in compute_nodes.iter().zip(tags) {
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
        let (cfg, _) = emit_meta_union(&MetaCfg::SelectMeta { static_scan: None,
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
    fn emit_select_meta_full_256_contexts() {
        let (cfg,_) = emit_meta_union(&MetaCfg::SelectMeta { static_scan: None,
            trigger_input_idx:2, ctr_max_input_idx:1, feedback_input_idx:0,
            output_idx:0, init_value:0, init_st:1, init_t_st:0,
            num_contexts:256, index_output_idx:None,
        });
        assert!(cfg.contains("num_contexts: 256"),"{cfg}");
    }

    #[test]
    fn emit_select_meta_with_index_port_emits_valid_lane() {
        let (cfg, _) = emit_meta_union(&MetaCfg::SelectMeta { static_scan: None,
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
    fn unified_address_stream_bsv_fixture() {
        use super::super::address_stream::{tests::fixtures, BsvIo};
        let mut cases = fixtures();
        cases.push(BsvIo::Literal { output: 3, value: 7, count: 2 });
        let mut pkg = String::from("package UnifiedAddressFixture;\nimport Configs::*;\nimport Parameters::*;\nimport Vector::*;\nimport List::*;\nimport AddressStream::*;\nimport Types::*;\nimport GetPut::*;\nimport CommitIfc::*;\nimport FIFOF::*;\nimport StmtFSM::*;\n");
        emit_vec_from_list_pad_helper(&mut pkg);
        for (i, c) in cases.iter().enumerate() {
            let (text, auto) = emit_io_union(c);
            if i < cases.len()-1 {
                assert!(text.contains("tagged Tag_AddressStream AddressStreamCfg"));
                assert!(!text.contains("Tag_SelectGen"));
                assert_eq!(auto, matches!(i, 0 | 1 | 6 | 7 | 8));
            } else {
                assert!(text.contains("Tag_AR_Const")); assert!(auto);
                assert!(text.contains("count: 2"));
            }
            pkg.push_str(&format!("function Maybe#(ReconfigurableIOUnitConfig) fixture{i}();\nreturn {text};\nendfunction\n"));
        }
        if let Ok(path) = std::env::var("HWSIM_REAL_GRAPH") {
            let hardware = std::env::var("HWSIM_REAL_GRAPH_TILE").ok()
                .map(|v| v.parse::<usize>().unwrap()).unwrap_or(16);
            let nodes = crate::step_perf_parser::load_graph_before_downtile(&path);
            let nodes = super::super::downtiler::Downtiler::downtile(nodes, hardware);
            let outputs = nodes.iter().flat_map(|n| n.get_outputs().into_iter().map(|ch| (ch, 0))).collect();
            let inputs = nodes.iter().flat_map(|n| n.get_inputs().into_iter().enumerate().map(|(i,ch)| (ch, i as u32))).collect();
            let configs = super::super::address_stream::collect(&nodes,
                &(0..nodes.len()).collect::<Vec<_>>(), &outputs, &inputs, &HashMap::new(), 0, hardware);
            assert!(configs.len() >= 2, "real program must exercise multiple IO nodes");
            let mut configs: Vec<_> = configs.into_iter().collect();
            configs.sort_by_key(|(id,_)| *id);
            for (i, (_, cfg)) in configs.iter().enumerate() {
                let (text, _) = emit_io_union(cfg);
                pkg.push_str(&format!("function Maybe#(ReconfigurableIOUnitConfig) realProgram{i}();\nreturn {text};\nendfunction\n"));
            }
            println!("Real program {path}: generated {} IO configs at physical tile {hardware}", configs.len());
        }
        pkg.push_str(r#"
function AddressStreamCfg stream(Maybe#(ReconfigurableIOUnitConfig) c);
    return case (fromMaybe(?, c)) matches
        tagged Tag_AddressStream .s: s;
        default: ?;
    endcase;
endfunction

function ChannelMessageBits fixtureData(UInt#(64) value, StopToken st, TileSt lt);
    return pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0},
        body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)), st, lt)});
endfunction

(* synthesize *)
module mkUnifiedAddressFixture(Empty);
    // Keep this constant local: this Bluesim version emits an invalid dotted
    // C++ identifier for a package-level zero-argument wide-value helper.
    function ChannelMessageBits fixtureEOF();
        return pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0}, body: tagged Tag_EndToken});
    endfunction
    AddressStream selectorCore <- mkAddressStream;
    AddressStream writerCore <- mkAddressStream;
    FIFOF#(ChannelMessageBits) idxInput <- mkFIFOF;
    FIFOF#(ChannelMessageBits) lenInput <- mkFIFOF;
    FIFOF#(ChannelMessageBits) dataInput <- mkFIFOF;
    FIFOF#(ChannelMessageBits) readControl <- mkFIFOF;
    Reg#(UInt#(32)) randomBeat <- mkReg(0);
    Reg#(Bool) checked <- mkReg(False);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) readBeat <- mkReg(0);
    Reg#(UInt#(32)) writeBeat <- mkReg(0);
    Reg#(UInt#(32)) idxAccepted <- mkReg(0);
    Reg#(UInt#(32)) lenAccepted <- mkReg(0);
    Reg#(UInt#(32)) dataAccepted <- mkReg(0);
    rule watchdog;
        cycles <= cycles+1;
        if(cycles == 2000) $fatal(1, "generated core fixture timeout");
    endrule
    rule driveIdx; writerCore.recv_control0.datain(idxInput.first); endrule
    rule driveReadControl; selectorCore.recv_control0.datain(readControl.first); endrule
    rule popReadControl(selectorCore.recv_control0.accept); readControl.deq; endrule
    rule driveLen; writerCore.recv_control1.datain(lenInput.first); endrule
    rule driveData; writerCore.recv_data.datain(dataInput.first); endrule
    rule popIdx(writerCore.recv_control0.accept); idxInput.deq; idxAccepted <= idxAccepted+1; endrule
    rule popLen(writerCore.recv_control1.accept); lenInput.deq; lenAccepted <= lenAccepted+1; endrule
    rule popData(writerCore.recv_data.accept); dataInput.deq; dataAccepted <= dataAccepted+1; endrule
    rule check(!checked);
        UInt#(64) bytes = fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8);
        let linear = stream(fixture0());
        if (linear.base != bytes || linear.stride[5] != 3*bytes || linear.shape[5] != 2)
            $fatal(1, "linear byte/shape lowering");
        let randomWrite = stream(fixture4());
        if (randomWrite.base != 1099511627776) $fatal(1, "byte base narrowed");
        let selector = stream(fixture5());
        if (selector.shape[6] != 2 || selector.shape[7] != 3 || selector.bits_per_beat != 128)
            $fatal(1, "selector physical shape");
        // Two file words, six physical beats apiece: 0,0,0,0,0,0,
        // 16,16,16,16,16,16. This must never address a third file word.
        Vector#(8, UInt#(32)) pos = replicate(0);
        for (Integer i=0; i<12; i=i+1) begin
            UInt#(64) address = selector.base;
            for (Integer d=0; d<8; d=d+1) address = address + zeroExtend(pos[d])*selector.stride[d];
            if (address != fromInteger((i/6)*16)) $fatal(1, "selector repeat address at beat %0d: %0d", i, address);
            Bool carry = True;
            for (Integer d=7; d>=0; d=d-1) if (selector.shape[d] != 0 && carry) begin
                if (pos[d]+1 == selector.shape[d]) pos[d] = 0;
                else begin pos[d] = pos[d]+1; carry = False; end
            end
        end
        let metadata = stream(fixture6());
        if (metadata.shape[5] != 0 || metadata.shape[6] != 1 || metadata.shape[7] != 3 || metadata.bits_per_beat != 32)
            $fatal(1, "metadata scalar shape/width");
        let kvRead = stream(fixture8());
        if (kvRead.start matches tagged IndexedRange .k) begin
            if (k.row_stride != 32*6*bytes || k.position_stride != 6*bytes)
                $fatal(1, "KV read logical tile units");
        end else $fatal(1, "KV read start");
        let kvWrite = stream(fixture9());
        if (kvWrite.shape[5]*kvWrite.shape[6]*kvWrite.shape[7] != 24)
            $fatal(1, "KV write physical beat count");
        if (kvWrite.start matches tagged IndexedRange .k) begin
            if (k.row_stride != 65536*6*bytes || k.position_stride != 6*bytes || !k.last_only)
                $fatal(1, "KV write logical tile units");
            // Request idx=2, len=4: six consecutive physical beats in each
            // of four heads, separated by the compiler's 2048-byte head stride.
            UInt#(64) runBase = kvWrite.base + 2*k.row_stride + 3*k.position_stride;
            pos = replicate(0);
            for (Integer i=0; i<24; i=i+1) begin
                UInt#(64) address = runBase;
                for (Integer d=0; d<8; d=d+1) address = address + zeroExtend(pos[d])*kvWrite.stride[d];
                UInt#(64) expectedAddress = 16384 + 786450*bytes + fromInteger(i/6)*2048 + fromInteger(i%6)*bytes;
                if (address != expectedAddress) $fatal(1, "KV write address at beat %0d: %0d expected %0d", i, address, expectedAddress);
                Bool carry = True;
                for (Integer d=7; d>=0; d=d-1) if (kvWrite.shape[d] != 0 && carry) begin
                    if (pos[d]+1 == kvWrite.shape[d]) pos[d] = 0;
                    else begin pos[d] = pos[d]+1; carry = False; end
                end
            end
        end else $fatal(1, "KV write start");
        checked <= True;
    endrule
    mkAutoFSM(seq
        await(checked);
        selectorCore.set_config(tagged Valid stream(fixture5()), StreamID {id: 7, compute_type: ComputeType_IO});
        writerCore.set_config(tagged Valid stream(fixture9()), StreamID {id: 8, compute_type: ComputeType_IO});
        while(readBeat < 12) seq
            action
                let req <- selectorCore.request.get;
                UInt#(64) expectedAddress = readBeat < 6 ? 0 : 16;
                if(req.address != expectedAddress || req.write || req.bits != 128)
                    $fatal(1, "selector core request %0d: ", readBeat, fshow(req));
            endaction
            delay(2);
            selectorCore.response.put(zeroExtend(pack(readBeat + 100)));
            await(isValid(selectorCore.send_data.dataout));
            action
                ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
                StopToken expectedSt = readBeat == 11 ? 4 : (readBeat == 5 ? 3 : (readBeat % 3 == 2 ? 1 : 0));
                TileSt expectedLt = 0;
                case(m.body) matches
                    tagged Tag_Data {.d, .st, .lt}: begin
                        if(d != tagged Tag_Tile zeroExtend(pack(readBeat+100)) || st != expectedSt || lt != expectedLt)
                            $fatal(1, "selector core payload/st/t_st at %0d: ", readBeat, fshow(m));
                    end
                    default: $fatal(1, "selector core premature EOF");
                endcase
                if(selectorCore.done) $fatal(1, "selector completed before EOF ack");
                selectorCore.send_data.ack;
                readBeat <= readBeat+1;
            endaction
        endseq
        await(isValid(selectorCore.send_data.dataout));
        action
            ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
            if(m.body != tagged Tag_EndToken || selectorCore.done) $fatal(1, "selector core missing EOF/ack wait");
            selectorCore.send_data.ack;
        endaction
        await(selectorCore.done);
        idxInput.enq(fixtureData(2, 1, 1));
        delay(3);
        lenInput.enq(fixtureData(4, 1, 1));
        // Controls and data terminate independently. The first control EOF is
        // already offered while all 24 payload beats are still outstanding.
        idxInput.enq(fixtureEOF());
        while(writeBeat < 24) seq
            dataInput.enq(fixtureData(zeroExtend(writeBeat)+1000, writeBeat % 6 == 5 ? 2 : 0, 1));
            action
                let req <- writerCore.request.get;
                UInt#(64) bytes = fromInteger((256 * valueOf(SizeOf#(Scalar)) + 7) / 8);
                UInt#(64) expectedAddress = 16384 + 786450*bytes + zeroExtend(writeBeat/6)*2048 + zeroExtend(writeBeat%6)*bytes;
                if(!req.write || req.address != expectedAddress || req.bits != fromInteger(256*valueOf(SizeOf#(Scalar))) || req.data != zeroExtend(pack(writeBeat+1000)))
                    $fatal(1, "KV writer core beat %0d expected address %0d: ", writeBeat, expectedAddress, fshow(req));
                writeBeat <= writeBeat+1;
            endaction
        endseq
        dataInput.enq(fixtureEOF());
        delay(4);
        action if(writerCore.done) $fatal(1, "writer completed before independent len EOF"); endaction
        lenInput.enq(fixtureEOF());
        await(writerCore.done);
        action
            if(!selectorCore.done || readBeat != 12 || writeBeat != 24 || idxAccepted != 2 || lenAccepted != 2 || dataAccepted != 25)
                $fatal(1, "generated core request/input/EOF counts");
        endaction
        // Original logical tile is 2x3. Transposed read emits a 3x2 walk;
        // transposed write consumes 2x3 and stores in a 3x2 layout.
        selectorCore.set_config(tagged Valid stream(fixture3()), StreamID {id: 7, compute_type: ComputeType_IO});
        readControl.enq(fixtureData(2, 2, 0));
        while(randomBeat < 6) seq
            action
                let req <- selectorCore.request.get;
                Vector#(6, UInt#(64)) offsets = replicate(0);
                offsets[0]=0; offsets[1]=3; offsets[2]=1; offsets[3]=4; offsets[4]=2; offsets[5]=5;
                UInt#(64) bytes = fromInteger((256*valueOf(SizeOf#(Scalar))+7)/8);
                if(req.write || req.address != 4096+(12+offsets[randomBeat])*bytes)
                    $fatal(1, "random transpose read address beat %0d: ", randomBeat, fshow(req));
            endaction
            selectorCore.response.put(1 << valueOf(SizeOf#(Scalar)));
            await(isValid(selectorCore.send_data.dataout));
            action
                ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
                StopToken expectedSt = randomBeat == 5 ? 2 : (randomBeat % 2 == 1 ? 1 : 0);
                case(m.body) matches
                    tagged Tag_Data {.d, .st, .lt}: begin
                        if(d != tagged Tag_Tile (1 << (16*valueOf(SizeOf#(Scalar)))) || st != expectedSt || lt != 0)
                            $fatal(1, "random read transpose payload/tokens: ", fshow(m));
                    end
                    default: $fatal(1, "random read premature EOF");
                endcase
                selectorCore.send_data.ack;
                randomBeat <= randomBeat+1;
            endaction
        endseq
        readControl.enq(fixtureEOF());
        await(isValid(selectorCore.send_data.dataout));
        action
            ChannelMessage m = unpack(fromMaybe(?, selectorCore.send_data.dataout));
            if(m.body != tagged Tag_EndToken) $fatal(1, "random read missing EOF");
            selectorCore.send_data.ack;
        endaction
        await(selectorCore.done);
        writerCore.set_config(tagged Valid stream(fixture5()), StreamID {id: 8, compute_type: ComputeType_IO});
        randomBeat <= 0;
        idxInput.enq(fixtureData(2, 2, 0));
        while(randomBeat < 6) seq
            dataInput.enq(fixtureData(1 << valueOf(SizeOf#(Scalar)), randomBeat == 5 ? 2 : (randomBeat % 3 == 2 ? 1 : 0), 0));
            action
                let req <- writerCore.request.get;
                Vector#(6, UInt#(64)) offsets = replicate(0);
                offsets[0]=0; offsets[1]=2; offsets[2]=4; offsets[3]=1; offsets[4]=3; offsets[5]=5;
                UInt#(64) bytes = fromInteger((256*valueOf(SizeOf#(Scalar))+7)/8);
                if(!req.write || req.address != 1099511627776+(12+offsets[randomBeat])*bytes || req.data != (1 << (16*valueOf(SizeOf#(Scalar)))))
                    $fatal(1, "random transpose write beat %0d: ", randomBeat, fshow(req));
                randomBeat <= randomBeat+1;
            endaction
        endseq
        idxInput.enq(fixtureEOF());
        dataInput.enq(fixtureEOF());
        await(writerCore.done);
        action
            if(!selectorCore.done || randomBeat != 6 || idxAccepted != 4 || lenAccepted != 2 || dataAccepted != 32)
                $fatal(1, "random core completion/counts");
            $display("PASS unified generated address configs: actual cores, selector 12 beats, KVWrite 24 beats, nonsquare random transpose read/write 6 beats each");
        endaction
    endseq);
endmodule
endpackage
"#);
        if std::env::var_os("HWSIM_PRINT_ADDRESS_FIXTURE").is_some() {
            println!("BEGIN_ADDRESS_FIXTURE\n{pkg}END_ADDRESS_FIXTURE");
        }
        if std::env::var_os("HWSIM_BSV_VERIFY").is_some() {
            let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
            let out = root.join("target/unified-address-cargo-bsv");
            std::fs::create_dir_all(&out).unwrap();
            let fixture = out.join("UnifiedAddressFixture.bsv");
            std::fs::write(&fixture, &pkg).unwrap();
            let search = format!("+:{}:../elasticy/src:../hardware/src/SCU:../hardware/src/SMU:../hardware/src/SCU/elements:../hardware/src/SCU/Groups:../hardware/src/Misc", out.display());
            let run = |args: &[&str]| {
                let output = std::process::Command::new("bsc").args(args).env("LC_ALL", "C")
                    .current_dir(root).output().expect("HWSIM_BSV_VERIFY requires bsc");
                assert!(output.status.success(), "bsc failed: {}\n{}",
                    String::from_utf8_lossy(&output.stdout), String::from_utf8_lossy(&output.stderr));
            };
            let dir = out.to_str().unwrap();
            run(&["-u", "-sim", "-cpp", "-g", "mkUnifiedAddressFixture", "-bdir", dir,
                "-simdir", dir, "-info-dir", dir, "-p", &search, fixture.to_str().unwrap()]);
            let executable = out.join("fixture");
            run(&["-sim", "-e", "mkUnifiedAddressFixture", "-bdir", dir, "-simdir", dir,
                "-o", executable.to_str().unwrap()]);
            let result = std::process::Command::new(executable).env("LC_ALL", "C").output().unwrap();
            assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
            assert!(String::from_utf8_lossy(&result.stdout).contains("PASS unified generated address configs"),
                "{}", String::from_utf8_lossy(&result.stdout));
        }
    }
}
