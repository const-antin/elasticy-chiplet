//! Pre-packing **decoupled** DAM simulation over [`crate::compiler::df`] message types.
//!
//! Runs on the same graph shape as packing (after downtiler + tree passes), **without**
//! [`crate::compiler::passes::config_gen::bsv`] / fabric synthesis. Intended as a fast sanity check
//! that the streaming graph can be scheduled in DAM before expensive backend steps.
//!
//! ## Environment hooks
//! - `HWSIM_PREPACK_DF_SIM_RUN=1` (or any non-empty truthy string except `0`/`false`) — after attach,
//!   run `initialize` + `run`. **Default in `run_phased_hwsim_df_sim` is attach-only** (no run):
//!   placeholder tile/`Ref` semantics usually do **not** drive the graph to completion, so `run`
//!   can block indefinitely until every DAM context returns.
//! - `HWSIM_DF_GRAPH_JSON=<path>` — write a DAG description (DAM `dam_ch` ids) for `tools/visualize_df_sim.py` at the repo root.
//!   Each `Map` node includes `map_ops` (IR `func.operations` labels, e.g. `MatmulT`, `Mul`) for roofline FLOP accounting.
//!   For `AddressReaderRef`, each DF JSON node includes `ir_out_shape_tiled` vs `df_sim_out_shape_tiled` (leading `1` prepended for DAM).
//!   **DOT exports of the streaming graph are IR-only**; they do not show DAM-only shape tweaks from attach.
//! - `HWSIM_DF_TRACE` / `HWSIM_DF_TRACE_FILE` — see [`crate::compiler::df::operators::trace`].
//! - `HWSIM_PREPACK_DF_SIM_CUT_AFTER_FLATTEN_IDS` — comma-separated IR `Flatten` [`Node::get_id`] values:
//!   for each, splice a graph [`Printer`] on a fresh output edge and delete all nodes downstream of
//!   the old output (see [`cut_graph_after_flattens_with_printers`]). Non-empty env overrides the
//!   optional slice passed into the phased df-sim harness (`run_phased_hwsim_df_sim`).
//!
//! ## Limitations (v1)
//! - **Tile payload**: [`crate::compiler::df::data::Tile`] carries 256 bits (`data` low, `upper` high), enough for one BF16 row. **Linear address
//!   readers** optionally load `{file_path_id}.hex` (one hex word per line) when `file_path_id != 0`.
//!   Paths are resolved under [`PrepackDfSimConfig::reader_hex_base_dir`] when set; otherwise relative to the process cwd.
//!   **Partition** uses **multi-hot** masks in `Tile.data` (each set bit selects an output).
//!   **Reassemble** expects a **one-hot** selector (`Tile.data`).
//!   Other ops often still use zero payloads where modeled as stubs ([`UnaryMap`], etc.).
//! - **Subset of ops**: unlisted node types become [`crate::compiler::df::operators::Passthrough`] only when they are **single-input single-output**; otherwise attach fails with [`PrepackDfSimError::UnsupportedTopology`]. IR `Parallelize` attaches to DAM `Parallelize`; IR `Deparallelize` attaches to DAM `Serialize` (lockstep per-row merge, matching `parallelize_then_serialize` in `parallelize.rs` tests). STeP-level `StepParallelize`/`StepDeparallelize` attach to their own dedicated DAM ops (`StepParallelize`/`StepDeparallelize`), which hold/lock onto one lane at a time based on `st >= rank` instead of Parallelize's odometer or Serialize's lockstep rows.
//! - **`Map`**: `TOPK_MULTIHOT` executes BF16 row selection numerically; other unary maps use [`UnaryMap`]; two inputs use a stub [`BinaryMap`] (first tile only).
//! - **`Accum`** (single input stream): [`crate::compiler::df::operators::Accum`] with the same placeholder merge as other pre-pack stubs on empty [`Tile`] payloads.
//! - **`Flatten`**: each [`crate::compiler::df::operators::Flatten`] handles one stop-rank; if `ranks.len() > 1`, prepack wires a **chain** of DF flattens in **IR list order** (deduped), with synthetic graph edges between stages. The DF graph JSON uses the IR node id for the **first** stage and fresh synthetic ids for later stages so each stage shows as its own node in `tools/visualize_df_sim.py`.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::todo;

use serde_json::json;

use dam::{
    channel::{ChannelID, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
    structures::ContextInfo,
};

use crate::compiler::graph::nodes::{RetileConfig, FlatmapCounter as GraphFlatmapCounter};
use crate::compiler::df::operators::FlatmapCounter as DfFlatmapCounter;
use crate::compiler::{
    graph::{
        function::{Operation, BaseOp, Value, ValueType},
        nodes::{
            Accum as GraphAccum, AccumLogicalTile, AccumRetile as GraphAccumRetile,
            LogicalTileAccumRetile as GraphLogicalTileAccumRetile, AddressReader,
            AddressReaderRef, AddressWriter,
            Broadcast as GraphBroadcast,
            Bufferize, Counter as GraphCounter, Counter2D as GraphCounter2D, Deparallelize as IrDeparallelize, EagerMerge as GraphEagerMerge,
            ExpandRef as GraphExpandRef, Filter as GraphFilter, FilterLastTile, Flatten, Map, MatmulT, Node,
            ParallelSync as GraphParallelSync, Parallelize as IrParallelize,
            StepParallelize as GraphStepParallelize,
            StepDeparallelize as GraphStepDeparallelize,
            Partition as GraphPartition, Printer, Promote,
            InlineOuterEnd as GraphInlineOuterEnd, PromoteOuter as GraphPromoteOuter,
            RandomAddressReader, RandomAddressWriter, Repeat, RepeatRef,
            RepeatStatic as GraphRepeatStatic, Reassemble as GraphReassemble, Rotate,
            IndexedRangeReader as GraphIndexedRangeReader, IndexedRangeWriter as GraphIndexedRangeWriter,
            RowWiseAppend as GraphRowWiseAppend, ColWiseAppend as GraphColWiseAppend,
            SelectGen, TiledReshape, TiledRetileStreamify, Reshape,
            Literal as GraphLiteral,
            Select as GraphSelect, TakeLast as GraphTakeLast,
        },
        tile::SymTileDim,
    },
    df::{
        data::{Message, TaggedTile, Tile},
        BufferNode,
        operators::{
            helpers::enqueue_now,
            trace::dam_channel_index,
            Accum as DfAccum,
            AccumLogicalTile as DfAccumLogicalTile,
            AccumRetile as DfAccumRetile,
            LogicalTileAccumRetile as DfLogicalTileAccumRetile,
            BinaryMap as DfBinaryMap,
            Broadcast as DfBroadcast,
            Counter as DfCounter,
            Counter2D as DfCounter2D,
            EagerMerge as DfEagerMerge,
            ExpandRef as DfExpandRef,
            FilterLastTile as DfFilterLastTile,
            Filter as DfFilter,
            scan_tuple_predicate,
            Flatten as DfFlatten,
            IndexedRangeReader as DfIndexedRangeReader,
            IndexedRangeWriter as DfIndexedRangeWriter,
            ParallelSync as DfParallelSync,
            Parallelize as DfParallelize,
            Partition as DfPartition,
            Passthrough,
            Printer as DfPrinter,
            Promote as DfPromote,
            InlineOuterEnd as DfInlineOuterEnd,
            PromoteOuter as DfPromoteOuter,
            RepeatRef as DfRepeatRef,
            RepeatStatic as DfRepeatStatic,
            Reassemble as DfReassemble,
            DynamicAddressReader, LinearAddressReader, RandomAddressReaderSim,
            Select as DfSelect,
            TakeLast as DfTakeLast,
            UnaryMap, ScalarUnaryOp,
            Rotate as DfRotate,
            RowWiseAppend as DfRowWiseAppend,
            ColWiseAppend as DfColWiseAppend,
            Serialize as DfSerialize,
            StepDeparallelize as DfStepDeparallelize,
            StepParallelize as DfStepParallelize,
            TiledReshape as DfTiledReshape,
            TiledRetileStreamify as DfTiledRetileStreamify,
            Reshape as DfReshape,
        },
    },
};

use super::prepack_reader_plan::{validate_reader_shape, ReaderPlanError};

/// `Tile.data` for [`SyntheticTileBurst`] on an orphan edge: plain zeros are invalid on
/// **Partition** / **Reassemble** selector ports (see `one_hot_routing` / DF operators).
fn synthetic_tile_data_for_orphan_input(edge: ChannelID, nodes: &[Box<dyn Node>]) -> u128 {
    for n in nodes {
        if let Some(s) = n.as_any().downcast_ref::<crate::compiler::graph::nodes::Shuffle>() {
            if s.index == edge { return 1; }
        }
        if let Some(p) = n.as_any().downcast_ref::<GraphPartition>() {
            if p.sel == edge {
                let g = p.min_sel_idx.min(127);
                return 1u128 << g;
            }
        }
        if let Some(r) = n.as_any().downcast_ref::<GraphReassemble>() {
            if r.sel == edge {
                let global_bit = if r.partition_indices.len() == r.inputs.len()
                    && !r.partition_indices.is_empty()
                {
                    r.partition_indices[0]
                } else {
                    r.idx_lo
                };
                let g = global_bit.min(127);
                return 1u128 << g;
            }
        }
    }
    0u128
}

/// `logical_tile_size` for [`DfParallelize`] from a node's `logical_tile_size` field (used by
/// [`IrParallelize`]'s odometer; [`GraphStepParallelize`] attaches to
/// [`DfStepParallelize`](crate::compiler::df::operators::StepParallelize) instead, which does
/// not use `logical_tile_size`).
fn parallelize_logical_tile_size(
    logical_tile_size: &Option<[SymTileDim; 2]>,
    reader_dynamic_extent: usize,
) -> (usize, usize) {
    let dim_extent = |d: &SymTileDim| -> usize {
        match d {
            SymTileDim::Static(0) => 1,
            SymTileDim::Static(n) => (*n as usize),
            SymTileDim::Dynamic(_) => reader_dynamic_extent,
        }
    };
    if let Some(lt) = logical_tile_size {
        (dim_extent(&lt[0]), dim_extent(&lt[1]))
    } else {
        panic!("Could not find logical tile size for Parallelize node");
    }
}

fn tiled_reshape_dim_u8(dim: SymTileDim, what: &'static str) -> u8 {
    match dim {
        SymTileDim::Static(v) => u8::try_from(v).unwrap_or_else(|_| {
            panic!("TiledReshape {what}: dimension {v} does not fit in u8")
        }),
        SymTileDim::Dynamic(_) => {
            panic!("TiledReshape {what}: dynamic extent unsupported in df sim")
        }
    }
}

fn tiled_reshape_pad_tile(elem: Option<crate::compiler::scalar::Scalar>) -> Tile {
    use crate::compiler::scalar::Scalar;
    let data = match elem {
        Some(Scalar::I32(v)) => v as u128,
        Some(Scalar::U32(v)) => v as u128,
        Some(Scalar::U64(v)) => v as u128,
        Some(Scalar::FP32(f)) => f.to_bits() as u128,
        None => 0u128,
    };
    Tile { data , ..Default::default() }
}

/// When `Some(dir)`, linear readers look for `{dir}/{file_path_id}.hex` instead of `{file_path_id}.hex` from cwd.
///
/// If that file is missing, returns [`None`] so [`crate::compiler::df::operators::LinearAddressReader`]
/// emits zero payloads (pre-pack dfsim placeholder mode). Real runs should place sidecars next to the `.pb`.
fn resolve_reader_hex_path(base_dir: &Option<PathBuf>, file_path_id: usize) -> Option<PathBuf> {
    let name = format!("{}.hex", file_path_id);
    let path = match base_dir {
        Some(dir) => dir.join(&name),
        None => PathBuf::from(name),
    };
    if path.is_file() {
        Some(path)
    } else {
        None
    }
}

/// Configuration for [`attach_prepack_df_simulation`].
#[derive(Clone, Debug)]
pub struct PrepackDfSimConfig {
    /// Directory containing sidecar `{file_path_id}.hex` files for graph `AddressReader` / `SelectGen`.
    /// Should be the protobuf’s parent folder (e.g. `examples/.../` next to `graph.pb`).
    pub reader_hex_base_dir: Option<PathBuf>,
    /// Bounded channel depth between DF contexts.
    pub channel_capacity: usize,
    /// Reserved for future synthetic token sources (e.g. bootstrapping an orphan trigger edge).
    pub fallback_tile_count: usize,
    /// Extent used for [`crate::compiler::graph::tile::SymTileDim::Dynamic`] axes when planning reader streams.
    pub reader_dynamic_extent: usize,
    /// Upper bound on linear reader burst length (product of static/dynamic extents); attach fails above this.
    pub max_reader_tiles: usize,
    /// Labels for [`Printer`] / orphan drains keyed by the **graph** edge id consumed by the printer.
    pub df_printer_edge_labels: HashMap<ChannelID, String>,
    /// Physical tile size used during downtiling; emitted into `HWSIM_DF_GRAPH_JSON` for downstream analysis.
    pub physical_tile_size: Option<usize>,
}

impl Default for PrepackDfSimConfig {
    fn default() -> Self {
        Self {
            reader_hex_base_dir: None,
            channel_capacity: 4096,
            fallback_tile_count: 4,
            reader_dynamic_extent: 8,
            max_reader_tiles: 16 * 1024 * 1024,
            df_printer_edge_labels: HashMap::new(),
            physical_tile_size: None,
        }
    }
}

/// See module docs (`HWSIM_PREPACK_DF_SIM_CUT_AFTER_FLATTEN_IDS`).
pub fn cut_graph_after_flattens_with_printers(
    mut nodes: Vec<Box<dyn crate::compiler::graph::nodes::Node>>,
    flatten_ids: &[usize],
) -> (
    Vec<Box<dyn crate::compiler::graph::nodes::Node>>,
    HashMap<ChannelID, String>,
) {
    let id_set: HashSet<usize> = flatten_ids.iter().copied().collect();
    let mut splices: Vec<(usize, ChannelID)> = Vec::new();
    for (i, n) in nodes.iter().enumerate() {
        if let Some(f) = n.as_any().downcast_ref::<Flatten>() {
            if id_set.contains(&f.id) {
                splices.push((i, f.output));
            }
        }
    }
    if splices.is_empty() && !flatten_ids.is_empty() {
        panic!(
            "cut_graph_after_flattens_with_printers: no Flatten matched ids {:?}",
            flatten_ids
        );
    }
    if splices.len() != flatten_ids.len() {
        eprintln!(
            "cut_graph_after_flattens_with_printers: requested {} id(s), matched {} Flatten node(s) for {:?}",
            flatten_ids.len(),
            splices.len(),
            flatten_ids
        );
    }

    let mut labels: HashMap<ChannelID, String> = HashMap::new();
    let mut old_outputs: Vec<ChannelID> = Vec::new();
    for (idx, old_out) in splices {
        let new_out = ChannelID::new();
        let f = nodes[idx]
            .as_any_mut()
            .downcast_mut::<Flatten>()
            .expect("splice index must be Flatten");
        f.output = new_out;
        old_outputs.push(old_out);
        labels.insert(
            new_out,
            format!("Printer after Flatten id {}", f.id),
        );
        nodes.push(Box::new(Printer::new(new_out)));
    }

    let cmap = edge_to_consumer_indices(&nodes);
    let remove = downstream_indices_from_edges(&nodes, &old_outputs, &cmap);
    let out: Vec<Box<dyn crate::compiler::graph::nodes::Node>> = nodes
        .into_iter()
        .enumerate()
        .filter_map(|(i, n)| if remove.contains(&i) { None } else { Some(n) })
        .collect();
    (out, labels)
}

fn edge_to_consumer_indices(nodes: &[Box<dyn crate::compiler::graph::nodes::Node>]) -> HashMap<ChannelID, Vec<usize>> {
    let mut m: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for e in n.get_inputs() {
            m.entry(e).or_default().push(i);
        }
    }
    m
}

fn downstream_indices_from_edges(
    nodes: &[Box<dyn crate::compiler::graph::nodes::Node>],
    start_edges: &[ChannelID],
    cmap: &HashMap<ChannelID, Vec<usize>>,
) -> HashSet<usize> {
    let mut remove: HashSet<usize> = HashSet::new();
    let mut stack: Vec<usize> = Vec::new();
    for e in start_edges {
        if let Some(idxs) = cmap.get(e) {
            stack.extend_from_slice(idxs.as_slice());
        }
    }
    while let Some(i) = stack.pop() {
        if !remove.insert(i) {
            continue;
        }
        for o in nodes[i].get_outputs() {
            if let Some(idxs) = cmap.get(&o) {
                stack.extend_from_slice(idxs.as_slice());
            }
        }
    }
    remove
}

#[derive(Debug, Clone)]
pub enum PrepackDfSimError {
    FanIn {
        edge: ChannelID,
        producers: usize,
    },
    UnsupportedTopology {
        node_type: &'static str,
        node_id: usize,
        inputs: usize,
        outputs: usize,
    },
    /// Catch-all when arity is not handled; includes Rust type for debugging.
    UnknownOperator {
        node_id: usize,
        inputs: usize,
        outputs: usize,
        kind: &'static str,
    },
    MapArity(usize),
    /// `take_send` / `take_recv` found an end already consumed, or the edge was missing from the slot map.
    ChannelHalfMissing {
        edge: ChannelID,
        half: &'static str,
    },
    /// After wiring, an edge still had a channel end not consumed (incomplete graph for this pass).
    DanglingChannel {
        edge: ChannelID,
        /// Graph nodes that list this edge on an input or output port (debug).
        port_refs: String,
    },
    ReaderTilePlan {
        operator: &'static str,
        node_id: usize,
        err: ReaderPlanError,
    },
}

impl std::fmt::Display for PrepackDfSimError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PrepackDfSimError::FanIn { edge, producers } => {
                write!(f, "fan-in on {:?}: {} producers", edge, producers)
            }
            PrepackDfSimError::UnsupportedTopology {
                node_type,
                node_id,
                inputs,
                outputs,
            } => write!(
                f,
                "unsupported topology for {} node id {} ({} in, {} out)",
                node_type, node_id, inputs, outputs
            ),
            PrepackDfSimError::UnknownOperator {
                node_id,
                inputs,
                outputs,
                kind,
            } => write!(
                f,
                "unsupported operator {} node id {} ({} in, {} out)",
                kind, node_id, inputs, outputs
            ),
            PrepackDfSimError::MapArity(n) => write!(f, "Map with {} inputs (only 1 supported)", n),
            PrepackDfSimError::ChannelHalfMissing { edge, half } => {
                write!(f, "channel {:?}: {} end missing or already taken", edge, half)
            }
            PrepackDfSimError::DanglingChannel { edge, port_refs } => {
                write!(f, "dangling channel ends on {:?}\n{}", edge, port_refs)
            }
            PrepackDfSimError::ReaderTilePlan {
                operator,
                node_id,
                err,
            } => write!(
                f,
                "reader tile plan for {} node id {}: {}",
                operator, node_id, err
            ),
        }
    }
}

impl std::error::Error for PrepackDfSimError {}

fn multihot_to_u64(t: Tile) -> Tile {
    assert!(t.data.count_ones()+t.upper.count_ones() <= 1, "Scalar routing conversion requires a one-hot mask");
    Tile { data: if t.data != 0 {t.data.trailing_zeros() as u128} else if t.upper != 0 {128+t.upper.trailing_zeros() as u128} else {0} , ..Default::default() }
}
fn u64_to_multihot(t: Tile) -> Tile {
    let mut mask=Tile::default(); if t.data<256 {mask.select(t.data as usize);} mask
}

fn scalar_routing_map(m: &Map) -> bool {
    m.tile_size == Some([SymTileDim::Static(1), SymTileDim::Static(1)])
        && m.func.operations.len() == 1
}

fn scalar_unary_op(m: &Map) -> Option<ScalarUnaryOp> {
    if !scalar_routing_map(m) { return None; }
    match &m.func.operations[0].0 {
        Operation::ToConstInt(BaseOp::Constant(Value::UInt(value))) => Some(ScalarUnaryOp::ToConst(*value as u64)),
        Operation::Mul(BaseOp::Variable(0, ValueType::UInt), BaseOp::Constant(Value::UInt(value))) => Some(ScalarUnaryOp::MulConstant(*value as u64)),
        _ => None,
    }
}

fn scalar_add_u64(a: Tile, b: Tile) -> Tile {
    Tile { data: (a.data as u64).wrapping_add(b.data as u64) as u128 , ..Default::default() }
}

fn scalar_binary_add(m: &Map) -> bool {
    scalar_routing_map(m) && matches!(&m.func.operations[0].0,
        Operation::Add(BaseOp::Variable(0, ValueType::UInt), BaseOp::Variable(1, ValueType::UInt)))
}

fn identity_tile(t: Tile) -> Tile {
    t
}

/// Stub for dynamic [`Repeat`] / 2-input [`Map`]: advance both streams, pass first tile.
fn binary_stub_first_tile(a: Tile, _b: Tile) -> Tile {
    a
}

/// Stable label for each [`Operation`] variant (serialized as `map_ops` on DF `Map` nodes).
fn operation_label(op: &Operation) -> &'static str {
    match op {
        Operation::Add(_, _) => "Add",
        Operation::Sub(_, _) => "Sub",
        Operation::Mul(_, _) => "Mul",
        Operation::Div(_, _) => "Div",
        Operation::Max(_, _) => "Max",
        Operation::Min(_, _) => "Min",
        Operation::Lt(_, _) => "Lt",
        Operation::Leq(_, _) => "Leq",
        Operation::Negate(_) => "Negate",
        Operation::ScaleAdd(_, _, _) => "ScaleAdd",
        Operation::Exp(_) => "Exp",
        Operation::Log(_) => "Log",
        Operation::Square(_) => "Square",
        Operation::Pow(_, _) => "Pow",
        Operation::Sin(_) => "Sin",
        Operation::Cos(_) => "Cos",
        Operation::Tanh(_) => "Tanh",
        Operation::Silu(_) => "Silu",
        Operation::Softplus(_) => "Softplus",
        Operation::ToConstInt(_) => "ToConstInt",
        Operation::MultihotToU64(_) => "MultihotToU64",
        Operation::U64ToMultihot(_) => "U64ToMultihot",
        Operation::TopKMultihot { .. } => "TopKMultihot",
        Operation::Identity(_) => "Identity",
        Operation::Modulo(_, _) => "Modulo",
        Operation::Matmul(_, _) => "Matmul",
        Operation::MatmulT(_, _) => "MatmulT",
        Operation::RowWiseSum(_) => "RowWiseSum",
        Operation::RowWiseMax(_) => "RowWiseMax",
        Operation::Rsqrt(_) => "Rsqrt",
        Operation::IsEqual(_, _) => "IsEqual",
        Operation::MaskRow(_) => "MaskRow",
        Operation::MaskCol(_) => "MaskCol",
        Operation::RepeatStatic(_) => "RepeatStatic",
        Operation::ExpandStatic(_, _) => "ExpandStatic",
        Operation::Permute { .. } => "Permute",
        Operation::RetileRow(_) => "RetileRow",
        Operation::RetileCol(_) => "RetileCol",
        Operation::RowWiseAppend(_, _) => "RowWiseAppend",
        Operation::ColWiseAppend(_, _) => "ColWiseAppend",
        Operation::SetOffset(_, _) => "SetOffset",
        Operation::CacheWriteAddrGen(_, _) => "CacheWriteAddrGen",
        Operation::SignalReqAllRead(_) => "SignalReqAllRead",
        Operation::CacheReadAddrGen(_, _) => "CacheReadAddrGen",
        Operation::FilterLastTile(_) => "FilterLastTile",
    }
}

fn map_ops_json(m: &Map) -> Vec<&'static str> {
    m.func
        .operations
        .iter()
        .map(|(op, _)| operation_label(op))
        .collect()
}

/// For [`PrepackDfSimError::UnknownOperator`]: `dyn Node` erases concrete types for `type_name_of_val`.
fn prepack_unhandled_kind(n: &dyn Node) -> &'static str {
    if n.as_any().downcast_ref::<AccumLogicalTile>().is_some() {
        "AccumLogicalTile"
    } else if n.as_any().downcast_ref::<GraphAccumRetile>().is_some() {
        "AccumRetile"
    } else if n.as_any().downcast_ref::<GraphAccum>().is_some() {
        "Accum"
    } else if n.as_any().downcast_ref::<MatmulT>().is_some() {
        "MatmulT"
    } else {
        "unrecognized"
    }
}

struct EdgeHalves {
    /// DAM runtime channel index (joins with `HWSIM_DF_TRACE=jsonl` `ch` field).
    dam_ch: u64,
    send: Option<Sender<Message>>,
    recv: Option<Receiver<Message>>,
}

fn dam_of(slots: &HashMap<ChannelID, EdgeHalves>, e: ChannelID) -> u64 {
    slots.get(&e).map(|h| h.dam_ch).unwrap_or(0)
}

fn take_send(
    slots: &mut HashMap<ChannelID, EdgeHalves>,
    e: ChannelID,
) -> Result<Sender<Message>, PrepackDfSimError> {
    slots
        .get_mut(&e)
        .and_then(|h| h.send.take())
        .ok_or(PrepackDfSimError::ChannelHalfMissing { edge: e, half: "send" })
}

fn take_recv(
    slots: &mut HashMap<ChannelID, EdgeHalves>,
    e: ChannelID,
) -> Result<Receiver<Message>, PrepackDfSimError> {
    slots
        .get_mut(&e)
        .and_then(|h| h.recv.take())
        .ok_or(PrepackDfSimError::ChannelHalfMissing { edge: e, half: "recv" })
}

/// Stable ids for synthetic DF contexts (not graph IR `Node::get_id`).
fn take_df_viz_aux_id(seq: &mut usize) -> usize {
    let v = *seq;
    *seq = seq.saturating_add(1);
    v
}

fn dangling_edge_port_refs(
    nodes: &[Box<dyn crate::compiler::graph::nodes::Node>],
    edge: ChannelID,
) -> String {
    let mut lines: Vec<String> = Vec::new();
    for n in nodes {
        let id = n.get_id();
        let ins = n.get_inputs();
        let outs = n.get_outputs();
        if ins.iter().any(|e| *e == edge) {
            lines.push(format!("  graph node id {}: input port", id));
        }
        if outs.iter().any(|e| *e == edge) {
            lines.push(format!("  graph node id {}: output port", id));
        }
    }
    if lines.is_empty() {
        "  (no node lists this edge)".into()
    } else {
        lines.join("\n")
    }
}

fn validate_single_producer(nodes: &[Box<dyn crate::compiler::graph::nodes::Node>]) -> Result<(), PrepackDfSimError> {
    let mut producers: HashMap<ChannelID, usize> = HashMap::new();
    for n in nodes {
        for o in n.get_outputs() {
            *producers.entry(o).or_insert(0) += 1;
        }
    }
    for (edge, count) in producers {
        if count > 1 {
            return Err(PrepackDfSimError::FanIn {
                edge,
                producers: count,
            });
        }
    }
    Ok(())
}

fn build_edge_slots<'a>(
    pb: &mut ProgramBuilder<'a>,
    edges: &HashSet<ChannelID>,
    cap: usize,
) -> HashMap<ChannelID, EdgeHalves> {
    edges
        .iter()
        .map(|&e| {
            let (s, r) = pb.bounded(cap);
            let dam_ch = dam_channel_index(s.id());
            (
                e,
                EdgeHalves {
                    dam_ch,
                    send: Some(s),
                    recv: Some(r),
                },
            )
        })
        .collect()
}

/// Synthetic edge for intra-node chains (e.g. multi-rank [`Flatten`]); not in the IR graph.
fn alloc_internal_edge<'a>(
    pb: &mut ProgramBuilder<'a>,
    slots: &mut HashMap<ChannelID, EdgeHalves>,
    cap: usize,
) -> ChannelID {
    let ch = ChannelID::new();
    let (s, r) = pb.bounded(cap);
    let dam_ch = dam_channel_index(s.id());
    slots.insert(
        ch,
        EdgeHalves {
            dam_ch,
            send: Some(s),
            recv: Some(r),
        },
    );
    ch
}

/// Build bounded `Message` channels for every edge, validate single-producer wiring, then attach
/// lightweight DF [`dam::context::Context`] children to `program_builder`.
///
/// Does **not** run the simulation; call [`run_prepack_df_simulation`] if desired.
pub fn attach_prepack_df_simulation<'a>(
    program_builder: &mut ProgramBuilder<'a>,
    nodes: &[Box<dyn crate::compiler::graph::nodes::Node>],
    cfg: PrepackDfSimConfig,
) -> Result<(), PrepackDfSimError> {
    validate_single_producer(nodes)?;

    // RetileRow explicitly written by the frontend also feeds dense numerical
    // TopK. Follow rank-only adapters so it gets BF16 packing rather than the
    // legacy opaque-word structural retile model.
    let mut topk_score_edges: HashSet<ChannelID> = nodes.iter().filter_map(|n| n.as_any().downcast_ref::<Map>())
        .filter(|m| matches!(m.func.operations.first().map(|(op,_)|op),Some(Operation::TopKMultihot {..})))
        .flat_map(|m|m.inputs.iter().copied()).collect();
    loop {
        let before=topk_score_edges.len();
        for n in nodes {
            if let Some(f)=n.as_any().downcast_ref::<Flatten>() {
                if topk_score_edges.contains(&f.output) {topk_score_edges.insert(f.input);}
            }
        }
        if topk_score_edges.len()==before {break;}
    }

    let mut edges = HashSet::new();
    for n in nodes {
        for e in n.get_inputs() {
            edges.insert(e);
        }
        for e in n.get_outputs() {
            edges.insert(e);
        }
    }
    let mut slots = build_edge_slots(program_builder, &edges, cfg.channel_capacity);

    let consumer_inputs: HashSet<ChannelID> =
        nodes.iter().flat_map(|n| n.get_inputs()).collect();

    let edge_table: Vec<serde_json::Value> = slots
        .iter()
        .map(|(k, v)| {
            json!({
                "graph_edge": format!("{:?}", k),
                "dam_ch": v.dam_ch,
                // Cross-simulator correlation tag "{op_id}:{out_idx}"; null for
                // synthetic edges minted by tree passes / downtiling.
                "corr_key": crate::compiler::graph::channel_provenance::corr_key(k),
            })
        })
        .collect();

    let mut df_nodes: Vec<serde_json::Value> = Vec::new();
    let mut df_viz_aux_seq: usize = 900_000_000;

    for n in nodes {
        let inps = n.get_inputs();
        let outs = n.get_outputs();
        let id = n.get_id();

        if let Some(ar) = n.as_any().downcast_ref::<AddressReader>() {
            // let i = dam_of(&slots, ar.input);
            let o = dam_of(&slots, ar.output);
            let walk_shape: Vec<String> =
                ar.out_shape_tiled.iter().map(|d| d.to_string()).collect();
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "AddressReader",
                // "in_channels": [i],
                "out_channels": [o],
                "walk_shape_tiled": walk_shape,
            }));
            let snd = take_send(&mut slots, ar.output)?;
            // Stream walk matches step_perf `LinearOffChipLoad`: `out_shape_tiled` only.
            let walk_shape = ar.out_shape_tiled.clone();
            validate_reader_shape(
                &walk_shape,
                cfg.reader_dynamic_extent,
                cfg.max_reader_tiles,
            )
            .map_err(|e| PrepackDfSimError::ReaderTilePlan {
                operator: "AddressReader",
                node_id: id,
                err: e,
            })?;
            // Load `{file_path_id}.hex` when present beside the `.pb`; missing file → zero payloads.
            let hex_path = resolve_reader_hex_path(&cfg.reader_hex_base_dir, ar.file_path_id);
            program_builder.add_child(LinearAddressReader::new(
                walk_shape,
                cfg.reader_dynamic_extent,
                snd,
                hex_path,
            ));
            if !consumer_inputs.contains(&ar.output) {
                let o = dam_of(&slots, ar.output);
                df_nodes.push(json!({
                    "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                    "operator": "OrphanOutPrinter",
                    "note": "AddressReader output has no graph consumer",
                    "in_channels": [o],
                    "out_channels": [],
                }));
                let drain = take_recv(&mut slots, ar.output)?;
                program_builder.add_child(DfPrinter::new_labeled(
                    drain,
                    cfg.df_printer_edge_labels.get(&ar.output).cloned(),
                ));
            }
            continue;
        }
        if let Some(ar) = n.as_any().downcast_ref::<AddressReaderRef>() {
            let i = dam_of(&slots, ar.input);
            let o = dam_of(&slots, ar.output);
            let rcv = take_recv(&mut slots, ar.input)?;
            let snd = take_send(&mut slots, ar.output)?;
            validate_reader_shape(
                &ar.out_shape_tiled,
                cfg.reader_dynamic_extent,
                cfg.max_reader_tiles,
            )
            .map_err(|e| PrepackDfSimError::ReaderTilePlan {
                operator: "AddressReaderRef",
                node_id: id,
                err: e,
            })?;
            let trigger_rank = ar.trigger_rank.min(255) as u8;
            // DF sim only: prepend outer singleton so burst walking matches linear AR / BSV layout.
            let mut df_out_shape = ar.out_shape_tiled.clone();
            let ir_shape: Vec<String> =
                ar.out_shape_tiled.iter().map(|d| d.to_string()).collect();
            let df_shape: Vec<String> = df_out_shape.iter().map(|d| d.to_string()).collect();
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "AddressReaderRef",
                "in_channels": [i],
                "out_channels": [o],
                "ir_out_shape_tiled": ir_shape,
                "df_sim_out_shape_tiled": df_shape,
                "trigger_rank": trigger_rank,
            }));
            program_builder.add_child(DynamicAddressReader::new(
                df_out_shape,
                cfg.reader_dynamic_extent,
                trigger_rank,
                rcv,
                snd,
            ));
            if !consumer_inputs.contains(&ar.output) {
                let o = dam_of(&slots, ar.output);
                df_nodes.push(json!({
                    "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                    "operator": "OrphanOutPrinter",
                    "note": "AddressReaderRef output has no graph consumer",
                    "in_channels": [o],
                    "out_channels": [],
                }));
                let drain = take_recv(&mut slots, ar.output)?;
                program_builder.add_child(DfPrinter::new_labeled(
                    drain,
                    cfg.df_printer_edge_labels.get(&ar.output).cloned(),
                ));
            }
            continue;
        }
        if let Some(kr) = n.as_any().downcast_ref::<GraphIndexedRangeReader>() {
            let i_idx = dam_of(&slots, kr.idx);
            let i_seq = dam_of(&slots, kr.seq_len);
            let o = dam_of(&slots, kr.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "IndexedRangeReader",
                "in_channels": [i_idx, i_seq],
                "out_channels": [o],
            }));
            let r_idx = take_recv(&mut slots, kr.idx)?;
            let r_seq = take_recv(&mut slots, kr.seq_len)?;
            let snd = take_send(&mut slots, kr.output)?;
            program_builder.add_child(DfIndexedRangeReader::new(
                r_idx,
                r_seq,
                snd,
                kr.row_offset,
                kr.file_path_id,
                kr.tile_size.clone(),
                kr.transposed_read,
                kr.tensor_shape_tiled.clone(),
                kr.out_shape_tiled.clone(),
                kr.stride_tiled.clone(),
                kr.dtype.clone(),
                kr.trigger_rank,
                kr.par_offset,
            ));
            if !consumer_inputs.contains(&kr.output) {
                let o = dam_of(&slots, kr.output);
                df_nodes.push(json!({
                    "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                    "operator": "OrphanOutPrinter",
                    "note": "IndexedRangeReader output has no graph consumer",
                    "in_channels": [o],
                    "out_channels": [],
                }));
                let drain = take_recv(&mut slots, kr.output)?;
                program_builder.add_child(DfPrinter::new_labeled(
                    drain,
                    cfg.df_printer_edge_labels.get(&kr.output).cloned(),
                ));
            }
            continue;
        }
        if let Some(ar) = n.as_any().downcast_ref::<RandomAddressReader>() {
            let i = dam_of(&slots, ar.input);
            let o = dam_of(&slots, ar.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "RandomAddressReader",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let rcv = take_recv(&mut slots, ar.input)?;
            let snd = take_send(&mut slots, ar.output)?;
            let sr = ar.scale_row.unwrap_or(1).max(1);
            let sc = ar.scale_col.unwrap_or(1).max(1);
            let n = sr.checked_mul(sc).ok_or(PrepackDfSimError::ReaderTilePlan {
                operator: "RandomAddressReader",
                node_id: id,
                err: ReaderPlanError::ShapeOverflow,
            })?;
            if n > cfg.max_reader_tiles {
                return Err(PrepackDfSimError::ReaderTilePlan {
                    operator: "RandomAddressReader",
                    node_id: id,
                    err: ReaderPlanError::TooManyTiles {
                        n,
                        cap: cfg.max_reader_tiles,
                    },
                });
            }
            program_builder.add_child(RandomAddressReaderSim::new(
                sr as u32,
                sc as u32,
                rcv,
                snd,
            ));
            if !consumer_inputs.contains(&ar.output) {
                let o = dam_of(&slots, ar.output);
                df_nodes.push(json!({
                    "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                    "operator": "OrphanOutPrinter",
                    "note": "RandomAddressReader output has no graph consumer",
                    "in_channels": [o],
                    "out_channels": [],
                }));
                let drain = take_recv(&mut slots, ar.output)?;
                program_builder.add_child(DfPrinter::new_labeled(
                    drain,
                    cfg.df_printer_edge_labels.get(&ar.output).cloned(),
                ));
            }
            continue;
        }
        if let Some(w) = n.as_any().downcast_ref::<AddressWriter>() {
            if w.get_inputs().len() == 1 && w.get_outputs().len() == 0 {
                let i = dam_of(&slots, w.input);
                let shape_strs: Vec<String> = w.tensor_shape_tiled.iter()
                    .map(|d| match d {
                        crate::compiler::graph::tile::SymTileDim::Static(v) => v.to_string(),
                        crate::compiler::graph::tile::SymTileDim::Dynamic(a) => format!("dyn({})", a),
                    })
                    .collect();
                df_nodes.push(json!({
                    "graph_node_id": id,
                    "operator": "AddressWriter",
                    "file_path_id": w.file_path_id,
                    "tensor_shape_tiled": shape_strs,
                    "in_channels": [i]
                }));
                let rcv = take_recv(&mut slots, w.input)?;
                program_builder.add_child(DfPrinter::new_labeled(
                        rcv,
                        cfg.df_printer_edge_labels.get(&w.input).cloned()
                    ));
            } else {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "AddressWriter",
                    node_id: id,
                    inputs: w.get_inputs().len(),
                    outputs: w.get_outputs().len(),
                });
            }
            continue;
        }

        if let Some(raw) = n.as_any().downcast_ref::<RandomAddressWriter>() {
            // TODO(dfsim): raw.transposed_write isn't modeled. dfsim doesn't perform real
            // memory writes (see AddressWriter's stub just above), so a transposed vs.
            // non-transposed scatter write looks identical here; model it if/when dfsim
            // needs to validate write layout.
            if raw.input.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "RandomAddressWriter",
                    node_id: id,
                    inputs: raw.input.len(),
                    outputs: raw.get_outputs().len(),
                });
            }
            let i_data = dam_of(&slots, raw.input[0]);
            let i_addr = dam_of(&slots, raw.input[1]);
            let o = dam_of(&slots, raw.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "RandomAddressWriter",
                "in_channels": [i_data, i_addr],
                "out_channels": [o],
            }));
            // The address stream drives real scatter-write address arithmetic in hardware;
            // dfsim doesn't model that, so just drain it (matching AddressWriter's stub
            // above) and passthrough data -> output as the write-acknowledged pulse (one
            // per tile written, same timing shape as the data stream).
            let r_data = take_recv(&mut slots, raw.input[0])?;
            let r_addr = take_recv(&mut slots, raw.input[1])?;
            let snd = take_send(&mut slots, raw.output)?;
            program_builder.add_child(DfPrinter::new_labeled(
                r_addr,
                cfg.df_printer_edge_labels.get(&raw.input[1]).cloned(),
            ));
            program_builder.add_child(Passthrough::new(r_data, snd));
            if !consumer_inputs.contains(&raw.output) {
                let o = dam_of(&slots, raw.output);
                df_nodes.push(json!({
                    "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                    "operator": "OrphanOutPrinter",
                    "note": "RandomAddressWriter output has no graph consumer",
                    "in_channels": [o],
                    "out_channels": [],
                }));
                let drain = take_recv(&mut slots, raw.output)?;
                program_builder.add_child(DfPrinter::new_labeled(
                    drain,
                    cfg.df_printer_edge_labels.get(&raw.output).cloned(),
                ));
            }
            continue;
        }

        if let Some(kw) = n.as_any().downcast_ref::<GraphIndexedRangeWriter>() {
            let i_idx = dam_of(&slots, kw.idx);
            let i_seq = dam_of(&slots, kw.seq_len);
            let i_wdata = dam_of(&slots, kw.wdata);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "IndexedRangeWriter",
                "in_channels": [i_idx, i_seq, i_wdata],
                "out_channels": [],
            }));
            let r_idx = take_recv(&mut slots, kw.idx)?;
            let r_seq = take_recv(&mut slots, kw.seq_len)?;
            let r_wdata = take_recv(&mut slots, kw.wdata)?;
            program_builder.add_child(DfIndexedRangeWriter::new(
                r_idx,
                r_seq,
                r_wdata,
                kw.row_offset,
                kw.repeat_count,
                kw.file_path_id,
                kw.tile_size.clone(),
                kw.tensor_shape_tiled.clone(),
                kw.base_addr_byte,
                kw.dtype.clone(),
                kw.scale_row,
                kw.scale_col,
            ));
            continue;
        }

        if let Some(sg) = n.as_any().downcast_ref::<SelectGen>() {
            let o = dam_of(&slots, sg.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "SelectGen",
                "file_path_id": sg.file_path_id,
                "out_channels": [o],
            }));
            let snd = take_send(&mut slots, sg.output)?;
            let shape = sg.tensor_shape_tiled.as_ref().unwrap_or_else(|| {
                panic!("SelectGen node id {} has no tensor_shape_tiled", id)
            });
            validate_reader_shape(
                shape,
                cfg.reader_dynamic_extent,
                cfg.max_reader_tiles,
            )
            .map_err(|e| PrepackDfSimError::ReaderTilePlan {
                operator: "SelectGen",
                node_id: id,
                err: e,
            })?;
            let hex_path = resolve_reader_hex_path(&cfg.reader_hex_base_dir, sg.file_path_id);
            program_builder.add_child(LinearAddressReader::new(
                shape.clone(),
                cfg.reader_dynamic_extent,
                snd,
                hex_path,
            ));
            if !consumer_inputs.contains(&sg.output) {
                let o = dam_of(&slots, sg.output);
                df_nodes.push(json!({
                    "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                    "operator": "OrphanOutPrinter",
                    "note": "SelectGen output has no graph consumer",
                    "in_channels": [o],
                    "out_channels": [],
                }));
                let drain = take_recv(&mut slots, sg.output)?;
                program_builder.add_child(DfPrinter::new_labeled(
                    drain,
                    cfg.df_printer_edge_labels.get(&sg.output).cloned(),
                ));
            }
            continue;
        }

        if let Some(abt) = n.as_any().downcast_ref::<AccumLogicalTile>() {
            if inps.len() != 2 || outs.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "AccumLogicalTile",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let i0 = dam_of(&slots, abt.input_in);
            let i1 = dam_of(&slots, abt.input_partial_sum);
            let o0 = dam_of(&slots, abt.output_partial_sum);
            let o1 = dam_of(&slots, abt.sum);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "AccumLogicalTile",
                "in_channels": [i0, i1],
                "out_channels": [o0, o1],
            }));
            let recv_ext = take_recv(&mut slots, abt.input_in)?;
            let send_ext = take_send(&mut slots, abt.sum)?;
            let recv_pmu = take_recv(&mut slots, abt.input_partial_sum)?;
            let send_pmu = take_send(&mut slots, abt.output_partial_sum)?;
            let rank = abt.rank.min(255) as u8;
            program_builder.add_child(DfAccumLogicalTile::new(
                rank,
                binary_stub_first_tile,
                recv_ext,
                send_ext,
                recv_pmu,
                send_pmu,
            ));
            continue;
        }

        if let Some(ar) = n.as_any().downcast_ref::<GraphAccumRetile>() {
            if inps.len() != 1 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "AccumRetile",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let i = dam_of(&slots, ar.input);
            let o = dam_of(&slots, ar.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "AccumRetile",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let rank = ar.rank.min(255) as u8;
            let retile_until = ar.retile_until as u8;
            let rcv = take_recv(&mut slots, ar.input)?;
            let snd = take_send(&mut slots, ar.output)?;
            program_builder.add_child(DfAccumRetile::new(rank, retile_until, rcv, snd).with_bf16_rows(ar.bf16_rows || topk_score_edges.contains(&ar.output)));
            continue;
        }

        if let Some(bar) = n.as_any().downcast_ref::<GraphLogicalTileAccumRetile>() {
            if inps.len() != 2 || outs.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "LogicalTileAccumRetile",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let i0 = dam_of(&slots, bar.input_in);
            let i1 = dam_of(&slots, bar.input_partial);
            let o0 = dam_of(&slots, bar.output_partial);
            let o1 = dam_of(&slots, bar.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "LogicalTileAccumRetile",
                "in_channels": [i0, i1],
                "out_channels": [o0, o1],
            }));
            let recv_ext = take_recv(&mut slots, bar.input_in)?;
            let send_ext = take_send(&mut slots, bar.output)?;
            let recv_pmu = take_recv(&mut slots, bar.input_partial)?;
            let send_pmu = take_send(&mut slots, bar.output_partial)?;
            let rank = bar.rank.min(255) as u8;
            let retile_until = bar.retile_until as u8;
            program_builder.add_child(DfLogicalTileAccumRetile::new(
                rank,
                retile_until,
                recv_ext,
                send_ext,
                recv_pmu,
                send_pmu,
            ));
            continue;
        }

        if let Some(ac) = n.as_any().downcast_ref::<GraphAccum>() {
            if ac.inputs.len() != 1 || inps.len() != 1 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Accum",
                    node_id: id,
                    inputs: ac.inputs.len(),
                    outputs: outs.len(),
                });
            }
            let i = dam_of(&slots, ac.inputs[0]);
            let o = dam_of(&slots, ac.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Accum",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let rank = ac.rank.min(255) as u8;
            let rcv = take_recv(&mut slots, ac.inputs[0])?;
            let snd = take_send(&mut slots, ac.output)?;
            program_builder.add_child(DfAccum::new(rank, binary_stub_first_tile, rcv, snd));
            continue;
        }


        if let Some(m) = n.as_any().downcast_ref::<Map>() {
            match m.inputs.len() {
                1 => {
                    let i = dam_of(&slots, m.inputs[0]);
                    let o = dam_of(&slots, m.output);
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Map",
                        "map_ops": map_ops_json(m),
                        "in_channels": [i],
                        "out_channels": [o],
                    }));
                    let rcv = take_recv(&mut slots, m.inputs[0])?;
                    let snd = take_send(&mut slots, m.output)?;
                    if let Some(Operation::TopKMultihot { k, width, columns, lanes, serial_stream, mock_file, .. }) = m.func.operations.first().map(|(op, _)| op) {
                        if !*serial_stream {
                            program_builder.add_child(crate::compiler::df::operators::TopKMultihot::new(
                                *k, *width, *columns, *lanes, rcv, snd).with_mock_file(mock_file.map(|id| cfg.reader_hex_base_dir.clone().unwrap_or_default().join(format!("{id}.hex")))));
                            continue;
                        }
                    }
                    let f = match m.func.operations.first().map(|(op, _)| op) {
                        // Structural simulation only: preserve one tile and both
                        // stop tags per input. Do not pretend to evaluate softplus.
                        Some(Operation::Softplus(_)) => identity_tile,
                        Some(Operation::MultihotToU64(_)) => multihot_to_u64,
                        Some(Operation::U64ToMultihot(_)) => u64_to_multihot,
                        _ => identity_tile,
                    };
                    if let Some(op) = scalar_unary_op(m) {
                        program_builder.add_child(UnaryMap::new_scalar(op, rcv, snd));
                    } else {
                        program_builder.add_child(UnaryMap::new(f, rcv, snd));
                    }
                }
                2 => {
                    let i0 = dam_of(&slots, m.inputs[0]);
                    let i1 = dam_of(&slots, m.inputs[1]);
                    let o = dam_of(&slots, m.output);
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Map",
                        "map_ops": map_ops_json(m),
                        "in_channels": [i0, i1],
                        "out_channels": [o],
                    }));
                    let r0 = take_recv(&mut slots, m.inputs[0])?;
                    let r1 = take_recv(&mut slots, m.inputs[1])?;
                    let snd = take_send(&mut slots, m.output)?;
                    program_builder.add_child(DfBinaryMap::new_with_st_from_input(
                        if scalar_binary_add(m) { scalar_add_u64 } else { binary_stub_first_tile },
                        Some(id as u64),
                        m.st_from_input,
                        r0,
                        r1,
                        snd,
                    ));
                }
                n => return Err(PrepackDfSimError::MapArity(n)),
            }
            continue;
        }
        if let Some(rwa) = n.as_any().downcast_ref::<GraphRowWiseAppend>() {
            let i_tensor = dam_of(&slots, rwa.tensor);
            let i_vector = dam_of(&slots, rwa.vector);
            let i_index = dam_of(&slots, rwa.index);
            let o = dam_of(&slots, rwa.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "RowWiseAppend",
                "in_channels": [i_tensor, i_vector, i_index],
                "out_channels": [o],
            }));
            let r_tensor = take_recv(&mut slots, rwa.tensor)?;
            let r_vector = take_recv(&mut slots, rwa.vector)?;
            let r_index = take_recv(&mut slots, rwa.index)?;
            let snd = take_send(&mut slots, rwa.output)?;
            program_builder.add_child(DfRowWiseAppend::new(
                Some(id as u64),
                r_tensor,
                r_vector,
                r_index,
                snd,
            ));
            continue;
        }
        if let Some(cwa) = n.as_any().downcast_ref::<GraphColWiseAppend>() {
            let i_tensor = dam_of(&slots, cwa.tensor);
            let i_vector = dam_of(&slots, cwa.vector);
            let i_index = dam_of(&slots, cwa.index);
            let o = dam_of(&slots, cwa.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "ColWiseAppend",
                "in_channels": [i_tensor, i_vector, i_index],
                "out_channels": [o],
            }));
            let r_tensor = take_recv(&mut slots, cwa.tensor)?;
            let r_vector = take_recv(&mut slots, cwa.vector)?;
            let r_index = take_recv(&mut slots, cwa.index)?;
            let snd = take_send(&mut slots, cwa.output)?;
            program_builder.add_child(DfColWiseAppend::new(
                Some(id as u64),
                r_tensor,
                r_vector,
                r_index,
                snd,
            ));
            continue;
        }
        if let Some(p) = n.as_any().downcast_ref::<Promote>() {
            if inps.len() != 1 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Promote",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let i = dam_of(&slots, p.input);
            let o = dam_of(&slots, p.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Promote",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let rcv = take_recv(&mut slots, p.input)?;
            let snd = take_send(&mut slots, p.output)?;
            program_builder.add_child(DfPromote::new(p.rank as u8, rcv, snd));
            continue;
        }
        if let Some(f) = n.as_any().downcast_ref::<Flatten>() {
            if inps.len() != 1 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Flatten",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let mut ranks: Vec<usize> = Vec::new();
            let mut seen: HashSet<usize> = HashSet::new();
            for &r in &f.ranks {
                if seen.insert(r) {
                    ranks.push(r);
                }
            }
            if ranks.is_empty() {
                ranks.push(0);
            }

            let chain_internal: Vec<ChannelID> = (0..ranks.len().saturating_sub(1))
                .map(|_| alloc_internal_edge(program_builder, &mut slots, cfg.channel_capacity))
                .collect();

            for (k, &rank) in ranks.iter().enumerate() {
                let in_edge = if k == 0 {
                    f.input
                } else {
                    chain_internal[k - 1]
                };
                let out_edge = if k + 1 == ranks.len() {
                    f.output
                } else {
                    chain_internal[k]
                };
                let rank_u8 = rank as u8;
                let i = dam_of(&slots, in_edge);
                let o = dam_of(&slots, out_edge);
                let graph_node_id = if ranks.len() <= 1 || k == 0 {
                    id
                } else {
                    take_df_viz_aux_id(&mut df_viz_aux_seq)
                };
                df_nodes.push(json!({
                    "graph_node_id": graph_node_id,
                    "operator": "Flatten",
                    "rank": rank,
                    "in_channels": [i],
                    "out_channels": [o],
                }));
                let rcv = take_recv(&mut slots, in_edge)?;
                let snd = take_send(&mut slots, out_edge)?;
                program_builder.add_child(DfFlatten::new(rank_u8, rcv, snd));
            }
            continue;
        }
        if let Some(p) = n.as_any().downcast_ref::<Printer>() {
            if inps.len() != 1 || !outs.is_empty() {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Printer",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let i = dam_of(&slots, p.input);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Printer",
                "in_channels": [i],
                "out_channels": [],
            }));
            let rcv = take_recv(&mut slots, p.input)?;
            program_builder.add_child(DfPrinter::new_labeled(
                rcv,
                cfg.df_printer_edge_labels.get(&p.input).cloned(),
            ));
            continue;
        }

        if let Some(b) = n.as_any().downcast_ref::<GraphBroadcast>() {
            if b.outputs.is_empty() {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Broadcast",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let di = dam_of(&slots, b.input);
            let mut out_d: Vec<u64> = Vec::new();
            for e in &b.outputs {
                out_d.push(dam_of(&slots, *e));
            }
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Broadcast",
                "in_channels": [di],
                "out_channels": out_d,
            }));
            let rcv = take_recv(&mut slots, b.input)?;
            let active = vec![true; b.outputs.len()];
            let mut snds: Vec<Sender<Message>> = Vec::new();
            for e in &b.outputs {
                snds.push(take_send(&mut slots, *e)?);
            }
            program_builder.add_child(DfBroadcast::new(active, rcv, snds));
            continue;
        }

        if let Some(s) = n.as_any().downcast_ref::<crate::compiler::graph::nodes::Shuffle>() {
            df_nodes.push(json!({ "graph_node_id": id, "operator": "Shuffle", "in_channels": [dam_of(&slots, s.input), dam_of(&slots, s.index)], "out_channels": [dam_of(&slots, s.output), dam_of(&slots, s.index_output)] }));
            let data = take_recv(&mut slots, s.input)?;
            let index = take_recv(&mut slots, s.index)?;
            let output = take_send(&mut slots, s.output)?;
            let index_output = take_send(&mut slots, s.index_output)?;
            program_builder.add_child(crate::compiler::df::operators::Shuffle::new(data, index, output, index_output, s.rank as u8, s.logical_rank as u8, s.num_buckets));
            continue;
        }

        if let Some(p) = n.as_any().downcast_ref::<GraphPartition>() {
            if p.outputs.is_empty() {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Partition",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let ds = dam_of(&slots, p.sel);
            let dd = dam_of(&slots, p.input);
            let mut out_d: Vec<u64> = Vec::new();
            for e in &p.outputs {
                out_d.push(dam_of(&slots, *e));
            }
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Partition",
                "in_channels": [ds, dd],
                "out_channels": out_d,
            }));
            let rcv_sel = take_recv(&mut slots, p.sel)?;
            let rcv_data = take_recv(&mut slots, p.input)?;
            let active = vec![true; p.outputs.len()];
            let mut snds: Vec<Sender<Message>> = Vec::new();
            for e in &p.outputs {
                snds.push(take_send(&mut slots, *e)?);
            }
            program_builder.add_child(DfPartition::new(
                p.min_sel_idx as u8,
                p.rank as u8,
                active,
                rcv_sel,
                rcv_data,
                snds,
            ));
            continue;
        }

        if let Some(f) = n.as_any().downcast_ref::<GraphFilter>() {
            if f.inputs.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Filter",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            // `scan_predicate` is `(inclusive, tc)` — the same config shared
            // by every Filter in a Scan lowering, regardless of which stream
            // (prior/next) it's attached to. Evaluated against `inputs[1]`
            // (`ctr`)'s real per-element value; `inputs[0]` is `data`. See
            // `scan_tuple_predicate`.
            let (inclusive, tc) = f.scan_predicate.unwrap_or_else(|| {
                panic!("Filter: scan_predicate is required (generic `func`-based Filter isn't implemented in df-sim yet)")
            });
            let di = dam_of(&slots, f.inputs[0]);
            let ci = dam_of(&slots, f.inputs[1]);
            let o = dam_of(&slots, f.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Filter",
                "inclusive": inclusive,
                "tc": tc,
                "in_channels": [di, ci],
                "out_channels": [o],
            }));
            let rcv_data = take_recv(&mut slots, f.inputs[0])?;
            let rcv_ctr = take_recv(&mut slots, f.inputs[1])?;
            let snd = take_send(&mut slots, f.output)?;
            program_builder.add_child(DfFilter::new(
                scan_tuple_predicate(inclusive, tc),
                rcv_data,
                rcv_ctr,
                snd,
            ));
            continue;
        }

        if let Some(tl) = n.as_any().downcast_ref::<GraphTakeLast>() {
            let i = dam_of(&slots, tl.input);
            let o = dam_of(&slots, tl.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "TakeLast",
                "in_channels": [i],
                "out_channels": [o],
                "rank": tl.rank,
            }));
            let rcv = take_recv(&mut slots, tl.input)?;
            let snd = take_send(&mut slots, tl.output)?;
            program_builder.add_child(DfTakeLast::new(rcv, snd, tl.rank as u8));
            continue;
        }

        if let Some(lit) = n.as_any().downcast_ref::<GraphLiteral>() {
            let o = dam_of(&slots, lit.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Literal",
                "count": lit.count,
                "in_channels": [],
                "out_channels": [o],
            }));
            let data = lit
                .value
                .data
                .first()
                .and_then(|row| row.first())
                .map(|&scalar| tiled_reshape_pad_tile(Some(scalar)).data)
                .unwrap_or(0u128);
            let snd = take_send(&mut slots, lit.output)?;
            // `count` deliveries, not 1: a Literal feeding a Select's
            // `ctr_max` port answers once per loop invocation (see
            // `nodes::Literal::count`'s doc), and downtiling multiplies
            // invocations by the state tile's fold.
            program_builder.add_child(SyntheticTileBurst::new(lit.count.max(1), data, snd));
            continue;
        }

        if let Some(s) = n.as_any().downcast_ref::<GraphSelect>() {
            let trig = dam_of(&slots, s.trigger);
            let ctrm = dam_of(&slots, s.ctr_max);
            let df = dam_of(&slots, s.feedback_input);
            let o = dam_of(&slots, s.output);
            // GH#3: the optional per-step index port. Reported in
            // `out_channels` so the dfsim channel-count oracle sees it --
            // that count is how a cardinality bug gets separated from a
            // capacity bug before anything reaches Bluesim.
            let ix = s.index_output.map(|e| dam_of(&slots, e));
            let out_channels: Vec<_> = match ix {
                Some(ix) => vec![o, ix],
                None => vec![o],
            };
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Select",
                "has_init": s.init.is_some(),
                "num_contexts": s.num_contexts,
                "in_channels": [trig, ctrm, df],
                "out_channels": out_channels,
            }));
            // `init` is a static parameter, not a channel — convert its IR
            // scalar to the df-sim placeholder `Tile`. Always required now
            // (Select's own step 0 always emits it, driven by `trigger`,
            // never `Option`-gated) -- default to a zero tile if the parser
            // hasn't populated a real one yet.
            let init = s
                .init
                .as_ref()
                .map(|i| TaggedTile {
                    tile: Tile { data: tiled_reshape_pad_tile(Some(i.value)).data , ..Default::default() },
                    st: i.st,
                    t_st: i.t_st,
                })
                .unwrap_or_default();
            let rcv_feedback = take_recv(&mut slots, s.feedback_input)?;
            let snd = take_send(&mut slots, s.output)?;
            let (rcv_trigger_opt, rcv_ctr_max) = if let Some((inv_count, trip_count)) = s.static_scan {
                let (st_tx, st_rx) = program_builder.unbounded();
                let (sc_tx, sc_rx) = program_builder.unbounded();
                let n = inv_count as usize;
                let tc = trip_count as u128;
                program_builder.add_child(dam::utility_contexts::GeneratorContext::new(
                    move || {
                        (0..n)
                            .map(|_| Message::Tile(TaggedTile::default()))
                            .chain(std::iter::once(Message::End))
                    },
                    st_tx,
                ));
                program_builder.add_child(dam::utility_contexts::GeneratorContext::new(
                    move || {
                        (0..n)
                            .map(move |_| {
                                Message::Tile(TaggedTile {
                                    tile: Tile { data: tc, ..Default::default() },
                                    st: 0,
                                    t_st: 0,
                                })
                            })
                            .chain(std::iter::once(Message::End))
                    },
                    sc_tx,
                ));
                (Some(st_rx), sc_rx)
            } else if s.stop_rank > 0 {
                (None, take_recv(&mut slots, s.ctr_max)?)
            } else {
                (Some(take_recv(&mut slots, s.trigger)?), take_recv(&mut slots, s.ctr_max)?)
            };
            match s.index_output {
                Some(index_edge) if s.emit_final && s.stop_rank > 0 => {
                    let snd_final = take_send(&mut slots, index_edge)?;
                    program_builder.add_child(DfSelect::new_with_contexts_and_final_stop_ref(
                        rcv_ctr_max, init, rcv_feedback, snd,
                        s.num_contexts, snd_final, s.stop_rank,
                    ));
                }
                Some(index_edge) if s.stop_rank > 0 => {
                    let snd_index = take_send(&mut slots, index_edge)?;
                    program_builder.add_child(DfSelect::new_with_contexts_stop_ref_scan(
                        rcv_ctr_max, init, rcv_feedback, snd,
                        s.num_contexts, Some(snd_index), s.stop_rank,
                    ));
                }
                None if s.stop_rank > 0 => {
                    program_builder.add_child(DfSelect::new_with_contexts_stop_ref_scan(
                        rcv_ctr_max, init, rcv_feedback, snd,
                        s.num_contexts, None, s.stop_rank,
                    ));
                }
                Some(index_edge) if s.emit_final => {
                    let rcv_trigger = rcv_trigger_opt.expect("trigger required");
                    let snd_final = take_send(&mut slots, index_edge)?;
                    program_builder.add_child(DfSelect::new_with_contexts_and_final(
                        rcv_ctr_max, init, rcv_trigger, rcv_feedback, snd,
                        s.num_contexts, snd_final,
                    ));
                }
                Some(index_edge) => {
                    let rcv_trigger = rcv_trigger_opt.expect("trigger required");
                    let snd_index = take_send(&mut slots, index_edge)?;
                    program_builder.add_child(DfSelect::new_with_contexts_and_index(
                        rcv_ctr_max, init, rcv_trigger, rcv_feedback, snd,
                        s.num_contexts, snd_index,
                    ));
                }
                None => {
                    let rcv_trigger = rcv_trigger_opt.expect("trigger required");
                    program_builder.add_child(DfSelect::new_with_contexts(
                        rcv_ctr_max, init, rcv_trigger, rcv_feedback, snd, s.num_contexts,
                    ));
                }
            }
            continue;
        }

        if let Some(c) = n.as_any().downcast_ref::<GraphFlatmapCounter>() {
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "FlatmapCounter",
                "in_channels": [dam_of(&slots, c.input)],
                "out_channels": [dam_of(&slots, c.output)],
            }));
            let input = take_recv(&mut slots, c.input)?;
            let output = take_send(&mut slots, c.output)?;
            program_builder.add_child(DfFlatmapCounter::new(input, output));
            continue;
        }

        if let Some(c) = n.as_any().downcast_ref::<GraphCounter>() {
            let o = dam_of(&slots, c.output);
            match c.input {
                None => {
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Counter",
                        "in_channels": [],
                        "out_channels": [o],
                    }));
                    let snd = take_send(&mut slots, c.output)?;
                    program_builder.add_child(DfCounter::new(c.max, snd));
                }
                Some(trigger_edge) => {
                    let trig = dam_of(&slots, trigger_edge);
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Counter",
                        "triggered": true,
                        "in_channels": [trig],
                        "out_channels": [o],
                    }));
                    let rcv_trigger = take_recv(&mut slots, trigger_edge)?;
                    let snd = take_send(&mut slots, c.output)?;
                    program_builder.add_child(DfCounter::new_triggered(c.max, rcv_trigger, snd));
                }
            }
            continue;
        }

        if let Some(c) = n.as_any().downcast_ref::<GraphCounter2D>() {
            // Two out_channels, ordered [row, col] -- the ports are not
            // interchangeable, so the order is part of the contract the
            // json trace records.
            let o_row = dam_of(&slots, c.row_output);
            let o_col = dam_of(&slots, c.col_output);
            match c.input {
                None => {
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Counter2D",
                        "rows": c.rows,
                        "cols": c.cols,
                        "in_channels": [],
                        "out_channels": [o_row, o_col],
                    }));
                    let snd_row = take_send(&mut slots, c.row_output)?;
                    let snd_col = take_send(&mut slots, c.col_output)?;
                    program_builder.add_child(DfCounter2D::new(c.rows, c.cols, snd_row, snd_col));
                }
                Some(trigger_edge) => {
                    let trig = dam_of(&slots, trigger_edge);
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Counter2D",
                        "triggered": true,
                        "rows": c.rows,
                        "cols": c.cols,
                        "in_channels": [trig],
                        "out_channels": [o_row, o_col],
                    }));
                    let rcv_trigger = take_recv(&mut slots, trigger_edge)?;
                    let snd_row = take_send(&mut slots, c.row_output)?;
                    let snd_col = take_send(&mut slots, c.col_output)?;
                    program_builder.add_child(DfCounter2D::new_triggered(
                        c.rows, c.cols, rcv_trigger, snd_row, snd_col,
                    ));
                }
            }
            continue;
        }

        if let Some(buf) = n.as_any().downcast_ref::<Bufferize>() {

            // Fallback for Bufferize nodes that only carry the resolved BSV geometry
            // (`parallel_reorder` + `retile_tile_dims`) and not a live `retile`. Not yet
            // implemented; only reached if such a node shows up (see call site below).
            fn to_retile_config(buf: &Bufferize) -> Option<RetileConfig> {
                todo!();
            }

            if buf.data_inputs.len() == 1
                && buf.token_requests.len() == 1
                && buf.data_outputs.len() == 1
                && buf.token_outputs.len() == 1
            {
                let d_in = dam_of(&slots, buf.data_inputs[0]);
                let t_rq = dam_of(&slots, buf.token_requests[0]);
                let d_out = dam_of(&slots, buf.data_outputs[0]);
                let t_out = dam_of(&slots, buf.token_outputs[0]);
                df_nodes.push(json!({
                    "graph_node_id": id,
                    "operator": "Bufferize",
                    "in_channels": [d_in, t_rq],
                    "out_channels": [d_out, t_out],
                }));
                let data_in = take_recv(&mut slots, buf.data_inputs[0])?;
                let data_out = take_send(&mut slots, buf.data_outputs[0])?;
                let token_request = take_recv(&mut slots, buf.token_requests[0])?;
                let token_response = take_send(&mut slots, buf.token_outputs[0])?;
                if buf.passthrough {
                    // Match CachePMU's self-draining, metadata-preserving
                    // FIFO. A normal BufferNode adds replay stop levels and
                    // used to hide compiler/hardware stream-shape mismatches.
                    assert!(buf.accum_rank.is_none() && buf.retile.is_none());
                    assert_eq!(buf.token_requests, buf.token_outputs,
                        "passthrough emits no references: remove the inactive token-loop nodes before simulation");
                    let (stored, replay) = program_builder.bounded(65535);
                    program_builder.add_child(Passthrough::new(data_in, stored));
                    program_builder.add_child(Passthrough::new(replay, data_out));
                    // The reference loop is inactive in this hardware mode;
                    // retire its simulator-only wiring without emitting refs.
                    program_builder.add_child(dam::utility_contexts::GeneratorContext::new(
                        || Box::new(std::iter::once(Message::End)), token_response));
                    program_builder.add_child(DfPrinter::new(token_request));
                    continue;
                }
                let rank = buf.rank.min(255) as u8;
                let accum_rank = buf.accum_rank.map(|a| a.min(255) as u8);
                let retile_config = if buf.retile.is_none() && buf.parallel_reorder.is_some() {
                    to_retile_config(buf)
                } else {
                    buf.retile
                };
                program_builder.add_child(BufferNode::new(
                    rank,
                    data_in,
                    data_out,
                    token_request,
                    token_response,
                    buf.self_loop_repeat,
                    retile_config,
                    accum_rank,
                    buf.accum_reduces_t_st_level,
                    buf.token_promotes_t_st_level,
                ).with_accum_overwrite(buf.accum_overwrite));
            } else {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Bufferize",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            continue;
        }

        if let Some(r) = n.as_any().downcast_ref::<GraphRepeatStatic>() {
            if inps.len() != 1 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "RepeatStatic",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let i = dam_of(&slots, r.input);
            let o = dam_of(&slots, r.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "RepeatStatic",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let rcv = take_recv(&mut slots, r.input)?;
            let snd = take_send(&mut slots, r.output)?;
            let nrep = u16::try_from(r.count).expect("RepeatStatic count exceeds u16");
            program_builder.add_child(DfRepeatStatic::new(nrep, rcv, snd));
            continue;
        }

        if let Some(rep) = n.as_any().downcast_ref::<Repeat>() {
            panic!("Repeat not implemented");
            continue;
        }

        if let Some(rr) = n.as_any().downcast_ref::<RepeatRef>() {
            if inps.len() != 2 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "RepeatRef",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let d0 = dam_of(&slots, rr.input);
            let d1 = dam_of(&slots, rr.count);
            let o = dam_of(&slots, rr.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "RepeatRef",
                "in_channels": [d0, d1],
                "out_channels": [o],
            }));
            let data = take_recv(&mut slots, rr.input)?;
            let rf = take_recv(&mut slots, rr.count)?;
            let snd = take_send(&mut slots, rr.output)?;
            program_builder.add_child(DfRepeatRef::new(rr.rank.min(255) as u8, data, rf, snd));
            continue;
        }

        if let Some(po) = n.as_any().downcast_ref::<GraphPromoteOuter>() {
            if po.inputs.len() != 2 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "PromoteOuter",
                    node_id: id,
                    inputs: po.inputs.len(),
                    outputs: outs.len(),
                });
            }
            let i0 = dam_of(&slots, po.inputs[0]);
            let i1 = dam_of(&slots, po.inputs[1]);
            let o = dam_of(&slots, po.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "PromoteOuter",
                "in_channels": [i0, i1],
                "out_channels": [o],
            }));
            let r0 = take_recv(&mut slots, po.inputs[0])?;
            let r1 = take_recv(&mut slots, po.inputs[1])?;
            let snd = take_send(&mut slots, po.output)?;
            program_builder.add_child(DfPromoteOuter::new(r0, r1, snd));
            continue;
        }

        if let Some(ioe) = n.as_any().downcast_ref::<GraphInlineOuterEnd>() {
            if ioe.inputs.len() != 2 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "InlineOuterEnd",
                    node_id: id,
                    inputs: ioe.inputs.len(),
                    outputs: outs.len(),
                });
            }
            let i0 = dam_of(&slots, ioe.inputs[0]);
            let i1 = dam_of(&slots, ioe.inputs[1]);
            let o = dam_of(&slots, ioe.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "InlineOuterEnd",
                "in_channels": [i0, i1],
                "out_channels": [o],
            }));
            let r0 = take_recv(&mut slots, ioe.inputs[0])?;
            let r1 = take_recv(&mut slots, ioe.inputs[1])?;
            let snd = take_send(&mut slots, ioe.output)?;
            program_builder.add_child(DfInlineOuterEnd::new(r0, r1, snd));
            continue;
        }

        if let Some(ps) = n.as_any().downcast_ref::<GraphParallelSync>() {
            if inps.len() != 2 || outs.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "ParallelSync",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let ia = dam_of(&slots, ps.input_a);
            let ib = dam_of(&slots, ps.input_b);
            let oa = dam_of(&slots, ps.output_a);
            let ob = dam_of(&slots, ps.output_b);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "ParallelSync",
                "in_channels": [ia, ib],
                "out_channels": [oa, ob],
            }));
            let in_a = take_recv(&mut slots, ps.input_a)?;
            let in_b = take_recv(&mut slots, ps.input_b)?;
            let out_a = take_send(&mut slots, ps.output_a)?;
            let out_b = take_send(&mut slots, ps.output_b)?;
            program_builder.add_child(DfParallelSync::new(in_a, in_b, out_a, out_b));
            continue;
        }

        if let Some(er) = n.as_any().downcast_ref::<GraphExpandRef>() {
            if inps.len() != 2 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "ExpandRef",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let d0 = dam_of(&slots, er.input);
            let d1 = dam_of(&slots, er.input_ref);
            let o = dam_of(&slots, er.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "ExpandRef",
                "in_channels": [d0, d1],
                "out_channels": [o],
            }));
            let data = take_recv(&mut slots, er.input)?;
            let rf = take_recv(&mut slots, er.input_ref)?;
            let snd = take_send(&mut slots, er.output)?;
            program_builder.add_child(DfExpandRef::new(
                er.expand_rank.min(255) as u8,
                data,
                rf,
                snd,
            ));
            continue;
        }

        if let Some(re) = n.as_any().downcast_ref::<GraphReassemble>() {
            if re.inputs.is_empty() || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Reassemble",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let mut in_ch: Vec<u64> = re
                .inputs
                .iter()
                .map(|e| dam_of(&slots, *e))
                .collect();
            let seld = dam_of(&slots, re.sel);
            in_ch.push(seld);
            let o = dam_of(&slots, re.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Reassemble",
                "in_channels": in_ch,
                "out_channels": [o],
            }));
            let mut ins: Vec<Receiver<Message>> = Vec::new();
            for e in &re.inputs {
                ins.push(take_recv(&mut slots, *e)?);
            }
            let sel = take_recv(&mut slots, re.sel)?;
            let out = take_send(&mut slots, re.output)?;
            let hold_rank = re.in_stream_rank.min(255) as u8;
            program_builder.add_child(DfReassemble::new(
                ins,
                sel,
                out,
                re.partition_indices.clone(),
                re.idx_lo,
                re.idx_hi,
                hold_rank,
                id,
            ));
            continue;
        }

        if let Some(em) = n.as_any().downcast_ref::<GraphEagerMerge>() {
            if em.inputs.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "EagerMerge",
                    node_id: id,
                    inputs: em.inputs.len(),
                    outputs: outs.len(),
                });
            }
            let mut in_ch: Vec<u64> = em.inputs.iter().map(|e| dam_of(&slots, *e)).collect();
            for si in &em.selector_inputs {
                if let Some(ch) = si {
                    in_ch.push(dam_of(&slots, *ch));
                }
            }
            let o0 = dam_of(&slots, em.output);
            let o1 = dam_of(&slots, em.index_output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "EagerMerge",
                "in_channels": in_ch,
                "out_channels": [o0, o1],
            }));
            if em.selector_inputs.len() > 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "EagerMerge",
                    node_id: id,
                    inputs: em.selector_inputs.len(),
                    outputs: 2,
                });
            }
            let s0 = em.selector_inputs.get(0).copied().flatten();
            let s1 = em.selector_inputs.get(1).copied().flatten();
            let sel0 = match s0 {
                Some(ch) => Some(take_recv(&mut slots, ch)?),
                None => None,
            };
            let sel1 = match s1 {
                Some(ch) => Some(take_recv(&mut slots, ch)?),
                None => None,
            };
            let in0 = take_recv(&mut slots, em.inputs[0])?;
            let in1 = take_recv(&mut slots, em.inputs[1])?;
            let out_data = take_send(&mut slots, em.output)?;
            let out_index = take_send(&mut slots, em.index_output)?;
            let input_offsets = em.input_offsets.unwrap_or([0, 0]);
            let expect_selector = [s0.is_some(), s1.is_some()];
            let merge_rank = em.input_rank.min(255) as u8;
            program_builder.add_child(DfEagerMerge::new(
                merge_rank,
                in0,
                in1,
                sel0,
                sel1,
                out_data,
                out_index,
                input_offsets,
                expect_selector,
            ));
            continue;
        }

        if let Some(tr) = n.as_any().downcast_ref::<TiledReshape>() {
            let di = dam_of(&slots, tr.input);
            let mo = dam_of(&slots, tr.output);
            match tr.pad_stream {
                None => {
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "TiledReshape",
                        "in_channels": [di],
                        "out_channels": [mo],
                    }));
                    let rcv = take_recv(&mut slots, tr.input)?;
                    let snd = take_send(&mut slots, tr.output)?;
                    let chunk_u16 = u16::try_from(tr.chunk_size).expect("TiledReshape chunk_size fits in u16");
                    let num_cols = tiled_reshape_dim_u8(tr.rank_1_elements.clone(), "num_cols");
                    let num_rows = tiled_reshape_dim_u8(tr.rank_2_elements.clone(), "num_rows");
                    let pad_tile = tiled_reshape_pad_tile(tr.elem);
                    program_builder.add_child(DfTiledReshape::new(
                        chunk_u16,
                        num_cols,
                        num_rows,
                        pad_tile,
                        rcv,
                        snd,
                    ));
                }
                Some(pad) => {
                    let dp = dam_of(&slots, pad);
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "TiledReshape",
                        "in_channels": [di],
                        "out_channels": [mo, dp],
                    }));
                    let rcv = take_recv(&mut slots, tr.input)?;
                    let (s_reshape, r_reshape) = program_builder.bounded(cfg.channel_capacity);
                    let (s_pad, r_pad) = program_builder.bounded(cfg.channel_capacity);
                    program_builder.add_child(DfBroadcast::new(
                        vec![true, true],
                        rcv,
                        vec![s_reshape, s_pad],
                    ));
                    let snd_main = take_send(&mut slots, tr.output)?;
                    let chunk_u16 = u16::try_from(tr.chunk_size).expect("TiledReshape chunk_size fits in u16");
                    let num_cols = tiled_reshape_dim_u8(tr.rank_1_elements.clone(), "num_cols");
                    let num_rows = tiled_reshape_dim_u8(tr.rank_2_elements.clone(), "num_rows");
                    let pad_tile = tiled_reshape_pad_tile(tr.elem);
                    program_builder.add_child(DfTiledReshape::new(
                        chunk_u16,
                        num_cols,
                        num_rows,
                        pad_tile,
                        r_reshape,
                        snd_main,
                    ));
                    let snd_pad = take_send(&mut slots, pad)?;
                    program_builder.add_child(Passthrough::new(r_pad, snd_pad));
                }
            }
            continue;
        }

        if let Some(trs) = n.as_any().downcast_ref::<TiledRetileStreamify>() {
            // TODO(dfsim): trs.num_entries (physical input packing width - how many
            // physical-tile entries are bundled into each incoming stream element) is not
            // threaded through here. The `0` passed to DfTiledRetileStreamify::new below is
            // its unrelated `stage_filter` param; the runtime Context has no field or logic
            // for num_entries at all yet (see hwsim-df/operators/tiled_retile_streamify.rs).
            // Design + implement the runtime semantics before wiring trs.num_entries through.
            let di = dam_of(&slots, trs.input);
            let dout = dam_of(&slots, trs.output);
            if let Some(mask) = trs.filter_mask {
                let dm = dam_of(&slots, mask);
                df_nodes.push(json!({
                    "graph_node_id": id,
                    "operator": "TiledRetileStreamify",
                    "in_channels": [di, dm],
                    "out_channels": [dout],
                }));
                let mask_rcv = take_recv(&mut slots, mask)?;
                program_builder.add_child(DfPrinter::new_labeled(
                    mask_rcv,
                    cfg.df_printer_edge_labels.get(&mask).cloned(),
                ));
                let data = take_recv(&mut slots, trs.input)?;
                let out = take_send(&mut slots, trs.output)?;
                program_builder.add_child(DfTiledRetileStreamify::new(0, data, out));
            } else {
                df_nodes.push(json!({
                    "graph_node_id": id,
                    "operator": "TiledRetileStreamify",
                    "in_channels": [di],
                    "out_channels": [dout],
                }));
                let data = take_recv(&mut slots, trs.input)?;
                let out = take_send(&mut slots, trs.output)?;
                program_builder.add_child(DfTiledRetileStreamify::new(0, data, out));
            }
            continue;
        }

        if let Some(rs) = n.as_any().downcast_ref::<Reshape>() {
            let di = dam_of(&slots, rs.input);
            let dout = dam_of(&slots, rs.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Reshape",
                "in_channels": [di],
                "out_channels": [dout],
            }));
            let data = take_recv(&mut slots, rs.input)?;
            let out = take_send(&mut slots, rs.output)?;
            program_builder.add_child(DfReshape::new_with_padding(
                rs.split_dims[0] as u8, rs.chunk_sizes[0] as u16,
                rs.elem.map(|elem| tiled_reshape_pad_tile(Some(elem))), data, out));
            continue;
        }

        if let Some(pa) = n.as_any().downcast_ref::<IrParallelize>() {
            if pa.outputs.len() != pa.par_factor {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Parallelize",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let di = dam_of(&slots, pa.input);
            let out_d: Vec<u64> = pa.outputs.iter().map(|e| dam_of(&slots, *e)).collect();
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Parallelize",
                "in_channels": [di],
                "out_channels": out_d,
                "par_factor": pa.par_factor,
            }));
            let rcv = take_recv(&mut slots, pa.input)?;
            let mut snds: Vec<Sender<Message>> = Vec::new();
            for e in &pa.outputs {
                snds.push(take_send(&mut slots, *e)?);
            }
            let logical = parallelize_logical_tile_size(&pa.logical_tile_size, cfg.reader_dynamic_extent);
            program_builder.add_child(DfParallelize::new(
                rcv,
                snds,
                pa.par_factor,
                [logical.0, logical.1],
            ));
            continue;
        }

        if let Some(sp) = n.as_any().downcast_ref::<GraphStepParallelize>() {
            let parallel_factor = sp.outputs.len();
            if parallel_factor < 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "StepParallelize",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let di = dam_of(&slots, sp.input);
            let out_d: Vec<u64> = sp.outputs.iter().map(|e| dam_of(&slots, *e)).collect();
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "StepParallelize",
                "in_channels": [di],
                "out_channels": out_d,
                "rank": sp.rank,
                "switch_cycles": sp.switch_cycles,
            }));
            let rcv = take_recv(&mut slots, sp.input)?;
            let mut snds: Vec<Sender<Message>> = Vec::new();
            for e in &sp.outputs {
                snds.push(take_send(&mut slots, *e)?);
            }
            let rank_u8 = sp.rank.min(u8::MAX as usize) as u8;
            program_builder.add_child(DfStepParallelize::new(
                rcv,
                snds,
                parallel_factor,
                rank_u8,
                sp.switch_cycles.clone(),
            ));
            continue;
        }

        if let Some(sd) = n.as_any().downcast_ref::<GraphStepDeparallelize>() {
            let parallel_factor = sd.input.len();
            if parallel_factor < 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "StepDeparallelize",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let in_d: Vec<u64> = sd.input.iter().map(|e| dam_of(&slots, *e)).collect();
            let o = dam_of(&slots, sd.outputs);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "StepDeparallelize",
                "in_channels": in_d,
                "out_channels": [o],
                "rank": sd.rank,
                "switch_cycles": sd.switch_cycles,
            }));
            let mut recvs: Vec<Receiver<Message>> = Vec::new();
            for e in &sd.input {
                recvs.push(take_recv(&mut slots, *e)?);
            }
            let s = take_send(&mut slots, sd.outputs)?;
            let rank_u8 = sd.rank as u8;
            let switch_cycles = if sd.switch_cycles.is_empty() {
                vec![1; parallel_factor]
            } else {
                sd.switch_cycles.clone()
            };
            program_builder.add_child(DfStepDeparallelize::new(
                recvs,
                s,
                parallel_factor,
                rank_u8,
                switch_cycles,
            ));
            continue;
        }

        if let Some(dp) = n.as_any().downcast_ref::<IrDeparallelize>() {
            let pf = dp.inputs.len();
            if pf < 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Deparallelize",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let in_d: Vec<u64> = dp.inputs.iter().map(|e| dam_of(&slots, *e)).collect();
            let o = dam_of(&slots, dp.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Serialize",
                "note": "IR Deparallelize",
                "in_channels": in_d,
                "out_channels": [o],
                "parallel_factor": pf,
            }));
            let mut recvs: Vec<Receiver<Message>> = Vec::new();
            for e in &dp.inputs {
                recvs.push(take_recv(&mut slots, *e)?);
            }
            let s = take_send(&mut slots, dp.output)?;
            program_builder.add_child(DfSerialize::new(recvs, s, pf));
            continue;
        }

        if let Some(ro) = n.as_any().downcast_ref::<Rotate>() {
            if ro.outputs.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "Rotate",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let di = dam_of(&slots, ro.input);
            let o0 = dam_of(&slots, ro.outputs[0]);
            let o1 = dam_of(&slots, ro.outputs[1]);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Rotate",
                "in_channels": [di],
                "out_channels": [o0, o1],
            }));
            let rcv = take_recv(&mut slots, ro.input)?;
            let s0 = take_send(&mut slots, ro.outputs[0])?;
            let s1 = take_send(&mut slots, ro.outputs[1])?;
            program_builder.add_child(DfRotate::new(rcv, s0, s1));
            continue;
        }
        if let Some(flt) = n.as_any().downcast_ref::<FilterLastTile>() {
            if inps.len() != 1 || outs.len() != 1 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "FilterLastTile",
                    node_id: id,
                    inputs: inps.len(),
                    outputs: outs.len(),
                });
            }
            let i = dam_of(&slots, flt.input);
            let o = dam_of(&slots, flt.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "FilterLastTile",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let rcv = take_recv(&mut slots, flt.input)?;
            let snd = take_send(&mut slots, flt.output)?;
            program_builder.add_child(DfFilterLastTile::new(rcv, snd));
            continue;
        }

        return Err(PrepackDfSimError::UnknownOperator {
            node_id: id,
            inputs: inps.len(),
            outputs: outs.len(),
            kind: prepack_unhandled_kind(n.as_ref()),
        });
    }

    // Edges that appear as some node's input but never as any node's output (e.g. host/file
    // stimulus not modeled in this graph slice): drive a short burst of placeholder tiles so
    // attach completes and `run` can make progress.
    let producer_outputs: HashSet<ChannelID> =
        nodes.iter().flat_map(|n| n.get_outputs()).collect();
    let mut synth_orphan_inputs: HashSet<ChannelID> = HashSet::new();
    for n in nodes {
        for inp in n.get_inputs() {
            if producer_outputs.contains(&inp) {
                continue;
            }
            if !synth_orphan_inputs.insert(inp) {
                continue;
            }
            let dam = dam_of(&slots, inp);
            df_nodes.push(json!({
                "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                "operator": "SyntheticInputBurst",
                "in_channels": [],
                "out_channels": [dam],
                "tile_count": cfg.fallback_tile_count,
            }));
            let tile_data = synthetic_tile_data_for_orphan_input(inp, nodes);
            let snd = take_send(&mut slots, inp)?;
            program_builder.add_child(SyntheticTileBurst::new(
                cfg.fallback_tile_count,
                tile_data,
                snd,
            ));
        }
    }

    // Outputs with no downstream consumer: drain their recv half so attach does not
    // report a dangling channel.
    let mut orphan_outputs: HashSet<ChannelID> = HashSet::new();
    for n in nodes {
        for o in n.get_outputs() {
            if !consumer_inputs.contains(&o) {
                orphan_outputs.insert(o);
            }
        }
    }
    for edge in orphan_outputs {
        let recv_still_here = slots
            .get(&edge)
            .map(|h| h.recv.is_some())
            .unwrap_or(false);
        if !recv_still_here {
            continue;
        }
        let dam = dam_of(&slots, edge);
        df_nodes.push(json!({
            "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
            "operator": "OrphanOutPrinter",
            "in_channels": [dam],
            "out_channels": [],
        }));
        let drain = take_recv(&mut slots, edge)?;
        program_builder.add_child(DfPrinter::new_labeled(
            drain,
            cfg.df_printer_edge_labels.get(&edge).cloned(),
        ));
    }

    for (edge, h) in &slots {
        if h.send.is_some() || h.recv.is_some() {
            return Err(PrepackDfSimError::DanglingChannel {
                edge: *edge,
                port_refs: dangling_edge_port_refs(nodes, *edge),
            });
        }
    }

    if let Ok(path) = std::env::var("HWSIM_DF_GRAPH_JSON") {
        let path = path.trim();
        if !path.is_empty() {
            let mut doc = json!({
                "edges": edge_table,
                "nodes": df_nodes,
                "trace_hint": "Run with HWSIM_DF_TRACE=jsonl; field `ch` matches `dam_ch` here.",
            });
            if let Some(hts) = cfg.physical_tile_size {
                doc["physical_tile_size"] = json!(hts);
            }
            if let Ok(s) = serde_json::to_string_pretty(&doc) {
                let _ = std::fs::write(path, s);
            }
        }
    }

    Ok(())
}

/// Run a program that was populated (e.g. by [`attach_prepack_df_simulation`]).
///
/// Without full credit modeling the graph rarely terminates on its own (many contexts
/// wait forever for channels that never close).  Set `HWSIM_DF_SIM_TIMEOUT_SECS` to a
/// positive integer to fail after that many wall-clock seconds, keeping whatever trace
/// was captured.  Default: **15 seconds**.  Set to `0` to run without a deadline.
pub fn run_prepack_df_simulation<'a>(
    program_builder: ProgramBuilder<'a>,
) -> Result<Option<u64>, String> {
    let timeout_secs: u64 = std::env::var("HWSIM_DF_SIM_TIMEOUT_SECS")
        .ok()
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(15);

    let initialized = program_builder
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .map_err(|error| format!("DF simulation initialization failed: {error}"))?;

    let (finished, completion) = std::sync::mpsc::channel::<()>();
    if timeout_secs > 0 {
        std::thread::spawn(move || {
            if matches!(
                completion.recv_timeout(std::time::Duration::from_secs(timeout_secs)),
                Err(std::sync::mpsc::RecvTimeoutError::Timeout)
            ) {
                eprintln!(
                    "[hwsim-df] simulation deadline ({timeout_secs}s) reached; \
                     incomplete trace retained, simulation failed."
                );
                std::process::exit(124);
            }
        });
    }

    let executed = initialized.run(RunOptions::default());
    let _ = finished.send(());
    if !executed.passed() {
        return Err(executed.run_failures(|failures| format!("DF simulation failed: {failures:?}")));
    }
    Ok(executed.elapsed_cycles())
}

#[cfg(test)]
mod simulation_failure_tests {
    use super::*;

    #[context_macro]
    struct FailingContext {}

    impl Context for FailingContext {
        fn init(&mut self) {}
        fn run(&mut self) { panic!("intentional regression failure"); }
    }

    #[test]
    fn prepack_simulation_reports_context_failures() {
        let mut builder = ProgramBuilder::default();
        builder.add_child(FailingContext { context_info: ContextInfo::default() });
        let error = run_prepack_df_simulation(builder).expect_err("failed context must fail simulation");
        assert!(error.contains("SimulationError"), "{error}");
    }
}

#[context_macro]
struct SyntheticTileBurst {
    remaining: usize,
    tile_data: u128,
    out: Sender<Message>,
}

impl SyntheticTileBurst {
    fn new(count: usize, tile_data: u128, out: Sender<Message>) -> Self {
        let s = Self {
            remaining: count,
            tile_data,
            out,
            context_info: ContextInfo::default(),
        };
        s.out.attach_sender(&s);
        s
    }
}

impl Context for SyntheticTileBurst {
    fn init(&mut self) {}

    fn run(&mut self) {
        if self.remaining == 0 {
            enqueue_now(&self.time, &self.out, Message::End);
            self.time.incr_cycles(1);
            return;
        }
        for _ in 0..self.remaining {
            enqueue_now(
                &self.time,
                &self.out,
                Message::Tile(TaggedTile {
                    tile: Tile {
                        data: self.tile_data,
                     ..Default::default() },
                    st: 0,
                    t_st: 0,
                }),
            );
            self.time.incr_cycles(1);
        }
        enqueue_now(&self.time, &self.out, Message::End);
        self.time.incr_cycles(1);
    }
}

#[cfg(test)]
mod map_ops_tests {
    use super::{map_ops_json, operation_label};
    use crate::compiler::graph::{
        function::{BaseOp, Operation, TypelessFunction, ValueType},
        nodes::Map,
        tile::SymTileDim,
    };
    use dam::channel::ChannelID;

    #[test]
    fn operation_label_matmul_t_and_mul() {
        let matmul_t = Operation::MatmulT(
            BaseOp::Variable(0, ValueType::Float),
            BaseOp::Variable(1, ValueType::Float),
        );
        assert_eq!(operation_label(&matmul_t), "MatmulT");
        let mul = Operation::Mul(
            BaseOp::Variable(0, ValueType::Float),
            BaseOp::Variable(1, ValueType::Float),
        );
        assert_eq!(operation_label(&mul), "Mul");
    }

    #[test]
    fn map_ops_json_fused_chain() {
        let func = TypelessFunction {
            operations: vec![
                (
                    Operation::Mul(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                ),
                (
                    Operation::Add(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                ),
            ],
            n_inputs: 2,
            n_outputs: 1,
        };
        let m = Map::new_with_tile_size(vec![], ChannelID::new(), func, [
            SymTileDim::Static(16),
            SymTileDim::Static(16),
        ]);
        assert_eq!(map_ops_json(&m), vec!["Mul", "Add"]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::FilterLastTile;
    use dam::channel::ChannelID;
    use dam::simulation::ProgramBuilder;

    #[test]
    fn test_prepack_filter_last_tile_attachment() {
        // Create a simple graph with FilterLastTile node
        let input_edge = ChannelID::new();
        let output_edge = ChannelID::new();
        let flt = FilterLastTile::new(input_edge, output_edge);

        let nodes: Vec<Box<dyn crate::compiler::graph::nodes::Node>> = vec![Box::new(flt)];

        let mut pb = ProgramBuilder::default();
        let cfg = PrepackDfSimConfig::default();

        // Attach should succeed for a valid single-input single-output FilterLastTile node
        let result = attach_prepack_df_simulation(&mut pb, &nodes, cfg);
        assert!(result.is_ok(), "attach_prepack_df_simulation failed: {:?}", result.err());
    }

    #[test]
    fn test_filter_last_tile_end_to_end() {
        use crate::proto_driver::proto_headers::step_perf_ir_proto::{
            operation::OpType, data_type, DataType, F32, FilterLastTile as ProtoFilterLastTile,
            Operation, OffChipStore, ProgramGraph, SelectGen,
        };
        use crate::step_perf_parser::parse_to_nodes_graph;
        use crate::compiler::passes::downtiler::Downtiler;

        // Create a protobuf with SelectGen (producer) and FilterLastTile (consumer)
        let select_gen_op = SelectGen {
            npy_path: "test.npy".to_string(),
            is_multihot: false,
            dtype: Some(DataType {
                r#type: Some(data_type::Type::F32(F32 {
                    row_size: Some(crate::proto_driver::proto_headers::step_perf_ir_proto::f32::RowSize::RowStatic(16)),
                    col_size: Some(crate::proto_driver::proto_headers::step_perf_ir_proto::f32::ColSize::ColStatic(16)),
                })),
            }),
            tensor_shape_tiled: vec![1],
        };

        let producer_operation = Operation {
            id: 0,
            op_type: Some(OpType::SelectGen(select_gen_op)),
            out_stream_shape: vec![],
            group_id: 0,
            name: "test_select_gen".to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };

        // Create FilterLastTile operation that consumes output of producer
        let filter_last_tile_op = ProtoFilterLastTile {
            seq_len_id: 0,
            seq_len_stream_idx: Some(0),
        };

        let filter_operation = Operation {
            id: 1,
            op_type: Some(OpType::FilterLastTile(filter_last_tile_op)),
            out_stream_shape: vec![],
            group_id: 0,
            name: "test_filter_last_tile".to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };

        // Sink for FilterLastTile's output -- without a real consumer, the
        // parser's dead-producer elimination pass (unused-output nodes get
        // pruned to a fixed point, see `parse_to_nodes_graph_inner`) treats
        // FilterLastTile, and then SelectGen behind it, as dead and removes
        // both. Every real FilterLastTile use has a downstream consumer;
        // this sink just makes the synthetic test graph match that reality.
        let store_op = OffChipStore {
            input_id: 1,
            stream_idx: Some(0),
            tensor_shape_tiled: vec![1],
            store_path: None,
            tile_row: 16,
            tile_col: 16,
            dtype: Some(DataType {
                r#type: Some(data_type::Type::F32(F32 {
                    row_size: Some(crate::proto_driver::proto_headers::step_perf_ir_proto::f32::RowSize::RowStatic(16)),
                    col_size: Some(crate::proto_driver::proto_headers::step_perf_ir_proto::f32::ColSize::ColStatic(16)),
                })),
            }),
            par_dispatch: 1,
        };

        let store_operation = Operation {
            id: 2,
            op_type: Some(OpType::OffChipStore(store_op)),
            out_stream_shape: vec![],
            group_id: 0,
            name: "test_off_chip_store".to_string(),
            parallel_factor: 1,
            chiplet_placement: None,
        };

        let program_graph = ProgramGraph {
            operators: vec![producer_operation, filter_operation, store_operation],
            name: "test_graph".to_string(),
            phases: vec![],
        };

        // Step 1: Parse the proto to nodes graph
        let mut nodes = parse_to_nodes_graph(&program_graph);
        assert_eq!(
            nodes.len(),
            3,
            "Expected 3 nodes (SelectGen + FilterLastTile + OffChipStore) after parsing"
        );

        // Verify FilterLastTile node exists after parsing
        let flt_before = nodes
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<FilterLastTile>());
        assert!(
            flt_before.is_some(),
            "FilterLastTile node should exist after parsing"
        );

        // Step 2: Run through downtiler
        let physical_tile_size = 16;
        nodes = Downtiler::downtile(nodes, physical_tile_size);
        assert!(
            !nodes.is_empty(),
            "Downtiler should produce non-empty graph"
        );

        // Verify FilterLastTile node still exists after downtiling
        let flt_after_downtile = nodes
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<FilterLastTile>());
        assert!(
            flt_after_downtile.is_some(),
            "FilterLastTile node should exist after downtiling"
        );

        // Step 3: Attach prepack_df_sim
        let mut pb = ProgramBuilder::default();
        let cfg = PrepackDfSimConfig::default();
        let result = attach_prepack_df_simulation(&mut pb, &nodes, cfg);
        assert!(
            result.is_ok(),
            "attach_prepack_df_simulation should succeed: {:?}",
            result.err()
        );

        // Step 4: Verify FilterLastTile node persists after attachment
        // (The attachment should not have removed or transformed the FilterLastTile node)
        let flt_after_attach = nodes
            .iter()
            .find_map(|n| n.as_any().downcast_ref::<FilterLastTile>());
        assert!(
            flt_after_attach.is_some(),
            "FilterLastTile node should exist after attachment"
        );
    }
}

#[cfg(test)]
mod shuffle_selector_tests {
    use super::*;
    #[test]
    fn shuffle_bucket_index_conversion_roundtrip_includes_high_bit() {
        for index in [0, 1, 7, 63, 64, 127] {
            let mask = Tile { data: 1u128 << index , ..Default::default() };
            let scalar = multihot_to_u64(mask);
            assert_eq!(scalar.data, index as u128);
            assert_eq!(u64_to_multihot(scalar), mask);
        }
    }
}

#[cfg(test)]
mod scalar_metadata_tests {
    use super::*;
    use crate::compiler::graph::function::TypelessFunction;
    fn map(op: Operation, size: usize, n_inputs: usize) -> Map {
        Map::new_with_tile_size((0..n_inputs).map(|_|ChannelID::new()).collect(),ChannelID::new(),
            TypelessFunction {operations:vec![(op,vec![0])],n_inputs,n_outputs:1},
            [SymTileDim::Static(size),SymTileDim::Static(size)])
    }
    #[test]
    fn scalar_metadata_dispatch_preserves_tensor_stubs() {
        let mul = Operation::Mul(BaseOp::Variable(0,ValueType::UInt),BaseOp::Constant(Value::UInt(4)));
        assert_eq!(scalar_unary_op(&map(mul.clone(),1,1)),Some(ScalarUnaryOp::MulConstant(4)));
        assert_eq!(scalar_unary_op(&map(mul,16,1)),None);
        let float = Operation::Mul(BaseOp::Variable(0,ValueType::Float),BaseOp::Constant(Value::Float(4.0)));
        assert_eq!(scalar_unary_op(&map(float,1,1)),None);
        let to_const = Operation::ToConstInt(BaseOp::Constant(Value::UInt(7)));
        assert_eq!(scalar_unary_op(&map(to_const,1,1)),Some(ScalarUnaryOp::ToConst(7)));
        let add = Operation::Add(BaseOp::Variable(0,ValueType::UInt),BaseOp::Variable(1,ValueType::UInt));
        assert!(scalar_binary_add(&map(add.clone(),1,2)));
        assert!(!scalar_binary_add(&map(add,16,2)));
        assert_eq!(scalar_add_u64(Tile {data:28, ..Default::default() },Tile {data:7, ..Default::default() }).data,35);
        assert_eq!(scalar_add_u64(Tile {data:u64::MAX as u128, ..Default::default() },Tile {data:1, ..Default::default() }).data,0);
    }
}
