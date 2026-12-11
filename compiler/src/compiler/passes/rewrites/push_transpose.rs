use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;

use crate::compiler::graph::{function::Operation, node_visitor::NodeVisitor, nodes::Node};
pub struct PushTranspose<'a> {
    channels_to_transpose: HashMap<ChannelID, usize>,
    input_to_node: HashMap<ChannelID, &'a Box<dyn Node>>,
    output_to_node: HashMap<ChannelID, &'a Box<dyn Node>>,
    cur_transpose_id: usize,
}

impl<'a> PushTranspose<'a> {
    pub fn push_transpose(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut push_transpose = PushTranspose {
            channels_to_transpose: HashMap::new(),
            input_to_node: HashMap::new(),
            output_to_node: HashMap::new(),
            cur_transpose_id: 0,
        };

        for node in nodes.iter() {
            for input in node.get_inputs().iter() {
                push_transpose.input_to_node.insert(*input, node);
            }
            for output in node.get_outputs().iter() {
                push_transpose.output_to_node.insert(*output, node);
            }
        }

        let mut q = std::collections::VecDeque::new();
        for node in nodes.iter() {
            if let Some(map_node) = node
                .as_any()
                .downcast_ref::<crate::compiler::graph::nodes::Map>()
            {
                if let Some(op) = map_node.func.operations.first() {
                    if let Operation::Matmul(_, _) = op.0 {
                        let input_to_transpose = node.get_inputs()[1];
                        let id = push_transpose.next_transpose_id();
                        push_transpose
                            .channels_to_transpose
                            .insert(input_to_transpose, id);
                        q.push_back(
                            *push_transpose
                                .output_to_node
                                .get(&input_to_transpose)
                                .unwrap_or_else(|| {
                                    panic!(
                                        "Output not associated with any node: {:?}",
                                        input_to_transpose
                                    )
                                }),
                        );
                    }
                }
            }
        }

        println!(
            "Nodes that need to be replaced with their transposed version: {:?}",
            q
        );

        // Fix-Point: Let changes propagate through the graph.
        while let Some(node) = q.pop_front() {
            let changed = node.accept(&mut push_transpose);
            if let Some(changed) = changed.downcast_ref::<bool>() {
                if *changed {
                    // println!("Node {:?} pushed a change up the graph", node);
                    for input in node.get_inputs().iter() {
                        q.push_back(*push_transpose.output_to_node.get(input).unwrap_or_else(
                            || panic!("Output not associated with any node: {:?}", input),
                        ));
                    }
                } else {
                    // println!("Node {:?} did not push a change up the graph", node);
                }
            }
        }

        let channels_to_transpose = push_transpose.channels_to_transpose;
        let mut transposed_ids = HashSet::new();
        let transposed_nodes = nodes
            .into_iter()
            .map(|mut node| {
                // Sink nodes (e.g. OffChipStore, IndexedRangeWriter) have no outputs
                // and need no transpose bookkeeping -- pass them through
                // unchanged rather than dropping them. Filtering them out here
                // previously deleted every zero-output node from the graph on
                // every call, even when there was no Matmul node at all (a
                // "no-op" in name only): with a real sink-consuming node gone,
                // its producer's output channel had no registered consumer,
                // so the port-assignment pass treated it as an unconsumed
                // sink and never requested it a lane -- codegen then silently
                // fell back to a sentinel value that isn't a valid physical
                // port, corrupting the emitted BSV.
                let Some(&output) = node.get_outputs().first() else {
                    return node;
                };

                // Remove all matmul nodes with their transposed counterpart.
                if let Some(node) = node
                    .as_any_mut()
                    .downcast_mut::<crate::compiler::graph::nodes::Map>()
                {
                    if let Some(op) = node.func.operations.first() {
                        if let Operation::Matmul(a, b) = &op.0 {
                            node.func.operations[0].0 = Operation::MatmulT(a.clone(), b.clone());
                        }
                    }
                }

                // Set all inputs that fed into matmul nodes to be transposed.
                if channels_to_transpose.contains_key(&output) {
                    if let Some(node) =
                        node.as_any_mut()
                            .downcast_mut::<crate::compiler::graph::nodes::AddressReaderRef>()
                    {
                        node.transposed_read = !node.transposed_read;
                        // let tile_size = node.tile_size.clone().unwrap();
                        // node.tile_size = Some([tile_size[1].clone(), tile_size[0].clone()]);
                        transposed_ids.insert(
                            channels_to_transpose
                                .get(&output)
                                .unwrap_or_else(|| panic!("Internal error."))
                                .clone(),
                        );
                        // println!("New node: {:?}", node);
                        Box::new(node.clone())
                    } else if let Some(node) =
                        node.as_any_mut()
                            .downcast_mut::<crate::compiler::graph::nodes::AddressReader>()
                    {
                        node.transposed_read = !node.transposed_read;
                        // let tile_size = node.tile_size.clone().unwrap();
                        // node.tile_size = Some([tile_size[1].clone(), tile_size[0].clone()]);
                        transposed_ids.insert(
                            channels_to_transpose
                                .get(&output)
                                .unwrap_or_else(|| panic!("Internal error."))
                                .clone(),
                        );
                        // println!("New node: {:?}", node);
                        Box::new(node.clone())
                    } else {
                        node
                    }
                } else {
                    node
                }
            })
            .collect::<Vec<_>>();

        for (channel, id) in channels_to_transpose.iter() {
            if !transposed_ids.contains(id) {
                panic!("Channel {:?} was not transposed.", channel);
            }
        }
        transposed_nodes
    }

    fn next_transpose_id(&mut self) -> usize {
        let id = self.cur_transpose_id;
        self.cur_transpose_id += 1;
        id
    }
}

macro_rules! propagate_up {
    ($self:ident, $input:expr, $output:expr) => {
        if $self.channels_to_transpose.contains_key(&$output) {
            if $self.channels_to_transpose.contains_key(&$input) {
                println!(
                    "No transpose needed for {:?} -> {:?}. Input already has a transpose.",
                    $input, $output
                );
                false
            } else {
                println!("Pushing transpose for {:?} -> {:?}", $input, $output);
                $self.channels_to_transpose.insert(
                    $input,
                    $self
                        .channels_to_transpose
                        .get(&$output)
                        .unwrap_or_else(|| panic!("Internal error."))
                        .clone(),
                );
                true
            }
        } else {
            println!(
                "No transpose needed for {:?} -> {:?}. Output does not have a transpose.",
                $input, $output
            );
            false
        }
    };
}

impl<'a> NodeVisitor for PushTranspose<'a> {
    fn visit_map(&mut self, node: &crate::compiler::graph::nodes::Map) -> Box<dyn std::any::Any> {
        panic!("We got to a map node! Tf? {:?}", node);
    }

    fn visit_accum(&mut self, node: &crate::compiler::graph::nodes::Accum) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.inputs[0], node.output))
    }

    fn visit_accum_logical_tile(
        &mut self,
        node: &crate::compiler::graph::nodes::AccumLogicalTile,
    ) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.input_in, node.sum))
    }

    fn visit_accum_retile(
        &mut self,
        node: &crate::compiler::graph::nodes::AccumRetile,
    ) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.input, node.output))
    }

    fn visit_address_reader(
        &mut self,
        node: &crate::compiler::graph::nodes::AddressReader,
    ) -> Box<dyn std::any::Any> {
        println!(
            "Address reader {:?} will have to read in a tranposed way.",
            node
        );
        Box::new(false)
    }

    fn visit_address_writer(
        &mut self,
        _node: &crate::compiler::graph::nodes::AddressWriter,
    ) -> Box<dyn std::any::Any> {
        panic!("Write to address is not supported.")
    }

    fn visit_broadcast(
        &mut self,
        node: &crate::compiler::graph::nodes::Broadcast,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.outputs
                .iter()
                .map(|output| propagate_up!(self, node.input, *output))
                .collect::<Vec<_>>()
                .into_iter()
                .any(|changed| changed),
        )
    }

    fn visit_bufferize(
        &mut self,
        node: &crate::compiler::graph::nodes::Bufferize,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.data_inputs
                .iter()
                .zip(node.data_outputs.iter())
                .map(|(input, output)| propagate_up!(self, *input, *output))
                .collect::<Vec<_>>()
                .into_iter()
                .any(|changed| changed),
        )
    }

    fn visit_concatenate(
        &mut self,
        node: &crate::compiler::graph::nodes::Concatenate,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.inputs
                .iter()
                .map(|input| propagate_up!(self, *input, node.output))
                .collect::<Vec<_>>()
                .into_iter()
                .any(|changed| changed),
        )
    }

    // fn visit_dyn_off_chip_load(
    //     &mut self,
    //     node: &crate::compiler::graph::nodes::DynOffChipLoad,
    // ) -> Box<dyn std::any::Any> {
    //     // println!(
    //     //     "Dyn off chip load {:?} will have to read in a tranposed way.",
    //     //     node
    //     // );
    //     return Box::new(false);
    // }

    fn visit_enumerate(
        &mut self,
        node: &crate::compiler::graph::nodes::Enumerate,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            propagate_up!(self, node.inputs[0], node.outputs[0])
                || propagate_up!(self, node.inputs[0], node.outputs[1]),
        )
    }

    fn visit_filter(
        &mut self,
        node: &crate::compiler::graph::nodes::Filter,
    ) -> Box<dyn std::any::Any> {
        Box::new(
            node.inputs
                .iter()
                .map(|input| propagate_up!(self, *input, node.output))
                .collect::<Vec<_>>()
                .into_iter()
                .any(|changed| changed),
        )
    }

    fn visit_flatmap(
        &mut self,
        node: &crate::compiler::graph::nodes::FlatMap,
    ) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.fn_rcv, node.out_stream))
    }

    fn visit_flatten(
        &mut self,
        node: &crate::compiler::graph::nodes::Flatten,
    ) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.input, node.output))
    }

    fn visit_fnblock(
        &mut self,
        _node: &crate::compiler::graph::nodes::FnBlock,
    ) -> Box<dyn std::any::Any> {
        panic!("Push_transpose is not implemented for a fnblock node yet.")
    }

    fn visit_matmul_t(
        &mut self,
        _node: &crate::compiler::graph::nodes::MatmulT,
    ) -> Box<dyn std::any::Any> {
        panic!("A transpose was requested from a matmul_t node, which is not supported.")
    }

    fn visit_parallelize(
        &mut self,
        _node: &crate::compiler::graph::nodes::Parallelize,
    ) -> Box<dyn std::any::Any> {
        panic!("Push_transpose is not implemented for a parallelize node yet.")
    }

    fn visit_partition(
        &mut self,
        _node: &crate::compiler::graph::nodes::Partition,
    ) -> Box<dyn std::any::Any> {
        panic!("Push_transpose is not implemented for a partition node yet.")
    }

    fn visit_promote(
        &mut self,
        node: &crate::compiler::graph::nodes::Promote,
    ) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.input, node.output))
    }

    fn visit_reassemble(
        &mut self,
        _node: &crate::compiler::graph::nodes::Reassemble,
    ) -> Box<dyn std::any::Any> {
        panic!("Push_transpose is not implemented for a reassemble node yet.")
    }

    fn visit_reshape(
        &mut self,
        node: &crate::compiler::graph::nodes::Reshape,
    ) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.input, node.output))
    }

    fn visit_retile_streamify(
        &mut self,
        node: &crate::compiler::graph::nodes::RetileStreamify,
    ) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.input, node.output))
    }

    fn visit_scan(&mut self, node: &crate::compiler::graph::nodes::Scan) -> Box<dyn std::any::Any> {
        Box::new(propagate_up!(self, node.input, node.output))
    }

    fn default(&mut self, node: &dyn Node) -> Box<dyn std::any::Any> {
        panic!("Unhandled node type: {:?}", node);
    }
}
