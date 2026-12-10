//! Load the MoE Mixtral protobuf graph and emit Graphviz DOT for inspection (same idea as attention examples).

use dam::channel::ChannelID;

use crate::compiler::{
    dot::graph_dot::DotGenerator,
    graph::{
        nodes::{next_id, Accum, Bufferize, Broadcast, Node, Reassemble},
        tile::SymTileDim,
    },
    passes::{
        broadcast_to_tree::BroadcastToTreePass,
        downtiler::Downtiler,
        exp_silu_pass::SiluToExpPass,
        exp_taylor_pass::ExpToTaylorPass,
        moe_accelerator_placement::annotate_mixtral_moe_accelerator_placement,
        partition_to_tree::PartitionToTreePass,
        eager_merge_to_tree::EagerMergeToTreePass,
        reassemble_to_tree::ReassembleToTreePass,
    },
};
use crate::simple_step_perf_parser::load_graph_before_downtile_with_groups;

/// Default paths relative to the workspace root (`CARGO_MANIFEST_DIR`).
pub const DEFAULT_PB: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/examples/smallermixtral_32/graph_moe_32.pb"
);
pub const DEFAULT_DOT_OUT: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/examples/smallermixtral_32/graph_moe_32_pre_downtile.dot"
);
/// Same graph with nodes filled by protobuf phase ([`crate::compiler::graph::nodes::NodeMeta::context`] / `group_id`).
pub const DEFAULT_DOT_PHASES_OUT: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/examples/smallermixtral_32/graph_moe_32_pre_downtile_phases.dot"
);
/// After downtile + cleanup passes (`par_factor=1`, hardware tile 16), plain labels.
pub const DEFAULT_DOT_P1_POST_PASSES: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/examples/smallermixtral_32/graph_moe_32_p1_post_passes.dot"
);
/// Same with phase fill colors.
pub const DEFAULT_DOT_P1_POST_PASSES_PHASES: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/examples/smallermixtral_32/graph_moe_32_p1_post_passes_phases.dot"
);

/// Decode `graph_moe_32.pb`, run pre-downtile lowering, write a DOT graph.
///
/// Loads with [`load_graph_before_downtile_with_groups`] so `group_id` is stamped as
/// [`crate::compiler::graph::nodes::NodeMeta::context`] (required for phase-colored output).
///
/// `only_struct_names` matches other examples: `true` keeps labels readable.
pub fn write_pre_downtile_dot(pb_path: &str, dot_path: &str, only_struct_names: bool) -> usize {
    let (nodes, _op_groups) = load_graph_before_downtile_with_groups(pb_path);
    let n = nodes.len();
    DotGenerator::write_dot_graph(&nodes, None, dot_path, only_struct_names);
    n
}

/// Same graph as [`write_pre_downtile_dot`], written to a second path (historically phase-colored DOT;
/// current [`DotGenerator`] emits the same structure as [`write_pre_downtile_dot`]).
pub fn write_pre_downtile_dot_phases(pb_path: &str, dot_path: &str, only_struct_names: bool) -> usize {
    let (nodes, _op_groups) = load_graph_before_downtile_with_groups(pb_path);
    let n = nodes.len();
    DotGenerator::write_dot_graph(&nodes, None, dot_path, only_struct_names);
    n
}

/// For each **direct** edge `Accum.output → Broadcast.input`, splice a rank-1 [`Bufferize`] with
/// token self-loop (`token_requests`=`token_outputs`), data in from the accum, data out to the broadcast.
///
/// Intended for the eight expert fan-out shards (MoE `graph_moe_32.pb`): the eight partition outputs each
/// have one accum feeding one broadcast with no node in between. Other graphs typically yield zero matches.
///
/// Insertions are applied **before** [`Downtiler::downtile`] so lowering sees the bufferizes.
pub fn insert_rank1_bufferize_direct_accum_to_broadcast(
    graph: Vec<Box<dyn Node>>,
) -> (Vec<Box<dyn Node>>, usize) {
    let mut graph = graph;
    let mut work: Vec<(usize, Box<dyn Node>)> = Vec::new();

    for cons_idx in 0..graph.len() {
        let ch = match graph[cons_idx].as_any().downcast_ref::<Broadcast>() {
            Some(b) => b.input,
            None => continue,
        };
        let prod_idx = graph.iter().enumerate().find_map(|(i, n)| {
            n.as_any()
                .downcast_ref::<Accum>()
                .filter(|a| a.output == ch)
                .map(|_| i)
        });
        let prod_idx = match prod_idx {
            Some(i) => i,
            None => continue,
        };

        let tile = graph[prod_idx]
            .get_tile_size()
            .or_else(|| graph[cons_idx].get_tile_size())
            .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);
        let meta = graph[prod_idx].get_meta();
        let ctx = meta.context;
        let out_shape = meta.out_shape.clone();

        let data_out = ChannelID::new();
        let tok_loop = ChannelID::new();
        let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![ch],
            vec![tok_loop],
            vec![tok_loop],
            vec![data_out],
            1,
            vec![],
            false,
            None,
            next_id(),
            tile,
        );
        buf.meta.context = ctx;
        buf.meta.out_shape = out_shape;

        let ok = graph[cons_idx].rewrite_source(ch, vec![data_out]);
        assert!(
            ok,
            "insert_rank1_bufferize: Broadcast at index {cons_idx} did not accept rewired input"
        );
        work.push((prod_idx, Box::new(buf)));
    }

    work.sort_by(|a, b| b.0.cmp(&a.0));
    let n_ins = work.len();
    for (prod_idx, buf) in work {
        graph.insert(prod_idx + 1, buf);
    }
    (graph, n_ins)
}

/// Splice a rank-1 inlined [`Bufferize`] on each **data** input of every [`Reassemble`]
/// (the `inputs` vector only — not `sel`), so producers feed `Bufferize → Reassemble`.
///
/// Used for phased compile: extra buffering immediately before merge. Applied **pre-downtile**.
pub fn insert_rank1_bufferize_before_reassemble_data_inputs(
    graph: Vec<Box<dyn Node>>,
) -> (Vec<Box<dyn Node>>, usize) {
    let mut graph = graph;
    let mut work: Vec<(usize, Box<dyn Node>)> = Vec::new();

    for cons_idx in 0..graph.len() {
        let data_inputs = match graph[cons_idx].as_any().downcast_ref::<Reassemble>() {
            Some(re) => re.inputs.clone(),
            None => continue,
        };
        for ch in data_inputs {
            let prod_idx = graph.iter().enumerate().find_map(|(i, n)| {
                n.get_outputs().iter().any(|o| *o == ch).then_some(i)
            });
            let prod_idx = match prod_idx {
                Some(i) => i,
                None => continue,
            };

            let tile = graph[prod_idx]
                .get_tile_size()
                .or_else(|| graph[cons_idx].get_tile_size())
                .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);
            let meta = graph[prod_idx].get_meta();
            let ctx = meta.context;
            let out_shape = meta.out_shape.clone();

            let data_out = ChannelID::new();
            let tok_loop = ChannelID::new();
            let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
                vec![ch],
                vec![tok_loop],
                vec![tok_loop],
                vec![data_out],
                1,
                vec![],
                false,
                None,
                next_id(),
                tile,
            );
            buf.meta.context = ctx;
            buf.meta.out_shape = out_shape;

            let ok = graph[cons_idx].rewrite_source(ch, vec![data_out]);
            assert!(
                ok,
                "insert bufferize before Reassemble: node {cons_idx} could not rewrite input"
            );
            work.push((prod_idx, Box::new(buf)));
        }
    }

    work.sort_by(|a, b| b.0.cmp(&a.0));
    let n_ins = work.len();
    for (prod_idx, buf) in work {
        graph.insert(prod_idx + 1, buf);
    }
    (graph, n_ins)
}

/// Downtile then run the same cleanup passes as the PB PnR test pipeline (`max_fan=3`).
/// `hardware_tile_size` is typically 16; `par_factor` matches attention `p1` / `p2` naming.
///
/// When `inject_accum_rank1_bufferize` is true (Mixtral expert fan-out), inserts rank-1 bufferizes on
/// direct Accum→Broadcast edges before downtiling; see [`insert_rank1_bufferize_direct_accum_to_broadcast`].
///
/// When `inject_pre_reassemble_rank1_bufferize` is true, adds rank-1 bufferizes on each [`Reassemble`]
/// data input (not `sel`); see [`insert_rank1_bufferize_before_reassemble_data_inputs`].
pub fn write_post_passes_dot(
    pb_path: &str,
    dot_path: &str,
    dot_path_phases: &str,
    hardware_tile_size: usize,
    par_factor: usize,
    only_struct_names: bool,
    inject_accum_rank1_bufferize: bool,
    inject_pre_reassemble_rank1_bufferize: bool,
) -> usize {
    let (mut nodes, _op_groups) = load_graph_before_downtile_with_groups(pb_path);
    if inject_accum_rank1_bufferize {
        let (g, _n_ins) = insert_rank1_bufferize_direct_accum_to_broadcast(nodes);
        nodes = g;
    }
    if inject_pre_reassemble_rank1_bufferize {
        let (g, _n_ins) = insert_rank1_bufferize_before_reassemble_data_inputs(nodes);
        nodes = g;
    }
    let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
    graph = SiluToExpPass::run(graph);
    graph = ExpToTaylorPass::run(graph);
    let max_fan = 3;
    graph = PartitionToTreePass::run(graph, max_fan);
    graph = ReassembleToTreePass::run(graph, max_fan);
    graph = EagerMergeToTreePass::run(graph, 2);
    graph = BroadcastToTreePass::run(graph, max_fan);
    if inject_accum_rank1_bufferize && inject_pre_reassemble_rank1_bufferize {
        let _ = annotate_mixtral_moe_accelerator_placement(&mut graph);
    }
    let n = graph.len();
    DotGenerator::write_dot_graph(&graph, None, dot_path, only_struct_names);
    DotGenerator::write_dot_graph(&graph, None, dot_path_phases, only_struct_names);
    n
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::Partition;
    use std::collections::{HashMap, HashSet, VecDeque};

    use dam::channel::ChannelID;

    fn build_post_passes_graph(
        pb_path: &str,
        hardware_tile_size: usize,
        par_factor: usize,
        inject_accum_rank1_bufferize: bool,
        inject_pre_reassemble_rank1_bufferize: bool,
    ) -> Vec<Box<dyn Node>> {
        let (mut nodes, _op_groups) = load_graph_before_downtile_with_groups(pb_path);
        if inject_accum_rank1_bufferize {
            let (g, _n_ins) = insert_rank1_bufferize_direct_accum_to_broadcast(nodes);
            nodes = g;
        }
        if inject_pre_reassemble_rank1_bufferize {
            let (g, _n_ins) = insert_rank1_bufferize_before_reassemble_data_inputs(nodes);
            nodes = g;
        }
        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);
        if inject_accum_rank1_bufferize && inject_pre_reassemble_rank1_bufferize {
            let _ = annotate_mixtral_moe_accelerator_placement(&mut graph);
        }
        graph
    }

    fn channel_producers(graph: &[Box<dyn Node>]) -> HashMap<ChannelID, usize> {
        let mut m = HashMap::new();
        for (i, n) in graph.iter().enumerate() {
            for o in n.get_outputs() {
                m.insert(o, i);
            }
        }
        m
    }

    fn channel_consumers(graph: &[Box<dyn Node>]) -> HashMap<ChannelID, Vec<usize>> {
        let mut m: HashMap<ChannelID, Vec<usize>> = HashMap::new();
        for (i, n) in graph.iter().enumerate() {
            for inp in n.get_inputs() {
                m.entry(inp).or_default().push(i);
            }
        }
        m
    }

    /// Nodes reachable forward from `start_channels` (follow edges producer → consumer).
    fn forward_nodes(
        graph: &[Box<dyn Node>],
        consumers: &HashMap<ChannelID, Vec<usize>>,
        start_channels: &[ChannelID],
    ) -> HashSet<usize> {
        let mut visited_ch = HashSet::new();
        let mut visited_n = HashSet::new();
        let mut stack: Vec<ChannelID> = start_channels.to_vec();
        while let Some(ch) = stack.pop() {
            if !visited_ch.insert(ch) {
                continue;
            }
            for &cons in consumers.get(&ch).into_iter().flatten() {
                visited_n.insert(cons);
                for o in graph[cons].get_outputs() {
                    stack.push(o);
                }
            }
        }
        visited_n
    }

    /// Nodes reachable backward from `end_channels` (consumer → producer).
    fn backward_nodes(
        graph: &[Box<dyn Node>],
        producers: &HashMap<ChannelID, usize>,
        end_channels: &[ChannelID],
    ) -> HashSet<usize> {
        let mut visited_ch = HashSet::new();
        let mut visited_n = HashSet::new();
        let mut stack: Vec<ChannelID> = end_channels.to_vec();
        while let Some(ch) = stack.pop() {
            if !visited_ch.insert(ch) {
                continue;
            }
            if let Some(&prod) = producers.get(&ch) {
                visited_n.insert(prod);
                for i in graph[prod].get_inputs() {
                    stack.push(i);
                }
            }
        }
        visited_n
    }

    /// Minimum hop count from any `Partition` output channel along channel edges
    /// (channel → consumer node → outgoing channels).
    fn channel_depth_from_partition_outputs(
        graph: &[Box<dyn Node>],
        consumers: &HashMap<ChannelID, Vec<usize>>,
    ) -> HashMap<ChannelID, usize> {
        let mut depth: HashMap<ChannelID, usize> = HashMap::new();
        let mut q = VecDeque::new();
        for n in graph.iter() {
            let Some(p) = n.as_any().downcast_ref::<Partition>() else {
                continue;
            };
            for &och in &p.outputs {
                if depth.insert(och, 0).is_none() {
                    q.push_back(och);
                }
            }
        }
        while let Some(ch) = q.pop_front() {
            let d = depth[&ch];
            for &cons in consumers.get(&ch).into_iter().flatten() {
                let nd = d.saturating_add(1);
                for o in graph[cons].get_outputs() {
                    if depth.get(&o).map_or(true, |&od| nd < od) {
                        depth.insert(o, nd);
                        q.push_back(o);
                    }
                }
            }
        }
        depth
    }

    #[test]
    fn mixtral_moe_parse_and_visualize_pre_downtile() {
        let n = write_pre_downtile_dot(DEFAULT_PB, DEFAULT_DOT_OUT, true);
        assert!(n > 0, "expected non-empty graph");
        let n2 = write_pre_downtile_dot_phases(DEFAULT_PB, DEFAULT_DOT_PHASES_OUT, true);
        assert_eq!(n, n2);
        eprintln!(
            "Wrote {} nodes to {} and {}",
            n,
            DEFAULT_DOT_OUT.trim_start_matches(concat!(env!("CARGO_MANIFEST_DIR"), "/")),
            DEFAULT_DOT_PHASES_OUT.trim_start_matches(concat!(env!("CARGO_MANIFEST_DIR"), "/"))
        );
    }

    #[test]
    fn mixtral_moe_downtile_p1_post_passes_dot() {
        let n = write_post_passes_dot(
            DEFAULT_PB,
            DEFAULT_DOT_P1_POST_PASSES,
            DEFAULT_DOT_P1_POST_PASSES_PHASES,
            16,
            1,
            true,
            true,
            true,
        );
        assert!(n > 0, "expected non-empty graph after downtile");
        eprintln!(
            "Post-passes (p1, expert Accum→buf→Broadcast + pre-Reassemble buf): {} nodes → {} and {}",
            n,
            DEFAULT_DOT_P1_POST_PASSES.trim_start_matches(concat!(env!("CARGO_MANIFEST_DIR"), "/")),
            DEFAULT_DOT_P1_POST_PASSES_PHASES.trim_start_matches(concat!(env!("CARGO_MANIFEST_DIR"), "/"))
        );
    }

    #[test]
    fn mixtral_inserts_eight_expert_bufferizes_pre_downtile() {
        let (nodes, _) = load_graph_before_downtile_with_groups(DEFAULT_PB);
        let (_, n) = insert_rank1_bufferize_direct_accum_to_broadcast(nodes);
        assert_eq!(n, 8, "graph_moe_32.pb should have eight direct Accum→Broadcast edges");
    }

    #[test]
    fn mixtral_inserts_eight_bufferizes_before_reassemble_pre_downtile() {
        let (nodes, _) = load_graph_before_downtile_with_groups(DEFAULT_PB);
        let (_, n) = insert_rank1_bufferize_before_reassemble_data_inputs(nodes);
        assert_eq!(
            n, 8,
            "graph_moe_32.pb Reassemble should have eight data inputs (expert streams)"
        );
    }

    /// Rank-1 bufferize earliest on each expert path after `Partition` fan-out (min depth from
    /// partition outputs) vs bufferize immediately before `Reassemble`: how many `Bufferize` nodes
    /// lie on *some* directed path between them (forward ∩ backward reachability in the DAG).
    #[test]
    fn mixtral_bufferize_count_on_path_partition_buf_to_pre_reassemble_buf() {
        let graph = build_post_passes_graph(DEFAULT_PB, 16, 1, true, true);
        let producers = channel_producers(&graph);
        let consumers = channel_consumers(&graph);
        let ch_depth = channel_depth_from_partition_outputs(&graph, &consumers);

        let mut pre_reassemble_buf: Vec<(usize, ChannelID)> = Vec::new();
        for (i, n) in graph.iter().enumerate() {
            let Some(buf) = n.as_any().downcast_ref::<Bufferize>() else {
                continue;
            };
            let Some(&ch_out) = buf.data_outputs.first() else {
                continue;
            };
            let Some(cons_list) = consumers.get(&ch_out) else {
                continue;
            };
            if cons_list.iter().any(|&c| {
                graph[c]
                    .as_any()
                    .downcast_ref::<Reassemble>()
                    .is_some()
            }) {
                let Some(&ch_in) = buf.data_inputs.first() else {
                    continue;
                };
                pre_reassemble_buf.push((i, ch_in));
            }
        }
        assert_eq!(
            pre_reassemble_buf.len(),
            8,
            "expected eight Bufferize nodes feeding Reassemble data inputs"
        );

        let all_buf_out: Vec<(usize, ChannelID)> = graph
            .iter()
            .enumerate()
            .filter_map(|(i, n)| {
                n.as_any()
                    .downcast_ref::<Bufferize>()
                    .and_then(|b| b.data_outputs.first().copied().map(|o| (i, o)))
            })
            .collect();

        let mut counts = Vec::new();
        for (e_idx, ch_end) in pre_reassemble_buf {
            let bwd = backward_nodes(&graph, &producers, &[ch_end]);
            let mut best: Option<(usize, ChannelID, usize)> = None;
            for &(b_idx, ch_out) in &all_buf_out {
                if !bwd.contains(&b_idx) {
                    continue;
                }
                let Some(&d) = ch_depth.get(&ch_out) else {
                    continue;
                };
                let fwd = forward_nodes(&graph, &consumers, &[ch_out]);
                if !fwd.contains(&e_idx) {
                    continue;
                }
                match best {
                    None => best = Some((b_idx, ch_out, d)),
                    Some((_, _, bd)) if d < bd => best = Some((b_idx, ch_out, d)),
                    _ => {}
                }
            }
            let Some((s_idx, ch_start, _d)) = best else {
                panic!("no earliest-on-branch Bufferize for pre-Reassemble {e_idx}");
            };

            let fwd = forward_nodes(&graph, &consumers, &[ch_start]);
            let bwd2 = backward_nodes(&graph, &producers, &[ch_end]);
            let on_path: HashSet<_> = fwd.intersection(&bwd2).copied().collect();
            let n_buf = on_path
                .iter()
                .filter(|&&idx| graph[idx].as_any().downcast_ref::<Bufferize>().is_some())
                .count();
            counts.push((s_idx, e_idx, on_path.len(), n_buf));
        }

        let first_buf = counts[0].3;
        assert!(
            counts.iter().all(|(_, _, _, nb)| *nb == first_buf),
            "all eight expert branches should agree; got {:?}",
            counts
                .iter()
                .map(|(_, _, _, nb)| *nb)
                .collect::<Vec<_>>()
        );
        // Inclusive of the two anchor bufferizes (expert-branch + pre-Reassemble).
        assert_eq!(first_buf, 11);
    }

    #[test]
    fn mixtral_moe_accelerator_placement_metadata() {
        let mut graph = build_post_passes_graph(DEFAULT_PB, 16, 1, true, true);
        let r = crate::compiler::passes::moe_accelerator_placement::annotate_mixtral_moe_accelerator_placement(
            &mut graph,
        );
        let Some((n_bridge, n_merge)) = r else {
            panic!("expected MoE annotation on graph_moe_32.pb post-passes graph");
        };
        assert_eq!(n_bridge, 8);
        assert!(n_merge > 0, "merge subtree should tag Reassemble+downstream nodes");

        use crate::compiler::passes::moe_accelerator_placement::MOE_BRIDGE_PLACEMENT_GROUP_BASE;
        let mut bridge_pgs = std::collections::HashSet::new();
        for n in &graph {
            let m = n.get_meta();
            if m.placement_group.map_or(false, |pg| {
                (MOE_BRIDGE_PLACEMENT_GROUP_BASE..MOE_BRIDGE_PLACEMENT_GROUP_BASE + 8).contains(&pg)
            }) {
                bridge_pgs.insert(m.placement_group.unwrap());
            }
        }
        assert_eq!(bridge_pgs.len(), 8, "eight distinct bridge placement_groups");

        let merge_marked = graph.iter().filter(|n| n.get_meta().merge_isolated_region).count();
        assert_eq!(merge_marked, n_merge);
    }
}
