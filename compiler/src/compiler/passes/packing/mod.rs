//! Hardware packing interface, template definitions and diagnostics.
//! Search policy lives in `packing_annealer`; graph rewrites and phase planning
//! are separate from hardware grouping.
use crate::{
    compiler::{
        fabric::{node_type_to_tile_type, TileType},
        graph::nodes::Node,
        graph::nodetype::{NodeType, NodeTypeVisitor}, passes::port_assignment,
    },
    step_perf_parser::{NodeVec, PackedGroups},
};
use dam::channel::ChannelID;
use std::collections::{HashMap, HashSet};

pub const MAX_PORTS: u32 = 4;
pub mod annealer;
#[cfg(test)]
mod pmu_internal_ports_tests;
#[cfg(test)]
mod regression_tests;

#[allow(dead_code)]
fn compatible_chiplet_owners<'a>(
    nodes: &[Box<dyn Node>],
    ids: impl IntoIterator<Item = &'a usize>,
) -> bool {
    let mut owners = ids
        .into_iter()
        .map(|&id| nodes[id].get_meta().chiplet_placement);
    let first = owners.next();
    owners.all(|owner| Some(owner) == first)
}

#[derive(Clone, Debug)]
pub struct GroupTemplate {
    pub name: String,
    pub types: Vec<NodeType>,
    pub connections: Vec<(isize, isize, isize)>,
}

/// The fixed set of reconfigurable groups the hardware supports.
///
/// Mirrors the templates in `Reconfigurable_Any.bsv` and is the single source of
/// truth for packing. Edge capacities use the legacy value `4`. Together these
/// start with IO / PMU / Matmul / ElementWise and absorb Meta, so they cover
/// every `NodeType`.
pub fn hardware_groups() -> Vec<GroupTemplate> {
    hardware_groups_for_chiplets(crate::compiler::fabric::chiplet_mode_enabled())
}

pub fn hardware_groups_for_chiplets(chiplets: bool) -> Vec<GroupTemplate> {
    let cap: isize = 4;
    let mut groups = vec![
        GroupTemplate {
            name: "IO_3META".to_string(),
            types: vec![NodeType::IO, NodeType::Meta, NodeType::Meta, NodeType::Meta],
            connections: vec![
                (-1, 0, cap),
                (0, 1, cap),
                (1, 2, cap),
                (2, 3, cap),
                (3, 4, cap),
            ],
        },
        GroupTemplate {
            name: "PMU_SCAN".into(),
            types: super::rewrites::scan_pmu::pipeline_types(),
            connections: (-1..15).map(|i| (i, i + 1, cap)).collect(),
        },
        GroupTemplate {
            name: "MATMUL_2BUF_1BUF".to_string(),
            types: vec![NodeType::PMU, NodeType::PMU, NodeType::Matmul, NodeType::ElementWise, NodeType::PMU],
            connections: vec![(-1, 0, cap), (0, 1, cap), (1, 2, cap), (2, 3, cap), (3, 4, cap), (4, 5, cap)],
        },
        GroupTemplate {
            name: "COMPUTE_DIRECT".to_string(),
            types: vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta],
            connections: vec![(-1, 0, cap), (0, 1, cap), (1, 2, cap), (2, 3, cap)],
        },
    ];
    if std::env::var("HWSIM_HIERARCHICAL").as_deref() == Ok("1") {
        groups.push(GroupTemplate {
            name: "COMM".to_string(),
            types: [vec![NodeType::Collective;10],vec![NodeType::ElementWise;2]].concat(),
            connections: vec![], // explicit sink-to-source routes, not a pipeline
        });
    }
    if chiplets {
        groups[0].name = "IO_3META_PMU".to_string();
        // Match the physical IO -> PMU -> Meta -> Meta -> Meta pipeline.
        // Buffering after metadata would encode routes for nonexistent stages.
        groups[0].types.insert(1, NodeType::PMU);
        groups[0].connections.push((4, 5, cap));
    }
    groups
}

pub struct GraphPackingCtx<'a> {
    pub graph: &'a Vec<Box<dyn Node>>,
    pub node_types: Vec<NodeType>,
    pub channel_producers: HashMap<ChannelID, usize>,
    pub channel_consumers: HashMap<ChannelID, usize>,
}

pub fn node_to_nodetype(node: &Box<dyn Node>) -> NodeType {
    let mut visitor = NodeTypeVisitor {};
    node.accept(&mut visitor)
        .downcast_ref::<NodeType>()
        .unwrap()
        .clone()
}

pub fn build_packing_ctx<'a>(graph: &'a Vec<Box<dyn Node>>) -> GraphPackingCtx<'a> {
    let node_types: Vec<NodeType> = graph.iter().map(node_to_nodetype).collect();

    let mut channel_producers: HashMap<ChannelID, usize> = HashMap::new();
    let mut channel_consumers: HashMap<ChannelID, usize> = HashMap::new();

    for (i, node) in graph.iter().enumerate() {
        for &output in node.get_outputs().iter() {
            if channel_producers.insert(output, i).is_some() {
                panic!("Channel {:?} has multiple producers", output);
            }
        }
        for &input in node.get_inputs().iter() {
            if channel_consumers.insert(input, i).is_some() {
                panic!("Channel {:?} has multiple consumers", input);
            }
        }
    }

    GraphPackingCtx {
        graph,
        node_types,
        channel_producers,
        channel_consumers,
    }
}

pub(crate) fn pick_min_len_template_starting(
    templates: &[GroupTemplate],
    want0: NodeType,
) -> Option<GroupTemplate> {
    let want_tile = crate::compiler::passes::placer::node_type_to_tile_type(&[want0]);
    templates
        .iter()
        .filter(|t| {
            t.types.first().copied() == Some(want0)
                && crate::compiler::passes::placer::node_type_to_tile_type(&t.types) == want_tile
        })
        .min_by_key(|t| t.types.len())
        .cloned()
}

fn internal_topo_order_fast(
    out_edges: &[Vec<(usize, ChannelID)>],
    nodes: &[usize],
) -> Vec<usize> {
    let k = nodes.len();
    if k <= 1 {
        return nodes.to_vec();
    }
    debug_assert!(nodes.windows(2).all(|w| w[0] <= w[1]));
    let mut adj_mask = [0u32; 32];
    let mut indeg = [0u8; 32];
    for (i, &u) in nodes.iter().enumerate() {
        for &(dst, _) in &out_edges[u] {
            if dst != u {
                if let Some(j) = nodes.iter().position(|&x| x == dst) {
                    let bit = 1u32 << j;
                    if (adj_mask[i] & bit) == 0 {
                        adj_mask[i] |= bit;
                        indeg[j] += 1;
                    }
                }
            }
        }
    }
    let mut queue = [0usize; 32];
    let mut head = 0usize;
    let mut tail = 0usize;
    for j in 0..k {
        if indeg[j] == 0 {
            queue[tail] = j;
            tail += 1;
        }
    }
    let mut out = Vec::with_capacity(k);
    let mut placed_mask = 0u32;
    while head < tail {
        let u_idx = queue[head];
        head += 1;
        out.push(nodes[u_idx]);
        placed_mask |= 1u32 << u_idx;
        let mut m = adj_mask[u_idx];
        while m != 0 {
            let j = m.trailing_zeros() as usize;
            m &= m - 1;
            indeg[j] -= 1;
            if indeg[j] == 0 {
                queue[tail] = j;
                tail += 1;
            }
        }
    }
    if out.len() < k {
        for j in 0..k {
            if (placed_mask & (1u32 << j)) == 0 {
                out.push(nodes[j]);
            }
        }
    }
    out
}

#[allow(dead_code)]
fn internal_topo_order(ctx: &GraphPackingCtx, nodes: &[usize]) -> Vec<usize> {
    let set: HashSet<usize> = nodes.iter().copied().collect();
    let mut adj: HashMap<usize, Vec<usize>> = HashMap::new();
    let mut indeg: HashMap<usize, usize> = nodes.iter().map(|&n| (n, 0usize)).collect();

    for &n in nodes {
        for ch in ctx.graph[n].get_outputs() {
            if let Some(&c) = ctx.channel_consumers.get(&ch) {
                if c != n && set.contains(&c) {
                    adj.entry(n).or_default().push(c);
                    *indeg.get_mut(&c).unwrap() += 1;
                }
            }
        }
    }

    let mut ready: Vec<usize> = nodes.iter().copied().filter(|n| indeg[n] == 0).collect();
    ready.sort_unstable();
    let mut queue: std::collections::VecDeque<usize> = ready.into_iter().collect();
    let mut out: Vec<usize> = Vec::with_capacity(nodes.len());

    while let Some(u) = queue.pop_front() {
        out.push(u);
        let mut newly: Vec<usize> = Vec::new();
        if let Some(vs) = adj.get(&u) {
            for &v in vs {
                let d = indeg.get_mut(&v).unwrap();
                *d -= 1;
                if *d == 0 {
                    newly.push(v);
                }
            }
        }
        newly.sort_unstable();
        for v in newly {
            queue.push_back(v);
        }
    }

    if out.len() < nodes.len() {
        let mut rest: Vec<usize> = nodes.iter().copied().filter(|n| !out.contains(n)).collect();
        rest.sort_unstable();
        out.extend(rest);
    }
    out
}

/// Assign operators to actual pipeline slots, preserving dependency order
/// among operators of the same type. The caller checks edges and live lanes.
fn layout_on_template(
    ctx: &GraphPackingCtx,
    topo: &[usize],
    template: &GroupTemplate,
) -> Option<Vec<usize>> {
    if template.name=="PMU_SCAN" {
        return super::port_assignment::scan_layout(ctx.graph,topo,&[])
            .map(|l|l.slots.into_iter().flatten().collect());
    }
    let is_comm = template.name == "COMM";
    let tlen = template.types.len();
    if tlen <= 32 {
        let mut slots = [None; 32];
        for &node in topo {
            let nt = ctx.node_types[node];
            let slot = template
                .types
                .iter()
                .enumerate()
                .position(|(i, &ty)| (ty == nt || (is_comm && ty == NodeType::Collective && nt == NodeType::Meta)) && slots[i].is_none())?;
            slots[slot] = Some(node);
        }
        let mut out = Vec::with_capacity(topo.len());
        for s in &slots[..tlen] {
            if let Some(n) = *s {
                out.push(n);
            }
        }
        return Some(out);
    }
    let mut slots = vec![None; tlen];
    for &node in topo {
        let slot = template
            .types
            .iter()
            .enumerate()
            .position(|(i, &ty)| (ty == ctx.node_types[node] || (is_comm && ty==NodeType::Collective && ctx.node_types[node]==NodeType::Meta)) && slots[i].is_none())?;
        slots[slot] = Some(node);
    }
    Some(slots.into_iter().flatten().collect())
}

/// Pack operators with a deterministic, bounded search. Structural graph
/// optimizations and phase-boundary buffering remain separate passes.
pub fn run_packing(nodes: NodeVec) -> (NodeVec, PackedGroups) {
    run_packing_for_phases(nodes, &[])
}

pub fn run_packing_for_phases(nodes: NodeVec, phases: &[Vec<usize>]) -> (NodeVec, PackedGroups) {
    let config = annealer::PackingConfig::from_env();
    let result = annealer::pack(
        &nodes,
        &crate::compiler::fabric::default_fabric(),
        phases,
        &config,
    )
    .unwrap_or_else(|error| panic!("packing failed: {error}"));
    println!(
        "Packing: seed={}, proposals={}, groups={}, overflow={}, external connections={}",
        config.seed,
        result.proposals,
        result.score.groups,
        result.score.overflow,
        result.score.external_connections
    );
    if result.score.overflow != 0 {
        panic!("No legal resource fit found within packing budget ({} proposals, seed {}, remaining overflow {}). Phase annotations were not changed.",
            config.iterations, config.seed, result.score.overflow);
    }
    (nodes, result.groups)
}

/// Write a DOT graph with packed groups highlighted in unique colors.
pub fn write_packing_dot(file_name: &str, nodes: &NodeVec, packed_groups: &PackedGroups) {
    use crate::compiler::dot::graph_dot::DotGenerator;
    use std::collections::HashMap;

    let mut dot_gen = DotGenerator::new(false);
    dot_gen.generate_dot_graph(nodes, None);
    let dot_content = dot_gen.to_string();

    // Generate a unique color for each group using HSV color space
    fn generate_color(index: usize, total: usize) -> String {
        let passes = vec![
            (0.9, 0.95),
            (0.7, 0.95),
            (0.5, 0.95),
            (0.95, 0.85),
            (0.7, 0.85),
            (0.5, 0.85),
            (0.9, 0.7),
            (0.7, 0.7),
            (0.85, 0.6),
            (0.6, 0.75),
        ];

        let pass_idx = index / (total / passes.len().max(1) + 1);
        let (saturation, value) = passes[pass_idx % passes.len()];

        let hues_per_pass = (total as f32 / passes.len() as f32).ceil() as usize;
        let hue_idx = index % hues_per_pass;
        let hue = (hue_idx as f32 * 360.0 / hues_per_pass as f32) % 360.0;

        let c = value * saturation;
        let x = c * (1.0 - ((hue / 60.0) % 2.0 - 1.0).abs());
        let m = value - c;

        let (r, g, b) = if hue < 60.0 {
            (c, x, 0.0)
        } else if hue < 120.0 {
            (x, c, 0.0)
        } else if hue < 180.0 {
            (0.0, c, x)
        } else if hue < 240.0 {
            (0.0, x, c)
        } else if hue < 300.0 {
            (x, 0.0, c)
        } else {
            (c, 0.0, x)
        };

        let r = ((r + m) * 255.0) as u8;
        let g = ((g + m) * 255.0) as u8;
        let b = ((b + m) * 255.0) as u8;

        format!("#{:02X}{:02X}{:02X}", r, g, b)
    }

    // Create a map of node_idx -> (group_idx, group_size)
    let mut node_to_group: HashMap<usize, (usize, usize)> = HashMap::new();
    for (group_idx, (_name, indices, _types)) in packed_groups.iter().enumerate() {
        let group_size = indices.len();
        for &idx in indices {
            node_to_group.insert(idx, (group_idx, group_size));
        }
    }

    println!(
        "Highlighting {} packed nodes across {} groups...",
        node_to_group.len(),
        packed_groups.len()
    );

    // Count non-singleton groups for color generation
    let non_singleton_groups: Vec<usize> = packed_groups
        .iter()
        .enumerate()
        .filter(|(_, (_name, indices, _))| indices.len() > 1)
        .map(|(idx, _)| idx)
        .collect();

    println!("Non-singleton groups: {}", non_singleton_groups.len());

    // Precompute per-group color in O(G) instead of O(N*G).
    let mut group_colors: Vec<String> = Vec::with_capacity(packed_groups.len());
    let mut non_singleton_pos = 0usize;
    let total_non_singleton = non_singleton_groups.len();
    for (_name, indices, _types) in packed_groups {
        if indices.len() == 1 {
            group_colors.push("lightgrey".to_string());
        } else {
            group_colors.push(generate_color(non_singleton_pos, total_non_singleton));
            non_singleton_pos += 1;
        }
    }

    // Single-pass O(file_size) scan to collect all node insertions in ascending offset order,
    // matching `dot_content.find(&format!("  {} [label=", node_idx))` + `find("\"];")` byte-for-byte.
    let bytes = dot_content.as_bytes();
    let mut insertions: Vec<(usize, usize)> = Vec::with_capacity(node_to_group.len());
    let mut seen_nodes: HashSet<usize> = HashSet::with_capacity(node_to_group.len());
    for (label_pos, _) in dot_content.match_indices(" [label=") {
        let mut num_start = label_pos;
        while num_start > 0 && bytes[num_start - 1].is_ascii_digit() {
            num_start -= 1;
        }
        if num_start == label_pos || num_start < 2 || &bytes[num_start - 2..num_start] != b"  " {
            continue;
        }
        let Ok(node_idx) = dot_content[num_start..label_pos].parse::<usize>() else {
            continue;
        };
        if let Some(&(group_idx, group_size)) = node_to_group.get(&node_idx) {
            if !seen_nodes.insert(node_idx) {
                continue;
            }
            let start_pos = num_start - 2;
            if let Some(relative_end) = dot_content[start_pos..].find("\"];") {
                let insertion_point = start_pos + relative_end + 1;
                insertions.push((insertion_point, group_idx));
                if group_idx % 20 == 0 {
                    println!(
                        "  Highlighted node {} (group {}, size {})",
                        node_idx, group_idx, group_size
                    );
                }
            } else {
                println!("  Could not find closing bracket for node {}", node_idx);
            }
        }
    }
    for &node_idx in node_to_group.keys() {
        if !seen_nodes.contains(&node_idx) {
            println!("  Could not find node {} in DOT content", node_idx);
        }
    }

    let mut out = String::with_capacity(dot_content.len() + insertions.len() * 48);
    let mut cursor = 0usize;
    for (ins_pos, group_idx) in insertions {
        out.push_str(&dot_content[cursor..ins_pos]);
        out.push_str(", style=filled, fillcolor=\"");
        out.push_str(&group_colors[group_idx]);
        out.push_str("\", penwidth=2");
        cursor = ins_pos;
    }
    out.push_str(&dot_content[cursor..]);
    let dot_content = out;

    println!("\nWriting highlighted DOT graph...");
    let dot_path = format!("{}_packing.dot", file_name);
    match std::fs::write(&dot_path, &dot_content) {
        Ok(_) => println!("Successfully wrote {}", dot_path),
        Err(e) => eprintln!("Failed to write {}: {}", dot_path, e),
    }
}

/// Write a text summary of the packing groups to a file.
pub fn write_packing_summary(file_name: &str, packed_groups: &PackedGroups) {
    let packing_summary = packed_groups
        .iter()
        .enumerate()
        .map(|(idx, (_name, indices, types))| {
            format!("Group {}: {:?}\n  Nodes: {:?}", idx, types, indices)
        })
        .collect::<Vec<_>>()
        .join("\n\n");

    let summary_path = format!("{}_packing.txt", file_name);
    match std::fs::write(&summary_path, packing_summary) {
        Ok(_) => println!("Successfully wrote {}", summary_path),
        Err(e) => eprintln!("Failed to write {}: {}", summary_path, e),
    }
}
