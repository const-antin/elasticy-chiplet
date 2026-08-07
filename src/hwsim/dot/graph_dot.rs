use std::collections::{HashMap, HashSet};
use std::fmt::Write;
use dam::channel::ChannelID;
use crate::hwsim::graph::nodes::{self, Node};
use crate::hwsim::graph::tile::SymTileDim;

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

    fn get_edge_label(&mut self, edge_annotations: Option<&HashMap<ChannelID, String>>, id: ChannelID) -> String {
        if let Some(edge_annotations) = edge_annotations.as_ref() {
            {
                let id_str = id.to_string();
                let annotation = edge_annotations.get(&id).map_or_else(|| id_str.clone(), |s| s.clone());
                format!("{} \n{}", id_str, annotation)
            }
        } else {
            id.to_string()
        }
    }

    pub fn generate_dot_graph(&mut self, nodes: &[Box<dyn Node>], edge_annotations: Option<&HashMap<ChannelID, String>>) {
        // Visit each node to add it and its connections to the DOT graph
        for node in nodes {
            let shape_suffix = node.get_meta().out_shape.as_ref().map(|s| {
                let dims: Vec<String> = s.iter().map(|d| format!("{:?}", d)).collect();
                format!(" shape=[{}]", dims.join(","))
            }).unwrap_or_default();
            let cur_node_id = self.add_node(&format!("{:?}{}", node, shape_suffix));

            node.get_inputs().iter().for_each(|input| {
                self.channel_id_to_input.insert(input.clone(), cur_node_id);
            });

            node.get_outputs().iter().for_each(|output| {
                self.channel_id_to_output.insert(output.clone(), cur_node_id);
            });
        }

        let mut connections = Vec::new();
        for (output, source_node) in self.channel_id_to_output.iter() {
            if let Some(sink_node) = self.channel_id_to_input.get(output) {
                connections.push((*source_node, *sink_node, *output));
            }
        }

        for (source, sink, id) in connections.iter() {
            let label = self.get_edge_label(edge_annotations, *id);
            self.add_edge(*source, *sink, label.as_str());
        }

        let used_channels = connections.iter().map(|x| x.2).collect::<HashSet<_>>();
        let all_inputs = self.channel_id_to_input.keys().map(|x| x.clone()).collect::<HashSet<_>>();
        let remaining_inputs = all_inputs.difference(&used_channels);
        let all_outputs = self.channel_id_to_output.keys().map(|x| x.clone()).collect::<HashSet<_>>();
        let remaining_outputs = all_outputs.difference(&used_channels);
        
        for input in remaining_inputs.into_iter() {
            let input_id = self.add_node(&format!("Input {:?}", input));
            let label = self.get_edge_label(edge_annotations, *input);
            self.add_edge(input_id, *self.channel_id_to_input.get(input).unwrap(), label.as_str());
        }

        for output in remaining_outputs.into_iter() {
            let output_id = self.add_node(&format!("Output {:?}", output));
            let label = self.get_edge_label(edge_annotations, *output);
            self.add_edge(*self.channel_id_to_output.get(output).unwrap(), output_id, label.as_str());
        }
        
        self.graph.push_str("}\n");
    }

    pub fn to_string(&self) -> String {
        self.graph.clone()
    }

    pub fn write_dot_graph(nodes: &[Box<dyn Node>], edge_annotations: Option<&HashMap<ChannelID, String>>, filename: &str, only_struct_names: bool) {
        let mut dot_gen = DotGenerator::new(only_struct_names);
        dot_gen.generate_dot_graph(&nodes, edge_annotations);
        std::fs::write(filename, dot_gen.to_string()).unwrap();
    }
}

fn fmt_tile(ts: &Option<[SymTileDim; 2]>) -> String {
    match ts {
        Some([r, c]) => format!("[{:?},{:?}]", r, c),
        None => "?".into(),
    }
}

fn fmt_shape(s: &[SymTileDim]) -> String {
    let dims: Vec<String> = s.iter().map(|d| format!("{:?}", d)).collect();
    format!("[{}]", dims.join(","))
}

pub fn concise_label(node: &dyn Node) -> String {
    let any = node.as_any();

    if let Some(b) = any.downcast_ref::<nodes::Bufferize>() {
        let ep = b.evict_priority.map_or_else(
            || format!("{} (default)", b.rank),
            |v| v.to_string(),
        );
        return format!(
            "Buf(id={}, rank={}, evict={}, tile={})",
            b.id, b.rank, ep, fmt_tile(&b.tile_size),
        );
    }
    if let Some(r) = any.downcast_ref::<nodes::RepeatRef>() {
        return format!(
            "RepeatRef(id={}, rank={}, tile={})",
            r.id, r.rank, fmt_tile(&r.tile_size),
        );
    }
    if let Some(r) = any.downcast_ref::<nodes::RepeatStatic>() {
        return format!(
            "RepeatStatic(id={}, count={}, tile={})",
            r.id, r.count, fmt_tile(&r.tile_size),
        );
    }
    if let Some(ar) = any.downcast_ref::<nodes::AddressReader>() {
        return format!(
            "AR(id={}, file={}, tile={},\\nout_shape={},\\nstride={},\\ntensor_shape={}, T={})",
            ar.id, ar.file_path_id, fmt_tile(&ar.tile_size),
            fmt_shape(&ar.out_shape_tiled),
            fmt_shape(&ar.stride_tiled),
            fmt_shape(&ar.tensor_shape_tiled),
            ar.transposed_read,
        );
    }
    if let Some(ar) = any.downcast_ref::<nodes::AddressReaderRef>() {
        return format!(
            "AR_Ref(id={}, file={}, tile={}, trig_rank={},\\nout_shape={},\\nstride={},\\ntensor_shape={})",
            ar.id, ar.file_path_id, fmt_tile(&ar.tile_size), ar.trigger_rank,
            fmt_shape(&ar.out_shape_tiled),
            fmt_shape(&ar.stride_tiled),
            fmt_shape(&ar.tensor_shape_tiled),
        );
    }
    if let Some(aw) = any.downcast_ref::<nodes::AddressWriter>() {
        return format!(
            "AW(id={}, file={})",
            aw.id, aw.file_path_id,
        );
    }
    if let Some(a) = any.downcast_ref::<nodes::Accum>() {
        return format!(
            "Accum(id={}, rank={}, tile={})",
            a.id, a.rank, fmt_tile(&a.tile_size),
        );
    }
    if let Some(a) = any.downcast_ref::<nodes::AccumBigTile>() {
        return format!(
            "AccumBigTile(id={}, rank={}, tile={})",
            a.id, a.rank, fmt_tile(&a.tile_size),
        );
    }
    if let Some(a) = any.downcast_ref::<nodes::AccumRetile>() {
        return format!(
            "AccumRetile(id={}, rank={}, retile_until={}, axis={:?}, tile={})",
            a.id,
            a.rank,
            a.retile_until,
            a.axis,
            fmt_tile(&a.tile_size),
        );
    }
    if let Some(m) = any.downcast_ref::<nodes::Map>() {
        let ops: Vec<String> = m.func.operations.iter()
            .map(|(op, _)| format!("{:?}", op).split('(').next().unwrap_or("?").to_string())
            .collect();
        return format!(
            "Map(id={}, ops=[{}], tile={})",
            m.id, ops.join(","), fmt_tile(&m.tile_size),
        );
    }
    if let Some(b) = any.downcast_ref::<nodes::Broadcast>() {
        return format!("Broadcast(id={}, fan={})", b.id, b.outputs.len());
    }
    if let Some(p) = any.downcast_ref::<nodes::Partition>() {
        return format!(
            "Partition(id={}, rank={}, tile={})",
            p.id, p.rank, fmt_tile(&p.tile_size),
        );
    }
    if let Some(r) = any.downcast_ref::<nodes::Reassemble>() {
        return format!("Reassemble(id={}, tile={})", r.id, fmt_tile(&r.tile_size));
    }
    if let Some(p) = any.downcast_ref::<nodes::Printer>() {
        return format!("Printer(id={})", p.id);
    }
    if let Some(sg) = any.downcast_ref::<nodes::SelectGen>() {
        return format!("SelectGen(id={}, tile={})", sg.id, fmt_tile(&sg.tile_size));
    }
    if let Some(md) = any.downcast_ref::<nodes::MetaDataGen>() {
        return format!("MetaDataGen(id={}, tile={})", md.id, fmt_tile(&md.tile_size));
    }

    let ts = fmt_tile(&node.get_tile_size());
    let name = format!("{:?}", node);
    let short = name.split('{').next().unwrap_or(&name).trim();
    format!("{}(id={}, tile={})", short, node.get_id(), ts)
}

pub fn write_detailed_dot_graph(
    filename: &str,
    nodes: &[Box<dyn Node>],
    packed_groups: &[(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)],
) {
    write_detailed_dot_graph_filtered(filename, nodes, packed_groups, None);
}

/// Like `write_detailed_dot_graph` but accepts an optional set of node IDs to
/// restrict which ungrouped nodes are rendered. Grouped nodes are always shown.
/// When `visible_nodes` is `None`, all ungrouped nodes are shown (original behaviour).
/// When `Some`, only ungrouped nodes in the set *or* directly connected to a
/// grouped node are included.
pub fn write_detailed_dot_graph_filtered(
    filename: &str,
    nodes: &[Box<dyn Node>],
    packed_groups: &[(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)],
    visible_nodes: Option<&HashSet<usize>>,
) {
    let mut dot = String::from("digraph G {\n  rankdir=TB;\n  node [shape=box, fontsize=10];\n  edge [fontsize=8];\n");

    let node_id_to_group: HashMap<usize, usize> = packed_groups.iter().enumerate()
        .flat_map(|(gi, (_, nids, _))| nids.iter().map(move |&nid| (nid, gi)))
        .collect();

    let grouped_nids: HashSet<usize> = node_id_to_group.keys().copied().collect();

    // First pass: collect channel maps for ALL nodes so we can figure out
    // which ungrouped nodes are neighbours of grouped nodes.
    let mut all_ch_src: HashMap<ChannelID, usize> = HashMap::new();
    let mut all_ch_dst: HashMap<ChannelID, usize> = HashMap::new();
    for (ni, node) in nodes.iter().enumerate() {
        for ch in node.get_outputs() { all_ch_src.insert(ch, ni); }
        for ch in node.get_inputs()  { all_ch_dst.insert(ch, ni); }
    }

    // Compute which ungrouped nodes should be included.
    let include_ungrouped: HashSet<usize> = if let Some(vis) = visible_nodes {
        // Start with explicitly visible nodes ...
        let mut set: HashSet<usize> = vis.clone();
        // ... and add any ungrouped node that is a direct neighbour of a
        // grouped node (so cross-phase boundary edges remain visible).
        for (&ch, &src) in &all_ch_src {
            if let Some(&dst) = all_ch_dst.get(&ch) {
                if grouped_nids.contains(&src) && !grouped_nids.contains(&dst) {
                    set.insert(dst);
                }
                if grouped_nids.contains(&dst) && !grouped_nids.contains(&src) {
                    set.insert(src);
                }
            }
        }
        set
    } else {
        (0..nodes.len()).collect()
    };

    let mut channel_to_src: HashMap<ChannelID, usize> = HashMap::new();
    let mut channel_to_dst: HashMap<ChannelID, usize> = HashMap::new();

    for (gi, (template, nids, _ntypes)) in packed_groups.iter().enumerate() {
        let short_template = template.split('-').next().unwrap_or(template);
        writeln!(dot, "  subgraph cluster_{gi} {{").unwrap();
        writeln!(dot, "    label=\"G{gi} ({short_template})\";").unwrap();
        writeln!(dot, "    style=dashed; color=blue;").unwrap();

        for &nid in nids {
            let node = &nodes[nid];
            let label = concise_label(node.as_ref()).replace('"', "'");
            writeln!(dot, "    n{nid} [label=\"{label}\"];").unwrap();

            for ch in node.get_outputs() {
                channel_to_src.insert(ch, nid);
            }
            for ch in node.get_inputs() {
                channel_to_dst.insert(ch, nid);
            }
        }
        writeln!(dot, "  }}").unwrap();
    }

    for (ni, node) in nodes.iter().enumerate() {
        if node_id_to_group.contains_key(&ni) {
            continue;
        }
        if !include_ungrouped.contains(&ni) {
            continue;
        }
        let label = concise_label(node.as_ref()).replace('"', "'");
        writeln!(dot, "  n{ni} [label=\"{label}\", style=filled, fillcolor=lightyellow];").unwrap();
        for ch in node.get_outputs() {
            channel_to_src.insert(ch, ni);
        }
        for ch in node.get_inputs() {
            channel_to_dst.insert(ch, ni);
        }
    }

    let mut seen_edges: HashSet<(usize, usize)> = HashSet::new();
    for (ch, &src) in &channel_to_src {
        if let Some(&dst) = channel_to_dst.get(ch) {
            if seen_edges.insert((src, dst)) {
                writeln!(dot, "  n{src} -> n{dst} [label=\"{ch}\"];").unwrap();
            }
        }
    }

    dot.push_str("}\n");
    std::fs::write(filename, dot).unwrap();
}

#[cfg(test)]
mod tests {
    use dam::channel::ChannelID;
    use crate::hwsim::{graph::{function::TypelessFunction, nodes::{Accum, Broadcast}}, scalar::Scalar};
    use crate::hwsim::graph::nodes::Node;

    use super::*;
    
    #[test]
    fn dot_test() {
        let mut dot_gen = DotGenerator::new(true);
    
        let in_id = ChannelID::new();
        let out_id_1 = ChannelID::new();
        let out_id_2 = ChannelID::new();
        let intermed_id = ChannelID::new();

        // Assuming you have a vector of nodes
        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(Accum::new(vec![in_id], intermed_id, TypelessFunction { operations: vec![], n_inputs: 1, n_outputs: 1 }, 0, Scalar::I32(0))),
            Box::new(Broadcast::new(intermed_id, vec![out_id_1, out_id_2])),
            // ... other nodes
        ];
    
        dot_gen.generate_dot_graph(&nodes, None);
    
        // Print or save the DOT representation
        // Save the file to test.dot
        std::fs::write("test.dot", dot_gen.to_string()).unwrap();

        // println!("Dot graph: {}", dot_gen.to_string());
    }
}