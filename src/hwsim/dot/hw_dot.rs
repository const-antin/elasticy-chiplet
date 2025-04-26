use std::collections::{HashMap, HashSet};
use std::fmt::Write;
use dam::channel::ChannelID;

use crate::hwsim::hwlib::pcu;
// use crate::hwsim::hwlib::primitive_pmu::PrimitivePMU;
use crate::hwsim::hwlib::ppmu::VPMU;


pub struct DotGenerator {
    channel_id_to_output: HashMap<ChannelID, usize>,
    channel_id_to_input: HashMap<ChannelID, usize>,
    channel_utilization: HashMap<ChannelID, f64>,
    channel_widths: Option<HashMap<ChannelID, usize>>,
    table: Option<(String, Vec<(String, String)>)>,

    edges: Vec<(usize, usize, ChannelID)>,
    node_counter: usize,
    node_ids: HashMap<String, usize>,
    only_struct_names: bool
}

impl DotGenerator {
    pub fn new(only_struct_names: bool) -> Self {
        Self {
            node_counter: 0,
            node_ids: HashMap::new(),
            channel_id_to_input: HashMap::new(),
            channel_id_to_output: HashMap::new(),
            channel_utilization: HashMap::new(),
            table: None,
            channel_widths: None,
            edges: Vec::new(),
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
        self.get_node_id(label)
    }

    fn emit_nodes(&self, graph: &mut String) -> () {
        for (label, id) in self.node_ids.iter() {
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

            writeln!(graph, "  {} [label=\"{}\"];", id, label).unwrap();
        }
    }

    fn add_edge(&mut self, from_id: usize, to_id: usize, label: &ChannelID) {
        self.edges.push((from_id, to_id, *label));
    }

    fn emit_edges(&self, graph: &mut String) {
        for (from, to, label) in self.edges.iter() {
            let postfix = if let Some(map) = &self.channel_widths {
                let width = map.get(label).unwrap_or(&1);
                format!("\n Width: {}", width)
            } else {
                String::new()
            };
            
            let edge_text = format!("{} {}", label, postfix);

            if self.channel_utilization.contains_key(label) {
                let util = self.channel_utilization.get(label).unwrap();
                let red_intensity = (util * 255.0) as u8;
                let color = format!("#{:02x}0000", red_intensity);    
                writeln!(graph, "  {} -> {} [label=\" {}\"; fontsize=10; color=\"{}\";]", from, to, format!("{} ({:.2}%)", edge_text, util * 100.0), color).unwrap();
            } else {
                writeln!(graph, "  {} -> {} [label=\" {}\";]", from, to, edge_text).unwrap();
            }
        }
    }

    pub fn add_hardware(&mut self, pcus: &[pcu::PCU], pmus: &[VPMU]) {
        // Visit each node to add it and its connections to the DOT graph
        for node in pcus {
            let cur_node_id = self.add_node(&format!("PCU {} {:?}", node.pcu_id, node.rt_config.stage_configs.iter().map(|x| x.op.clone()).collect::<Vec<_>>()));

            node.rt_data.input.iter().map(|i| i.id()).for_each(|input|{
                self.channel_id_to_input.insert(input, cur_node_id);
            });

            node.rt_data.output.iter().map(|o| o.id()).for_each(|output|{
                self.channel_id_to_output.insert(output, cur_node_id);
            });
        }

        for node in pmus {
            let cur_node_id = self.add_node(&format!("PMU {}", {node.y * node.m + node.x}));

            // node.rt_data.data_request.iter().map(|i| i.id()).for_each(|input|{
            node.rt_data.token_input.iter().map(|i| i.id()).for_each(|input|{
                self.channel_id_to_input.insert(input, cur_node_id);
            });

            // self.channel_id_to_input.insert(node.rt_data.input_data.id(), cur_node_id);
            node.rt_data.data_input_from_pcu.iter().map(|i| i.id()).for_each(|input|{
                self.channel_id_to_input.insert(input, cur_node_id);
            });
            // self.channel_id_to_input.insert(node.rt_data.data_input_from_pcu.id(), cur_node_id);

            node.rt_data.token_output.iter().map(|o| o.as_ref().unwrap().id()).for_each(|output|{
                self.channel_id_to_output.insert(output, cur_node_id);
            });

            // node.rt_data.data_send.iter().map(|o| o.id()).for_each(|output|{
            node.rt_data.data_output_to_pcu.iter().map(|o| o.id()).for_each(|output|{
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
            self.add_edge(*source, *sink, id);
        }

        let used_channels = connections.iter().map(|x| x.2).collect::<HashSet<_>>();
        let all_inputs = self.channel_id_to_input.keys().map(|x| x.clone()).collect::<HashSet<_>>();
        let remaining_inputs = all_inputs.difference(&used_channels);
        let all_outputs = self.channel_id_to_output.keys().map(|x| x.clone()).collect::<HashSet<_>>();
        let remaining_outputs = all_outputs.difference(&used_channels);
        
        // for input in remaining_inputs.into_iter() {
        //     let input_id = self.add_node(&format!("Input {:?}", input));
        //     self.add_edge(input_id, *self.channel_id_to_input.get(input).unwrap(), input);
        // }
// 
        // for output in remaining_outputs.into_iter() {
        //     let output_id = self.add_node(&format!("Output {:?}", output));
        //     self.add_edge(*self.channel_id_to_output.get(output).unwrap(), output_id, output);
        // }
    }

    pub fn add_link_utilization(&mut self, util: &HashMap<ChannelID, f64>) {
        self.channel_utilization.extend(util.iter());
    }

    pub fn add_channel_widths(&mut self, widths: &HashMap<ChannelID, usize>) {
        self.channel_widths = Some(widths.clone());
    }

    // Adds a box including a table to the graph
    // The table is a list of (string, string) columns
    pub fn add_table(&mut self, title: String, label_and_result: Vec<(String, String)>) {
        self.table = Some((title, label_and_result));
    }

    pub fn emit_table(&self, graph: &mut String) {
        if self.table.is_none() {
            return;
        }

        graph.push_str(
            &format!(
                r#"
                subgraph cluster {{
                    label = "{}";
                    
                    info [shape=plaintext, label=< 
                        <table border="0" cellspacing="0" cellpadding="4">
                    "#,
                self.table.as_ref().unwrap().0
        ));

        for (label, result) in self.table.as_ref().unwrap().1.iter() {
            graph.push_str(&format!(
                r#"
                <tr>
                    <td align="left">{}</td>
                    <td align="right">{}</td>
                </tr>
                "#,
                label, result
            ));
        }

        graph.push_str(
            r#"
                    </table>
                >];
                }
            "#
        );
    }

    pub fn to_string(&self) -> String {
        let mut graph = String::from("digraph G {\n\tnode [shape=box];\n");
        self.emit_nodes(&mut graph);
        self.emit_edges(&mut graph);
        self.emit_table(&mut graph);
        graph.push_str("}\n");
        graph.clone()
    }

    pub fn write_dot_graph(&self, filename: &str) {
        std::fs::write(filename, self.to_string()).unwrap();
    }
}