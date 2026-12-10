/* This pass seperates the graph into islands of equal data rates  
 * I believe this analysis can later be used to make optimizing    
 * for performance easier.                                         
 *                                                                 
 * These nodes all have the same data rate
 *                                                                 
 *   │            │         │                                      
 *   │            │         │                                      
 *   │  ┌───────┐ │┌───────┐│ ┌───────┐                            
 *   ▼  │       │ ▼│       │▼ │       │                            
 *  ────┼  Map  ┼──┼  Map  ┼──┼ Accum ┼────                        
 *      │       │  │       │ ▲│       │ ▲                          
 *      └───────┘  └───────┘ │└───────┘ │                          
 *                           │          │                          
 *                           │          │                          
 *                                                                 
 *                           These ones don't                     
 * 
 * Furthermore, we can statically tell that the output rate 
 * of the accum node is definitely lower than the input rate
 * We can use this information to heuristically choose SIMD
 * widths for all of the channels. 
 * 
 * In the graph, the first three channels are of the same data rate,
 * so they should all have equal SIMD widths. The last channel is
 * of a lower data rate, so it will probably be okay to assign it 
 * a lower SIMD width.
 * 
 * The implementation builds a graph. Channels are nodes. 
 * Arcs represent the data rate relationship between channels.
 * Then, a DFS is performed on the graph to determine the
 * throughput category of each channel.
 */

use std::collections::{HashMap, HashSet};

use dam::channel::ChannelID;
use crate::compiler::graph::{node_visitor::NodeVisitor, nodes::{Broadcast, Enumerate, FlatMap, Flatten, Map, Node, Promote, RepeatRef, Unzip, Zip}};

pub struct ThroughputIsles {
    equal_throughput_arcs: Vec<(ChannelID, ChannelID)>,
    less_throughput_arcs: Vec<(ChannelID, ChannelID)>,
}

impl ThroughputIsles {
    // Input: STeP Graph 
    // Output: Vector of usize, where each usize is a color
    //         representing the dataflow rate group of each node
    //         in the graph. node[i] has color output[i].
    pub fn run(nodes: &Vec<Box<dyn Node>>) -> HashMap<ChannelID, usize> {
        let mut isle_pass = ThroughputIsles {
            equal_throughput_arcs: Vec::new(),
            less_throughput_arcs: Vec::new()
        };
        
        // Build up arcs that represent relationships between channels
        nodes.iter().for_each(|n| {n.accept(&mut isle_pass);});

        // Build Isles 
        let colors = isle_pass.build_colors(nodes);

        // Build up relationships between the isles
        isle_pass.order_isles(&colors);

        colors
    }

    fn build_colors(&self, step_nodes: &Vec<Box<dyn Node>>) -> HashMap<ChannelID, usize> {
        // For the coloring problem, the edges of the graph become the nodes and nodes become the edges
        let nodes = step_nodes.iter().flat_map(|n| {
            let io_node = n.get_inputs().into_iter().chain((n.get_outputs().into_iter()).collect::<Vec<_>>());
            io_node
        }).collect::<HashSet<_>>();

        let mut node_to_color: HashMap<ChannelID, usize> = HashMap::new();
        
        // Build a map of node to edges
        let mut edges_of_node: HashMap<ChannelID, Vec<ChannelID>> = HashMap::new();
        nodes.iter().for_each(|n| {
            edges_of_node.insert(n.clone(), Vec::new());
        });

        self.equal_throughput_arcs.iter().for_each(|(a, b)| {
            edges_of_node.entry(a.clone()).and_modify(|e| e.push(b.clone()));
            edges_of_node.entry(b.clone()).and_modify(|e| e.push(a.clone()));
        });

        let mut color_id = 0;
        nodes.iter().for_each(|n| {
            if !node_to_color.contains_key(n) {
                ThroughputIsles::dfs_color(n.clone(), color_id, &mut node_to_color, &edges_of_node);
                color_id += 1;
            }
        });
        node_to_color
    }

    fn dfs_color(node: ChannelID, color_id: usize, node_to_color: &mut HashMap<ChannelID, usize>, edges_of_node: &HashMap<ChannelID, Vec<ChannelID>>) {
        if node_to_color.contains_key(&node) {
            return;
        }
        node_to_color.insert(node.clone(), color_id);
        edges_of_node.get(&node).unwrap().iter().for_each(|n| ThroughputIsles::dfs_color(n.clone(), color_id, node_to_color, edges_of_node));
    }

    fn order_isles(&mut self, colors: &HashMap<ChannelID, usize>) {
        // Every node that has no less-than arc, is of throughput category 0
        // Every node that has a path of size on going out from it, is of throughput category 1
        // Every node that has a path of size two going out from it, is of throughput category 2
        // ...

        let mut arcs: HashMap<usize, Vec<usize>> = HashMap::new();
        self.less_throughput_arcs.iter().for_each(|(a, b)| {
            let source_group = *colors.get(a).unwrap();
            let target_group = *colors.get(b).unwrap();

            arcs.entry(source_group)
                .and_modify(|v|v.push(target_group))
                .or_insert(vec![target_group]);
        });

        let groups = colors.values().collect::<HashSet<_>>();
        let mut group_to_rank: HashMap<usize, usize> = HashMap::new();

        groups.iter().for_each(|g| {
            self.dfs_isles(**g, &arcs, &mut group_to_rank);
        });

        // group_to_rank.iter().for_each(|(g, r)| {
        //     println!("Group: {} Rank: {}", g, r);
        // });
    }

    fn dfs_isles(&self, group: usize, arcs: &HashMap<usize, Vec<usize>>, group_to_rank: &mut HashMap<usize, usize>) -> usize {
        if group_to_rank.contains_key(&group) {
            return *group_to_rank.get(&group).unwrap();
        }
        
        let rank = arcs.get(&group).unwrap_or(&Vec::new()).iter().map(|n| {
            self.dfs_isles(*n, arcs, group_to_rank)
        }).max().unwrap_or(0) + 1usize;
        
        group_to_rank.insert(group, rank);
        
        rank
    }
}

impl NodeVisitor for ThroughputIsles {
    fn visit_broadcast(&mut self, node: &Broadcast) -> Box<dyn std::any::Any> { 
        node.outputs.iter().for_each(|o| self.equal_throughput_arcs.push((node.input, *o)));
        return Box::new(());
    }
    fn visit_enumerate(&mut self, node: &Enumerate) -> Box<dyn std::any::Any> { 
        assert!(node.inputs.len() == 1, "Enumerate only supports one input stream.");
        node.outputs.iter().for_each(|o| self.equal_throughput_arcs.push((node.inputs[0], *o))); // TODO: I def have to refactor this into two discrete outputs
        return Box::new(());
    }
    fn visit_flatmap(&mut self, node: &FlatMap) -> Box<dyn std::any::Any> {
        node.in_stream.iter().for_each(|i| self.equal_throughput_arcs.push((*i, node.fn_send.unwrap())));
        self.equal_throughput_arcs.push((node.fn_rcv, node.out_stream));
        return Box::new(());
    }
    fn visit_flatten(&mut self, node: &Flatten) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.input, node.output));
        return Box::new(());
    }
    fn visit_map(&mut self, node: &Map) -> Box<dyn std::any::Any> {
        node.inputs.iter().for_each(|i| self.equal_throughput_arcs.push((*i, node.output)));
        return Box::new(());
    }
    fn visit_promote(&mut self, node: &Promote) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.input, node.output));
        return Box::new(());
    }
    fn visit_repeat_ref(&mut self, node: &RepeatRef) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.count, node.output));
        return Box::new(());
    }
    fn visit_unzip(&mut self, node: &Unzip) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.input[0], node.output1));
        self.equal_throughput_arcs.push((node.input[1], node.output2));
        return Box::new(());
    }
    fn visit_zip(&mut self, node: &Zip) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.input1, node.output[0]));
        return Box::new(());
    }

    fn default(&mut self, _node: &dyn Node) -> Box<dyn std::any::Any> {
        return Box::new(());
    }

    fn visit_accum(&mut self, node: &crate::compiler::graph::nodes::Accum) -> Box<dyn std::any::Any> {
        node.inputs.iter().for_each(|i| self.less_throughput_arcs.push((node.output, *i)));
        return Box::new(());
    }

    fn visit_accum_retile(
        &mut self,
        node: &crate::compiler::graph::nodes::AccumRetile,
    ) -> Box<dyn std::any::Any> {
        self.less_throughput_arcs.push((node.output, node.input));
        return Box::new(());
    }

    fn visit_bufferize(&mut self, node: &crate::compiler::graph::nodes::Bufferize) -> Box<dyn std::any::Any> {
        node.token_requests.iter().zip(node.data_outputs.iter()).for_each(|(r, d)| self.less_throughput_arcs.push((*r, *d)));
        node.token_outputs.iter().zip(node.data_inputs.iter()).for_each(|(o, i)| self.less_throughput_arcs.push((*o, *i)));
        return Box::new(());
    }

    fn visit_fnblock(&mut self, _node: &crate::compiler::graph::nodes::FnBlock) -> Box<dyn std::any::Any> {
        todo!()
    }

    fn visit_reshape(&mut self, node: &crate::compiler::graph::nodes::Reshape) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.input, node.output));
        return Box::new(());
    }

    fn visit_scan(&mut self, node: &crate::compiler::graph::nodes::Scan) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.input, node.output));
        return Box::new(());
    }

    fn visit_parallelize(&mut self, node: &crate::compiler::graph::nodes::Parallelize) -> Box<dyn std::any::Any> {
        node.outputs.iter().for_each(|o| self.equal_throughput_arcs.push((node.input, *o)));
        return Box::new(());
    }

    fn visit_parallelism_rescale(
        &mut self,
        node: &crate::compiler::graph::nodes::ParallelismRescale,
    ) -> Box<dyn std::any::Any> {
        self.equal_throughput_arcs.push((node.input, node.output));
        Box::new(())
    }
}
