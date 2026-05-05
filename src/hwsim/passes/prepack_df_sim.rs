//! Pre-packing **decoupled** DAM simulation over [`crate::hwsim::hwsim_df`] message types.
//!
//! Runs on the same graph shape as packing (after downtiler + tree passes), **without**
//! [`crate::hwsim::passes::packed_codegen`] / fabric synthesis. Intended as a fast sanity check
//! that the streaming graph can be scheduled in DAM before expensive backend steps.
//!
//! ## Environment hooks
//! - `HWSIM_PREPACK_DF_SIM=1` — `prepare_graph_for_packing` in `crate::simple_step_perf_parser` attaches a program.
//! - `HWSIM_PREPACK_DF_SIM_RUN=1` (or any non-empty truthy string except `0`/`false`) — after attach,
//!   run `initialize` + `run`. **Default in `run_phased_hwsim_df_sim` is attach-only** (no run):
//!   placeholder tile/`Ref` semantics usually do **not** drive the graph to completion, so `run`
//!   can block indefinitely until every DAM context returns.
//! - `HWSIM_DF_GRAPH_JSON=<path>` — write a DAG description (DAM `dam_ch` ids) for `tools/visualize_df_sim.py` at the repo root.
//! - `HWSIM_DF_TRACE` / `HWSIM_DF_TRACE_FILE` — see [`crate::hwsim::hwsim_df::operators::trace`].
//!
//! ## Limitations (v1)
//! - **Tile payload**: [`crate::hwsim::hwsim_df::data::Tile`] carries a 128-bit `data` field. **Linear address
//!   readers** optionally load `{file_path_id}.hex` (one hex word per line) when `file_path_id != 0`.
//!   **Partition** uses **multi-hot** masks in `Tile.data` (each set bit selects an output).
//!   **Reassemble** expects a **one-hot** selector (`Tile.data`).
//!   Other ops often still use zero payloads where modeled as stubs ([`UnaryMap`], etc.).
//! - **Subset of ops**: unlisted node types become [`crate::hwsim::hwsim_df::operators::Passthrough`] only when they are **single-input single-output**; otherwise attach fails with [`PrepackDfSimError::UnsupportedTopology`].
//! - **`Map`**: unary uses [`UnaryMap`]; two inputs use a stub [`BinaryMap`] (first tile only).
//! - **`Accum`** (single input stream): [`crate::hwsim::hwsim_df::operators::Accum`] with the same placeholder merge as other pre-pack stubs on empty [`Tile`] payloads.

use std::collections::{HashMap, HashSet};

use serde_json::json;

use dam::{
    channel::{ChannelID, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
    structures::ContextInfo,
};

use crate::hwsim::{
    graph::{
        nodes::{
            Accum as GraphAccum, AccumBigTile, AddressReader, AddressReaderRef, AddressWriter,
            Broadcast as GraphBroadcast,
            Bufferize, EagerMerge as GraphEagerMerge, ExpandRef as GraphExpandRef, Flatten, Map,
            MatmulT, Node,
            ParallelSync as GraphParallelSync, Partition as GraphPartition, Printer, Promote,
            PromoteOuter as GraphPromoteOuter, RandomAddressReader, Repeat, RepeatRef,
            RepeatStatic as GraphRepeatStatic, Reassemble as GraphReassemble, Rotate,
            SelectGen, TiledReshape, TiledRetileStreamify,
        },
    },
    hwsim_df::{
        data::{Message, TaggedTile, Tile},
        BufferNode,
        operators::{
            helpers::enqueue_now,
            trace::dam_channel_index,
            Accum as DfAccum,
            AccumBigTile as DfAccumBigTile,
            BinaryMap as DfBinaryMap,
            Broadcast as DfBroadcast,
            EagerMerge as DfEagerMerge,
            ExpandRef as DfExpandRef,
            Flatten as DfFlatten,
            ParallelSync as DfParallelSync,
            Partition as DfPartition,
            Passthrough,
            Printer as DfPrinter,
            Promote as DfPromote,
            PromoteOuter as DfPromoteOuter,
            RepeatRef as DfRepeatRef,
            RepeatStatic as DfRepeatStatic,
            Reassemble as DfReassemble,
            DynamicAddressReader, LinearAddressReader, RandomAddressReaderSim,
            UnaryMap,
            Rotate as DfRotate,
            TiledReshape as DfTiledReshape,
            TiledRetileStreamify as DfTiledRetileStreamify,
        },
    },
};

use super::prepack_reader_plan::{validate_reader_shape, ReaderPlanError};

/// `Tile.data` for [`SyntheticTileBurst`] on an orphan edge: plain zeros are invalid on
/// **Partition** / **Reassemble** selector ports (see `one_hot_routing` / DF operators).
fn synthetic_tile_data_for_orphan_input(edge: ChannelID, nodes: &[Box<dyn Node>]) -> u128 {
    for n in nodes {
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

/// Configuration for [`attach_prepack_df_simulation`].
#[derive(Clone, Debug)]
pub struct PrepackDfSimConfig {
    /// Bounded channel depth between DF contexts.
    pub channel_capacity: usize,
    /// Reserved for future synthetic token sources (e.g. bootstrapping an orphan trigger edge).
    pub fallback_tile_count: usize,
    /// Extent used for [`crate::hwsim::graph::tile::SymTileDim::Dynamic`] axes when planning reader streams.
    pub reader_dynamic_extent: usize,
    /// Upper bound on linear reader burst length (product of static/dynamic extents); attach fails above this.
    pub max_reader_tiles: usize,
}

impl Default for PrepackDfSimConfig {
    fn default() -> Self {
        Self {
            channel_capacity: 1024,
            fallback_tile_count: 4,
            reader_dynamic_extent: 8,
            max_reader_tiles: 16 * 1024 * 1024,
        }
    }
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

fn identity_tile(t: Tile) -> Tile {
    t
}

/// Stub for dynamic [`Repeat`] / 2-input [`Map`]: advance both streams, pass first tile.
fn binary_stub_first_tile(a: Tile, _b: Tile) -> Tile {
    a
}

/// For [`PrepackDfSimError::UnknownOperator`]: `dyn Node` erases concrete types for `type_name_of_val`.
fn prepack_unhandled_kind(n: &dyn Node) -> &'static str {
    if n.as_any().downcast_ref::<AccumBigTile>().is_some() {
        "AccumBigTile"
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
    nodes: &[Box<dyn crate::hwsim::graph::nodes::Node>],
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

fn validate_single_producer(nodes: &[Box<dyn crate::hwsim::graph::nodes::Node>]) -> Result<(), PrepackDfSimError> {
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

/// Build bounded `Message` channels for every edge, validate single-producer wiring, then attach
/// lightweight DF [`dam::context::Context`] children to `program_builder`.
///
/// Does **not** run the simulation; call [`run_prepack_df_simulation`] if desired.
pub fn attach_prepack_df_simulation<'a>(
    program_builder: &mut ProgramBuilder<'a>,
    nodes: &[Box<dyn crate::hwsim::graph::nodes::Node>],
    cfg: PrepackDfSimConfig,
) -> Result<(), PrepackDfSimError> {
    validate_single_producer(nodes)?;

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
            let i = dam_of(&slots, ar.input);
            let o = dam_of(&slots, ar.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "AddressReader",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let snd = take_send(&mut slots, ar.output)?;
            validate_reader_shape(
                &ar.out_shape_tiled,
                cfg.reader_dynamic_extent,
                cfg.max_reader_tiles,
            )
            .map_err(|e| PrepackDfSimError::ReaderTilePlan {
                operator: "AddressReader",
                node_id: id,
                err: e,
            })?;
            // `file_path_id == 0` is reserved in some graphs (no sidecar); otherwise load `{id}.hex`.
            let hex_path = (ar.file_path_id != 0)
                .then(|| std::path::PathBuf::from(format!("{}.hex", ar.file_path_id)));
            program_builder.add_child(LinearAddressReader::new(
                ar.out_shape_tiled.clone(),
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
                program_builder.add_child(DfPrinter::new(drain));
            }
            continue;
        }
        if let Some(ar) = n.as_any().downcast_ref::<AddressReaderRef>() {
            let i = dam_of(&slots, ar.input);
            let o = dam_of(&slots, ar.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "AddressReaderRef",
                "in_channels": [i],
                "out_channels": [o],
            }));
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
            program_builder.add_child(DynamicAddressReader::new(
                ar.out_shape_tiled.clone(),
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
                program_builder.add_child(DfPrinter::new(drain));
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
                program_builder.add_child(DfPrinter::new(drain));
            }
            continue;
        }
        if let Some(w) = n.as_any().downcast_ref::<AddressWriter>() {
            if w.get_inputs().len() == 1 && w.get_outputs().len() == 1 {
                let i = dam_of(&slots, w.input);
                let o = dam_of(&slots, w.output);
                df_nodes.push(json!({
                    "graph_node_id": id,
                    "operator": "AddressWriter",
                    "in_channels": [i],
                    "out_channels": [o],
                }));
                let rcv = take_recv(&mut slots, w.input)?;
                let snd = take_send(&mut slots, w.output)?;
                program_builder.add_child(Passthrough::new(rcv, snd));
                if !consumer_inputs.contains(&w.output) {
                    let o = dam_of(&slots, w.output);
                    df_nodes.push(json!({
                        "graph_node_id": take_df_viz_aux_id(&mut df_viz_aux_seq),
                        "operator": "OrphanOutPrinter",
                        "note": "AddressWriter output has no graph consumer",
                        "in_channels": [o],
                        "out_channels": [],
                    }));
                    let drain = take_recv(&mut slots, w.output)?;
                    program_builder.add_child(DfPrinter::new(drain));
                }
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

        if let Some(sg) = n.as_any().downcast_ref::<SelectGen>() {
            let i = dam_of(&slots, sg.input);
            let o = dam_of(&slots, sg.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "SelectGen",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let snd = take_send(&mut slots, sg.output)?;
            let drain = take_recv(&mut slots, sg.input)?;
            program_builder.add_child(DfPrinter::new(drain));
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
            let hex_path = (sg.file_path_id != 0)
                .then(|| std::path::PathBuf::from(format!("{}.hex", sg.file_path_id)));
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
                program_builder.add_child(DfPrinter::new(drain));
            }
            continue;
        }

        if let Some(abt) = n.as_any().downcast_ref::<AccumBigTile>() {
            if inps.len() != 2 || outs.len() != 2 {
                return Err(PrepackDfSimError::UnsupportedTopology {
                    node_type: "AccumBigTile",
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
                "operator": "AccumBigTile",
                "in_channels": [i0, i1],
                "out_channels": [o0, o1],
            }));
            let recv_ext = take_recv(&mut slots, abt.input_in)?;
            let send_ext = take_send(&mut slots, abt.sum)?;
            let recv_pmu = take_recv(&mut slots, abt.input_partial_sum)?;
            let send_pmu = take_send(&mut slots, abt.output_partial_sum)?;
            let rank = abt.rank.min(255) as u8;
            program_builder.add_child(DfAccumBigTile::new(
                rank,
                binary_stub_first_tile,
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

        // 2×2 MatmulT (no psum input; exactly one of a_out/b_out plus psum_out): use ParallelSync as
        // a same-arity barrier placeholder — not numerically correct GEMM.
        if let Some(mm) = n.as_any().downcast_ref::<MatmulT>() {
            if mm.psum_in.is_none() && inps.len() == 2 && outs.len() == 2 {
                let ia = dam_of(&slots, inps[0]);
                let ib = dam_of(&slots, inps[1]);
                let oa = dam_of(&slots, outs[0]);
                let ob = dam_of(&slots, outs[1]);
                df_nodes.push(json!({
                    "graph_node_id": id,
                    "operator": "MatmulT_stub_parallel_sync",
                    "in_channels": [ia, ib],
                    "out_channels": [oa, ob],
                }));
                let in_a = take_recv(&mut slots, inps[0])?;
                let in_b = take_recv(&mut slots, inps[1])?;
                let out_a = take_send(&mut slots, outs[0])?;
                let out_b = take_send(&mut slots, outs[1])?;
                panic!("MatmulT_stub_parallel_sync not implemented");
            }
            panic!("MatmulT_stub_parallel_sync not implemented");
        }

        if let Some(m) = n.as_any().downcast_ref::<Map>() {
            match m.inputs.len() {
                1 => {
                    let i = dam_of(&slots, m.inputs[0]);
                    let o = dam_of(&slots, m.output);
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Map",
                        "in_channels": [i],
                        "out_channels": [o],
                    }));
                    let rcv = take_recv(&mut slots, m.inputs[0])?;
                    let snd = take_send(&mut slots, m.output)?;
                    program_builder.add_child(UnaryMap::new(identity_tile, rcv, snd));
                }
                2 => {
                    let i0 = dam_of(&slots, m.inputs[0]);
                    let i1 = dam_of(&slots, m.inputs[1]);
                    let o = dam_of(&slots, m.output);
                    df_nodes.push(json!({
                        "graph_node_id": id,
                        "operator": "Map",
                        "in_channels": [i0, i1],
                        "out_channels": [o],
                    }));
                    let r0 = take_recv(&mut slots, m.inputs[0])?;
                    let r1 = take_recv(&mut slots, m.inputs[1])?;
                    let snd = take_send(&mut slots, m.output)?;
                    program_builder.add_child(DfBinaryMap::new(
                        binary_stub_first_tile,
                        Some(id as u64),
                        r0,
                        r1,
                        snd,
                    ));
                }
                n => return Err(PrepackDfSimError::MapArity(n)),
            }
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
            let i = dam_of(&slots, f.input);
            let o = dam_of(&slots, f.output);
            df_nodes.push(json!({
                "graph_node_id": id,
                "operator": "Flatten",
                "in_channels": [i],
                "out_channels": [o],
            }));
            let rcv = take_recv(&mut slots, f.input)?;
            let snd = take_send(&mut slots, f.output)?;
            let rank = f.ranks.first().copied().unwrap_or(0) as u8;
            program_builder.add_child(DfFlatten::new(rank, rcv, snd));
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
            program_builder.add_child(DfPrinter::new(rcv));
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

        if let Some(buf) = n.as_any().downcast_ref::<Bufferize>() {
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
                let rank = buf.rank.min(255) as u8;
                program_builder.add_child(BufferNode::new(
                    rank,
                    data_in,
                    data_out,
                    token_request,
                    token_response,
                ));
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
            let nrep = r.count as u8;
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
                hold_rank,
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
            for si in &em.selector_inputs {
                if let Some(ch) = si {
                    let dr = take_recv(&mut slots, *ch)?;
                    program_builder.add_child(DfPrinter::new(dr));
                }
            }
            let in0 = take_recv(&mut slots, em.inputs[0])?;
            let in1 = take_recv(&mut slots, em.inputs[1])?;
            let out_data = take_send(&mut slots, em.output)?;
            let out_index = take_send(&mut slots, em.index_output)?;
            let (s_fork, r_fork) = program_builder.bounded(cfg.channel_capacity);
            program_builder.add_child(DfEagerMerge::new(
                em.input_rank.min(255) as u8,
                in0,
                in1,
                s_fork,
            ));
            program_builder.add_child(DfBroadcast::new(
                vec![true, true],
                r_fork,
                vec![out_data, out_index],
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
                    program_builder.add_child(DfTiledReshape::new(
                        tr.chunk_size as u8,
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
                    program_builder.add_child(DfTiledReshape::new(
                        tr.chunk_size as u8,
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
                program_builder.add_child(DfPrinter::new(mask_rcv));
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
        program_builder.add_child(DfPrinter::new(drain));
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
            let doc = json!({
                "edges": edge_table,
                "nodes": df_nodes,
                "trace_hint": "Run with HWSIM_DF_TRACE=jsonl; field `ch` matches `dam_ch` here.",
            });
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
/// positive integer to abort after that many wall-clock seconds, keeping whatever trace
/// was captured.  Default: **15 seconds**.  Set to `0` to run without a deadline.
pub fn run_prepack_df_simulation<'a>(
    program_builder: ProgramBuilder<'a>,
) -> Result<Option<u64>, dam::simulation::InitializationError> {
    let timeout_secs: u64 = std::env::var("HWSIM_DF_SIM_TIMEOUT_SECS")
        .ok()
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(15);

    let initialized = program_builder
        .initialize(InitializationOptionsBuilder::default().build().unwrap())?;

    if timeout_secs > 0 {
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(timeout_secs);
        let flag = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let flag2 = flag.clone();
        std::thread::spawn(move || {
            let remaining = deadline.saturating_duration_since(std::time::Instant::now());
            std::thread::sleep(remaining);
            flag2.store(true, std::sync::atomic::Ordering::SeqCst);
            eprintln!(
                "[hwsim-df] simulation deadline ({timeout_secs}s) reached — \
                 trace captured so far is valid.  Exiting."
            );
            std::process::exit(0);
        });
        let _ = flag; // prevent drop until after run
    }

    let executed = initialized.run(RunOptions::default());
    Ok(executed.elapsed_cycles())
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
            return;
        }
        for i in 0..self.remaining {
            let last = i + 1 == self.remaining;
            enqueue_now(
                &self.time,
                &self.out,
                Message::Tile(TaggedTile {
                    tile: Tile {
                        data: self.tile_data,
                    },
                    st: 0,
                    end: last,
                }),
            );
            self.time.incr_cycles(1);
        }
    }
}
