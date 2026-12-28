// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};

use dam::channel::ChannelID;

use crate::compiler::graph::nodes::{next_id, Broadcast, ChipletPlacement, Node, NodeID};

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

/// A stream shared by current and later contexts needs one crossing per
/// context, not one crossing per receiver. Leave the source in its original
/// context and move only newly created fan-out nodes into the consumer context.
/// The existing phase-boundary pass supplies the crossing's PMU as usual.
fn split_mixed_context_broadcasts(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
    let consumers: HashMap<_, _> = nodes
        .iter()
        .flat_map(|n| {
            n.get_inputs()
                .into_iter()
                .map(move |c| (c, n.get_meta().context))
        })
        .collect();
    let mut occupied: HashSet<_> = nodes.iter().map(|n| n.get_id()).collect();
    let mut result = Vec::new();
    for node in nodes {
        let Some(bc) = node.as_any().downcast_ref::<Broadcast>() else {
            result.push(node);
            continue;
        };
        let mut contexts: BTreeMap<Option<usize>, Vec<ChannelID>> = BTreeMap::new();
        for &edge in &bc.outputs {
            contexts
                .entry(consumers.get(&edge).copied().flatten())
                .or_default()
                .push(edge);
        }
        if contexts.len() < 2 {
            result.push(node);
            continue;
        }
        let mut root = bc.clone();
        root.outputs.clear();
        for (context, outputs) in contexts {
            if context.is_none() || context == bc.meta.context || outputs.len() < 2 {
                root.outputs.extend(outputs);
                continue;
            }
            let input = ChannelID::new();
            crate::compiler::graph::channel_provenance::inherit(bc.input, input);
            let mut meta = bc.meta.clone();
            meta.context = context;
            meta.placement_group = None;
            meta.chiplet_placement = None;
            result.push(Box::new(Broadcast {
                routing_anchor: false,
                input,
                outputs,
                id: take_fresh_id(&mut occupied),
                meta,
                tile_size: bc.tile_size.clone(),
            }) as Box<dyn Node>);
            root.outputs.push(input);
        }
        result.push(Box::new(root));
    }
    result
}

/// Carry an unambiguous receiving owner back through local adapter/compute
/// groups. A placement_group is indivisible: all of its nodes must agree before
/// it can be pinned. Never infer across contexts, terminal IO, or feedback
/// cycles without an already explicit owner. This changes placement, not data.
fn infer_receiving_ownership(nodes: &mut [Box<dyn Node>]) -> usize {
    let mut consumers: HashMap<ChannelID, Vec<usize>> = HashMap::new();
    let mut groups: BTreeMap<(bool, usize), Vec<usize>> = BTreeMap::new();
    for (i, n) in nodes.iter().enumerate() {
        for edge in n.get_inputs() {
            consumers.entry(edge).or_default().push(i);
        }
        let key = n
            .get_meta()
            .placement_group
            .map_or((false, i), |g| (true, g));
        groups.entry(key).or_default().push(i);
    }
    let mut changed = 0;
    loop {
        let mut updates = Vec::new();
        for indices in groups.values() {
            if indices
                .iter()
                .all(|&i| nodes[i].get_meta().chiplet_placement.is_some())
            {
                continue;
            }
            let members: HashSet<_> = indices.iter().copied().collect();
            let context = nodes[indices[0]].get_meta().context;
            if indices
                .iter()
                .any(|&i| nodes[i].get_meta().context != context)
            {
                continue;
            }
            let mut owner = None;
            let mut valid = true;
            let mut exits = 0;
            for &i in indices {
                if let Some(o) = nodes[i].get_meta().chiplet_placement {
                    if owner.is_some_and(|old| old != o) {
                        valid = false;
                    }
                    owner = Some(o);
                }
                let outputs = nodes[i].get_outputs();
                if outputs.is_empty() {
                    valid = false;
                }
                for edge in outputs {
                    let Some(readers) = consumers.get(&edge) else {
                        valid = false;
                        continue;
                    };
                    for &j in readers {
                        if members.contains(&j) {
                            continue;
                        }
                        exits += 1;
                        if nodes[j].get_meta().context != context {
                            valid = false;
                            continue;
                        }
                        match nodes[j].get_meta().chiplet_placement {
                            Some(o) => {
                                if owner.is_some_and(|old| old != o) {
                                    valid = false;
                                }
                                owner = Some(o);
                            }
                            None => valid = false,
                        }
                    }
                }
            }
            if valid && exits > 0 {
                if let Some(owner) = owner {
                    updates.push((indices.clone(), owner));
                }
            }
        }
        if updates.is_empty() {
            break;
        }
        for (indices, owner) in updates {
            for i in indices {
                if nodes[i].get_meta().chiplet_placement.is_none() {
                    nodes[i].get_meta_mut().chiplet_placement = Some(owner);
                    changed += 1;
                }
            }
        }
    }
    changed
}

/// Split an owned point-to-point stream into row-first, column-second hops.
/// Broadcast fanout has already been lowered. These are bounded streaming
/// identities, not materialized copies; anchors survive singleton cleanup.
fn route_neighbor_streams(mut nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
    let producers: HashMap<_, _> = nodes.iter().flat_map(|n| {
        n.get_outputs().into_iter().map(move |c|
            (c, (n.get_meta().clone(), n.get_tile_size())))
    }).collect();
    let consumers: HashMap<_, usize> = nodes.iter().flat_map(|n| n.get_inputs())
        .fold(HashMap::new(), |mut m, c| { *m.entry(c).or_default() += 1; m });
    let mut ids: HashSet<_> = nodes.iter().map(|n| n.get_id()).collect();
    let mut relays: Vec<Box<dyn Node>> = Vec::new();
    for node in &mut nodes {
        let Some(destination) = node.get_meta().chiplet_placement else { continue; };
        for input in node.get_inputs() {
            let Some((source_meta, tile)) = producers.get(&input) else { continue; };
            let Some(source) = source_meta.chiplet_placement else { continue; };
            if source.domain != destination.domain || source.grid_cols == 0
                || source.grid_cols != destination.grid_cols
                || source.grid_rows != destination.grid_rows { continue; }
            let cols = source.grid_cols;
            let (mut x, mut y) = (source.shard % cols, source.shard / cols);
            let (dx, dy) = (destination.shard % cols, destination.shard / cols);
            if x.abs_diff(dx) + y.abs_diff(dy) <= 1 { continue; }
            assert_eq!(consumers[&input], 1, "neighbor routing requires explicit fanout");
            let mut previous = input;
            loop {
                if x != dx { if x < dx { x += 1; } else { x -= 1; } }
                else if y != dy { if y < dy { y += 1; } else { y -= 1; } }
                if (x,y) == (dx,dy) { break; }
                let output = ChannelID::new();
                crate::compiler::graph::channel_provenance::inherit(input, output);
                let mut meta = source_meta.clone();
                meta.chiplet_placement = Some(ChipletPlacement { shard:y*cols+x, ..source });
                meta.placement_group = None;
                // Cross-phase state is retained by the existing boundary pass.
                // Put transit operators in the consumer phase so they do not
                // wait for a future consumer while blocking the producer phase.
                meta.context = node.get_meta().context;
                relays.push(Box::new(Broadcast { routing_anchor:true, input:previous,
                    outputs:vec![output], id:take_fresh_id(&mut ids), meta,
                    tile_size:tile.clone() }));
                previous = output;
            }
            assert!(node.rewrite_source(input,vec![previous]));
        }
    }
    eprintln!("Neighbor stream routing: {} bounded transit sites",relays.len());
    nodes.extend(relays);
    nodes
}

/// Select one mandatory COMM anchor per owner/context. The packer co-packs
/// additional independent broadcasts into its ten metadata slots under the
/// twelve-input/output limit. Remaining nodes keep ordinary metadata eligibility.
/// Prefer an anchor with remote receivers; all package transport uses upper routers.
fn allocate_collective_slots(nodes: &mut [Box<dyn Node>]) -> (usize, usize) {
    let owners: HashMap<_, _> = nodes.iter().flat_map(|n| {
        n.get_inputs().into_iter().map(move |e| (e, n.get_meta().chiplet_placement))
    }).collect();
    let mut candidates = Vec::new();
    for (i, n) in nodes.iter().enumerate() {
        let meta = n.get_meta();
        if !meta.collective { continue; }
        if let Some(owner) = meta.chiplet_placement {
            let remote = n.get_outputs().iter().filter(|e| {
                owners.get(e).copied().flatten().is_some_and(|dst| dst != owner)
            }).count();
            candidates.push((std::cmp::Reverse(remote), n.get_id(), i, owner, meta.context));
        }
    }
    candidates.sort_by_key(|c| (c.0, c.1));
    let mut used = HashSet::new();
    let mut kept = 0;
    let mut spilled = 0;
    for (_, _, i, owner, context) in candidates {
        let meta = nodes[i].get_meta_mut();
        if used.insert((owner, context)) {
            // A local fanout sibling must not inherit a same-tile pin onto PSG.
            meta.placement_group = None;
            kept += 1;
        } else {
            meta.collective = false;
            spilled += 1;
        }
    }
    (kept, spilled)
}

pub struct BroadcastToTreePass {}

impl BroadcastToTreePass {
    pub fn run(mut nodes: Vec<Box<dyn Node>>, max_fanout: usize) -> Vec<Box<dyn Node>> {
        assert!(
            max_fanout >= 2,
            "broadcast tree fanout must be at least two"
        );
        nodes = split_mixed_context_broadcasts(nodes);
        let inferred = infer_receiving_ownership(&mut nodes);
        if inferred > 0 {
            eprintln!(
                "Distributed chiplet broadcasts: pinned {inferred} unambiguous receiving adapters"
            );
        }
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
        if std::env::var("HWSIM_HIERARCHICAL").as_deref() == Ok("1") {
            // Hierarchy changes the physical transport, not the logical hop
            // contract. Keep existing anchors and add relays for every other
            // owned long stream before assigning scarce dedicated PSG slots.
            new_nodes = route_neighbor_streams(new_nodes);
            let (kept, spilled) = allocate_collective_slots(&mut new_nodes);
            eprintln!("Hierarchical broadcast placement: {kept} mandatory PSG anchors, {spilled} additional metadata candidates");
            new_nodes
        } else if std::env::var("HWSIM_NEIGHBOR_STREAMS").as_deref() == Ok("1") {
            route_neighbor_streams(new_nodes)
        } else {
            new_nodes
        }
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
            // Even a single remote receiver needs relays when its source is
            // owned in this domain (e.g. the later attention merge levels).
            if local_outputs.len() < 2
                && !node.meta.chiplet_placement.is_some_and(|o| {
                    o.domain == domain && local_outputs.keys().any(|&s| s != o.shard)
                })
            {
                continue;
            }
            let grid = &grids[&domain];
            let source_owner = node.meta.chiplet_placement.filter(|o| o.domain == domain);
            let root_shard =
                source_owner.map_or_else(|| *local_outputs.keys().next().unwrap(), |o| o.shard);
            let mut members: HashSet<u32> = local_outputs.keys().copied().collect();
            members.insert(root_shard);
            // Use only ownership shards already declared by this program.
            // A non-receiving shard may relay a stream across a gap.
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
                    (c > 0).then(|| shard - 1),
                    (r + 1 < grid.rows).then(|| shard + grid.cols),
                    (r > 0).then(|| shard - grid.cols),
                ];
                for neighbor in adjacent.into_iter().flatten() {
                    if grid.owners.contains(&neighbor) && !parents.contains_key(&neighbor) {
                        parents.insert(neighbor, shard);
                        queue.push_back(neighbor);
                    }
                }
            }
            if !members.iter().all(|s| parents.contains_key(s)) {
                continue;
            }
            // Prune the spanning tree to receiver paths. The surviving edges
            // are axis-aligned nearest-neighbor hops, including transit-only
            // chiplets. They carry the same stream; no extra external reads.
            let mut needed = members.clone();
            for &receiver in &members {
                let mut at = receiver;
                while at != root_shard {
                    at = parents[&at];
                    needed.insert(at);
                }
            }
            members = needed;
            let original_count: usize = local_outputs.values().map(Vec::len).sum();
            let reuse_root = source_owner.is_some() && original_count == node.outputs.len();
            let injection = if reuse_root {
                node.input
            } else {
                let edge = ChannelID::new();
                crate::compiler::graph::channel_provenance::inherit(node.input, edge);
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
                crate::compiler::graph::channel_provenance::inherit(node.input, edge);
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
                if std::env::var("HWSIM_HIERARCHICAL").as_deref() == Ok("1") {
                    meta.collective=outputs.get(&shard).is_some_and(|out| out.len()>1);
                }
                let relay = Broadcast {
                    // A transit-only singleton must remain in the graph;
                    // deleting it would recreate a long-distance connection.
                    routing_anchor: (is_original && node.routing_anchor)
                        || outputs.get(&shard).is_some_and(|out| {
                            out.len() == 1 && out.iter().all(|e| !original_outputs.contains(e))
                        }),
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
            crate::compiler::graph::channel_provenance::inherit(input, intermediate);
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
    use crate::compiler::graph::{
        channel_provenance,
        nodes::{ChipletPlacement, Counter, EdgeID, NodeMeta, Printer},
        tile::SymTileDim,
    };
    use crate::compiler::passes::eliminate_singleton_broadcast::EliminateSingletonBroadcastPass;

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
    fn hierarchical_slot_assignment_preserves_neighbor_relays() {
        let (nodes, input, _) = grid_fixture(8, 8, 1, true);
        let mut nodes = route_neighbor_streams(nodes);
        let anchors: HashSet<_> = nodes.iter().filter_map(|n|
            n.as_any().downcast_ref::<Broadcast>()
                .filter(|b| b.routing_anchor).map(|b| b.id)).collect();
        assert!(!anchors.is_empty());
        allocate_collective_slots(&mut nodes);
        let nodes = EliminateSingletonBroadcastPass::run(nodes);
        assert_delivery(&nodes, input, 64);
        assert_neighbor_edges(&nodes);
        let remaining: HashSet<_> = nodes.iter().map(|n| n.get_id()).collect();
        assert!(anchors.is_subset(&remaining));
    }

    #[test]
    fn all_stream_neighbor_routes_preserve_delivery_and_axis_order() {
        let (mut nodes, input, _) = grid_fixture(4, 4, 1, true);
        // Exercise a later consumer phase as well as same-phase receivers.
        nodes.last_mut().unwrap().get_meta_mut().context = Some(8);
        let nodes = EliminateSingletonBroadcastPass::run(route_neighbor_streams(nodes));
        assert_delivery(&nodes, input, 16);
        assert_neighbor_edges(&nodes);
        let producer: HashMap<_,_> = nodes.iter().flat_map(|n|
            n.get_outputs().into_iter().map(move |c|(c,n))).collect();
        let mut current = nodes.iter().find(|n|n.get_id()==215).unwrap();
        let mut path=vec![15];
        while current.get_id()!=101 {
            current=producer.get(&current.get_inputs()[0]).unwrap();
            path.push(current.get_meta().chiplet_placement.unwrap().shard);
        }
        path.reverse();
        assert_eq!(path,vec![0,1,2,3,7,11,15]);
        for n in &nodes {
            if path[1..path.len()-1].contains(&n.get_meta().chiplet_placement.unwrap().shard)
                && n.get_meta().context==Some(8) {
                assert!(n.as_any().downcast_ref::<Broadcast>().unwrap().routing_anchor);
            }
        }
    }

    #[test]
    fn interior_root_broadcast_finishes_row_before_column() {
        let (mut nodes,input,_) = grid_fixture(4,4,1,true);
        for node in &mut nodes[..2] {
            node.get_meta_mut().chiplet_placement.as_mut().unwrap().shard=5;
        }
        let nodes=BroadcastToTreePass::run(nodes,3);
        assert_delivery(&nodes,input,16);
        assert_neighbor_edges(&nodes);
        let producer:HashMap<_,_>=nodes.iter().flat_map(|n|
            n.get_outputs().into_iter().map(move |c|(c,n))).collect();
        for id in 200..216 {
            let mut n=nodes.iter().find(|n|n.get_id()==id).unwrap();
            let mut path=Vec::new();
            loop {
                path.push(n.get_meta().chiplet_placement.unwrap().shard);
                if n.get_id()==100 {break;}
                n=producer.get(&n.get_inputs()[0]).unwrap();
            }
            path.reverse();
            let mut column_started=false;
            for pair in path.windows(2) {
                if pair[0]/4!=pair[1]/4 {column_started=true;}
                if pair[0]%4!=pair[1]%4 {assert!(!column_started,"non-row-first path: {path:?}");}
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

    #[test]
    fn mixed_phase_fanout_crosses_once_then_forwards_at_receivers() {
        let (mut nodes, input, _) = grid_fixture(1, 5, 1, true);
        for id in 201..205 {
            nodes
                .iter_mut()
                .find(|n| n.get_id() == id)
                .unwrap()
                .get_meta_mut()
                .context = Some(8);
        }
        let result = EliminateSingletonBroadcastPass::run(BroadcastToTreePass::run(nodes, 3));
        assert_delivery(&result, input, 5);
        assert_neighbor_edges(&result);
        let contexts: HashMap<_, _> = result
            .iter()
            .flat_map(|n| {
                n.get_outputs()
                    .into_iter()
                    .map(move |e| (e, n.get_meta().context))
            })
            .collect();
        let crossings: Vec<_> = result
            .iter()
            .flat_map(|n| {
                n.get_inputs()
                    .into_iter()
                    .filter(|e| contexts[e] != n.get_meta().context)
            })
            .collect();
        assert_eq!(
            crossings.len(),
            1,
            "one PMU crossing replaces four per-receiver crossings"
        );
        for n in result.iter().filter(|n| n.get_meta().context == Some(8)) {
            if n.as_any().is::<Broadcast>() {
                assert!(n.get_meta().chiplet_placement.is_some());
                assert_ne!(n.get_meta().placement_group, Some(13));
            }
        }
    }

    #[test]
    fn sparse_receivers_use_existing_transit_shards_and_keep_singleton_relays() {
        let (mut nodes, input, _) = grid_fixture(1, 5, 1, true);
        // Shards 1..3 still exist in the program, but are not receivers of
        // this particular stream. Their independent work declares the grid.
        for shard in 1..4 {
            nodes
                .iter_mut()
                .find(|n| n.get_id() == 200 + shard)
                .unwrap()
                .get_meta_mut()
                .chiplet_placement = None;
            let mut declaration = Counter::new(None, ChannelID::new(), 1);
            declaration.id = 300 + shard;
            declaration.meta.context = Some(7);
            declaration.meta.chiplet_placement = Some(ChipletPlacement {
                domain: 9,
                shard: shard as u32,
                grid_rows: 1,
                grid_cols: 5,
            });
            nodes.push(Box::new(declaration));
        }
        let result = EliminateSingletonBroadcastPass::run(BroadcastToTreePass::run(nodes, 3));
        assert_delivery(&result, input, 5);
        assert_neighbor_edges(&result);
        for shard in 1..4 {
            assert!(result
                .iter()
                .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
                .any(
                    |b| b.meta.chiplet_placement.is_some_and(|o| o.shard == shard)
                        && b.outputs.len() == 1
                        && b.routing_anchor
                ));
        }
    }

    #[test]
    fn a_single_remote_branch_is_relayed_without_adding_receivers() {
        let (mut nodes, input, outputs) = grid_fixture(1, 5, 1, true);
        // All five outputs terminate at one distant owner; the other owners
        // are present independently and can act as transit chiplets.
        for shard in 0..5 {
            nodes
                .iter_mut()
                .find(|n| n.get_id() == 200 + shard)
                .unwrap()
                .get_meta_mut()
                .chiplet_placement
                .as_mut()
                .unwrap()
                .shard = 4;
            let mut declaration = Counter::new(None, ChannelID::new(), 1);
            declaration.id = 300 + shard;
            declaration.meta.context = Some(7);
            declaration.meta.chiplet_placement = Some(ChipletPlacement {
                domain: 9,
                shard: shard as u32,
                grid_rows: 1,
                grid_cols: 5,
            });
            nodes.push(Box::new(declaration));
        }
        let result = EliminateSingletonBroadcastPass::run(BroadcastToTreePass::run(nodes, 3));
        assert_delivery(&result, input, outputs.len());
        assert_neighbor_edges(&result);
        assert!(result
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<Broadcast>())
            .any(|b| b.meta.chiplet_placement.is_some_and(|o| o.shard == 2)));
    }

    #[test]
    fn adapter_owner_inference_respects_shared_pins_and_context_boundaries() {
        let (mut nodes, _, outputs) = grid_fixture(1, 5, 1, true);
        for shard in 0..3 {
            let next = ChannelID::new();
            let mut adapter = Broadcast::new(outputs[shard], vec![next]);
            adapter.id = 400 + shard;
            adapter.meta.context = Some(if shard == 2 { 8 } else { 7 });
            // Two adapters on different owners share a pin: don't split it.
            adapter.meta.placement_group = (shard < 2).then_some(999);
            nodes
                .iter_mut()
                .find(|n| n.get_id() == 200 + shard)
                .unwrap()
                .rewrite_source(outputs[shard], vec![next]);
            nodes.push(Box::new(adapter));
        }
        infer_receiving_ownership(&mut nodes);
        for id in 400..403 {
            assert!(nodes
                .iter()
                .find(|n| n.get_id() == id)
                .unwrap()
                .get_meta()
                .chiplet_placement
                .is_none());
        }
        // Removing the conflicting pin allows inference independently.
        for id in 400..402 {
            nodes
                .iter_mut()
                .find(|n| n.get_id() == id)
                .unwrap()
                .get_meta_mut()
                .placement_group = None;
        }
        assert_eq!(infer_receiving_ownership(&mut nodes), 2);
        for shard in 0..2 {
            assert_eq!(
                nodes
                    .iter()
                    .find(|n| n.get_id() == 400 + shard)
                    .unwrap()
                    .get_meta()
                    .chiplet_placement
                    .unwrap()
                    .shard,
                shard as u32
            );
        }
    }

    /// Run separately because graph parsing uses a machine-wide Symbolica instance.
    #[test]
    #[ignore = "requires HWSIM_DISTRIBUTED_BROADCAST_PB; run alone"]
    fn actual_gpt_shared_input_uses_all_receiving_shards() {
        use crate::compiler::passes::downtiler::Downtiler;
        use crate::compiler::passes::rewrites::{
            binarymap_to_append::BinaryMapToAppendPass,
            contract_indexed_range::{ContractIndexedRangeReads, ContractIndexedRangeWrites},
            eager_merge_to_tree::EagerMergeToTreePass,
            exp_silu_pass::SiluToExpPass,
            partition_to_tree::PartitionToTreePass,
            push_transpose::PushTranspose,
            reassemble_to_tree::ReassembleToTreePass,
            softplus_taylor_pass::SoftplusTaylorPass,
        };
        use crate::phased_pnr::{
            apply_protobuf_colors, push_straddling_broadcast_to_consumer, PhaseSpec,
        };
        use crate::step_perf_parser::{
            load_graph_before_downtile_with_groups_and_options, GraphLoadOptions,
        };
        let pb = std::env::var("HWSIM_DISTRIBUTED_BROADCAST_PB").expect("protobuf path");
        let (mut nodes, groups) =
            load_graph_before_downtile_with_groups_and_options(&pb, GraphLoadOptions::default());
        apply_protobuf_colors(&mut nodes, &groups);
        nodes = ContractIndexedRangeReads::run(nodes);
        nodes = ContractIndexedRangeWrites::run(nodes);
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
        nodes = Downtiler::downtile(nodes, 16);
        nodes = SiluToExpPass::run(nodes);
        nodes = SoftplusTaylorPass::run(nodes);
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
            collective: false,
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
