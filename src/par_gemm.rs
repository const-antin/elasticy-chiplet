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
            broadcast_to_tree::BroadcastToTreePass, downtiler::Downtiler, partition_to_tree::PartitionToTreePass, reassemble_to_tree::ReassembleToTreePass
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


    fn run_simple_pipeline(
        output_name: &str,
        all_nodes: Vec<Box<dyn Node>>,
        hardware_tile_size: usize,
        par_factor: usize,
    ) {
        let wave_size = hardware_tile_size * par_factor;

        DotGenerator::write_dot_graph(&all_nodes, None, &format!("{}_pre_downtile.dot", output_name), true);

        // Pass 1: tile down to wave size (par_factor * hw_tile), no systolic yet
        let graph = Downtiler::downtile(all_nodes, wave_size, 1);
        println!("After pass 1 (→{}x{}): {} nodes", wave_size, wave_size, graph.len());
        DotGenerator::write_dot_graph(&graph, None, &format!("{}_after_pass1.dot", output_name), true);

        // Pass 2: tile wave-sized blocks into par_factor x par_factor systolic array
        let mut graph = Downtiler::downtile(graph, hardware_tile_size, par_factor);
        println!("After pass 2 (→{}x{}, par={}): {} nodes", hardware_tile_size, hardware_tile_size, par_factor, graph.len());

        DotGenerator::write_dot_graph(&graph, None, &format!("{}.dot", output_name), true);

        let max_fan = 3;
        graph = PartitionToTreePass::run(graph, max_fan);
        graph = ReassembleToTreePass::run(graph, max_fan);
        graph = BroadcastToTreePass::run(graph, max_fan);

        let (nodes, packed_groups) =
            run_packing(graph, "packing_sweep_results_multi_detailed.csv");

        write_packing_dot(output_name, &nodes, &packed_groups);
        write_packing_summary(output_name, &packed_groups);

        let placement = run_placement_with_fabric(output_name, &nodes, &packed_groups, None);
        run_bluespec_codegen(output_name, hardware_tile_size, &nodes, &packed_groups, Some(&placement.state.pos));

        println!("BSV output: {output_name}/PackedConfigs.bsv");
    }

    // ========================== Tests ==========================
    #[test]
    fn par_gemm() {
        let output_name = "examples/par_gemm";
        let ts = [SymTileDim::Static(128), SymTileDim::Static(128)];
        let par_factor = 4;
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

        let all: Vec<Box<dyn Node>> = [k1].into_iter().flatten().collect();
        run_simple_pipeline(output_name, all, 16, par_factor);
    }
}
