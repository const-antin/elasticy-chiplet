use std::any::type_name_of_val;
use std::collections::{HashMap, HashSet};
use std::fmt::Write;
use dam::channel::ChannelID;
use hop::hop::graph::nodes::Node;

use super::{better_pcu, primitive_pmu};
use super::primitive_pmu::PrimitivePMU;

pub struct DotGenerator {
    channel_id_to_output: HashMap<ChannelID, usize>,
    channel_id_to_input: HashMap<ChannelID, usize>,
    graph: String,
    node_counter: usize,
    node_ids: HashMap<String, usize>,
    only_struct_names: bool
}

impl DotGenerator {
    pub fn new(only_struct_names: bool) -> Self {
        Self {
            graph: String::from("digraph G {\n"),
            node_counter: 0,
            node_ids: HashMap::new(),
            channel_id_to_input: HashMap::new(),
            channel_id_to_output: HashMap::new(),
            only_struct_names
        }
    }

    fn get_node_id(&mut self, label: &str) -> usize {
        // Assign a unique ID to each node label
        if let Some(&id) = self.node_ids.get(label) {
            id
        } else {
            let id = self.node_counter;
            self.node_counter += 1;
            self.node_ids.insert(label.to_string(), id);
            id
        }
    }

    fn add_node(&mut self, label: &str) -> usize {
        let id = self.get_node_id(label);

        // Add line breaks every 30 characters
        let mut label = label.to_string();
        if self.only_struct_names {
            label = label.split(" ").next().unwrap().to_string();
        }
        let label = label.chars()
        .collect::<Vec<_>>() 
        .chunks(30) 
        .map(|chunk| chunk.iter().collect::<String>()) 
        .collect::<Vec<_>>() 
        .join("\n");

        writeln!(self.graph, "  {} [label=\"{}\"];", id, label).unwrap();
        id
    }

    fn add_edge(&mut self, from_id: usize, to_id: usize, label: &str) {
        writeln!(self.graph, "  {} -> {} [label=\"{}\";]", from_id, to_id, label).unwrap();
    }

    pub fn generate_dot_graph(&mut self, pcus: &[better_pcu::PCU], pmus: &[PrimitivePMU]) {
        // Visit each node to add it and its connections to the DOT graph
        for node in pcus {
            let cur_node_id = self.add_node(&format!("PCU {}", {node.pcu_id}));

            node.rt_data.input.iter().map(|i| i.id()).for_each(|input|{
                self.channel_id_to_input.insert(input, cur_node_id);
            });

            node.rt_data.output.iter().map(|o| o.id()).for_each(|output|{
                self.channel_id_to_output.insert(output, cur_node_id);
            });
        }

        for node in pmus {
            let cur_node_id = self.add_node(&format!("PMU {}", {node.pmu_id}));

            node.rt_data.data_request.iter().map(|i| i.id()).for_each(|input|{
                self.channel_id_to_input.insert(input, cur_node_id);
            });

            self.channel_id_to_input.insert(node.rt_data.input_data.id(), cur_node_id);

            node.rt_data.token_output.iter().map(|o| o.id()).for_each(|output|{
                self.channel_id_to_output.insert(output, cur_node_id);
            });

            node.rt_data.data_send.iter().map(|o| o.id()).for_each(|output|{
                self.channel_id_to_output.insert(output, cur_node_id);
            });
        }

        let mut connections = Vec::new();
        for (output, source_node) in self.channel_id_to_output.iter() {
            if let Some(sink_node) = self.channel_id_to_input.get(output) {
                connections.push((*source_node, *sink_node, *output));
            }
        }

        for (source, sink, id) in connections.iter() {
            self.add_edge(*source, *sink, id.to_string().as_str());
        }

        let used_channels = connections.iter().map(|x| x.2).collect::<HashSet<_>>();
        let all_inputs = self.channel_id_to_input.keys().map(|x| x.clone()).collect::<HashSet<_>>();
        let remaining_inputs = all_inputs.difference(&used_channels);
        let all_outputs = self.channel_id_to_output.keys().map(|x| x.clone()).collect::<HashSet<_>>();
        let remaining_outputs = all_outputs.difference(&used_channels);
        
        for input in remaining_inputs.into_iter() {
            let input_id = self.add_node(&format!("{:?}", input));
            self.add_edge(input_id, *self.channel_id_to_input.get(input).unwrap(), input.to_string().as_str());
        }

        for output in remaining_outputs.into_iter() {
            let output_id = self.add_node(&format!("{:?}", output));
            self.add_edge(*self.channel_id_to_output.get(output).unwrap(), output_id, output.to_string().as_str());
        }
        
        self.graph.push_str("}\n");
    }

    pub fn to_string(&self) -> String {
        self.graph.clone()
    }

    pub fn write_dot_graph(pcus: &[better_pcu::PCU], pmus: &[primitive_pmu::PrimitivePMU], filename: &str, only_struct_names: bool) {
        let mut dot_gen = DotGenerator::new(only_struct_names);
        dot_gen.generate_dot_graph(pcus, pmus);
        std::fs::write(filename, dot_gen.to_string()).unwrap();
    }
}