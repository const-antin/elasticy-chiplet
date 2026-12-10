/*
 * This pass inlines the streamify function into its original bufferize
 * node, which contains the data that is supposed to be streamified.
 *
 * Example: Something like this in the graph:
 *
 *     Data In  ┌─────────┐Token     ┌─────────┐ Data Out
 *            ──┼Bufferize┼─── .... ─┼Streamify┼──
 *              └─────────┘          └─────────┘
 *
 * Becomes
 *                      ┌─────────┐
 *     Data In   ───────┼         ┼───────  Token Out   
 *                      │         │
 *                      │Bufferize│
 *                      │         │
 *     Token In  ───────┼         ┼───────  Data Out    
 *                      └─────────┘
 *                                 
 * Limitations: It currently does not support streamify nodes with
 * multiple bufferize sources.                  
 */

use std::collections::{HashMap, HashSet};
use dam::channel::ChannelID;
use crate::compiler::graph::{node_visitor::NodeVisitor, nodes::{Bufferize, EdgeID, Node, NodeID}};

pub struct EliminateStreamify {
    // This is used to find an implied graph that is cut at streamify and
    //  bufferize nodes.
    input_channel_to_output_channel: HashMap<EdgeID, Vec<EdgeID>>,

    // This is used to identify which subgraphs contain bufferize nodes
    bufferize_token_outputs: HashSet<EdgeID>, 

    // This is used to find the bufferize node of a token output
    token_output_to_bufferize_id: HashMap<EdgeID, NodeID>,
}

use petgraph::graphmap::UnGraphMap;
use petgraph::algo::connected_components;

/// Finds weakly connected components in a graph represented by a HashMap.
fn find_weakly_connected_components(
    nodes: HashSet<ChannelID>,
    outgoing_edges: HashMap<ChannelID, Vec<ChannelID>>,
) -> Vec<HashSet<ChannelID>> {
    let mut graph = UnGraphMap::<ChannelID, ()>::new();
    
    for node in &nodes {
        graph.add_node(*node);
    }

    // Add nodes and edges to the graph
    for (&node, neighbors) in &outgoing_edges {
        for &neighbor in neighbors {
            graph.add_node(neighbor);
            graph.add_edge(node, neighbor, ());
        }
    }

    println!("Graph: {:?}", graph);

    // Get connected components
    let mut components = vec![HashSet::new(); connected_components(&graph)];

    // Assign each node to its component
    let mut node_to_component = HashMap::new();
    let mut component_index = 0;

    for component in petgraph::algo::kosaraju_scc(&graph) {
        for &node in &component {
            node_to_component.insert(node, component_index);
        }
        component_index += 1;
    }

    // Group nodes into sets by their component
    for (node, idx) in node_to_component {
        components[idx].insert(node);
    }

    // Remove empty sets (in case of gaps)
    components.into_iter().filter(|c| !c.is_empty()).collect()
}

impl EliminateStreamify {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut annotate_bufferize = EliminateStreamify {
            input_channel_to_output_channel: HashMap::new(),
            bufferize_token_outputs: HashSet::new(),
            token_output_to_bufferize_id: HashMap::new(),
        };
        
        // Get edges of implied program graph 
        nodes.iter().for_each(|node| {
            node.accept(&mut annotate_bufferize);
        });

        // Find all weakly connected components in the graph, only keep those
        // with bufferize nodes.
        let wccs = find_weakly_connected_components(
                    nodes.iter()
                        .flat_map(|n| {
                            let mut v = Vec::new();
                            v.extend(n.get_inputs().iter().cloned());
                            v.extend(n.get_outputs().iter().cloned());
                            v
                        })
                        .collect::<HashSet<_>>(),
                    annotate_bufferize.input_channel_to_output_channel.clone());

        println!("Weakly connected components: {:?}", wccs);

        let wccs_with_bufferize = wccs.into_iter().filter(|wcc| {
            wcc.iter().any(|cid| {
                annotate_bufferize.bufferize_token_outputs.contains(&cid.clone())
            })
        });

        let (bufferizes, rest): (Vec<_>, Vec<_>) = nodes.into_iter().partition(|node| {
            node.as_any().downcast_ref::<Bufferize>().is_some()
        });

        let (streamifies, mut rest): (Vec<_>, Vec<_>) = rest.into_iter().partition(|node| {
            node.as_any().downcast_ref::<crate::compiler::graph::nodes::Streamify>().is_some()
        });

        let mut bufferizes = bufferizes.into_iter().map(|node| {
            let bufferize = node.as_any().downcast_ref::<Bufferize>().unwrap();
            (bufferize.id.clone(), bufferize.clone())
        }).collect::<HashMap<_, _>>();

        let streamify_meta = streamifies.iter().map(|node| {
            (node.get_inputs()[0], node.get_meta().clone())
        }).collect::<HashMap<_, _>>();
        let streamify_input_to_data_output = streamifies.into_iter().map(|node| {
            let streamify = node.as_any().downcast_ref::<crate::compiler::graph::nodes::Streamify>().unwrap();
            (streamify.input.clone(), streamify.output.clone())
        }).collect::<HashMap<_, _>>();

        // Replace all bufferize/streamify nodes in this WCC with a new bufferize/streamify node.
        wccs_with_bufferize.for_each(|wcc| {
            // Get all bufferize nodes in the component
            let mut bufferizes = wcc.iter().filter_map(|cid| {
                annotate_bufferize.token_output_to_bufferize_id.get(cid).and_then(|buf_id| bufferizes.remove(buf_id))
            }).collect::<Vec<_>>();

            // Set the id of one bufferize node to the id of the first one
            let id = bufferizes.get(0).unwrap().id.clone();
            let mut meta = bufferizes[0].meta.clone();
            meta.chiplet_placement = crate::compiler::graph::nodes::merged_chiplet_placement(
                bufferizes.iter().map(|b| &b.meta)
                    .chain(wcc.iter().filter_map(|cid| streamify_meta.get(cid)))
            ).expect("EliminateStreamify: incompatible chiplet ownership in Bufferize/Streamify fusion");

            // Get all streamify data_in -> data_out connections
            let streamifies = wcc.iter().filter_map(|cid| {
                streamify_input_to_data_output.get(cid).map(|_| cid.clone()).and_then(|oid| Some((*cid, oid)))
            }).collect::<HashMap<_, _>>();

            // Get all data inputs of the bufferize nodes
            let data_inputs = bufferizes.iter().flat_map(|node: &Bufferize| {
                node.data_inputs.clone()
            }).collect::<Vec<_>>();

            // Get all token outputs of the bufferize nodes
            let token_outputs = bufferizes.iter().flat_map(|node: &Bufferize| {
                node.token_outputs.clone()
            }).collect::<Vec<_>>();

            // Get all ranks of the bufferize nodes
            let ranks = bufferizes.iter().map(|node: &Bufferize| {
                node.rank
            }).collect::<Vec<_>>();
            
            // Assert that all ranks are equal
            let first_rank = ranks.first().expect("Ranks should not be empty");
            if !ranks.iter().all(|&rank| rank == *first_rank) {
                panic!("unsupported program");
            }

            let token_requests = streamifies.keys().cloned().collect::<Vec<_>>();
            
            let data_outputs = token_requests
                .iter().map(|x| 
                    streamify_input_to_data_output.get(x).unwrap().clone()
                ).collect::<Vec<_>>();

            let evict_priority = bufferizes.iter().find_map(|b| b.evict_priority);
            let tile_size = bufferizes.iter().find_map(|b| b.tile_size.clone());
            let accum_rank = bufferizes.first().map(|b| b.accum_rank).unwrap_or(None);
            let self_loop_repeat = bufferizes
                .iter()
                .map(|b| b.self_loop_repeat)
                .max()
                .unwrap_or(0);
            let storage_limit = bufferizes.iter().find_map(|b| b.storage_limit);
            // Preserve PASSTHROUGH across the merge.
            //
            // `new_inlined_streamify` hardcodes `passthrough: false`, so
            // fusing a Bufferize+Streamify pair silently dropped the flag --
            // which made cut-through mode UNREACHABLE through the standard
            // [T1] idiom (Bufferize + Streamify + Flatten), the very shape
            // that needs it. Measured: every one of the 54 BufferizeConfigs
            // in the decode layer emitted `passthrough: False` even with
            // `passthrough=True` set in the frontend and read correctly by
            // the parser (`[pt-parse] ... passthrough=Some(true)`).
            //
            // Computed BEFORE the `remove(0)` below so the first Bufferize is
            // included -- note `token_promotes_t_st_level` is computed after
            // it and therefore misses that node.
            let passthrough = bufferizes.iter().any(|b| b.passthrough);
            let permute = bufferizes.remove(0).permute;

            // Create a new bufferize node with the token outputs and data outputs
            let mut new_bufferize = Bufferize::new_inlined_streamify(
                data_inputs, 
                token_outputs, 
                token_requests,
                data_outputs, 
                ranks[0],
                permute, 
                false,
                None,
                id
            );
            // Preserve t_st-promotion intent from any source Bufferize in the
            // merged WCC. The auto-annotation pass typically runs after this
            // pass on the post-merge graph, but if it ran earlier (or it was
            // set manually on a per-node basis), we don't want to silently
            // drop it during the streamify merge.
            let token_promotes_t_st_level = bufferizes
                .iter()
                .any(|b| b.token_promotes_t_st_level);

            new_bufferize.passthrough = passthrough;
            new_bufferize.meta = meta;
            new_bufferize.evict_priority = evict_priority;
            new_bufferize.tile_size = tile_size;
            new_bufferize.accum_rank = accum_rank;
            new_bufferize.self_loop_repeat = self_loop_repeat;
            new_bufferize.token_promotes_t_st_level = token_promotes_t_st_level;
            new_bufferize.storage_limit = storage_limit;

            // Replace the old bufferize node with the new one
            rest.push(Box::new(new_bufferize));
        });

        // Re-add any Bufferize nodes that weren't matched with a Streamify
        for (_, buf) in bufferizes {
            rest.push(Box::new(buf));
        }

        rest
    }
}

impl NodeVisitor for EliminateStreamify{
    // Default behavior: If input stream is a reference, output stream is a reference.
    fn default(&mut self, node: &dyn Node) -> Box<dyn std::any::Any> {
        let inputs = node.get_inputs();
        assert!(inputs.len() == 1,
            "default() only implements single input nodes. Got {} inputs from {:?}",
            inputs.len(), node);
        node.get_inputs().iter().for_each(|input| {
            self.input_channel_to_output_channel.insert(input.clone(), node.get_outputs());
        });
        return Box::new(());
    }

    fn visit_address_reader(&mut self,node: &crate::compiler::graph::nodes::AddressReader) -> Box<dyn std::any::Any> {
        return Box::new(());
    }

    fn visit_literal(&mut self, _node: &crate::compiler::graph::nodes::Literal) -> Box<dyn std::any::Any> {
        // A zero-input source, same shape as `AddressReader` above.
        return Box::new(());
    }

    fn visit_accum_big_tile(&mut self, _node: &crate::compiler::graph::nodes::AccumBigTile) -> Box<dyn std::any::Any> {
        return Box::new(());
    }
    
    fn visit_select_gen(&mut self,node: &crate::compiler::graph::nodes::SelectGen) -> Box<dyn std::any::Any> {
        return Box::new(());
    }

    fn visit_accum(&mut self, _node: &crate::compiler::graph::nodes::Accum) -> Box<dyn std::any::Any> {
        return Box::new(());
    }

    fn visit_bufferize(&mut self, node: &crate::compiler::graph::nodes::Bufferize) -> Box<dyn std::any::Any> {
        assert!(node.token_outputs.len() == 1, "Bufferize node should only have one token output.");
        self.bufferize_token_outputs.insert(node.token_outputs[0].clone());
        node.token_outputs.iter().for_each(|output| {
            self.token_output_to_bufferize_id.insert(output.clone(), node.id);
        });
        return Box::new(());
    }

    fn visit_eager_merge(&mut self,node: &crate::compiler::graph::nodes::EagerMerge) -> Box<dyn std::any::Any> {
        for input in &node.inputs {
            self.input_channel_to_output_channel.insert(input.clone(), vec![node.output.clone()]);
        }
        return Box::new(());
    }

    fn visit_concatenate(&mut self, node: &crate::compiler::graph::nodes::Concatenate) -> Box<dyn std::any::Any> {
        // Reference streams are only allowed in Data input.
        for input in &node.inputs {
            self.input_channel_to_output_channel.insert(input.clone(), vec![node.output.clone()]);
        }
        return Box::new(());
    }

    fn visit_enumerate(&mut self, node: &crate::compiler::graph::nodes::Enumerate) -> Box<dyn std::any::Any> {
        // Reference stream only propagates to first output.
        assert!(node.inputs.len() == 1, "Enumerate node should only have one input.");
        self.input_channel_to_output_channel.insert(node.inputs[0].clone(), vec![node.outputs[0].clone()]);
        return Box::new(());
    }

    fn visit_flatmap(&mut self, node: &crate::compiler::graph::nodes::FlatMap) -> Box<dyn std::any::Any> {
        // Special case: Two reference streams can propagate differently.
        if node.in_stream.is_some() {
            self.input_channel_to_output_channel.insert(node.in_stream.unwrap().clone(), vec![node.fn_send.unwrap().clone()]);
            self.input_channel_to_output_channel.insert(node.fn_rcv.clone(), vec![node.out_stream.clone()]);
        }
        return Box::new(());
    }

    fn visit_map(&mut self, node: &crate::compiler::graph::nodes::Map) -> Box<dyn std::any::Any> {
        // TODO: We could make this here more precise. For instance,
        // the ID_A function only propagates the reference stream from the first input
        for input in node.inputs.iter() {
            self.input_channel_to_output_channel.insert(*input, vec![node.output.clone()]);
        }
        return Box::new(());
    }

    fn visit_cache_read_addr_gen(&mut self, node: &crate::compiler::graph::nodes::CacheReadAddrGen) -> Box<dyn std::any::Any> {
        // Same treatment as visit_map: both idx and seq_len can reach the address output.
        let outs = node.get_outputs();
        for input in node.get_inputs() {
            self.input_channel_to_output_channel.insert(input, outs.clone());
        }
        Box::new(())
    }

    fn visit_cache_write_addr_gen(&mut self, node: &crate::compiler::graph::nodes::CacheWriteAddrGen) -> Box<dyn std::any::Any> {
        let outs = node.get_outputs();
        for input in node.get_inputs() {
            self.input_channel_to_output_channel.insert(input, outs.clone());
        }
        Box::new(())
    }

    fn visit_matmul_t(&mut self, node: &crate::compiler::graph::nodes::MatmulT) -> Box<dyn std::any::Any> {
        let outs = node.get_outputs();
        for input in node.get_inputs() {
            self.input_channel_to_output_channel.insert(input, outs.clone());
        }
        Box::new(())
    }

    fn visit_systolic_array(
        &mut self,
        node: &crate::compiler::graph::nodes::SystolicArray,
    ) -> Box<dyn std::any::Any> {
        let outs = node.get_outputs();
        for input in node.get_inputs() {
            self.input_channel_to_output_channel.insert(input, outs.clone());
        }
        Box::new(())
    }

    fn visit_random_address_writer(
        &mut self,
        node: &crate::compiler::graph::nodes::RandomAddressWriter,
    ) -> Box<dyn std::any::Any> {
        let outs = node.get_outputs();
        for input in node.get_inputs() {
            self.input_channel_to_output_channel.insert(input, outs.clone());
        }
        Box::new(())
    }

    fn visit_shuffle(&mut self, node: &crate::compiler::graph::nodes::Shuffle) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input, vec![node.output]);
        Box::new(())
    }

    fn visit_partition(&mut self, node: &crate::compiler::graph::nodes::Partition) -> Box<dyn std::any::Any> {
        // Reference streams are only allowed in Data input.
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
        return Box::new(());
    }

    fn visit_reassemble(&mut self, node: &crate::compiler::graph::nodes::Reassemble) -> Box<dyn std::any::Any> {
        // Reference streams are only allowed in Data input.
        for input in node.inputs.iter() {
            self.input_channel_to_output_channel.insert(input.clone(), vec![node.output.clone()]);
        }
        return Box::new(());
    }

    fn visit_repeat(&mut self, node: &crate::compiler::graph::nodes::Repeat) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        return Box::new(());
    }

    fn visit_repeat_ref(&mut self, node: &crate::compiler::graph::nodes::RepeatRef) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]); 
        self.input_channel_to_output_channel.insert(node.count.clone(), vec![]); // There is no streamify here, kill.
        return Box::new(());
    }

    fn visit_scan(&mut self, _node: &crate::compiler::graph::nodes::Scan) -> Box<dyn std::any::Any> {
        return Box::new(());
    }

    fn visit_streamify(&mut self, _node: &crate::compiler::graph::nodes::Streamify)  -> Box<dyn std::any::Any> {
        return Box::new(()); // Don't map anything here, since output is not a reference stream.
    }

    fn visit_unzip(&mut self, _node: &crate::compiler::graph::nodes::Unzip) -> Box<dyn std::any::Any> {
        panic!("Pass should run after Eliminate pass. No Unzip nodes should be present.")
    }

    fn visit_zip(&mut self, _node: &crate::compiler::graph::nodes::Zip) -> Box<dyn std::any::Any> {
        panic!("Pass should run after Eliminate pass. No Zip nodes should be present.")
    }

    fn visit_retile_streamify(&mut self, node: &crate::compiler::graph::nodes::RetileStreamify) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        return Box::new(());
    }

    fn visit_broadcast(&mut self, node: &crate::compiler::graph::nodes::Broadcast) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
        return Box::new(());
    }

    fn visit_flatten(&mut self, node: &crate::compiler::graph::nodes::Flatten) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        return Box::new(());
    }

    fn visit_parallelize(&mut self, node: &crate::compiler::graph::nodes::Parallelize) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
        return Box::new(());
    }

    fn visit_step_parallelize(&mut self,node: &crate::compiler::graph::nodes::StepParallelize) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), node.outputs.iter().map(|o| o.clone()).collect());
        return Box::new(());
    }

    fn visit_step_deparallelize(&mut self,node: &crate::compiler::graph::nodes::StepDeparallelize) -> Box<dyn std::any::Any> {
        for input in node.input.iter() {
            self.input_channel_to_output_channel.insert(input.clone(), vec![node.outputs.clone()]);
        }
        return Box::new(());
    }

    fn visit_parallelism_rescale(
        &mut self,
        node: &crate::compiler::graph::nodes::ParallelismRescale,
    ) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel
            .insert(node.input, vec![node.output]);
        Box::new(())
    }

    fn visit_promote(&mut self, node: &crate::compiler::graph::nodes::Promote) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        return Box::new(());
    }

    fn visit_reshape(&mut self, node: &crate::compiler::graph::nodes::Reshape) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        return Box::new(());
    }

    fn visit_repeat_static(&mut self, node: &crate::compiler::graph::nodes::RepeatStatic) -> Box<dyn std::any::Any> {
        self.input_channel_to_output_channel.insert(node.input.clone(), vec![node.output.clone()]);
        return Box::new(());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::graph::nodes::{Bufferize, Partition, Reassemble, Repeat, Streamify};

    #[test]
    fn test_simple_annotation() {
        let cids = (0..3).map(|_| EdgeID::new()).collect::<Vec<EdgeID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[1].clone(), 1)),
            Box::new(Streamify::new(cids[1].clone(), cids[2].clone())),
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        assert!(annotated_nodes.len() == 1, "Expected 1 node, got {} {:?}", annotated_nodes.len(), annotated_nodes);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().data_outputs[0] == cids[2]);
        assert!(annotated_nodes[0].as_any().downcast_ref::<Bufferize>().unwrap().token_requests[0] == cids[1]);
    }

    #[test]
    fn test_annotation_with_repeat() {
        let cids = (0..5).map(|_| EdgeID::new()).collect::<Vec<EdgeID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[1].clone(), 0)),
            Box::new(Repeat::new(cids[1].clone(), cids[4].clone(), cids[2].clone())),
            Box::new(Streamify::new(cids[2].clone(), cids[3].clone())),
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        assert!(annotated_nodes.len() == 2);

        let node = annotated_nodes.iter().find(|n| 
            n.as_any().downcast_ref::<Bufferize>().is_some())
            .and_then(|n| n.as_any().downcast_ref::<Bufferize>())
            .unwrap();

        assert!(node.data_outputs[0] == cids[3]);
        assert!(node.token_requests[0] == cids[2]);
    }

    #[test]
    fn test_annotation_with_partition() {
        let cids = (0..7).map(|_| EdgeID::new()).collect::<Vec<EdgeID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[1].clone(), 0)),
            Box::new(Partition::new(cids[1].clone(), cids[6].clone(), vec![cids[2].clone(), cids[3].clone()], 1, 0)),
            Box::new(Streamify::new(cids[2].clone(), cids[4].clone())),
            Box::new(Streamify::new(cids[3].clone(), cids[5].clone())),
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        assert!(annotated_nodes.len() == 2);
        
        let node = annotated_nodes.iter().find(|n| 
            n.as_any().downcast_ref::<Bufferize>().is_some())
            .and_then(|n| n.as_any().downcast_ref::<Bufferize>())
            .unwrap();


        assert!(
            node.data_outputs[0] == cids[5] && node.data_outputs[1] == cids[4] && node.token_requests[0] == cids[3] && node.token_requests[1] == cids[2] ||
            node.data_outputs[0] == cids[4] && node.data_outputs[1] == cids[5] && node.token_requests[0] == cids[2] && node.token_requests[1] == cids[3]
        );
    }

    #[test]
    fn test_merge_annotation() {
        let cids = (0..7).map(|_| EdgeID::new()).collect::<Vec<EdgeID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[2].clone(), 0)),
            Box::new(Bufferize::new(cids[1].clone(), cids[3].clone(), 0)),
            Box::new(Reassemble::new(vec![cids[2], cids[3]], cids[4], cids[5], 1, 4, vec![1, 2, 3], 0, 3)),
            Box::new(Streamify::new(cids[5].clone(), cids[6].clone()))
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        println!("Annotated nodes: {:?}", annotated_nodes);

        assert!(annotated_nodes.len() == 2, "Expected 2 nodes, got {} {:?}", annotated_nodes.len(), annotated_nodes);

        let bufferize = annotated_nodes
            .iter()
            .find(|n| 
                n.as_any().downcast_ref::<Bufferize>().is_some())
            .and_then(|n| n.as_any().downcast_ref::<Bufferize>())
            .unwrap();
        let _reassemble = annotated_nodes
            .iter()
            .find(|n| 
                n.as_any().downcast_ref::<Reassemble>().is_some())
            .and_then(|n| n.as_any().downcast_ref::<Reassemble>())
            .unwrap();

        assert!(bufferize.data_outputs[0] == cids[6]);
    }

    #[test]
    fn test_fork_merge_annotation () {
        let cids = (0..11).map(|_| EdgeID::new()).collect::<Vec<EdgeID>>();
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Bufferize::new(cids[0].clone(), cids[2].clone(), 0)),
            Box::new(Bufferize::new(cids[1].clone(), cids[3].clone(), 0)),
            Box::new(Reassemble::new(vec![cids[2], cids[3]], cids[4], cids[5], 1, 4, vec![1, 2, 3], 0, 3)),
            Box::new(Partition::new(cids[5], cids[8].clone(), vec![cids[6].clone(), cids[7].clone()], 1, 0)),
            Box::new(Streamify::new(cids[6].clone(), cids[9].clone())),
            Box::new(Streamify::new(cids[7].clone(), cids[10].clone()))
        ];

        let annotated_nodes = EliminateStreamify::run(nodes);
        assert!(annotated_nodes.len() == 3, "Expected 3 nodes, got {} {:?}", annotated_nodes.len(), annotated_nodes);

        let bufferize = annotated_nodes
            .iter()
            .find(|n| 
                n.as_any().downcast_ref::<Bufferize>().is_some())
            .and_then(|n| n.as_any().downcast_ref::<Bufferize>())
            .unwrap();
        let _reassemble = annotated_nodes
            .iter()
            .find(|n| 
                n.as_any().downcast_ref::<Reassemble>().is_some())
            .and_then(|n| n.as_any().downcast_ref::<Reassemble>())
            .unwrap();

        println!("Nodes: {:?}", annotated_nodes);

        assert!(bufferize.data_outputs[0] != bufferize.data_outputs[1]);
        assert!(bufferize.token_requests[0] != bufferize.token_requests[1]);

        assert!(bufferize.data_inputs.len() == 2);
        assert!(bufferize.data_outputs.len() == 2);
        assert!(bufferize.token_requests.len() == 2);
        assert!(bufferize.token_outputs.len() == 2);

    }
}
