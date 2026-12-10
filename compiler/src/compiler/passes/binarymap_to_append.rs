use std::collections::HashMap;
use dam::channel::ChannelID;
use crate::compiler::graph::{
    nodes::{Node, Map, RowWiseAppend, ColWiseAppend},
    function::Operation,
};

/// Finds `Map` nodes running `RowWiseAppend`/`ColWiseAppend` whose **first** input is fed by a
/// `Map` running `SetOffset`, and fuses the pair into a single standalone 3-input
/// `RowWiseAppend`/`ColWiseAppend` node: `tensor` and `index` (the `SetOffset` Map's first and
/// second inputs, respectively) and `vector` (the append Map's second input — the row/column
/// being spliced in, unchanged).
///
/// Matches the STeP graph shape (see `flashattn.py`): `SetOffset(tensor, index)` feeds `in1` of
/// `RowWiseAppend`/`ColWiseAppend(in1=set_offset_out, in2=vector)`.
pub struct BinaryMapToAppendPass;

impl BinaryMapToAppendPass {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        // Build a map from output channel -> node index for quick lookup
        let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() {
                ch_producer.insert(ch, i);
            }
        }

        // Node index of the SetOffset Map to drop.
        let mut skip_indices: std::collections::HashSet<usize> = std::collections::HashSet::new();
        // Append-node index -> (tensor, index) extracted from its SetOffset producer.
        let mut append_info: HashMap<usize, (ChannelID, ChannelID)> = HashMap::new();
        let mut append_owners = HashMap::new();

        for (i, node) in nodes.iter().enumerate() {
            let Some(m) = node.as_any().downcast_ref::<Map>() else { continue };
            if m.func.operations.len() != 1 || m.inputs.len() != 2 {
                continue;
            }
            let (operation, _) = &m.func.operations[0];
            let is_append = matches!(operation, Operation::RowWiseAppend(_, _) | Operation::ColWiseAppend(_, _));
            if !is_append {
                continue;
            }

            let first_input = m.inputs[0];
            let Some(&producer_idx) = ch_producer.get(&first_input) else { continue };
            let Some(producer) = nodes.get(producer_idx) else { continue };
            let Some(producer_map) = producer.as_any().downcast_ref::<Map>() else { continue };
            if producer_map.func.operations.len() != 1 || producer_map.inputs.len() != 2 {
                continue;
            }
            let (producer_op, _) = &producer_map.func.operations[0];
            if !matches!(producer_op, Operation::SetOffset(_, _)) {
                continue;
            }
            let Ok(owner) = crate::compiler::graph::nodes::merged_chiplet_placement(
                [producer_map.get_meta(), m.get_meta()]) else { continue; };

            let tensor = producer_map.inputs[0];
            let index = producer_map.inputs[1];
            skip_indices.insert(producer_idx);
            append_info.insert(i, (tensor, index));
            append_owners.insert(i, owner);
        }

        let mut result = Vec::new();

        for (i, node) in nodes.into_iter().enumerate() {
            if skip_indices.contains(&i) {
                continue;
            }

            if let Some((tensor, index)) = append_info.get(&i) {
                let m = node.as_any().downcast_ref::<Map>().expect("append_info only records Map nodes");
                let (operation, _) = &m.func.operations[0];
                let vector = m.inputs[1];
                let output = m.output;
                let tile_size = m.tile_size.clone();

                let mut new_node: Box<dyn Node> = match operation {
                    Operation::RowWiseAppend(_, _) => {
                        if let Some(ts) = tile_size {
                            Box::new(RowWiseAppend::new_with_tile_size(*tensor, vector, *index, output, ts))
                        } else {
                            Box::new(RowWiseAppend::new(*tensor, vector, *index, output))
                        }
                    }
                    Operation::ColWiseAppend(_, _) => {
                        if let Some(ts) = tile_size {
                            Box::new(ColWiseAppend::new_with_tile_size(*tensor, vector, *index, output, ts))
                        } else {
                            Box::new(ColWiseAppend::new(*tensor, vector, *index, output))
                        }
                    }
                    _ => unreachable!("append_info only records RowWiseAppend/ColWiseAppend Maps"),
                };

                *new_node.get_meta_mut() = m.meta.clone();
                new_node.get_meta_mut().chiplet_placement = append_owners[&i];
                result.push(new_node);
                continue;
            }

            result.push(node);
        }

        result
    }
}
