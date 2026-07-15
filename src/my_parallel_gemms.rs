#[cfg(test)]
mod test {
    use dam::channel::ChannelID;
    use crate::hwsim::{
        dot::graph_dot::DotGenerator,
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::{
                AccumBigTile, AddressReader, AddressReaderRef, AddressWriter, Broadcast, Bufferize, Counter, Deparallelize, Map, MatmulT, Node, Partition, Printer, RepeatStatic, Threshold, next_id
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
        run_packing, write_packing_dot, write_packing_summary, run_placement, run_bluespec_codegen,
    };

    fn make_base_gemm_parallel(inputs: Vec<ChannelID>, x: usize, y: usize, par_factor: usize, tile_size: [SymTileDim; 2]) -> (Vec<ChannelID>, Vec<Box<dyn Node>>) {
        // Address readers for B
        
        let mut c_outs = vec![];
        let mut nodes = vec![];

        let shape = [SymTileDim::Static(x), SymTileDim::Static(y), SymTileDim::Static(par_factor), SymTileDim::Static(1)];
        for i in 0..par_factor {
            let in_b = ChannelID::new();
            let out_b = ChannelID::new();
            let b = AddressReader::new_with_tile_size(
                in_b, out_b, 1,
                tile_size.clone(),
                shape.to_vec(),
                shape.to_vec(), 
                shape.to_vec(), 
                false,
                Scalar::FP32(0.0),
            );

            let mut c_out = ChannelID::new();
            let mut a_in = ChannelID::new();
            let mut b_in = ChannelID::new();
            for j in 0..par_factor {
                let a_in = inputs[j];
                let b_in = b.output;

                let matmul = Map::new_with_tile_size(
                    vec![a_in, b_in], c_out,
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
            }
        }
        (c_outs, nodes)
    } 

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

    fn compile_and_emit(output_name: &str, hardware_tile_size: usize, mut nodes: Vec<Box<dyn Node>>) {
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

        let placement = run_placement(output_name, &nodes, &packed_groups);
        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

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
}
