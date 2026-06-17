#[cfg(test)]
mod test {
    use std::collections::{HashMap, HashSet};

    use crate::hwsim::{
        dot::graph_dot::{DotGenerator, write_detailed_dot_graph, write_detailed_dot_graph_filtered},
        graph::nodes::Node,
        passes::{
            broadcast_to_tree::BroadcastToTreePass,
            downtiler::Downtiler,
            exp_silu_pass::SiluToExpPass,
            exp_taylor_pass::ExpToTaylorPass,
            partition_to_tree::PartitionToTreePass,
            placer::{self, CgraFabric, TileType},
            eager_merge_to_tree::EagerMergeToTreePass,
            reassemble_to_tree::ReassembleToTreePass,
        },
    };
    use crate::simple_step_perf_parser::{
        load_graph_before_downtile_with_options, load_graph_before_downtile_with_groups_and_options,
        GraphLoadOptions, LinearLoadShapeOverride,
        run_bluespec_codegen, run_packing,
        run_placement_with_fabric, write_packing_dot, write_packing_summary,
    };

    // ========================== Port-safe group splitting ================

    use crate::hwsim::passes::nodetype::NodeType;
    use crate::hwsim::passes::packed_packing::node_to_nodetype;
    use crate::hwsim::passes::{port_assignment, prepack_df_sim};
    use dam::channel::ChannelID;
    use dam::simulation::ProgramBuilder;

    const MAX_PORTS: u32 = 4;

    // ========================== Indexed DOT generation ====================

    /// Build a DOT string where each node's DOT name equals its array index
    /// (so the SVG `<title>` element is the index).  Returns the DOT string
    /// and a label per node.  If `show_tile` is true, the tile size appears
    /// in the label (useful for the pre-downtile view).
    fn build_indexed_dot(nodes: &[Box<dyn Node>], show_tile: bool) -> (String, Vec<String>) {
        use std::fmt::Write;
        let mut dot = String::from("digraph G {\n  rankdir=TB;\n  node [shape=box, style=filled, fillcolor=\"#f0f0f0\"];\n");
        let mut labels = Vec::with_capacity(nodes.len());
        let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();

        for (i, node) in nodes.iter().enumerate() {
            let dbg = format!("{:?}", node);
            let short = dbg.split('{').next().unwrap_or("?").trim().to_string();

            let tile_str = if show_tile {
                node.get_tile_size().map(|[r, c]| format!("tile=[{:?},{:?}]", r, c))
                    .unwrap_or_default()
            } else {
                String::new()
            };

            let shape_str = node.get_meta().out_shape.as_ref().map(|s| {
                let dims: Vec<String> = s.iter().map(|d| format!("{:?}", d)).collect();
                format!("shape=[{}]", dims.join(","))
            }).unwrap_or_default();

            let mut label = format!("[{}] {}", i, short);
            if !tile_str.is_empty() { label += &format!("\\n{}", tile_str); }
            if !shape_str.is_empty() { label += &format!("\\n{}", shape_str); }

            writeln!(dot, "  {} [label=\"{}\"];", i, label).unwrap();
            labels.push(short);

            for ch in node.get_outputs() {
                ch_producer.insert(ch, i);
            }
        }

        for (i, node) in nodes.iter().enumerate() {
            for ch in node.get_inputs() {
                if let Some(&src) = ch_producer.get(&ch) {
                    writeln!(dot, "  {} -> {};", src, i).unwrap();
                }
            }
        }

        dot.push_str("}\n");
        (dot, labels)
    }

    /// Try `assign_ports` on the packed groups.  If any group exceeds the
    /// port limit, split it into singletons and retry.  Repeats until all
    /// groups fit.  Returns a (possibly modified) packed-groups vec.
    fn group_degrees(
        nodes: &[Box<dyn Node>],
        groups: &[(String, Vec<usize>, Vec<NodeType>)],
    ) -> (Vec<usize>, Vec<usize>) {
        let mut node_to_group: HashMap<usize, usize> = HashMap::new();
        for (gid, (_, nids, _)) in groups.iter().enumerate() {
            for &nid in nids {
                node_to_group.insert(nid, gid);
            }
        }
        let mut node_to_pos: HashMap<usize, usize> = HashMap::new();
        for (_, nids, _) in groups {
            for (pos, &nid) in nids.iter().enumerate() {
                node_to_pos.insert(nid, pos);
            }
        }
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_inputs() { ch_consumer.insert(ch, i); }
        }
        let mut deg_out = vec![0usize; groups.len()];
        let mut deg_in = vec![0usize; groups.len()];
        for (pidx, n) in nodes.iter().enumerate() {
            for ch in n.get_outputs() {
                let Some(&cidx) = ch_consumer.get(&ch) else { continue };
                let Some(&pgid) = node_to_group.get(&pidx) else { continue };
                let Some(&cgid) = node_to_group.get(&cidx) else { continue };
                if pgid != cgid {
                    deg_out[pgid] += 1;
                    deg_in[cgid] += 1;
                } else {
                    let ppos = node_to_pos[&pidx];
                    let cpos = node_to_pos[&cidx];
                    if ppos >= cpos {
                        deg_out[pgid] += 1;
                        deg_in[cgid] += 1;
                    }
                }
            }
        }
        (deg_in, deg_out)
    }

    fn group_context(nodes: &[Box<dyn Node>], nids: &[usize]) -> Option<usize> {
        nids.iter()
            .filter_map(|&nid| nodes[nid].get_meta().context)
            .next()
    }

    fn group_meta_capacity(tpl: &[NodeType]) -> usize {
        tpl.iter().filter(|&&nt| nt == NodeType::Meta).count()
    }

    fn group_meta_usage(nodes: &[Box<dyn Node>], nids: &[usize]) -> usize {
        nids.iter()
            .filter(|&&nid| node_to_nodetype(&nodes[nid]) == NodeType::Meta)
            .count()
    }

    fn groups_pass_port_checks(
        nodes: &Vec<Box<dyn Node>>,
        groups: &Vec<(String, Vec<usize>, Vec<NodeType>)>,
    ) -> bool {
        let (deg_in, deg_out) = group_degrees(nodes, groups);
        let port_limit = MAX_PORTS as usize;
        if deg_in.iter().any(|&d| d > port_limit) || deg_out.iter().any(|&d| d > port_limit) {
            return false;
        }

        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            port_assignment::assign_ports(nodes, groups, MAX_PORTS);
        }))
        .is_ok()
    }

    fn repair_meta_singletons(
        nodes: &Vec<Box<dyn Node>>,
        groups: &mut Vec<(String, Vec<usize>, Vec<NodeType>)>,
    ) -> bool {
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in nodes.iter().enumerate() {
            for ch in n.get_inputs() { ch_consumer.insert(ch, i); }
            for ch in n.get_outputs() { ch_producer.insert(ch, i); }
        }

        let are_adjacent = |host_nids: &[usize], candidate_nid: usize| -> bool {
            host_nids.iter().any(|&host_nid| {
                nodes[host_nid].get_outputs().into_iter().any(|ch| {
                    ch_consumer.get(&ch).copied() == Some(candidate_nid)
                }) || nodes[host_nid].get_inputs().into_iter().any(|ch| {
                    ch_producer.get(&ch).copied() == Some(candidate_nid)
                })
            })
        };

        let ordering_penalty = |group_nids: &[usize]| -> usize {
            let positions: HashMap<usize, usize> = group_nids.iter().copied().enumerate()
                .map(|(pos, nid)| (nid, pos))
                .collect();
            let mut penalty = 0usize;
            for (pos, &nid) in group_nids.iter().enumerate() {
                for ch in nodes[nid].get_outputs() {
                    if let Some(&cidx) = ch_consumer.get(&ch) {
                        if let Some(&cpos) = positions.get(&cidx) {
                            if pos >= cpos {
                                penalty += 1;
                            }
                        }
                    }
                }
            }
            penalty
        };

        let mut changed_any = false;

        loop {
            let mut merged_this_round = false;

            for host_gi in 0..groups.len() {
                let host_ctx = group_context(nodes, &groups[host_gi].1);
                let meta_capacity = group_meta_capacity(&groups[host_gi].2);
                let meta_usage = group_meta_usage(nodes, &groups[host_gi].1);
                if meta_capacity <= meta_usage {
                    continue;
                }

                // Check if the host template allows a Meta node to be a predecessor
                // of existing CU/ElementWise nodes. In templates like COMPUTE_DIRECT
                // where CU slots precede Meta slots, a Meta predecessor would execute
                // after the CU consumer — violating data flow.
                let host_tpl_types = &groups[host_gi].2;
                let first_meta_slot = host_tpl_types.iter().position(|t| matches!(t, NodeType::Meta));
                let last_ew_slot = host_tpl_types.iter().rposition(|t| matches!(t, NodeType::ElementWise));
                let meta_before_ew = match (first_meta_slot, last_ew_slot) {
                    (Some(m), Some(e)) => m < e,
                    _ => true, // no conflict possible
                };

                let mut candidate_groups: Vec<usize> = groups.iter().enumerate()
                    .filter(|(candidate_gi, (_, nids, _))| {
                        if *candidate_gi == host_gi || nids.len() != 1 {
                            return false;
                        }
                        let candidate_nid = nids[0];
                        if node_to_nodetype(&nodes[candidate_nid]) != NodeType::Meta
                            || group_context(nodes, nids) != host_ctx
                            || !are_adjacent(&groups[host_gi].1, candidate_nid)
                        {
                            return false;
                        }
                        // Reject if this Meta node feeds into an EW/CU node in the host
                        // but the template puts Meta slots after EW slots.
                        if !meta_before_ew {
                            let feeds_into_host = nodes[candidate_nid].get_outputs().iter().any(|ch| {
                                ch_consumer.get(ch).map_or(false, |&cidx| {
                                    groups[host_gi].1.contains(&cidx)
                                })
                            });
                            if feeds_into_host { return false; }
                        }
                        true
                    })
                    .map(|(candidate_gi, _)| candidate_gi)
                    .collect();
                candidate_groups.sort_unstable();

                let mut accepted_merge = false;
                for candidate_gi in candidate_groups {
                    let candidate_nid = groups[candidate_gi].1[0];
                    let host_len = groups[host_gi].1.len();
                    let mut best_trial: Option<(usize, Vec<(String, Vec<usize>, Vec<NodeType>)>)> = None;

                    for insert_pos in 0..=host_len {
                        let mut merged_nids = groups[host_gi].1.clone();
                        merged_nids.insert(insert_pos, candidate_nid);

                        let mut trial_groups = groups.clone();
                        trial_groups[host_gi].1 = merged_nids;
                        trial_groups.remove(candidate_gi);

                        if groups_pass_port_checks(nodes, &trial_groups) {
                            let penalty = ordering_penalty(&trial_groups[host_gi].1);
                            if best_trial.as_ref().map(|(best_penalty, _)| penalty < *best_penalty).unwrap_or(true) {
                                best_trial = Some((penalty, trial_groups));
                            }
                        }
                    }

                    if let Some((_penalty, trial_groups)) = best_trial {
                        *groups = trial_groups;
                        changed_any = true;
                        merged_this_round = true;
                        accepted_merge = true;
                    }

                    if accepted_merge {
                        break;
                    }
                }

                if merged_this_round {
                    break;
                }
            }

            if !merged_this_round {
                break;
            }
        }

        changed_any
    }

    fn ensure_port_safe(
        nodes: &Vec<Box<dyn Node>>,
        mut groups: Vec<(String, Vec<usize>, Vec<NodeType>)>,
    ) -> Vec<(String, Vec<usize>, Vec<NodeType>)> {
        loop {
            let (deg_in, deg_out) = group_degrees(nodes, &groups);
            let port_limit = MAX_PORTS as usize;
            let any_over = deg_in.iter().any(|&d| d > port_limit)
                || deg_out.iter().any(|&d| d > port_limit);
            if !any_over {
                // Degree is fine — validate with full port assignment
                // (catches temporal conflicts the degree check can't see).
                match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    port_assignment::assign_ports(nodes, &groups, MAX_PORTS);
                })) {
                    Ok(_) => {
                        if repair_meta_singletons(nodes, &mut groups) {
                            continue;
                        }
                        return groups;
                    }
                    Err(e) => {
                        // Extract failing group id from panic message
                        let msg = e.downcast_ref::<String>()
                            .map(|s| s.as_str())
                            .or_else(|| e.downcast_ref::<&str>().copied())
                            .unwrap_or("");
                        let fail_gid = msg.split("group ")
                            .nth(1)
                            .and_then(|s| s.split_whitespace().next())
                            .and_then(|s| s.parse::<usize>().ok());
                        if let Some(gid) = fail_gid {
                            if groups[gid].1.len() > 1 {
                                println!("  Temporal conflict at group {gid} '{}' — trimming by 1",
                                    groups[gid].0);
                                let (name, nids, nts) = &groups[gid];
                                let mut nids = nids.clone();
                                let evicted_nid = nids.pop().unwrap();
                                // Keep the template types unchanged — nts describes
                                // the hardware tile, not the individual packed nodes.
                                groups[gid] = (name.clone(), nids, nts.clone());
                                // Use the actual node type, not the template slot type,
                                // to classify the singleton (nids and nts can differ in length).
                                let actual_nt = node_to_nodetype(&nodes[evicted_nid]);
                                let singleton = if matches!(actual_nt, NodeType::Meta) {
                                    ("PMU_3META_COMPUTE".to_string(), vec![evicted_nid],
                                        vec![NodeType::PMU, NodeType::Meta, NodeType::Meta, NodeType::Meta, NodeType::ElementWise])
                                } else {
                                    (actual_nt.name().to_string(), vec![evicted_nid], vec![actual_nt])
                                };
                                groups.push(singleton);
                                continue;
                            }
                        }
                        // Can't fix — propagate
                        std::panic::resume_unwind(e);
                    }
                }
            }

            let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
            for (i, n) in nodes.iter().enumerate() {
                for ch in n.get_inputs() { ch_consumer.insert(ch, i); }
            }
            let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
            for (i, n) in nodes.iter().enumerate() {
                for ch in n.get_outputs() { ch_producer.insert(ch, i); }
            }

            let make_singleton = |nid: usize, nodes: &Vec<Box<dyn Node>>| -> (String, Vec<usize>, Vec<NodeType>) {
                let nt = node_to_nodetype(&nodes[nid]);
                if matches!(nt, NodeType::Meta) {
                    ("PMU_3META_COMPUTE".to_string(), vec![nid],
                        vec![NodeType::PMU, NodeType::Meta, NodeType::Meta, NodeType::Meta, NodeType::ElementWise])
                } else {
                    (nt.name().to_string(), vec![nid], vec![nt.clone()])
                }
            };

            // External (in, out) degree for a candidate sub-group.
            let subgroup_degree = |nid_slice: &[usize],
                                    ch_consumer: &HashMap<ChannelID, usize>,
                                    ch_producer: &HashMap<ChannelID, usize>,
                                    nodes: &Vec<Box<dyn Node>>| -> (usize, usize)
            {
                let member: HashSet<usize> = nid_slice.iter().copied().collect();
                let mut d_out = 0usize;
                let mut d_in = 0usize;
                for (pos, &nid) in nid_slice.iter().enumerate() {
                    for ch in nodes[nid].get_outputs() {
                        let Some(&cidx) = ch_consumer.get(&ch) else { continue };
                        if !member.contains(&cidx) {
                            d_out += 1;
                        } else {
                            let cpos = nid_slice.iter().position(|&x| x == cidx).unwrap_or(pos + 1);
                            if pos >= cpos { d_out += 1; d_in += 1; }
                        }
                    }
                    for ch in nodes[nid].get_inputs() {
                        if let Some(&pidx) = ch_producer.get(&ch) {
                            if !member.contains(&pidx) {
                                d_in += 1;
                            }
                        }
                    }
                }
                (d_in, d_out)
            };

            // Per-node external edge contribution (used to decide front vs back).
            let node_ext_degree = |nid: usize,
                                    member: &HashSet<usize>,
                                    ch_consumer: &HashMap<ChannelID, usize>,
                                    ch_producer: &HashMap<ChannelID, usize>,
                                    nodes: &Vec<Box<dyn Node>>| -> usize
            {
                let mut d = 0usize;
                for ch in nodes[nid].get_outputs() {
                    if let Some(&cidx) = ch_consumer.get(&ch) {
                        if !member.contains(&cidx) { d += 1; }
                    }
                }
                for ch in nodes[nid].get_inputs() {
                    if let Some(&pidx) = ch_producer.get(&ch) {
                        if !member.contains(&pidx) { d += 1; }
                    }
                }
                d
            };

            let port_limit = MAX_PORTS as usize;

            // Trim from front or back, one node at a time, until the group fits.
            let mut split_any = false;
            let mut new_groups: Vec<(String, Vec<usize>, Vec<NodeType>)> = Vec::new();
            for (gid, (name, nids, nts)) in groups.iter().enumerate() {
                let needs_split = nids.len() > 1
                    && (deg_out[gid] > port_limit || deg_in[gid] > port_limit);
                if !needs_split {
                    new_groups.push((name.clone(), nids.clone(), nts.clone()));
                    continue;
                }

                let mut remaining_nids = nids.clone();
                let mut evicted_nids: Vec<usize> = Vec::new();

                while remaining_nids.len() > 1 {
                    let (d_in, d_out) = subgroup_degree(
                        &remaining_nids, &ch_consumer, &ch_producer, nodes);
                    if d_in <= port_limit && d_out <= port_limit { break; }

                    let member: HashSet<usize> = remaining_nids.iter().copied().collect();
                    let front_ext = node_ext_degree(
                        remaining_nids[0], &member, &ch_consumer, &ch_producer, nodes);
                    let back_ext = node_ext_degree(
                        *remaining_nids.last().unwrap(), &member, &ch_consumer, &ch_producer, nodes);

                    if front_ext >= back_ext {
                        evicted_nids.push(remaining_nids.remove(0));
                    } else {
                        evicted_nids.push(remaining_nids.pop().unwrap());
                    }
                }

                println!("  Trimming group {gid} '{}' ({} nodes, in={}, out={}): kept {}, evicted {}",
                    name, nids.len(), deg_in[gid], deg_out[gid],
                    remaining_nids.len(), evicted_nids.len());

                // Keep the original template types — they describe the hardware tile
                new_groups.push((name.clone(), remaining_nids, nts.clone()));
                for nid in evicted_nids {
                    new_groups.push(make_singleton(nid, nodes));
                }
                split_any = true;
            }

            if !split_any {
                // Degree is fine but liveness still fails — split ALL
                // multi-node groups as a last resort
                println!("  Port-safe: splitting all multi-node groups as fallback");
                new_groups.clear();
                for (_, nids, nts) in &groups {
                    if nids.len() > 1 {
                        for &nid in nids {
                            new_groups.push(make_singleton(nid, nodes));
                        }
                    } else {
                        new_groups.push((nts[0].name().to_string(), nids.clone(), nts.clone()));
                    }
                }
            }

            // Post-trim consolidation: merge singleton EW groups of the
            // same context into shared COMPUTE_DIRECT groups (2 EW slots),
            // only if the merged group stays within the port limit.
            {
                let ew_slots = 2usize;
                let ew_tpl_types = vec![NodeType::ElementWise, NodeType::ElementWise, NodeType::Meta];
                let singleton_ew: Vec<usize> = new_groups.iter().enumerate()
                    .filter(|(_, (_, nids, tpl))| {
                        nids.len() == 1
                            && tpl[0] == NodeType::ElementWise
                    })
                    .map(|(gi, _)| gi)
                    .collect();
                let mut by_ctx: HashMap<Option<usize>, Vec<usize>> = HashMap::new();
                for &gi in &singleton_ew {
                    let c = nodes[new_groups[gi].1[0]].get_meta().context;
                    by_ctx.entry(c).or_default().push(gi);
                }
                let mut absorbed: HashSet<usize> = HashSet::new();
                for (_, gis) in &by_ctx {
                    for chunk in gis.chunks(ew_slots) {
                        if chunk.len() < 2 { continue; }
                        let host = chunk[0];
                        let candidate_nids: Vec<usize> = chunk.iter()
                            .map(|&gi| new_groups[gi].1[0])
                            .collect();
                        let (d_in, d_out) = subgroup_degree(
                            &candidate_nids, &ch_consumer, &ch_producer, nodes);
                        if d_in > port_limit || d_out > port_limit {
                            continue;
                        }
                        for &other in &chunk[1..] {
                            let nid = new_groups[other].1[0];
                            new_groups[host].1.push(nid);
                            absorbed.insert(other);
                        }
                        new_groups[host].0 = "COMPUTE_DIRECT".to_string();
                        new_groups[host].2 = ew_tpl_types.clone();
                    }
                }
                if !absorbed.is_empty() {
                    let n_before = new_groups.len();
                    let mut remove_sorted: Vec<usize> = absorbed.into_iter().collect();
                    remove_sorted.sort_unstable_by(|a, b| b.cmp(a));
                    for gi in remove_sorted {
                        new_groups.remove(gi);
                    }
                    println!("  Post-trim EW consolidation: {} → {} groups",
                        n_before, new_groups.len());
                }
            }

            groups = new_groups;
        }
    }

    #[test]
    fn ensure_port_safe_repairs_adjacent_meta_singletons_into_host_group() {
        use crate::hwsim::graph::{
            nodes,
            tile::SymTileDim,
        };

        let in_ch = ChannelID::new();
        let buf_to_rot = ChannelID::new();
        let rot_to_promote_0 = ChannelID::new();
        let rot_to_promote_1 = ChannelID::new();
        let out_ch = ChannelID::new();

        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];

        let mut buf = nodes::Bufferize::new_with_tile_size(in_ch, buf_to_rot, 0, tile.clone());
        buf.meta.context = Some(0);

        let mut rotate = nodes::Rotate::new_with_tile_size(
            buf_to_rot,
            vec![rot_to_promote_0, rot_to_promote_1],
            None,
            tile.clone(),
        );
        rotate.meta.context = Some(0);

        let mut promote = nodes::PromoteOuter::new_with_tile_size(
            vec![rot_to_promote_0, rot_to_promote_1],
            out_ch,
            tile.clone(),
        );
        promote.meta.context = Some(0);

        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(buf),
            Box::new(rotate),
            Box::new(promote),
        ];

        let pmu_meta_wrapper_types = vec![
            NodeType::PMU,
            NodeType::Meta,
            NodeType::Meta,
            NodeType::Meta,
            NodeType::ElementWise,
        ];

        let groups = vec![
            ("PMU_3META_COMPUTE".to_string(), vec![0], pmu_meta_wrapper_types.clone()),
            ("PMU_3META_COMPUTE".to_string(), vec![1], pmu_meta_wrapper_types.clone()),
            ("PMU_3META_COMPUTE".to_string(), vec![2], pmu_meta_wrapper_types),
        ];

        let repaired = ensure_port_safe(&nodes, groups);

        assert_eq!(repaired.len(), 1, "expected adjacent Meta singletons to merge into the PMU host");
        assert_eq!(repaired[0].1, vec![0, 1, 2]);
    }

    // ========================== Pre-downtile graph info ==================

    /// Lightweight snapshot of the graph before downtiling, for visualization.
    struct PreDowntileGraph {
        labels: Vec<String>,       // short type name per node index
        contexts: Vec<usize>,      // context per node index
        edges: Vec<(usize, usize)>,// (src, dst) index pairs
        n: usize,
    }

    impl PreDowntileGraph {
        fn extract(nodes: &[Box<dyn Node>]) -> Self {
            use dam::channel::ChannelID;
            let n = nodes.len();
            let mut labels = Vec::with_capacity(n);
            let mut contexts = Vec::with_capacity(n);
            let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
            for (i, node) in nodes.iter().enumerate() {
                let dbg = format!("{:?}", node);
                let short = dbg.split('{').next().unwrap_or("?").trim()
                    .split(' ').next().unwrap_or("?").to_string();
                labels.push(short);
                contexts.push(node.get_meta().context.unwrap_or(0));
                for ch in node.get_inputs() { ch_consumer.insert(ch, i); }
            }
            let mut edges = Vec::new();
            for (i, node) in nodes.iter().enumerate() {
                for ch in node.get_outputs() {
                    if let Some(&dst) = ch_consumer.get(&ch) {
                        edges.push((i, dst));
                    }
                }
            }
            Self { labels, contexts, edges, n }
        }
    }

    // =================== Downtile comparison HTML ======================

    /// Write an interactive HTML that shows the pre-downtile graph on the
    /// left and the post-downtile graph on the right.  Clicking a node in
    /// the left pane highlights the corresponding downtiled nodes on the
    /// right (using the `mapping` produced by `downtile_with_mapping`).
    ///
    /// Both DOT files are rendered to SVG via the `dot` CLI first, then
    /// embedded in the HTML for instant display with pan/zoom.
    fn write_downtile_comparison_html(
        path: &str,
        pre_dot: &str,
        post_dot: &str,
        pre_labels: &[String],
        mapping: &[Vec<usize>],
    ) {
        use std::process::Command;

        // Render DOTs to SVG via graphviz
        let render_svg = |dot_src: &str| -> String {
            let mut child = Command::new("dot")
                .args(["-Tsvg"])
                .stdin(std::process::Stdio::piped())
                .stdout(std::process::Stdio::piped())
                .spawn()
                .expect("Failed to spawn `dot` – is graphviz installed?");
            std::io::Write::write_all(&mut child.stdin.take().unwrap(), dot_src.as_bytes()).unwrap();
            let out = child.wait_with_output().unwrap();
            assert!(out.status.success(), "dot failed: {}", String::from_utf8_lossy(&out.stderr));
            String::from_utf8(out.stdout).unwrap()
        };

        let pre_svg = render_svg(pre_dot);
        let post_svg = render_svg(post_dot);

        let mapping_json: String = {
            let entries: Vec<String> = mapping.iter().map(|indices| {
                let inner: Vec<String> = indices.iter().map(|i| i.to_string()).collect();
                format!("[{}]", inner.join(","))
            }).collect();
            format!("[{}]", entries.join(","))
        };

        let labels_json: String = {
            let entries: Vec<String> = pre_labels.iter().map(|l| {
                format!("\"{}\"", l.replace('\\', "\\\\").replace('"', "\\\""))
            }).collect();
            format!("[{}]", entries.join(","))
        };

        // Escape backticks for JS template literals
        let esc = |s: &str| s.replace('\\', "\\\\").replace('`', "\\`").replace("${", "\\${");

        let html = format!(
            r##"<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<title>Downtile Comparison</title>
<style>
* {{ margin:0; padding:0; box-sizing:border-box; }}
body {{ font-family: system-ui, sans-serif; background:#222; color:#ddd; overflow:hidden; }}
#bar {{ display:flex; align-items:center; gap:16px; padding:6px 16px;
        background:#1a1a2e; border-bottom:1px solid #444; font-size:13px; }}
#bar b {{ white-space:nowrap; }}
#info {{ flex:1; color:#aaa; }}
#bar button {{ padding:3px 10px; cursor:pointer; border:1px solid #555;
              background:#333; color:#ddd; border-radius:4px; }}
#bar button:hover {{ background:#555; }}
#container {{ display:flex; height:calc(100vh - 34px); }}
.pane {{ flex:1; overflow:hidden; position:relative; cursor:grab; }}
.pane:active {{ cursor:grabbing; }}
.pane-title {{ position:absolute; top:6px; left:10px; z-index:10;
               background:rgba(30,30,50,0.85); padding:4px 10px;
               border-radius:6px; font-size:12px; font-weight:700; }}
.divider {{ width:3px; background:#444; cursor:col-resize; }}
svg {{ background:white; border-radius:4px; }}
svg text {{ font-size:11px; }}
.node {{ cursor:pointer; }}
.node.hl-origin polygon, .node.hl-origin ellipse {{
  fill:#7c3aed !important; stroke:#5b21b6 !important; stroke-width:2.5px; }}
.node.hl-origin text {{ fill:#fff !important; }}
.node.hl-target polygon, .node.hl-target ellipse {{
  fill:#e94560 !important; stroke:#b91c3a !important; stroke-width:2.5px; }}
.node.hl-target text {{ fill:#fff !important; }}
</style>
</head>
<body>
<div id="bar">
  <b>Downtile Comparison</b>
  <span id="info">Click a node on the left → see its downtiled children on the right</span>
  <button onclick="resetAll()">Reset view</button>
</div>
<div id="container">
  <div class="pane" id="paneL">
    <div class="pane-title" id="titleL">Pre-Downtile</div>
  </div>
  <div class="divider"></div>
  <div class="pane" id="paneR">
    <div class="pane-title" id="titleR">Post-Downtile</div>
  </div>
</div>
<script>
const MAPPING = {mapping_json};
const LABELS  = {labels_json};

// --- inject SVGs ---
const paneL = document.getElementById('paneL');
const paneR = document.getElementById('paneR');

const tmpL = document.createElement('div');
tmpL.innerHTML = `{esc_pre}`;
const svgL = tmpL.querySelector('svg');
paneL.appendChild(svgL);

const tmpR = document.createElement('div');
tmpR.innerHTML = `{esc_post}`;
const svgR = tmpR.querySelector('svg');
paneR.appendChild(svgR);

[svgL, svgR].forEach(s => {{
  s.removeAttribute('width'); s.removeAttribute('height');
  s.style.transformOrigin = '0 0';
}});

// Build maps from graph-array index → SVG .node element using <title>.
// The DOT node name IS the array index, so <title>N</title> → index N.
function buildNodeMap(svg) {{
  const m = {{}};
  svg.querySelectorAll('.node').forEach(el => {{
    const t = el.querySelector('title');
    if (t) m[t.textContent.trim()] = el;
  }});
  return m;
}}
const preMap  = buildNodeMap(svgL);
const postMap = buildNodeMap(svgR);
const preCount  = Object.keys(preMap).length;
const postCount = Object.keys(postMap).length;

document.getElementById('titleL').textContent = `Pre-Downtile (${{preCount}} nodes)`;
document.getElementById('titleR').textContent = `Post-Downtile (${{postCount}} nodes)`;

// --- pan / zoom per pane ---
function makePanZoom(pane, svg) {{
  let s = 1, tx = 0, ty = 0, drag = false, lx = 0, ly = 0;
  const apply = () => {{ svg.style.transform = `translate(${{tx}}px,${{ty}}px) scale(${{s}})`; }};
  pane.addEventListener('wheel', e => {{
    e.preventDefault();
    const r = e.deltaY < 0 ? 1.12 : 1/1.12;
    const rect = pane.getBoundingClientRect();
    const mx = e.clientX - rect.left, my = e.clientY - rect.top;
    tx = mx - r * (mx - tx); ty = my - r * (my - ty); s *= r; apply();
  }});
  pane.addEventListener('mousedown', e => {{ if (e.target.closest('.node')) return; drag = true; lx = e.clientX; ly = e.clientY; }});
  pane.addEventListener('mousemove', e => {{ if (!drag) return; tx += e.clientX - lx; ty += e.clientY - ly; lx = e.clientX; ly = e.clientY; apply(); }});
  pane.addEventListener('mouseup', () => drag = false);
  pane.addEventListener('mouseleave', () => drag = false);
  return {{ reset() {{ s = 1; tx = 0; ty = 0; apply(); }} }};
}}
const pzL = makePanZoom(paneL, svgL);
const pzR = makePanZoom(paneR, svgR);
function resetAll() {{ pzL.reset(); pzR.reset(); }}

// --- click-to-highlight (using <title>-based maps) ---
let selected = null;
Object.entries(preMap).forEach(([idx, el]) => {{
  el.addEventListener('click', () => pick(+idx));
}});

function pick(idx) {{
  svgL.querySelectorAll('.hl-origin').forEach(e => e.classList.remove('hl-origin'));
  svgR.querySelectorAll('.hl-target').forEach(e => e.classList.remove('hl-target'));
  if (selected === idx) {{ selected = null; document.getElementById('info').textContent = ''; return; }}
  selected = idx;

  if (preMap[idx]) preMap[idx].classList.add('hl-origin');

  const targets = MAPPING[idx] || [];
  targets.forEach(t => {{ if (postMap[t]) postMap[t].classList.add('hl-target'); }});

  const label = LABELS[idx] || '?';
  document.getElementById('info').textContent =
      `Node ${{idx}} (${{label}}) → ${{targets.length}} downtiled node(s): [${{targets.join(', ')}}]`;

  const first = svgR.querySelector('.hl-target');
  if (first) first.scrollIntoView({{ behavior:'smooth', block:'center' }});
}}
</script>
</body>
</html>"##,
            mapping_json = mapping_json,
            labels_json = labels_json,
            esc_pre = esc(&pre_svg),
            esc_post = esc(&post_svg),
        );

        std::fs::write(path, html).unwrap();
    }

    // ========================== Phase graph HTML =========================

    /// Generate an interactive HTML visualization with two panels:
    ///   Left:  Fabric grid with groups placed at their actual (row, col)
    ///   Right: Group-centric program graph (groups as boxes in topo order)
    ///
    /// Hover highlights connections and cross-highlights between panels.
    /// Context filter controls let the user show specific contexts or
    /// only cross-context edges.
    fn write_phase_graph_html(
        path: &str,
        phases: &[(&str, Vec<usize>)],
        groups: &[placer::GroupInfo],
        connections: &[placer::Connection],
        group_ctxs: &[usize],
        packed: &[(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)],
        placement: &HashMap<usize, (usize, usize)>,
        fabric: &placer::CgraFabric,
        all_nodes: &[Box<dyn crate::hwsim::graph::nodes::Node>],
        pre_dt: &PreDowntileGraph,
        #[allow(unused_variables)]
        split_pg_by_phase: bool,
    ) {
        use dam::channel::ChannelID;

        let rows = fabric.rows();
        let cols = fabric.cols();

        // Phase membership
        let ctx_to_phase: HashMap<usize, usize> = {
            let mut m = HashMap::new();
            for (pi, (_, ctx_set)) in phases.iter().enumerate() {
                for &ctx in ctx_set { m.insert(ctx, pi); }
            }
            m
        };
        let group_phase: Vec<usize> = group_ctxs.iter()
            .map(|&ctx| ctx_to_phase.get(&ctx).copied().unwrap_or(0))
            .collect();

        let phase_bg: &[&str] = &["#dbeafe", "#fef3c7", "#dcfce7", "#fce7f3", "#e0e7ff"];
        let phase_border: &[&str] = &["#3b82f6", "#f59e0b", "#22c55e", "#ec4899", "#6366f1"];

        fn tile_color(ty: TileType) -> &'static str {
            match ty {
                TileType::IO => "#5B9BD5",
                TileType::PMU => "#E6C833",
                TileType::MU => "#70AD47",
                TileType::CU => "#ED7D31",
                TileType::MMU => "#B070CC",
                TileType::Reserved => "#ccc",
            }
        }

        // ----------------------------------------------------------------
        // Build node-level edges for program graph
        // ----------------------------------------------------------------
        let mut node_to_group: HashMap<usize, usize> = HashMap::new();
        for (gid, (_, nids, _)) in packed.iter().enumerate() {
            for &nid in nids { node_to_group.insert(nid, gid); }
        }

        let mut ch_producer: HashMap<ChannelID, usize> = HashMap::new();
        let mut ch_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (nidx, node) in all_nodes.iter().enumerate() {
            for ch in node.get_outputs() { ch_producer.insert(ch, nidx); }
            for ch in node.get_inputs()  { ch_consumer.insert(ch, nidx); }
        }

        let mut node_edges: Vec<(usize, usize)> = Vec::new();
        for (ch, &prod) in &ch_producer {
            if let Some(&cons) = ch_consumer.get(ch) {
                node_edges.push((prod, cons));
            }
        }

        let all_nids: Vec<usize> = packed.iter()
            .flat_map(|(_, nids, _)| nids.iter().copied()).collect();
        let nid_set: std::collections::HashSet<usize> = all_nids.iter().copied().collect();

        let n_groups = groups.len();

        // ----------------------------------------------------------------
        // Fabric grid layout  (wider cells)
        // ----------------------------------------------------------------
        let cell = 76.0_f64;
        let pad = 24.0_f64;
        let fab_w = pad * 2.0 + (cols as f64) * cell;
        let fab_h = pad * 2.0 + (rows as f64) * cell;

        // ----------------------------------------------------------------
        // Collect all distinct context IDs (sorted)
        // ----------------------------------------------------------------
        let mut all_ctx: Vec<usize> = group_ctxs.to_vec();
        all_ctx.sort_unstable();
        all_ctx.dedup();

        let orig_n = pre_dt.n;

        // ----------------------------------------------------------------
        // JSON data blobs for JS interactivity
        // ----------------------------------------------------------------
        let group_nids_json: String = {
            let entries: Vec<String> = packed.iter().enumerate().map(|(gid, (_, nids, _))| {
                let nids_str: Vec<String> = nids.iter().map(|n| n.to_string()).collect();
                format!("\"{}\":[{}]", gid, nids_str.join(","))
            }).collect();
            format!("{{{}}}", entries.join(","))
        };

        let node_labels_json: String = {
            let entries: Vec<String> = all_nids.iter().map(|&nid| {
                let short = format!("{:?}", all_nodes[nid]);
                let label = short.split('{').next().unwrap_or("?").trim();
                let label = label.split(' ').next().unwrap_or(label);
                let escaped = label.replace('\\', "\\\\").replace('"', "\\\"");
                format!("\"{}\":\"{}\"", nid, escaped)
            }).collect();
            format!("{{{}}}", entries.join(","))
        };

        let node_group_json: String = {
            let entries: Vec<String> = node_to_group.iter()
                .map(|(nid, gid)| format!("\"{}\":{}", nid, gid))
                .collect();
            format!("{{{}}}", entries.join(","))
        };

        let conns_json: String = {
            let entries: Vec<String> = connections.iter()
                .map(|c| format!("[{},{},{}]", c.src, c.dst, c.weight))
                .collect();
            format!("[{}]", entries.join(","))
        };

        let node_edges_json: String = {
            let entries: Vec<String> = node_edges.iter()
                .filter(|(s, d)| nid_set.contains(s) && nid_set.contains(d))
                .map(|(s, d)| format!("[{},{}]", s, d))
                .collect();
            format!("[{}]", entries.join(","))
        };

        let group_info_json: String = {
            let entries: Vec<String> = groups.iter().enumerate().map(|(gid, gi)| {
                let phase = group_phase[gid];
                let name = &packed[gid].0;
                let ctx = group_ctxs[gid];
                let escaped = name.replace('\\', "\\\\").replace('"', "\\\"");
                format!("[{},\"{}\",{},\"{}\",{}]", gid, gi.tile_type.short_name(), phase, escaped, ctx)
            }).collect();
            format!("[{}]", entries.join(","))
        };

        // Pre-downtile node info: [[idx, label, ctx], ...]
        let orig_nodes_json: String = {
            let entries: Vec<String> = (0..orig_n).map(|i| {
                let escaped = pre_dt.labels[i].replace('\\', "\\\\").replace('"', "\\\"");
                format!("[{},\"{}\",{}]", i, escaped, pre_dt.contexts[i])
            }).collect();
            format!("[{}]", entries.join(","))
        };

        // Pre-downtile edges: [[src, dst], ...]
        let orig_edges_json: String = {
            let entries: Vec<String> = pre_dt.edges.iter()
                .map(|(s, d)| format!("[{},{}]", s, d))
                .collect();
            format!("[{}]", entries.join(","))
        };

        // ----------------------------------------------------------------
        // Build HTML
        // ----------------------------------------------------------------
        let mut html = String::new();

        html.push_str(r##"<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>Fabric + Program Graph</title>
<script src="https://cdn.jsdelivr.net/npm/dagre@0.8.5/dist/dagre.min.js"></script>
<style>
* { box-sizing: border-box; }
body { margin:0; font-family: system-ui, -apple-system, sans-serif; background:#f4f4f5; }
.header { padding:16px 24px 8px; }
.header h2 { margin:0 0 6px; }
.controls { display:flex; gap:18px; align-items:center; flex-wrap:wrap; padding:4px 0 6px; font-size:13px; }
.controls label { display:inline-flex; align-items:center; gap:4px; cursor:pointer; }
.controls select { font-size:13px; padding:2px 6px; border-radius:4px; border:1px solid #aaa; }
.legend { display:flex; gap:14px; font-size:12px; flex-wrap:wrap; margin-top:4px; }
.legend span { display:inline-flex; align-items:center; gap:4px; }
.legend .sw { width:13px; height:13px; border-radius:3px; border:1px solid #555; }
.panels { display:flex; gap:12px; padding:8px 24px 24px; align-items:flex-start; }
.panel { background:white; border:1px solid #d4d4d8; border-radius:8px; overflow:auto; flex-shrink:0; }
.panel-title { font-weight:600; font-size:13px; padding:8px 12px; border-bottom:1px solid #e4e4e7;
               background:#fafafa; border-radius:8px 8px 0 0; }
svg { display:block; }
.fab-cell { cursor:pointer; }
.fab-cell:hover rect.cell-bg { stroke:#111; stroke-width:2; }
.pg-group { cursor:pointer; }
.pg-group:hover rect.grp-bg { stroke:#111; stroke-width:2; }
.pg-node { cursor:pointer; }
.orig-node { cursor:pointer; }
.orig-node:hover circle { stroke:#111; stroke-width:2; }
.tooltip { position:fixed; padding:8px 12px; background:#1e1e2e; color:#fff; font-size:12px;
           border-radius:6px; pointer-events:none; display:none; z-index:100; white-space:pre-line;
           max-width:360px; line-height:1.4; box-shadow:0 4px 12px rgba(0,0,0,.25); }
.edge-highlight { stroke:#ef4444 !important; stroke-width:2.5 !important; opacity:1 !important; }
.node-highlight circle { stroke:#ef4444 !important; stroke-width:2.5 !important; }
.grp-highlight rect.grp-bg { stroke:#ef4444 !important; stroke-width:2.5 !important; }
.node-dim circle { opacity:0.15; }
.node-dim text { opacity:0.15; }
.grp-dim { opacity:0.15; }
.edge-dim { opacity:0.04 !important; }
.cell-dim rect.cell-bg { opacity:0.2; }
.cell-dim text { opacity:0.2; }
.cell-inactive rect.cell-bg { opacity:0.18; }
.cell-inactive circle { opacity:0.18; }
.cell-inactive text { opacity:0.18; }
.cell-active rect.cell-bg { stroke-width:2.5 !important; }
.cell-shared rect.cell-bg { stroke:#e11d48 !important; stroke-width:2.5 !important; stroke-dasharray:4,2; }
.hidden { display:none !important; }
</style></head><body>
"##);

        // Header: legend + controls
        html.push_str("<div class=\"header\">\n<h2>Placement Fabric + Program Graph</h2>\n");

        // Context filter controls
        html.push_str("<div class=\"controls\">\n");
        html.push_str("  <strong>Filter:</strong>\n");
        html.push_str("  <select id=\"phase-sel\"><option value=\"all\">All phases</option>\n");
        for (pi, (pname, _)) in phases.iter().enumerate() {
            html.push_str(&format!(
                "  <option value=\"{}\">{}</option>\n", pi, pname
            ));
        }
        html.push_str("  </select>\n");
        html.push_str("  <label><input type=\"checkbox\" id=\"chk-cross\" value=\"cross\"> Cross-context edges only</label>\n");
        for &ctx in &all_ctx {
            html.push_str(&format!(
                "  <label><input type=\"checkbox\" class=\"ctx-chk\" value=\"{}\" checked> Ctx {}</label>\n",
                ctx, ctx
            ));
        }
        html.push_str("</div>\n");

        html.push_str("<div class=\"legend\">\n");
        for (label, color) in [("IO","#5B9BD5"),("PMU","#E6C833"),("CU","#ED7D31"),("MMU","#B070CC")] {
            html.push_str(&format!(
                "  <span><span class=\"sw\" style=\"background:{}\"></span>{}</span>\n", color, label
            ));
        }
        for (pi, (pname, _)) in phases.iter().enumerate() {
            let bg = phase_bg.get(pi).unwrap_or(&"#f5f5f5");
            html.push_str(&format!(
                "  <span><span class=\"sw\" style=\"background:{};border-color:{}\"></span>Phase: {}</span>\n",
                bg, phase_border.get(pi).unwrap_or(&"#888"), pname
            ));
        }
        html.push_str("</div>\n</div>\n");

        html.push_str("<div id=\"tooltip\" class=\"tooltip\"></div>\n");

        // ================================================================
        // LEFT PANEL: Fabric grid
        // ================================================================
        html.push_str("<div class=\"panels\">\n<div class=\"panel\">\n");
        html.push_str("<div class=\"panel-title\">Fabric Placement</div>\n");
        html.push_str(&format!(
            "<svg id=\"fabric-svg\" width=\"{:.0}\" height=\"{:.0}\" viewBox=\"0 0 {:.0} {:.0}\">\n",
            fab_w, fab_h, fab_w, fab_h
        ));
        // Arrow markers
        html.push_str(r##"<defs>
<marker id="fab-arrow" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#94a3b8"/></marker>
<marker id="fab-arrow-cross" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#ef4444"/></marker>
</defs>
"##);

        for r in 0..rows {
            for c in 0..cols {
                let ty = fabric.tile_type_at(r, c);
                let x = pad + (c as f64) * cell;
                let y = pad + (r as f64) * cell;

                let mut placed_here: Vec<usize> = placement.iter()
                    .filter(|(_, &(pr, pc))| pr == r && pc == c)
                    .map(|(&gid, _)| gid)
                    .collect();
                placed_here.sort_unstable();

                let (fill, stroke, sw) = if !placed_here.is_empty() {
                    let pi = group_phase[placed_here[0]];
                    let bg = phase_bg.get(pi).unwrap_or(&"#f5f5f5");
                    let bord = phase_border.get(pi).unwrap_or(&"#888");
                    (*bg, *bord, "2")
                } else {
                    ("#fafafa", "#d4d4d8", "1")
                };

                let gids_attr: String = placed_here.iter().map(|g| g.to_string())
                    .collect::<Vec<_>>().join(",");
                let ctx_attr: String = placed_here.iter()
                    .map(|&g| group_ctxs[g].to_string()).collect::<Vec<_>>().join(",");

                html.push_str(&format!(
                    "<g class=\"fab-cell\" data-r=\"{}\" data-c=\"{}\" data-gids=\"{}\" data-ctxs=\"{}\">\n\
                     <rect class=\"cell-bg\" x=\"{:.1}\" y=\"{:.1}\" width=\"{:.1}\" height=\"{:.1}\" \
                     rx=\"4\" fill=\"{}\" stroke=\"{}\" stroke-width=\"{}\"/>\n",
                    r, c, gids_attr, ctx_attr,
                    x + 1.0, y + 1.0, cell - 2.0, cell - 2.0, fill, stroke, sw
                ));

                html.push_str(&format!(
                    "<text x=\"{:.1}\" y=\"{:.1}\" font-size=\"9\" fill=\"#999\" pointer-events=\"none\">{}</text>\n",
                    x + 4.0, y + 12.0, ty.short_name()
                ));

                let n_here = placed_here.len();
                for (i, &gid) in placed_here.iter().enumerate() {
                    let dot_r = if n_here == 1 { 16.0 } else { 12.0 };
                    let dx = if n_here <= 1 { cell / 2.0 }
                             else { cell * 0.25 + (i as f64) * cell * 0.5 / ((n_here - 1).max(1) as f64) };
                    let dy = cell * 0.58;
                    let dot_x = x + dx;
                    let dot_y = y + dy;
                    let color = tile_color(groups[gid].tile_type);
                    html.push_str(&format!(
                        "<circle cx=\"{:.1}\" cy=\"{:.1}\" r=\"{:.0}\" fill=\"{}\" stroke=\"#444\" stroke-width=\"1\" pointer-events=\"none\"/>\n\
                         <text x=\"{:.1}\" y=\"{:.1}\" text-anchor=\"middle\" font-size=\"10\" font-weight=\"600\" \
                         fill=\"#333\" pointer-events=\"none\">{}</text>\n",
                        dot_x, dot_y, dot_r, color, dot_x, dot_y + 3.5, gid
                    ));
                }
                // Context label in bottom-left
                if !placed_here.is_empty() {
                    let mut ctx_set: Vec<usize> = placed_here.iter()
                        .map(|&g| group_ctxs[g]).collect();
                    ctx_set.sort_unstable();
                    ctx_set.dedup();
                    let ctx_label: String = ctx_set.iter()
                        .map(|c| c.to_string()).collect::<Vec<_>>().join(",");
                    html.push_str(&format!(
                        "<text x=\"{:.1}\" y=\"{:.1}\" font-size=\"8\" fill=\"#888\" \
                         pointer-events=\"none\" class=\"ctx-label\">ctx {}</text>\n",
                        x + 4.0, y + cell - 4.0, ctx_label
                    ));
                }
                html.push_str("</g>\n");
            }
        }

        // Fabric edges (directed)
        html.push_str("<!-- fabric edges -->\n");
        for (eidx, conn) in connections.iter().enumerate() {
            if let (Some(&(r1, c1)), Some(&(r2, c2))) = (placement.get(&conn.src), placement.get(&conn.dst)) {
                if r1 == r2 && c1 == c2 { continue; }
                let x1 = pad + (c1 as f64) * cell + cell / 2.0;
                let y1 = pad + (r1 as f64) * cell + cell / 2.0;
                let x2 = pad + (c2 as f64) * cell + cell / 2.0;
                let y2 = pad + (r2 as f64) * cell + cell / 2.0;
                let src_ctx = group_ctxs[conn.src];
                let dst_ctx = group_ctxs[conn.dst];
                let is_cross = src_ctx != dst_ctx;
                let (color, width, opacity, marker) = if is_cross {
                    ("#ef4444", "2", "0.55", "url(#fab-arrow-cross)")
                } else {
                    ("#94a3b8", "1.2", "0.35", "url(#fab-arrow)")
                };
                html.push_str(&format!(
                    "<line class=\"fab-edge\" data-eidx=\"{}\" data-src=\"{}\" data-dst=\"{}\" \
                     data-sctx=\"{}\" data-dctx=\"{}\" \
                     x1=\"{:.1}\" y1=\"{:.1}\" x2=\"{:.1}\" y2=\"{:.1}\" \
                     stroke=\"{}\" stroke-width=\"{}\" opacity=\"{}\" marker-end=\"{}\"/>\n",
                    eidx, conn.src, conn.dst, src_ctx, dst_ctx,
                    x1, y1, x2, y2, color, width, opacity, marker
                ));
            }
        }
        html.push_str("</svg>\n</div>\n");

        // ================================================================
        // RIGHT PANEL(S) + ORIGINAL PANEL: empty SVGs, rendered by dagre in JS
        // ================================================================
        if split_pg_by_phase {
            for (pi, (pname, _)) in phases.iter().enumerate() {
                html.push_str(&format!(
                    "<div class=\"panel pg-phase-panel\" id=\"pg-panel-{}\">\n\
                     <div class=\"panel-title\">Phase: {} (packed groups)</div>\n\
                     <svg class=\"pg-svg-phase\" id=\"pg-svg-{}\" data-phase=\"{}\"></svg>\n</div>\n",
                    pi, pname, pi, pi
                ));
            }
        } else {
            html.push_str("<div class=\"panel\" id=\"pg-panel\">\n");
            html.push_str("<div class=\"panel-title\">Program Graph (packed groups)</div>\n");
            html.push_str("<svg id=\"pg-svg\"></svg>\n</div>\n");
        }

        html.push_str("<div class=\"panel\" id=\"orig-panel\">\n");
        html.push_str("<div class=\"panel-title\">Original Graph (pre-downtile)</div>\n");
        html.push_str("<svg id=\"orig-svg\"></svg>\n</div>\n");

        html.push_str("</div>\n"); // close .panels

        // ================================================================
        // JavaScript
        // ================================================================
        // Phase → contexts mapping for JS
        let phase_ctxs_json: String = {
            let entries: Vec<String> = phases.iter().enumerate().map(|(pi, (name, ctxs))| {
                let ctx_arr: Vec<String> = ctxs.iter().map(|c| c.to_string()).collect();
                format!("[{},\"{}\",[{}]]", pi, name, ctx_arr.join(","))
            }).collect();
            format!("[{}]", entries.join(","))
        };

        let split_flag = if split_pg_by_phase { "true" } else { "false" };
        html.push_str(&format!(r##"<script>
const groupNids = {group_nids_json};
const nodeLabels = {node_labels_json};
const nodeGroup = {node_group_json};
const conns = {conns_json};
const nodeEdges = {node_edges_json};
const groupInfo = {group_info_json};
const origNodes = {orig_nodes_json};
const origEdges = {orig_edges_json};
const phaseCtxs = {phase_ctxs_json};
const splitByPhase = {split_flag};

const NS = 'http://www.w3.org/2000/svg';
const tileColors = {{IO:'#5B9BD5',PM:'#E6C833',CU:'#ED7D31',MM:'#B070CC'}};
const phaseBg = ['#dbeafe','#fef3c7','#dcfce7','#fce7f3','#e0e7ff'];
const ctxColors = ['#3b82f6','#f59e0b','#22c55e','#ec4899','#6366f1','#14b8a6','#f97316','#8b5cf6','#ef4444','#06b6d4'];

// ====== Dagre layout for packed-groups graph ======
function renderPgGraphSingle(svgEl, filterPhase) {{
  const g = new dagre.graphlib.Graph();
  g.setGraph({{ rankdir:'TB', nodesep:18, ranksep:50, marginx:20, marginy:20 }});
  g.setDefaultEdgeLabel(() => ({{}}));

  const gidSet = new Set();
  groupInfo.forEach(([gid, ty, phase, name, ctx]) => {{
    if (filterPhase !== undefined && phase !== filterPhase) return;
    const nids = groupNids[gid] || [];
    const w = Math.max(50, nids.length * 22 + 20);
    g.setNode('g'+gid, {{ width:w, height:40, gid, ty, phase, name, ctx, nids }});
    gidSet.add(gid);
  }});
  conns.forEach(([s,d,w]) => {{
    if (!gidSet.has(s) || !gidSet.has(d)) return;
    g.setEdge('g'+s, 'g'+d, {{ weight:w, sctx:groupInfo[s][4], dctx:groupInfo[d][4] }});
  }});

  dagre.layout(g);

  const graph = g.graph();
  svgEl.setAttribute('width', graph.width + 40);
  svgEl.setAttribute('height', graph.height + 40);
  svgEl.setAttribute('viewBox', `0 0 ${{graph.width+40}} ${{graph.height+40}}`);

  const suffix = filterPhase !== undefined ? '-p'+filterPhase : '';
  svgEl.innerHTML = `<defs>
    <marker id="pg-arrow${{suffix}}" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#64748b"/></marker>
    <marker id="pg-arrow-cross${{suffix}}" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#ef4444"/></marker>
  </defs>`;

  g.edges().forEach((e,i) => {{
    const ed = g.edge(e);
    const pts = ed.points;
    const d = pts.map((p,j) => (j===0?'M':'L')+p.x.toFixed(1)+','+p.y.toFixed(1)).join(' ');
    const cross = ed.sctx !== ed.dctx;
    const path = document.createElementNS(NS,'path');
    path.setAttribute('d', d);
    path.setAttribute('fill','none');
    path.setAttribute('stroke', cross ? '#ef4444' : '#64748b');
    path.setAttribute('stroke-width', cross ? '2' : '1.2');
    path.setAttribute('opacity', cross ? '0.6' : '0.35');
    path.setAttribute('marker-end', cross ? `url(#pg-arrow-cross${{suffix}})` : `url(#pg-arrow${{suffix}})`);
    path.classList.add('pg-edge');
    path.dataset.src = e.v.slice(1);
    path.dataset.dst = e.w.slice(1);
    path.dataset.sctx = ed.sctx;
    path.dataset.dctx = ed.dctx;
    svgEl.appendChild(path);
  }});

  g.nodes().forEach(id => {{
    const n = g.node(id);
    const x = n.x - n.width/2, y = n.y - n.height/2;
    const bg = phaseBg[n.phase] || '#f5f5f5';
    const color = tileColors[n.ty] || '#888';

    const grp = document.createElementNS(NS,'g');
    grp.classList.add('pg-group');
    grp.dataset.gid = n.gid;
    grp.dataset.ctx = n.ctx;

    const rect = document.createElementNS(NS,'rect');
    rect.classList.add('grp-bg');
    rect.setAttribute('x',x); rect.setAttribute('y',y);
    rect.setAttribute('width',n.width); rect.setAttribute('height',n.height);
    rect.setAttribute('rx','6'); rect.setAttribute('fill',bg);
    rect.setAttribute('stroke',color); rect.setAttribute('stroke-width','1.5');
    grp.appendChild(rect);

    const lbl = document.createElementNS(NS,'text');
    lbl.setAttribute('x',x+4); lbl.setAttribute('y',y+12);
    lbl.setAttribute('font-size','9'); lbl.setAttribute('font-weight','600');
    lbl.setAttribute('fill','#444'); lbl.setAttribute('pointer-events','none');
    lbl.textContent = `g${{n.gid}} (${{n.ty}})`;
    grp.appendChild(lbl);

    const nids = n.nids;
    const sp = 20, pad = 10;
    nids.forEach((nid, i) => {{
      const cx = x + pad + i*sp + sp/2;
      const cy = n.y + 6;
      const c = document.createElementNS(NS,'circle');
      c.setAttribute('cx',cx); c.setAttribute('cy',cy); c.setAttribute('r','8');
      c.setAttribute('fill',color); c.setAttribute('stroke','#444'); c.setAttribute('stroke-width','1');
      const t = document.createElementNS(NS,'text');
      t.setAttribute('x',cx); t.setAttribute('y',cy+3);
      t.setAttribute('text-anchor','middle'); t.setAttribute('font-size','7');
      t.setAttribute('fill','#333'); t.setAttribute('pointer-events','none');
      t.textContent = nid;
      const ng = document.createElementNS(NS,'g');
      ng.classList.add('pg-node');
      ng.dataset.nid = nid; ng.dataset.gid = n.gid;
      ng.appendChild(c); ng.appendChild(t);
      grp.appendChild(ng);
    }});

    svgEl.appendChild(grp);
  }});
}}

function renderPgGraph() {{
  if (splitByPhase) {{
    document.querySelectorAll('.pg-svg-phase').forEach(svg => {{
      const pi = +svg.dataset.phase;
      renderPgGraphSingle(svg, pi);
    }});
  }} else {{
    renderPgGraphSingle(document.getElementById('pg-svg'));
  }}
}}

// ====== Dagre layout for original pre-downtile graph ======
function renderOrigGraph() {{
  const g = new dagre.graphlib.Graph();
  g.setGraph({{ rankdir:'TB', nodesep:16, ranksep:40, marginx:20, marginy:20 }});
  g.setDefaultEdgeLabel(() => ({{}}));

  origNodes.forEach(([id, label, ctx]) => {{
    g.setNode('n'+id, {{ width:32, height:32, id, label, ctx }});
  }});
  origEdges.forEach(([s,d]) => {{
    g.setEdge('n'+s, 'n'+d, {{ sctx: origNodes[s][2], dctx: origNodes[d][2] }});
  }});

  dagre.layout(g);

  const svg = document.getElementById('orig-svg');
  const graph = g.graph();
  svg.setAttribute('width', graph.width + 40);
  svg.setAttribute('height', graph.height + 40);
  svg.setAttribute('viewBox', `0 0 ${{graph.width+40}} ${{graph.height+40}}`);

  svg.innerHTML = `<defs>
    <marker id="orig-arrow" viewBox="0 0 10 6" refX="10" refY="3" markerWidth="7" markerHeight="5" orient="auto-start-reverse"><path d="M0,0 L10,3 L0,6z" fill="#64748b"/></marker>
  </defs>`;

  // Edges
  g.edges().forEach(e => {{
    const ed = g.edge(e);
    const pts = ed.points;
    const d = pts.map((p,j) => (j===0?'M':'L')+p.x.toFixed(1)+','+p.y.toFixed(1)).join(' ');
    const cross = ed.sctx !== ed.dctx;
    const path = document.createElementNS(NS,'path');
    path.setAttribute('d', d);
    path.setAttribute('fill','none');
    path.setAttribute('stroke', cross ? '#ef4444' : '#94a3b8');
    path.setAttribute('stroke-width', cross ? '1.5' : '1');
    path.setAttribute('opacity', cross ? '0.5' : '0.3');
    path.setAttribute('marker-end','url(#orig-arrow)');
    path.classList.add('orig-edge');
    path.dataset.src = e.v.slice(1);
    path.dataset.dst = e.w.slice(1);
    path.dataset.sctx = ed.sctx;
    path.dataset.dctx = ed.dctx;
    svg.appendChild(path);
  }});

  // Nodes
  g.nodes().forEach(id => {{
    const n = g.node(id);
    const color = ctxColors[n.ctx] || '#888';
    const ng = document.createElementNS(NS,'g');
    ng.classList.add('orig-node');
    ng.dataset.nid = n.id; ng.dataset.ctx = n.ctx; ng.dataset.label = n.label;
    const c = document.createElementNS(NS,'circle');
    c.setAttribute('cx',n.x); c.setAttribute('cy',n.y); c.setAttribute('r','12');
    c.setAttribute('fill',color); c.setAttribute('stroke','#444'); c.setAttribute('stroke-width','1');
    c.setAttribute('opacity','0.85');
    const t = document.createElementNS(NS,'text');
    t.setAttribute('x',n.x); t.setAttribute('y',n.y+3);
    t.setAttribute('text-anchor','middle'); t.setAttribute('font-size','7');
    t.setAttribute('fill','#333'); t.setAttribute('pointer-events','none');
    t.textContent = n.id;
    ng.appendChild(c); ng.appendChild(t);
    svg.appendChild(ng);
  }});
}}

renderPgGraph();
renderOrigGraph();

// ====== Elements (queried after dagre render) ======
const tip = document.getElementById('tooltip');
const fabCells = document.querySelectorAll('.fab-cell');
const fabEdges = document.querySelectorAll('.fab-edge');
const pgGroups = document.querySelectorAll('.pg-group');
const pgEdges = document.querySelectorAll('.pg-edge');
const pgNodes = document.querySelectorAll('.pg-node');
const origNodeEls = document.querySelectorAll('.orig-node');
const origEdgeEls = document.querySelectorAll('.orig-edge');
const ctxChecks = document.querySelectorAll('.ctx-chk');
const crossCheck = document.getElementById('chk-cross');
const phaseSel = document.getElementById('phase-sel');

// ------ Phase selector ------
phaseSel.addEventListener('change', () => {{
  const val = phaseSel.value;
  if (val === 'all') {{
    ctxChecks.forEach(cb => {{ cb.checked = true; }});
  }} else {{
    const pi = +val;
    const phaseInfo = phaseCtxs[pi];
    if (!phaseInfo) return;
    const ctxSet = new Set(phaseInfo[2]);
    ctxChecks.forEach(cb => {{ cb.checked = ctxSet.has(+cb.value); }});
  }}
  applyFilter();
}});

// ------ Context filter ------
function getVisibleCtxs() {{
  const s = new Set();
  ctxChecks.forEach(cb => {{ if (cb.checked) s.add(+cb.value); }});
  return s;
}}

function applyFilter() {{
  const vis = getVisibleCtxs();
  const crossOnly = crossCheck.checked;

  const allCtxChecked = ctxChecks.length > 0 && [...ctxChecks].every(cb => cb.checked);
  fabCells.forEach(el => {{
    el.classList.remove('cell-inactive','cell-active','cell-shared');
    const ctxs = el.dataset.ctxs.split(',').filter(s=>s).map(Number);
    if (ctxs.length === 0 || allCtxChecked) return;  // empty tile or all selected
    const matchCtxs = ctxs.filter(c => vis.has(c));
    const otherCtxs = ctxs.filter(c => !vis.has(c));
    if (matchCtxs.length === 0) {{
      el.classList.add('cell-inactive');
    }} else {{
      el.classList.add('cell-active');
      if (otherCtxs.length > 0) el.classList.add('cell-shared');
    }}
  }});
  fabEdges.forEach(el => {{
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    let show = vis.has(sc) && vis.has(dc);
    if (crossOnly) show = show && (sc !== dc);
    el.classList.toggle('hidden', !show);
  }});
  pgGroups.forEach(el => {{
    const ctx = +el.dataset.ctx;
    el.classList.toggle('grp-dim', !allCtxChecked && !vis.has(ctx));
  }});
  pgEdges.forEach(el => {{
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    let show = vis.has(sc) && vis.has(dc);
    if (crossOnly) show = show && (sc !== dc);
    el.classList.toggle('edge-dim', !allCtxChecked && !show);
  }});
  origNodeEls.forEach(el => {{
    const ctx = +el.dataset.ctx;
    el.classList.toggle('node-dim', !allCtxChecked && !vis.has(ctx));
  }});
  origEdgeEls.forEach(el => {{
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    let show = vis.has(sc) && vis.has(dc);
    if (crossOnly) show = show && (sc !== dc);
    el.classList.toggle('edge-dim', !allCtxChecked && !show);
  }});
}}
ctxChecks.forEach(cb => cb.addEventListener('change', () => {{
  phaseSel.value = 'all';
  applyFilter();
}}));
crossCheck.addEventListener('change', applyFilter);

// ------ Sticky click + hover highlighting ------
let stickyType = null;  // 'group' or 'origCtx'
let stickyId = null;    // group id or context id

function clearClasses() {{
  fabCells.forEach(el => el.classList.remove('cell-dim','cell-inactive','cell-active','cell-shared'));
  fabEdges.forEach(el => el.classList.remove('edge-highlight','edge-dim'));
  pgGroups.forEach(el => el.classList.remove('grp-highlight','grp-dim'));
  pgEdges.forEach(el => el.classList.remove('edge-highlight','edge-dim'));
  pgNodes.forEach(el => el.classList.remove('node-highlight','node-dim'));
  origNodeEls.forEach(el => el.classList.remove('node-highlight','node-dim'));
  origEdgeEls.forEach(el => el.classList.remove('edge-highlight','edge-dim'));
  tip.style.display = 'none';
}}

function clearHighlight() {{
  if (stickyType) return;  // don't clear while sticky
  clearClasses();
}}

function reapplySticky() {{
  if (!stickyType) return;
  clearClasses();
  if (stickyType === 'group') highlightGroup(stickyId);
  else if (stickyType === 'origCtx') highlightOrigCtx(stickyId);
}}

// Click on background clears sticky
document.addEventListener('click', e => {{
  if (stickyType && !e.target.closest('.fab-cell,.pg-group,.pg-node,.orig-node')) {{
    stickyType = null; stickyId = null;
    clearClasses();
  }}
}});

function highlightGroup(gid) {{
  const connectedGids = new Set();
  conns.forEach(([s,d]) => {{
    if (s === gid) connectedGids.add(d);
    if (d === gid) connectedGids.add(s);
  }});

  fabCells.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const cellGids = el.dataset.gids.split(',').filter(s=>s).map(Number);
    const hit = cellGids.some(g => g === gid);
    const conn = cellGids.some(g => connectedGids.has(g));
    if (!hit && !conn) el.classList.add('cell-dim');
  }});
  fabEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (s === gid || d === gid) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  pgGroups.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const g = +el.dataset.gid;
    if (g === gid) el.classList.add('grp-highlight');
    else if (!connectedGids.has(g)) el.classList.add('grp-dim');
  }});
  pgEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (s === gid || d === gid) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  const nids = new Set(groupNids[gid] || []);
  pgNodes.forEach(el => {{
    if (el.closest('.hidden')) return;
    const nid = +el.dataset.nid;
    if (nids.has(nid)) el.classList.add('node-highlight');
  }});

  const info = groupInfo.find(g => g[0] === gid);
  const ctx = info ? info[4] : -1;
  origNodeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    if (+el.dataset.ctx === ctx) el.classList.add('node-highlight');
    else el.classList.add('node-dim');
  }});
  origEdgeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    if (sc === ctx || dc === ctx) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
}}

function highlightOrigCtx(ctx) {{
  const matchingGids = new Set();
  groupInfo.forEach(([gid,,,,c]) => {{ if (c === ctx) matchingGids.add(gid); }});

  fabCells.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const cellGids = el.dataset.gids.split(',').filter(s=>s).map(Number);
    if (!cellGids.some(g => matchingGids.has(g))) el.classList.add('cell-dim');
  }});
  fabEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (matchingGids.has(s) || matchingGids.has(d)) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  pgGroups.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    if (matchingGids.has(+el.dataset.gid)) el.classList.add('grp-highlight');
    else el.classList.add('grp-dim');
  }});
  pgEdges.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const s = +el.dataset.src, d = +el.dataset.dst;
    if (matchingGids.has(s) || matchingGids.has(d)) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
  pgNodes.forEach(el => {{
    if (el.closest('.hidden')) return;
    if (matchingGids.has(+el.dataset.gid)) el.classList.add('node-highlight');
    else el.classList.add('node-dim');
  }});
  origNodeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    if (+el.dataset.ctx === ctx) el.classList.add('node-highlight');
    else el.classList.add('node-dim');
  }});
  origEdgeEls.forEach(el => {{
    if (el.classList.contains('hidden')) return;
    const sc = +el.dataset.sctx, dc = +el.dataset.dctx;
    if (sc === ctx || dc === ctx) el.classList.add('edge-highlight');
    else el.classList.add('edge-dim');
  }});
}}

function buildTooltip(gid) {{
  const info = groupInfo.find(g => g[0] === gid);
  if (!info) return '';
  const [, tileType, phase, name, ctx] = info;
  const nids = groupNids[gid] || [];
  const nodeList = nids.map(n => `  ${{n}}: ${{nodeLabels[n] || '?'}}`).join('\n');
  return `Group ${{gid}} (${{tileType}})\nTemplate: ${{name}}\nContext: ${{ctx}}\nPhase: ${{phase}}\n\nNodes (${{nids.length}}):\n${{nodeList}}`;
}}

function buildOrigTooltip(nid) {{
  const info = origNodes[nid];
  if (!info) return '';
  return `Node ${{info[0]}}\nType: ${{info[1]}}\nContext: ${{info[2]}}`;
}}

function attachHover(els, gidFn, stickyKind, tipFn) {{
  els.forEach(el => {{
    el.addEventListener('mouseenter', () => {{
      if (stickyType) return;  // don't hover while sticky
      const id = gidFn(el);
      if (id == null) return;
      if (tipFn) tipFn(id); else highlightGroup(id);
      tip.style.display = 'block';
    }});
    el.addEventListener('mousemove', e => {{
      tip.style.left = (e.clientX + 14) + 'px';
      tip.style.top = (e.clientY + 14) + 'px';
    }});
    el.addEventListener('mouseleave', () => {{
      if (!stickyType) clearClasses();
    }});
    el.addEventListener('click', e => {{
      e.stopPropagation();
      const id = gidFn(el);
      if (id == null) return;
      if (stickyType === stickyKind && stickyId === id) {{
        stickyType = null; stickyId = null;
        clearClasses();
      }} else {{
        stickyType = stickyKind; stickyId = id;
        clearClasses();
        if (tipFn) tipFn(id); else highlightGroup(id);
        tip.style.display = 'block';
      }}
    }});
  }});
}}

attachHover(fabCells, el => {{
  const gids = el.dataset.gids.split(',').filter(s=>s).map(Number);
  if (!gids.length) return null;
  tip.textContent = buildTooltip(gids[0]);
  return gids[0];
}}, 'group');
attachHover(pgGroups, el => {{
  const gid = +el.dataset.gid;
  tip.textContent = buildTooltip(gid);
  return gid;
}}, 'group');
attachHover(pgNodes, el => {{
  const gid = +el.dataset.gid;
  tip.textContent = buildTooltip(gid);
  return gid;
}}, 'group');
attachHover(origNodeEls, el => {{
  const ctx = +el.dataset.ctx;
  const nid = +el.dataset.nid;
  tip.textContent = buildOrigTooltip(nid);
  return ctx;
}}, 'origCtx', ctx => highlightOrigCtx(ctx));
</script>
</body></html>
"##));

        match std::fs::write(path, &html) {
            Ok(_) => println!("Phase graph HTML written to {path}"),
            Err(e) => eprintln!("Failed to write phase graph HTML: {e}"),
        }
    }

    /// Post-process a BSV file: for every AW_Linear config, comment out
    /// the io1 line and insert a Printer on the first available mu slot
    /// with the same input_idx.
    fn rewrite_aw_to_printer(path: &str) {
        let Ok(content) = std::fs::read_to_string(path) else { return; };
        let lines: Vec<&str> = content.lines().collect();
        let mut out: Vec<String> = Vec::with_capacity(lines.len());
        let mut i = 0;
        let mut rewrites = 0usize;
        while i < lines.len() {
            let line = lines[i];
            if line.contains("Tag_AW_Linear") {
                // Extract input_idx from the AW config
                let input_idx = line
                    .find("input_idx:")
                    .and_then(|start| {
                        let rest = &line[start + "input_idx:".len()..];
                        let trimmed = rest.trim_start();
                        let end = trimmed.find(|c: char| !c.is_ascii_digit()).unwrap_or(trimmed.len());
                        trimmed[..end].parse::<usize>().ok()
                    })
                    .unwrap_or(0);

                // Comment out the io1 AW line
                let indent = &line[..line.len() - line.trim_start().len()];
                out.push(format!(
                    "{}io1: tagged Invalid, // {}",
                    indent,
                    line.trim()
                ));
                i += 1;

                // Find next mu slot that is tagged Invalid and replace it
                let mut replaced_mu = false;
                while i < lines.len() {
                    let mline = lines[i];
                    if !replaced_mu && mline.contains("tagged Invalid /* no meta node") {
                        let mindent = &mline[..mline.len() - mline.trim_start().len()];
                        let field = mline.trim_start().split(':').next().unwrap_or("mu1");
                        out.push(format!(
                            "{}{}: tagged Valid (tagged Tag_Printer PrinterConfig {{input_idx: {}}}),",
                            mindent, field, input_idx
                        ));
                        replaced_mu = true;
                        i += 1;
                        continue;
                    }
                    if mline.contains("config_") && mline.contains("= Reconfigurable") {
                        break;
                    }
                    out.push(mline.to_string());
                    i += 1;
                }
                rewrites += 1;
            } else {
                out.push(line.to_string());
                i += 1;
            }
        }
        if rewrites > 0 {
            let _ = std::fs::write(path, out.join("\n") + "\n");
            println!("  AW→Printer rewrite: {rewrites} config(s) in {path}");
        }
    }

    // ========================== Fabric builder ==========================

    /// Build a fabric that satisfies tile-type demand, following the
    /// standard plasticine layout from `default_fabric`.
    ///
    /// Tile counts for `n_cols` column-pairs × `n_row_pairs` row-pairs:
    ///   CU = MMU = n_cols × n_row_pairs
    ///   PMU = n_cols × (2 × n_row_pairs + 1)
    ///   IO  = 2 × n_cols + n_row_pairs
    fn build_fabric(demand: &HashMap<TileType, usize>) -> CgraFabric {
        use TileType::*;
        let sw = Reserved;

        let need = |t: TileType| *demand.get(&t).unwrap_or(&0);

        let fits = |nc: usize, nr: usize| -> bool {
            nc * nr >= need(CU)
                && nc * nr >= need(MMU)
                && nc * (2 * nr + 1) >= need(PMU) + need(MU)
                && 2 * nc + nr >= need(IO)
        };

        let mut n_cols = 4usize;
        let mut n_row_pairs = 4usize;
        while !fits(n_cols, n_row_pairs) {
            if n_row_pairs <= n_cols {
                n_row_pairs += 1;
            } else {
                n_cols += 1;
            }
        }

        let width = 1 + 2 * n_cols;

        let mut top_io = vec![sw; width];
        for c in 0..n_cols {
            top_io[1 + 2 * c] = IO;
        }

        let mut bot_io = vec![sw; width];
        for c in 0..n_cols {
            let base = 1 + 2 * c;
            bot_io[base] = IO;
            bot_io[base + 1] = PMU;
        }

        let mut grid = vec![top_io];
        for _ in 0..n_row_pairs {
            let mut row_a = vec![IO; width];
            for c in 0..n_cols {
                let base = 1 + 2 * c;
                row_a[base] = MMU;
                row_a[base + 1] = PMU;
            }
            let mut row_b = vec![sw; width];
            for c in 0..n_cols {
                let base = 1 + 2 * c;
                row_b[base] = PMU;
                row_b[base + 1] = CU;
            }
            grid.push(row_a);
            grid.push(row_b);
        }
        grid.push(bot_io);

        let fabric = CgraFabric::new(grid);
        let counts = fabric.type_counts();
        println!(
            "Auto-sized fabric: {}×{} — CU={}, MMU={}, PMU={}, MU={}, IO={}",
            fabric.rows(), fabric.cols(),
            counts.get(&CU).unwrap_or(&0),
            counts.get(&MMU).unwrap_or(&0),
            counts.get(&PMU).unwrap_or(&0),
            counts.get(&MU).unwrap_or(&0),
            counts.get(&IO).unwrap_or(&0),
        );
        fabric
    }

    // ========================== Context marking ==========================

    /// Propagate protobuf `group_id` contexts to nodes that weren't
    /// directly created by a protobuf operation (e.g. nodes synthesized
    /// by EliminateStreamify or the downtiler).  Nodes that already have
    /// `meta.context` set (stamped during parsing) are kept; uncolored
    /// nodes inherit from their predecessors via BFS propagation.
    fn apply_protobuf_colors(
        nodes: &mut [Box<dyn Node>],
        _op_groups: &HashMap<u32, u32>,
    ) {
        propagate_contexts(nodes);

        // Assign placement_group
        for (idx, node) in nodes.iter_mut().enumerate() {
            node.get_meta_mut().placement_group = Some(idx);
        }
    }

    /// BFS-propagate contexts from already-colored nodes to uncolored ones
    /// via predecessor edges. Nodes that remain uncolored after propagation
    /// are left as `context = None` (caller decides the fallback).
    fn propagate_contexts(nodes: &mut [Box<dyn Node>]) {
        let n = nodes.len();
        let mut context: Vec<Option<usize>> = vec![None; n];

        for (idx, node) in nodes.iter().enumerate() {
            context[idx] = node.get_meta().context;
        }

        let mut channel_to_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
        for (idx, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() {
                channel_to_producer.insert(ch, idx);
            }
        }

        let mut changed = true;
        while changed {
            changed = false;
            for idx in 0..n {
                if context[idx].is_some() {
                    continue;
                }
                for ch in nodes[idx].get_inputs() {
                    if let Some(&pred) = channel_to_producer.get(&ch) {
                        if let Some(c) = context[pred] {
                            context[idx] = Some(c);
                            changed = true;
                            break;
                        }
                    }
                }
            }
        }

        let mut counts: HashMap<usize, usize> = HashMap::new();
        for (idx, node) in nodes.iter_mut().enumerate() {
            let ctx = context[idx].unwrap_or(0);
            let meta = node.get_meta_mut();
            meta.context = Some(ctx);
            *counts.entry(ctx).or_insert(0) += 1;
        }

        let mut sorted: Vec<_> = counts.into_iter().collect();
        sorted.sort_by_key(|&(ctx, _)| ctx);
        println!("Context propagation: {} nodes", n);
        for (ctx, cnt) in &sorted {
            println!("  context {ctx}: {cnt} nodes");
        }
    }

    /// Forward-propagate `out_shape` through the graph so that nodes created
    /// by post-downtile passes (SiluToExp, PartitionToTree, etc.) inherit
    /// their producer's downtiled iteration shape.
    fn propagate_out_shapes(nodes: &mut [Box<dyn Node>]) {
        use crate::hwsim::graph::tile::SymTileDim;

        let n = nodes.len();
        let mut shapes: Vec<Option<Vec<SymTileDim>>> = vec![None; n];

        for (idx, node) in nodes.iter().enumerate() {
            shapes[idx] = node.get_meta().out_shape.clone();
        }

        let mut channel_to_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
        for (idx, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() {
                channel_to_producer.insert(ch, idx);
            }
        }

        let mut changed = true;
        while changed {
            changed = false;
            for idx in 0..n {
                if shapes[idx].is_some() {
                    continue;
                }
                for ch in nodes[idx].get_inputs() {
                    if let Some(&pred) = channel_to_producer.get(&ch) {
                        if let Some(ref s) = shapes[pred] {
                            shapes[idx] = Some(s.clone());
                            changed = true;
                            break;
                        }
                    }
                }
            }
        }

        let mut propagated = 0usize;
        for (idx, node) in nodes.iter_mut().enumerate() {
            if node.get_meta().out_shape.is_none() {
                if let Some(ref s) = shapes[idx] {
                    node.get_meta_mut().out_shape = Some(s.clone());
                    propagated += 1;
                }
            }
        }
        println!("out_shape propagation: filled {} nodes", propagated);
    }

    // ============ Forward stream-shape propagation =====================

    /// Build a map from every output `ChannelID` to the tiled iteration
    /// shape of the stream flowing through it.  IO source nodes
    /// (`AddressReader`, `AddressReaderRef`, `RandomAddressReader`,
    /// `SelectGen`, `MetaDataGen`) seed the map; compute nodes propagate
    /// shapes forward using simple rules (shape-preserving for
    /// elementwise, rank-reducing for `AccumBigTile`, etc.).
    fn propagate_stream_shapes(
        graph: &[Box<dyn Node>],
    ) -> HashMap<dam::channel::ChannelID, Vec<crate::hwsim::graph::tile::SymTileDim>> {
        use crate::hwsim::graph::{nodes, tile::SymTileDim};
        use dam::channel::ChannelID;

        let mut shapes: HashMap<ChannelID, Vec<SymTileDim>> = HashMap::new();

        for _pass in 0..20 {
            let mut changed = false;
            for node in graph.iter() {
                let outputs = node.get_outputs();
                if outputs.iter().all(|o| shapes.contains_key(o)) {
                    continue;
                }

                // --- IO sources: seed from stored fields ---
                if let Some(ar) = node.as_any().downcast_ref::<nodes::AddressReader>() {
                    for o in &outputs {
                        changed |= shapes.insert(*o, ar.out_shape_tiled.clone()).is_none();
                    }
                    continue;
                }
                if let Some(ar) = node.as_any().downcast_ref::<nodes::AddressReaderRef>() {
                    for o in &outputs {
                        changed |= shapes.insert(*o, ar.out_shape_tiled.clone()).is_none();
                    }
                    continue;
                }
                if let Some(rar) = node.as_any().downcast_ref::<nodes::RandomAddressReader>() {
                    for o in &outputs {
                        changed |= shapes.insert(*o, rar.tensor_shape_tiled.clone()).is_none();
                    }
                    continue;
                }
                if let Some(sg) = node.as_any().downcast_ref::<nodes::SelectGen>() {
                    if let Some(ref ts) = sg.tensor_shape_tiled {
                        for o in &outputs { changed |= shapes.insert(*o, ts.clone()).is_none(); }
                    }
                    continue;
                }
                if let Some(md) = node.as_any().downcast_ref::<nodes::MetaDataGen>() {
                    if let Some(ref ts) = md.tensor_shape_tiled {
                        for o in &outputs { changed |= shapes.insert(*o, ts.clone()).is_none(); }
                    }
                    continue;
                }

                // --- AccumBigTile: `sum` loses `rank` inner dims ---
                if let Some(abt) = node.as_any().downcast_ref::<nodes::AccumBigTile>() {
                    if let Some(in_shape) = shapes.get(&abt.input_in).cloned() {
                        let r = abt.rank;
                        let sum_shape = if in_shape.len() > r {
                            in_shape[..in_shape.len() - r].to_vec()
                        } else {
                            vec![]
                        };
                        changed |= shapes.insert(abt.sum, sum_shape).is_none();
                        changed |= shapes.insert(abt.output_partial_sum, in_shape).is_none();
                    }
                    continue;
                }

                // --- Flatten: merge adjacent dimension at `ranks[0]` ---
                if let Some(fl) = node.as_any().downcast_ref::<nodes::Flatten>() {
                    if let Some(in_shape) = shapes.get(&fl.input).cloned() {
                        let mut out = in_shape;
                        if fl.ranks.len() == 1 {
                            let r = fl.ranks[0];
                            if r > 0 && r < out.len() {
                                let merged = out[r - 1].clone() * out[r].clone();
                                out[r - 1] = merged;
                                out.remove(r);
                            }
                        }
                        changed |= shapes.insert(fl.output, out).is_none();
                    }
                    continue;
                }

                // --- Default: pass first known input shape to all outputs ---
                let inputs = node.get_inputs();
                if let Some(in_shape) = inputs.iter().find_map(|i| shapes.get(i)).cloned() {
                    for o in &outputs {
                        changed |= shapes.insert(*o, in_shape.clone()).is_none();
                    }
                }
            }
            if !changed { break; }
        }

        shapes
    }

    // ========================== PnR pipeline ==========================

    fn run_pb_pnr(
        pb_file: &str,
        par_factor: usize,
        fabric: Option<CgraFabric>,
        split_contexts: bool,
    ) {
        run_pb_pnr_with_options(pb_file, par_factor, fabric, split_contexts, GraphLoadOptions::default())
    }

    fn run_pb_pnr_with_options(
        pb_file: &str,
        par_factor: usize,
        fabric: Option<CgraFabric>,
        split_contexts: bool,
        options: GraphLoadOptions,
    ) {
        let hardware_tile_size = 16;
        let base = pb_file.replace(".pb", "");
        let suffix = if split_contexts { "_ctx" } else { "" };
        let output_name = format!("{base}_p{par_factor}{suffix}");

        println!("\n========================================");
        println!("PB PnR: {pb_file}  par_factor={par_factor}  contexts={split_contexts}");
        println!("========================================");

        // Parse
        let mut nodes = if split_contexts {
            let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(pb_file, options);
            apply_protobuf_colors(&mut nodes, &op_groups);
            nodes
        } else {
            load_graph_before_downtile_with_options(pb_file, options)
        };

        DotGenerator::write_dot_graph(
            &nodes,
            None,
            &format!("{output_name}_pre_downtile.dot"),
            true,
        );
        println!("Pre-downtile: {} nodes", nodes.len());

        // Downtile
        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        println!("Post-downtile: {} nodes", graph.len());

        // Cleanup passes
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);

        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);

        if split_contexts {
            propagate_contexts(&mut graph);
        }

        DotGenerator::write_dot_graph(
            &graph,
            None,
            &format!("{output_name}_post_passes.dot"),
            true,
        );
        println!("Post-passes: {} nodes", graph.len());

        // Pack, then port-safe split *before* fabric sizing and placement so
        // placement indices match codegen group indices.
        let (nodes, packed_groups) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );
        let n_packed = packed_groups.len();
        let safe_packed = ensure_port_safe(&nodes, packed_groups);
        println!(
            "  Groups after port-safe splitting: {} (was {})",
            safe_packed.len(),
            n_packed
        );
        write_packing_dot(&output_name, &nodes, &safe_packed);
        write_packing_summary(&output_name, &safe_packed);

        // Fabric sizing
        let (groups, _) = placer::extract_problem(&nodes, &safe_packed);
        let fabric = fabric.unwrap_or_else(|| {
            if split_contexts {
                let (_, group_ctx) =
                    placer::build_co_location_from_contexts(&nodes, &safe_packed);
                let blocked =
                    placer::detect_cross_context_blocking(&nodes, &safe_packed, &group_ctx);

                let mut contexts: Vec<usize> = group_ctx.values().copied().collect();
                contexts.sort_unstable();
                contexts.dedup();

                let mut merged: HashMap<TileType, usize> = HashMap::new();
                for &ctx in &contexts {
                    let mut demand: HashMap<TileType, usize> = HashMap::new();
                    for g in &groups {
                        let is_primary = group_ctx.get(&g.id) == Some(&ctx);
                        let blocks_ctx = blocked.get(&g.id).map_or(false, |s| s.contains(&ctx));
                        if is_primary || blocks_ctx {
                            *demand.entry(g.tile_type).or_insert(0) += 1;
                        }
                    }
                    for (&ty, &cnt) in &demand {
                        let e = merged.entry(ty).or_insert(0);
                        *e = (*e).max(cnt);
                    }
                    println!("Context {ctx} demand: {:?}", demand);
                }
                println!("Per-context max tile demand: {:?}", merged);
                build_fabric(&merged)
            } else {
                let mut demand: HashMap<TileType, usize> = HashMap::new();
                for g in &groups { *demand.entry(g.tile_type).or_insert(0) += 1; }
                println!("Tile demand: {:?}", demand);
                build_fabric(&demand)
            }
        });

        // Place
        let placement = run_placement_with_fabric(
            &output_name,
            &nodes,
            &safe_packed,
            Some(fabric.clone()),
        );

        let (groups, connections) = placer::extract_problem(&nodes, &safe_packed);
        let final_fabric = placement.final_fabric.as_ref().unwrap_or(&fabric);
        placement.print_ascii(final_fabric, &groups);

        if split_contexts {
            let cluster = placer::cluster_membership_from_contexts(&nodes, &safe_packed);
            let (co_loc, group_ctx) =
                placer::build_co_location_from_contexts(&nodes, &safe_packed);
            let blocked =
                placer::detect_cross_context_blocking(&nodes, &safe_packed, &group_ctx);
            let problem = placer::PlacementProblem {
                fabric: final_fabric.clone(),
                groups: groups.clone(),
                connections,
                cluster_membership: cluster,
                co_location_sets: co_loc,
                group_context: group_ctx,
                blocked_contexts: blocked,
            };
            placement.write_dot_files(&format!("{output_name}_placement"), &problem);

            let title = format!("Placement — {output_name}");
            let notes = format!(
                "<p>Protobuf: <code>{pb_file}</code>, par_factor={par_factor}, tile={hardware_tile_size}, multi-context</p>"
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                final_fabric,
                &groups,
                &safe_packed,
                &nodes,
                &placement.state.pos,
                &problem.co_location_sets,
                &problem.group_context,
                &title,
                Some(&notes),
            );
        } else {
            let cluster_membership = placer::single_cluster(&groups);
            let problem = placer::PlacementProblem {
                fabric: final_fabric.clone(),
                groups: groups.clone(),
                connections,
                cluster_membership,
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };
            placement.write_dot_files(&format!("{output_name}_placement"), &problem);

            let title = format!("Placement — {output_name}");
            let notes = format!(
                "<p>Protobuf: <code>{pb_file}</code>, par_factor={par_factor}, tile={hardware_tile_size}</p>"
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                final_fabric,
                &groups,
                &safe_packed,
                &nodes,
                &placement.state.pos,
                &Vec::new(),
                &HashMap::new(),
                &title,
                Some(&notes),
            );
        }

        // Codegen (best-effort)
        let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            run_bluespec_codegen(
                &output_name,
                hardware_tile_size,
                &nodes,
                &safe_packed,
                Some(&placement.state.pos),
            );
        }));
        if let Err(e) = codegen_result {
            eprintln!("Codegen failed (non-fatal): {:?}", e);
        }

        println!("Done: {output_name}");
    }

    // ========================== Tests ==========================

    fn report_context_counts(label: &str, nodes: &[Box<dyn Node>]) {
        let mut counts: HashMap<usize, usize> = HashMap::new();
        for node in nodes {
            let ctx = node.get_meta().context.unwrap_or(0);
            *counts.entry(ctx).or_insert(0) += 1;
        }
        let mut sorted: Vec<_> = counts.into_iter().collect();
        sorted.sort_by_key(|&(ctx, _)| ctx);
        let total: usize = sorted.iter().map(|(_, c)| c).sum();
        println!("{label} ({total} total):");
        for (ctx, cnt) in &sorted {
            println!("  context {ctx}: {cnt} nodes");
        }
    }

    fn report_tile_demand(label: &str, nodes: &Vec<Box<dyn Node>>, packed_groups: &Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>) {
        let (groups, _) = placer::extract_problem(
            nodes,
            packed_groups,
        );
        let mut demand: HashMap<TileType, usize> = HashMap::new();
        for g in &groups {
            *demand.entry(g.tile_type).or_insert(0) += 1;
        }
        println!("{label}: {} groups — IO={}, MMU={}, PMU={}, CU={}, MU={}",
            groups.len(),
            demand.get(&TileType::IO).unwrap_or(&0),
            demand.get(&TileType::MMU).unwrap_or(&0),
            demand.get(&TileType::PMU).unwrap_or(&0),
            demand.get(&TileType::CU).unwrap_or(&0),
            demand.get(&TileType::MU).unwrap_or(&0),
        );
    }

    #[test]
    fn attention_layernorm_context_report() {
        let hardware_tile_size = 16;
        let par_factor = 1;

        let (mut nodes, op_groups) =
            load_graph_before_downtile_with_groups_and_options("examples/attention_layernorm.pb", GraphLoadOptions::default());
        apply_protobuf_colors(&mut nodes, &op_groups);
        report_context_counts("Pre-downtile", &nodes);

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        report_context_counts("Post-downtile (p1)", &graph);

        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);
        report_context_counts("Post-passes (p1)", &graph);

        // Pack the full graph once, then attribute groups to contexts
        let (all_nodes, all_packed) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );

        let (groups, _) = placer::extract_problem(&all_nodes, &all_packed);
        report_tile_demand("ALL contexts combined", &all_nodes, &all_packed);

        // Per-context demand: derive each packed group's context from its nodes
        let mut ctx_ids: Vec<usize> = Vec::new();
        let group_ctxs: Vec<usize> = all_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();
        ctx_ids.extend(group_ctxs.iter().copied());
        ctx_ids.sort_unstable();
        ctx_ids.dedup();

        println!("\nPer-context tile demand (after packing):");
        for &ctx in &ctx_ids {
            let mut demand: HashMap<TileType, usize> = HashMap::new();
            let mut n_groups = 0usize;
            for (gid, &gctx) in group_ctxs.iter().enumerate() {
                if gctx == ctx {
                    *demand.entry(groups[gid].tile_type).or_insert(0) += 1;
                    n_groups += 1;
                }
            }
            println!("  Context {ctx}: {n_groups} groups — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                demand.get(&TileType::IO).unwrap_or(&0),
                demand.get(&TileType::MMU).unwrap_or(&0),
                demand.get(&TileType::PMU).unwrap_or(&0),
                demand.get(&TileType::CU).unwrap_or(&0),
                demand.get(&TileType::MU).unwrap_or(&0),
            );
        }
    }

    #[test]
    fn attention_layernorm_dump_contexts() {
        let (mut nodes, op_groups) =
            load_graph_before_downtile_with_groups_and_options("examples/attention_layernorm.pb", GraphLoadOptions::default());
        apply_protobuf_colors(&mut nodes, &op_groups);
        println!("\n=== Pre-downtile node list with contexts ===");
        for (i, node) in nodes.iter().enumerate() {
            let ctx = node.get_meta().context.unwrap_or(999);
            let name = format!("{:?}", node);
            let short = name.split_whitespace().next().unwrap_or("?");
            println!("  node {:>3} | ctx {} | {}", node.get_id(), ctx, short);
        }
    }

    /// Run per-phase placement: group protobuf contexts into phases,
    /// then place each phase independently on the given fabric.
    ///
    /// Cross-phase blocking: groups that produce data consumed by a later
    /// phase must keep their fabric tile reserved.  We detect these,
    /// then for each later phase we mark those tile positions as Reserved
    /// on the fabric so the annealer cannot use them for native groups.
    fn run_phased_placement(
        pb_file: &str,
        par_factor: usize,
        phases: &[(&str, Vec<usize>)],
    ) {
        run_phased_placement_with_options(pb_file, par_factor, phases, GraphLoadOptions::default())
    }

    /// Path to the MoE 8-expert resource-sharing protobuf for phased pre-pack DF sim tests.
    ///
    /// Default: `examples/moe_8_expert_resource_sharing/graph.pb`.
    /// Set **`HWSIM_MOE_PHASED_DF_SIM_PB`** to a full path (e.g. SmallerMixtral `dyn_tile/graph_dyn_tile.pb`)
    /// to run the same pipeline against an external export.
    fn moe_8_expert_resource_sharing_pb_path_for_df_sim() -> String {
        std::env::var("HWSIM_MOE_PHASED_DF_SIM_PB").unwrap_or_else(|_| {
            "examples/moe_8_expert_resource_sharing/graph.pb".to_string()
        })
    }

    /// Same streaming graph as phased PnR tests (post tree passes, **before** `run_packing`),
    /// then attach and run the decoupled [`prepack_df_sim`] DAM program (no fabric placement, no Bluespec).
    ///
    /// When `apply_cross_phase_boundary_prelude` is false, skips pre-downtile
    /// `push_straddling_bufferize_to_consumer`, `push_straddling_broadcast_to_consumer`,
    /// and `insert_rank3_bufferize_at_phase_boundaries` (experiment / A-B).
    fn run_phased_hwsim_df_sim(
        pb_file: &str,
        par_factor: usize,
        phases: &[(&str, Vec<usize>)],
        options: GraphLoadOptions,
        apply_cross_phase_boundary_prelude: bool,
        cut_after_flatten_ids: Option<&[usize]>,
    ) {
        let hardware_tile_size = 16;

        println!("\n========================================");
        println!("Phased hwsim-df DAM (pre-pack): {pb_file}  par_factor={par_factor}");
        println!("========================================");

        let (mut nodes, op_groups) =
            load_graph_before_downtile_with_groups_and_options(pb_file, options);
        apply_protobuf_colors(&mut nodes, &op_groups);

        if apply_cross_phase_boundary_prelude {
            push_straddling_bufferize_to_consumer(&mut nodes, phases);
            push_straddling_broadcast_to_consumer(&mut nodes, phases);
            let n_r3 = insert_rank3_bufferize_at_phase_boundaries(&mut nodes, phases);
            println!(
                "Inserted {} rank-3 Bufferize nodes at phase boundaries (pre-downtile)",
                n_r3
            );
        } else {
            println!(
                "Skipped cross-phase boundary prelude (straddling Bufferize/Broadcast + rank-3 Bufferize insertion)"
            );
        }

        let base = pb_file.replace(".pb", "");
        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        {
            let dot_path = format!("{base}_p{par_factor}_phased_df_sim_post_downtile_only.dot");
            DotGenerator::write_dot_graph(&graph, None, &dot_path, false);
            println!("Strict post-downtile DOT → {dot_path}");
        }
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);

        propagate_contexts(&mut graph);
        println!("Post-passes (pre-pack): {} nodes", graph.len());
        {
            let dot_path = format!("{base}_p{par_factor}_phased_df_sim_prepack.dot");
            DotGenerator::write_dot_graph(&graph, None, &dot_path, false);
            println!("Pre-prepack graph (downtile + tree passes) DOT → {dot_path}");
        }

        let mut cut_ids: Vec<usize> = cut_after_flatten_ids
            .map(|s| s.to_vec())
            .unwrap_or_default();
        if let Ok(s) = std::env::var("HWSIM_PREPACK_DF_SIM_CUT_AFTER_FLATTEN_IDS") {
            let t = s.trim();
            if !t.is_empty() {
                cut_ids = t
                    .split(',')
                    .filter_map(|p| p.trim().parse().ok())
                    .collect();
            }
        }
        let reader_hex_base_dir =
            std::path::Path::new(pb_file).parent().map(|p| p.to_path_buf());
        let mut cfg = prepack_df_sim::PrepackDfSimConfig {
            reader_hex_base_dir,
            ..prepack_df_sim::PrepackDfSimConfig::default()
        };
        if !cut_ids.is_empty() {
            let (g, labels) =
                prepack_df_sim::cut_graph_after_flattens_with_printers(graph, &cut_ids);
            graph = g;
            cfg.df_printer_edge_labels = labels;
            println!(
                "Pre-pack graph after Flatten cut + printers: {} nodes (cut Flatten ids {:?})",
                graph.len(),
                cut_ids
            );
        }

        let mut pb = ProgramBuilder::default();
        prepack_df_sim::attach_prepack_df_simulation(&mut pb, &graph, cfg)
            .unwrap_or_else(|e| panic!("hwsim-df prepack attach failed: {e}"));

        // `run()` only finishes when every context exits (channels close / steady drain). The
        // pre-pack graph uses placeholder streams and often does not reach a quiescent state, so
        // we match [`prepack_df_sim`] docs: run only when explicitly opted in.
        let run_sim = std::env::var("HWSIM_PREPACK_DF_SIM_RUN")
            .map(|v| {
                let t = v.trim();
                !t.is_empty() && t != "0" && !t.eq_ignore_ascii_case("false")
            })
            .unwrap_or(false);
        if run_sim {
            match prepack_df_sim::run_prepack_df_simulation(pb) {
                Ok(Some(cycles)) => println!("hwsim-df simulation OK (elapsed_cycles={cycles})"),
                Ok(None) => println!("hwsim-df simulation OK (no cycle count)"),
                Err(e) => panic!("hwsim-df simulation failed: {e:?}"),
            }
        } else {
            println!(
                "hwsim-df simulation skipped (set HWSIM_PREPACK_DF_SIM_RUN=1 to run; may not terminate)"
            );
        }
    }

    fn run_phased_placement_with_options(
        pb_file: &str,
        par_factor: usize,
        phases: &[(&str, Vec<usize>)],
        options: GraphLoadOptions,
    ) {
        use std::collections::HashSet;

        let hardware_tile_size = 16;
        let base = pb_file.replace(".pb", "");

        println!("\n========================================");
        println!("Phased PnR: {pb_file}  par_factor={par_factor}");
        println!("========================================");

        let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(pb_file, options);
        apply_protobuf_colors(&mut nodes, &op_groups);

        push_straddling_bufferize_to_consumer(&mut nodes, &phases);
        push_straddling_broadcast_to_consumer(&mut nodes, &phases);
        let n_r3 = insert_rank3_bufferize_at_phase_boundaries(&mut nodes, &phases);
        println!("Inserted {} rank-3 Bufferize nodes at phase boundaries (pre-downtile)", n_r3);

        let pre_dt = PreDowntileGraph::extract(&nodes);

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);

        propagate_contexts(&mut graph);
        println!("Post-passes: {} nodes", graph.len());

        {
            let dot_path = format!("{base}_p{par_factor}_post_passes.dot");
            DotGenerator::write_dot_graph(&graph, None, &dot_path, false);
            println!("Post-downtile DOT written to {dot_path}");
        }

        {
            use crate::hwsim::graph::nodes::Bufferize;
            let mut buf_per_ctx: HashMap<usize, usize> = HashMap::new();
            let mut total_per_ctx: HashMap<usize, usize> = HashMap::new();
            for node in &graph {
                let ctx = node.get_meta().context.unwrap_or(0);
                *total_per_ctx.entry(ctx).or_default() += 1;
                if node.as_any().downcast_ref::<Bufferize>().is_some() {
                    *buf_per_ctx.entry(ctx).or_default() += 1;
                }
            }
            println!("\nNode counts per context (post-downtile, pre-placement):");
            let mut ctxs: Vec<usize> = total_per_ctx.keys().copied().collect();
            ctxs.sort();
            for ctx in ctxs {
                let phase_name = phases.iter()
                    .find(|(_, cs)| cs.contains(&ctx))
                    .map(|(n, _)| *n)
                    .unwrap_or("(unassigned)");
                println!("  ctx {ctx} (phase {phase_name}): {} total, {} Bufferize",
                    total_per_ctx[&ctx],
                    buf_per_ctx.get(&ctx).copied().unwrap_or(0));
            }
        }

        let (all_nodes, packed_groups) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );
        let n_packed = packed_groups.len();
        let safe_packed = ensure_port_safe(&all_nodes, packed_groups);
        println!(
            "  Groups after port-safe splitting: {} (was {})",
            safe_packed.len(),
            n_packed
        );

        let (groups, connections) = placer::extract_problem(&all_nodes, &safe_packed);

        let group_ctxs: Vec<usize> = safe_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();

        let group_context_map: HashMap<usize, usize> = group_ctxs.iter()
            .enumerate()
            .map(|(gid, &ctx)| (gid, ctx))
            .collect();

        let cross_blocked = placer::detect_cross_context_blocking(
            &all_nodes, &safe_packed, &group_context_map,
        );

        // Map context → phase index
        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (phase_idx, (_, ctx_set)) in phases.iter().enumerate() {
            for &ctx in ctx_set {
                ctx_to_phase.insert(ctx, phase_idx);
            }
        }

        // blocked_in_phase[global_group_id] = set of phase indices it blocks
        let mut blocked_in_phase: HashMap<usize, HashSet<usize>> = HashMap::new();
        for (&gid, blocked_ctxs) in &cross_blocked {
            let home_phase = ctx_to_phase.get(&group_ctxs[gid]).copied();
            for &bctx in blocked_ctxs {
                if let Some(&bphase) = ctx_to_phase.get(&bctx) {
                    if Some(bphase) != home_phase {
                        blocked_in_phase.entry(gid).or_default().insert(bphase);
                    }
                }
            }
        }

        let n_blocking = blocked_in_phase.len();
        if n_blocking > 0 {
            println!("\nCross-phase blocking: {n_blocking} groups produce data for a later phase");
            for (&gid, phase_set) in &blocked_in_phase {
                let phase_names: Vec<&str> = phase_set.iter()
                    .map(|&pi| phases[pi].0)
                    .collect();
                println!("  group {gid} ({:?}, ctx {}) blocks tiles in phases {:?}",
                    groups[gid].tile_type, group_ctxs[gid], phase_names);
            }
        }

        report_tile_demand("ALL contexts combined", &all_nodes, &safe_packed);

        // Compute per-phase max tile demand including backward-blocking
        // reservations, so the fabric is large enough for every phase.
        let mut max_demand: HashMap<TileType, usize> = HashMap::new();
        for (phase_idx, (_, ctx_set)) in phases.iter().enumerate() {
            // Native groups in this phase
            let mut phase_demand: HashMap<TileType, usize> = HashMap::new();
            for (gid, gi) in groups.iter().enumerate() {
                if ctx_set.contains(&group_ctxs[gid]) {
                    *phase_demand.entry(gi.tile_type).or_default() += 1;
                }
            }
            // Add backward-blocking groups that need reserved tiles in
            // this phase (their home phase runs later, but they block
            // into this phase and consume a tile of their type).
            for (&gid, bphases) in &blocked_in_phase {
                if !bphases.contains(&phase_idx) { continue; }
                let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                if home_pi <= phase_idx { continue; } // forward — already placed, handled by carryover
                *phase_demand.entry(groups[gid].tile_type).or_default() += 1;
            }
            // Forward-blocking carryover tiles from earlier phases
            for (&gid, bphases) in &blocked_in_phase {
                if !bphases.contains(&phase_idx) { continue; }
                let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                if home_pi >= phase_idx { continue; } // backward or same
                if ctx_set.contains(&group_ctxs[gid]) { continue; } // native
                *phase_demand.entry(groups[gid].tile_type).or_default() += 1;
            }
            for (&ty, &cnt) in &phase_demand {
                let e = max_demand.entry(ty).or_default();
                if cnt > *e { *e = cnt; }
            }
        }
        println!("Per-phase max tile demand (incl. carryover): {:?}", max_demand);

        let fabric = placer::default_fabric();

        // Print group context distribution for debugging
        let mut ctx_dist: HashMap<usize, usize> = HashMap::new();
        for &c in &group_ctxs { *ctx_dist.entry(c).or_default() += 1; }
        let mut ctx_dist_sorted: Vec<_> = ctx_dist.into_iter().collect();
        ctx_dist_sorted.sort_by_key(|&(c,_)| c);
        println!("Group context distribution: {:?}", ctx_dist_sorted);

        // Track placed positions across phases: global group id → (row, col)
        let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();

        // Pre-place backward-blocking groups: groups whose home phase runs
        // AFTER the phase they block into.  We greedily assign them a
        // fabric tile of the correct type so every phase can reserve it.
        let mut pre_placed: HashSet<usize> = HashSet::new();
        {
            let mut tiles_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
            for r in 0..fabric.rows() {
                for c in 0..fabric.cols() {
                    let ty = fabric.tile_type_at(r, c);
                    if ty != TileType::Reserved {
                        tiles_by_type.entry(ty).or_default().push((r, c));
                    }
                }
            }
            let mut used_positions: HashSet<(usize, usize)> = HashSet::new();

            let mut backward_groups: Vec<usize> = blocked_in_phase.iter()
                .filter(|(&gid, phs)| {
                    let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                    phs.iter().any(|&bpi| bpi < home_pi)
                })
                .map(|(&gid, _)| gid)
                .collect();
            backward_groups.sort_unstable();

            if !backward_groups.is_empty() {
                println!("\nPre-placing {} backward-blocking groups:", backward_groups.len());
            }
            for &gid in &backward_groups {
                let ty = groups[gid].tile_type;
                let avail = tiles_by_type.get(&ty).expect("no tiles of required type");
                let pos = avail.iter()
                    .find(|&&p| !used_positions.contains(&p))
                    .expect("ran out of tiles for backward-blocking group");
                used_positions.insert(*pos);
                placed_positions.insert(gid, *pos);
                pre_placed.insert(gid);
                println!("  g{gid} ({:?}, ctx {}) → ({},{})",
                    ty, group_ctxs[gid], pos.0, pos.1);
            }
        }

        for (phase_idx, (phase_name, ctx_set)) in phases.iter().enumerate() {
            // Groups native to this phase
            let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                .filter(|(_, &c)| ctx_set.contains(&c))
                .map(|(i, _)| i)
                .collect();

            // Groups that block into this phase (from any other phase)
            let carryover_indices: Vec<usize> = blocked_in_phase.iter()
                .filter(|(_, phs)| phs.contains(&phase_idx))
                .map(|(&gid, _)| gid)
                .filter(|gid| !native_indices.contains(gid))
                .collect();

            // Pre-placed groups native to this phase: their positions are
            // fixed; we must include them but seed them at the known position.
            let pre_placed_native: Vec<usize> = native_indices.iter()
                .filter(|gid| pre_placed.contains(gid))
                .copied()
                .collect();

            println!("  Native groups: {} (contexts: {:?})", native_indices.len(), ctx_set);
            if !pre_placed_native.is_empty() {
                println!("  Pre-placed native groups in this phase: {:?}", pre_placed_native);
            }
            if native_indices.is_empty() {
                println!("\nPhase '{phase_name}': no native groups, skipping");
                continue;
            }

            // Build a fabric copy: reserve carry-over tiles AND pre-placed
            // groups from other phases.
            let mut phase_fabric = fabric.clone();
            let mut reserved_positions: Vec<(usize, usize, TileType)> = Vec::new();

            // Reserve tiles for carryover groups (already placed in earlier phases)
            for &old_id in &carryover_indices {
                if let Some(&(r, c)) = placed_positions.get(&old_id) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }

            // Reserve tiles for pre-placed groups that affect THIS phase:
            // - Groups native to this phase: reserve tile so annealer avoids it
            // - Groups that block INTO this phase: reserve tile to prevent conflicts
            // Don't reserve tiles for groups in unrelated phases (they're
            // time-multiplexed and don't share the physical configuration).
            for &gid in &pre_placed {
                let dominated = native_indices.contains(&gid)
                    || blocked_in_phase.get(&gid).map_or(false, |phs| phs.contains(&phase_idx));
                if !dominated { continue; }
                if let Some(&(r, c)) = placed_positions.get(&gid) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }

            // Exclude pre-placed groups from the annealer's group set.
            // Their positions are already fixed.
            let annealer_indices: Vec<usize> = native_indices.iter()
                .filter(|gid| !pre_placed.contains(gid))
                .copied()
                .collect();

            // Build placement sub-problem with only non-pre-placed native groups
            let old_to_new: HashMap<usize, usize> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| (old_id, new_id))
                .collect();

            let phase_groups: Vec<placer::GroupInfo> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| placer::GroupInfo {
                    id: new_id,
                    tile_type: groups[old_id].tile_type,
                })
                .collect();

            let phase_connections: Vec<placer::Connection> = connections.iter()
                .filter_map(|c| {
                    if let (Some(&src), Some(&dst)) = (old_to_new.get(&c.src), old_to_new.get(&c.dst)) {
                        Some(placer::Connection { src, dst, weight: c.weight })
                    } else {
                        None
                    }
                })
                .collect();

            let mut native_demand: HashMap<TileType, usize> = HashMap::new();
            for g in &phase_groups {
                *native_demand.entry(g.tile_type).or_insert(0) += 1;
            }

            let mut carry_demand: HashMap<TileType, usize> = HashMap::new();
            for &(_, _, orig_ty) in &reserved_positions {
                *carry_demand.entry(orig_ty).or_insert(0) += 1;
            }

            println!("\n--- Phase '{phase_name}' (contexts {:?}) ---", ctx_set);
            println!("  Native: {} groups ({} for annealer, {} pre-placed) — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                native_indices.len(), annealer_indices.len(), pre_placed_native.len(),
                native_demand.get(&TileType::IO).unwrap_or(&0),
                native_demand.get(&TileType::MMU).unwrap_or(&0),
                native_demand.get(&TileType::PMU).unwrap_or(&0),
                native_demand.get(&TileType::CU).unwrap_or(&0),
                native_demand.get(&TileType::MU).unwrap_or(&0),
            );
            if !carryover_indices.is_empty() {
                println!("  Carry-over (tiles reserved from earlier phases): {} tiles — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                    reserved_positions.len(),
                    carry_demand.get(&TileType::IO).unwrap_or(&0),
                    carry_demand.get(&TileType::MMU).unwrap_or(&0),
                    carry_demand.get(&TileType::PMU).unwrap_or(&0),
                    carry_demand.get(&TileType::CU).unwrap_or(&0),
                    carry_demand.get(&TileType::MU).unwrap_or(&0),
                );
            }

            // Verify native groups fit on the reduced fabric
            let reduced_counts = phase_fabric.type_counts();
            let mut fits = true;
            for (&ty, &need) in &native_demand {
                if ty == TileType::Reserved { continue; }
                let have = reduced_counts.get(&ty).copied().unwrap_or(0);
                if have < need {
                    println!("  WARNING: Reduced fabric has {} {:?} tiles but phase needs {}!", have, ty, need);
                    fits = false;
                }
            }
            if !fits {
                println!("  SKIPPING — phase doesn't fit on reduced fabric");
                continue;
            }

            let output_name = format!("{base}_p{par_factor}_phase_{phase_name}");

            let cluster_membership = placer::single_cluster(&phase_groups);
            let problem = placer::PlacementProblem {
                fabric: phase_fabric.clone(),
                groups: phase_groups.clone(),
                connections: phase_connections,
                cluster_membership,
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };

            let config = placer::AnnealConfig {
                fixed_fabric: true,
                ..Default::default()
            };
            let result = placer::anneal_with_config(&problem, &config);

            result.write_dot_files(&format!("{output_name}_placement"), &problem);
            result.print_ascii(&phase_fabric, &phase_groups);

            // Record positions for annealer-placed groups
            for &old_id in &annealer_indices {
                let new_id = old_to_new[&old_id];
                if let Some(&pos) = result.state.pos.get(&new_id) {
                    placed_positions.insert(old_id, pos);
                }
            }
            // Pre-placed native groups already have positions in placed_positions

            let phase_packed: Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)> =
                native_indices.iter().map(|&old_id| safe_packed[old_id].clone()).collect();

            let title = format!("Phase '{phase_name}' — {output_name}");
            let notes = format!(
                "<p>Contexts: {:?}, par_factor={par_factor}, carry-over tiles reserved: {}</p>",
                ctx_set, reserved_positions.len()
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                &phase_fabric,
                &phase_groups,
                &phase_packed,
                &all_nodes,
                &result.state.pos,
                &Vec::new(),
                &HashMap::new(),
                &title,
                Some(&notes),
            );

            println!("  Final cost: {:.2}", result.cost);
            println!("  Output: {output_name}");
        }

        // === Cross-context position verification ===
        println!("\n=== Cross-phase blocking verification ===");
        let mut issues = 0usize;
        for (&gid, phase_set) in &blocked_in_phase {
            let home_ctx = group_ctxs[gid];
            let home_pi = ctx_to_phase.get(&home_ctx).copied().unwrap_or(usize::MAX);
            let pos = placed_positions.get(&gid);
            let tile_ty = pos.map(|&(r, c)| fabric.tile_type_at(r, c));
            println!("  g{gid} ({:?}, ctx {home_ctx}, phase {}={:?}) placed at {:?} (tile {:?}) — blocks phases {:?}",
                groups[gid].tile_type, home_pi,
                if home_pi < phases.len() { phases[home_pi].0 } else { "?" },
                pos, tile_ty,
                phase_set.iter().map(|&pi| format!("{}={}", pi, phases[pi].0)).collect::<Vec<_>>());

            if let Some(&(r, c)) = pos {
                let ft = fabric.tile_type_at(r, c);
                if ft != groups[gid].tile_type {
                    println!("    *** TILE MISMATCH: group {:?} on {:?} tile", groups[gid].tile_type, ft);
                    issues += 1;
                }
                // Check if reservation actually happened for blocked phases
                for &blocked_pi in phase_set {
                    if blocked_pi > home_pi {
                        // Forward: home runs before blocked phase → reservation works
                        println!("    phase {blocked_pi}={}: tile ({r},{c}) reserved ✓ (forward carryover)",
                            phases[blocked_pi].0);
                    } else if pre_placed.contains(&gid) {
                        println!("    phase {blocked_pi}={}: tile ({r},{c}) pre-placed ✓ (backward, reserved in blocked phase)",
                            phases[blocked_pi].0);
                    } else {
                        println!("    phase {blocked_pi}={}: *** BACKWARD dependency — home phase {} runs after blocked phase {}, tile NOT reserved!",
                            phases[blocked_pi].0, home_pi, blocked_pi);
                        issues += 1;
                    }
                }
            } else {
                println!("    *** NOT PLACED");
                issues += 1;
            }
        }

        // Verify all cross-phase edges have both endpoints placed
        for conn in &connections {
            let src_ctx = group_ctxs[conn.src];
            let dst_ctx = group_ctxs[conn.dst];
            if src_ctx == dst_ctx { continue; }
            let src_phase = ctx_to_phase.get(&src_ctx);
            let dst_phase = ctx_to_phase.get(&dst_ctx);
            if src_phase == dst_phase { continue; }
            let src_pos = placed_positions.get(&conn.src);
            let dst_pos = placed_positions.get(&conn.dst);
            if src_pos.is_none() || dst_pos.is_none() {
                println!("  *** Cross-phase edge g{}(ctx{}) -> g{}(ctx{}): src_pos={:?}, dst_pos={:?}",
                    conn.src, src_ctx, conn.dst, dst_ctx, src_pos, dst_pos);
                issues += 1;
            }
        }
        // Check backward-blocking groups for actual position conflicts
        for (&gid, phase_set) in &blocked_in_phase {
            let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
            let Some(&(gr, gc)) = placed_positions.get(&gid) else { continue };
            for &blocked_pi in phase_set {
                if blocked_pi >= home_pi { continue; } // forward — already handled
                // Find if any group from the blocked phase was placed at (gr,gc)
                let blocked_ctxs: HashSet<usize> = phases[blocked_pi].1.iter().copied().collect();
                let conflict: Vec<usize> = placed_positions.iter()
                    .filter(|(&other_gid, &(r, c))| {
                        other_gid != gid && r == gr && c == gc
                            && blocked_ctxs.contains(&group_ctxs[other_gid])
                    })
                    .map(|(&other_gid, _)| other_gid)
                    .collect();
                if conflict.is_empty() {
                    println!("    → backward g{gid} at ({gr},{gc}): no conflict in phase {blocked_pi}={} (tile unused in that phase)",
                        phases[blocked_pi].0);
                } else {
                    println!("    → *** CONFLICT: backward g{gid} at ({gr},{gc}) vs phase {blocked_pi}={} groups {:?}!",
                        phases[blocked_pi].0, conflict);
                    issues += 1;
                }
            }
        }

        if issues == 0 {
            println!("  ✓ All cross-phase blocking groups placed correctly.");
        } else {
            println!("  *** {issues} issue(s) found!");
        }

        // Phase cluster graph visualization
        write_phase_graph_html(
            &format!("{base}_p{par_factor}_phase_graph.html"),
            phases,
            &groups,
            &connections,
            &group_ctxs,
            &safe_packed,
            &placed_positions,
            &fabric,
            &all_nodes,
            &pre_dt,
            false,
        );

        // Full-graph codegen using combined placement from all phases.
        let combined_placement: HashMap<usize, (usize, usize)> = placed_positions;
        let output_name = format!("{base}_p{par_factor}_phased");
        println!("\n--- Bluespec codegen (full graph, combined placement) ---");

        let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            run_bluespec_codegen(
                &output_name,
                hardware_tile_size,
                &all_nodes,
                &safe_packed,
                Some(&combined_placement),
            );
        }));
        match &codegen_result {
            Ok(_) => println!("  Bluespec codegen: OK → {output_name}/PackedConfigs.bsv"),
            Err(e) => eprintln!("  Bluespec codegen failed (non-fatal): {:?}", e),
        }
    }

    #[test]
    fn attention_layernorm_phased_3phase() {
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2]),
            ("attn", vec![3, 4, 5, 6]),
        ];
        run_phased_hwsim_df_sim(
            "examples/attention_layernorm.pb",
            1,
            &phases,
            GraphLoadOptions::default(),
            true,
            None,
        );
    }

    /// Same pre-pack DAM path as `attention_layernorm_phased_3phase`, for MoE resource-sharing IR.
    ///
    /// `cargo test -p hwsim --lib pb_pnr::test::moe_8_expert_resource_sharing_phased_df_sim -- --exact --nocapture`
    /// or `./run_df_sim.sh 60 pb_pnr::test::moe_8_expert_resource_sharing_phased_df_sim`
    ///
    /// Alternate protobuf: set `HWSIM_MOE_PHASED_DF_SIM_PB` / use `./tools/run_df_sim_moe_export_dir.sh`.
    #[test]
    fn moe_8_expert_resource_sharing_phased_df_sim() {
        let pb_file = moe_8_expert_resource_sharing_pb_path_for_df_sim();
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("ctx0", vec![0]),
            ("ctx1", vec![1]),
            ("ctx2", vec![2]),
        ];
        // Experiment: omit cross-phase straddling fixups + boundary Bufferize insertion
        // (see `run_phased_hwsim_df_sim` / `apply_cross_phase_boundary_prelude`).
        run_phased_hwsim_df_sim(
            &pb_file,
            1,
            &phases,
            GraphLoadOptions::default(),
            false,
            None,
        );
    }

    /// Like `moe_8_expert_resource_sharing_phased_df_sim`, but cuts the graph after Flatten IR
    /// nodes **33 / 36 / 41** (the flattens immediately **before** Map **34 / 37 / 42** in
    /// `examples/df_prepack_pb_pnr__test__moe_8_expert_resource_sharing_phased_df_sim_graph.json`)
    /// and attaches graph `Printer` nodes on the new edges. Run with `HWSIM_PREPACK_DF_SIM_RUN=1`.
    #[test]
    fn moe_8_expert_resource_sharing_phased_df_sim_flatten_cut_printers() {
        let pb_file = moe_8_expert_resource_sharing_pb_path_for_df_sim();
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("ctx0", vec![0]),
            ("ctx1", vec![1]),
            ("ctx2", vec![2]),
        ];
        run_phased_hwsim_df_sim(
            &pb_file,
            1,
            &phases,
            GraphLoadOptions::default(),
            false,
            Some(&[33, 36, 41]),
        );
    }

    /// Full phased placement + Bluespec codegen (previous `attention_layernorm_phased_3phase` body).
    #[test]
    fn attention_layernorm_phased_3phase_pnr() {
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2]),
            ("attn", vec![3, 4, 5, 6]),
        ];
        run_phased_placement(
            "examples/attention_layernorm.pb",
            2,
            &phases,
        );
    }

    #[test]
    fn graph_16x_phased_3phase() {
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2]),
            ("attn", vec![3, 4, 5, 6]),
        ];
        run_phased_placement(
            "examples/graph_16x.pb",
            1,
            &phases,
        );
    }

    #[test]
    fn graph_16x_phased_3phase_p2() {
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2]),
            ("attn", vec![3, 4, 5, 6]),
        ];
        run_phased_placement(
            "examples/graph_16x.pb",
            2,
            &phases,
        );
    }

    #[test]
    fn attention_layernorm_phased_3phase_custom_shapes() {

        // let ragged_max = 2;

        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2]),
            ("attn", vec![3, 4, 5, 6]),
        ];
        run_phased_placement_with_options(
            "examples/attention_layernorm.pb",
            1,
            &phases,
            GraphLoadOptions::default(),
            // GraphLoadOptions {
            //     linear_load_shape_overrides: vec![
            //         // X input (op 0): original tensor=[2,1], out=[2,8,1]
            //         LinearLoadShapeOverride {
            //             op_id: 0,
            //             tensor_shape_tiled: vec![2, 1],
            //             out_shape_tiled: vec![ragged_max, 8, 1],
            //             tensor_ragged: vec![false, false, false],
            //         },
            //         // Second load (op 25): original tensor=[2,1], out=[2,1]
            //         LinearLoadShapeOverride {
            //             op_id: 25,
            //             tensor_shape_tiled: vec![2, 1],
            //             out_shape_tiled: vec![ragged_max, 1],
            //             tensor_ragged: vec![false, false],
            //         },
            //     ],
            // },
        );
    }

    #[test]
    fn attention_layernorm_phased_6phase() {
        // Each protobuf color = its own phase (finest granularity)
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("ctx1", vec![1]),
            ("ctx2", vec![2]),
            ("ctx3", vec![3]),
            ("ctx4", vec![4]),
            ("ctx5", vec![5]),
            ("ctx6", vec![0, 6]),
        ];
        run_phased_placement(
            "examples/attention_layernorm.pb",
            1,
            &phases,
        );
    }

    /// MoE 8-expert resource sharing: 3 phases (one per protobuf context).
    /// Uses explicit template list instead of CSV sweep for faster packing.
    /// `cargo test -p hwsim --lib moe_8_expert_phased_3phase -- --nocapture`
    #[test]
    fn moe_8_expert_phased_3phase() {
        use crate::hwsim::passes::packed_packing::{pack_graph_with_best_templates, build_template_by_name};

        let pb_file = "examples/moe_8_expert_resource_sharing/graph.pb";
        let base = pb_file.replace(".pb", "");
        let hardware_tile_size = 16;
        let par_factor = 1;
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("ctx0", vec![0]),
            ("ctx1", vec![1]),
            ("ctx2", vec![2]),
        ];

        println!("\n========================================");
        println!("MoE 8-expert Phased PnR: {pb_file}  par_factor={par_factor}");
        println!("========================================");

        let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(
            pb_file, GraphLoadOptions::default(),
        );
        apply_protobuf_colors(&mut nodes, &op_groups);

        push_straddling_bufferize_to_consumer(&mut nodes, &phases);
        push_straddling_broadcast_to_consumer(&mut nodes, &phases);
        let n_r3 = insert_rank3_bufferize_at_phase_boundaries(&mut nodes, &phases);
        println!("Inserted {} rank-3 Bufferize nodes at phase boundaries", n_r3);

        let pre_dt = PreDowntileGraph::extract(&nodes);

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let dot_path = format!("{}_pre_downtile.dot", base);
            DotGenerator::write_dot_graph(&nodes, None, &dot_path, false);
            println!("Pre-downtile DOT written to {dot_path}");
        }

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);

        propagate_contexts(&mut graph);
        println!("Post-passes: {} nodes", graph.len());

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let dot_path = format!("{}_post_downtile.dot", base);
            DotGenerator::write_dot_graph(&graph, None, &dot_path, false);
            println!("Post-downtile DOT written to {dot_path}");
        }

        // Pack with explicit templates (skips slow CSV sweep)
        let templates: Vec<_> = ["PMU_3META_COMPUTE", "IO_3META", "COMPUTE_DIRECT", "MATMUL_0PRE_0POST"]
            .iter()
            .filter_map(|n| build_template_by_name(n))
            .collect();
        let (all_nodes, packed_groups) = pack_graph_with_best_templates(graph, &templates);
        let n_packed = packed_groups.len();
        let safe_packed = ensure_port_safe(&all_nodes, packed_groups);
        println!("Groups after port-safe splitting: {} (was {})", safe_packed.len(), n_packed);

        write_packing_dot(&base, &all_nodes, &safe_packed);
        write_packing_summary(&base, &safe_packed);

        let (groups, connections) = placer::extract_problem(&all_nodes, &safe_packed);

        let group_ctxs: Vec<usize> = safe_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();

        let group_context_map: HashMap<usize, usize> = group_ctxs.iter()
            .enumerate()
            .map(|(gid, &ctx)| (gid, ctx))
            .collect();

        let cross_blocked = placer::detect_cross_context_blocking(
            &all_nodes, &safe_packed, &group_context_map,
        );

        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (pi, (_, ctx_set)) in phases.iter().enumerate() {
            for &ctx in ctx_set { ctx_to_phase.insert(ctx, pi); }
        }

        let mut blocked_in_phase: HashMap<usize, HashSet<usize>> = HashMap::new();
        for (&gid, blocked_ctxs) in &cross_blocked {
            let home_phase = ctx_to_phase.get(&group_ctxs[gid]).copied();
            for &bctx in blocked_ctxs {
                if let Some(&bphase) = ctx_to_phase.get(&bctx) {
                    if Some(bphase) != home_phase {
                        blocked_in_phase.entry(gid).or_default().insert(bphase);
                    }
                }
            }
        }
        let n_blocking = blocked_in_phase.len();
        if n_blocking > 0 {
            println!("\nCross-phase blocking: {n_blocking} groups produce data for a later phase");
            for (&gid, phase_set) in &blocked_in_phase {
                let phase_names: Vec<&str> = phase_set.iter().map(|&pi| phases[pi].0).collect();
                println!("  group {gid} ({:?}, ctx {}) blocks phases {:?}",
                    groups[gid].tile_type, group_ctxs[gid], phase_names);
            }
        }

        report_tile_demand("ALL contexts combined", &all_nodes, &safe_packed);

        let mut max_demand: HashMap<TileType, usize> = HashMap::new();
        for (_, (_, ctx_set)) in phases.iter().enumerate() {
            let mut phase_demand: HashMap<TileType, usize> = HashMap::new();
            for (gid, gi) in groups.iter().enumerate() {
                if ctx_set.contains(&group_ctxs[gid]) {
                    *phase_demand.entry(gi.tile_type).or_default() += 1;
                }
            }
            for (&ty, &cnt) in &phase_demand {
                let e = max_demand.entry(ty).or_default();
                if cnt > *e { *e = cnt; }
            }
        }
        println!("Per-phase max tile demand (incl. carryover): {:?}", max_demand);

        let fabric = placer::default_fabric();
        let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();

        // Pre-place backward-blocking groups
        let mut pre_placed: HashSet<usize> = HashSet::new();
        {
            let mut tiles_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
            for r in 0..fabric.rows() {
                for c in 0..fabric.cols() {
                    let ty = fabric.tile_type_at(r, c);
                    if ty != TileType::Reserved {
                        tiles_by_type.entry(ty).or_default().push((r, c));
                    }
                }
            }
            let mut used_positions: HashSet<(usize, usize)> = HashSet::new();
            let mut backward_groups: Vec<usize> = blocked_in_phase.iter()
                .filter(|(&gid, phs)| {
                    let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                    phs.iter().any(|&bpi| bpi < home_pi)
                })
                .map(|(&gid, _)| gid)
                .collect();
            backward_groups.sort_unstable();
            if !backward_groups.is_empty() {
                println!("\nPre-placing {} backward-blocking groups:", backward_groups.len());
            }
            for &gid in &backward_groups {
                let ty = groups[gid].tile_type;
                let avail = tiles_by_type.get(&ty).expect("no tiles of required type");
                let pos = avail.iter()
                    .find(|&&p| !used_positions.contains(&p))
                    .expect("ran out of tiles for backward-blocking group");
                used_positions.insert(*pos);
                placed_positions.insert(gid, *pos);
                pre_placed.insert(gid);
                println!("  g{gid} ({:?}, ctx {}) → ({},{})", ty, group_ctxs[gid], pos.0, pos.1);
            }
        }

        // Per-phase annealing
        for (phase_idx, (phase_name, ctx_set)) in phases.iter().enumerate() {
            let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                .filter(|(_, &c)| ctx_set.contains(&c))
                .map(|(i, _)| i)
                .collect();

            let carryover_indices: Vec<usize> = blocked_in_phase.iter()
                .filter(|(_, phs)| phs.contains(&phase_idx))
                .map(|(&gid, _)| gid)
                .filter(|gid| !native_indices.contains(gid))
                .collect();

            let pre_placed_native: Vec<usize> = native_indices.iter()
                .filter(|gid| pre_placed.contains(gid))
                .copied()
                .collect();

            println!("\n--- Phase '{phase_name}' (contexts {:?}) ---", ctx_set);
            println!("  Native groups: {} (pre-placed: {})", native_indices.len(), pre_placed_native.len());
            if native_indices.is_empty() {
                println!("  No native groups, skipping");
                continue;
            }

            let mut phase_fabric = fabric.clone();
            let mut reserved_positions: Vec<(usize, usize, TileType)> = Vec::new();
            for &old_id in &carryover_indices {
                if let Some(&(r, c)) = placed_positions.get(&old_id) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }
            for &gid in &pre_placed {
                let dominated = native_indices.contains(&gid)
                    || blocked_in_phase.get(&gid).map_or(false, |phs| phs.contains(&phase_idx));
                if !dominated { continue; }
                if let Some(&(r, c)) = placed_positions.get(&gid) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }

            let annealer_indices: Vec<usize> = native_indices.iter()
                .filter(|gid| !pre_placed.contains(gid))
                .copied()
                .collect();

            let old_to_new: HashMap<usize, usize> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| (old_id, new_id))
                .collect();

            let phase_groups: Vec<placer::GroupInfo> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| placer::GroupInfo {
                    id: new_id,
                    tile_type: groups[old_id].tile_type,
                })
                .collect();

            let phase_connections: Vec<placer::Connection> = connections.iter()
                .filter_map(|c| {
                    if let (Some(&src), Some(&dst)) = (old_to_new.get(&c.src), old_to_new.get(&c.dst)) {
                        Some(placer::Connection { src, dst, weight: c.weight })
                    } else {
                        None
                    }
                })
                .collect();

            let mut native_demand: HashMap<TileType, usize> = HashMap::new();
            for g in &phase_groups {
                *native_demand.entry(g.tile_type).or_insert(0) += 1;
            }
            println!("  Demand — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                native_demand.get(&TileType::IO).unwrap_or(&0),
                native_demand.get(&TileType::MMU).unwrap_or(&0),
                native_demand.get(&TileType::PMU).unwrap_or(&0),
                native_demand.get(&TileType::CU).unwrap_or(&0),
                native_demand.get(&TileType::MU).unwrap_or(&0),
            );
            if !reserved_positions.is_empty() {
                println!("  Reserved tiles from carry-over: {}", reserved_positions.len());
            }

            let reduced_counts = phase_fabric.type_counts();
            let mut fits = true;
            for (&ty, &need) in &native_demand {
                if ty == TileType::Reserved { continue; }
                let have = reduced_counts.get(&ty).copied().unwrap_or(0);
                if have < need {
                    println!("  WARNING: fabric has {} {:?} but phase needs {}!", have, ty, need);
                    fits = false;
                }
            }
            if !fits {
                println!("  SKIPPING — phase doesn't fit on fabric");
                continue;
            }

            let output_name = format!("{base}_p{par_factor}_phase_{phase_name}");
            let cluster_membership = placer::single_cluster(&phase_groups);
            let problem = placer::PlacementProblem {
                fabric: phase_fabric.clone(),
                groups: phase_groups.clone(),
                connections: phase_connections,
                cluster_membership,
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };
            let config = placer::AnnealConfig { fixed_fabric: true, ..Default::default() };
            let result = placer::anneal_with_config(&problem, &config);
            result.write_dot_files(&format!("{output_name}_placement"), &problem);
            result.print_ascii(&phase_fabric, &phase_groups);

            for &old_id in &annealer_indices {
                let new_id = old_to_new[&old_id];
                if let Some(&pos) = result.state.pos.get(&new_id) {
                    placed_positions.insert(old_id, pos);
                }
            }

            let phase_packed: Vec<(String, Vec<usize>, Vec<NodeType>)> =
                native_indices.iter().map(|&old_id| safe_packed[old_id].clone()).collect();

            let title = format!("Phase '{phase_name}' — {output_name}");
            let notes = format!(
                "<p>Contexts: {:?}, par_factor={par_factor}, carry-over: {}</p>",
                ctx_set, reserved_positions.len()
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                &phase_fabric,
                &phase_groups,
                &phase_packed,
                &all_nodes,
                &result.state.pos,
                &Vec::new(),
                &HashMap::new(),
                &title,
                Some(&notes),
            );

            println!("  Final cost: {:.2}", result.cost);
        }

        // Combined codegen using placements from all phases
        let combined_placement: HashMap<usize, (usize, usize)> = placed_positions;
        let output_name = format!("{base}_p{par_factor}_phased");
        println!("\n--- Bluespec codegen (full graph, combined placement) ---");
        let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            run_bluespec_codegen(
                &output_name,
                hardware_tile_size,
                &all_nodes,
                &safe_packed,
                Some(&combined_placement),
            );
        }));
        match &codegen_result {
            Ok(_) => println!("  Bluespec codegen: OK → {output_name}/PackedConfigs.bsv"),
            Err(e) => eprintln!("  Bluespec codegen failed (non-fatal): {:?}", e),
        }

        write_phase_graph_html(
            &format!("{base}_p{par_factor}_phase_graph.html"),
            &phases,
            &groups,
            &connections,
            &group_ctxs,
            &safe_packed,
            &combined_placement,
            &fabric,
            &all_nodes,
            &pre_dt,
            false,
        );

        println!("\nMoE 8-expert phased PnR completed!");
    }

    /// Smaller MoE 16: same flow as moe_8_expert_phased_3phase but for
    /// `examples/elasticy_data/smallermixtral_16/graph_moe_16.pb`.
    /// `cargo test -p hwsim --lib smallermixtral_16_phased -- --nocapture`
    #[test]
    fn smallermixtral_16_phased() {
        use crate::hwsim::passes::packed_packing::{pack_graph_with_best_templates, build_template_by_name};

        let pb_file = "examples/elasticy_data/smallermixtral_16/graph_moe_16.pb";
        let base = pb_file.replace(".pb", "");
        let hardware_tile_size = 16;
        let par_factor = 1;
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("ctx0", vec![0]),
            ("ctx1", vec![1]),
            ("ctx2", vec![2]),
        ];

        println!("\n========================================");
        println!("SmallerMixtral-16 Phased PnR: {pb_file}  par_factor={par_factor}");
        println!("========================================");

        let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(
            pb_file, GraphLoadOptions::default(),
        );
        apply_protobuf_colors(&mut nodes, &op_groups);

        push_straddling_bufferize_to_consumer(&mut nodes, &phases);
        push_straddling_broadcast_to_consumer(&mut nodes, &phases);
        let n_r3 = insert_rank3_bufferize_at_phase_boundaries(&mut nodes, &phases);
        println!("Inserted {} boundary Bufferize nodes at phase boundaries", n_r3);

        let pre_dt = PreDowntileGraph::extract(&nodes);

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let dot_path = format!("{}_pre_downtile.dot", base);
            DotGenerator::write_dot_graph(&nodes, None, &dot_path, false);
            println!("Pre-downtile DOT written to {dot_path}");
        }

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);

        propagate_contexts(&mut graph);
        println!("Post-passes: {} nodes", graph.len());

        {
            use crate::hwsim::dot::graph_dot::DotGenerator;
            let dot_path = format!("{}_post_downtile.dot", base);
            DotGenerator::write_dot_graph(&graph, None, &dot_path, false);
            println!("Post-downtile DOT written to {dot_path}");
        }

        let templates: Vec<_> = ["PMU_3META_COMPUTE", "IO_3META", "COMPUTE_DIRECT", "MATMUL_0PRE_0POST"]
            .iter()
            .filter_map(|n| build_template_by_name(n))
            .collect();
        let (all_nodes, packed_groups) = pack_graph_with_best_templates(graph, &templates);
        let n_packed = packed_groups.len();
        let safe_packed = ensure_port_safe(&all_nodes, packed_groups);
        println!("Groups after port-safe splitting: {} (was {})", safe_packed.len(), n_packed);

        write_packing_dot(&base, &all_nodes, &safe_packed);
        write_packing_summary(&base, &safe_packed);

        let (groups, connections) = placer::extract_problem(&all_nodes, &safe_packed);

        let group_ctxs: Vec<usize> = safe_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();

        let group_context_map: HashMap<usize, usize> = group_ctxs.iter()
            .enumerate()
            .map(|(gid, &ctx)| (gid, ctx))
            .collect();

        let cross_blocked = placer::detect_cross_context_blocking(
            &all_nodes, &safe_packed, &group_context_map,
        );

        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (pi, (_, ctx_set)) in phases.iter().enumerate() {
            for &ctx in ctx_set { ctx_to_phase.insert(ctx, pi); }
        }

        let mut blocked_in_phase: HashMap<usize, HashSet<usize>> = HashMap::new();
        for (&gid, blocked_ctxs) in &cross_blocked {
            let home_phase = ctx_to_phase.get(&group_ctxs[gid]).copied();
            for &bctx in blocked_ctxs {
                if let Some(&bphase) = ctx_to_phase.get(&bctx) {
                    if Some(bphase) != home_phase {
                        blocked_in_phase.entry(gid).or_default().insert(bphase);
                    }
                }
            }
        }
        let n_blocking = blocked_in_phase.len();
        if n_blocking > 0 {
            println!("\nCross-phase blocking: {n_blocking} groups produce data for a later phase");
            for (&gid, phase_set) in &blocked_in_phase {
                let phase_names: Vec<&str> = phase_set.iter().map(|&pi| phases[pi].0).collect();
                println!("  group {gid} ({:?}, ctx {}) blocks phases {:?}",
                    groups[gid].tile_type, group_ctxs[gid], phase_names);
            }
        }

        report_tile_demand("ALL contexts combined", &all_nodes, &safe_packed);

        let mut max_demand: HashMap<TileType, usize> = HashMap::new();
        for (_, (_, ctx_set)) in phases.iter().enumerate() {
            let mut phase_demand: HashMap<TileType, usize> = HashMap::new();
            for (gid, gi) in groups.iter().enumerate() {
                if ctx_set.contains(&group_ctxs[gid]) {
                    *phase_demand.entry(gi.tile_type).or_default() += 1;
                }
            }
            for (&ty, &cnt) in &phase_demand {
                let e = max_demand.entry(ty).or_default();
                if cnt > *e { *e = cnt; }
            }
        }
        println!("Per-phase max tile demand (incl. carryover): {:?}", max_demand);

        let fabric = placer::default_fabric();
        let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();

        let mut pre_placed: HashSet<usize> = HashSet::new();
        {
            let mut tiles_by_type: HashMap<TileType, Vec<(usize, usize)>> = HashMap::new();
            for r in 0..fabric.rows() {
                for c in 0..fabric.cols() {
                    let ty = fabric.tile_type_at(r, c);
                    if ty != TileType::Reserved {
                        tiles_by_type.entry(ty).or_default().push((r, c));
                    }
                }
            }
            let mut used_positions: HashSet<(usize, usize)> = HashSet::new();
            let mut backward_groups: Vec<usize> = blocked_in_phase.iter()
                .filter(|(&gid, phs)| {
                    let home_pi = ctx_to_phase.get(&group_ctxs[gid]).copied().unwrap_or(usize::MAX);
                    phs.iter().any(|&bpi| bpi < home_pi)
                })
                .map(|(&gid, _)| gid)
                .collect();
            backward_groups.sort_unstable();
            if !backward_groups.is_empty() {
                println!("\nPre-placing {} backward-blocking groups:", backward_groups.len());
            }
            for &gid in &backward_groups {
                let ty = groups[gid].tile_type;
                let avail = tiles_by_type.get(&ty).expect("no tiles of required type");
                let pos = avail.iter()
                    .find(|&&p| !used_positions.contains(&p))
                    .expect("ran out of tiles for backward-blocking group");
                used_positions.insert(*pos);
                placed_positions.insert(gid, *pos);
                pre_placed.insert(gid);
                println!("  g{gid} ({:?}, ctx {}) → ({},{})", ty, group_ctxs[gid], pos.0, pos.1);
            }
        }

        for (phase_idx, (phase_name, ctx_set)) in phases.iter().enumerate() {
            let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                .filter(|(_, &c)| ctx_set.contains(&c))
                .map(|(i, _)| i)
                .collect();

            let carryover_indices: Vec<usize> = blocked_in_phase.iter()
                .filter(|(_, phs)| phs.contains(&phase_idx))
                .map(|(&gid, _)| gid)
                .filter(|gid| !native_indices.contains(gid))
                .collect();

            let pre_placed_native: Vec<usize> = native_indices.iter()
                .filter(|gid| pre_placed.contains(gid))
                .copied()
                .collect();

            println!("\n--- Phase '{phase_name}' (contexts {:?}) ---", ctx_set);
            println!("  Native groups: {} (pre-placed: {})", native_indices.len(), pre_placed_native.len());
            if native_indices.is_empty() {
                println!("  No native groups, skipping");
                continue;
            }

            let mut phase_fabric = fabric.clone();
            let mut reserved_positions: Vec<(usize, usize, TileType)> = Vec::new();
            for &old_id in &carryover_indices {
                if let Some(&(r, c)) = placed_positions.get(&old_id) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }
            for &gid in &pre_placed {
                let dominated = native_indices.contains(&gid)
                    || blocked_in_phase.get(&gid).map_or(false, |phs| phs.contains(&phase_idx));
                if !dominated { continue; }
                if let Some(&(r, c)) = placed_positions.get(&gid) {
                    let orig_ty = phase_fabric.grid[r][c];
                    if orig_ty != TileType::Reserved {
                        phase_fabric.grid[r][c] = TileType::Reserved;
                        reserved_positions.push((r, c, orig_ty));
                    }
                }
            }

            let annealer_indices: Vec<usize> = native_indices.iter()
                .filter(|gid| !pre_placed.contains(gid))
                .copied()
                .collect();

            let old_to_new: HashMap<usize, usize> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| (old_id, new_id))
                .collect();

            let phase_groups: Vec<placer::GroupInfo> = annealer_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| placer::GroupInfo {
                    id: new_id,
                    tile_type: groups[old_id].tile_type,
                })
                .collect();

            let phase_connections: Vec<placer::Connection> = connections.iter()
                .filter_map(|c| {
                    if let (Some(&src), Some(&dst)) = (old_to_new.get(&c.src), old_to_new.get(&c.dst)) {
                        Some(placer::Connection { src, dst, weight: c.weight })
                    } else {
                        None
                    }
                })
                .collect();

            let mut native_demand: HashMap<TileType, usize> = HashMap::new();
            for g in &phase_groups {
                *native_demand.entry(g.tile_type).or_insert(0) += 1;
            }
            println!("  Demand — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                native_demand.get(&TileType::IO).unwrap_or(&0),
                native_demand.get(&TileType::MMU).unwrap_or(&0),
                native_demand.get(&TileType::PMU).unwrap_or(&0),
                native_demand.get(&TileType::CU).unwrap_or(&0),
                native_demand.get(&TileType::MU).unwrap_or(&0),
            );
            if !reserved_positions.is_empty() {
                println!("  Reserved tiles from carry-over: {}", reserved_positions.len());
            }

            let reduced_counts = phase_fabric.type_counts();
            let mut fits = true;
            for (&ty, &need) in &native_demand {
                if ty == TileType::Reserved { continue; }
                let have = reduced_counts.get(&ty).copied().unwrap_or(0);
                if have < need {
                    println!("  WARNING: fabric has {} {:?} but phase needs {}!", have, ty, need);
                    fits = false;
                }
            }
            if !fits {
                println!("  SKIPPING — phase doesn't fit on fabric");
                continue;
            }

            let output_name = format!("{base}_p{par_factor}_phase_{phase_name}");
            let cluster_membership = placer::single_cluster(&phase_groups);
            let problem = placer::PlacementProblem {
                fabric: phase_fabric.clone(),
                groups: phase_groups.clone(),
                connections: phase_connections,
                cluster_membership,
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };
            let config = placer::AnnealConfig { fixed_fabric: true, ..Default::default() };
            let result = placer::anneal_with_config(&problem, &config);
            result.write_dot_files(&format!("{output_name}_placement"), &problem);
            result.print_ascii(&phase_fabric, &phase_groups);

            for &old_id in &annealer_indices {
                let new_id = old_to_new[&old_id];
                if let Some(&pos) = result.state.pos.get(&new_id) {
                    placed_positions.insert(old_id, pos);
                }
            }

            let phase_packed: Vec<(String, Vec<usize>, Vec<NodeType>)> =
                native_indices.iter().map(|&old_id| safe_packed[old_id].clone()).collect();

            let title = format!("Phase '{phase_name}' — {output_name}");
            let notes = format!(
                "<p>Contexts: {:?}, par_factor={par_factor}, carry-over: {}</p>",
                ctx_set, reserved_positions.len()
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                &phase_fabric,
                &phase_groups,
                &phase_packed,
                &all_nodes,
                &result.state.pos,
                &Vec::new(),
                &HashMap::new(),
                &title,
                Some(&notes),
            );

            println!("  Final cost: {:.2}", result.cost);
        }

        let combined_placement: HashMap<usize, (usize, usize)> = placed_positions;
        let output_name = format!("{base}_p{par_factor}_phased");
        println!("\n--- Bluespec codegen (full graph, combined placement) ---");
        let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            run_bluespec_codegen(
                &output_name,
                hardware_tile_size,
                &all_nodes,
                &safe_packed,
                Some(&combined_placement),
            );
        }));
        match &codegen_result {
            Ok(_) => println!("  Bluespec codegen: OK → {output_name}/PackedConfigs.bsv"),
            Err(e) => eprintln!("  Bluespec codegen failed (non-fatal): {:?}", e),
        }

        write_phase_graph_html(
            &format!("{base}_p{par_factor}_phase_graph.html"),
            &phases,
            &groups,
            &connections,
            &group_ctxs,
            &safe_packed,
            &combined_placement,
            &fabric,
            &all_nodes,
            &pre_dt,
            false,
        );

        println!("\nSmallerMixtral-16 phased PnR completed!");
    }

    #[test]
    fn moe_partition_only_with_printers() {
        use crate::hwsim::passes::packed_packing::{pack_graph_with_best_templates, build_template_by_name};

        let pb_file = "examples/moe_8_expert_resource_sharing/graph.pb";
        let base = "examples/moe_partition_only_printers";
        let hardware_tile_size = 16;
        let par_factor = 1;

        let (mut graph, op_groups) = load_graph_before_downtile_with_groups_and_options(
            pb_file, GraphLoadOptions::default(),
        );
        apply_protobuf_colors(&mut graph, &op_groups);
        println!("Loaded {} pre-downtile nodes from {pb_file}", graph.len());

        {
            let dot_path = format!("{base}_pre_downtile.dot");
            DotGenerator::write_dot_graph(&graph, None, &dot_path, false);
            println!("Pre-downtile DOT written to {dot_path}");
        }

        // Run the same pipeline as the full MoE test
        let mut graph = Downtiler::downtile(graph, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);

        propagate_contexts(&mut graph);
        println!("Post-downtile + passes: {} nodes", graph.len());

        {
            let dot_path = format!("{base}_post_passes.dot");
            DotGenerator::write_dot_graph(&graph, None, &dot_path, false);
            println!("DOT written to {dot_path}");
        }

        let templates: Vec<_> = [
            "PMU_3META_COMPUTE", "IO_3META", "COMPUTE_DIRECT", "MATMUL_0PRE_0POST",
        ]
            .iter()
            .filter_map(|n| build_template_by_name(n))
            .collect();

        let (all_nodes, packed_groups) = pack_graph_with_best_templates(graph, &templates);
        let n_packed = packed_groups.len();
        let safe_packed = ensure_port_safe(&all_nodes, packed_groups);
        println!("Groups after port-safe splitting: {} (was {})", safe_packed.len(), n_packed);

        write_packing_dot(base, &all_nodes, &safe_packed);
        write_packing_summary(base, &safe_packed);

        for (gi, (tpl, nids, _types)) in safe_packed.iter().enumerate() {
            let labels: Vec<String> = nids.iter()
                .map(|&nid| format!("{}:{}", nid, format!("{:?}", all_nodes[nid]).split('{').next().unwrap_or("?").trim()))
                .collect();
            println!("  g{gi} ({tpl}): {labels:?}");
        }

        let placement = run_placement_with_fabric(
            base, &all_nodes, &safe_packed, Some(placer::default_fabric()),
        );
        let (groups_info, connections) = placer::extract_problem(&all_nodes, &safe_packed);
        let default_fab = placer::default_fabric();
        let fabric = placement.final_fabric.as_ref()
            .unwrap_or(&default_fab);
        placement.print_ascii(fabric, &groups_info);

        let cluster_membership = placer::single_cluster(&groups_info);
        let problem = placer::PlacementProblem {
            fabric: fabric.clone(),
            groups: groups_info,
            connections,
            cluster_membership,
            co_location_sets: Vec::new(),
            group_context: HashMap::new(),
            blocked_contexts: HashMap::new(),
        };
        placement.write_dot_files(&format!("{base}_placement"), &problem);
        placement.write_cost_csv(&format!("{base}_placement_cost.csv"));

        run_bluespec_codegen(base, hardware_tile_size, &all_nodes, &safe_packed, Some(&placement.state.pos));
        println!("Bluespec codegen: OK → {base}/PackedConfigs.bsv");
    }

    #[test]
    fn attention_layernorm_p1() {
        run_pb_pnr("examples/attention_layernorm.pb", 1, None, false);
    }

    #[test]
    fn attention_layernorm_p2() {
        run_pb_pnr("examples/attention_layernorm.pb", 2, None, false);
    }

    #[test]
    fn attention_layernorm_p4() {
        run_pb_pnr("examples/attention_layernorm.pb", 4, None, false);
    }

    #[test]
    fn attention_layernorm_ctx_p1() {
        run_pb_pnr("examples/attention_layernorm.pb", 1, None, true);
    }

    #[test]
    fn attention_layernorm_ctx_p2() {
        run_pb_pnr("examples/attention_layernorm.pb", 2, None, true);
    }

    #[test]
    fn attention_layernorm_ctx_p4() {
        run_pb_pnr("examples/attention_layernorm.pb", 4, None, true);
    }

    // ========================== AW/AR phase-boundary variant ==============

    /// Replace cross-phase direct channel connections with AW → AR pairs
    /// Move Bufferize nodes (and their token-loop partners) that straddle
    /// phase boundaries into the consumer's phase.  Must run before
    /// `propagate_out_shapes` so that the AR shapes reflect the pre-Bufferize
    /// stream, and before `insert_aw_ar_at_phase_boundaries`.
    fn push_straddling_bufferize_to_consumer(
        graph: &mut Vec<Box<dyn Node>>,
        phases: &[(&str, Vec<usize>)],
    ) {
        use crate::hwsim::graph::nodes::Bufferize;
        use crate::hwsim::passes::downtiler::compute_token_channels;

        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (pi, (_, ctxs)) in phases.iter().enumerate() {
            for &c in ctxs { ctx_to_phase.insert(c, pi); }
        }

        let token_chs = compute_token_channels(graph.as_slice());

        let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in graph.iter().enumerate() {
            for ch in n.get_inputs() {
                ch_to_consumer.insert(ch, i);
            }
        }

        let mut reassignments: Vec<(usize, usize)> = Vec::new();

        for (buf_idx, node) in graph.iter().enumerate() {
            let buf = match node.as_any().downcast_ref::<Bufferize>() {
                Some(b) => b,
                None => continue,
            };
            let buf_ctx = node.get_meta().context.unwrap_or(0);
            let buf_phase = ctx_to_phase.get(&buf_ctx).copied().unwrap_or(usize::MAX);
            if buf_phase == usize::MAX { continue; }

            let mut consumer_ctx = None;
            for ch in &buf.data_outputs {
                if let Some(&cidx) = ch_to_consumer.get(ch) {
                    let cctx = graph[cidx].get_meta().context.unwrap_or(0);
                    let cphase = ctx_to_phase.get(&cctx).copied().unwrap_or(usize::MAX);
                    if cphase != buf_phase && cphase != usize::MAX {
                        consumer_ctx = Some(cctx);
                        break;
                    }
                }
            }

            let target_ctx = match consumer_ctx {
                Some(c) => c,
                None => continue,
            };

            println!(
                "  Bufferize push: Bufferize {} (ctx {}) straddles into consumer ctx {} — reassigning",
                buf_idx, buf_ctx, target_ctx,
            );
            reassignments.push((buf_idx, target_ctx));

            let mut queue: Vec<ChannelID> = buf.token_outputs.clone();
            let mut visited: std::collections::HashSet<usize> = std::collections::HashSet::new();
            while let Some(ch) = queue.pop() {
                if !token_chs.contains(&ch) { continue; }
                if let Some(&cidx) = ch_to_consumer.get(&ch) {
                    if !visited.insert(cidx) { continue; }
                    if graph[cidx].as_any().downcast_ref::<Bufferize>().is_some() {
                        continue;
                    }
                    println!(
                        "    also reassigning token-loop node {} (ctx {:?}) → ctx {}",
                        cidx, graph[cidx].get_meta().context, target_ctx,
                    );
                    reassignments.push((cidx, target_ctx));
                    for out_ch in graph[cidx].get_outputs() {
                        queue.push(out_ch);
                    }
                }
            }
        }

        for (idx, new_ctx) in reassignments {
            graph[idx].get_meta_mut().context = Some(new_ctx);
        }
    }

    /// Push Broadcast nodes whose *all* output consumers now live in a single
    /// different phase into that consumer phase.  Must run AFTER
    /// `push_straddling_bufferize_to_consumer` so that Bufferize nodes have
    /// already been relocated.
    fn push_straddling_broadcast_to_consumer(
        graph: &mut Vec<Box<dyn Node>>,
        phases: &[(&str, Vec<usize>)],
    ) {
        use crate::hwsim::graph::nodes::Broadcast;

        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (pi, (_, ctxs)) in phases.iter().enumerate() {
            for &c in ctxs { ctx_to_phase.insert(c, pi); }
        }

        let mut ch_to_consumer: HashMap<ChannelID, usize> = HashMap::new();
        for (i, n) in graph.iter().enumerate() {
            for ch in n.get_inputs() { ch_to_consumer.insert(ch, i); }
        }

        let mut reassignments: Vec<(usize, usize)> = Vec::new();

        for (idx, node) in graph.iter().enumerate() {
            if node.as_any().downcast_ref::<Broadcast>().is_none() { continue; }
            let bctx = node.get_meta().context.unwrap_or(0);
            let bphase = ctx_to_phase.get(&bctx).copied().unwrap_or(usize::MAX);
            if bphase == usize::MAX { continue; }

            let mut target_ctx: Option<usize> = None;
            let mut all_same = true;
            for ch in node.get_outputs() {
                if let Some(&cidx) = ch_to_consumer.get(&ch) {
                    let cctx = graph[cidx].get_meta().context.unwrap_or(0);
                    let cphase = ctx_to_phase.get(&cctx).copied().unwrap_or(usize::MAX);
                    if cphase == bphase { all_same = false; break; }
                    match target_ctx {
                        None => target_ctx = Some(cctx),
                        Some(prev) if ctx_to_phase.get(&prev) != ctx_to_phase.get(&cctx) => {
                            all_same = false; break;
                        }
                        _ => { target_ctx = Some(cctx); }
                    }
                }
            }

            if all_same {
                if let Some(tc) = target_ctx {
                    println!(
                        "  Broadcast push: Broadcast {} (ctx {}) all consumers in ctx {} — reassigning",
                        idx, bctx, tc,
                    );
                    reassignments.push((idx, tc));
                }
            }
        }

        for (idx, new_ctx) in reassignments {
            graph[idx].get_meta_mut().context = Some(new_ctx);
        }
    }

    /// Insert a rank-3 Bufferize (with token loop) on every cross-phase data
    /// edge.  Each insertion creates:
    ///   - Bufferize: data_inputs=[ch] → data_outputs=[data_out],
    ///                token_outputs=[tok_out] → RepeatStatic → token_requests=[tok_in]
    ///   - RepeatStatic(count=1): completes the token loop.
    /// The Bufferize is assigned to the producer's context.
    /// Must run AFTER `push_straddling_bufferize_to_consumer` and BEFORE
    /// `insert_aw_ar_at_phase_boundaries` (when using AW/AR) or downtiling.
    fn insert_rank3_bufferize_at_phase_boundaries(
        graph: &mut Vec<Box<dyn Node>>,
        phases: &[(&str, Vec<usize>)],
    ) -> usize {
        use crate::hwsim::graph::nodes::{Bufferize, next_id};
        use crate::hwsim::graph::tile::SymTileDim;
        use crate::hwsim::passes::downtiler::{compute_token_channels, compute_select_channels};

        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (pi, (_, ctxs)) in phases.iter().enumerate() {
            for &c in ctxs { ctx_to_phase.insert(c, pi); }
        }

        let token_chs = compute_token_channels(graph.as_slice());
        let select_chs = compute_select_channels(graph.as_slice());

        let mut ch_to_prod: HashMap<ChannelID, usize> = HashMap::new();
        for (idx, node) in graph.iter().enumerate() {
            for ch in node.get_outputs() {
                ch_to_prod.insert(ch, idx);
            }
        }

        let mut cross_edges: Vec<(ChannelID, usize, usize)> = Vec::new();
        for (cons_idx, node) in graph.iter().enumerate() {
            let cons_ctx = node.get_meta().context.unwrap_or(0);
            let cons_phase = ctx_to_phase.get(&cons_ctx).copied().unwrap_or(usize::MAX);
            for ch in node.get_inputs() {
                if token_chs.contains(&ch) { continue; }
                if let Some(&prod_idx) = ch_to_prod.get(&ch) {
                    let prod_ctx = graph[prod_idx].get_meta().context.unwrap_or(0);
                    let prod_phase = ctx_to_phase.get(&prod_ctx).copied().unwrap_or(usize::MAX);
                    if prod_phase != cons_phase
                        && prod_phase != usize::MAX
                        && cons_phase != usize::MAX
                    {
                        cross_edges.push((ch, prod_idx, cons_idx));
                    }
                }
            }
        }

        let n = cross_edges.len();
        println!("  Found {} cross-phase channels for rank-3 Bufferize insertion", n);

        // Build (cons_idx, Box<dyn Node>) pairs, then sort by cons_idx
        // descending so we can insert from the back without shifting earlier
        // indices.
        let mut insertions: Vec<(usize, Box<dyn Node>)> = Vec::new();

        for (ch, prod_idx, cons_idx) in &cross_edges {
            let prod_ctx = graph[*prod_idx].get_meta().context.unwrap_or(0);
            let tile_size = graph[*prod_idx]
                .get_tile_size()
                .or_else(|| graph[*cons_idx].get_tile_size())
                .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);

            let data_out = ChannelID::new();
            let tok_loop = ChannelID::new();

            let is_select = select_chs.contains(ch);
            // Downtiler bumps every Bufferize rank by +2; insert one lower so
            // the post-downtile staging buffer is rank 4, not 5 (see
            // phased_pnr.rs::insert_rank3_bufferize_at_phase_boundaries).
            let rank = if is_select { 1 } else { 2 };

            let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
                vec![*ch],          // data_inputs
                vec![tok_loop],     // token_outputs  (self-loop)
                vec![tok_loop],     // token_requests (self-loop)
                vec![data_out],     // data_outputs
                rank,
                vec![],             // permute
                false,              // transpose
                None,               // size
                next_id(),
                tile_size,
            );
            buf.evict_priority = Some(3 + 2);
            buf.meta.context = Some(prod_ctx);
            buf.meta.out_shape = graph[*prod_idx].get_meta().out_shape.clone();

            graph[*cons_idx].rewrite_source(*ch, vec![data_out]);

            println!(
                "    Rank-{} Bufferize{}: ctx {} (phase {}) inserted before node {} (from node {})",
                rank,
                if is_select { " (select)" } else { "" },
                prod_ctx,
                ctx_to_phase.get(&prod_ctx).unwrap_or(&999),
                cons_idx, prod_idx,
            );

            insertions.push((*prod_idx + 1, Box::new(buf)));
        }

        insertions.sort_by(|a, b| b.0.cmp(&a.0));
        for (idx, node) in insertions {
            graph.insert(idx, node);
        }
        n
    }

    /// (going through memory). Each cross-phase channel is cut: the producing
    /// side gets an AddressWriter, the consuming side gets an AddressReader.
    /// This eliminates cross-phase tile blocking — each phase is independent.
    fn insert_aw_ar_at_phase_boundaries(
        graph: &mut Vec<Box<dyn Node>>,
        phases: &[(&str, Vec<usize>)],
    ) -> usize {
        use crate::hwsim::graph::nodes::{AddressWriter, AddressReader};
        use crate::hwsim::graph::tile::SymTileDim;
        use crate::hwsim::scalar::Scalar;
        use crate::hwsim::passes::downtiler::compute_token_channels;

        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (pi, (_, ctxs)) in phases.iter().enumerate() {
            for &c in ctxs { ctx_to_phase.insert(c, pi); }
        }

        let token_chs = compute_token_channels(graph.as_slice());

        let mut ch_to_prod: HashMap<ChannelID, usize> = HashMap::new();
        for (idx, node) in graph.iter().enumerate() {
            for ch in node.get_outputs() {
                ch_to_prod.insert(ch, idx);
            }
        }

        let mut cross_edges: Vec<(ChannelID, usize, usize)> = Vec::new();
        for (cons_idx, node) in graph.iter().enumerate() {
            let cons_ctx = node.get_meta().context.unwrap_or(0);
            let cons_phase = ctx_to_phase.get(&cons_ctx).copied().unwrap_or(usize::MAX);
            for ch in node.get_inputs() {
                if token_chs.contains(&ch) {
                    continue; // never cut token channels
                }
                if let Some(&prod_idx) = ch_to_prod.get(&ch) {
                    let prod_ctx = graph[prod_idx].get_meta().context.unwrap_or(0);
                    let prod_phase = ctx_to_phase.get(&prod_ctx).copied().unwrap_or(usize::MAX);
                    if prod_phase != cons_phase
                        && prod_phase != usize::MAX
                        && cons_phase != usize::MAX
                    {
                        cross_edges.push((ch, prod_idx, cons_idx));
                    }
                }
            }
        }

        let n = cross_edges.len();
        println!("  Found {} cross-phase channels to replace with AW→AR", n);

        let mut next_file_id = 1000;
        let mut new_nodes: Vec<Box<dyn Node>> = Vec::new();

        for (ch, prod_idx, cons_idx) in &cross_edges {
            let prod_ctx = graph[*prod_idx].get_meta().context.unwrap_or(0);
            let cons_ctx = graph[*cons_idx].get_meta().context.unwrap_or(0);
            let tile_size = graph[*prod_idx]
                .get_tile_size()
                .or_else(|| graph[*cons_idx].get_tile_size())
                .unwrap_or([SymTileDim::Static(16), SymTileDim::Static(16)]);

            let shape = graph[*prod_idx].get_meta().out_shape.clone()
                .unwrap_or_else(|| {
                    println!("    WARNING: no out_shape on producer node {:?}, falling back to [1]", graph[*prod_idx].get_id());
                    vec![SymTileDim::Static(1)]
                });

            // Row-major contiguous strides for a flat memory buffer
            let stride: Vec<SymTileDim> = {
                let mut s = Vec::with_capacity(shape.len());
                for i in 0..shape.len() {
                    let mut prod = SymTileDim::Static(1);
                    for j in (i + 1)..shape.len() {
                        prod = prod * shape[j].clone();
                    }
                    s.push(prod);
                }
                s
            };

            println!(
                "    Boundary {}: shape {:?}, tile {:?}",
                next_file_id - 1000, shape, tile_size,
            );

            let aw_out = ChannelID::new();
            let mut aw = AddressWriter::new_with_tile_size(
                *ch, aw_out, next_file_id,
                tile_size.clone(), shape.clone(), Scalar::FP32(0.0),
            );
            aw.meta.context = Some(prod_ctx);
            aw.meta.placement_group = Some(10000 + next_file_id);

            let ar_in = ChannelID::new();
            let ar_out = ChannelID::new();
            let mut ar = AddressReader::new_with_tile_size(
                ar_in, ar_out, next_file_id,
                tile_size.clone(),
                shape.clone(), stride, shape.clone(),
                false, Scalar::FP32(0.0),
            );
            ar.meta.context = Some(cons_ctx);
            ar.meta.placement_group = Some(10001 + next_file_id);

            graph[*cons_idx].rewrite_source(*ch, vec![ar_out]);

            println!(
                "    Boundary {}: ctx {} (phase {}) →[AW]→ memory →[AR]→ ctx {} (phase {}), file_id={}",
                next_file_id - 1000,
                prod_ctx,
                ctx_to_phase.get(&prod_ctx).unwrap_or(&999),
                cons_ctx,
                ctx_to_phase.get(&cons_ctx).unwrap_or(&999),
                next_file_id,
            );
            println!(
                "      producer node {} (id={}, ctx={:?}) = {:?}",
                prod_idx,
                graph[*prod_idx].get_id(),
                graph[*prod_idx].get_meta().context,
                format!("{:?}", graph[*prod_idx]).split('{').next().unwrap_or("?").trim(),
            );
            println!(
                "      consumer node {} (id={}, ctx={:?}) = {:?}",
                cons_idx,
                graph[*cons_idx].get_id(),
                graph[*cons_idx].get_meta().context,
                format!("{:?}", graph[*cons_idx]).split('{').next().unwrap_or("?").trim(),
            );

            new_nodes.push(Box::new(aw));
            new_nodes.push(Box::new(ar));
            next_file_id += 1;
        }

        graph.extend(new_nodes);
        n
    }

    #[test]
    fn attention_layernorm_phased_3phase_aw_ar() {
        attention_layernorm_phased_3phase_aw_ar_with_options(GraphLoadOptions::default(), "examples/attention_layernorm.pb")
    }

    #[test]
    fn graph_16x_phased_3phase_aw_ar() {
        attention_layernorm_phased_3phase_aw_ar_with_options(GraphLoadOptions::default(), "examples/graph_16x.pb")
    }

    fn attention_layernorm_phased_3phase_aw_ar_with_options(options: GraphLoadOptions, pb_file: &str) {
        let hardware_tile_size = 16;
        let par_factor = 1;
        let base = pb_file.replace(".pb", "");

        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2]),
            ("attn", vec![3, 4, 5, 6]),
        ];

        println!("\n========================================");
        println!("Phased PnR (AW/AR boundaries): {pb_file}");
        println!("========================================");

        let (mut nodes, op_groups) = load_graph_before_downtile_with_groups_and_options(pb_file, options);
        apply_protobuf_colors(&mut nodes, &op_groups);

        // Generate raw protobuf graph DOT with shapes + phase boundary cuts.
        {
            use std::fmt::Write;
            let phase_colors = ["#ffe0e0", "#e0ffe0", "#e0e0ff", "#fff0d0", "#f0e0ff", "#d0ffff", "#ffe0f0"];
            let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
            for (pi, (_, ctxs)) in phases.iter().enumerate() {
                for &c in ctxs { ctx_to_phase.insert(c, pi); }
            }
            let mut ch_prod: HashMap<ChannelID, usize> = HashMap::new();
            for (i, n) in nodes.iter().enumerate() {
                for ch in n.get_outputs() { ch_prod.insert(ch, i); }
            }

            let mut dot = String::from("digraph protobuf_graph {\n  rankdir=TB;\n  node [shape=box, style=filled];\n");
            for (pi, (pname, _)) in phases.iter().enumerate() {
                let color = phase_colors.get(pi).unwrap_or(&"#f0f0f0");
                writeln!(dot, "  // Phase {}: {} (color {})", pi, pname, color).unwrap();
            }
            dot.push_str("\n");

            for (i, node) in nodes.iter().enumerate() {
                let dbg = format!("{:?}", node);
                let short = dbg.split('{').next().unwrap_or("?").trim();
                let id = node.get_id();
                let ctx = node.get_meta().context.unwrap_or(0);
                let phase = ctx_to_phase.get(&ctx).copied().unwrap_or(999);
                let phase_name = phases.get(phase).map(|(n, _)| *n).unwrap_or("?");
                let tile_str = node.get_tile_size()
                    .map(|[r, c]| format!("tile=[{:?},{:?}]", r, c))
                    .unwrap_or_default();
                let shape_str = node.get_meta().out_shape.as_ref()
                    .map(|s| {
                        let dims: Vec<String> = s.iter().map(|d| format!("{:?}", d)).collect();
                        format!("shape=[{}]", dims.join(","))
                    }).unwrap_or_default();

                let color = phase_colors.get(phase).unwrap_or(&"#f0f0f0");
                let mut label = format!("id={} {}\\nctx={} ({})", id, short, ctx, phase_name);
                if !tile_str.is_empty() { label += &format!("\\n{}", tile_str); }
                if !shape_str.is_empty() { label += &format!("\\n{}", shape_str); }

                writeln!(dot, "  n{} [label=\"{}\" fillcolor=\"{}\"];", i, label, color).unwrap();
            }

            dot.push_str("\n");
            for (i, node) in nodes.iter().enumerate() {
                let cons_ctx = node.get_meta().context.unwrap_or(0);
                let cons_phase = ctx_to_phase.get(&cons_ctx).copied().unwrap_or(999);
                for ch in node.get_inputs() {
                    if let Some(&src) = ch_prod.get(&ch) {
                        let prod_ctx = nodes[src].get_meta().context.unwrap_or(0);
                        let prod_phase = ctx_to_phase.get(&prod_ctx).copied().unwrap_or(999);
                        if prod_phase != cons_phase {
                            writeln!(dot, "  n{} -> n{} [color=red, style=dashed, penwidth=3, label=\"CUT\"];", src, i).unwrap();
                        } else {
                            writeln!(dot, "  n{} -> n{};", src, i).unwrap();
                        }
                    }
                }
            }
            dot.push_str("}\n");
            let path = format!("{base}_protobuf_phased.dot");
            std::fs::write(&path, &dot).unwrap();
            println!("Wrote raw protobuf graph with phase cuts: {path}");
        }

        // --- Phase splitting BEFORE downtiling ---
        // Push straddling Bufferize nodes into the consumer phase,
        // then insert AW/AR at remaining cross-phase edges.
        // Doing this pre-downtile means shapes are straight from protobuf
        // and the downtiler will transform AW/AR correctly.
        push_straddling_bufferize_to_consumer(&mut nodes, &phases);
        push_straddling_broadcast_to_consumer(&mut nodes, &phases);
        let n_r3 = insert_rank3_bufferize_at_phase_boundaries(&mut nodes, &phases);
        println!("Inserted {} rank-3 Bufferize nodes at phase boundaries (pre-downtile)", n_r3);
        let n_boundaries = insert_aw_ar_at_phase_boundaries(&mut nodes, &phases);
        println!("Inserted {} AW/AR boundary pairs pre-downtile ({} new nodes)", n_boundaries, n_boundaries * 2);

        let pre_dt = PreDowntileGraph::extract(&nodes);

        let (pre_dot, pre_dt_labels) = build_indexed_dot(&nodes, true);
        std::fs::write(format!("{base}_pre_downtile.dot"), &pre_dot).unwrap();

        let (mut graph, dt_mapping) = Downtiler::downtile_with_mapping(nodes, hardware_tile_size, par_factor);

        let (post_dot, _) = build_indexed_dot(&graph, false);
        std::fs::write(format!("{base}_post_downtile.dot"), &post_dot).unwrap();

        write_downtile_comparison_html(
            &format!("{base}_downtile_comparison.html"),
            &pre_dot,
            &post_dot,
            &pre_dt_labels,
            &dt_mapping,
        );
        println!("Wrote interactive downtile comparison: {base}_downtile_comparison.html");

        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = EagerMergeToTreePass::run(graph, 2);
        graph = BroadcastToTreePass::run(graph, max_fan);
        propagate_contexts(&mut graph);
        println!("Post-passes: {} nodes", graph.len());

        DotGenerator::write_dot_graph(
            &graph, None,
            &format!("{base}_p{par_factor}_aw_ar_post_insert.dot"),
            true,
        );

        let (all_nodes, all_packed) = run_packing(
            graph, "packing_sweep_results_multi_detailed.csv",
        );

        write_detailed_dot_graph(
            &format!("{base}_p{par_factor}_aw_ar_packed_detailed.dot"),
            &all_nodes,
            &all_packed,
        );
        println!("Wrote detailed packed DOT: {base}_p{par_factor}_aw_ar_packed_detailed.dot");

        let (groups, connections) = placer::extract_problem(&all_nodes, &all_packed);
        let group_ctxs: Vec<usize> = all_packed.iter().map(|(_, nids, _)| {
            nids.iter()
                .filter_map(|&nid| all_nodes[nid].get_meta().context)
                .next()
                .unwrap_or(0)
        }).collect();

        report_tile_demand("ALL contexts combined (AW/AR variant)", &all_nodes, &all_packed);

        let fabric = placer::default_fabric();

        let mut ctx_to_phase: HashMap<usize, usize> = HashMap::new();
        for (pi, (_, ctxs)) in phases.iter().enumerate() {
            for &c in ctxs { ctx_to_phase.insert(c, pi); }
        }

        // Per-phase: (safe_packed_groups, placement_map)
        let mut phase_safe_packed: Vec<Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)>> = Vec::new();
        let mut phase_placements: Vec<HashMap<usize, (usize, usize)>> = Vec::new();

        for (phase_idx, (phase_name, ctx_set)) in phases.iter().enumerate() {
            let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                .filter(|(_, &c)| ctx_set.contains(&c))
                .map(|(i, _)| i)
                .collect();

            if native_indices.is_empty() {
                println!("\nPhase '{phase_name}': no groups, skipping");
                continue;
            }

            // Extract this phase's packed groups, run port-safe splitting,
            // then build placement structures from the safe groups.
            let phase_packed_raw: Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)> =
                native_indices.iter().map(|&old_id| all_packed[old_id].clone()).collect();
            let phase_packed_safe = ensure_port_safe(&all_nodes, phase_packed_raw);

            let (phase_groups, phase_connections) =
                placer::extract_problem(&all_nodes, &phase_packed_safe);

            let mut demand: HashMap<TileType, usize> = HashMap::new();
            for g in &phase_groups {
                *demand.entry(g.tile_type).or_default() += 1;
            }

            let output_name = format!("{base}_p{par_factor}_phase_{phase_name}_aw_ar");

            println!("\n--- Phase '{phase_name}' (contexts {:?}) ---", ctx_set);
            println!("  {} groups (after port-safe split) — IO={}, MMU={}, PMU={}, CU={}",
                phase_groups.len(),
                demand.get(&TileType::IO).unwrap_or(&0),
                demand.get(&TileType::MMU).unwrap_or(&0),
                demand.get(&TileType::PMU).unwrap_or(&0),
                demand.get(&TileType::CU).unwrap_or(&0));

            let cluster_membership = placer::single_cluster(&phase_groups);
            let problem = placer::PlacementProblem {
                fabric: fabric.clone(),
                groups: phase_groups.clone(),
                connections: phase_connections,
                cluster_membership,
                co_location_sets: Vec::new(),
                group_context: HashMap::new(),
                blocked_contexts: HashMap::new(),
            };

            let config = placer::AnnealConfig {
                fixed_fabric: true,
                ..Default::default()
            };
            let result = placer::anneal_with_config(&problem, &config);

            result.write_dot_files(&format!("{output_name}_placement"), &problem);
            result.print_ascii(&fabric, &phase_groups);

            let phase_node_ids: HashSet<usize> = phase_packed_safe.iter()
                .flat_map(|(_, nids, _)| nids.iter().copied())
                .collect();

            write_detailed_dot_graph_filtered(
                &format!("{output_name}_packed_detailed.dot"),
                &all_nodes,
                &phase_packed_safe,
                Some(&phase_node_ids),
            );
            println!("  Wrote phase '{phase_name}' detailed DOT: {output_name}_packed_detailed.dot");

            let title = format!("Phase '{phase_name}' (AW/AR) — {output_name}");
            let notes = format!(
                "<p>Contexts: {:?}, par_factor={par_factor}, AW/AR memory boundaries</p>",
                ctx_set,
            );
            let _ = placer::write_placement_map_html(
                &format!("{output_name}_placement_map.html"),
                &fabric,
                &phase_groups,
                &phase_packed_safe,
                &all_nodes,
                &result.state.pos,
                &Vec::new(),
                &HashMap::new(),
                &title,
                Some(&notes),
            );

            phase_safe_packed.push(phase_packed_safe);
            phase_placements.push(result.state.pos.clone());

            println!("  Final cost: {:.2}", result.cost);
        }

        // Build node_id → position from all per-phase placements,
        // then map back to global group IDs for the HTML and codegen.
        let mut node_to_position: HashMap<usize, (usize, usize)> = HashMap::new();
        {
            let mut pi = 0usize;
            for (_, ctx_set) in &phases {
                let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                    .filter(|(_, &c)| ctx_set.contains(&c))
                    .map(|(i, _)| i)
                    .collect();
                if native_indices.is_empty() { continue; }
                if pi < phase_safe_packed.len() {
                    for (local_id, (_, nids, _)) in phase_safe_packed[pi].iter().enumerate() {
                        if let Some(&pos) = phase_placements[pi].get(&local_id) {
                            for &nid in nids {
                                node_to_position.insert(nid, pos);
                            }
                        }
                    }
                }
                pi += 1;
            }
        }

        let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();
        for (gid, (_, nids, _)) in all_packed.iter().enumerate() {
            if let Some(&pos) = nids.iter().find_map(|nid| node_to_position.get(nid)) {
                placed_positions.insert(gid, pos);
            }
        }

        write_phase_graph_html(
            &format!("{base}_p{par_factor}_phase_graph_aw_ar.html"),
            &phases,
            &groups,
            &connections,
            &group_ctxs,
            &all_packed,
            &placed_positions,
            &fabric,
            &all_nodes,
            &pre_dt,
            true,
        );

        let output_name = format!("{base}_p{par_factor}_phased_aw_ar");
        println!("\n--- Bluespec codegen (full + per-phase, AW/AR boundaries) ---");

        let safe_all = ensure_port_safe(&all_nodes, all_packed.clone());
        let mut safe_all_placement: HashMap<usize, (usize, usize)> = HashMap::new();
        for (gid, (_, nids, _)) in safe_all.iter().enumerate() {
            if let Some(&pos) = nids.iter().find_map(|nid| node_to_position.get(nid)) {
                safe_all_placement.insert(gid, pos);
            }
        }
        let codegen_result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            run_bluespec_codegen(
                &output_name,
                hardware_tile_size,
                &all_nodes,
                &safe_all,
                Some(&safe_all_placement),
            );
        }));
        match &codegen_result {
            Ok(_) => {
                println!("  Bluespec codegen: OK → {output_name}/PackedConfigs.bsv");
                rewrite_aw_to_printer(&format!("{output_name}/PackedConfigs.bsv"));
            }
            Err(e) => eprintln!("  Bluespec codegen failed (non-fatal): {:?}", e),
        }

        // Per-phase BSV using the safe groups and placements from above
        let mut pi = 0usize;
        for (phase_idx, (phase_name, ctx_set)) in phases.iter().enumerate() {
            let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                .filter(|(_, &c)| ctx_set.contains(&c))
                .map(|(i, _)| i)
                .collect();
            if native_indices.is_empty() {
                println!("  Phase '{phase_name}': no groups, skipping");
                continue;
            }

            let safe_groups = &phase_safe_packed[pi];
            let placement = &phase_placements[pi];
            pi += 1;

            let phase_output = format!("{output_name}/{phase_name}");
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                run_bluespec_codegen(
                    &phase_output,
                    hardware_tile_size,
                    &all_nodes,
                    safe_groups,
                    Some(placement),
                );
            }));
            match result {
                Ok(_) => {
                    println!("  Phase {phase_idx} '{phase_name}': {} groups → {phase_output}/PackedConfigs.bsv", safe_groups.len());
                    rewrite_aw_to_printer(&format!("{phase_output}/PackedConfigs.bsv"));
                }
                Err(e) => eprintln!("  Phase '{phase_name}' codegen failed: {:?}", e),
            }
        }
    }
}
