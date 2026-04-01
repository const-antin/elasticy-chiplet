#[cfg(test)]
mod test {
    use std::collections::HashMap;

    use crate::hwsim::{
        dot::graph_dot::DotGenerator,
        graph::nodes::Node,
        passes::{
            broadcast_to_tree::BroadcastToTreePass,
            downtiler::Downtiler,
            exp_silu_pass::SiluToExpPass,
            exp_taylor_pass::ExpToTaylorPass,
            partition_to_tree::PartitionToTreePass,
            placer::{self, CgraFabric, TileType},
            reassemble_to_tree::ReassembleToTreePass,
        },
    };
    use crate::simple_step_perf_parser::{
        load_graph_before_downtile, load_graph_before_downtile_with_groups,
        run_bluespec_codegen, run_packing,
        run_placement_with_fabric, write_packing_dot, write_packing_summary,
    };

    // ========================== Fabric builder ==========================

    /// Build a fabric that satisfies tile-type demand, following the
    /// standard plasticine layout from `default_fabric`.
    ///
    /// Tile counts for `n_cols` column-pairs × `n_row_pairs` row-pairs:
    ///   CU = MU = MMU = n_cols × n_row_pairs
    ///   PMU = n_cols × (n_row_pairs + 1)
    ///   IO  = 2 × n_cols + n_row_pairs
    fn build_fabric(demand: &HashMap<TileType, usize>) -> CgraFabric {
        use TileType::*;
        let sw = Reserved;

        let need = |t: TileType| *demand.get(&t).unwrap_or(&0);

        let fits = |nc: usize, nr: usize| -> bool {
            nc * nr >= need(CU)
                && nc * nr >= need(MU)
                && nc * nr >= need(MMU)
                && nc * (nr + 1) >= need(PMU)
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
                row_b[base] = MU;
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

    /// Apply protobuf `group_id` (color) as context to each node.
    /// Nodes whose `get_id()` appears in `op_groups` get that group_id as
    /// context. Nodes synthesized by the parser (no protobuf id) inherit
    /// the context of their predecessor via a simple BFS propagation.
    fn apply_protobuf_colors(
        nodes: &mut [Box<dyn Node>],
        op_groups: &HashMap<u32, u32>,
    ) {
        let n = nodes.len();
        let mut context: Vec<Option<usize>> = vec![None; n];

        // First pass: directly assign from protobuf group_id
        for (idx, node) in nodes.iter().enumerate() {
            let nid = node.get_id() as u32;
            if let Some(&gid) = op_groups.get(&nid) {
                context[idx] = Some(gid as usize);
            }
        }

        // Build adjacency for propagation
        let mut channel_to_producer: HashMap<dam::channel::ChannelID, usize> = HashMap::new();
        for (idx, node) in nodes.iter().enumerate() {
            for ch in node.get_outputs() {
                channel_to_producer.insert(ch, idx);
            }
        }

        // Second pass: propagate to uncolored nodes from predecessors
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

        // Assign metadata
        let mut counts: HashMap<usize, usize> = HashMap::new();
        for (idx, node) in nodes.iter_mut().enumerate() {
            let ctx = context[idx].unwrap_or(0);
            let meta = node.get_meta_mut();
            meta.context = Some(ctx);
            meta.placement_group = Some(idx);
            *counts.entry(ctx).or_insert(0) += 1;
        }

        let mut sorted: Vec<_> = counts.into_iter().collect();
        sorted.sort_by_key(|&(ctx, _)| ctx);
        println!("Protobuf group_id → context assignment:");
        for (ctx, cnt) in &sorted {
            println!("  context {ctx}: {cnt} nodes");
        }
    }

    // ========================== PnR pipeline ==========================

    fn run_pb_pnr(
        pb_file: &str,
        par_factor: usize,
        fabric: Option<CgraFabric>,
        split_contexts: bool,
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
            let (mut nodes, op_groups) = load_graph_before_downtile_with_groups(pb_file);
            apply_protobuf_colors(&mut nodes, &op_groups);
            nodes
        } else {
            load_graph_before_downtile(pb_file)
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
        graph = BroadcastToTreePass::run(graph, max_fan);

        DotGenerator::write_dot_graph(
            &graph,
            None,
            &format!("{output_name}_post_passes.dot"),
            true,
        );
        println!("Post-passes: {} nodes", graph.len());

        // Pack
        let (nodes, packed_groups) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );
        write_packing_dot(&output_name, &nodes, &packed_groups);
        write_packing_summary(&output_name, &packed_groups);

        // Fabric sizing
        let (groups, _) = placer::extract_problem(&nodes, &packed_groups);
        let fabric = fabric.unwrap_or_else(|| {
            if split_contexts {
                let (_, group_ctx) =
                    placer::build_co_location_from_contexts(&nodes, &packed_groups);
                let blocked =
                    placer::detect_cross_context_blocking(&nodes, &packed_groups, &group_ctx);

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
            &packed_groups,
            Some(fabric.clone()),
        );

        let (groups, connections) = placer::extract_problem(&nodes, &packed_groups);
        let final_fabric = placement.final_fabric.as_ref().unwrap_or(&fabric);
        placement.print_ascii(final_fabric, &groups);

        if split_contexts {
            let cluster = placer::cluster_membership_from_contexts(&nodes, &packed_groups);
            let (co_loc, group_ctx) =
                placer::build_co_location_from_contexts(&nodes, &packed_groups);
            let blocked =
                placer::detect_cross_context_blocking(&nodes, &packed_groups, &group_ctx);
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
                &packed_groups,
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
                &packed_groups,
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
                &packed_groups,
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
            load_graph_before_downtile_with_groups("examples/attention_layernorm.pb");
        apply_protobuf_colors(&mut nodes, &op_groups);
        report_context_counts("Pre-downtile", &nodes);

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        report_context_counts("Post-downtile (p1)", &graph);

        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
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
            load_graph_before_downtile_with_groups("examples/attention_layernorm.pb");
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
        fabric: CgraFabric,
    ) {
        use std::collections::HashSet;

        let hardware_tile_size = 16;
        let base = pb_file.replace(".pb", "");

        println!("\n========================================");
        println!("Phased PnR: {pb_file}  par_factor={par_factor}");
        println!("========================================");

        let (mut nodes, op_groups) = load_graph_before_downtile_with_groups(pb_file);
        apply_protobuf_colors(&mut nodes, &op_groups);

        let mut graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        graph = SiluToExpPass::run(graph);
        graph = ExpToTaylorPass::run(graph);
        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = BroadcastToTreePass::run(graph, max_fan);
        println!("Post-passes: {} nodes", graph.len());

        let (all_nodes, all_packed) = run_packing(
            graph,
            "packing_sweep_results_multi_detailed.csv",
        );

        let (groups, connections) = placer::extract_problem(&all_nodes, &all_packed);

        let group_ctxs: Vec<usize> = all_packed.iter().map(|(_, nids, _)| {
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
            &all_nodes, &all_packed, &group_context_map,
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

        report_tile_demand("ALL contexts combined", &all_nodes, &all_packed);

        let fab_counts = fabric.type_counts();
        println!("Target fabric: {}×{} — CU={}, MMU={}, PMU={}, MU={}, IO={}",
            fabric.rows(), fabric.cols(),
            fab_counts.get(&TileType::CU).unwrap_or(&0),
            fab_counts.get(&TileType::MMU).unwrap_or(&0),
            fab_counts.get(&TileType::PMU).unwrap_or(&0),
            fab_counts.get(&TileType::MU).unwrap_or(&0),
            fab_counts.get(&TileType::IO).unwrap_or(&0),
        );

        // Track placed positions across phases: global group id → (row, col)
        let mut placed_positions: HashMap<usize, (usize, usize)> = HashMap::new();

        for (phase_idx, (phase_name, ctx_set)) in phases.iter().enumerate() {
            // Groups native to this phase
            let native_indices: Vec<usize> = group_ctxs.iter().enumerate()
                .filter(|(_, &c)| ctx_set.contains(&c))
                .map(|(i, _)| i)
                .collect();

            // Groups from earlier phases that block into this phase
            let carryover_indices: Vec<usize> = blocked_in_phase.iter()
                .filter(|(_, phs)| phs.contains(&phase_idx))
                .map(|(&gid, _)| gid)
                .filter(|gid| !native_indices.contains(gid))
                .collect();

            if native_indices.is_empty() {
                println!("\nPhase '{phase_name}': no native groups, skipping");
                continue;
            }

            // Build a fabric copy with carry-over tiles marked Reserved
            let mut phase_fabric = fabric.clone();
            let mut reserved_positions: Vec<(usize, usize, TileType)> = Vec::new();
            for &old_id in &carryover_indices {
                if let Some(&(r, c)) = placed_positions.get(&old_id) {
                    let orig_ty = phase_fabric.grid[r][c];
                    phase_fabric.grid[r][c] = TileType::Reserved;
                    reserved_positions.push((r, c, orig_ty));
                }
            }

            // Build placement sub-problem with only native groups
            let old_to_new: HashMap<usize, usize> = native_indices.iter()
                .enumerate()
                .map(|(new_id, &old_id)| (old_id, new_id))
                .collect();

            let phase_groups: Vec<placer::GroupInfo> = native_indices.iter()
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
            println!("  Native: {} groups — IO={}, MMU={}, PMU={}, CU={}, MU={}",
                native_indices.len(),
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

            let result = placer::anneal(&problem);

            result.write_dot_files(&format!("{output_name}_placement"), &problem);
            result.print_ascii(&phase_fabric, &phase_groups);

            // Record positions for future carry-over
            for &old_id in &native_indices {
                let new_id = old_to_new[&old_id];
                if let Some(&pos) = result.state.pos.get(&new_id) {
                    placed_positions.insert(old_id, pos);
                }
            }

            let phase_packed: Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)> =
                native_indices.iter().map(|&old_id| all_packed[old_id].clone()).collect();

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
    }

    #[test]
    fn attention_layernorm_phased_3phase() {
        // 3-phase split: Q/K/V projections → attention → output+layernorm
        let phases: Vec<(&str, Vec<usize>)> = vec![
            ("qkv",  vec![1, 2, 3]),
            ("attn", vec![4, 5]),
            ("out",  vec![0, 6]),
        ];
        run_phased_placement(
            "examples/attention_layernorm.pb",
            1,
            &phases,
            placer::default_fabric(),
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
            placer::default_fabric(),
        );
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
}
