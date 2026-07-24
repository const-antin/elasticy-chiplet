#[cfg(test)]
pub mod test {
    use dam::channel::ChannelID;
    use crate::hwsim::{
        dot::graph_dot::DotGenerator,
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::{
                Accum, AccumBigTile, AddressReader, AddressReaderRef, AddressWriter, Broadcast, Bufferize, Counter, Deparallelize, Map, MatmulT, Node, Partition, Printer, Promote, RepeatStatic, Threshold, next_id
            },
            tile::SymTileDim,
        },
        passes::{
            broadcast_to_tree::BroadcastToTreePass,
            downtiler::Downtiler,
            flexible_downtiler::{build_merge_tree, build_split_tree},
            partition_to_tree::PartitionToTreePass,
            reassemble_to_tree::ReassembleToTreePass,
        },
        scalar::Scalar,
    };
    use crate::simple_step_perf_parser::{
        run_packing, write_packing_dot, write_packing_summary, run_bluespec_codegen,
    };

    fn make_base_gemm() -> Vec<Box<dyn Node>> {
        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            in_a, out_a, 0,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(2)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(2)],
            false, Scalar::FP32(0.0),
        );
        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            in_b, out_b, 1,
            [SymTileDim::Static(32), SymTileDim::Static(16)],
            vec![SymTileDim::Static(2)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(2)],
            false, Scalar::FP32(0.0),
        );
        let out_c = ChannelID::new();
        let matmul = Map::new_with_tile_size(
            vec![out_a, out_b], out_c,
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
            [SymTileDim::Static(32), SymTileDim::Static(32)],
        );
        let out_final = ChannelID::new();
        let writer = AddressWriter::new_with_tile_size(
            out_c, out_final, 2,
            [SymTileDim::Static(32), SymTileDim::Static(32)],
            vec![SymTileDim::Static(2)],
            Scalar::FP32(0.0),
        );
        vec![Box::new(a), Box::new(b), Box::new(matmul), Box::new(writer)]
    }

    fn extract_subgraph(downtiled: Vec<Box<dyn Node>>) -> (
        Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>
    ) {
        let mut a_ins = vec![];
        let mut b_ins = vec![];
        let mut c_outs = vec![];
        let mut internal = vec![];
        for n in downtiled {
            if let Some(ar) = n.as_any().downcast_ref::<AddressReader>() {
                if ar.file_path_id == 0 { a_ins.push(ar.output); }
                else { b_ins.push(ar.output); }
            } else if let Some(aw) = n.as_any().downcast_ref::<AddressWriter>() {
                c_outs.push(aw.input);
            } else {
                internal.push(n);
            }
        }
        (a_ins, b_ins, c_outs, internal)
    }

    pub fn compile_and_emit(output_name: &str, hardware_tile_size: usize, mut nodes: Vec<Box<dyn Node>>) {
        DotGenerator::write_dot_graph(
            &nodes, None,
            &format!("{}.dot", output_name),
            true,
        );
        println!("Graph written to {}.dot", output_name);

        let max_fan = 3;
        nodes = PartitionToTreePass::run(nodes, max_fan);
        nodes = ReassembleToTreePass::run(nodes, max_fan);
        nodes = BroadcastToTreePass::run(nodes, max_fan);

        let (nodes, packed_groups) =
            run_packing(nodes, "packing_sweep_results_multi_detailed.csv");

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, None);

        println!("BSV output: {}/PackedConfigs.bsv", output_name);
    }

    #[test]
    fn compile_intensity_dispatch_gemm() {
        // cargo test --package hwsim --lib -- dispatch_graphs::test::compile_intensity_dispatch_gemm --exact --show-output
        let output_name = "examples/intensity_dispatch_gemm";
        let hardware_tile_size = 16;
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let w_rows = 2;
        let w_cols = 2;

        // ===== 3x3 SYSTOLIC PATH via Downtiler =====
        let hi_all = Downtiler::downtile(make_base_gemm(), hardware_tile_size, w_rows);
        let (a_hi_ins, b_hi_ins, _c_hi_outs, _hi_internal) = extract_subgraph(hi_all);

        println!("3x3 systolic subgraph: {} A ins, {} B ins",
            a_hi_ins.len(), b_hi_ins.len());

        // ===== TOP-LEVEL: AR_A (activations) → Threshold → Bufferize(r=1) → Partition =====
        let ar_a_in = ChannelID::new();
        let ar_a_out = ChannelID::new();
        let ar_a = AddressReader::new_with_tile_size(
            ar_a_in, ar_a_out, 0,
            tile.clone(),
            vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(w_rows)],
            vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(w_rows)],
            vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(w_rows)],
            false, Scalar::FP32(0.0),
        );

        let thresh_data = ChannelID::new();
        let thresh_pred = ChannelID::new();
        let threshold = Threshold::new(ar_a_out, thresh_data, thresh_pred, 0, 2);

        let thresh_tok = ChannelID::new();
        let thresh_data_buf = ChannelID::new();
        let thresh_buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![thresh_data], vec![thresh_tok], vec![thresh_tok], vec![thresh_data_buf],
            1, vec![], false, None, next_id(), tile.clone(),
        );

        let pred_for_data = ChannelID::new();
        let pred_for_trigger = ChannelID::new();
        let pred_broadcast = Broadcast::new_with_tile_size(
            thresh_pred, vec![pred_for_data, pred_for_trigger], tile.clone(),
        );

        let a_gemv = ChannelID::new();
        let a_systolic = ChannelID::new();
        let part_a = Partition::new(thresh_data_buf, pred_for_data, vec![a_gemv, a_systolic], 1, 0);

        // Counter(max=1) → Partition by pred → trigger for each branch
        let counter_out = ChannelID::new();
        let counter = Counter::new(None, counter_out, 1);

        let trigger_gemv = ChannelID::new();
        let trigger_systolic = ChannelID::new();
        let part_trigger = Partition::new(
            counter_out, pred_for_trigger,
            vec![trigger_gemv, trigger_systolic], 1, 0,
        );

        // ===== 2x2 SYSTOLIC PATH WIRING =====
        let split_a_hi = build_split_tree(a_systolic, &a_hi_ins);

        let ar_b_hi_out = ChannelID::new();
        let ar_b_hi = AddressReaderRef::new_with_tile_size(
            trigger_systolic, ar_b_hi_out, 1,
            tile.clone(), false,
            vec![SymTileDim::Static(1), SymTileDim::Static(2), SymTileDim::Static(2)],
            vec![SymTileDim::Static(1), SymTileDim::Static(2), SymTileDim::Static(2)],
            vec![SymTileDim::Static(1), SymTileDim::Static(2), SymTileDim::Static(2)],
            0, Scalar::FP32(0.0),
        );
        let split_b_hi = build_split_tree(ar_b_hi_out, &b_hi_ins);

        // ===== PRINTERS FOR SYSTOLIC PATH =====
        let mut systolic_printers: Vec<Box<dyn Node>> = vec![];
        for &ch in a_hi_ins.iter().chain(b_hi_ins.iter()) {
            systolic_printers.push(Box::new(Printer::new_with_tile_size(ch, tile.clone())));
        }

        // ===== GEMV PATH (truncated with printers) =====
        let mut gemv_nodes: Vec<Box<dyn Node>> = vec![];

        // A from Partition → Bufferize(rank=1) → split tree → printers
        let a_tok = ChannelID::new();
        let a_data_out_r4 = ChannelID::new();
        let a_buf_r4 = Bufferize::new_inlined_streamify_with_tile_size(
            vec![a_gemv], vec![a_tok], vec![a_tok], vec![a_data_out_r4],
            1, vec![], false, None, next_id(), tile.clone(),
        );
        gemv_nodes.push(Box::new(a_buf_r4));

        let mut a_data_out_r3 = vec![];
        for _ in 0..w_cols {
            a_data_out_r3.push(ChannelID::new());
        }
        let a_data_out_r3_nodes = build_split_tree(a_data_out_r4, &a_data_out_r3);
        gemv_nodes.extend(a_data_out_r3_nodes);

        for &ch in a_data_out_r3.iter() {
            gemv_nodes.push(Box::new(Printer::new_with_tile_size(ch, tile.clone())));
        }

        // Broadcast trigger_gemv → AddressReaderRefs → printers
        let trigger_gemv_outs: Vec<ChannelID> = (0..w_cols).map(|_| ChannelID::new()).collect();
        let broadcast_gemv_trigger = Broadcast::new_with_tile_size(
            trigger_gemv, trigger_gemv_outs.clone(), tile.clone(),
        );
        gemv_nodes.push(Box::new(broadcast_gemv_trigger));

        for i in 0..w_cols {
            let ar_out = ChannelID::new();
            let ar = AddressReaderRef::new_with_tile_size(
                trigger_gemv_outs[i], ar_out, 20 + i,
                tile.clone(), false,
                vec![SymTileDim::Static(1), SymTileDim::Static(2), SymTileDim::Static(2)],
                vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1)],
                vec![SymTileDim::Static(1), SymTileDim::Static(2), SymTileDim::Static(2)],
                0, Scalar::FP32(0.0),
            );
            gemv_nodes.push(Box::new(ar));
            gemv_nodes.push(Box::new(Printer::new_with_tile_size(ar_out, tile.clone())));
        }

        // ===== ASSEMBLE FULL GRAPH =====
        let mut nodes: Vec<Box<dyn Node>> = vec![
            Box::new(ar_a),
            Box::new(threshold),
            Box::new(thresh_buf),
            Box::new(pred_broadcast),
            Box::new(part_a),
            Box::new(counter),
            Box::new(part_trigger),
            // Systolic path (split trees + AR_B_ref + printers)
            Box::new(ar_b_hi),
        ];
        nodes.extend(split_a_hi);
        nodes.extend(split_b_hi);
        nodes.extend(systolic_printers);
        // GEMV path (split tree + ARRefs + printers)
        nodes.extend(gemv_nodes);

        println!("Total graph: {} nodes", nodes.len());

        compile_and_emit(output_name, hardware_tile_size, nodes);

        println!("Intensity dispatch GEMM compiled successfully (truncated with printers)!");
    }

    #[test]
    fn compile_fusion_dispatch_gemm() {
        // cargo test --package hwsim --lib -- dispatch_graphs::test::compile_fusion_dispatch_gemm --exact --show-output
        let output_name = "examples/fusion_dispatch_gemm";
        let hardware_tile_size = 16;
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let par_factor = 4;
        let n_stages = 4;

        // ================================================================
        // UNFUSED PATH: 4 systolic stages (par=4), memory boundaries
        // ================================================================
        let mut unfused_stages: Vec<(Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>)> = Vec::new();
        for _ in 0..n_stages {
            let all = Downtiler::downtile(make_base_gemm(), hardware_tile_size, par_factor);
            unfused_stages.push(extract_subgraph(all));
        }

        println!("Unfused stages generated: {} stages, par_factor={}", n_stages, par_factor);
        for (i, (a, b, c, int)) in unfused_stages.iter().enumerate() {
            println!("  Stage {}: {} A ins, {} B ins, {} C outs, {} internal nodes",
                i, a.len(), b.len(), c.len(), int.len());
        }

        // ================================================================
        // FUSED PATH: 4 single-PE stages (par=1), directly chained
        // ================================================================
        let mut fused_stages: Vec<(Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>)> = Vec::new();
        for _ in 0..n_stages {
            let all = Downtiler::downtile(make_base_gemm(), hardware_tile_size, 1);
            fused_stages.push(extract_subgraph(all));
        }

        println!("Fused stages generated: {} stages, par_factor=1", n_stages);
        for (i, (a, b, c, int)) in fused_stages.iter().enumerate() {
            println!("  Stage {}: {} A ins, {} B ins, {} C outs, {} internal nodes",
                i, a.len(), b.len(), c.len(), int.len());
        }

        // ================================================================
        // TOP-LEVEL DISPATCH: AR_A → Threshold → Bufferize(r=1) → Partition
        // ================================================================
        let ar_a_in = ChannelID::new();
        let ar_a_out = ChannelID::new();
        let ar_a = AddressReader::new_with_tile_size(
            ar_a_in, ar_a_out, 0,
            tile.clone(),
            vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
            vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1)],
            vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
            false, Scalar::FP32(0.0),
        );

        let thresh_data = ChannelID::new();
        let thresh_pred = ChannelID::new();
        let threshold = Threshold::new(ar_a_out, thresh_data, thresh_pred, 1, 2);

        let thresh_tok = ChannelID::new();
        let thresh_data_buf = ChannelID::new();
        let thresh_buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![thresh_data], vec![thresh_tok], vec![thresh_tok], vec![thresh_data_buf],
            1, vec![], false, None, next_id(), tile.clone(),
        );

        let pred_for_data = ChannelID::new();
        let pred_for_trigger = ChannelID::new();
        let pred_broadcast = Broadcast::new_with_tile_size(
            thresh_pred, vec![pred_for_data, pred_for_trigger], tile.clone(),
        );

        let a_fused = fused_stages[0].0[0];
        let a_unfused = ChannelID::new();
        let part_a = Partition::new(thresh_data_buf, pred_for_data, vec![a_fused, a_unfused], 2, 0);

        // Counter(max=1) → Partition by pred → trigger for each branch
        let counter_out = ChannelID::new();
        let counter = Counter::new(None, counter_out, 1);

        let trigger_fused = ChannelID::new();
        let trigger_unfused = ChannelID::new();
        let part_trigger = Partition::new(
            counter_out, pred_for_trigger,
            vec![trigger_fused, trigger_unfused], 2, 0,
        );

        // ================================================================
        // UNFUSED PATH WIRING
        // ================================================================
        let mut unfused_nodes: Vec<Box<dyn Node>> = vec![];

        let split_a_unfused = build_split_tree(a_unfused, &unfused_stages[0].0);
        unfused_nodes.extend(split_a_unfused);

        // Broadcast trigger_unfused to 4 per-stage weight ARs
        let trigger_unfused_outs: Vec<ChannelID> = (0..n_stages).map(|_| ChannelID::new()).collect();
        let broadcast_trigger_unfused = Broadcast::new_with_tile_size(
            trigger_unfused, trigger_unfused_outs.clone(), tile.clone(),
        );
        unfused_nodes.push(Box::new(broadcast_trigger_unfused));

        for i in 0..n_stages {
            let ar_b_out = ChannelID::new();
            let ar_b = AddressReaderRef::new_with_tile_size(
                trigger_unfused_outs[i], ar_b_out, 100 + i,
                tile.clone(), false,
                vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
                vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1)],
                vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
                0, Scalar::FP32(0.0),
            );
            unfused_nodes.push(Box::new(ar_b));
            let split_b = build_split_tree(ar_b_out, &unfused_stages[i].1);
            unfused_nodes.extend(split_b);
        }

        // Per-lane Buf(r=4)+RS boundaries between consecutive stages
        for i in 0..n_stages - 1 {
            let ref c_outs = unfused_stages[i].2;
            let ref a_ins_next = unfused_stages[i + 1].0;
            for lane in 0..par_factor {
                let tok_out = ChannelID::new();
                let tok_in = ChannelID::new();
                let boundary_buf = Bufferize::new_inlined_streamify_with_tile_size(
                    vec![c_outs[lane]], vec![tok_out], vec![tok_in], vec![a_ins_next[lane]],
                    4, vec![], false, None, next_id(), tile.clone(),
                );
                let boundary_rpt = RepeatStatic::new_with_tile_size(tok_out, 1, tok_in, tile.clone());
                unfused_nodes.push(Box::new(boundary_buf));
                unfused_nodes.push(Box::new(boundary_rpt));
            }
        }

        // Deparallelize(4) final stage outputs → single AW
        let depar_unfused_out = ChannelID::new();
        let depar_unfused = Deparallelize::new(unfused_stages[n_stages - 1].2.clone(), depar_unfused_out);
        unfused_nodes.push(Box::new(depar_unfused));

        let aw_unfused_out = ChannelID::new();
        let aw_unfused = AddressWriter::new_with_tile_size(
            depar_unfused_out, aw_unfused_out, 200,
            tile.clone(),
            vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
            Scalar::FP32(0.0),
        );
        unfused_nodes.push(Box::new(aw_unfused));

        for (_, _, _, internal) in unfused_stages {
            unfused_nodes.extend(internal);
        }

        // ================================================================
        // FUSED PATH WIRING
        // ================================================================
        let mut fused_nodes: Vec<Box<dyn Node>> = vec![];

        let trigger_fused_outs: Vec<ChannelID> = (0..n_stages).map(|_| ChannelID::new()).collect();
        let broadcast_trigger_fused = Broadcast::new_with_tile_size(
            trigger_fused, trigger_fused_outs.clone(), tile.clone(),
        );
        fused_nodes.push(Box::new(broadcast_trigger_fused));

        for i in 0..n_stages {
            let ar_b = AddressReaderRef::new_with_tile_size(
                trigger_fused_outs[i], fused_stages[i].1[0], 300 + i,
                tile.clone(), false,
                vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
                vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(1)],
                vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
                0, Scalar::FP32(0.0),
            );
            fused_nodes.push(Box::new(ar_b));
        }

        // Chain stages: rewrite stage_{i+1}'s a_in to stage_i's c_out
        for i in 0..n_stages - 1 {
            let prev_c_out = fused_stages[i].2[0];
            let next_a_in = fused_stages[i + 1].0[0];
            for node in fused_stages[i + 1].3.iter_mut() {
                node.rewrite_source(next_a_in, vec![prev_c_out]);
            }
        }

        // AW for fused path
        let aw_fused_out = ChannelID::new();
        let aw_fused = AddressWriter::new_with_tile_size(
            fused_stages[n_stages - 1].2[0], aw_fused_out, 400,
            tile.clone(),
            vec![SymTileDim::Static(8), SymTileDim::Static(8), SymTileDim::Static(8)],
            Scalar::FP32(0.0),
        );
        fused_nodes.push(Box::new(aw_fused));

        for (_, _, _, internal) in fused_stages {
            fused_nodes.extend(internal);
        }

        // ================================================================
        // ASSEMBLE FULL GRAPH
        // ================================================================
        let mut nodes: Vec<Box<dyn Node>> = vec![
            Box::new(ar_a),
            Box::new(threshold),
            Box::new(thresh_buf),
            Box::new(pred_broadcast),
            Box::new(part_a),
            Box::new(counter),
            Box::new(part_trigger),
        ];
        nodes.extend(unfused_nodes);
        nodes.extend(fused_nodes);

        println!("Total graph: {} nodes", nodes.len());

        compile_and_emit(output_name, hardware_tile_size, nodes);

        println!("Fusion dispatch GEMM compiled successfully!");
        println!("Unfused path: {} x {}x{} systolic stages + Buf(r=4) boundaries", n_stages, par_factor, par_factor);
        println!("Fused path: {} x single-PE stages, directly chained", n_stages);
    }

    #[test]
    fn compile_chained_skinny_gemm_par1() {
        // cargo test --package hwsim --lib -- dispatch_graphs::test::compile_chained_skinny_gemm_par1 --exact --show-output
        let output_name = "examples/chained_skinny_gemm_par1";
        let hardware_tile_size = 8;
        let tile = [SymTileDim::Static(8), SymTileDim::Static(8)];
        let n_stages = 4;

        // Base GEMM: C[8,128] = A[8,128] × B[128,128]^T
        // tile_size covers the full M dimension; tensor_shape covers K reduction.
        fn make_skinny_base_gemm() -> Vec<Box<dyn Node>> {
            let in_a = ChannelID::new();
            let out_a = ChannelID::new();
            let a = AddressReader::new_with_tile_size(
                in_a, out_a, 0,
                [SymTileDim::Static(8), SymTileDim::Static(128)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                false, Scalar::FP32(0.0),
            );
            let in_b = ChannelID::new();
            let out_b = ChannelID::new();
            let b = AddressReader::new_with_tile_size(
                in_b, out_b, 1,
                [SymTileDim::Static(128), SymTileDim::Static(128)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                false, Scalar::FP32(0.0),
            );
            let out_c = ChannelID::new();
            let matmul = Map::new_with_tile_size(
                vec![out_a, out_b], out_c,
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
                [SymTileDim::Static(8), SymTileDim::Static(128)],
            );
            let out_final = ChannelID::new();
            let writer = AddressWriter::new_with_tile_size(
                out_c, out_final, 2,
                [SymTileDim::Static(8), SymTileDim::Static(128)],
                vec![SymTileDim::Static(1)],
                Scalar::FP32(0.0),
            );
            vec![Box::new(a), Box::new(b), Box::new(matmul), Box::new(writer)]
        }

        let mut stages: Vec<(
            Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>
        )> = Vec::new();
        for _ in 0..n_stages {
            let all = Downtiler::downtile(make_skinny_base_gemm(), hardware_tile_size, 1);
            stages.push(extract_subgraph(all));
        }

        println!("{} skinny GEMM stages (par=1, hw={})", n_stages, hardware_tile_size);
        for (i, (a, b, c, int)) in stages.iter().enumerate() {
            println!("  Stage {}: {} A ins, {} B ins, {} C outs, {} internal",
                i, a.len(), b.len(), c.len(), int.len());
        }

        // Chain stages: stage[i] c_out → stage[i+1] a_in
        for i in 0..n_stages - 1 {
            let prev_c_out = stages[i].2[0];
            let next_a_in = stages[i + 1].0[0];
            for node in stages[i + 1].3.iter_mut() {
                node.rewrite_source(next_a_in, vec![prev_c_out]);
            }
        }

        // AR_A: input activation 8×128 → 16 tiles of [8,8]
        // Downtiled shape: tensor=[1,1,16], stride=[16,8,1], out=[1,1,16]
        let ar_a_in = ChannelID::new();
        let ar_a = AddressReader::new_with_tile_size(
            ar_a_in, stages[0].0[0], 0,
            tile.clone(),
            vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(16)],
            vec![SymTileDim::Static(16), SymTileDim::Static(8), SymTileDim::Static(1)],
            vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(16)],
            false, Scalar::FP32(0.0),
        );

        let mut nodes: Vec<Box<dyn Node>> = vec![Box::new(ar_a)];

        // Per-stage weight ARs: 128×128 → 256 tiles of [8,8]
        // Downtiled shape: tensor=[1,16,16], stride=[256,8,1], out=[1,16,16]
        for i in 0..n_stages {
            let ar_b_in = ChannelID::new();
            let ar_b = AddressReader::new_with_tile_size(
                ar_b_in, stages[i].1[0], 10 + i,
                tile.clone(),
                vec![SymTileDim::Static(1), SymTileDim::Static(16), SymTileDim::Static(16)],
                vec![SymTileDim::Static(256), SymTileDim::Static(8), SymTileDim::Static(1)],
                vec![SymTileDim::Static(1), SymTileDim::Static(16), SymTileDim::Static(16)],
                false, Scalar::FP32(0.0),
            );
            nodes.push(Box::new(ar_b));
        }

        // AW: final output 8×128
        let aw_out = ChannelID::new();
        let aw = AddressWriter::new_with_tile_size(
            stages[n_stages - 1].2[0], aw_out, 100,
            tile.clone(),
            vec![SymTileDim::Static(1), SymTileDim::Static(1), SymTileDim::Static(16)],
            Scalar::FP32(0.0),
        );
        nodes.push(Box::new(aw));

        for (_, _, _, internal) in stages {
            nodes.extend(internal);
        }

        println!("Total graph: {} nodes", nodes.len());
        compile_and_emit(output_name, hardware_tile_size, nodes);
        println!("Chained skinny GEMM par1: 4× (8×128 × 128×128), directly chained");
    }

    #[test]
    fn compile_chained_par4_gemm_buf4() {
        // cargo test --package hwsim --lib -- dispatch_graphs::test::compile_chained_par4_gemm_buf4 --exact --show-output
        let output_name = "examples/chained_par4_gemm_buf4";
        let hardware_tile_size = 8;
        let tile = [SymTileDim::Static(8), SymTileDim::Static(8)];
        let par_factor = 4;
        let n_stages = 4;

        // Base GEMM: C[128,128] = A[128,128] × B[128,128]^T
        fn make_full_base_gemm() -> Vec<Box<dyn Node>> {
            let in_a = ChannelID::new();
            let out_a = ChannelID::new();
            let a = AddressReader::new_with_tile_size(
                in_a, out_a, 0,
                [SymTileDim::Static(128), SymTileDim::Static(128)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                false, Scalar::FP32(0.0),
            );
            let in_b = ChannelID::new();
            let out_b = ChannelID::new();
            let b = AddressReader::new_with_tile_size(
                in_b, out_b, 1,
                [SymTileDim::Static(128), SymTileDim::Static(128)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(1)],
                false, Scalar::FP32(0.0),
            );
            let out_c = ChannelID::new();
            let matmul = Map::new_with_tile_size(
                vec![out_a, out_b], out_c,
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
                [SymTileDim::Static(128), SymTileDim::Static(128)],
            );
            let out_final = ChannelID::new();
            let writer = AddressWriter::new_with_tile_size(
                out_c, out_final, 2,
                [SymTileDim::Static(128), SymTileDim::Static(128)],
                vec![SymTileDim::Static(1)],
                Scalar::FP32(0.0),
            );
            vec![Box::new(a), Box::new(b), Box::new(matmul), Box::new(writer)]
        }

        let mut stages: Vec<(
            Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>
        )> = Vec::new();
        for _ in 0..n_stages {
            let all = Downtiler::downtile(make_full_base_gemm(), hardware_tile_size, par_factor);
            stages.push(extract_subgraph(all));
        }

        println!("{} stages, par_factor={}, hw={}", n_stages, par_factor, hardware_tile_size);
        for (i, (a, b, c, int)) in stages.iter().enumerate() {
            println!("  Stage {}: {} A ins, {} B ins, {} C outs, {} internal",
                i, a.len(), b.len(), c.len(), int.len());
        }

        let mut nodes: Vec<Box<dyn Node>> = vec![];

        // AR_A: 128×128 input → shape [4,4,4,4] in tiles of [8,8]
        let ar_a_in = ChannelID::new();
        let ar_a_out = ChannelID::new();
        let ar_a = AddressReader::new_with_tile_size(
            ar_a_in, ar_a_out, 0,
            tile.clone(),
            vec![
                SymTileDim::Static(4), SymTileDim::Static(4),
                SymTileDim::Static(4), SymTileDim::Static(4),
            ],
            vec![
                SymTileDim::Static(64), SymTileDim::Static(16),
                SymTileDim::Static(4), SymTileDim::Static(1),
            ],
            vec![
                SymTileDim::Static(4), SymTileDim::Static(4),
                SymTileDim::Static(4), SymTileDim::Static(4),
            ],
            false, Scalar::FP32(0.0),
        );
        nodes.push(Box::new(ar_a));
        let split_a = build_split_tree(ar_a_out, &stages[0].0);
        nodes.extend(split_a);

        // Per-stage weight ARs: 4 separate ARs per stage (one per systolic lane)
        // Each AR reads 1/4 of the 128×128 weight = 64 tiles of [8,8]
        for i in 0..n_stages {
            for lane in 0..par_factor {
                let ar_b_in = ChannelID::new();
                let ar_b = AddressReader::new_with_tile_size(
                    ar_b_in, stages[i].1[lane], 10 + i * par_factor + lane,
                    tile.clone(),
                    vec![
                        SymTileDim::Static(4), SymTileDim::Static(4),
                        SymTileDim::Static(4),
                    ],
                    vec![
                        SymTileDim::Static(16), SymTileDim::Static(4),
                        SymTileDim::Static(1),
                    ],
                    vec![
                        SymTileDim::Static(4), SymTileDim::Static(4),
                        SymTileDim::Static(4),
                    ],
                    false, Scalar::FP32(0.0),
                );
                nodes.push(Box::new(ar_b));
            }
        }

        // Bufferize(rank=4) + RepeatStatic(1) between consecutive stages
        for i in 0..n_stages - 1 {
            let ref c_outs = stages[i].2;
            let ref a_ins_next = stages[i + 1].0;
            for lane in 0..par_factor {
                let tok_out = ChannelID::new();
                let tok_in = ChannelID::new();
                let boundary_buf = Bufferize::new_inlined_streamify_with_tile_size(
                    vec![c_outs[lane]], vec![tok_out], vec![tok_in], vec![a_ins_next[lane]],
                    4, vec![], false, None, next_id(), tile.clone(),
                );
                let boundary_rpt = RepeatStatic::new_with_tile_size(
                    tok_out, 1, tok_in, tile.clone(),
                );
                nodes.push(Box::new(boundary_buf));
                nodes.push(Box::new(boundary_rpt));
            }
        }

        // Deparallelize(4) final stage → AW
        let depar_out = ChannelID::new();
        let depar = Deparallelize::new(stages[n_stages - 1].2.clone(), depar_out);
        nodes.push(Box::new(depar));

        let aw_out = ChannelID::new();
        let aw = AddressWriter::new_with_tile_size(
            depar_out, aw_out, 100,
            tile.clone(),
            vec![
                SymTileDim::Static(4), SymTileDim::Static(4),
                SymTileDim::Static(4), SymTileDim::Static(4),
            ],
            Scalar::FP32(0.0),
        );
        nodes.push(Box::new(aw));

        for (_, _, _, internal) in stages {
            nodes.extend(internal);
        }

        println!("Total graph: {} nodes", nodes.len());
        compile_and_emit(output_name, hardware_tile_size, nodes);
        println!("Chained par4 GEMM buf4: 4× (128×128 × 128×128), 4×4 systolic, Buf(4) boundaries");
    }

    #[test]
    fn compile_llm_layer_par1() {
        // cargo test --package hwsim --lib -- dispatch_graphs::test::compile_llm_layer_par1 --exact --show-output
        //
        // Full transformer decoder layer (non-MoE, LLaMA-style) with flash attention.
        // par_factor=1, no partition/reassemble.
        //
        // Graph structure:
        //   [QKV Projections] → [Attention QK^T] → [Softmax] → [Attention @V]
        //     → [O Projection] → [Residual Add] → [SwiGLU FFN] → [Residual Add]
        //
        // Memory file IDs:
        //   0: x input          1: W_Q   2: W_K   3: W_V   4: W_O
        //   5: W_gate  6: W_up  7: W_down
        //  10: Q  11: K  12: V  13: attn_scores  14: attn_out  15: x2  20: output

        let output_name = "examples/llm_layer_par1";
        let hardware_tile_size = 16;
        let par_factor = 1;

        let b = 64usize;
        let d = 256usize;
        let n_heads = 4usize;
        let d_head = d / n_heads;
        let d_ff = 512usize;
        let tile_b = 16usize;
        let tile_d = 16usize;

        let s = |v: usize| SymTileDim::Static(v);
        let mut nodes: Vec<Box<dyn Node>> = vec![];

        // ============================================================
        // PHASE 1: QKV PROJECTIONS
        // Q = x @ W_Q^T,  K = x @ W_K^T,  V = x @ W_V^T
        // x: [b,d], tile [d, tile_b].  W: [d,d], tile [d, tile_d], transposed.
        // Iteration: [1, b/tile_b, d/tile_d, 1]
        // ============================================================

        let qkv_iter = vec![s(1), s(b / tile_b), s(d / tile_d), s(1)];

        let in_x = ChannelID::new();
        let out_x = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_x, out_x, 0,
            [s(d), s(tile_b)],
            qkv_iter.clone(), qkv_iter.clone(), qkv_iter.clone(),
            false, Scalar::FP32(0.0),
        )));

        let x_q = ChannelID::new();
        let x_k = ChannelID::new();
        let x_v = ChannelID::new();
        nodes.push(Box::new(Broadcast::new_with_tile_size(
            out_x, vec![x_q, x_k, x_v],
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d / tile_d), s(1), s(d), s(tile_b)]),
        )));

        let matmul_t_fn = TypelessFunction {
            operations: vec![(
                Operation::MatmulT(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ), vec![0],
            )],
            n_inputs: 2, n_outputs: 1,
        };
        let add_fn = TypelessFunction {
            operations: vec![(
                Operation::Add(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ), vec![0],
            )],
            n_inputs: 2, n_outputs: 1,
        };

        let qkv_mm_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d / tile_d), s(1), s(tile_d), s(tile_b)],
        );
        let qkv_acc_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d / tile_d), s(tile_d), s(tile_b)],
        );
        let qkv_acc_iter = vec![s(1), s(b / tile_b), s(d / tile_d)];

        // Q/K/V projections share the same structure, differing only in weight file and output file.
        let mut qkv_outputs = vec![];
        for (x_in, w_file, out_file) in [(x_q, 1, 10), (x_k, 2, 11), (x_v, 3, 12)] {
            let w_in = ChannelID::new();
            let w_out = ChannelID::new();
            nodes.push(Box::new(AddressReader::new_with_tile_size(
                w_in, w_out, w_file,
                [s(d), s(tile_d)],
                qkv_iter.clone(), qkv_iter.clone(), qkv_iter.clone(),
                true, Scalar::FP32(0.0),
            )));

            let mm_out = ChannelID::new();
            nodes.push(Box::new(Map::new_with_tile_size(
                vec![x_in, w_out], mm_out,
                matmul_t_fn.clone(), qkv_mm_tile.clone(),
            )));

            let acc_out = ChannelID::new();
            nodes.push(Box::new(Accum::new_with_tile_size(
                vec![mm_out], acc_out,
                add_fn.clone(), 1, Scalar::FP32(0.0),
                qkv_acc_tile.clone(),
            )));

            let aw_out = ChannelID::new();
            nodes.push(Box::new(AddressWriter::new_with_tile_size(
                acc_out, aw_out, out_file,
                qkv_acc_tile.clone(),
                qkv_acc_iter.clone(),
                Scalar::FP32(0.0),
            )));
            qkv_outputs.push(acc_out);
        }

        // ============================================================
        // PHASE 2: ATTENTION — Q @ K^T (per-head)
        // Q_h, K_h: [b, d_head] per head, tile [d_head, tile_b]
        // scores_h = Q_h @ K_h^T → [b, b], tile [tile_b, tile_b]
        // Iteration: [n_heads, b/tile_b, b/tile_b, 1]
        // ============================================================

        let attn_qk_iter = vec![s(n_heads), s(b / tile_b), s(b / tile_b), s(1)];
        let attn_qk_mm_tile = Downtiler::crop_shape(
            &[s(n_heads), s(b / tile_b), s(b / tile_b), s(1), s(tile_b), s(tile_b)],
        );
        let attn_qk_acc_tile = Downtiler::crop_shape(
            &[s(n_heads), s(b / tile_b), s(b / tile_b), s(tile_b), s(tile_b)],
        );
        let attn_qk_acc_iter = vec![s(n_heads), s(b / tile_b), s(b / tile_b)];

        let in_q = ChannelID::new();
        let out_q = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_q, out_q, 10,
            [s(d_head), s(tile_b)],
            attn_qk_iter.clone(), attn_qk_iter.clone(), attn_qk_iter.clone(),
            false, Scalar::FP32(0.0),
        )));

        let in_k = ChannelID::new();
        let out_k = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_k, out_k, 11,
            [s(d_head), s(tile_b)],
            attn_qk_iter.clone(), attn_qk_iter.clone(), attn_qk_iter.clone(),
            true, Scalar::FP32(0.0),
        )));

        let qk_mm_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![out_q, out_k], qk_mm_out,
            matmul_t_fn.clone(), attn_qk_mm_tile.clone(),
        )));

        let qk_acc_out = ChannelID::new();
        nodes.push(Box::new(Accum::new_with_tile_size(
            vec![qk_mm_out], qk_acc_out,
            add_fn.clone(), 1, Scalar::FP32(0.0),
            attn_qk_acc_tile.clone(),
        )));

        // Softmax (simplified as Exp — online softmax details omitted)
        let softmax_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![qk_acc_out], softmax_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Exp(BaseOp::Variable(0, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 1, n_outputs: 1,
            },
            attn_qk_acc_tile.clone(),
        )));

        let scores_aw_out = ChannelID::new();
        nodes.push(Box::new(AddressWriter::new_with_tile_size(
            softmax_out, scores_aw_out, 13,
            attn_qk_acc_tile.clone(),
            attn_qk_acc_iter.clone(),
            Scalar::FP32(0.0),
        )));

        // ============================================================
        // PHASE 3: ATTENTION — softmax(scores) @ V
        // scores: [b, b] per head, tile [tile_b, tile_b]
        // V: [b, d_head] per head, tile [tile_b, tile_d] (transposed read)
        // out: [d_head, tile_b] per head
        // Iteration: [n_heads, b/tile_b, d_head/tile_d, b/tile_b]
        //   (contraction over b_kv, the innermost dim)
        // ============================================================

        let attn_v_iter = vec![s(n_heads), s(b / tile_b), s(d_head / tile_d), s(b / tile_b)];
        let attn_v_mm_tile = Downtiler::crop_shape(
            &[s(n_heads), s(b / tile_b), s(d_head / tile_d), s(b / tile_b), s(tile_d), s(tile_b)],
        );
        let attn_v_acc_tile = Downtiler::crop_shape(
            &[s(n_heads), s(b / tile_b), s(d_head / tile_d), s(tile_d), s(tile_b)],
        );
        let attn_v_acc_iter = vec![s(n_heads), s(b / tile_b), s(d_head / tile_d)];

        let in_scores = ChannelID::new();
        let out_scores = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_scores, out_scores, 13,
            [s(tile_b), s(tile_b)],
            attn_v_iter.clone(), attn_v_iter.clone(), attn_v_iter.clone(),
            false, Scalar::FP32(0.0),
        )));

        let in_v = ChannelID::new();
        let out_v = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_v, out_v, 12,
            [s(tile_b), s(tile_d)],
            attn_v_iter.clone(), attn_v_iter.clone(), attn_v_iter.clone(),
            true, Scalar::FP32(0.0),
        )));

        let av_mm_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![out_scores, out_v], av_mm_out,
            matmul_t_fn.clone(), attn_v_mm_tile.clone(),
        )));

        let av_acc_out = ChannelID::new();
        nodes.push(Box::new(Accum::new_with_tile_size(
            vec![av_mm_out], av_acc_out,
            add_fn.clone(), 1, Scalar::FP32(0.0),
            attn_v_acc_tile.clone(),
        )));

        let attn_aw_out = ChannelID::new();
        nodes.push(Box::new(AddressWriter::new_with_tile_size(
            av_acc_out, attn_aw_out, 14,
            attn_v_acc_tile.clone(),
            attn_v_acc_iter.clone(),
            Scalar::FP32(0.0),
        )));

        // ============================================================
        // PHASE 4: O PROJECTION + RESIDUAL ADD
        // o = attn_out @ W_O^T → [b, d]
        // x2 = o + x  (residual connection)
        // attn_out: tile [d, tile_b], iter [1, b/tile_b, d/tile_d, 1]
        // W_O: tile [d, tile_d], transposed
        // ============================================================

        let o_iter = vec![s(1), s(b / tile_b), s(d / tile_d), s(1)];
        let o_mm_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d / tile_d), s(1), s(tile_d), s(tile_b)],
        );
        let o_acc_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d / tile_d), s(tile_d), s(tile_b)],
        );
        let o_acc_iter = vec![s(1), s(b / tile_b), s(d / tile_d)];

        let in_attn = ChannelID::new();
        let out_attn = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_attn, out_attn, 14,
            [s(d), s(tile_b)],
            o_iter.clone(), o_iter.clone(), o_iter.clone(),
            false, Scalar::FP32(0.0),
        )));

        let in_wo = ChannelID::new();
        let out_wo = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_wo, out_wo, 4,
            [s(d), s(tile_d)],
            o_iter.clone(), o_iter.clone(), o_iter.clone(),
            true, Scalar::FP32(0.0),
        )));

        let o_mm_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![out_attn, out_wo], o_mm_out,
            matmul_t_fn.clone(), o_mm_tile.clone(),
        )));

        let o_acc_out = ChannelID::new();
        nodes.push(Box::new(Accum::new_with_tile_size(
            vec![o_mm_out], o_acc_out,
            add_fn.clone(), 1, Scalar::FP32(0.0),
            o_acc_tile.clone(),
        )));

        // Residual: read x again at [tile_d, tile_b] resolution, add to O output
        let in_x_res1 = ChannelID::new();
        let out_x_res1 = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_x_res1, out_x_res1, 0,
            [s(tile_d), s(tile_b)],
            o_acc_iter.clone(), o_acc_iter.clone(), o_acc_iter.clone(),
            false, Scalar::FP32(0.0),
        )));

        let res1_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![o_acc_out, out_x_res1], res1_out,
            add_fn.clone(), o_acc_tile.clone(),
        )));

        let x2_aw_out = ChannelID::new();
        nodes.push(Box::new(AddressWriter::new_with_tile_size(
            res1_out, x2_aw_out, 15,
            o_acc_tile.clone(),
            o_acc_iter.clone(),
            Scalar::FP32(0.0),
        )));

        // ============================================================
        // PHASE 5: SwiGLU FFN
        // gate = x2 @ W_gate^T,  up = x2 @ W_up^T
        // swiglu = SiLU(gate) * up
        // down = swiglu @ W_down^T
        // output = down + x2  (residual connection)
        //
        // x2: [b,d], tile [d, tile_b].
        // W_gate, W_up: [d_ff, d], tile [d, tile_d], transposed.
        // Iteration (gate/up): [1, b/tile_b, d_ff/tile_d, 1]
        // W_down: [d, d_ff], tile [d_ff, tile_d], transposed.
        // Iteration (down): [1, b/tile_b, d/tile_d, d_ff/tile_d]
        // ============================================================

        let ffn_gu_iter = vec![s(1), s(b / tile_b), s(d_ff / tile_d), s(1)];
        let ffn_gu_mm_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d_ff / tile_d), s(1), s(tile_d), s(tile_b)],
        );
        let ffn_gu_acc_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d_ff / tile_d), s(tile_d), s(tile_b)],
        );

        // Load x2 for gate and up paths
        let in_x2 = ChannelID::new();
        let out_x2 = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_x2, out_x2, 15,
            [s(d), s(tile_b)],
            ffn_gu_iter.clone(), ffn_gu_iter.clone(), ffn_gu_iter.clone(),
            false, Scalar::FP32(0.0),
        )));

        let x2_gate = ChannelID::new();
        let x2_up = ChannelID::new();
        nodes.push(Box::new(Broadcast::new_with_tile_size(
            out_x2, vec![x2_gate, x2_up],
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_d), s(1), s(d), s(tile_b)]),
        )));

        // Gate projection: x2 @ W_gate^T
        let in_wg = ChannelID::new();
        let out_wg = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_wg, out_wg, 5,
            [s(d), s(tile_d)],
            ffn_gu_iter.clone(), ffn_gu_iter.clone(), ffn_gu_iter.clone(),
            true, Scalar::FP32(0.0),
        )));

        let gate_mm_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![x2_gate, out_wg], gate_mm_out,
            matmul_t_fn.clone(), ffn_gu_mm_tile.clone(),
        )));

        let gate_acc_out = ChannelID::new();
        nodes.push(Box::new(Accum::new_with_tile_size(
            vec![gate_mm_out], gate_acc_out,
            add_fn.clone(), 1, Scalar::FP32(0.0),
            ffn_gu_acc_tile.clone(),
        )));

        // SiLU on gate
        let silu_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![gate_acc_out], silu_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Silu(BaseOp::Variable(0, ValueType::Float)),
                    vec![0],
                )],
                n_inputs: 1, n_outputs: 1,
            },
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_d), s(1), s(tile_d), s(tile_b)]),
        )));

        // Up projection: x2 @ W_up^T
        let in_wu = ChannelID::new();
        let out_wu = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_wu, out_wu, 6,
            [s(d), s(tile_d)],
            ffn_gu_iter.clone(), ffn_gu_iter.clone(), ffn_gu_iter.clone(),
            true, Scalar::FP32(0.0),
        )));

        let up_mm_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![x2_up, out_wu], up_mm_out,
            matmul_t_fn.clone(), ffn_gu_mm_tile.clone(),
        )));

        let up_acc_out = ChannelID::new();
        nodes.push(Box::new(Accum::new_with_tile_size(
            vec![up_mm_out], up_acc_out,
            add_fn.clone(), 1, Scalar::FP32(0.0),
            ffn_gu_acc_tile.clone(),
        )));

        // Element-wise multiply: SiLU(gate) * up
        let mul_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![silu_out, up_acc_out], mul_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(
                        BaseOp::Variable(0, ValueType::Float),
                        BaseOp::Variable(1, ValueType::Float),
                    ), vec![0],
                )],
                n_inputs: 2, n_outputs: 1,
            },
            Downtiler::crop_shape(&[s(1), s(b / tile_b), s(d_ff / tile_d), s(1), s(tile_d), s(tile_b)]),
        )));

        // Promote: reorder for down projection reduction
        let promote_out = ChannelID::new();
        nodes.push(Box::new(Promote::new_with_tile_size(
            mul_out, promote_out, 1,
            Downtiler::crop_shape(
                &[s(1), s(b / tile_b), s(1), s(d_ff / tile_d), s(tile_d), s(tile_b)],
            ),
        )));

        // Down projection: swiglu @ W_down^T → [b, d]
        let ffn_down_iter = vec![s(1), s(b / tile_b), s(d / tile_d), s(d_ff / tile_d)];
        let ffn_down_mm_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d / tile_d), s(d_ff / tile_d), s(tile_d), s(tile_b)],
        );
        let ffn_down_acc_tile = Downtiler::crop_shape(
            &[s(1), s(b / tile_b), s(d / tile_d), s(tile_d), s(tile_b)],
        );
        let ffn_down_acc_iter = vec![s(1), s(b / tile_b), s(d / tile_d)];

        let in_wd = ChannelID::new();
        let out_wd = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_wd, out_wd, 7,
            [s(d_ff), s(tile_d)],
            ffn_down_iter.clone(), ffn_down_iter.clone(), ffn_down_iter.clone(),
            true, Scalar::FP32(0.0),
        )));

        let down_mm_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![out_wd, promote_out], down_mm_out,
            matmul_t_fn.clone(), ffn_down_mm_tile.clone(),
        )));

        let down_acc_out = ChannelID::new();
        nodes.push(Box::new(Accum::new_with_tile_size(
            vec![down_mm_out], down_acc_out,
            add_fn.clone(), 1, Scalar::FP32(0.0),
            ffn_down_acc_tile.clone(),
        )));

        // Residual: read x2 again, add to down output
        let in_x2_res = ChannelID::new();
        let out_x2_res = ChannelID::new();
        nodes.push(Box::new(AddressReader::new_with_tile_size(
            in_x2_res, out_x2_res, 15,
            [s(tile_d), s(tile_b)],
            ffn_down_acc_iter.clone(), ffn_down_acc_iter.clone(), ffn_down_acc_iter.clone(),
            false, Scalar::FP32(0.0),
        )));

        let res2_out = ChannelID::new();
        nodes.push(Box::new(Map::new_with_tile_size(
            vec![down_acc_out, out_x2_res], res2_out,
            add_fn.clone(), ffn_down_acc_tile.clone(),
        )));

        // Write final output
        let final_aw_out = ChannelID::new();
        nodes.push(Box::new(AddressWriter::new_with_tile_size(
            res2_out, final_aw_out, 20,
            ffn_down_acc_tile.clone(),
            ffn_down_acc_iter.clone(),
            Scalar::FP32(0.0),
        )));

        // ============================================================
        // COMPILE
        // ============================================================

        println!("LLM layer graph: {} nodes (pre-downtile)", nodes.len());
        println!("  b={b}, d={d}, n_heads={n_heads}, d_head={d_head}, d_ff={d_ff}");

        nodes = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
        println!("After downtile: {} nodes", nodes.len());

        compile_and_emit(output_name, hardware_tile_size, nodes);

        println!("LLM layer par1 compiled successfully!");
        println!("  7 GEMMs: Q, K, V, QK^T, attn@V, O, gate, up, down");
        println!("  Elementwise: softmax(Exp), SiLU, Mul, 2× residual Add");
    }

    #[test]
    fn compile_chained_gemm_buf3() {
        // cargo test --package hwsim --lib -- dispatch_graphs::test::compile_chained_gemm_buf3 --exact --show-output
        //
        // Graph (par_factor=4, hw=16):
        //   AR(x) [8,64,64]  4× AR(y) [8,64,64]
        //          \              /
        //     [4×4 systolic GEMM stage 1]
        //         4 lanes out
        //              |
        //     4× Bufferize(rank=3) + RepeatStatic(1)
        //              |
        //         4 lanes     4× AR(y2) [8,64,64]
        //           \              /
        //     [4×4 systolic GEMM stage 2]
        //         4 lanes out
        //              |
        //       Deparallelize(4)
        //              |
        //           AW(w)
        let output_name = "examples/chained_gemm_buf3";
        let hardware_tile_size = 16;
        let tile = [SymTileDim::Static(16), SymTileDim::Static(16)];
        let par_factor = 4;
        let n_stages = 2;

        // Base GEMM: C[64,64] = A[64,64] × B[64,64]^T, with 8 outer iterations
        fn make_gemm_64x64() -> Vec<Box<dyn Node>> {
            let in_a = ChannelID::new();
            let out_a = ChannelID::new();
            let a = AddressReader::new_with_tile_size(
                in_a, out_a, 0,
                [SymTileDim::Static(64), SymTileDim::Static(64)],
                vec![SymTileDim::Static(8)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(8)],
                false, Scalar::FP32(0.0),
            );
            let in_b = ChannelID::new();
            let out_b = ChannelID::new();
            let b = AddressReader::new_with_tile_size(
                in_b, out_b, 1,
                [SymTileDim::Static(64), SymTileDim::Static(64)],
                vec![SymTileDim::Static(8)],
                vec![SymTileDim::Static(1)],
                vec![SymTileDim::Static(8)],
                false, Scalar::FP32(0.0),
            );
            let out_c = ChannelID::new();
            let matmul = Map::new_with_tile_size(
                vec![out_a, out_b], out_c,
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
                [SymTileDim::Static(64), SymTileDim::Static(64)],
            );
            let out_final = ChannelID::new();
            let writer = AddressWriter::new_with_tile_size(
                out_c, out_final, 2,
                [SymTileDim::Static(64), SymTileDim::Static(64)],
                vec![SymTileDim::Static(8)],
                Scalar::FP32(0.0),
            );
            vec![Box::new(a), Box::new(b), Box::new(matmul), Box::new(writer)]
        }

        // Downtile both stages with par_factor=4
        let mut stages: Vec<(
            Vec<ChannelID>, Vec<ChannelID>, Vec<ChannelID>, Vec<Box<dyn Node>>
        )> = Vec::new();
        for _ in 0..n_stages {
            let all = Downtiler::downtile(make_gemm_64x64(), hardware_tile_size, par_factor);
            stages.push(extract_subgraph(all));
        }

        for (i, (a, b, c, int)) in stages.iter().enumerate() {
            println!("Stage {}: {} A ins, {} B ins, {} C outs, {} internal",
                i, a.len(), b.len(), c.len(), int.len());
        }

        let mut nodes: Vec<Box<dyn Node>> = vec![];

        // AR(x): [8, 64, 64] → 128 tiles of [16,16]
        // 64/16=4 M tiles, 4 K tiles, 8 iterations
        // Iteration order: [8 batches, 4 K tiles, 4 M rows (par interleave)]
        // Innermost dim cycles M rows so split tree distributes to lanes
        let ar_x_in = ChannelID::new();
        let ar_x_out = ChannelID::new();
        let ar_x = AddressReader::new_with_tile_size(
            ar_x_in, ar_x_out, 0,
            tile.clone(),
            vec![SymTileDim::Static(8), SymTileDim::Static(4), SymTileDim::Static(4)],
            vec![SymTileDim::Static(16), SymTileDim::Static(1), SymTileDim::Static(4)],
            vec![SymTileDim::Static(8), SymTileDim::Static(4), SymTileDim::Static(4)],
            false, Scalar::FP32(0.0),
        );
        nodes.push(Box::new(ar_x));
        let split_a = build_split_tree(ar_x_out, &stages[0].0);
        nodes.extend(split_a);

        // Per-stage per-lane weight ARs: each lane reads its N-row slice
        // Per lane: 8 iters × 1 N tile × 4 K tiles = 32 tiles of [16,16]
        for i in 0..n_stages {
            for lane in 0..par_factor {
                let ar_b_in = ChannelID::new();
                let ar_b = AddressReader::new_with_tile_size(
                    ar_b_in, stages[i].1[lane], 10 + i * par_factor + lane,
                    tile.clone(),
                    vec![SymTileDim::Static(8), SymTileDim::Static(1), SymTileDim::Static(4)],
                    vec![SymTileDim::Static(4), SymTileDim::Static(4), SymTileDim::Static(1)],
                    vec![SymTileDim::Static(8), SymTileDim::Static(1), SymTileDim::Static(4)],
                    false, Scalar::FP32(0.0),
                );
                nodes.push(Box::new(ar_b));
            }
        }

        // Per-lane Bufferize(rank=3) + RepeatStatic(1) between stages
        {
            let ref c_outs = stages[0].2;
            let ref a_ins_next = stages[1].0;
            for lane in 0..par_factor {
                let tok_out = ChannelID::new();
                let tok_in = ChannelID::new();
                let boundary_buf = Bufferize::new_inlined_streamify_with_tile_size(
                    vec![c_outs[lane]], vec![tok_out], vec![tok_in], vec![a_ins_next[lane]],
                    3, vec![], false, None, next_id(), tile.clone(),
                );
                let boundary_rpt = RepeatStatic::new_with_tile_size(
                    tok_out, 1, tok_in, tile.clone(),
                );
                nodes.push(Box::new(boundary_buf));
                nodes.push(Box::new(boundary_rpt));
            }
        }

        // Deparallelize(4) final stage → AW
        let depar_out = ChannelID::new();
        let depar = Deparallelize::new(stages[n_stages - 1].2.clone(), depar_out);
        nodes.push(Box::new(depar));

        let aw_out = ChannelID::new();
        let aw = AddressWriter::new_with_tile_size(
            depar_out, aw_out, 100,
            tile.clone(),
            vec![SymTileDim::Static(8), SymTileDim::Static(4), SymTileDim::Static(4)],
            Scalar::FP32(0.0),
        );
        nodes.push(Box::new(aw));

        for (_, _, _, internal) in stages {
            nodes.extend(internal);
        }

        println!("Total graph: {} nodes", nodes.len());
        compile_and_emit(output_name, hardware_tile_size, nodes);
        println!("Chained GEMM buf3 par4: [8,64,64]×[8,64,64], 4×4 systolic, Buf(rank=3) boundary");
    }

    #[test]
    fn my_chained_gemm_buf3() {
        // cargo test --package hwsim --lib -- dispatch_graphs::test::compile_chained_gemm_buf3 --exact --show-output
        //
        // Graph (par_factor=4, hw=16):
        //   AR(x) [8,64,64]  4× AR(y) [8,64,64]
        //          \              /
        //     [4×4 systolic GEMM stage 1]
        //         4 lanes out
        //              |
        //     4× Bufferize(rank=3) + RepeatStatic(1)
        //              |
        //         4 lanes     4× AR(y2) [8,64,64]
        //           \              /
        //     [4×4 systolic GEMM stage 2]
        //         4 lanes out
        //              |
        //       Deparallelize(4)
        //              |
        //           AW(w)
        let mut nodes: Vec<Box<dyn Node>> = vec![];
        let output_name = "examples/chained_gemm_buf3";
        let hardware_tile_size = 8;
        let program_tile_size = [SymTileDim::Static(32), SymTileDim::Static(32*4)];
        let par_factor = 4;

    
        let in_a = ChannelID::new();
        let out_a = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            in_a, out_a, 0,
            program_tile_size.clone(),
            vec![SymTileDim::Static(8)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(8)],
            false, Scalar::FP32(0.0),
        );
        nodes.push(Box::new(a));
        let in_b = ChannelID::new();
        let out_b = ChannelID::new();
        let b = AddressReader::new_with_tile_size(
            in_b, out_b, 1,
            program_tile_size.clone(),
            vec![SymTileDim::Static(8)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(8)],
            false, Scalar::FP32(0.0),
        );
        nodes.push(Box::new(b));
        let out_c = ChannelID::new();
        let matmul = Map::new_with_tile_size(
            vec![out_a, out_b], out_c,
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
            [SymTileDim::Static(64), SymTileDim::Static(64)],
        );
        nodes.push(Box::new(matmul));

        let tok_loop = ChannelID::new();
        let tok_back = ChannelID::new();
        let buf_out = ChannelID::new();
        let boundary_buf = Bufferize::new_inlined_streamify_with_tile_size(
            vec![out_c], vec![tok_loop], vec![tok_back], vec![buf_out],
            1, vec![], false, None, next_id(), program_tile_size.clone(),
        );
        let trigger_b_2 = ChannelID::new();
        let boundary_broad = Broadcast::new(tok_loop, vec![trigger_b_2, 
            tok_back]);
        nodes.push(Box::new(boundary_buf));
        nodes.push(Box::new(boundary_broad));
        
        let out_b_2 = ChannelID::new();
        let b_2 = AddressReaderRef::new_with_tile_size(
            trigger_b_2, out_b_2,
            0,
            program_tile_size.clone(),
            false,
            vec![SymTileDim::Static(8)],
            vec![SymTileDim::Static(1)],
            vec![SymTileDim::Static(8)],
            0,
            Scalar::FP32(0.0)
        );
        nodes.push(Box::new(b_2));

        let out_d = ChannelID::new();
        let matmul = Map::new_with_tile_size(
            vec![buf_out, out_b_2], out_d,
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
            program_tile_size.clone(),
        );
        nodes.push(Box::new(matmul));

        let out_final: ChannelID = ChannelID::new();
        let ar_final = AddressWriter::new_with_tile_size(
            out_d, 
            out_final, 
            0, 
            program_tile_size.clone(),
            vec![SymTileDim::Static(8)], Scalar::FP32(0.0));
        nodes.push(Box::new(ar_final));

        let graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);

        println!("Total graph: {} nodes", graph.len());
        compile_and_emit(output_name, hardware_tile_size, graph);
        println!("Chained GEMM buf3 par4: [8,64,64]×[8,64,64], 4×4 systolic, Buf(rank=3) boundary");
    }


    fn gen_ar(shape: Vec<SymTileDim>, tile_size: [SymTileDim; 2]) -> (ChannelID, ChannelID, Box<dyn Node>) {
        let in_ch = ChannelID::new();
        let out_ch = ChannelID::new();
        let a = AddressReader::new_with_tile_size(
            in_ch, out_ch, 0,
            tile_size.clone(),
            shape.clone(),
            shape.clone(),
            shape.clone(), 
            false, Scalar::FP32(0.0)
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
            in_ch, out_ch, 0,
            tile_size.clone(),
            vec![SymTileDim::Static(8)], Scalar::FP32(0.0));
        (out_ch, Box::new(a))
    }

    fn gen_bc(in_a: ChannelID, in_b: ChannelID, tile_size: [SymTileDim; 2]) -> (ChannelID, Box<dyn Node>) {
        let out_ch = ChannelID::new();
        let b = Broadcast::new(in_a, vec![out_ch]);
        (out_ch, Box::new(b))
    }

    //#[test]
    //fn my_overlap() {
    //    let mut nodes: Vec<Box<dyn Node>> = vec![];
    //    let output_name = "examples/overlap";
    //    let hardware_tile_size = 8;
    //    let program_tile_size = [SymTileDim::Static(32), SymTileDim::Static(32)];
    //    let par_factor = 2;
//
    //    let (in_x, out_x, x) = gen_ar(vec![SymTileDim::Static(8)], program_tile_size.clone());
    //    let (in_wa, out_wa, wa) = gen_ar(vec![SymTileDim::Static(1)], program_tile_size.clone());
    //    let (in_wb, out_wb, wb) = gen_ar(vec![SymTileDim::Static(1)], program_tile_size.clone());
    //    let (in_wc, out_wc, wc) = gen_ar(vec![SymTileDim::Static(1)], program_tile_size.clone());
    //    let (in_wd, out_wd, wd) = gen_ar(vec![SymTileDim::Static(1)], program_tile_size.clone());
//
    //    let (out_a, a) = gen_mm(out_x, out_wa, program_tile_size.clone());
    //    let (out_b, b) = gen_mm(out_a, out_wb, program_tile_size.clone());
    //    let (out_c, c) = gen_mm(out_b, out_wc, program_tile_size.clone());
    //    let (out_d, d) = gen_mm(out_c, out_wd, program_tile_size.clone());
    //    let (out_e, e) = gen_aw(out_d, program_tile_size.clone());
//
//
    //    let nodes = vec![x, wa, wb, wc, wd, a, b, c, d, e];
    //    let graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
//
    //    println!("Total graph: {} nodes", graph.len());
    //    compile_and_emit(output_name, hardware_tile_size, graph);
    //    println!("Chained GEMM buf3 par4: [8,64,64]×[8,64,64], 4×4 systolic, Buf(rank=3) boundary");
    //}
//
    //fn wa_square() {
    //    let mut nodes: Vec<Box<dyn Node>> = vec![];
    //    let output_name = "examples/wa_square";
    //    let hardware_tile_size = 8;
    //    let program_tile_size = [SymTileDim::Static(64), SymTileDim::Static(64)];
    //    let par_factor = 2;
//
    //    let (in_x, out_x, x) = gen_ar(vec![SymTileDim::Static(8)], program_tile_size.clone());
    //    let (in_wa, out_wa, wa) = gen_ar(vec![SymTileDim::Static(1)], program_tile_size.clone());
//
    //    let (out_wa_1, out_wa_2) = gen_bc(out_wa, out_wa, program_tile_size.clone());
//
    //    let ()
//
    //    let nodes = vec![x, wa, wb, a, b, c];
    //    let graph = Downtiler::downtile(nodes, hardware_tile_size, par_factor);
    //    println!("Total graph: {} nodes", graph.len());
    //}

}

