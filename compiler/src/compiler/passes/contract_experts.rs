/* Some backends, like bluespec, can run into issues when the top module has too many internal module instances.
  Introducing module hierarchy is a workaround for this. Module hierarchy can easily be introduced by
   giving every single expert its unique submodule.
*/

use std::collections::HashMap;

use dam::channel::ChannelID;

use crate::compiler::graph::{node_visitor::NodeVisitor, nodes::Node};

pub struct ContractExperts {
    queue: Vec<usize>,
    input_to_node_ids: HashMap<ChannelID, usize>,
    output_to_node_ids: HashMap<ChannelID, usize>,
    node_ids_in_this_module: Vec<usize>,
}

impl ContractExperts {
    fn new(nodes: &Vec<Box<dyn Node>>) -> Self {
        let mut input_to_node_ids: HashMap<ChannelID, usize> = HashMap::new();
        let mut output_to_node_ids: HashMap<ChannelID, usize> = HashMap::new();

        for node in nodes {
            if node
                .as_any()
                .downcast_ref::<crate::compiler::graph::nodes::Partition>()
                .is_some()
            {
                // Skip partitions, they are not part of the current module
                continue;
            }
            if node
                .as_any()
                .downcast_ref::<crate::compiler::graph::nodes::Reassemble>()
                .is_some()
            {
                // Skip reassemble nodes, they are not part of the current module
                continue;
            }
            for input in node.get_inputs() {
                input_to_node_ids.insert(input, node.get_id());
            }
            for output in node.get_outputs() {
                output_to_node_ids.insert(output, node.get_id());
            }
        }

        let queue = vec![];

        ContractExperts {
            input_to_node_ids,
            output_to_node_ids,
            node_ids_in_this_module: vec![],
            queue,
        }
    }

    // TODO: This here runs exactly once. It only does one contraction, even thought more could be possible.
    pub fn run(mut nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut submodules = None;
        let mut partition_clone = None;
        {
            for node in nodes.iter() {
                if let Some(partition) = node
                    .as_any()
                    .downcast_ref::<crate::compiler::graph::nodes::Partition>()
                {
                    partition_clone = Some(partition.clone());
                    break;
                }
            }
        }
        if let Some(partition) = partition_clone {
            submodules = Some(ContractExperts::find_submodules(&mut nodes, &partition));
        }

        if submodules.is_none() {
            eprintln!("No hypernode found, returning original nodes.");
            return nodes; // No hypernode found, return original nodes
        }

        let submodules = submodules.unwrap();
        let mut id_to_node = nodes
            .into_iter()
            .map(|node| (node.get_id(), node))
            .collect::<std::collections::HashMap<_, _>>();
        let mut nodes = vec![];
        for submodule in &submodules {
            let mut submodule_nodes = vec![];
            for node_id in submodule {
                if let Some(node) = id_to_node.remove(&node_id) {
                    submodule_nodes.push(node);
                }
            }
            println!("Hypernode nodes: {:?}", submodule_nodes);
            let hypernode = ContractExperts::turn_into_hypernode(submodule_nodes);
            nodes.push(hypernode);
        }
        for (_id, node) in id_to_node {
            // If there are any nodes left that were not part of any submodule, add them as is
            println!(
                "Node {:?} was not part of any submodule, adding it as is.",
                node
            );
            nodes.push(node);
        }

        println!(
            "Created {} hypernodes from {}, submodules",
            nodes.len(),
            submodules.len()
        );
        // println!("Nodes: {:?}", nodes);
        nodes
    }

    // Returns: Group of nodes (by node id) that can be put into a submodule.
    fn find_submodules(
        nodes: &mut Vec<Box<dyn Node>>,
        partition: &crate::compiler::graph::nodes::Partition,
    ) -> Vec<Vec<usize>> {
        let id_to_node = nodes
            .iter()
            .map(|node| (node.get_id(), node))
            .collect::<std::collections::HashMap<_, _>>();
        let mut submodule_nodes: Vec<Vec<usize>> = vec![];
        for output in &partition.get_outputs() {
            let mut finder = ContractExperts::new(nodes);
            finder
                .queue
                .push(finder.input_to_node_ids.get(output).unwrap().clone());
            while !finder.queue.is_empty() {
                // println!("Queue: {:?}", finder.queue.len());
                let next_node_id = finder.queue.pop().unwrap();
                let node = id_to_node.get(&next_node_id).unwrap();
                node.accept(&mut finder);
            }
            let submodule = finder.node_ids_in_this_module;
            submodule_nodes.push(submodule);
        }
        println!("Found {} submodules", submodule_nodes.len());
        submodule_nodes
    }

    fn turn_into_hypernode(nodes: Vec<Box<dyn Node>>) -> Box<dyn Node> {
        let hypernode = crate::compiler::graph::nodes::Hypernode::new(nodes);
        Box::new(hypernode)
    }
}

impl NodeVisitor for ContractExperts {
    fn default(&mut self, node: &dyn Node) -> Box<dyn std::any::Any> {
        // println!("Visiting node: {:?}", node);
        if self.node_ids_in_this_module.contains(&node.get_id()) {
            // This node is already part of the current module, skip it
            // println!("Node {:?} is already in the current module, skipping.", node);
            return Box::new(());
        }
        println!("Visiting node: {:?}", node);

        let inputs = node.get_inputs();
        let outputs = node.get_outputs();
        for input in inputs {
            if let Some(node_id) = self.output_to_node_ids.get(&input) {
                // println!("Adding input {} to queue, node_id: {}", input, node_id);
                self.queue.push(*node_id);
            } else {
                // If the input is not found, it might be an external input, which we can ignore
                // println!("Warning: Input {} not found in input_to_node_ids", input);
            }
        }
        for output in outputs {
            if let Some(node_id) = self.input_to_node_ids.get(&output) {
                // println!("Adding output {} to queue, node_id: {}", output, node_id);
                self.queue.push(*node_id);
            } else {
                // If the output is not found, it might be an external output, which we can ignore
                // println!("Warning: Output {} not found in output_to_node_ids", output);
            }
        }
        let id = node.get_id();
        self.node_ids_in_this_module.push(id);
        Box::new(())
    }

    fn visit_reassemble(
        &mut self,
        _node: &crate::compiler::graph::nodes::Reassemble,
    ) -> Box<dyn std::any::Any> {
        println!("Visiting Reassemble node, skipping it.");
        Box::new(())
    }

    fn visit_partition(
        &mut self,
        _node: &crate::compiler::graph::nodes::Partition,
    ) -> Box<dyn std::any::Any> {
        println!("Visiting Partition node, skipping it.");
        Box::new(())
    }

    fn visit_address_reader(
        &mut self,
        _node: &crate::compiler::graph::nodes::AddressReader,
    ) -> Box<dyn std::any::Any> {
        println!("Visiting AddressReader node, skipping it.");
        Box::new(())
    }
}
