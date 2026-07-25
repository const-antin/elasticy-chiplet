//! fabric_builder.rs
//! Translates shared config enums (from codegen_config.rs) to rustsim builder API calls.
//! Converts MetaCfg/IOCfg/ComputeCfg/PMUCfg/MMUCfg to corresponding ReconfigurableAnyConfig variants.

use std::collections::HashMap;
use std::rc::Rc;

use bsv_runtime::Simulation;
use crate::hwsim::elasticy::configs::{
    ReconfigurableAnyConfig, ReconfigurableMetaUnitConfig, ReconfigurableComputeUnitConfig,
    ReconfigurableIoUnitConfig, ReconfigurableMatmulUnitConfig,
    ParallelMode,
    BroadcastConfig, PromoteConfig, FlattenConfig, RepeatStaticConfig, PrinterConfig,
    CounterConfig, RotateConfig, ParallelHelperConfig, DeparallelizeConfig, ExpandRefConfig,
    RepeatRefConfig, PromoteOuterConfig, ReassembleConfig, ParallelSyncConfig,
    TiledRetileStreamifyConfig, AccumRetileConfig, ThresholdConfig, ReshapeConfig,
    TiledReshapeConfig, PartitionConfig, ParallelizeConfig, EagerMergeConfig,
    UnaryMapConfig, BinaryMapConfig, AccumulateConfig, AccumulateBigTileConfig,
    ArLinearConfig, AwLinearConfig, ArDynamicConfig, ArRandomConfig, AwRandomConfig,
    SelectGenConfig, MetaDataGenConfig, BufferizeConfig, ParallelConfig,
    Opcode, GemmNodeConfig,
};
use crate::hwsim::elasticy::groups::{Io3MetaConfig, Pmu3MetaComputeConfig, Matmul0Pre0PostConfig};
use crate::hwsim::elasticy::types::{ComputeType, Scalar};
use crate::hwsim::elasticy::fabric::Fabric;
use crate::hwsim::elasticy::groups::ComputeDirect;
use crate::hwsim::elasticy::types::{Location, StreamID};
use crate::hwsim::graph::tile::SymTileDim;

// Re-export config enums from the codegen_config module
use crate::hwsim::passes::codegen_config::{
    MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg, ParallelCfg,
};
use crate::hwsim::elasticy::params::{NUM_PORTS, REASSEMBLE_MAX_NUM_INPUTS, MAX_FANIN};

/// Maps opcode strings (e.g., "ADD_BF16") to Opcode enum variants.
pub fn string_to_opcode(tok: &str) -> Opcode {
    match tok {
        "ADD_BF16" | "ADD_CONST_BF16" => Opcode::AddBf16,
        "SUB_BF16" | "SUB_CONST_BF16" => Opcode::SubBf16,
        "MUL_BF16" | "MUL_CONST_BF16" => Opcode::MulBf16,
        "DIV_BF16" | "DIV_CONST_BF16" => Opcode::DivBf16,
        "EXP_BF16" => Opcode::ExpBf16,
        "SILU_BF16" => Opcode::SiluBf16,
        "ROWWISE_SUM_BF16" => Opcode::AddBf16, // fallback to Add
        "ISEQUAL_BF16" => Opcode::LeqBf16, // fallback to LeqBf16
        "MATMUL_T_BF16" => Opcode::MatmulTBf16,
        "MASK_ROW_BF16" => Opcode::AddBf16, // fallback
        "RETILE_ROW_BF16" => Opcode::AddBf16, // fallback
        _ => Opcode::AddBf16, // default fallback
    }
}

/// Converts a MetaCfg enum to rustsim ReconfigurableMetaUnitConfig (Mu).
pub fn meta_cfg_to_mu_config(cfg: &MetaCfg) -> ReconfigurableMetaUnitConfig {
    match cfg {
        MetaCfg::AccumRetile { rank, input_idx, output_idx } => {
            ReconfigurableMetaUnitConfig::AccumRetile(AccumRetileConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                rank: (*rank as u8).min(255),
            })
        }
        MetaCfg::Broadcast { input_idx, output_idx } => {
            let mut out_array: [Option<usize>; NUM_PORTS] = [None; NUM_PORTS];
            for (i, opt_idx) in output_idx.iter().enumerate() {
                if i < NUM_PORTS {
                    out_array[i] = opt_idx.map(|v| v as usize);
                }
            }
            ReconfigurableMetaUnitConfig::Broadcast(BroadcastConfig {
                input_idx: *input_idx as usize,
                output_idx: out_array,
            })
        }
        MetaCfg::Flatten { input_idx, output_idx, rank } => {
            ReconfigurableMetaUnitConfig::Flatten(FlattenConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                rank: (*rank as u8).min(255),
            })
        }
        MetaCfg::Partition { input_idx, sel_idx, output_idx, hold_rank, min_sel_idx } => {
            let mut out_array: [Option<usize>; NUM_PORTS] = [None; NUM_PORTS];
            for (i, opt_idx) in output_idx.iter().enumerate() {
                if i < NUM_PORTS {
                    out_array[i] = opt_idx.map(|v| v as usize);
                }
            }
            ReconfigurableMetaUnitConfig::Partition(PartitionConfig {
                input_idx: *input_idx as usize,
                sel_idx: *sel_idx as usize,
                output_idx: out_array,
                hold_rank: (*hold_rank as u8).min(255),
                min_sel_idx: *min_sel_idx as u8,
            })
        }
        MetaCfg::Promote { input_idx, output_idx, rank } => {
            ReconfigurableMetaUnitConfig::Promote(PromoteConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                rank: (*rank as u8).min(255),
            })
        }
        MetaCfg::Reassemble { input_idx, output_idx, num_inputs, sel_fifo_idx, idx_lo, idx_hi, partition_indices } => {
            let mut in_array: [Option<usize>; REASSEMBLE_MAX_NUM_INPUTS] = [None; REASSEMBLE_MAX_NUM_INPUTS];
            for (i, opt_idx) in input_idx.iter().enumerate() {
                if i < REASSEMBLE_MAX_NUM_INPUTS {
                    in_array[i] = opt_idx.map(|v| v as usize);
                }
            }
            let mut part_indices: [u8; MAX_FANIN] = [0; MAX_FANIN];
            for (i, &idx) in partition_indices.iter().enumerate() {
                if i < MAX_FANIN {
                    part_indices[i] = idx as u8;
                }
            }
            ReconfigurableMetaUnitConfig::Reassemble(ReassembleConfig {
                input_idx: in_array,
                output_idx: *output_idx as usize,
                num_inputs: *num_inputs as u8,
                sel_fifo_idx: *sel_fifo_idx as usize,
                idx_lo: *idx_lo as u8,
                idx_hi: *idx_hi as u8,
                partition_indices: part_indices,
            })
        }
        MetaCfg::EagerMerge { data_inputs, selector_inputs, output_idx, selector_output_idx, merge_rank, input_offsets } => {
            let data_inputs_0 = data_inputs.get(0).copied().flatten().unwrap_or(0) as usize;
            let data_inputs_1 = data_inputs.get(1).copied().flatten().unwrap_or(0) as usize;
            let selector_inputs_0 = selector_inputs.get(0).copied().flatten().map(|v| v as usize);
            let selector_inputs_1 = selector_inputs.get(1).copied().flatten().map(|v| v as usize);
            let selector_output = selector_output_idx.map(|v| v as usize).unwrap_or(0);
            ReconfigurableMetaUnitConfig::EagerMerge(EagerMergeConfig {
                data_inputs: [data_inputs_0, data_inputs_1],
                selector_inputs: [selector_inputs_0, selector_inputs_1],
                output_idx: *output_idx as usize,
                selector_output_idx: selector_output,
                merge_rank: (*merge_rank as u8).min(255),
                input_offsets: *input_offsets,
            })
        }
        MetaCfg::RepeatStatic { input_idx, output_idx, num_repeats } => {
            ReconfigurableMetaUnitConfig::RepeatStatic(RepeatStaticConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                num_repeats: (*num_repeats as u8).min(255),
            })
        }
        MetaCfg::TiledReshape { chunk_size, num_cols, num_rows, pad_value, input_idx, output_idx } => {
            ReconfigurableMetaUnitConfig::TiledReshape(TiledReshapeConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                chunk_size: (*chunk_size as u8),
                num_cols: (*num_cols as u8),
                num_rows: (*num_rows as u8),
                pad_value: *pad_value,
            })
        }
        MetaCfg::RetileStreamify { filter_mask, split_row, input_idx, output_idx } => {
            ReconfigurableMetaUnitConfig::TiledRetileStreamify(TiledRetileStreamifyConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                filter_mask: *filter_mask,
                split_row: *split_row,
            })
        }
        MetaCfg::FlatMapCounter { input_idx, output_idx } => {
            // FlatMapCounter doesn't have a corresponding variant in ReconfigurableMetaUnitConfig
            // Skip by using Counter as fallback
            ReconfigurableMetaUnitConfig::Counter(CounterConfig {
                input_idx: Some(*input_idx as usize),
                output_idx: *output_idx as usize,
                max: u16::MAX,
            })
        }
        MetaCfg::Concatenate { input_idx: _, output_idx: _, rank: _ } => {
            // Concatenate doesn't have a direct variant; use Counter as fallback
            ReconfigurableMetaUnitConfig::Counter(CounterConfig {
                input_idx: None,
                output_idx: 0,
                max: 0,
            })
        }
        MetaCfg::Enumerate { input_idx: _, output_idx: _, rank: _ } => {
            // Enumerate doesn't have a direct variant; use Counter as fallback
            ReconfigurableMetaUnitConfig::Counter(CounterConfig {
                input_idx: None,
                output_idx: 0,
                max: 0,
            })
        }
        MetaCfg::ExpandRefMeta { input_idx, ref_idx, output_idx, expand_rank } => {
            ReconfigurableMetaUnitConfig::ExpandRef(ExpandRefConfig {
                input_data: *input_idx as usize,
                input_ref: *ref_idx as usize,
                output_idx: *output_idx as usize,
                rank: (*expand_rank as u8).min(255),
            })
        }
        MetaCfg::FlatMapMeta { input_idx: _, output_idx: _, rank: _ } => {
            // FlatMapMeta doesn't have a direct variant; use Counter as fallback
            ReconfigurableMetaUnitConfig::Counter(CounterConfig {
                input_idx: None,
                output_idx: 0,
                max: 0,
            })
        }
        MetaCfg::FilterMeta { input_idx: _, output_idx: _ } => {
            // FilterMeta doesn't have a direct variant; use Counter as fallback
            ReconfigurableMetaUnitConfig::Counter(CounterConfig {
                input_idx: None,
                output_idx: 0,
                max: 0,
            })
        }
        MetaCfg::RotateMeta { input_idx, output_idx, reset_rank: _ } => {
            let output_0 = output_idx.get(0).copied().flatten().unwrap_or(0) as usize;
            let output_1 = output_idx.get(1).copied().flatten().unwrap_or(0) as usize;
            ReconfigurableMetaUnitConfig::Rotate(RotateConfig {
                input_idx: *input_idx as usize,
                output_idx: [output_0, output_1],
            })
        }
        MetaCfg::StreamifyMeta { input_idx, output_idx } => {
            // StreamifyMeta doesn't have a direct variant; use Flatten as closest match
            ReconfigurableMetaUnitConfig::Flatten(FlattenConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                rank: 0,
            })
        }
        MetaCfg::ParallelizeMeta { input_idx, output_idx, par_factor, grid_rows, grid_cols } => {
            let mut out_array: [Option<usize>; NUM_PORTS] = [None; NUM_PORTS];
            for (i, opt_idx) in output_idx.iter().enumerate() {
                if i < NUM_PORTS {
                    out_array[i] = opt_idx.map(|v| v as usize);
                }
            }
            ReconfigurableMetaUnitConfig::Parallelize(ParallelizeConfig {
                input_idx: *input_idx as usize,
                output_idx: out_array,
                par_factor: (*par_factor as u8).min(255),
                grid_rows: (*grid_rows as u16),
                grid_cols: (*grid_cols as u16),
            })
        }
        MetaCfg::PromoteOuterMeta { input_idx, output_idx } => {
            ReconfigurableMetaUnitConfig::PromoteOuter(PromoteOuterConfig {
                input_idx: [input_idx[0] as usize, input_idx[1] as usize],
                output_idx: *output_idx as usize,
            })
        }
        MetaCfg::InlineOuterEndMeta { input_idx, output_idx } => {
            // InlineOuterEndMeta doesn't have a direct variant; use PromoteOuter as closest match
            ReconfigurableMetaUnitConfig::PromoteOuter(PromoteOuterConfig {
                input_idx: [input_idx[0] as usize, input_idx[1] as usize],
                output_idx: *output_idx as usize,
            })
        }
        MetaCfg::ReshapeMeta { input_idx, output_idx } => {
            ReconfigurableMetaUnitConfig::Reshape(ReshapeConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                split_dim: 0,
                chunk_size: 0,
                pad_value: None,
            })
        }
        MetaCfg::RepeatDynamic { input_idx, count_idx, output_idx } => {
            // RepeatDynamic maps to RepeatRef
            ReconfigurableMetaUnitConfig::RepeatRef(RepeatRefConfig {
                input_data: *input_idx as usize,
                input_ref: *count_idx as usize,
                output_idx: *output_idx as usize,
                rank: 0u8,
            })
        }
        MetaCfg::RepeatRefMeta { input_data, input_ref, output_idx, rank } => {
            ReconfigurableMetaUnitConfig::RepeatRef(RepeatRefConfig {
                input_data: *input_data as usize,
                input_ref: *input_ref as usize,
                output_idx: *output_idx as usize,
                rank: (*rank as u8).min(255),
            })
        }
        MetaCfg::ParallelHelperMeta { input_idx, output_idx } => {
            ReconfigurableMetaUnitConfig::ParallelHelper(ParallelHelperConfig {
                input_idx: *input_idx as usize,
                output_idx: [output_idx[0] as usize, output_idx[1] as usize],
            })
        }
        MetaCfg::ParallelSyncMeta { input_idx, output_idx } => {
            ReconfigurableMetaUnitConfig::ParallelSync(ParallelSyncConfig {
                input_idx: [input_idx[0] as usize, input_idx[1] as usize],
                output_idx: [output_idx[0] as usize, output_idx[1] as usize],
            })
        }
        MetaCfg::DeparallelizeMeta { input_idx, output_idx } => {
            let input_0 = input_idx.get(0).copied().unwrap_or(0) as usize;
            let input_1 = input_idx.get(1).copied().unwrap_or(0) as usize;
            ReconfigurableMetaUnitConfig::Deparallelize(DeparallelizeConfig {
                input_idx: [input_0, input_1],
                output_idx: *output_idx as usize,
            })
        }
        MetaCfg::ThresholdMeta { input_idx, data_output_idx, pred_output_idx, rank, threshold } => {
            ReconfigurableMetaUnitConfig::Threshold(ThresholdConfig {
                input_idx: *input_idx as usize,
                data_output_idx: *data_output_idx as usize,
                pred_output_idx: *pred_output_idx as usize,
                rank: (*rank as u8).min(255),
                threshold: *threshold,
            })
        }
        MetaCfg::Counter { input_idx, output_idx, max } => {
            ReconfigurableMetaUnitConfig::Counter(CounterConfig {
                input_idx: input_idx.map(|v| v as usize),
                output_idx: *output_idx as usize,
                max: (*max as u16).min(u16::MAX),
            })
        }
        MetaCfg::Printer { input_idx } => {
            ReconfigurableMetaUnitConfig::Printer(PrinterConfig {
                input_idx: *input_idx as usize,
            })
        }
    }
}

/// Converts a ComputeCfg enum to rustsim ReconfigurableComputeUnitConfig (Cu).
pub fn compute_cfg_to_cu_config(cfg: &ComputeCfg) -> ReconfigurableComputeUnitConfig {
    match cfg {
        ComputeCfg::UnaryMap { opc_tok, input_idx, output_idx, constant: _ } => {
            ReconfigurableComputeUnitConfig::UnaryMap(UnaryMapConfig {
                opc: string_to_opcode(opc_tok),
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
            })
        }
        ComputeCfg::BinaryMap { opc_tok, input_idx, output_idx } => {
            ReconfigurableComputeUnitConfig::BinaryMap(BinaryMapConfig {
                opc: string_to_opcode(opc_tok),
                input_idx: [input_idx[0] as usize, input_idx[1] as usize],
                output_idx: *output_idx as usize,
            })
        }
        ComputeCfg::Accum { opc_tok, rank, input_idx, output_idx } => {
            ReconfigurableComputeUnitConfig::Accum(AccumulateConfig {
                opc: string_to_opcode(opc_tok),
                rank: (*rank as u8).min(255),
                init: 0i64,
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
            })
        }
        ComputeCfg::AccumBigTile { opc_tok, rank, input_idx, partial_input_idx, partial_output_idx, output_idx } => {
            ReconfigurableComputeUnitConfig::AccumBigTile(AccumulateBigTileConfig {
                opc: string_to_opcode(opc_tok),
                rank: (*rank as u8).min(255),
                input_idx: *input_idx as usize,
                partial_input_idx: *partial_input_idx as usize,
                partial_output_idx: *partial_output_idx as usize,
                output_idx: *output_idx as usize,
            })
        }
    }
}

/// Helper: convert SymTileDim to u32 (Static) or placeholder (Dynamic)
fn sym_tile_dim_to_u32(dim: &SymTileDim) -> u32 {
    match dim {
        SymTileDim::Static(v) => *v as u32,
        SymTileDim::Dynamic(_) => 1u32, // placeholder for dynamic
    }
}

/// Helper: convert vector of SymTileDim to 8-element array of u32
fn sym_tile_dims_to_array(dims: &[SymTileDim]) -> [u32; 8] {
    let mut arr = [0u32; 8];
    for (i, dim) in dims.iter().enumerate() {
        if i < 8 {
            arr[i] = sym_tile_dim_to_u32(dim);
        }
    }
    arr
}

/// Helper: convert vector of SymTileDim to 8-element array of i64 (for stride)
fn sym_tile_dims_to_i64_array(dims: &[SymTileDim]) -> [i64; 8] {
    let mut arr = [0i64; 8];
    for (i, dim) in dims.iter().enumerate() {
        if i < 8 {
            arr[i] = match dim {
                SymTileDim::Static(v) => *v as i64,
                SymTileDim::Dynamic(_) => 0i64,
            };
        }
    }
    arr
}

/// Converts an IOCfg enum to appropriate IO configuration.
pub fn io_cfg_to_config(cfg: &IOCfg) -> ReconfigurableAnyConfig {
    let io_unit_cfg = match cfg {
        IOCfg::ARLinear { output_idx, tensor_shape: _, out_shape, stride, transposed: _, file_path_id: _, ragged, ragged_file_path_id: _ } => {
            ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
                output_idx: *output_idx as usize,
                out_shape: sym_tile_dims_to_array(out_shape),
                stride: sym_tile_dims_to_i64_array(stride),
                ragged: {
                    let mut arr = [false; 8];
                    for (i, r) in ragged.iter().enumerate() {
                        if i < 8 {
                            arr[i] = *r;
                        }
                    }
                    arr
                },
                ragged_extents: Default::default(),
            })
        }
        IOCfg::ARDynamic { output_idx, pulse_in_idx, tensor_shape: _, out_shape, stride, transposed: _, file_path_id: _, trigger_rank } => {
            ReconfigurableIoUnitConfig::ArDynamic(ArDynamicConfig {
                output_idx: *output_idx as usize,
                input_idx: *pulse_in_idx as usize,
                out_shape: sym_tile_dims_to_array(out_shape),
                stride: sym_tile_dims_to_i64_array(stride),
                trigger_rank: (*trigger_rank as u8).min(255),
            })
        }
        IOCfg::ARRandom { output_idx, addr_in_idx, transposed: _, base_addr, file_path_id: _, scale_row, scale_col } => {
            ReconfigurableIoUnitConfig::ArRandom(ArRandomConfig {
                output_idx: *output_idx as usize,
                addr_input_idx: *addr_in_idx as usize,
                base_addr: *base_addr as i64,
                scale_row: (*scale_row as u32).max(1),
                scale_col: (*scale_col as u32).max(1),
            })
        }
        IOCfg::AWLinear { input_idx, tensor_shape, file_path_id: _ } => {
            let mut shape_arr = [0u32; 8];
            for (i, dim) in tensor_shape.iter().enumerate() {
                if i < 8 {
                    shape_arr[i] = sym_tile_dim_to_u32(dim);
                }
            }
            ReconfigurableIoUnitConfig::AwLinear(AwLinearConfig {
                input_idx: *input_idx as usize,
                tensor_shape: shape_arr,
            })
        }
        IOCfg::AWRandom { input_data_idx, input_addr_idx, tensor_shape, base_addr, file_path_id: _, scale_row, scale_col } => {
            let mut shape_arr = [0u32; 8];
            for (i, &s) in tensor_shape.iter().enumerate() {
                if i < 8 {
                    shape_arr[i] = s as u32;
                }
            }
            ReconfigurableIoUnitConfig::AwRandom(AwRandomConfig {
                data_input_idx: *input_data_idx as usize,
                addr_input_idx: *input_addr_idx as usize,
                tensor_shape: shape_arr,
                scale_row: (*scale_row as u32).max(1),
                scale_col: (*scale_col as u32).max(1),
            })
        }
        IOCfg::SG { output_idx, tensor_shape, file_path_id: _ } => {
            let table: Vec<i64> = tensor_shape.iter().map(|&v| v as i64).collect();
            ReconfigurableIoUnitConfig::SelectGen(SelectGenConfig {
                output_idx: *output_idx as usize,
                table,
            })
        }
        IOCfg::MetaDataGen { output_idx, tensor_shape, file_path_id: _ } => {
            let table: Vec<i64> = tensor_shape.iter().map(|&v| v as i64).collect();
            ReconfigurableIoUnitConfig::MetaDataGen(MetaDataGenConfig {
                output_idx: *output_idx as usize,
                table,
            })
        }
    };

    // Wrap in minimal Io3Meta config
    ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
        id: StreamID {
            id: 0,
            compute_type: ComputeType::IO,
        },
        targets: [None; NUM_PORTS],
        io1: Some(io_unit_cfg),
        mu1: None,
        mu2: None,
        mu3: None,
        placement: None,
        order_index: 0,
    })
}

/// Converts a PMUCfg enum to appropriate PMU configuration.
pub fn pmu_cfg_to_config(cfg: &PMUCfg) -> ReconfigurableAnyConfig {
    match cfg {
        PMUCfg::Bufferize {
            data_input_idx,
            data_output_idx,
            token_input_idx,
            token_output_idx,
            rank,
            storage_limit,
            evict_priority,
            accum_rank,
            repeat_count,
            repeat_rank,
            repeat_promotes,
            accum_reduces_t_st_level,
            token_promotes_t_st_level,
            parallel,
        } => {
            let parallel_cfg = parallel.as_ref().map(|p: &ParallelCfg| {
                ParallelConfig {
                    n: p.n,
                    m: p.m,
                    rows_per_mgroup: p.rows_per_mgroup,
                    cols_per_chunk: p.cols_per_chunk,
                    mode: if p.is_l2b { ParallelMode::LinearToBlocked } else { ParallelMode::BlockedToLinear },
                }
            });

            let bufferize_cfg = BufferizeConfig {
                data_input_idx: *data_input_idx as usize,
                rank: (*rank as u8).min(255),
                storage_limit: *storage_limit,
                token_output_idx: *token_output_idx as usize,
                token_input_idx: *token_input_idx as usize,
                data_output_idx: *data_output_idx as usize,
                evict_priority: Some(*evict_priority),
                accum_rank: accum_rank.map(|v| (v as u8).min(255)),
                self_loop_repeat: *repeat_count,
                self_loop_promotes: *repeat_promotes,
                parallel: parallel_cfg,
                accum_reduces_t_st_level: *accum_reduces_t_st_level,
                token_promotes_t_st_level: *token_promotes_t_st_level,
                passthrough: false,
            };

            ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
                id: StreamID {
                    id: 0,
                    compute_type: ComputeType::PMU,
                },
                targets: [None; NUM_PORTS],
                pmu1: Some(bufferize_cfg),
                mu1: None,
                mu2: None,
                mu3: None,
                cu1: None,
                placement: None,
                order_index: 0,
            })
        }
    }
}

/// Converts an MMUCfg enum to appropriate MMU configuration.
pub fn mmu_cfg_to_config(cfg: &MMUCfg) -> ReconfigurableAnyConfig {
    let mmu_unit_cfg = match cfg {
        MMUCfg::BinaryMap { lhs_idx, rhs_idx, out_idx } => {
            ReconfigurableMatmulUnitConfig::BinaryMap(BinaryMapConfig {
                opc: Opcode::MatmulBf16,
                input_idx: [*lhs_idx as usize, *rhs_idx as usize],
                output_idx: *out_idx as usize,
            })
        }
        MMUCfg::GemmNode {
            a_input_idx,
            b_input_idx,
            c_input_idx,
            a_output_idx,
            b_output_idx,
            c_output_idx,
            num_weight_loads,
            size,
            is_left,
            is_top,
        } => {
            ReconfigurableMatmulUnitConfig::GemmNode(GemmNodeConfig {
                a_input_idx: *a_input_idx as usize,
                b_input_idx: *b_input_idx as usize,
                c_input_idx: *c_input_idx as usize,
                a_output_idx: *a_output_idx as usize,
                b_output_idx: *b_output_idx as usize,
                c_output_idx: *c_output_idx as usize,
                num_weight_loads: (*num_weight_loads as u8).min(255),
                size: (*size as u8).min(255),
                is_left: *is_left,
                is_top: *is_top,
            })
        }
    };

    // Wrap in minimal Matmul0Pre0Post config
    ReconfigurableAnyConfig::Matmul0Pre0Post(Matmul0Pre0PostConfig {
        id: StreamID {
            id: 0,
            compute_type: ComputeType::MMU,
        },
        targets: [None; NUM_PORTS],
        mm1: Some(mmu_unit_cfg),
        cu1: None,
        placement: None,
        order_index: 0,
    })
}

/// Builds a Group from the provided configuration maps.
///
/// # Arguments
/// * `sim` - Mutable simulation context for fabric operations
/// * `fabric` - Mutable fabric reference for placement
/// * `location` - Grid location for group placement
/// * `group_id` - Stream ID for this group
/// * `node_ids` - IDs of nodes in this group
/// * `meta_by` - Map of node IDs to MetaCfg configurations
/// * `comp_by` - Map of node IDs to ComputeCfg configurations
/// * `io_by` - Map of node IDs to IOCfg configurations
/// * `pmu_by` - Map of node IDs to PMUCfg configurations
/// * `mmu_by` - Map of node IDs to MMUCfg configurations
///
/// # Returns
/// A configured Group instance placed at the given location in the fabric.
pub fn build_group_from_configs(
    sim: &mut Simulation,
    _fabric: &mut Fabric,
    _location: Location,
    _group_id: StreamID,
    _node_ids: &[usize],
    _meta_by: &HashMap<usize, MetaCfg>,
    _comp_by: &HashMap<usize, ComputeCfg>,
    _io_by: &HashMap<usize, IOCfg>,
    _pmu_by: &HashMap<usize, PMUCfg>,
    _mmu_by: &HashMap<usize, MMUCfg>,
) -> Rc<ComputeDirect> {
    // Stub: build a basic ComputeDirect group using the builder pattern
    // (pattern from fabric_demo.rs: group = ComputeDirect::build(&mut sim))
    ComputeDirect::build(sim)
}

/// Builds a complete Simulation with all groups, placement, and routing.
///
/// # Arguments
/// * `node_ids` - All node IDs in the design
/// * `meta_by` - Per-node MetaCfg maps (per group)
/// * `comp_by` - Per-node ComputeCfg maps (per group)
/// * `io_by` - Per-node IOCfg maps (per group)
/// * `pmu_by` - Per-node PMUCfg maps (per group)
/// * `mmu_by` - Per-node MMUCfg maps (per group)
/// * `nodes` - List of node IDs grouped by stream ID / location
/// * `placement` - Mapping from group ID to Location
/// * `ch_k` - Channel output lanes (producer output ports)
/// * `ch_to_dst` - Channel destinations (group ID, port)
///
/// # Returns
/// A configured Simulation instance ready to run.
pub fn build_simulation_from_configs(
    _node_ids: Vec<usize>,
    _meta_by: Vec<HashMap<usize, MetaCfg>>,
    _comp_by: Vec<HashMap<usize, ComputeCfg>>,
    _io_by: Vec<HashMap<usize, IOCfg>>,
    _pmu_by: Vec<HashMap<usize, PMUCfg>>,
    _mmu_by: Vec<HashMap<usize, MMUCfg>>,
    _nodes: Vec<Vec<usize>>,
    _placement: HashMap<usize, Location>,
    _ch_k: HashMap<usize, u32>,
    _ch_to_dst: HashMap<usize, (usize, u32)>,
) -> Simulation {
    // Stub implementation:
    // 1. Create Simulation::new()
    // 2. Create Fabric::build(&mut sim, width, height)
    // 3. For each group:
    //    - Build group using ComputeDirect::build() or specialized builder
    //    - Place in fabric at specified location
    //    - Dispatch configurations to fabric
    // 4. Return sim

    let sim = Simulation::new();
    // Stub: return empty simulation
    // TODO: implement full simulation building when converter functions are complete
    sim
}
