#[cfg(test)]
mod test {
    use dam::channel::ChannelID;
    use crate::hwsim::{
        dot::graph_dot::DotGenerator,
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::{
                AddressReader, AddressReaderRef, AddressWriter, Broadcast, Bufferize, Map, Node, NodeMeta, RepeatStatic, next_id
            },
            tile::SymTileDim,
        },
        passes::{
            broadcast_to_tree::BroadcastToTreePass, downtiler::Downtiler, partition_to_tree::PartitionToTreePass, placer::{CgraFabric, default_fabric, mini_fabric}, reassemble_to_tree::ReassembleToTreePass
        },
        scalar::Scalar,
    };
    use crate::simple_step_perf_parser::{
        run_bluespec_codegen, run_packing, run_placement_with_fabric, write_packing_dot,
        write_packing_summary,
    };

    fn tag(mut node: Box<dyn Node>, context: usize, group: usize) -> Box<dyn Node> {
        let meta = node.get_meta_mut();
        meta.context = Some(context);
        meta.placement_group = Some(group);
        node
    }

    fn gen_ar(shape: Vec<SymTileDim>, tile_size: [SymTileDim; 2]) -> (ChannelID, ChannelID, Box<dyn Node>) {
        let in_ch = ChannelID::new();
        let out_ch = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            in_ch, out_ch, 0, tile_size.clone(),
            shape.clone(), shape.clone(), shape.clone(),
            false, Scalar::FP32(0.0),
        );
        (in_ch, out_ch, Box::new(a))
    }

    fn mark_ragged(node: &mut Box<dyn Node>, dim: usize, ragged_file_path_id: i32) {
        let ar = node.as_any_mut().downcast_mut::<AddressReader>()
            .expect("mark_ragged: node must be AddressReader");
        ar.ragged[dim] = true;
        ar.ragged_file_path_id = ragged_file_path_id;
    }

    fn gen_dyn_ar(in_ch: ChannelID, shape: Vec<SymTileDim>, tile_size: [SymTileDim; 2]) -> (ChannelID, ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let a = AddressReaderRef::new_with_tile_size(
            in_ch, out_ch, 0, tile_size.clone(),
            false, shape.clone(), shape.clone(), shape.clone(),
             0, Scalar::FP32(0.0)
        );
        (in_ch, out_ch, Box::new(a))
    }

    fn gen_mm(in_a: ChannelID, in_b: ChannelID, tile_size: [SymTileDim; 2]) -> (ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let ma = Map::new_with_tile_size(
            vec![in_a, in_b], out_ch,
            TypelessFunction {
                operations: vec![(
                    Operation::MatmulT(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ),
                    vec![0],
                )],
                n_inputs: 2, n_outputs: 1,
            },
            tile_size.clone(),
        );
        (out_ch, Box::new(ma))
    }

    fn gen_aw(in_ch: ChannelID, tile_size: [SymTileDim; 2]) -> (ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let a = AddressWriter::new_with_tile_size(
            in_ch, out_ch, 0, tile_size.clone(),
            vec![SymTileDim::Static(8)], Scalar::FP32(0.0),
        );
        (out_ch, Box::new(a))
    }

    fn gen_bc(in_a: ChannelID, tile_size: [SymTileDim; 2]) -> (ChannelID, ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let out_ch_bc = ChannelID::new();
        let b = Broadcast::new_with_tile_size(in_a, vec![out_ch, out_ch_bc], tile_size.clone());
        (out_ch, out_ch_bc, Box::new(b))
    }

    fn gen_rpt(in_ch: ChannelID, count: usize, tile_size: [SymTileDim; 2]) -> (ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let rpt = RepeatStatic::new_with_tile_size(in_ch, count, out_ch, tile_size.clone());
        (out_ch, Box::new(rpt))
    }

    /// Full overlap pipeline: downtile → tree passes → pack → place → codegen → verify co-location.
    /// When `placement_map_notes` is set, also writes `{output_name}_placement_map.html` (fabric grid + tables).
    fn run_overlap_pipeline(
        output_name: &str,
        all_nodes: Vec<Box<dyn Node>>,
        hardware_tile_size: usize,
        par_factor: usize,
        fabric: CgraFabric,
        placement_map_notes: Option<&str>,
    ) {
        DotGenerator::write_dot_graph(&all_nodes, None, &format!("{}_pre_downtile.dot", output_name), true);

        let mut graph = Downtiler::downtile(all_nodes, hardware_tile_size, par_factor);
        println!("Total graph: {} nodes", graph.len());

        DotGenerator::write_dot_graph(&graph, None, &format!("{}.dot", output_name), true);

        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = BroadcastToTreePass::run(graph, max_fan);

        let (mut nodes, packed_groups) =
            run_packing(graph, "packing_sweep_results_multi_detailed.csv");

        // Post-packing: renumber pgs so each pg appears in at most ONE packed
        // group per context.  Cross-context pairs that must co-locate share
        // the same new pg (ordinal matching within the old pg).
        {
            use std::collections::HashMap;
            let mut old_pg_ctx_groups: HashMap<(usize, usize), Vec<usize>> = HashMap::new();
            for (gid, (_, node_ids, _)) in packed_groups.iter().enumerate() {
                let ctx = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next();
                let pg  = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next();
                if let (Some(ctx), Some(pg)) = (ctx, pg) {
                    old_pg_ctx_groups.entry((pg, ctx)).or_default().push(gid);
                }
            }
            for v in old_pg_ctx_groups.values_mut() { v.sort(); }

            let mut old_pgs: Vec<usize> = old_pg_ctx_groups.keys().map(|&(pg, _)| pg).collect();
            old_pgs.sort(); old_pgs.dedup();
            let all_ctxs_r: Vec<usize> = {
                let mut c: Vec<usize> = old_pg_ctx_groups.keys().map(|&(_, ctx)| ctx).collect();
                c.sort(); c.dedup(); c
            };

            let mut next_pg: usize = 0;
            for &old_pg in &old_pgs {
                let max_n = all_ctxs_r.iter()
                    .map(|ctx| old_pg_ctx_groups.get(&(old_pg, *ctx)).map_or(0, |v| v.len()))
                    .max().unwrap_or(0);
                for ordinal in 0..max_n {
                    let new_pg = next_pg;
                    next_pg += 1;
                    for &ctx in &all_ctxs_r {
                        if let Some(gids) = old_pg_ctx_groups.get(&(old_pg, ctx)) {
                            if let Some(&gid) = gids.get(ordinal) {
                                let (_, ref node_ids, _) = packed_groups[gid];
                                for &nid in node_ids {
                                    nodes[nid].get_meta_mut().placement_group = Some(new_pg);
                                }
                            }
                        }
                    }
                }
            }
            println!("Renumbered pgs: {next_pg} unique placement groups (was {} raw pgs)", old_pgs.len());
        }

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        println!("\n=== Packed Group Contexts ===");
        for (gid, (gname, node_ids, _nts)) in packed_groups.iter().enumerate() {
            let ctx = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next();
            let pg  = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next();
            println!("  Group {gid}: template={gname}, context={ctx:?}, placement_group={pg:?}");
        }

        let placement =
            run_placement_with_fabric(output_name, &nodes, &packed_groups, Some(fabric.clone()));

        let (groups, connections) = crate::hwsim::passes::placer::extract_problem(&nodes, &packed_groups);
        let cluster_membership = crate::hwsim::passes::placer::cluster_membership_from_contexts(&nodes, &packed_groups);
        let (co_location_sets, group_context) = crate::hwsim::passes::placer::build_co_location_from_contexts(&nodes, &packed_groups);
        let blocked_contexts = crate::hwsim::passes::placer::detect_cross_context_blocking(&nodes, &packed_groups, &group_context);
        let problem = crate::hwsim::passes::placer::PlacementProblem {
            fabric: fabric.clone(), 
            groups: groups.clone(),
            connections,
            cluster_membership,
            co_location_sets,
            group_context,
            blocked_contexts,
        };
        placement.write_dot_files(&format!("{}_placement", output_name), &problem);
        placement.print_ascii(placement.final_fabric.as_ref().unwrap_or(&fabric), &groups);

        if let Some(notes) = placement_map_notes {
            let html_path = format!("{output_name}_placement_map.html");
            let title = format!("Placement map — {output_name}");
            if let Err(e) = crate::hwsim::passes::placer::write_placement_map_html(
                &html_path,
                placement.final_fabric.as_ref().unwrap_or(&fabric),
                &groups,
                &packed_groups,
                &nodes,
                &placement.state.pos,
                &problem.co_location_sets,
                &problem.group_context,
                &title,
                Some(notes),
            ) {
                eprintln!("Could not write {html_path}: {e}");
            } else {
                println!("Placement map HTML: {html_path}");
            }
        }

        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

        // Per-context BSV: only when contexts are independent (no shared channels)
        {
            use std::collections::{HashMap as HM, HashSet as HS};
            let mut node_ctx: HM<usize, usize> = HM::new();
            for (_, nids, _) in packed_groups.iter() {
                if let Some(ctx) = nids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next() {
                    for &nid in nids { node_ctx.insert(nid, ctx); }
                }
            }
            let mut ch_producer_ctx: HM<dam::channel::ChannelID, usize> = HM::new();
            for (i, n) in nodes.iter().enumerate() {
                if let Some(&ctx) = node_ctx.get(&i) {
                    for ch in n.get_outputs() { ch_producer_ctx.insert(ch, ctx); }
                }
            }
            let contexts_connected = nodes.iter().enumerate().any(|(i, n)| {
                let Some(&c_ctx) = node_ctx.get(&i) else { return false; };
                n.get_inputs().iter().any(|ch| {
                    ch_producer_ctx.get(ch).map_or(false, |&p_ctx| p_ctx != c_ctx)
                })
            });

            if contexts_connected {
                println!("Contexts share channels -- skipping per-context BSV (serial comparison not meaningful).");
            } else {
                let mut ctx_set: Vec<usize> = packed_groups.iter()
                    .filter_map(|(_, nids, _)| nids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next())
                    .collect();
                ctx_set.sort(); ctx_set.dedup();

                for &ctx in &ctx_set {
                    let filtered: Vec<(usize, &(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>))> =
                        packed_groups.iter().enumerate()
                            .filter(|(_, (_, nids, _))| {
                                nids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next() == Some(ctx)
                            })
                            .collect();

                    let new_groups: Vec<(String, Vec<usize>, Vec<crate::hwsim::passes::nodetype::NodeType>)> =
                        filtered.iter().map(|(_, g)| (*g).clone()).collect();

                    let mut new_placement = std::collections::HashMap::new();
                    for (new_idx, &(old_idx, _)) in filtered.iter().enumerate() {
                        if let Some(&pos) = placement.state.pos.get(&old_idx) {
                            new_placement.insert(new_idx, pos);
                        }
                    }

                    let ctx_name = format!("{}/ctx{}", output_name, ctx);
                    run_bluespec_codegen(&ctx_name, hardware_tile_size, &nodes, &new_groups, Some(&new_placement));
                    println!("Wrote context-{ctx} BSV: {ctx_name}/PackedConfigs.bsv");
                }
            }
        }

        // ===== Verify co-location across contexts =====
        let mut pg_by_ctx: std::collections::HashMap<(usize, usize), Vec<(usize, Option<(usize, usize)>)>>
            = std::collections::HashMap::new();
        for (gid, (_, node_ids, _)) in packed_groups.iter().enumerate() {
            let ctx = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().context).next();
            let pg  = node_ids.iter().filter_map(|&nid| nodes[nid].get_meta().placement_group).next();
            if let (Some(ctx), Some(pg)) = (ctx, pg) {
                pg_by_ctx.entry((pg, ctx)).or_default().push((gid, placement.state.pos.get(&gid).copied()));
            }
        }
        for v in pg_by_ctx.values_mut() { v.sort_by_key(|&(gid, _)| gid); }

        let mut all_pgs: Vec<usize> = pg_by_ctx.keys().map(|&(pg, _)| pg).collect();
        all_pgs.sort(); all_pgs.dedup();
        let mut all_ctxs: Vec<usize> = pg_by_ctx.keys().map(|&(_, ctx)| ctx).collect();
        all_ctxs.sort(); all_ctxs.dedup();

        println!("\n=== Co-location Verification (ordinal matching) ===");
        let mut all_ok = true;
        for &pg in &all_pgs {
            let ctx_entries: Vec<_> = all_ctxs.iter()
                .filter_map(|&ctx| pg_by_ctx.get(&(pg, ctx)).map(|v| (ctx, v)))
                .collect();
            if ctx_entries.len() < 2 { continue; }

            let n = ctx_entries[0].1.len();
            for i in 0..n {
                let positions: Vec<_> = ctx_entries.iter()
                    .map(|&(ctx, entries)| (ctx, entries.get(i).and_then(|e| e.1)))
                    .collect();
                let first_pos = positions[0].1;
                let same = positions.iter().all(|(_, p)| *p == first_pos);
                let status = if same { "OK" } else { "MISMATCH!" };
                println!("  pg={pg} ordinal={i}: {} => {status}",
                    positions.iter().map(|(c, p)| format!("ctx{c}@{p:?}")).collect::<Vec<_>>().join(", "));
                if !same { all_ok = false; }
            }
        }
        assert!(all_ok, "Some placement_groups were NOT co-located across contexts!");
        println!("\nAll placement_groups verified: matching groups share the same tile.");

        // Verify the "at most 2 groups per pg" invariant
        for (&(pg, _ctx), entries) in &pg_by_ctx {
            assert!(entries.len() <= 1,
                "pg={pg} has {} groups in a single context (expected at most 1)", entries.len());
        }
        println!("Invariant verified: each pg has at most 1 group per context (at most 2 total).");
        println!("BSV output: {output_name}/PackedConfigs.bsv");
    }

    fn gen_bufferize_boundary(in_ch: ChannelID, tile_size: [SymTileDim; 2], rank: usize, priority: usize) -> (ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let tok_backloop = ChannelID::new();
        let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![in_ch], 
            vec![tok_backloop], 
            vec![tok_backloop], 
            vec![out_ch], rank, vec![], false, None, next_id(), tile_size);
        buf.evict_priority = Some(priority as u8);
        (out_ch, Box::new(buf))
    }

    fn gen_triggering_buf_boundary(in_ch: ChannelID, tile_size: [SymTileDim; 2], rank: usize, priority: usize) -> (ChannelID, ChannelID, Box<dyn Node>, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let trig_out_ch = ChannelID::new();
        let trig_in_ch = ChannelID::new();
        let trig_interm = ChannelID::new();
        let mut buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![in_ch], 
            vec![trig_interm], 
            vec![trig_in_ch], 
            vec![out_ch], rank, vec![], false, None, next_id(), tile_size.clone());
        buf.evict_priority = Some(priority as u8);
        let broad = Broadcast::new_with_tile_size(trig_interm, vec![trig_out_ch, trig_in_ch], tile_size);
        (out_ch, trig_out_ch, Box::new(buf), Box::new(broad))
    }



    // ========================== Tests ==========================
    /// Embedded in `*_placement_map.html` for the kernel-over-kernel overlap test.
    const KERNEL_OVER_KERNEL_MAP_NOTES: &str = r##"<p>
Two kernels run in different <strong>context</strong> values on the same fabric. Only nodes that share the same
<strong>placement_group</strong> across contexts are <em>forced</em> to the same physical tile; here that pins the
context-1 static <code>wa</code> reader to the context-2 dynamic <code>wa</code> reader (same logical operand across kernels).
Other groups may still land on the same tile if tile types match and there is no per-context conflict.
</p>
<ul>
<li><strong>Context 1</strong>: <code>x</code>, <code>wa</code>, matmul <code>a</code>, bufferize-on-boundary, triggering buffer + broadcast.</li>
<li><strong>Context 2</strong>: dynamic <code>wa</code> (driven from ctx1 trigger path), matmul <code>a</code>, address writer <code>b</code>.</li>
</ul>
<pre class="pipe">Logical dataflow (channels connect across contexts):

  ctx1:  x ──┐
         wa ─┼──► matmul(a) ──► bufferize boundary ──► triggering buf / broadcast ──► ...
             │
             └── (placement_group match) ──► same tile as ctx2 wa below

  ctx2:     wa (dyn) ──► matmul(a) ──► aw(b)</pre>"##;

    #[test]
    fn kernel_over_kernel_keep_oc() {

        let base_i = 16;
        let max_i = 1024;

        let mut i = base_i;
        while i <= max_i {
            let output_name = format!("examples/kernel_over_kernel_keep_oc_{i}");

            let dyn_size = i;
            let par_factor = 1;
            let hardware_tile_size = 16;
            let batch_size = 16 * dyn_size / hardware_tile_size;
            let ts = [SymTileDim::Static(i), SymTileDim::Static(i)];
    
            let (k1, out_buf) = {
                let (_, out_x, x)       = gen_ar(vec![SymTileDim::Static(batch_size)], ts.clone());
                let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
                let (out_wa_r, wa_rpt)  = gen_rpt(out_wa, batch_size, ts.clone());
                let (out_a, a)          = gen_mm(out_x, out_wa_r, ts.clone());
                let (out_buf, buf) = gen_bufferize_boundary(out_a, ts.clone(), 1, 64);
                (vec![
                    tag(x, 1, 0), tag(wa, 1, 1), tag(wa_rpt, 1, 2),
                    tag(a, 1, 3), tag(buf, 1, 4), 
                ], out_buf)
            };
    
            let k2 = {
                let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
                let (out_wa_r, wa_rpt) = gen_rpt(out_wa, batch_size, ts.clone());
                let (out_a, a)          = gen_mm(out_buf, out_wa_r, ts.clone());
                let (_, b)              = gen_aw(out_a, ts.clone());
                vec![
                    tag(wa, 2, 1), tag(wa_rpt, 2, 2),
                    tag(a, 2, 7), tag(b, 2, 10),
                ]
            };
    
            let all = [k1, k2].into_iter().flatten().collect();
            run_overlap_pipeline(
                &output_name,
                all,
                hardware_tile_size,
                par_factor,
                mini_fabric(),
                Some(KERNEL_OVER_KERNEL_MAP_NOTES),
            );
    
            i = i * 2;
        }
    }


    #[test]
    fn kernel_over_kernel_keep_oc_p2() {

        let base_i = 32;
        let max_i = 1024;

        let mut i = base_i;
        while i <= max_i {
            let output_name = format!("examples/kernel_over_kernel_keep_oc_p2_{i}");

            let dyn_size = i;
            let par_factor = 2;
            let hardware_tile_size = 16;
            let batch_size = 16 * dyn_size / hardware_tile_size;
            let ts = [SymTileDim::Static(i), SymTileDim::Static(i)];
    
            let (k1, out_buf) = {
                let (_, out_x, x)       = gen_ar(vec![SymTileDim::Static(batch_size)], ts.clone());
                let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
                let (out_wa_r, wa_rpt)  = gen_rpt(out_wa, batch_size, ts.clone());
                let (out_a, a)          = gen_mm(out_x, out_wa_r, ts.clone());
                let (out_buf, buf) = gen_bufferize_boundary(out_a, ts.clone(), 1, 64);
                (vec![
                    tag(x, 1, 0), tag(wa, 1, 1), tag(wa_rpt, 1, 2),
                    tag(a, 1, 3), tag(buf, 1, 4), 
                ], out_buf)
            };
    
            let k2 = {
                let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
                let (out_wa_r, wa_rpt) = gen_rpt(out_wa, batch_size, ts.clone());
                let (out_a, a)          = gen_mm(out_buf, out_wa_r, ts.clone());
                let (_, b)              = gen_aw(out_a, ts.clone());
                vec![
                    tag(wa, 2, 1), tag(wa_rpt, 2, 2),
                    tag(a, 2, 7), tag(b, 2, 10),
                ]
            };
    
            let all = [k1, k2].into_iter().flatten().collect();
            run_overlap_pipeline(
                &output_name,
                all,
                hardware_tile_size,
                par_factor,
                default_fabric(),
                Some(KERNEL_OVER_KERNEL_MAP_NOTES),
            );
    
            i = i * 2;
        }
    }

    #[test]
    fn lin_square_to_lin() {
        let output_name = "examples/lin_square_smart_lin";
        let ts = [SymTileDim::Static(256), SymTileDim::Static(256)];
        let par_factor = 1;

        let reader_tag_x = 0;
        let reader_tag_a = 1;
        let gemm_tag_a = 3;
        let gemm_tag_b = 4;
        let bc_tag = 5;
        let writer_tag = 6;
        let buffer_tag = 7;

        let hardware_tile_size = 16;

        // Context 1: Lin → Square  (x → W·x → (·)² → write)
        let (k1, out_sq) = {
            let (_, out_x, x)        = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (_, out_wa, wa)      = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (out_a, a_x_wa)           = gen_mm(out_x, out_wa, ts.clone());
            let (out_bc1, out_bc2, bc_a_x_wa) = gen_bc(out_a, ts.clone());
            let (out_buf_interm, buf_interm) = gen_bufferize_boundary(out_bc1, ts.clone(), 0, 1);
            let (out_sq, sq_buf_interm_bc2)         = gen_mm(out_buf_interm, out_bc2, ts.clone());
            (vec![
                tag(x, 1, reader_tag_x), tag(wa, 1, reader_tag_a), 
                tag(a_x_wa, 1, gemm_tag_a), tag(bc_a_x_wa, 1, bc_tag),
                tag(buf_interm, 1, buffer_tag), tag(sq_buf_interm_bc2, 1, gemm_tag_b)
            ], out_sq)
        };

        // Context 2: Lin → Lin  (x → Wa·x → Wb·(·) → write)
        let k2 = {
            let (_, out_wa, wa)           = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (out_a, a_x_wa)           = gen_mm(out_sq, out_wa, ts.clone());
            let (_, aw)                              = gen_aw(out_a, ts.clone());
            vec![
                tag(wa, 2, reader_tag_a), 
                tag(a_x_wa, 2, gemm_tag_a),
                tag(aw, 2, writer_tag),
            ]
        };

        let all = [k1, k2].into_iter().flatten().collect();
        run_overlap_pipeline(
            &output_name,
            all,
            hardware_tile_size,
            par_factor,
            mini_fabric(),
            Some(KERNEL_OVER_KERNEL_MAP_NOTES),
        );

    }

    #[test]
    fn lin_square() {
        let output_name = "examples/lin_square_naive_lin";
        let ts = [SymTileDim::Static(256), SymTileDim::Static(256)];
        let par_factor = 1;

        let reader_tag_x = 0;
        let reader_tag_a = 1;
        let gemm_tag_a = 3;
        let gemm_tag_b = 4;
        let bc_tag = 5;
        let writer_tag = 6;
        let buffer_tag = 7;

        let hardware_tile_size = 16;

        // Context 1: Lin → Square  (x → W·x → (·)² → write)
        let k1 = {
            let (_, out_x, x)        = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (_, out_wa, wa)      = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (out_a, a_x_wa)           = gen_mm(out_x, out_wa, ts.clone());
            let (out_bc1, out_bc2, bc_a_x_wa) = gen_bc(out_a, ts.clone());
            let (out_buf_interm, buf_interm) = gen_bufferize_boundary(out_bc1, ts.clone(), 0, 1);
            let (out_sq, sq_buf_interm_bc2)         = gen_mm(out_buf_interm, out_bc2, ts.clone());
            let (_, aw_node) = gen_aw(out_sq, ts.clone());
            vec![
                tag(x, 1, reader_tag_x), tag(wa, 1, reader_tag_a), 
                tag(a_x_wa, 1, gemm_tag_a), tag(bc_a_x_wa, 1, bc_tag),
                tag(buf_interm, 1, buffer_tag), tag(sq_buf_interm_bc2, 1, gemm_tag_b),
                tag(aw_node, 1, writer_tag),
            ]
        };

        // Context 2: Lin → Lin  (x → Wa·x → Wb·(·) → write)
        let k2 = {
            let (_, out_x, x)             = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (_, out_wa, wa)           = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (out_a, a_x_wa)           = gen_mm(out_x, out_wa, ts.clone());
            let (_, aw)                              = gen_aw(out_a, ts.clone());
            vec![
                tag(x, 2, reader_tag_x),
                tag(wa, 2, reader_tag_a), 
                tag(a_x_wa, 2, gemm_tag_a),
                tag(aw, 2, writer_tag),
            ]
        };

        let all = [k1, k2].into_iter().flatten().collect();
        run_overlap_pipeline(
            &output_name,
            all,
            hardware_tile_size,
            par_factor,
            mini_fabric(),
            Some(KERNEL_OVER_KERNEL_MAP_NOTES),
        );

    }



    #[test]
    fn lin_ragged() {
        // Figure 6 ragged-shape sweep.
        // MatmulT: A[M,K] × B[N,K]^T → C[M,N].  N=K in all cases.
        //
        // Notation: [batch, ≤M, K] × [N, K]
        // ts = [N, K] (shared tile size = weight tile).
        // When M > N the input is tiled into M/N tiles along M; x AR shape = [batch, M/N].
        // The ≤M dimension uses Static(max_m_tiles) for the correct numeric extent in BSV,
        // then mark_ragged sets ragged=True on that axis so the hardware knows it varies.
        // Weight AR shape = [1], repeated batch*M/N times.
        //
        //  Figure entry              batch   M    K=N   M_tiles  total_x  rpt
        //  [4,  ≤64,  64]×[64,64]      4    64    64       1        4      4
        //  [6,  ≤96,  96]×[96,96]      6    96    96       1        6      6
        //  [8,  ≤128, 32]×[32,32]      8   128    32       4       32     32
        //  [12, ≤192, 32]×[32,32]     12   192    32       6       72     72
        let sweep: Vec<(&str, usize, usize, usize)> = vec![
            //  (label,          batch, M,   K=N)
            ("4_le64_64x64_64",     4,  64,  64),
            ("6_le96_96x96_96",     6,  96,  96),
            ("8_le128_32x32_32",    8, 128,  32),
            ("12_le192_32x32_32",  12, 192,  32),
        ];

        let hardware_tile_size = 16;
        let par_factor = 1;

        let reader_tag_x = 0;
        let reader_tag_a = 1;
        let gemm_tag_a = 3;
        let rpt_tag = 4;
        let writer_tag = 6;

        for (label, batch, m, kn) in sweep {
            let output_name = format!("examples/lin_ragged_{label}");
            let ts = [SymTileDim::Static(kn), SymTileDim::Static(kn)];
            let m_tiles = m / kn;
            let total_x_tiles = batch * m_tiles;

            // Shape uses Static max extents (must be multiples of the tile size).
            // The ragged dim (≤M) is the dim whose extent varies at runtime.
            let (x_shape, ragged_dim): (Vec<SymTileDim>, usize) = if m_tiles == 1 {
                // M fits in one tile — batch dim is the ragged extent
                (vec![SymTileDim::Static(batch)], 0)
            } else {
                // M tiled into m_tiles — batch is fixed, M_tiles dim is ragged
                (vec![SymTileDim::Static(batch), SymTileDim::Static(m_tiles)], 1)
            };

            let k1 = {
                let (_, out_x, mut x) = gen_ar(x_shape.clone(), ts.clone());
                mark_ragged(&mut x, ragged_dim, -1);
                let (_, out_wa, wa)   = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
                let (rpt_b, rpt_node) = gen_rpt(out_wa, total_x_tiles, ts.clone());
                let (out_a, a_x_wa)   = gen_mm(out_x, rpt_b, ts.clone());
                let (_, aw_node)      = gen_aw(out_a, ts.clone());
                vec![
                    tag(x, 1, reader_tag_x), tag(wa, 1, reader_tag_a),
                    tag(rpt_node, 1, rpt_tag),
                    tag(a_x_wa, 1, gemm_tag_a),
                    tag(aw_node, 1, writer_tag),
                ]
            };

            let all = [k1].into_iter().flatten().collect();
            run_overlap_pipeline(
                &output_name,
                all,
                hardware_tile_size,
                par_factor,
                mini_fabric(),
                Some(KERNEL_OVER_KERNEL_MAP_NOTES),
            );
        }
    }
}
