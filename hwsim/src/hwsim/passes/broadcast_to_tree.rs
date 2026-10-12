// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{next_id, Broadcast, ChipletPlacement, Node, NodeID};

/// Receiver-side geometry for one ownership domain. Only explicitly declared
/// grids participate; operation IDs and execution contexts are not coordinates.
struct ReceiverGrid {
    rows: u32,
    cols: u32,
    owners: HashSet<u32>,
}

fn receiver_grids(nodes: &[Box<dyn Node>]) -> HashMap<u32, ReceiverGrid> {
    let mut result = HashMap::new();
    let mut invalid = HashSet::new();
    for owner in nodes.iter().filter_map(|n| n.get_meta().chiplet_placement) {
        if owner.grid_rows == 0 && owner.grid_cols == 0 {
            continue;
        }
        if owner.grid_rows == 0
            || owner.grid_cols == 0
            || owner.shard as u64 >= owner.grid_rows as u64 * owner.grid_cols as u64
        {
            invalid.insert(owner.domain);
            continue;
        }
        let grid = result.entry(owner.domain).or_insert_with(|| ReceiverGrid {
            rows: owner.grid_rows,
            cols: owner.grid_cols,
            owners: HashSet::new(),
        });
        if (grid.rows, grid.cols) != (owner.grid_rows, owner.grid_cols) {
            invalid.insert(owner.domain);
        }
        grid.owners.insert(owner.shard);
    }
    for domain in invalid {
        result.remove(&domain);
    }
    result
}

/// Resolve a receiving owner through a private unary adapter chain. This is a
/// placement hint only: no adapter is moved, retagged, duplicated or bypassed.
fn receiving_owner(
    edge: ChannelID,
    context: Option<usize>,
    nodes: &[Box<dyn Node>],
    consumers: &HashMap<ChannelID, Vec<usize>>,
) -> Option<ChipletPlacement> {
    let mut current = edge;
    let mut seen = HashSet::new();
    while seen.insert(current) {
        let indices = consumers.get(&current)?;
        if indices.len() != 1 {
            return None;
        }
        let node = &nodes[indices[0]];
        if node.get_meta().context != context {
            return None;
        }
        if let Some(owner) = node.get_meta().chiplet_placement {
            return Some(owner);
        }
        // Multi-input joins and forks cannot be assigned to one downstream owner.
        let outputs = node.get_outputs();
        if node.get_inputs().len() != 1 || outputs.len() != 1 {
            return None;
        }
        current = outputs[0];
    }
    None
}

pub struct BroadcastToTreePass {}

impl BroadcastToTreePass {
    pub fn run(nodes: Vec<Box<dyn Node>>, max_fanout: usize) -> Vec<Box<dyn Node>> {
        assert!(
            max_fanout >= 2,
            "broadcast tree fanout must be at least two"
        );
        let grids = receiver_grids(&nodes);
        let mut consumers: HashMap<ChannelID, Vec<usize>> = HashMap::new();
        for (i, node) in nodes.iter().enumerate() {
            for edge in node.get_inputs() {
                consumers.entry(edge).or_default().push(i);
            }
        }
        let receivers: HashMap<_, _> = nodes
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .flat_map(|bc| {
                bc.outputs.iter().filter_map(|&edge| {
                    receiving_owner(edge, bc.meta.context, &nodes, &consumers).map(|o| (edge, o))
                })
            })
            .collect();
        let mut distributed_roots = 0;
        let mut receiver_sites = 0;
        let mut occupied_ids: HashSet<NodeID> = nodes.iter().map(|node| node.get_id()).collect();
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(bc) = node.as_any().downcast_ref::<Broadcast>() {
                if let Some((tree, sites)) =
                    Self::distributed_tree(bc, max_fanout, &mut occupied_ids, &receivers, &grids)
                {
                    distributed_roots += 1;
                    receiver_sites += sites;
                    new_nodes.extend(tree);
                } else {
                    new_nodes.extend(Self::make_tree(bc, max_fanout, &mut occupied_ids));
                }
            } else {
                new_nodes.push(node);
            }
        }
        if distributed_roots != 0 {
            eprintln!("Distributed chiplet broadcasts: {distributed_roots} roots, {receiver_sites} receiving sites");
        }
        new_nodes
    }

    fn distributed_tree(
        node: &Broadcast,
        max_fanout: usize,
        occupied_ids: &mut HashSet<NodeID>,
        receivers: &HashMap<ChannelID, ChipletPlacement>,
        grids: &HashMap<u32, ReceiverGrid>,
    ) -> Option<(Vec<Box<dyn Node>>, usize)> {
        let mut domains: BTreeMap<u32, BTreeMap<u32, Vec<ChannelID>>> = BTreeMap::new();
        for &output in &node.outputs {
            if let Some(owner) = receivers.get(&output) {
                if grids.contains_key(&owner.domain) {
                    domains
                        .entry(owner.domain)
                        .or_default()
                        .entry(owner.shard)
                        .or_default()
                        .push(output);
                }
            }
        }
        let mut result = Vec::new();
        let mut root_outputs = node.outputs.clone();
        let mut sites = 0;
        let mut root_reused = false;
        for (domain, local_outputs) in domains {
            if local_outputs.len() < 2 {
                continue;
            }
            let grid = &grids[&domain];
            let source_owner = node.meta.chiplet_placement.filter(|o| o.domain == domain);
            let root_shard =
                source_owner.map_or_else(|| *local_outputs.keys().next().unwrap(), |o| o.shard);
            let mut members: HashSet<u32> = local_outputs.keys().copied().collect();
            members.insert(root_shard);
            // Do not introduce new ownership shards merely to bridge holes in a sparse grid.
            if !members.is_subset(&grid.owners) {
                continue;
            }
            let mut parents = HashMap::new();
            let mut queue = VecDeque::from([root_shard]);
            parents.insert(root_shard, root_shard);
            while let Some(shard) = queue.pop_front() {
                let (r, c) = (shard / grid.cols, shard % grid.cols);
                // Stable horizontal-then-vertical neighbor tree. On 1xN this is a chain.
                let adjacent = [
                    (c + 1 < grid.cols).then(|| shard + 1),
                    (r + 1 < grid.rows).then(|| shard + grid.cols),
                    (c > 0).then(|| shard - 1),
                    (r > 0).then(|| shard - grid.cols),
                ];
                for neighbor in adjacent.into_iter().flatten() {
                    if members.contains(&neighbor) && !parents.contains_key(&neighbor) {
                        parents.insert(neighbor, shard);
                        queue.push_back(neighbor);
                    }
                }
            }
            if parents.len() != members.len() {
                continue;
            }
            let original_count: usize = local_outputs.values().map(Vec::len).sum();
            let reuse_root = source_owner.is_some() && original_count == node.outputs.len();
            let injection = if reuse_root {
                node.input
            } else {
                let edge = ChannelID::new();
                crate::hwsim::graph::channel_provenance::inherit(node.input, edge);
                edge
            };
            let mut inputs = HashMap::from([(root_shard, injection)]);
            let mut ordered: Vec<_> = members.iter().copied().collect();
            ordered.sort_unstable();
            for &shard in &ordered {
                if shard == root_shard {
                    continue;
                }
                let edge = ChannelID::new();
                crate::hwsim::graph::channel_provenance::inherit(node.input, edge);
                inputs.insert(shard, edge);
            }
            let mut outputs = local_outputs;
            for &shard in &ordered {
                if shard != root_shard {
                    outputs
                        .entry(parents[&shard])
                        .or_default()
                        .push(inputs[&shard]);
                }
            }
            let original_outputs: HashSet<_> = node
                .outputs
                .iter()
                .copied()
                .filter(|e| receivers.get(e).is_some_and(|o| o.domain == domain))
                .collect();
            root_outputs.retain(|e| !original_outputs.contains(e));
            if !reuse_root {
                root_outputs.push(injection);
            }
            for shard in ordered {
                let is_original = reuse_root && shard == root_shard;
                let mut meta = node.meta.clone();
                if !is_original {
                    meta.chiplet_placement = Some(ChipletPlacement {
                        domain,
                        shard,
                        grid_rows: grid.rows,
                        grid_cols: grid.cols,
                    });
                    // An original root's cross-context tile pin is not a pin on newly created relays.
                    meta.placement_group = None;
                }
                let relay = Broadcast {
                    routing_anchor: is_original && node.routing_anchor,
                    input: inputs[&shard],
                    outputs: outputs.remove(&shard).unwrap_or_default(),
                    id: if is_original {
                        node.id
                    } else {
                        take_fresh_id(occupied_ids)
                    },
                    meta,
                    tile_size: node.tile_size.clone(),
                };
                result.extend(Self::make_tree(&relay, max_fanout, occupied_ids));
            }
            root_reused |= reuse_root;
            sites += members.len();
        }
        if sites == 0 {
            return None;
        }
        if !root_reused {
            let mut root = node.clone();
            root.outputs = root_outputs;
            root.routing_anchor |= root.outputs.len() == 1 && root.meta.placement_group.is_some();
            result.extend(Self::make_tree(&root, max_fanout, occupied_ids));
        }
        Some((result, sites))
    }

    fn make_tree(
        node: &Broadcast,
        max_fanout: usize,
        occupied_ids: &mut HashSet<NodeID>,
    ) -> Vec<Box<dyn Node>> {
        let mut outputs = node.outputs.clone();
        let mut nodes_vec = Vec::new();
        let tile_size = node.tile_size.clone();
        let meta = node.meta.clone();
        let input = node.input;

        while outputs.len() > max_fanout {
            let mut moved_outputs = Vec::new();
            for _ in 0..max_fanout {
                moved_outputs.push(outputs.remove(0));
            }
            let intermediate = ChannelID::new();
            // Relay in the broadcast tree carries the same logical stream as `input`.
            crate::hwsim::graph::channel_provenance::inherit(input, intermediate);
            outputs.push(intermediate);
            nodes_vec.push(Box::new(Broadcast {
                routing_anchor: false,
                input: intermediate,
                outputs: moved_outputs,
                id: take_fresh_id(occupied_ids),
                meta: meta.clone(),
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
        }
        nodes_vec.push(Box::new(Broadcast {
            routing_anchor: node.routing_anchor,
            input,
            outputs,
            // This is the logical root of the expanded operation, so retain
            // the original node's identity while relays receive fresh IDs.
            id: node.id,
            meta,
            tile_size,
        }) as Box<dyn Node>);
        nodes_vec
    }
}

fn take_fresh_id(occupied_ids: &mut HashSet<NodeID>) -> NodeID {
    loop {
        let candidate = next_id();
        if occupied_ids.insert(candidate) {
            return candidate;
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use super::*;
    use crate::hwsim::graph::{
        channel_provenance,
        nodes::{ChipletPlacement, Counter, EdgeID, NodeMeta, Printer},
        tile::SymTileDim,
    };
    use crate::hwsim::passes::eliminate_singleton_broadcast::EliminateSingletonBroadcastPass;

    fn grid_fixture(
        rows: u32,
        cols: u32,
        copies: usize,
        source_owned: bool,
    ) -> (Vec<Box<dyn Node>>, ChannelID, Vec<ChannelID>) {
        let input = ChannelID::new();
        channel_provenance::record(input, 990, 0);
        let owner = |shard| ChipletPlacement {
            domain: 9,
            shard,
            grid_rows: rows,
            grid_cols: cols,
        };
        let mut source = Counter::new(None, input, 1);
        source.id = 100;
        source.meta.context = Some(7);
        source.meta.chiplet_placement = source_owned.then(|| owner(0));
        let outputs: Vec<_> = (0..rows * cols * copies as u32)
            .map(|_| ChannelID::new())
            .collect();
        let mut bc = Broadcast::new(input, outputs.clone());
        bc.id = 101;
        bc.meta.context = Some(7);
        bc.meta.chiplet_placement = source_owned.then(|| owner(0));
        bc.meta.placement_group = Some(13);
        bc.meta.out_shape = Some(vec![SymTileDim::Static(180)]);
        let mut nodes: Vec<Box<dyn Node>> = vec![Box::new(source), Box::new(bc)];
        for (i, &output) in outputs.iter().enumerate() {
            let mut consumer = Printer::new(output);
            consumer.id = 200 + i;
            consumer.meta.context = Some(7);
            consumer.meta.chiplet_placement = Some(owner(i as u32 / copies as u32));
            nodes.push(Box::new(consumer));
        }
        (nodes, input, outputs)
    }

    fn assert_delivery(nodes: &[Box<dyn Node>], input: ChannelID, count: usize) {
        let mut queue = VecDeque::from([input]);
        let mut visited = HashSet::new();
        let mut consumers = Vec::new();
        while let Some(edge) = queue.pop_front() {
            assert!(visited.insert(edge), "duplicate delivery or cycle");
            let readers: Vec<_> = nodes
                .iter()
                .filter(|n| n.get_inputs().contains(&edge))
                .collect();
            assert_eq!(
                readers.len(),
                1,
                "every broadcast output has exactly one reader"
            );
            if let Some(bc) = readers[0].as_any().downcast_ref::<Broadcast>() {
                queue.extend(bc.outputs.iter().copied());
            } else {
                consumers.push(readers[0].get_id());
            }
        }
        consumers.sort_unstable();
        assert_eq!(consumers, (200..200 + count).collect::<Vec<_>>());
        assert_eq!(
            nodes
                .iter()
                .map(|n| n.get_id())
                .collect::<HashSet<_>>()
                .len(),
            nodes.len()
        );
    }

    fn assert_neighbor_edges(nodes: &[Box<dyn Node>]) {
        let producers: HashMap<_, _> = nodes
            .iter()
            .flat_map(|n| {
                n.get_outputs()
                    .into_iter()
                    .map(move |e| (e, n.get_meta().chiplet_placement))
            })
            .collect();
        for node in nodes {
            let Some(dst) = node.get_meta().chiplet_placement else {
                continue;
            };
            for input in node.get_inputs() {
                let Some(Some(src)) = producers.get(&input) else {
                    continue;
                };
                if src.domain == dst.domain && src.shard != dst.shard {
                    assert_eq!(
                        (src.shard / src.grid_cols).abs_diff(dst.shard / dst.grid_cols)
                            + (src.shard % src.grid_cols).abs_diff(dst.shard % dst.grid_cols),
                        1
                    );
                }
            }
        }
    }

    #[test]
    fn distributed_line_consumes_locally_and_forwards_to_next_shard() {
        let (nodes, input, outputs) = grid_fixture(1, 5, 1, true);
        let nodes = BroadcastToTreePass::run(nodes, 2);
        let broadcasts: Vec<_> = nodes
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .collect();
        assert_eq!(broadcasts.len(), 5);
        for bc in &broadcasts {
            let owner = bc.meta.chiplet_placement.unwrap();
            assert!(bc.outputs.contains(&outputs[owner.shard as usize]));
            assert_eq!(bc.outputs.len(), if owner.shard == 4 { 1 } else { 2 });
            assert_eq!(bc.meta.context, Some(7));
            assert_eq!(
                bc.meta.placement_group,
                if bc.id == 101 { Some(13) } else { None }
            );
        }
        assert_neighbor_edges(&nodes);
        assert_delivery(&nodes, input, 5);
        let nodes = EliminateSingletonBroadcastPass::run(nodes);
        assert_neighbor_edges(&nodes);
        assert_delivery(&nodes, input, 5);
    }

    #[test]
    fn distributed_grid_is_neighbor_tree_with_bounded_local_fanout_and_provenance() {
        let (nodes, input, outputs) = grid_fixture(3, 3, 4, true);
        let nodes = BroadcastToTreePass::run(nodes, 3);
        assert_delivery(&nodes, input, 36);
        assert_neighbor_edges(&nodes);
        let broadcast_owners: HashSet<_> = nodes
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .map(|b| {
                assert!(b.outputs.len() <= 3);
                b.meta.chiplet_placement.unwrap().shard
            })
            .collect();
        assert_eq!(broadcast_owners, (0..9).collect());
        for node in &nodes {
            for edge in node.get_outputs() {
                if edge != input && !outputs.contains(&edge) {
                    assert_eq!(channel_provenance::lookup(&edge), Some((990, 0)));
                }
            }
        }
        let nodes = EliminateSingletonBroadcastPass::run(nodes);
        assert_delivery(&nodes, input, 36);
        assert_neighbor_edges(&nodes);
    }

    #[test]
    fn distributed_tree_keeps_unowned_pinned_root_and_its_context() {
        let (nodes, input, _) = grid_fixture(1, 5, 1, false);
        let nodes = EliminateSingletonBroadcastPass::run(BroadcastToTreePass::run(nodes, 3));
        let root = nodes.iter().find(|n| n.get_id() == 101).unwrap();
        assert_eq!(root.get_meta().chiplet_placement, None);
        assert_eq!(root.get_meta().placement_group, Some(13));
        assert_eq!(root.get_meta().context, Some(7));
        assert_eq!(root.get_outputs().len(), 1);
        assert_delivery(&nodes, input, 5);
        assert_neighbor_edges(&nodes);
    }

    #[test]
    fn distributed_tree_follows_private_unowned_adapter_but_not_context_crossings() {
        let (mut nodes, input, outputs) = grid_fixture(1, 5, 1, true);
        let adapted = ChannelID::new();
        let mut adapter = Broadcast::new(outputs[1], vec![adapted]);
        adapter.id = 102;
        adapter.meta.context = Some(7);
        nodes
            .iter_mut()
            .find(|n| n.get_id() == 201)
            .unwrap()
            .rewrite_source(outputs[1], vec![adapted]);
        nodes.push(Box::new(adapter));
        let result = EliminateSingletonBroadcastPass::run(BroadcastToTreePass::run(nodes, 3));
        assert_delivery(&result, input, 5);
        assert_neighbor_edges(&result);

        let (mut nodes, _, _) = grid_fixture(1, 5, 1, true);
        for node in &mut nodes {
            if node.get_id() >= 200 {
                node.get_meta_mut().context = Some(8);
            }
        }
        let result = BroadcastToTreePass::run(nodes, 3);
        assert!(result
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .all(|bc| bc.meta.chiplet_placement.unwrap().shard == 0));
    }

    #[test]
    #[should_panic(expected = "fanout must be at least two")]
    fn invalid_single_output_tree_bound_is_rejected_without_looping() {
        BroadcastToTreePass::run(Vec::new(), 1);
    }

    #[test]
    fn mixed_receivers_keep_unowned_outputs_and_sparse_grids_fall_back() {
        let (mut nodes, input, _) = grid_fixture(1, 5, 1, true);
        nodes
            .iter_mut()
            .find(|n| n.get_id() == 204)
            .unwrap()
            .get_meta_mut()
            .chiplet_placement = None;
        let result = EliminateSingletonBroadcastPass::run(BroadcastToTreePass::run(nodes, 3));
        assert_delivery(&result, input, 5);
        let owners: HashSet<_> = result
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .filter_map(|b| b.meta.chiplet_placement.map(|o| o.shard))
            .collect();
        assert!(owners.contains(&1) && owners.contains(&2));
        assert!(!owners.contains(&4));
        assert_neighbor_edges(&result);

        let (mut nodes, input, _) = grid_fixture(1, 5, 1, true);
        // Shard 2 is absent, so receivers on either side are disconnected.
        nodes
            .iter_mut()
            .find(|n| n.get_id() == 202)
            .unwrap()
            .get_meta_mut()
            .chiplet_placement = None;
        let result = BroadcastToTreePass::run(nodes, 3);
        assert_delivery(&result, input, 5);
        assert!(result
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .all(|b| b.meta.chiplet_placement.unwrap().shard == 0));
    }

    /// Run separately because graph parsing uses a machine-wide Symbolica instance.
    #[test]
    #[ignore = "requires HWSIM_DISTRIBUTED_BROADCAST_PB; run alone"]
    fn actual_gpt_shared_input_uses_all_receiving_shards() {
        use crate::hwsim::passes::{
            binarymap_to_append::BinaryMapToAppendPass,
            contract_kv_cache::{ContractKvReads, ContractKvWrites},
            downtiler::Downtiler,
            eager_merge_to_tree::EagerMergeToTreePass,
            exp_silu_pass::SiluToExpPass,
            exp_taylor_pass::ExpToTaylorPass,
            partition_to_tree::PartitionToTreePass,
            push_transpose::PushTranspose,
            reassemble_to_tree::ReassembleToTreePass,
        };
        use crate::phased_pnr::{
            apply_protobuf_colors, push_straddling_broadcast_to_consumer, PhaseSpec,
        };
        use crate::simple_step_perf_parser::{
            load_graph_before_downtile_with_groups_and_options, GraphLoadOptions,
        };
        let pb = std::env::var("HWSIM_DISTRIBUTED_BROADCAST_PB").expect("protobuf path");
        let (mut nodes, groups) =
            load_graph_before_downtile_with_groups_and_options(&pb, GraphLoadOptions::default());
        apply_protobuf_colors(&mut nodes, &groups);
        nodes = ContractKvReads::run(nodes);
        nodes = ContractKvWrites::run(nodes);
        nodes = BinaryMapToAppendPass::run(nodes);
        nodes = PushTranspose::push_transpose(nodes);
        let mut contexts: Vec<_> = nodes.iter().filter_map(|n| n.get_meta().context).collect();
        contexts.sort_unstable();
        contexts.dedup();
        let phases: Vec<_> = contexts
            .into_iter()
            .map(|c| PhaseSpec {
                name: format!("color_{c}"),
                group_ids: vec![c as u32],
            })
            .collect();
        push_straddling_broadcast_to_consumer(&mut nodes, &phases);
        nodes = Downtiler::downtile_heterogeneous(nodes, 16);
        nodes = SiluToExpPass::run(nodes);
        nodes = ExpToTaylorPass::run(nodes);
        nodes = PartitionToTreePass::run(nodes, 3);
        nodes = ReassembleToTreePass::run(nodes, 3);
        nodes = EagerMergeToTreePass::run(nodes, 2);
        let mut consumers: HashMap<_, Vec<usize>> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for e in n.get_inputs() {
                consumers.entry(e).or_default().push(i);
            }
        }
        let candidates: Vec<_> = nodes
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .filter_map(|b| {
                let owners: HashSet<_> = b
                    .outputs
                    .iter()
                    .filter_map(|&e| receiving_owner(e, b.meta.context, &nodes, &consumers))
                    .collect();
                (owners.len() >= 64).then(|| (b.id, b.input, b.outputs.clone(), owners))
            })
            .collect();
        assert!(
            !candidates.is_empty(),
            "actual TP64 expert input must be eligible after downtiling"
        );
        let transformed = BroadcastToTreePass::run(nodes, 3);
        let mut reports = Vec::new();
        for (id, input, original, owners) in &candidates {
            let terminals: HashSet<_> = original.iter().copied().collect();
            let readers: HashMap<_, _> = transformed
                .iter()
                .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
                .map(|b| (b.input, b))
                .collect();
            let mut queue = VecDeque::from([*input]);
            let mut seen = HashSet::new();
            let mut delivered = HashSet::new();
            let mut relay_owners = HashSet::new();
            let mut links = Vec::new();
            let mut broadcasts = 0;
            while let Some(edge) = queue.pop_front() {
                assert!(seen.insert(edge), "duplicate delivery/cycle at root {id}");
                if terminals.contains(&edge) {
                    delivered.insert(edge);
                    continue;
                }
                let bc = readers
                    .get(&edge)
                    .expect("every nonterminal tree edge has a broadcast reader");
                broadcasts += 1;
                assert!(bc.outputs.len() <= 3);
                if let Some(owner) = bc.meta.chiplet_placement {
                    relay_owners.insert(owner);
                }
                for &out in &bc.outputs {
                    if let (Some(src), Some(dst)) = (
                        bc.meta.chiplet_placement,
                        readers.get(&out).and_then(|b| b.meta.chiplet_placement),
                    ) {
                        if src.domain == dst.domain && src.shard != dst.shard {
                            assert_eq!(
                                (src.shard / src.grid_cols).abs_diff(dst.shard / dst.grid_cols)
                                    + (src.shard % src.grid_cols)
                                        .abs_diff(dst.shard % dst.grid_cols),
                                1
                            );
                            links.push((src.shard, dst.shard));
                        }
                    }
                    queue.push_back(out);
                }
            }
            assert_eq!(delivered, terminals);
            assert_eq!(&relay_owners, owners);
            assert_eq!(links.len(), owners.len() - 1);
            links.sort_unstable();
            reports.push(
                serde_json::json!({"root_id":id,"original_outputs":original.len(),
                "receiving_shards":owners.len(),"broadcast_nodes":broadcasts,
                "neighbor_links":links,"max_fanout":3}),
            );
        }
        assert_eq!(
            transformed
                .iter()
                .map(|n| n.get_id())
                .collect::<HashSet<_>>()
                .len(),
            transformed.len()
        );
        let transformed = EliminateSingletonBroadcastPass::run(transformed);
        for (id, _, _, _) in &candidates {
            assert!(
                transformed.iter().any(|n| n.get_id() == *id),
                "original injection anchor retained"
            );
        }
        let report = serde_json::json!({"protobuf":pb,"parallel_factor":16,"candidates":reports});
        eprintln!("DISTRIBUTED_BROADCAST_REPORT={report}");
        if let Ok(path) = std::env::var("HWSIM_DISTRIBUTED_BROADCAST_REPORT") {
            std::fs::write(path, serde_json::to_string_pretty(&report).unwrap()).unwrap();
        }
    }

    #[test]
    fn adjacent_broadcast_ids_keep_every_live_consumer_connected_after_tree_and_singleton_passes() {
        let wide_input = EdgeID::new();
        let singleton_input = EdgeID::new();
        let wide_outputs: Vec<EdgeID> = (0..4).map(|_| EdgeID::new()).collect();
        let singleton_output = EdgeID::new();

        channel_provenance::record(wide_input, 71, 2);

        let mut wide_source = Counter::new(None, wide_input, 1);
        wide_source.id = 10;
        let mut singleton_source = Counter::new(None, singleton_input, 1);
        singleton_source.id = 11;

        let wide_meta = NodeMeta {
            chiplet_placement: Some(ChipletPlacement {
                domain: 7,
                shard: 3,
                grid_rows: 0,
                grid_cols: 0,
            }),
            context: Some(5),
            placement_group: Some(13),
            out_shape: Some(vec![SymTileDim::Static(4), SymTileDim::Static(8)]),
            merge_isolated_region: true,
            parallel_factor: 2,
        };
        let wide_tile = Some([SymTileDim::Static(16), SymTileDim::Static(16)]);
        let wide = Broadcast {
            routing_anchor: false,
            input: wide_input,
            outputs: wide_outputs.clone(),
            id: 100,
            meta: wide_meta.clone(),
            tile_size: wide_tile.clone(),
        };
        // Deliberately adjacent to the wide Broadcast: the old tree allocator
        // reuses this ID for one of the wide tree's live relay nodes.
        let singleton = Broadcast {
            routing_anchor: false,
            input: singleton_input,
            outputs: vec![singleton_output],
            id: 101,
            meta: NodeMeta::default(),
            tile_size: None,
        };

        let mut nodes: Vec<Box<dyn Node>> = vec![
            Box::new(wide_source),
            Box::new(singleton_source),
            Box::new(wide),
            Box::new(singleton),
        ];
        for (index, output) in wide_outputs.iter().copied().enumerate() {
            let mut consumer = Printer::new(output);
            consumer.id = 200 + index;
            nodes.push(Box::new(consumer));
        }
        let mut singleton_consumer = Printer::new(singleton_output);
        singleton_consumer.id = 204;
        nodes.push(Box::new(singleton_consumer));

        let nodes = BroadcastToTreePass::run(nodes, 2);
        let nodes = EliminateSingletonBroadcastPass::run(nodes);

        let producer_counts: HashMap<EdgeID, usize> = nodes
            .iter()
            .flat_map(|node| node.get_outputs())
            .fold(HashMap::new(), |mut counts, output| {
                *counts.entry(output).or_default() += 1;
                counts
            });
        for input in nodes.iter().flat_map(|node| node.get_inputs()) {
            assert_eq!(
                producer_counts.get(&input),
                Some(&1),
                "consumer input {input:?} must retain exactly one real producer",
            );
        }
        for output in &wide_outputs {
            assert_eq!(
                producer_counts.get(output),
                Some(&1),
                "each original wide-broadcast output must retain its producer",
            );
        }

        let ids: Vec<_> = nodes.iter().map(|node| node.get_id()).collect();
        assert_eq!(
            ids.iter().copied().collect::<HashSet<_>>().len(),
            ids.len(),
            "every surviving graph node must have a unique identity",
        );

        let wide_tree: Vec<&Broadcast> = nodes
            .iter()
            .filter_map(|node| node.as_any().downcast_ref::<Broadcast>())
            .filter(|broadcast| broadcast.meta == wide_meta)
            .collect();
        assert_eq!(
            wide_tree.len(),
            3,
            "four-way fanout needs three binary Broadcasts"
        );
        assert!(
            wide_tree.iter().any(|broadcast| broadcast.id == 100),
            "the logical tree root retains the original Broadcast identity",
        );
        assert!(wide_tree
            .iter()
            .all(|broadcast| broadcast.outputs.len() <= 2));
        assert!(wide_tree
            .iter()
            .all(|broadcast| broadcast.tile_size == wide_tile));

        let original_outputs: HashSet<_> = wide_outputs.iter().copied().collect();
        for relay in wide_tree
            .iter()
            .flat_map(|broadcast| broadcast.outputs.iter().copied())
            .filter(|output| !original_outputs.contains(output))
        {
            assert_eq!(
                channel_provenance::lookup(&relay),
                Some((71, 2)),
                "synthetic relay channels inherit the wide input's provenance",
            );
        }

        let singleton_printer = nodes
            .iter()
            .find(|node| node.get_id() == 204)
            .and_then(|node| node.as_any().downcast_ref::<Printer>())
            .expect("singleton consumer survives");
        assert_eq!(
            singleton_printer.input, singleton_input,
            "singleton consumer is rewired directly to its original source",
        );
    }
}
