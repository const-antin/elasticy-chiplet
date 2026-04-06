#[cfg(test)]
mod test {
    use dam::channel::ChannelID;
    use symbolica::parse;
    use crate::hwsim::{
        dot::graph_dot::DotGenerator,
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::{
                AddressReader, AddressWriter, Broadcast, Bufferize, Map, Node, NodeMeta, RepeatStatic, next_id
            },
            tile::SymTileDim,
        },
        passes::{
            broadcast_to_tree::BroadcastToTreePass, downtiler::Downtiler, partition_to_tree::PartitionToTreePass, placer::{CgraFabric, default_fabric, mini_fabric}, reassemble_to_tree::ReassembleToTreePass
        },
        scalar::Scalar,
    };
    use crate::simple_step_perf_parser::{
        run_packing, write_packing_dot, write_packing_summary, run_placement_with_fabric, run_bluespec_codegen,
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

    fn gen_aw_with_shape(
        in_ch: ChannelID,
        tile_size: [SymTileDim; 2],
        tensor_shape_tiled: Vec<SymTileDim>,
    ) -> (ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let a = AddressWriter::new_with_tile_size(
            in_ch,
            out_ch,
            0,
            tile_size.clone(),
            tensor_shape_tiled,
            Scalar::FP32(0.0),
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


    /// Full overlap pipeline: downtile → tree passes → pack → place → codegen → verify co-location.
    fn run_overlap_pipeline(
        output_name: &str,
        all_nodes: Vec<Box<dyn Node>>,
        hardware_tile_size: usize,
        par_factor: usize,
        fabric: CgraFabric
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

        let placement = run_placement_with_fabric(output_name, &nodes, &packed_groups, Some(fabric.clone()));

        let (groups, connections) = crate::hwsim::passes::placer::extract_problem(&nodes, &packed_groups);
        let cluster_membership = crate::hwsim::passes::placer::cluster_membership_from_contexts(&nodes, &packed_groups);
        let (co_location_sets, group_context) = crate::hwsim::passes::placer::build_co_location_from_contexts(&nodes, &packed_groups);
        let blocked_contexts = crate::hwsim::passes::placer::detect_cross_context_blocking(&nodes, &packed_groups, &group_context);
        let problem = crate::hwsim::passes::placer::PlacementProblem {
            fabric: placement.final_fabric.as_ref().unwrap_or(&fabric).clone(),
            groups: groups.clone(),
            connections,
            cluster_membership,
            co_location_sets,
            group_context,
            blocked_contexts,
        };
        placement.write_dot_files(&format!("{}_placement", output_name), &problem);
        placement.print_ascii(placement.final_fabric.as_ref().unwrap_or(&fabric), &groups);

        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

        // Per-context BSV: emit one file per context with only that context's groups
        {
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

    // ========================== Tests ==========================

    #[test]
    fn lin_lin_over_lin_lin() {
        let output_name = "examples/lin_lin_over_lin_lin";
        let ts = [SymTileDim::Static(64), SymTileDim::Static(64)];
        let par_factor = 1;
        let batch_size = 2;

        let k1 = {
            let (_, out_x, x)       = gen_ar(vec![SymTileDim::Static(batch_size)], ts.clone());
            let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
            let (out_wa_r, wa_rpt)  = gen_rpt(out_wa, batch_size, ts.clone());
            let (_, out_wb, wb)     = gen_ar(vec![], ts.clone());
            let (out_wb_r, wb_rpt)  = gen_rpt(out_wb, batch_size, ts.clone());
            let (out_a, a)          = gen_mm(out_x, out_wa_r, ts.clone());
            let (out_b, b)          = gen_mm(out_a, out_wb_r, ts.clone());
            let (_, c)              = gen_aw(out_b, ts.clone());
            vec![
                tag(x, 1, 0), tag(wa, 1, 1), tag(wa_rpt, 1, 2),
                tag(wb, 1, 3), tag(wb_rpt, 1, 4),
                tag(a, 1, 5), tag(b, 1, 6), tag(c, 1, 7),
            ]
        };

        let k2 = {
            let (_, out_x, x)       = gen_ar(vec![SymTileDim::Static(batch_size)], ts.clone());
            let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
            let (out_wa_r, wa_rpt)  = gen_rpt(out_wa, batch_size, ts.clone());
            let (_, out_wb, wb)     = gen_ar(vec![], ts.clone());
            let (out_wb_r, wb_rpt)  = gen_rpt(out_wb, batch_size, ts.clone());
            let (out_a, a)          = gen_mm(out_x, out_wa_r, ts.clone());
            let (out_b, b)          = gen_mm(out_a, out_wb_r, ts.clone());
            let (_, c)              = gen_aw(out_b, ts.clone());
            vec![
                tag(x, 2, 0), tag(wa, 2, 1), tag(wa_rpt, 2, 2),
                tag(wb, 2, 3), tag(wb_rpt, 2, 4),
                tag(a, 2, 5), tag(b, 2, 6), tag(c, 2, 7),
            ]
        };

        let all: Vec<Box<dyn Node>> = [k1, k2].into_iter().flatten().collect();
        run_overlap_pipeline(output_name, all, 16, par_factor, default_fabric());
    }

    #[test]
    fn lin_over_lin() {
        let output_name = "examples/lin_over_lin";
        let ts = [SymTileDim::Static(128), SymTileDim::Static(128)];
        let par_factor = 1;
        let batch_size = 2;

        let k1 = {
            let (_, out_x, x)       = gen_ar(vec![SymTileDim::Static(batch_size)], ts.clone());
            let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
            let (out_wa_r, wa_rpt)  = gen_rpt(out_wa, batch_size, ts.clone());
            let (out_a, a)          = gen_mm(out_x, out_wa_r, ts.clone());
            let (_, b)              = gen_aw(out_a, ts.clone());
            vec![
                tag(x, 1, 0), tag(wa, 1, 1), tag(wa_rpt, 1, 2),
                tag(a, 1, 3), tag(b, 1, 4),
            ]
        };

        let k2 = {
            let (_, out_x, x)       = gen_ar(vec![SymTileDim::Static(batch_size)], ts.clone());
            let (_, out_wa, wa)     = gen_ar(vec![], ts.clone());
            let (out_wa_r, wa_rpt)  = gen_rpt(out_wa, batch_size, ts.clone());
            let (out_a, a)          = gen_mm(out_x, out_wa_r, ts.clone());
            let (_, b)              = gen_aw(out_a, ts.clone());
            vec![
                tag(x, 2, 0), tag(wa, 2, 1), tag(wa_rpt, 2, 2),
                tag(a, 2, 3), tag(b, 2, 4),
            ]
        };

        let all: Vec<Box<dyn Node>> = [k1, k2].into_iter().flatten().collect();
        run_overlap_pipeline(output_name, all, 16, par_factor, default_fabric());
    }

    #[test]
    fn lin_square_over_lin_lin() {
        let output_name = "examples/lin_square_over_lin_lin";
        let ts = [SymTileDim::Static(128), SymTileDim::Static(128)];
        let par_factor = 1;

        let reader_tag_x = 0;
        let reader_tag_a = 1;
        let reader_tag_b = 2;
        let gemm_tag_a = 3;
        let gemm_tag_b = 4;
        let bc_tag = 5;
        let writer_tag = 6;
        let buffer_tag = 7;

        // Context 1: Lin → Square  (x → W·x → (·)² → write)
        let k1 = {
            let (_, out_x, x)        = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (_, out_wa, wa)      = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (out_a, a_x_wa)           = gen_mm(out_x, out_wa, ts.clone());
            let (out_bc1, out_bc2, bc_a_x_wa) = gen_bc(out_a, ts.clone());
            let (out_buf_interm, buf_interm) = gen_bufferize_boundary(out_bc1, ts.clone(), 0, 1);
            let (out_sq, sq_buf_interm_bc2)         = gen_mm(out_buf_interm, out_bc2, ts.clone());
            let (_, aw)              = gen_aw(out_sq, ts.clone());
            vec![
                tag(x, 1, reader_tag_x), tag(wa, 1, reader_tag_a), 
                tag(a_x_wa, 1, gemm_tag_a), tag(bc_a_x_wa, 1, bc_tag),
                tag(buf_interm, 1, buffer_tag), tag(sq_buf_interm_bc2, 1, gemm_tag_b),
                tag(aw, 1, writer_tag),
            ]
        };

        // Context 2: Lin → Lin  (x → Wa·x → Wb·(·) → write)
        let k2 = {
            let (_, out_x,  x)        = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (_, out_wa, wa)      = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (_, out_wb, wb)      = gen_ar(vec![SymTileDim::Static(1)], ts.clone());
            let (out_a, a_x_wa)           = gen_mm(out_x, out_wa, ts.clone());
            let (out_b, b_a_x_wa)           = gen_mm(out_a, out_wb, ts.clone());
            let (_, aw)               = gen_aw(out_b, ts.clone());
            vec![
                tag(x, 2, reader_tag_x), tag(wa, 2, reader_tag_a), 
                tag(a_x_wa, 2, gemm_tag_a), tag(b_a_x_wa, 2, gemm_tag_b),
                tag(wb, 2, reader_tag_b), 
                tag(aw, 2, writer_tag),
            ]
        };

        let all: Vec<Box<dyn Node>> = [k1, k2].into_iter().flatten().collect();
        run_overlap_pipeline(output_name, all, 16, par_factor, mini_fabric());
    }

    /// Two MatmulT maps from the same dynamic-length input (broadcast `x`), then MatmulT(`a`,`b`),
    /// weight `wc`, and write — only the outer dimension of `x` / output is dynamic (`S`).
    ///
    /// ```text
    /// x = addressreader()   // outer dim S (dynamic sequence / batch)
    /// wa, wb = addressreader()
    /// a = x * wa;  b = x * wb   // broadcast x to both
    /// c = a * b
    /// wc = addressreader()
    /// d = c * wc
    /// ```
    ///
    /// Emits `examples/overlap_x_wa_wb_mul_wc_dynamic_seq_pre_downtile.dot` and
    /// `examples/overlap_x_wa_wb_mul_wc_dynamic_seq.dot` (post-downtile), logical tile 64×64,
    /// hardware subtiles 16 (`hardware_tile_size`). Single context (one kernel copy).
    #[test]
    fn x_wa_wb_mul_wc_dynamic_seq() {
        let output_name = "examples/overlap_x_wa_wb_mul_wc_dynamic_seq";
        let ts_input = [SymTileDim::Dynamic(parse!("S")), SymTileDim::Static(64)];
        let ts_weight = [SymTileDim::Static(64), SymTileDim::Static(64)];
        let ts_ss = [SymTileDim::Dynamic(parse!("S")), SymTileDim::Dynamic(parse!("S"))];
        let ts_wc = [SymTileDim::Static(64), SymTileDim::Dynamic(parse!("S"))];
        let par_factor = 1;
        let ctx = 1usize;

        let (_, out_x, x) = gen_ar(vec![], ts_input.clone());
        let (out_x_a, out_x_b, bc_x) = gen_bc(out_x, ts_input.clone());
        let (_, out_wa, wa) = gen_ar(vec![], ts_weight.clone());
        let (_, out_wb, wb) = gen_ar(vec![], ts_weight.clone());
        let (out_a, mm_x_wa) = gen_mm(out_x_a, out_wa, ts_input.clone());
        let (out_b, mm_x_wb) = gen_mm(out_x_b, out_wb, ts_input.clone());
        let (out_c, mm_ab) = gen_mm(out_a, out_b, ts_ss.clone());
        let (_, out_wc, wc) = gen_ar(vec![], ts_wc.clone());
        let (out_d, mm_c_wc) = gen_mm(out_c, out_wc, ts_input.clone());
        let (_, aw) = gen_aw_with_shape(out_d, ts_input.clone(), vec![]);
        let all: Vec<Box<dyn Node>> = vec![
            tag(x, ctx, 0),
            tag(bc_x, ctx, 1),
            tag(wa, ctx, 2),
            tag(wb, ctx, 3),
            tag(mm_x_wa, ctx, 4),
            tag(mm_x_wb, ctx, 5),
            tag(mm_ab, ctx, 6),
            tag(wc, ctx, 7),
            tag(mm_c_wc, ctx, 8),
            tag(aw, ctx, 9),
        ];

        run_overlap_pipeline(output_name, all, 16, par_factor, default_fabric());
    }
}
