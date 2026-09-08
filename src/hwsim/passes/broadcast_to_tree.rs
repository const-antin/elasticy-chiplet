// Some backends require only binary operators. This pass turns a n-ary broadcast into a tree of binary broadcasts.

use std::collections::HashSet;

use dam::channel::ChannelID;

use crate::hwsim::graph::nodes::{next_id, Broadcast, Node, NodeID};

pub struct BroadcastToTreePass {}

impl BroadcastToTreePass {
    pub fn run(nodes: Vec<Box<dyn Node>>, max_fanout: usize) -> Vec<Box<dyn Node>> {
        let mut occupied_ids: HashSet<NodeID> = nodes.iter().map(|node| node.get_id()).collect();
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(bc) = node.as_any().downcast_ref::<Broadcast>() {
                let tree = BroadcastToTreePass::make_tree(bc, max_fanout, &mut occupied_ids);
                new_nodes.extend(tree);
            } else {
                new_nodes.push(node);
            }
        }
        new_nodes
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
                input: intermediate,
                outputs: moved_outputs,
                id: take_fresh_id(occupied_ids),
                meta: meta.clone(),
                tile_size: tile_size.clone(),
            }) as Box<dyn Node>);
        }
        nodes_vec.push(Box::new(Broadcast {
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
            }),
            context: Some(5),
            placement_group: Some(13),
            out_shape: Some(vec![SymTileDim::Static(4), SymTileDim::Static(8)]),
            merge_isolated_region: true,
            parallel_factor: 2,
        };
        let wide_tile = Some([SymTileDim::Static(16), SymTileDim::Static(16)]);
        let wide = Broadcast {
            input: wide_input,
            outputs: wide_outputs.clone(),
            id: 100,
            meta: wide_meta.clone(),
            tile_size: wide_tile.clone(),
        };
        // Deliberately adjacent to the wide Broadcast: the old tree allocator
        // reuses this ID for one of the wide tree's live relay nodes.
        let singleton = Broadcast {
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
