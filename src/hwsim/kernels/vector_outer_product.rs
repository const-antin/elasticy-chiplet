mod tests {
    use dam::{channel::ChannelID, simulation::ProgramBuilder, types::{DAMType, StaticallySized}};
    use hop::{hop::functions, primitives::tensor::Buffer};
    use crate::hwsim::graph::{function::{Function, Operation, ValueType}, nodes::{EdgeID, Node}, program_graph::ProgramGraph};

    use crate::hwsim::{analyses::{self, hardware_metrics::{get_max_io_bandwidth, get_max_flops_per_cycle}, roofline_gen::write_roofline, fold_nodes::node_usage_graph}, dot::{graph_dot, hw_dot}, optimizers::k_means::get_values_in_larger_cluster, passes::{eliminate_promote_flatmap::EliminatePromoteFlatMap, eliminate_streamify::EliminateStreamify, eliminate_zip::EliminateZips, hop_lower, rewrite_flatmap::RewriteFlatmap, throughput_ilses::ThroughputIsles}};
    use core::f64;
    use ndarray::{ArcArray, Ix1};
    use std::{collections::HashMap, sync::atomic::Ordering, time::Instant};


    #[derive(Debug)]
    struct VectorProductProgramIO {
        in_lhs_rcv: ChannelID,
        in_rhs_rcv: ChannelID,
        out_snd: ChannelID,
    }

    // As specified in PyTorch documentation, outer product can be computed between two 1-D vectors

    // TODO types and inputs
    fn build_vector_outer_product<'a, ValType>() -> (Vec<Box<dyn Node>>, VectorProductProgramIO) 
    where 
        ValType: DAMType
        + StaticallySized
        + std::ops::Mul<Output = ValType>
        + std::ops::Add<Output = ValType>
        + 'a,
    {
        // ====================== Shape Operation for rhs ======================
        let rhs_broadcast_dim = 1;
        let mut ctx = ProgramBuilder::default();
        let mut graph = ProgramGraph::new();

        let (in_lhs_snd, in_lhs) = ctx.unbounded();
        let (in_rhs_snd, in_rhs) = ctx.unbounded();

        let (bufferize_rhs_snd, bufferize_rhs_rcv) = ctx.unbounded();
        graph.add_bufferize_node(in_rhs, bufferize_rhs_snd, rhs_broadcast_dim);

        // Add broadcast nodes for lhs
        // - one for shape opeartionsl (repeat)
        // - one for compute operations (map)
        let (lhs_as_ref_snd, lhs_as_ref_rcv) = ctx.unbounded();
        let (lhs_as_data_snd, lhs_as_data_rcv) = ctx.unbounded();
        graph.add_broadcast_node(in_lhs, vec![lhs_as_ref_snd, lhs_as_data_snd]);

        // Repeat & Streamify rhs
        let (repeated_rhs_snd, repeated_rhs_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(bufferize_rhs_rcv, lhs_as_ref_rcv, repeated_rhs_snd);

        let (rhs_to_streamify_snd, rhs_to_streamify_rcv) = ctx.unbounded();
        let (rhs_to_promote_snd, rhs_to_promote_rcv) = ctx.unbounded();
        let (rhs_to_flatmap_snd, rhs_to_flatmap_rcv) = ctx.unbounded();

        let (rhs_to_broadcast_snd, rhs_to_broadcast_rcv) = ctx.unbounded();

        graph.add_flat_map_node(
            repeated_rhs_rcv, 
            rhs_to_streamify_snd, 
            rhs_to_flatmap_rcv, 
            rhs_to_broadcast_snd, 
            (rhs_broadcast_dim + 1 + 1) // repeat + promote
                .try_into()
                .unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));


        // fnblock with streamify followed by promote is the same as just streamify
        graph.add_function_node(
            rhs_to_streamify_rcv,
            rhs_to_promote_snd,
            |x: Buffer<ValType>| (functions::streamify::streamify(x)),
            rhs_broadcast_dim
                .try_into()
                .unwrap_or_else(|_| panic!("Error converting usize back into StopType!")),
        );

        graph.add_promote_node(
            rhs_to_promote_rcv, 
            rhs_to_flatmap_snd, 
        (rhs_broadcast_dim + 1)
                .try_into()
                .unwrap_or_else(|_| panic!("Error converting usize back into StopType!")));

        // ====================== Shape Operation for lhs ======================
        // Add broadcast nodes for rhs
        // - one for shape opeartionsl (repeat)
        // - one for compute operations (map)

        let (rhs_as_ref_snd, rhs_as_ref_rcv) = ctx.unbounded();
        let (rhs_as_data_snd, rhs_as_data_rcv) = ctx.unbounded();

        graph.add_broadcast_node(rhs_to_broadcast_rcv, vec![rhs_as_ref_snd, rhs_as_data_snd]);

        let (lhs_compute_snd, lhs_compute_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(lhs_as_data_rcv, rhs_as_ref_rcv, lhs_compute_snd);

        

        // ====== Zip ======
        let (zip_snd, zip_rcv) = ctx.unbounded();
        graph.add_zip_node(lhs_compute_rcv, rhs_as_data_rcv, zip_snd);

        // ====== Map ======
        let (out_snd, out) = ctx.unbounded();
        graph.add_map_node(zip_rcv, out_snd, 
            Function::<2, 1> {
            operations: vec![
                (Operation::Mul(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        });

        let io = VectorProductProgramIO {
            in_lhs_rcv: in_lhs_snd.id(),
            in_rhs_rcv: in_rhs_snd.id(),
            out_snd: out.id(),
        };

        (graph.nodes, io)

    }

    fn run_compiler_passes() -> (Vec<Box<dyn Node>>, VectorProductProgramIO) {
        let (mut nodes, io) = build_vector_outer_product();

        graph_dot::DotGenerator::write_dot_graph(&nodes, None, "evaluation_results/vector_outer_product0.dot", false);

        let passes = [EliminateZips::run, EliminateStreamify::run, RewriteFlatmap::run, EliminatePromoteFlatMap::run];
        for (i, pass) in passes.into_iter().enumerate() {
            nodes = pass(nodes);
            graph_dot::DotGenerator::write_dot_graph(&nodes, None, &format!("evaluation_results/vector_outer_product{}.dot", i+1), false);
        }
        let isles = ThroughputIsles::run(&nodes);
        let edge_annotations = isles.iter().map(|(k, v)| (*k, format!("Group {}", *v))).collect::<HashMap<_, _>>();
        graph_dot::DotGenerator::write_dot_graph(&nodes, Some(&edge_annotations), "evaluation_results/vector_outer_product_groups.dot", false);
        dbg!(&isles);
        (nodes, io)
    }

    fn outer_product_testbench<'a>() -> (
        ArcArray<f64, Ix1>,
        ArcArray<f64, Ix1>,
        ArcArray<f64, Ix1>,
        ArcArray<f64, Ix1>
    )
    {
        type ST = u8;
        type VT = u16;
        type IT = u32;

        let mut ctx: ProgramBuilder<'_> = ProgramBuilder::default();
        
        // ====== Generator Context ======
        let (in1_snd, in1_rcv) = ctx.unbounded();
        let (in2_snd, in2_rcv) = ctx.unbounded();
    }

    fn evaluation_iteration(
        nodes: &Vec<Box<dyn Node>>, 
        io: &VectorProductProgramIO, 
        simd_map: &mut HashMap<EdgeID, usize>, 
        max_area: f64,
        iteration_index: usize
    ) -> Result<Vec<ChannelID>, ()> {
        let mut pgm: ProgramBuilder<'_> = ProgramBuilder::default();

        // Build hardware 
        let (nodes, senders, receivers, edge_to_channel_map): (_, HashMap<EdgeID, _>, HashMap<EdgeID, _>, _) = hop_lower::Lowered::new(&nodes, &mut pgm, &simd_map);

        // Analyse Area
        let area = nodes.pcus.iter().map(|pcu| analyses::area_estimator::estimate_pcu_area(&pcu)).sum::<f64>() + 
                   nodes.pmus.iter().map(|pmu| analyses::area_estimator::estimate_pmu_area(&pmu)).sum::<f64>();
        if area > max_area {
            return Err(());
        }

        // Generate dot graph
        let mut dot_gen = hw_dot::DotGenerator::new(false);
        dot_gen.add_hardware(&nodes.pcus, &nodes.pmus);
        dot_gen.add_channel_widths(&simd_map.iter().map(|(k, v)| (edge_to_channel_map.get(k).unwrap().clone(), *v)).collect());

        // Static performance analysis
        let max_flops_per_cycle = get_max_flops_per_cycle(&nodes.pcus);
        let max_bandwidth = get_max_io_bandwidth(&nodes.pcus, &nodes.pmus);

        // Simulation setup
        nodes.pcus.into_iter().for_each(|n| pgm.add_child(n));
        nodes.pmus.into_iter().for_each(|n| pgm.add_child(n));

        let (q, k, v, gold) = outer_product_testbench();
        let total_size_io = q.len() + k.len() + v.len() + gold.len();

        build_tb(q, k, v, gold, senders, io, receivers, &mut pgm);

        let initialized = pgm.initialize(Default::default()).unwrap();

        // Run simulation
        let start = Instant::now();
        let summary = initialized.run(Default::default());
        let duration = start.elapsed();

        // Analysis of simulation result
        let active_cycles = crate::hwsim::hwlib::pcu::CHANNEL_MAP.lock().unwrap().clone();
        let rel_activity: HashMap<ChannelID, f64> = active_cycles.into_iter().map(|(k, v)| (k, v as f64 / summary.elapsed_cycles().unwrap() as f64)).collect();
        dot_gen.add_link_utilization(&rel_activity);

        // Get FLOP intensity 
        let flops = crate::hwsim::hwlib::pcu::PCU_FP_OP_COUNTER.load(Ordering::SeqCst);
        let flops_per_cycle = flops as f64 / summary.elapsed_cycles().unwrap() as f64;
        let flops_per_byte: f64 = flops as f64 / total_size_io as f64 * 4.0;

        // Get META-Ops: 
        let meta_ops = crate::hwsim::hwlib::pcu::PCU_META_OP_COUNTER.load(Ordering::SeqCst);

        write_roofline(max_flops_per_cycle as f64, max_bandwidth as f64, flops_per_cycle, flops_per_byte, "naive_attention", format!("evaluation_results/naive_attention_roofline_{}.svg", iteration_index).as_str());

        // Find the cheapest ways to improve the performance
        let rel_activity_per_channel = rel_activity.iter().map(|(k, v)| (*v, k.clone())).collect::<Vec<_>>();
        let channel_to_edge_map = edge_to_channel_map.iter().map(|(k, v)| (v.clone(), k.clone())).collect::<HashMap<_, _>>();
        let rel_activity_per_edge: Vec<(f64, ChannelID)> = rel_activity_per_channel.iter().map(|(k, v)| (*k, channel_to_edge_map.get(v).unwrap().clone())).collect();
        
        let rel_activity_per_width: Vec<(f64, ChannelID)> = rel_activity_per_edge.iter().map(|(k, v)| {
            let width = simd_map.get(v).unwrap_or(&1);
            (*k / *width as f64, v.clone())
        }).collect();

        let mut bottleneck_edges: Vec<ChannelID> = get_values_in_larger_cluster(&rel_activity_per_width).iter().map(|v| (**v).clone()).collect();
        
        bottleneck_edges.sort();
        println!("Bottleneck edges: {:?}", bottleneck_edges);

        dot_gen.add_table("Evaluation".to_string(), 
            vec![
                ("Max. FLOPS per cycle".to_string(), format!("{:.2}", max_flops_per_cycle)),
                ("Act. FLOPS per cycle".to_string(), format!("{:.2}", flops_per_cycle)),
                ("Tot. FLOP".to_string(), format!("{:.2}", flops)),
                ("Tot. IO FLOP".to_string(), format!("{:.2}", total_size_io)),
                ("FLOPS per IO byte".to_string(), format!("{:.2}", flops_per_byte)),
                ("Max. IO per cycle".to_string(), format!("{}", max_bandwidth)),
                ("Tot. MOPS".to_string(), format!("{}", meta_ops)),
                ("MOPS per FLOP".to_string(), format!("{:.2}", meta_ops as f64 / flops as f64)),
                ("Max. channel utilization".to_string(), format!("{:.2}", rel_activity.values().cloned().fold(f64::MIN, f64::max))),
                ("Min. channel utilization".to_string(), format!("{:.2}", rel_activity.values().cloned().fold(f64::MAX, f64::min))),
                ("Resources".to_string(), format!("{:.2}", area)),
                ("Tot. cycles".to_string(), format!("{:.2}", summary.elapsed_cycles().unwrap())),
                ("Cycles per second".to_string(), format!("{:.2}", summary.elapsed_cycles().unwrap() as f64 / duration.as_secs_f64())),
            ]);
        dot_gen.write_dot_graph(format!("evaluation_results/vector_outer_product/hardware_annotated_{}.dot", iteration_index).as_str());

        // have to map over all instances of the pcu's start and end times, then graph them
        let start_end_pcu = crate::hwsim::hwlib::pcu::PCU_START_END_MAP.iter().map(|entry| (*entry.key(), *entry.value())).collect();
        node_usage_graph(start_end_pcu, "evaluation_results/vector_outer_product/pcu_node_start_and_end_times.png");
        
        let start_end_pmu : HashMap<usize, (u64, u64)>= crate::hwsim::hwlib::primitive_pmu::PMU_START_END_MAP.iter().map(|entry| (*entry.key(), *entry.value())).collect();
        println!("Number of elements in start_end_pmu: {}", start_end_pmu.len());
        node_usage_graph(start_end_pmu, "evaluation_results/vector_outer_product/pmu_node_start_and_end_times.txt");

        // Error out if the simulation failed
        Ok(bottleneck_edges)
    }
    
    #[test]
    fn test_vector_outer_product() {
        type ST = u8;
        type VT = u16;
        type IT = u32;

        let mut ctx: ProgramBuilder<'_> = ProgramBuilder::default();

        // ====== Generator Context ======
        let (in1_snd, in1_rcv) = ctx.unbounded();
        let (in2_snd, in2_rcv) = ctx.unbounded();

        ctx.add_child(GeneratorContext::new(
            || elem_vec![VT; ST; 1, 2, 3, 4, 5, S(1)].into_iter(),
            in1_snd,
        ));

        ctx.add_child(GeneratorContext::new(
            || elem_vec![VT; ST; 1, 2, 3, S(1)].into_iter(),
            in2_snd,
        ));

        let (linear_snd, linear_rcv) = ctx.unbounded();
        ctx = build_vector_outer_product::<VT, ST, IT>(ctx, in1_rcv, in2_rcv, linear_snd);

        // Checker Func
        ctx.add_child(CheckerContext::new(
            || {
                elem_vec![VT; ST; 
                    1, 2, 3, S(1),
                    2, 4, 6, S(1),
                    3, 6, 9, S(1),
                    4, 8, 12, S(1),
                    5, 10, 15, S(1), S(2)]
                .into_iter()
            },
            linear_rcv,
        ));

        let initialized = ctx.initialize(Default::default()).unwrap();

        let summary = initialized.run(Default::default());
        dbg!(summary.elapsed_cycles());
        #[cfg(feature = "dot")]
        {
            println!("{}", summary.to_dot_string());
        }
    }

    #[test]
    fn lower_and_optimize_outer_product() {
        let (nodes, io) = run_compiler_passes();
        let mut simd_map = HashMap::new();
        let max_area = 50000.0;

        // const MAX_ITERATIONS: usize = 20;
        const MAX_ITERATIONS: usize = 1;

        for i in 0..MAX_ITERATIONS {
            let result = evaluation_iteration(&nodes, &io, &mut simd_map, max_area, i);
           
            let bottlenecks = match result {
                Ok(b) => b,
                Err(_) => break,
            };
            
            bottlenecks.iter().for_each(|b| {
                simd_map.insert(b.clone(), simd_map.get(b).unwrap_or(&1) * 2);
            });
        }
    }
}