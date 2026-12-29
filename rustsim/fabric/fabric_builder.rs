//! fabric_builder.rs
//! Translates shared config enums (from codegen_config.rs) to rustsim builder API calls.
//! Converts MetaCfg/IOCfg/ComputeCfg/PMUCfg/MMUCfg to corresponding ReconfigurableAnyConfig variants.

use core::panic;
use std::collections::HashMap;
use std::println;
use std::rc::Rc;
use crate::compiler::elasticy::trace::Tracer;

use bsv_runtime::Simulation;
use crate::compiler::elasticy::configs::{
    ReconfigurableAnyConfig, ReconfigurableMetaUnitConfig, ReconfigurableComputeUnitConfig,
    ReconfigurableIoUnitConfig, ReconfigurableMatmulUnitConfig, ReconfigurableMemoryUnitConfig,
    ParallelMode,
    BroadcastConfig, PromoteConfig, FlattenConfig, RepeatStaticConfig, PrinterConfig,
    CounterConfig, RotateConfig, ParallelHelperConfig, DeparallelizeConfig, ExpandRefConfig,
    RepeatRefConfig, PromoteOuterConfig, ReassembleConfig, ParallelSyncConfig,
    TiledRetileStreamifyConfig, AccumRetileConfig, ThresholdConfig, ReshapeConfig,
    TiledReshapeConfig, PartitionConfig, ParallelizeConfig, EagerMergeConfig,
    SelectConfig, TakeLastConfig,
    UnaryMapConfig, BinaryMapConfig, AccumulateConfig, AccumulateLogicalTileConfig,
    ArLinearConfig, AwLinearConfig, ArDynamicConfig, ArRandomConfig, AwRandomConfig,
    SelectGenConfig, ArConstConfig, BufferizeConfig, ParallelConfig, RetileTransposeConfig,
    Opcode, GemmNodeConfig,
};
use crate::compiler::elasticy::groups::{Io3MetaPmu, Io3MetaPmuConfig, Io3MetaConfig, Pmu3MetaComputeConfig, Matmul0Pre0PostConfig, MetaChain3Config, ComputeDirectConfig};
use crate::compiler::elasticy::types::{ComputeType, GlobalPortID, Grid};
use crate::compiler::elasticy::fabric::Fabric;
use crate::compiler::elasticy::groups::{ComputeDirect, Io3Meta, Pmu3MetaCompute, Matmul0Pre0Post, MetaChain3};
use crate::compiler::elasticy::types::{Location, StreamID};
use crate::compiler::graph::tile::SymTileDim;

// Re-export config enums from the codegen_config module
use crate::compiler::passes::config_gen::config::{
    MetaCfg, IOCfg, ComputeCfg, PMUCfg, MMUCfg, ParallelCfg,
};
use crate::compiler::elasticy::params::{NUM_PORTS, REASSEMBLE_MAX_NUM_INPUTS, MAX_FANIN, NUM_IO_X, NUM_IO_Y, NUM_MMUS_X, NUM_MMUS_Y, NUM_PMUS_X, NUM_PMUS_Y, NUM_SCALAR_PCUS_X, NUM_SCALAR_PCUS_Y};
use crate::compiler::graph::nodes::Node;
use crate::compiler::graph::nodetype::NodeType;
use crate::compiler::passes::port_assignment;
use dam::channel::ChannelID;

/// A placed group's owning handle.
///
/// Each group is built with [`Rc::new_cyclic`] and its config-apply closure
/// holds only a `Weak` back-reference to itself. If the caller drops the `Rc`,
/// `Weak::upgrade` starts returning `None` and the group silently ignores every
/// config the scheduler sends it — the group's modules stay registered in the
/// `Simulation` and keep running, but forever unconfigured. So these handles
/// must outlive the simulation, not just the code that built it.
pub enum PlacedGroup {
    Io3Meta(Rc<Io3Meta>),
    Io3MetaPmu(Rc<Io3MetaPmu>),
    Pmu3MetaCompute(Rc<Pmu3MetaCompute>),
    Matmul0Pre0Post(Rc<Matmul0Pre0Post>),
    ComputeDirect(Rc<ComputeDirect>),
    MetaChain3(Rc<MetaChain3>),
}

impl PlacedGroup {
    /// Whether this group has seen its stream's end token through every output.
    ///
    /// This is what separates "the design finished" from "the design jammed":
    /// both look identical from a flit counter once traffic stops.
    /// The group's inbound port FIFOs, as the mesh's `Demux` sees them. If
    /// these are full the mesh cannot deliver, and traffic backs up behind
    /// this group.
    pub fn recvs(&self) -> &crate::compiler::elasticy::groups::adapters::Layer {
        match self {
            PlacedGroup::Io3Meta(g) => &g.recvs,
            PlacedGroup::Io3MetaPmu(g) => &g.recvs,
            PlacedGroup::Pmu3MetaCompute(g) => &g.recvs,
            PlacedGroup::Matmul0Pre0Post(g) => &g.recvs,
            PlacedGroup::ComputeDirect(g) => &g.recvs,
            PlacedGroup::MetaChain3(g) => &g.recvs,
        }
    }

    pub fn is_done(&self) -> bool {
        match self {
            PlacedGroup::Io3Meta(g) => g.is_done(),
            PlacedGroup::Io3MetaPmu(g) => g.is_done(),
            PlacedGroup::Pmu3MetaCompute(g) => g.is_done(),
            PlacedGroup::Matmul0Pre0Post(g) => g.is_done(),
            PlacedGroup::ComputeDirect(g) => g.is_done(),
            PlacedGroup::MetaChain3(g) => g.is_done(),
        }
    }
}

/// Helper struct to return a Simulation, its associated tracer (if enabled),
/// and the placed groups whose lifetime the simulation depends on.
pub struct SimulationWithTracer {
    pub sim: Simulation,
    pub tracer: Option<Rc<Tracer>>,
    /// Indexed by group id. Must be kept alive for as long as `sim` is run --
    /// see [`PlacedGroup`].
    pub groups: Vec<PlacedGroup>,
    /// Every config dispatched, as `(group name, config)`, for building a
    /// [`crate::compiler::elasticy::viz::DagManifest`] to pair with the trace.
    pub dispatched: Vec<(String, ReconfigurableAnyConfig)>,
    /// Kept so callers can interrogate the interconnect after a run (see
    /// `Mesh::dump_stuck`).
    pub fabric: Fabric,
}

/// A group with its precomputed canonical type. The type is determined at pack time
/// from the node types in the group, eliminating the need to infer it from config maps.
#[derive(Debug)]
struct GroupWithType {
    name: String,
    node_ids: Vec<usize>,
    node_types: Vec<NodeType>,
    compute_type: ComputeType,
}

/// Maps opcode strings (e.g., "ADD_BF16") to Opcode enum variants.
pub fn string_to_opcode(tok: &str) -> Opcode {
    match tok {
        "TOPK_MULTIHOT" | "MULTIHOT_TO_U64" | "U64_TO_MULTIHOT" | "TO_CONST_U64" | "MUL_CONST_U64" | "ADD_U64" => panic!("Routing conversions require the Bluespec backend; native Rust ALU support is unavailable"),
        "ADD_BF16" | "ADD_CONST_BF16" => Opcode::AddBf16,
        "SUB_BF16" | "SUB_CONST_BF16" => Opcode::SubBf16,
        "MUL_BF16" | "MUL_CONST_BF16" => Opcode::MulBf16,
        "DIV_BF16" | "DIV_CONST_BF16" => Opcode::DivBf16,
        "EXP_BF16" => Opcode::ExpBf16,
        "SILU_BF16" => Opcode::SiluBf16,
        "ROWWISE_SUM_BF16" => Opcode::AddBf16, // fallback to Add
        "ISEQUAL_BF16" => Opcode::LeqBf16, // fallback to LeqBf16
        "MATMUL_T_BF16" => Opcode::MatmulTBf16,
        "MASK_ROW_BF16" => Opcode::AddBf16, // fallback: no mask op in rustsim yet
        "RETILE_ROW_BF16" => Opcode::AddBf16, // fallback: retile is structural
        // Real max, not the old silent Add. Nothing executes these opcodes today
        // (`ALU.bsv`'s `compute_binary` ignores `opc`), but MAX_BF16 is
        // FlashAttention's running-max fold and ROWWISE_MAX_BF16 its per-tile
        // row max -- mapping either to Add encodes the wrong meaning one layer
        // further down than necessary. ROWWISE_MAX mirrors the
        // ROWWISE_SUM_BF16 -> AddBf16 convention: the ALU op is the reduction's
        // combiner.
        "MAX_BF16" => Opcode::MaxBf16,
        // compute_binary already implements both element-wise:
        //   LtBf16  => map2(|a,b| (a <  b) as i64)
        //   LeqBf16 => map2(|a,b| (a <= b) as i64)
        "LT_BF16" => Opcode::LtBf16,
        "LEQ_BF16" => Opcode::LeqBf16,
        "ROWWISE_MAX_BF16" => Opcode::MaxBf16,
        // Anything else still degrades to Add so structural runs keep working,
        // but say so -- this arm silently produced additions for MAX_BF16 and
        // ROWWISE_MAX_BF16 until the two lines above were added.
        other => {
            eprintln!(
                "  string_to_opcode: no mapping for {other:?} -- defaulting to \
                 AddBf16. Fine for a structural run; wrong if the ALU ever \
                 dispatches on opcode."
            );
            Opcode::AddBf16
        }
    }
}

/// Converts a MetaCfg enum to rustsim ReconfigurableMetaUnitConfig (Mu).
pub fn meta_cfg_to_mu_config(cfg: &MetaCfg) -> ReconfigurableMetaUnitConfig {
    match cfg {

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
        // `hold_rank` is not yet wired into rustsim's own ReassembleConfig /
        // behavioral model (elasticy::elements::meta's Cfg::Reassemble arm
        // still implements the old single-bit-priority semantics) -- out of
        // scope for this task, which only threads hold_rank through the BSV
        // codegen path. Ignored here so the match stays exhaustive.
        MetaCfg::Reassemble { input_idx, output_idx, num_inputs, sel_fifo_idx, idx_lo, idx_hi, partition_indices, hold_rank: _ } => {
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
                num_repeats: u16::try_from(*num_repeats).expect("RepeatStatic count exceeds u16"),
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
        MetaCfg::FilterMeta { input_idx: _, output_idx: _, scan_predicate: _ } => {
            // FilterMeta doesn't have a direct variant; use Counter as fallback
            ReconfigurableMetaUnitConfig::Counter(CounterConfig {
                input_idx: None,
                output_idx: 0,
                max: 0,
            })
        }
        MetaCfg::TakeLastMeta { input_idx, output_idx, rank } => {
            ReconfigurableMetaUnitConfig::TakeLast(TakeLastConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                rank: *rank as u8,
            })
        }
        MetaCfg::SelectMeta { static_scan,
            trigger_input_idx,
            ctr_max_input_idx,
            feedback_input_idx,
            output_idx,
            init_value,
            init_st,
            init_t_st,
            num_contexts,
            index_output_idx,
        } => {
            assert!(static_scan.is_none(), "autonomous Scan PMU requires the BSV/DAM hardware backend");
            ReconfigurableMetaUnitConfig::Select(SelectConfig {
                trigger_input_idx: *trigger_input_idx as usize,
                ctr_max_input_idx: *ctr_max_input_idx as usize,
                feedback_input_idx: *feedback_input_idx as usize,
                output_idx: *output_idx as usize,
                init_value: *init_value,
                init_st: *init_st,
                init_t_st: *init_t_st,
                num_contexts: *num_contexts,
                index_output_idx: index_output_idx.map(|v| v as usize),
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
        MetaCfg::ReshapeMeta { input_idx, output_idx, chunk_size, split_dim } => {
            ReconfigurableMetaUnitConfig::Reshape(ReshapeConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                split_dim: *split_dim as u8,
                chunk_size: *chunk_size as u16,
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
        // FilterLastTile/StepParallelize/StepDeparallelize are BSV-only meta-units (see config_gen::config::MetaCfg
        // docs / packed_codegen.rs emit_meta_union); rustsim's
        // ReconfigurableMetaUnitConfig has no corresponding variant yet, so
        // fall back to a no-op Counter like the other BSV-only meta types
        // above (FlatMapCounter, Concatenate, ...).
        MetaCfg::FilterLastTile { input_idx: _, output_idx: _ }
        | MetaCfg::StepParallelize { .. }
        | MetaCfg::StepDeparallelize { .. }
        => {
            panic!("Units are BSV-only and have no corresponding rustsim variant yet")
        }
    }
}

/// Converts a ComputeCfg enum to rustsim ReconfigurableComputeUnitConfig (Cu).
pub fn compute_cfg_to_cu_config(cfg: &ComputeCfg) -> ReconfigurableComputeUnitConfig {
    match cfg {
        ComputeCfg::TopK {..}=>panic!("TOPK_MULTIHOT requires dfsim or Bluespec backend"),
        ComputeCfg::AccumRetile { rank, input_idx, output_idx } => {
            ReconfigurableComputeUnitConfig::AccumRetile(AccumRetileConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                rank: (*rank as u8).min(255),
            })
        }
        ComputeCfg::RetileStreamify { filter_mask, split_row, input_idx, output_idx } => {
            ReconfigurableComputeUnitConfig::TiledRetileStreamify(TiledRetileStreamifyConfig {
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
                filter_mask: *filter_mask,
                split_row: *split_row,
            })
        }
        ComputeCfg::RowWiseAppend { .. } | ComputeCfg::ColWiseAppend { .. } => {
            panic!("Rust fabric simulation does not implement append compute units: {cfg:?}");
        }

        ComputeCfg::UnaryMap { opc_tok, input_idx, output_idx, constant: _ } => {
            ReconfigurableComputeUnitConfig::UnaryMap(UnaryMapConfig {
                opc: string_to_opcode(opc_tok),
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
            })
        }
        ComputeCfg::BinaryMap { opc_tok, input_idx, output_idx, tokens_from_input_1, skip_stop_token_check } => {
            ReconfigurableComputeUnitConfig::BinaryMap(BinaryMapConfig {
                opc: string_to_opcode(opc_tok),
                input_idx: [input_idx[0] as usize, input_idx[1] as usize],
                output_idx: *output_idx as usize,
                tokens_from_input_1: *tokens_from_input_1,
                skip_stop_token_check: *skip_stop_token_check,
            })
        }
        ComputeCfg::Accum { opc_tok, rank, init_value, input_idx, output_idx } => {
            ReconfigurableComputeUnitConfig::Accum(AccumulateConfig {
                opc: string_to_opcode(opc_tok),
                rank: (*rank as u8).min(255),
                init: *init_value as i64,
                input_idx: *input_idx as usize,
                output_idx: *output_idx as usize,
            })
        }
        ComputeCfg::AccumLogicalTile { opc_tok, rank, input_idx, partial_input_idx, partial_output_idx, output_idx } => {
            ReconfigurableComputeUnitConfig::AccumLogicalTile(AccumulateLogicalTileConfig {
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
/// The value table a `SelectGen` streams.
///
/// dfsim drives these as a `LinearAddressReader` over `tensor_shape_tiled`,
/// reading the sidecar `{file_path_id}.hex` next to the protobuf
/// (`prepack_df_sim.rs`'s `resolve_reader_hex_path`), so it emits **one element
/// per tile of the walk** — `Π(tensor_shape)`, not one per *dimension*.
///
/// This used to build the table from `tensor_shape.iter()`, i.e. the shape
/// vector itself, and threw `file_path_id` away. A rank-2 shape therefore gave
/// a 2-entry table: moe_timeshare's `SelectGen` emitted 2 selectors where dfsim
/// emits 64, so the `Partition` it feeds starved after two tiles and the design
/// stalled at 1/109 groups.
///
/// `HWSIM_READER_HEX_DIR` names the directory holding the sidecars (set by
/// `pb_to_rustsim` from the protobuf's own directory, matching dfsim's
/// `PrepackDfSimConfig::reader_hex_base_dir`). Values are one 128-bit hex word
/// per line; a `Partition` selector only uses the low `NUM_PORTS` bits, so
/// narrowing to `Scalar` is lossless here. Falls back to a correctly-*sized*
/// zero table when the sidecar is absent, which keeps the stream length right
/// even without the data.
fn reader_table(file_path_id: i32, tensor_shape: &[usize]) -> Vec<i64> {
    let len: usize = tensor_shape.iter().copied().filter(|&d| d > 0).product();
    let from_file = std::env::var("HWSIM_READER_HEX_DIR").ok().and_then(|dir| {
        let path = std::path::Path::new(&dir).join(format!("{file_path_id}.hex"));
        let text = std::fs::read_to_string(&path).ok()?;
        let vals: Vec<i64> = text
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .filter_map(|l| u128::from_str_radix(l.trim_start_matches("0x"), 16).ok())
            .map(|v| v as i64)
            .collect();
        (!vals.is_empty()).then_some(vals)
    });
    match from_file {
        Some(v) => v,
        None => vec![0; len],
    }
}

pub fn io_cfg_to_config(cfg: &IOCfg) -> ReconfigurableAnyConfig {
    let io_unit_cfg = match cfg {
        IOCfg::ARLinear { output_idx, tensor_shape: _, out_shape, stride, transposed: _, file_path_id: _ } => {
            ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
                output_idx: *output_idx as usize,
                out_shape: sym_tile_dims_to_array(out_shape),
                stride: sym_tile_dims_to_i64_array(stride),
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
        IOCfg::SG { output_idx, tensor_shape, file_path_id, is_meta } => {
            ReconfigurableIoUnitConfig::SelectGen(SelectGenConfig {
                output_idx: *output_idx as usize,
                table: reader_table(*file_path_id, tensor_shape),
                tensor_shape: tensor_shape.iter().map(|&n| n as u32).collect(),
                is_meta: *is_meta,
            })
        }
        // KVRead/KVWrite are Phase 4 BSV-only IO units (see
        // config_gen::config::IOCfg docs / packed_codegen.rs emit_io_union);
        // rustsim's ReconfigurableIoUnitConfig has no corresponding variant
        // yet, so fall back to a degenerate zero-shape reader/writer, the
        // IO-unit analog of the no-op Counter fallback used for BSV-only
        // MetaCfg types above (FilterLastTile, StepParallelize, ...).
        IOCfg::IndexedRangeRead { output_idx, .. } => {
            panic!("KVRead is a BSV-only IO unit and has no corresponding rustsim variant yet");
        }
        IOCfg::IndexedRangeWrite { .. } => {
            panic!("KVWrite is a BSV-only IO unit and has no corresponding rustsim variant yet");
        }
        // Real BSV `mkAR_Const` answers with a compile-time-known constant
        // `value` (e.g. a `Scan`'s `ctr_max`), once per loop invocation. This
        // used to stand in with a single-element `ArLinear` read, which was
        // wrong on exactly one count: it discarded `value` entirely (always
        // emitting address `0` instead). `ArConst` (see its own config doc)
        // fixes that and carries the invocation `count` so one unit answers
        // every invocation of a multi-invocation `Scan` under a single
        // dispatch of its group. `count` is a rustsim-only modelling detail:
        // real `mkAR_Const` is a register that's always ready with its value,
        // so `packed_codegen.rs` never emits it.
        IOCfg::ARConst { output_idx, value, count } => {
            ReconfigurableIoUnitConfig::ArConst(ArConstConfig {
                output_idx: *output_idx as usize,
                value: *value,
                count: (*count).max(1),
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
        PMUCfg::Shuffle { .. } => panic!("Shuffle requires the Bluespec PMU backend; the native Rust PMU only implements Bufferize"),
        PMUCfg::RetileTranspose {
            data_input_idx,
            data_output_idx,
            mode,
            in_granularity,
            out_granularity,
            rank,
            block_tiles,
            repeat_count,
        } => {
            let rt_cfg = RetileTransposeConfig {
                data_input_idx: *data_input_idx as usize,
                data_output_idx: *data_output_idx as usize,
                mode: *mode,
                in_granularity: *in_granularity as usize,
                out_granularity: *out_granularity as usize,
                rank: (*rank as u8).min(255),
                block_tiles: *block_tiles as usize,
                repeat_count: *repeat_count as usize,
            };

            ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
                scan: None,
                id: StreamID {
                    id: 0,
                    compute_type: ComputeType::PMU,
                },
                targets: [None; NUM_PORTS],
                pmu1: Some(ReconfigurableMemoryUnitConfig::RetileTranspose(rt_cfg)),
                mu1: None,
                mu2: None,
                mu3: None,
                cu1: None,
                placement: None,
                order_index: 0,
            })
        }
        PMUCfg::Bufferize {
            data_input_idx,
            data_output_idx,
            token_input_idx,
            token_output_idx,
            rank,
            storage_limit,
            size_hint: _, // Selects a BSV implementation; logical behavior is unchanged.
            evict_priority,
            accum_rank,
            repeat_count,
            repeat_rank,
            repeat_promotes,
            accum_reduces_t_st_level,
            token_promotes_t_st_level,
            parallel,
            passthrough,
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
                passthrough: *passthrough,
            };

            ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
                scan: None,
                id: StreamID {
                    id: 0,
                    compute_type: ComputeType::PMU,
                },
                targets: [None; NUM_PORTS],
                pmu1: Some(ReconfigurableMemoryUnitConfig::Bufferize(bufferize_cfg)),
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
        MMUCfg::BinaryMap { lhs_idx, rhs_idx, out_idx, tokens_from_input_1, skip_stop_token_check } => {
            ReconfigurableMatmulUnitConfig::BinaryMap(BinaryMapConfig {
                opc: Opcode::MatmulBf16,
                input_idx: [*lhs_idx as usize, *rhs_idx as usize],
                output_idx: *out_idx as usize,
                tokens_from_input_1: *tokens_from_input_1,
                skip_stop_token_check: *skip_stop_token_check,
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
/// * `all_nodes` - All nodes in the design, indexed by node ID
/// * `meta_by` - Per-node MetaCfg maps (per group)
/// * `comp_by` - Per-node ComputeCfg maps (per group)
/// * `io_by` - Per-node IOCfg maps (per group)
/// * `pmu_by` - Per-node PMUCfg maps (per group)
/// * `mmu_by` - Per-node MMUCfg maps (per group)
/// * `groups` - Group info: (name, node_ids, node_types)
/// * `placement` - Mapping from group ID to Location
/// * `ch_k` - Channel output lanes (channel to source port)
/// * `ch_to_dst` - Channel destinations (channel to (dst_group, dst_port))
///
/// # Returns
/// A configured Simulation instance ready to run.
pub fn build_simulation_from_configs(
    all_nodes: &[Box<dyn Node>],
    meta_by: Vec<HashMap<usize, MetaCfg>>,
    comp_by: Vec<HashMap<usize, ComputeCfg>>,
    io_by: Vec<HashMap<usize, IOCfg>>,
    pmu_by: Vec<HashMap<usize, PMUCfg>>,
    mmu_by: Vec<HashMap<usize, MMUCfg>>,
    groups: &[GroupWithType],
    placement: HashMap<usize, Location>,
    ch_k: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
    trace_path: Option<&str>,
) -> SimulationWithTracer {
    println!(
        "Building simulation: {} groups, {} nodes, {} routed channels",
        groups.len(),
        all_nodes.len(),
        ch_to_dst.len()
    );

    // Use elasticy tracer instead of bsv_runtime tracer for proper integration tracing
    let mut sim = Simulation::new();

    // Infer GRID_SIZE from placement max coordinates
    let grid_size = placement.values()
        .map(|loc| std::cmp::max(loc.x, loc.y))
        .max()
        .unwrap_or(16) + 1;

    // Create tracer if tracing is enabled via env var or trace_path
    let tracer: Option<Rc<Tracer>> = if trace_path.is_some() || crate::compiler::elasticy::trace::tracing_enabled() {
        Some(Tracer::new())
    } else {
        None
    };

    // Every scheduler's resource grid must cover the whole mesh. `params.rs`'s
    // grids describe the compile-time BSV single-chip shape (IO is only 2x1),
    // but the CGRA placer places onto its own, much larger fabric — and
    // `SchedulerCore::enqueue_ready` *silently* drops any config whose
    // placement falls outside its class grid, so an undersized grid means
    // groups that are never dispatched and a design that quietly does nothing.
    // A group only ever lands on a tile of its own type, so the extra
    // resource slots here are simply never claimed.
    let sched_grid = Grid::new(grid_size as usize, grid_size as usize);
    let fabric = if let Some(ref t) = tracer {
        Fabric::build_traced_with_grids(
            &mut sim,
            grid_size as usize,
            grid_size as usize,
            sched_grid,
            sched_grid,
            sched_grid,
            sched_grid,
            t.clone(),
        )
    } else {
        Fabric::build_with_grids(
            &mut sim,
            grid_size as usize,
            grid_size as usize,
            sched_grid,
            sched_grid,
            sched_grid,
            sched_grid,
        )
    };

    // Configs are retained so the caller can emit a DAG manifest for the
    // visualiser alongside the trace.
    let mut dispatched: Vec<(String, ReconfigurableAnyConfig)> = Vec::with_capacity(groups.len());
    // Group handles must outlive the simulation; see `PlacedGroup`.
    let mut placed_groups: Vec<PlacedGroup> = Vec::with_capacity(groups.len());

    // Process each group, matching on its precomputed canonical type
    for group_idx in 0..groups.len() {
        let group = &groups[group_idx];
        assert!(group.name != "MATMUL_2BUF_1BUF",
            "MATMUL_2BUF_1BUF requires the Bluespec DAM backend; the native Rust fabric model has no embedded MMU buffers");
        let location = placement.get(&(group_idx as usize)).copied().unwrap_or(Location { x: 0, y: 0 });
        let targets = build_targets_for_group(group_idx, all_nodes, groups, ch_k, ch_to_dst);

        // Get config maps for this group
        let meta_map = meta_by.get(group_idx);
        let comp_map = comp_by.get(group_idx);
        let io_map = io_by.get(group_idx);
        let pmu_map = pmu_by.get(group_idx);
        let mmu_map = mmu_by.get(group_idx);

        // `collect_*_cfg_for_group` keys its maps by `Node::get_id()`, not by
        // the node's index in `all_nodes` — looking up by index silently misses
        // every entry and leaves the group configured with nothing. Walk the
        // group in hardware stage order (the order that decides which config
        // lands in mu1/mu2/mu3, cu1/cu2) and translate to ids, matching
        // `packed_codegen.rs`'s per-type queues.
        let node_keys: Vec<usize> =
            port_assignment::canonical_stage_order(all_nodes, &group.node_ids, &group.node_types)
                .into_iter()
                .filter_map(|nid| all_nodes.get(nid).map(|n| n.get_id()))
                .collect();

        // Match on the canonical type to determine group structure and dispatch
        match group.compute_type {
            ComputeType::IO => {
                let stream_id = StreamID {
                    id: group_idx as u32,
                    compute_type: ComputeType::IO,
                };

                let io1 = node_keys.iter()
                    .find_map(|nid| io_map.and_then(|m| m.get(nid).map(io_cfg_to_config)))
                    .and_then(|cfg| match cfg {
                        ReconfigurableAnyConfig::Io3Meta(c) => c.io1.clone(),
                        _ => None,
                    });

                let meta_configs: Vec<_> = node_keys.iter()
                    .filter_map(|nid| meta_map.and_then(|m| m.get(nid).map(meta_cfg_to_mu_config)))
                    .collect();

                if group.name == "IO_3META_PMU" {
                    let pmu1 = node_keys.iter()
                        .find_map(|nid| pmu_map.and_then(|m| m.get(nid)))
                        .map(pmu_cfg_to_config)
                        .and_then(|cfg| match cfg {
                            ReconfigurableAnyConfig::Pmu3MetaCompute(c) => c.pmu1,
                            _ => None,
                        });
                    let grp = Io3MetaPmu::build(&mut sim);
                    fabric.place(&mut sim, location, grp.recvs.clone(), grp.sends.clone(), grp.id.clone());
                    let cfg = ReconfigurableAnyConfig::Io3MetaPmu(Io3MetaPmuConfig {
                        id: stream_id, targets, io1,
                        mu1: meta_configs.get(0).cloned(), mu2: meta_configs.get(1).cloned(),
                        mu3: meta_configs.get(2).cloned(), pmu1,
                        placement: Some(location), order_index: 0,
                    });
                    fabric.dispatch(cfg.clone(), true);
                    dispatched.push((group.name.clone(), cfg));
                    placed_groups.push(PlacedGroup::Io3MetaPmu(grp));
                    continue;
                }

                let grp = Io3Meta::build(&mut sim);
                fabric.place(&mut sim, location, grp.recvs.clone(), grp.sends.clone(), grp.id.clone());

                let cfg = ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
                    id: stream_id,
                    targets,
                    io1,
                    mu1: meta_configs.get(0).cloned(),
                    mu2: meta_configs.get(1).cloned(),
                    mu3: meta_configs.get(2).cloned(),
                    placement: Some(location),
                    order_index: 0,
                });
                fabric.dispatch(cfg.clone(), true);
                dispatched.push((group.name.clone(), cfg));
                placed_groups.push(PlacedGroup::Io3Meta(grp));
            },
            ComputeType::PMU => {
                let stream_id = StreamID {
                    id: group_idx as u32,
                    compute_type: ComputeType::PMU,
                };

                let pmu1 = node_keys.iter()
                    .find_map(|nid| pmu_map.and_then(|m| m.get(nid)))
                    .map(pmu_cfg_to_config)
                    .and_then(|cfg| match cfg {
                        ReconfigurableAnyConfig::Pmu3MetaCompute(c) => c.pmu1.clone(),
                        _ => None,
                    });

                let layout = port_assignment::scan_layout(all_nodes, &group.node_ids, &[])
                    .expect("PMU group does not fit the fixed Scan-PMU pipeline");
                let meta_at = |stage: usize| layout.slots[stage]
                    .and_then(|n| meta_map.and_then(|m| m.get(&all_nodes[n].get_id())))
                    .map(meta_cfg_to_mu_config);
                let compute_at = |stage: usize| layout.slots[stage]
                    .and_then(|n| comp_map.and_then(|m| m.get(&all_nodes[n].get_id())))
                    .map(compute_cfg_to_cu_config);
                let grp = Pmu3MetaCompute::build(&mut sim);
                fabric.place(&mut sim, location, grp.recvs.clone(), grp.sends.clone(), grp.id.clone());

                let cfg = ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
                    id: stream_id, targets, pmu1,
                    mu1: meta_at(1), mu2: meta_at(2), mu3: meta_at(4), cu1: compute_at(3),
                    scan: Some(crate::compiler::elasticy::groups::ScanPmuConfig {
                        mu4: meta_at(6), mu5: meta_at(8), mu6: meta_at(10),
                        mu7: meta_at(13), mu8: meta_at(14),
                        cu2: compute_at(5), cu3: compute_at(7), cu4: compute_at(9),
                        cu5: compute_at(11), cu6: compute_at(12),
                    }),
                    placement: Some(location), order_index: 0,
                });
                fabric.dispatch(cfg.clone(), true);
                dispatched.push((group.name.clone(), cfg));
                placed_groups.push(PlacedGroup::Pmu3MetaCompute(grp));
            },
            ComputeType::MMU => {
                // MATMUL_0PRE_0POST: collect MATMUL and optional COMPUTE configs
                let stream_id = StreamID {
                    id: group_idx as u32,
                    compute_type: ComputeType::MMU,
                };

                let mm1 = node_keys.iter()
                    .find_map(|nid| mmu_map.and_then(|m| m.get(nid)))
                    .map(mmu_cfg_to_config)
                    .and_then(|cfg| match cfg {
                        ReconfigurableAnyConfig::Matmul0Pre0Post(c) => c.mm1.clone(),
                        _ => None,
                    });

                let cu1 = node_keys.iter()
                    .find_map(|nid| comp_map.and_then(|m| m.get(nid).map(compute_cfg_to_cu_config)));

                let grp = Matmul0Pre0Post::build(&mut sim);
                fabric.place(&mut sim, location, grp.recvs.clone(), grp.sends.clone(), grp.id.clone());

                let cfg = ReconfigurableAnyConfig::Matmul0Pre0Post(Matmul0Pre0PostConfig {
                    id: stream_id,
                    targets,
                    mm1,
                    cu1,
                    placement: Some(location),
                    order_index: 0,
                });
                fabric.dispatch(cfg.clone(), true);
                dispatched.push((group.name.clone(), cfg));
                placed_groups.push(PlacedGroup::Matmul0Pre0Post(grp));
            },
            ComputeType::CU => {
                let stream_id = StreamID {
                    id: group_idx as u32,
                    compute_type: ComputeType::CU,
                };

                let compute_configs: Vec<_> = node_keys.iter()
                    .filter_map(|nid| comp_map.and_then(|m| m.get(nid).map(compute_cfg_to_cu_config)))
                    .collect();

                let mu1 = node_keys.iter()
                    .find_map(|nid| meta_map.and_then(|m| m.get(nid).map(meta_cfg_to_mu_config)));

                let grp = ComputeDirect::build(&mut sim);
                fabric.place(&mut sim, location, grp.recvs.clone(), grp.sends.clone(), grp.id.clone());

                let cfg = ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                    id: stream_id,
                    targets,
                    cu1: compute_configs.get(0).cloned(),
                    cu2: compute_configs.get(1).cloned(),
                    mu1,
                    placement: Some(location),
                    order_index: 0,
                });
                fabric.dispatch(cfg.clone(), true);
                dispatched.push((group.name.clone(), cfg));
                placed_groups.push(PlacedGroup::ComputeDirect(grp));
            },
            ComputeType::MU => {
                let stream_id = StreamID {
                    id: group_idx as u32,
                    compute_type: ComputeType::MU,
                };

                let meta_configs: Vec<_> = node_keys.iter()
                    .filter_map(|nid| meta_map.and_then(|m| m.get(nid).map(meta_cfg_to_mu_config)))
                    .collect();

                let grp = MetaChain3::build(&mut sim);
                fabric.place(&mut sim, location, grp.recvs.clone(), grp.sends.clone(), grp.id.clone());

                let cfg = ReconfigurableAnyConfig::MetaChain3(MetaChain3Config {
                    id: stream_id,
                    targets,
                    mu1: meta_configs.get(0).cloned(),
                    mu2: meta_configs.get(1).cloned(),
                    mu3: meta_configs.get(2).cloned(),
                    placement: Some(location),
                    order_index: 0,
                });
                fabric.dispatch(cfg.clone(), true);
                dispatched.push((group.name.clone(), cfg));
                placed_groups.push(PlacedGroup::MetaChain3(grp));
            },
            ComputeType::Stats => panic!("Stats compute type should not appear in group canonical types"),
        }
    }

    // CRITICAL: Start the fabric scheduler to transition from config-load
    // mode to runtime mode, where configs are actually dispatched to modules.
    fabric.start();

    SimulationWithTracer { sim, tracer, groups: placed_groups, dispatched, fabric }
}

/// Determine the canonical ComputeType for a group based on its node types.
fn group_canonical_type(node_types: &[NodeType]) -> ComputeType {
    if node_types.iter().any(|nt| *nt == NodeType::IO) {
        ComputeType::IO
    } else if node_types.iter().any(|nt| *nt == NodeType::PMU) {
        ComputeType::PMU
    } else if node_types.iter().any(|nt| *nt == NodeType::Matmul) {
        ComputeType::MMU
    } else if node_types.iter().any(|nt| *nt == NodeType::ElementWise) {
        ComputeType::CU
    } else {
        ComputeType::MU  // Meta-only
    }
}

/// Build a group's `targets` table: the interconnect route for each of its
/// output lanes.
///
/// A channel earns a slot only if it actually leaves the tile — it is either
/// cross-group, or a same-group **backedge** (producer at or after the consumer
/// in the group's hardware stage order, so the value cannot ride an internal
/// forward lane and must loop back through the mesh). A same-group *forward*
/// edge is an internal pipeline lane between two fused stages; routing it would
/// make the group address packets to itself instead of using its own stages.
///
/// Lanes come from [`port_assignment::assign_ports`], which colors each group's
/// lane-occupancy intervals, so two live values can never share a slot. This
/// mirrors `packed_codegen.rs`'s BSV `targets_slots` construction — the two
/// backends must agree on routing or the Rust sim and Bluesim diverge.
fn build_targets_for_group(
    group_idx: usize,
    all_nodes: &[Box<dyn Node>],
    groups: &[GroupWithType],
    ch_k: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
) -> [Option<GlobalPortID>; NUM_PORTS] {
    let mut targets: [Option<GlobalPortID>; NUM_PORTS] = [None; NUM_PORTS];

    // Consumer of each channel, and each node's position in its group's stage
    // order (the same order `assign_ports` colored against).
    let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (idx, n) in all_nodes.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_consumer.insert(ch, idx);
        }
    }
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    let mut node_to_pos: HashMap<usize, usize> = HashMap::new();
    for (gid, g) in groups.iter().enumerate() {
        let order = port_assignment::canonical_stage_order(all_nodes, &g.node_ids, &g.node_types);
        for (pos, &nid) in order.iter().enumerate() {
            node_to_group.insert(nid, gid);
            node_to_pos.insert(nid, pos);
        }
    }

    for &pidx in &groups[group_idx].node_ids {
        let Some(node) = all_nodes.get(pidx) else { continue };
        for ch in node.get_outputs() {
            // A channel nobody reads is not a route.
            let Some(&cidx) = ch_consumer.get(&ch) else { continue };
            let Some(&dst_group) = node_to_group.get(&cidx) else { continue };

            let leaves_tile = dst_group != group_idx || {
                // Same group: only a backedge escapes to the mesh.
                let ppos = node_to_pos.get(&pidx).copied().unwrap_or(0);
                let cpos = node_to_pos.get(&cidx).copied().unwrap_or(0);
                ppos >= cpos
            };
            if !leaves_tile {
                continue;
            }

            let (Some(&src_port), Some(&(dst_gid, dst_port))) =
                (ch_k.get(&ch), ch_to_dst.get(&ch))
            else {
                continue;
            };
            debug_assert_eq!(dst_gid, dst_group);
            if src_port as usize >= NUM_PORTS {
                continue;
            }

            // `assign_ports` guarantees distinct lanes for simultaneously-live
            // values; a clash means the assignment and this filter disagree
            // about what leaves the tile, which would silently drop an edge.
            assert!(
                targets[src_port as usize].is_none(),
                "group {} output lane {} claimed by two routed edges",
                group_idx,
                src_port
            );

            targets[src_port as usize] = Some(GlobalPortID {
                sid: StreamID {
                    id: dst_group as u32,
                    compute_type: groups[dst_group].compute_type,
                },
                pid: dst_port,
            });
        }
    }

    targets
}

/// Build a simulation from pre-processed graph nodes and groups.
///
/// This function takes already-downtiled, packed, and placed nodes, extracts
/// configurations for each group, and builds a ready-to-run Simulation.
///
/// # Arguments
/// * `all_nodes` - Graph nodes (already downtiled and packed)
/// * `packed_groups` - Packed groups from run_packing (name, node_ids, node_types)
/// * `placement_pos` - Placement result mapping group_idx -> Location
///
/// # Returns
/// A SimulationWithTracer containing both the simulation and its tracer (if enabled).
pub fn build_simulation_from_graph(
    all_nodes: &[Box<dyn Node>],
    packed_groups: &crate::step_perf_parser::PackedGroups,
    placement_pos: &HashMap<usize, Location>,
    trace_path: Option<&str>,
) -> SimulationWithTracer {
    use crate::compiler::passes::config_gen::config::{
        collect_meta_cfg_for_group, collect_io_cfg_for_group, collect_compute_cfg_for_group,
        collect_pmu_cfg_for_group, collect_mmu_cfg_for_group,
    };

    // Convert slice to Vec for compatibility with collect functions
    let all_nodes_vec: Vec<Box<dyn Node>> = all_nodes.iter().map(|n| n.clone_box()).collect();

    // Lane assignment comes from the shared port-assignment pass, exactly as
    // the BSV backend does it (`packed_codegen.rs`). Deriving lanes from each
    // node's own port ordering instead is wrong at group granularity: several
    // fused nodes all number their ports from 0, so unrelated channels collide
    // on one physical lane and stages fight over it.
    let port_assignment =
        port_assignment::assign_ports(&all_nodes_vec, packed_groups, NUM_PORTS as u32);
    let ch_k = port_assignment.ch_to_port;
    let ch_to_dst = port_assignment.ch_to_dst;

    // Per-channel INPUT lane: a cross-group channel's arrival lane is chosen by
    // the consumer group independently of the producer's output lane, so start
    // from `ch_k` and override every consumed channel with its arrival lane.
    // Internal channels are identical in both maps.
    let in_lane: HashMap<ChannelID, u32> = {
        let mut m = ch_k.clone();
        for (ch, &(_, port)) in ch_to_dst.iter() {
            m.insert(*ch, port);
        }
        m
    };

    if std::env::var_os("HWSIM_DUMP_ROUTING").is_some() {
        dump_routing(&all_nodes_vec, packed_groups, &ch_k, &ch_to_dst);
    }

    // Extract configs for each group by analyzing the nodes in that group
    let mut meta_by: Vec<HashMap<usize, MetaCfg>> = Vec::new();
    let mut comp_by: Vec<HashMap<usize, ComputeCfg>> = Vec::new();
    let mut io_by: Vec<HashMap<usize, IOCfg>> = Vec::new();
    let mut pmu_by: Vec<HashMap<usize, PMUCfg>> = Vec::new();
    let mut mmu_by: Vec<HashMap<usize, MMUCfg>> = Vec::new();

    for (group_idx, (_, node_ids, types)) in packed_groups.iter().enumerate() {
        // The global route map describes external connections, not internal lanes.
        // Actual operators need the Scan-PMU's four physical local lanes,
        // exactly as in packed_codegen, including gaps between active stages.
        let local = port_assignment::is_scan(types).then(||
            port_assignment::scan_layout(&all_nodes_vec, node_ids, &[])
                .expect("invalid Scan-PMU layout"));
        let op_out = local.as_ref().map(|l| &l.local_outputs).unwrap_or(&ch_k);
        let op_in = local.as_ref().map(|l| &l.local_inputs).unwrap_or(&in_lane);
        meta_by.push(collect_meta_cfg_for_group(&all_nodes_vec, node_ids, op_out, op_in));
        comp_by.push(collect_compute_cfg_for_group(&all_nodes_vec, node_ids, op_out, op_in));
        io_by.push(collect_io_cfg_for_group(&all_nodes_vec, node_ids, op_out, op_in, &ch_to_dst, group_idx));
        pmu_by.push(collect_pmu_cfg_for_group(&all_nodes_vec, node_ids, op_out, op_in, group_idx));
        mmu_by.push(collect_mmu_cfg_for_group(&all_nodes_vec, node_ids, &ch_k, &ch_to_dst, group_idx));
    }

    // Convert packed_groups to groups with precomputed types
    let groups: Vec<GroupWithType> = packed_groups
        .iter()
        .map(|(name, node_ids, node_types)| GroupWithType {
            name: name.clone(),
            node_ids: node_ids.clone(),
            compute_type: group_canonical_type(node_types),
            node_types: node_types.clone(),
        })
        .collect();

    // Use provided placement
    let placement = placement_pos.clone();

    build_simulation_from_configs(
        &all_nodes_vec,
        meta_by,
        comp_by,
        io_by,
        pmu_by,
        mmu_by,
        &groups,
        placement,
        &ch_k,
        &ch_to_dst,
        trace_path,
    )
}

/// Run a simulation from pre-processed graph nodes and groups without tracing.
///
/// This function builds and runs a simulation from already-downtiled, packed,
/// and placed nodes for the specified number of cycles.
///
/// # Arguments
/// * `all_nodes` - Graph nodes (already downtiled and packed)
/// * `packed_groups` - Packed groups from run_packing
/// * `placement_pos` - Placement mapping from group_idx to Location
/// * `max_cycles` - Maximum number of cycles to simulate
///
/// # Returns
/// A tuple of (total cycles run, simulation statistics).
pub fn simulate_fabric(
    all_nodes: &[Box<dyn Node>],
    packed_groups: &crate::step_perf_parser::PackedGroups,
    placement_pos: &HashMap<usize, Location>,
    max_cycles: u64,
) -> (u64, bsv_runtime::SimStats) {
    simulate_fabric_traced(all_nodes, packed_groups, placement_pos, max_cycles, None)
}

/// `HWSIM_DUMP_ROUTING=1`: print every group's node list and each cross-group
/// edge with the lanes port-assignment picked for it, so a starved consumer can
/// be traced back to the producer lane that was supposed to feed it.
fn dump_routing(
    all_nodes: &[Box<dyn Node>],
    packed_groups: &crate::step_perf_parser::PackedGroups,
    ch_k: &HashMap<ChannelID, u32>,
    ch_to_dst: &HashMap<ChannelID, (usize, u32)>,
) {
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, nids, _)) in packed_groups.iter().enumerate() {
        for &nid in nids {
            node_to_group.insert(nid, gid);
        }
    }
    let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
    for (nid, n) in all_nodes.iter().enumerate() {
        for ch in n.get_inputs() {
            ch_consumer.insert(ch, nid);
        }
    }
    println!("=== routing dump ===");
    for (gid, (name, nids, _)) in packed_groups.iter().enumerate() {
        let short = |n: usize| -> String {
            let d = format!("{:?}", all_nodes[n]);
            let head: String = d.chars().take_while(|c| c.is_alphanumeric() || *c == '_').collect();
            format!("{n}:{head}")
        };
        let kinds: Vec<String> = nids.iter().map(|&n| short(n)).collect();
        println!("g{gid} '{name}' nodes=[{}]", kinds.join(", "));
        for &nid in nids {
            for ch in all_nodes[nid].get_inputs() {
                println!("    in  {:?} to node{} in_lane={:?} routed={:?}", ch, nid, ch_k.get(&ch), ch_to_dst.get(&ch));
            }
            for ch in all_nodes[nid].get_outputs() {
                let consumer = ch_consumer.get(&ch).copied();
                let dst_group = consumer.and_then(|c| node_to_group.get(&c).copied());
                println!(
                    "    out {:?} from node{} src_lane={:?} -> consumer node{:?} (g{:?}) routed={:?}",
                    ch,
                    nid,
                    ch_k.get(&ch),
                    consumer,
                    dst_group,
                    ch_to_dst.get(&ch),
                );
            }
        }
    }
}

/// On a stall, report the group-level dependency frontier: the stalled groups
/// whose producers have *all* finished. Those are where the chain actually
/// broke -- everything downstream of them is just starved as a consequence, so
/// listing all 21 stalled groups hides the two that matter.
fn print_stall_frontier(
    all_nodes: &[Box<dyn Node>],
    packed_groups: &crate::step_perf_parser::PackedGroups,
    groups: &[PlacedGroup],
) {
    let mut node_to_group: HashMap<usize, usize> = HashMap::new();
    for (gid, (_, nids, _)) in packed_groups.iter().enumerate() {
        for &nid in nids {
            node_to_group.insert(nid, gid);
        }
    }
    let mut ch_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
    for (nid, n) in all_nodes.iter().enumerate() {
        for ch in n.get_outputs() {
            ch_producer.insert(ch, nid);
        }
    }

    // gid -> producers (upstream group ids), ignoring self-edges.
    let mut upstream: Vec<Vec<usize>> = vec![Vec::new(); packed_groups.len()];
    for (nid, n) in all_nodes.iter().enumerate() {
        let Some(&cg) = node_to_group.get(&nid) else { continue };
        for ch in n.get_inputs() {
            let Some(&pnid) = ch_producer.get(&ch) else {
                println!("  g{cg}: input channel {ch:?} has NO producer node");
                continue;
            };
            let Some(&pg) = node_to_group.get(&pnid) else {
                println!("  g{cg}: producer node {pnid} is in NO group");
                continue;
            };
            if pg != cg && !upstream[cg].contains(&pg) {
                upstream[cg].push(pg);
            }
        }
    }

    let done: Vec<bool> = groups.iter().map(|g| g.is_done()).collect();
    println!("  --- stall frontier (stalled groups whose producers all finished) ---");
    for gid in 0..packed_groups.len() {
        if done.get(gid).copied().unwrap_or(true) {
            continue;
        }
        let ups = &upstream[gid];
        let blocked: Vec<String> = ups
            .iter()
            .filter(|&&u| !done.get(u).copied().unwrap_or(true))
            .map(|u| format!("g{u}"))
            .collect();
        if blocked.is_empty() {
            println!(
                "  FRONTIER g{gid} '{}' nodes={:?} upstream={:?} (all upstream done)",
                packed_groups[gid].0, packed_groups[gid].1, ups
            );
        }
    }
}

pub fn simulate_fabric_traced(
    all_nodes: &[Box<dyn Node>],
    packed_groups: &crate::step_perf_parser::PackedGroups,
    placement_pos: &HashMap<usize, Location>,
    max_cycles: u64,
    trace_path: Option<&str>,
) -> (u64, bsv_runtime::SimStats) {
    // `groups` is bound, not dropped: releasing the group handles here would
    // make every group ignore its config (see `PlacedGroup`).
    let SimulationWithTracer { mut sim, tracer, groups, dispatched, fabric } =
        build_simulation_from_graph(all_nodes, packed_groups, placement_pos, trace_path);

    // Run up to `max_cycles`, stopping as soon as every group has pushed its
    // stream's end token through. Returning `max_cycles` unconditionally (as
    // this used to) hides the difference between a design that finished in
    // 1.5k cycles and one that died after 40 -- both "ran" 20,000 cycles.
    const POLL: u64 = 250;
    let mut cycles_run = 0u64;
    while cycles_run < max_cycles {
        let chunk = POLL.min(max_cycles - cycles_run);
        sim.run(chunk);
        cycles_run += chunk;
        if groups.iter().all(|g| g.is_done()) {
            break;
        }
    }
    let completed = groups.iter().all(|g| g.is_done());
    let done_count = groups.iter().filter(|g| g.is_done()).count();
    println!(
        "Simulation {} after {} cycles ({}/{} groups drained)",
        if completed { "COMPLETED" } else { "hit the cycle budget" },
        cycles_run,
        done_count,
        groups.len()
    );
    if !completed {
        let stalled: Vec<String> = groups
            .iter()
            .enumerate()
            .filter(|(_, g)| !g.is_done())
            .map(|(i, g)| {
                let kind = match g {
                    PlacedGroup::Io3Meta(_) => "IO",
                    PlacedGroup::Io3MetaPmu(_) => "IO",
                    PlacedGroup::Pmu3MetaCompute(_) => "PMU",
                    PlacedGroup::Matmul0Pre0Post(_) => "MMU",
                    PlacedGroup::ComputeDirect(_) => "CU",
                    PlacedGroup::MetaChain3(_) => "MU",
                };
                let loc = placement_pos.get(&i);
                format!("g{i}({kind} at {loc:?})")
            })
            .collect();
        println!("  stalled groups: {}", stalled.join(", "));
        print!("{}", fabric.mesh.dump_stuck());
        for (i, g) in groups.iter().enumerate() {
            let occ: Vec<String> = g
                .recvs()
                .iter()
                .enumerate()
                .filter(|(_, f)| f.len() > 0)
                .map(|(p, f)| format!("p{}={}/{}", p, f.len(), f.capacity()))
                .collect();
            if !occ.is_empty() {
                println!("  g{} recvs backlog: {}", i, occ.join(" "));
            }
            if let PlacedGroup::Pmu3MetaCompute(p) = g {
                if !g.is_done() {
                    let stages: Vec<String> = p
                        .layers
                        .iter()
                        .enumerate()
                        .map(|(s, layer)| {
                            let per: Vec<String> = layer
                                .iter()
                                .enumerate()
                                .filter(|(_, f)| f.len() > 0)
                                .map(|(l, f)| format!("l{}={}/{}", l, f.len(), f.capacity()))
                                .collect();
                            format!("s{}[{}]", s, per.join(","))
                        })
                        .collect();
                    let snd: Vec<String> = p
                        .sends
                        .iter()
                        .enumerate()
                        .filter(|(_, f)| f.len() > 0)
                        .map(|(l, f)| format!("l{}={}/{}", l, f.len(), f.capacity()))
                        .collect();
                    println!("  g{} stages: {} sends[{}]", i, stages.join(" "), snd.join(","));
                }
            }
        }
        print_stall_frontier(all_nodes, packed_groups, &groups);
    }

    // Write elasticy trace log if tracing is enabled
    if let (Some(trace_path_str), Some(elasticy_tracer)) = (trace_path, tracer.as_ref()) {
        // First, try to use the env var HWSIM_ELASTICY_DAG_FILE if set
        let dag_path = std::env::var("HWSIM_ELASTICY_DAG_FILE")
            .unwrap_or_else(|_| {
                // Otherwise, derive DAG path from trace path (replace _trace.json(l) with _dag.json)
                if trace_path_str.ends_with("_trace.jsonl") {
                    trace_path_str.replace("_trace.jsonl", "_dag.json")
                } else if trace_path_str.ends_with("_trace.json") {
                    trace_path_str.replace("_trace.json", "_dag.json")
                } else {
                    format!("{}_dag.json", trace_path_str)
                }
            });

        // Actually emit the files. Previously this block only printed the paths
        // it *would* have written, so no trace ever landed on disk despite the
        // log claiming otherwise.
        let instructions: Vec<(&str, bool, ReconfigurableAnyConfig)> = dispatched
            .iter()
            .map(|(name, cfg)| (name.as_str(), true, cfg.clone()))
            .collect();
        let dag = crate::compiler::elasticy::viz::build_dag_manifest(&instructions);
        match crate::compiler::elasticy::trace::write_log(&dag_path, &dag, elasticy_tracer) {
            Ok(()) => println!(
                "[elasticy-trace] wrote {} ({} injections, {} deliveries)",
                dag_path,
                elasticy_tracer.injections().len(),
                elasticy_tracer.deliveries().len()
            ),
            Err(e) => eprintln!("[elasticy-trace] failed to write {}: {}", dag_path, e),
        }
    }

    // Get and return simulation statistics
    let stats = sim.get_stats();
    (cycles_run, stats)
}


#[cfg(test)]
mod builder_tests {
    use super::*;
    use crate::compiler::graph::nodes;
    use crate::compiler::graph::tile::SymTileDim;
    use crate::compiler::scalar::Scalar;
    use crate::step_perf_parser::PackedGroups;

    /// Run the real port-assignment pass over `groups` and hand the result to
    /// the production `build_targets_for_group`, so these tests exercise the
    /// same routing table the simulator is built from.
    fn targets_for_group_under_test(
        all_nodes: &[Box<dyn Node>],
        groups: &PackedGroups,
        group_idx: usize,
    ) -> [Option<GlobalPortID>; NUM_PORTS] {
        let pa = crate::compiler::passes::port_assignment::assign_ports(
            all_nodes,
            groups,
            NUM_PORTS as u32,
        );
        let typed: Vec<GroupWithType> = groups
            .iter()
            .map(|(name, node_ids, node_types)| GroupWithType {
                name: name.clone(),
                node_ids: node_ids.clone(),
                compute_type: group_canonical_type(node_types),
                node_types: node_types.clone(),
            })
            .collect();
        build_targets_for_group(group_idx, all_nodes, &typed, &pa.ch_to_port, &pa.ch_to_dst)
    }

    /// A minimal but realistic two-group design: an `AddressReader` (IO tile)
    /// streaming into a `Rotate` (meta tile). Node *indices* are 0 and 1, but
    /// `Node::get_id()` returns values from a global counter, so this exercises
    /// the index-vs-id distinction the config lookups depend on.
    fn two_group_design() -> (Vec<Box<dyn Node>>, PackedGroups) {
        let ch_a = dam::channel::ChannelID::new();
        let ch_b = dam::channel::ChannelID::new();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        let reader = nodes::AddressReader::new_with_tile_size(
            ch_a,
            0,
            tile.clone(),
            vec![SymTileDim::Static(2), SymTileDim::Static(4)],
            vec![SymTileDim::Static(4), SymTileDim::Static(1)],
            vec![SymTileDim::Static(2), SymTileDim::Static(4)],
            false,
            Scalar::default(),
        );
        let sink = nodes::Rotate::new_with_tile_size(ch_a, vec![ch_b], None, tile);

        let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(reader), Box::new(sink)];
        let groups: PackedGroups = vec![
            (
                "IO_3META".to_string(),
                vec![0],
                vec![NodeType::IO, NodeType::Meta, NodeType::Meta, NodeType::Meta],
            ),
            (
                "COMPUTE_DIRECT".to_string(),
                vec![1],
                vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta],
            ),
        ];
        (all_nodes, groups)
    }

    /// The whole point of the compiled path: a design with a data source must
    /// actually put data on the mesh. Placements are deliberately outside the
    /// compile-time `params.rs` scheduler grids (IO is 2x1, CU/MMU 4x4), which
    /// is what the CGRA placer produces for the real 9x10 fabric.
    #[test]
    fn compiled_design_injects_data_onto_the_mesh() {
        let (all_nodes, groups) = two_group_design();
        let mut placement = HashMap::new();
        placement.insert(0, Location { x: 8, y: 6 });
        placement.insert(1, Location { x: 7, y: 6 });

        let SimulationWithTracer { mut sim, tracer, groups: _groups, .. } =
            build_simulation_from_graph(&all_nodes, &groups, &placement, Some("unused"));
        sim.run(2000);

        let tracer = tracer.expect("tracing requested via trace_path");
        assert!(
            !tracer.injections().is_empty(),
            "the IO group should have injected data onto the mesh, but nothing was injected"
        );

        // Config fragments alone prove nothing -- the groups were configured but
        // idle in every failure mode this test guards against. Require real
        // payload to arrive at the consumer group.
        let data_to_sink = tracer
            .deliveries()
            .iter()
            .filter(|e| {
                e.dst_group == 1
                    && !matches!(
                        e.msg.body,
                        crate::compiler::elasticy::types::ChannelMessageBody::ConfigFragment { .. }
                    )
            })
            .count();
        assert!(
            data_to_sink > 0,
            "the consumer group received only config traffic; no data reached it"
        );
    }

    /// A forward edge between two nodes in the *same* group is an internal
    /// pipeline lane, not an interconnect route. It must never appear in the
    /// group's `targets` table -- doing so makes the group address packets to
    /// itself instead of using its own stages.
    #[test]
    fn intra_group_forward_edges_are_not_routed_through_the_mesh() {
        let ch_a = dam::channel::ChannelID::new();
        let ch_b = dam::channel::ChannelID::new();
        let ch_c = dam::channel::ChannelID::new();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        // Two nodes fused into ONE group: reader -> rotate, plus a cross-group
        // edge out to group 1.
        let reader = nodes::AddressReader::new_with_tile_size(
            ch_a,
            0,
            tile.clone(),
            vec![SymTileDim::Static(2), SymTileDim::Static(4)],
            vec![SymTileDim::Static(4), SymTileDim::Static(1)],
            vec![SymTileDim::Static(2), SymTileDim::Static(4)],
            false,
            Scalar::default(),
        );
        let fused = nodes::Rotate::new_with_tile_size(ch_a, vec![ch_b], None, tile.clone());
        let consumer = nodes::Rotate::new_with_tile_size(ch_b, vec![ch_c], None, tile);

        let all_nodes: Vec<Box<dyn Node>> =
            vec![Box::new(reader), Box::new(fused), Box::new(consumer)];
        let groups: PackedGroups = vec![
            (
                "IO_3META".to_string(),
                vec![0, 1],
                vec![NodeType::IO, NodeType::Meta, NodeType::Meta, NodeType::Meta],
            ),
            (
                "COMPUTE_DIRECT".to_string(),
                vec![2],
                vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta],
            ),
        ];

        let mut placement = HashMap::new();
        placement.insert(0, Location { x: 8, y: 6 });
        placement.insert(1, Location { x: 7, y: 6 });

        let targets = targets_for_group_under_test(&all_nodes, &groups, 0);
        for (lane, t) in targets.iter().enumerate() {
            if let Some(gid) = t {
                assert_ne!(
                    gid.sid.id, 0,
                    "group 0 lane {} targets itself; ch_a is an internal edge \
                     between fused nodes and must not be routed over the mesh",
                    lane
                );
            }
        }
    }

    /// Every cross-group output edge needs its own lane in `targets`. Two edges
    /// landing on one slot means one of them is silently dropped (and which one
    /// depends on HashMap iteration order).
    #[test]
    fn every_cross_group_output_edge_gets_a_distinct_target_lane() {
        let src = dam::channel::ChannelID::new();
        let ch_a = dam::channel::ChannelID::new();
        let ch_b = dam::channel::ChannelID::new();
        let out_a = dam::channel::ChannelID::new();
        let out_b = dam::channel::ChannelID::new();
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        // One producer fanning out to two consumers in two different groups.
        let producer = nodes::Rotate::new_with_tile_size(src, vec![ch_a, ch_b], None, tile.clone());
        let cons_a = nodes::Rotate::new_with_tile_size(ch_a, vec![out_a], None, tile.clone());
        let cons_b = nodes::Rotate::new_with_tile_size(ch_b, vec![out_b], None, tile);

        let all_nodes: Vec<Box<dyn Node>> =
            vec![Box::new(producer), Box::new(cons_a), Box::new(cons_b)];
        let mk = |ids: Vec<usize>| {
            (
                "COMPUTE_DIRECT".to_string(),
                ids,
                vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta],
            )
        };
        let groups: PackedGroups = vec![mk(vec![0]), mk(vec![1]), mk(vec![2])];

        let targets = targets_for_group_under_test(&all_nodes, &groups, 0);
        let filled: Vec<_> = targets.iter().flatten().collect();
        assert_eq!(
            filled.len(),
            2,
            "producer fans out to groups 1 and 2, so two target lanes must be \
             filled, got {:?}",
            targets
        );
    }
}
