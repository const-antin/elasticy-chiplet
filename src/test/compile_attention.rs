#[cfg(test)]
mod tests {
    use dam::{channel::{ChannelID, Receiver, Sender}, simulation::ProgramBuilder, utility_contexts::{ApproxCheckerContext, GeneratorContext}};
    use hop::primitives::{elem::Elem, tensor::Buffer};
    use crate::hwsim::graph::function::{Function, Operation, Value, ValueType};
    use crate::hwsim::graph::{nodes::{EdgeID, Node}, program_graph::ProgramGraph};

    use crate::hwsim::{analyses::{self, hardware_metrics::{get_max_io_bandwidth, get_max_flops_per_cycle}, roofline_gen::write_roofline}, dot::{graph_dot, hw_dot}, optimizers::k_means::get_values_in_larger_cluster, passes::{eliminate_promote_flatmap::EliminatePromoteFlatMap, eliminate_streamify::EliminateStreamify, eliminate_zip::EliminateZips, hop_lower, rewrite_flatmap::RewriteFlatmap, throughput_ilses::ThroughputIsles}, scalar::Scalar, types::ScalarVec};
    use core::f64;
    use ndarray::{ArcArray, ArrayBase, Axis, Dim, Ix1, Ix2, OwnedArcRepr};
    use std::{collections::HashMap, sync::atomic::Ordering, time::Instant};

    #[derive(Debug)]
    struct AttentionProgramIO {
        in_rcv_1: ChannelID,
        in_rcv_2: ChannelID,
        in_rcv_3: ChannelID,
        out_snd: ChannelID,
    }

    fn build_attention_program() -> (Vec<Box<dyn Node>>, AttentionProgramIO) {
        let mut ctx = ProgramBuilder::default();
        let mut graph = ProgramGraph::new();

        let (in1_snd, in_stream): (Sender<Elem<Value, usize>>, Receiver<Elem<Value, usize>>) = ctx.unbounded();

        let (broadcast1_snd, broadcast1_rcv) = ctx.unbounded();
        let (broadcast2_snd, broadcast2_rcv) = ctx.unbounded();
        
        graph.add_broadcast_node(in_stream, vec![broadcast1_snd, broadcast2_snd]);

        let (bufferize_1_snd, bufferize_1_rcv) = ctx.unbounded();

        let (in2_snd, in2_rcv) = ctx.unbounded();
        graph.add_bufferize_node(vec![in2_rcv], vec![bufferize_1_snd], 1usize);

        let (repeat1_snd, repeat1_rcv) = ctx.unbounded();

        graph.add_repeat_ref_node(bufferize_1_rcv, broadcast1_rcv, repeat1_snd);

        let (flatmap1_read_snd, flatmap1_read_rcv) = ctx.unbounded();
        let (streamify1_snd, streamify1_rcv) = ctx.unbounded();
        let (promote1_snd, promote1_rcv) = ctx.unbounded();
        let (flatmap1_write_snd, flatmap1_write_rcv) = ctx.unbounded();
    
        graph.add_flat_map_node(repeat1_rcv, flatmap1_read_snd, promote1_rcv, flatmap1_write_snd, 2);    
        graph.add_streamify_node(flatmap1_read_rcv, streamify1_snd);
        
        graph.add_promote_node(streamify1_rcv, promote1_snd, 1usize);

        let (broadcast3_snd, broadcast3_rcv) = ctx.unbounded();
        let (broadcast4_snd, broadcast4_rcv) = ctx.unbounded();
        graph.add_broadcast_node(flatmap1_write_rcv, vec![broadcast3_snd, broadcast4_snd]);

        let (repeat2_snd, repeat2_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(broadcast2_rcv, broadcast3_rcv, repeat2_snd);

        let (zip1_snd, zip1_rcv) = ctx.unbounded();
        graph.add_zip_node(repeat2_rcv, broadcast4_rcv, zip1_snd);
        let (map1_snd, map1_rcv) = ctx.unbounded();
        //::<Receiver<Elem<(Value, Value), usize>>, Sender<Elem<Value, usize>>, usize>
        graph.add_map_node::<Receiver<Elem<(Value, Value), usize>>, Sender<Elem<Value, usize>>, usize>(zip1_rcv, map1_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Mul(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        });

        let (broadcast5_snd, broadcast5_rcv) = ctx.unbounded();
        let (broadcast6_snd, broadcast6_rcv) = ctx.unbounded();
        graph.add_broadcast_node(map1_rcv, vec![broadcast5_snd, broadcast6_snd]);
        
        let (accum1_snd, accum1_rcv) = ctx.unbounded();
        graph.add_accum_node(broadcast5_rcv, accum1_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Max(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        }, Function::<0, 1> {
            operations: vec![
                (Operation::Constant(crate::hwsim::graph::function::Value::Int(0)), 0),
            ]
        }, 1usize);

        let (broadcast7_snd, broadcast7_rcv) = ctx.unbounded();
        let (broadcast8_snd, broadcast8_rcv) = ctx.unbounded();
        graph.add_broadcast_node(broadcast6_rcv, vec![broadcast7_snd, broadcast8_snd]);

        let (repeat3_snd, repeat3_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(accum1_rcv, broadcast7_rcv, repeat3_snd);

        let (zip2_snd, zip2_rcv) = ctx.unbounded();
        graph.add_zip_node(broadcast8_rcv, repeat3_rcv, zip2_snd);
        let (map2_snd, map2_rcv) = ctx.unbounded();
        graph.add_map_node::<Receiver<Elem<(Value, Value), usize>>, Sender<Elem<Value, usize>>, usize>(zip2_rcv, map2_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Exp(Box::new(Operation::Sub(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))))), 0),
            ]
        });

        let (broadcast9_snd, broadcast9_rcv) = ctx.unbounded();
        let (broadcast10_snd, broadcast10_rcv) = ctx.unbounded();
        graph.add_broadcast_node(map2_rcv, vec![broadcast9_snd, broadcast10_snd]);

        let (accum2_snd, accum2_rcv) = ctx.unbounded();
        graph.add_accum_node(broadcast9_rcv, accum2_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        }, Function::<0, 1> {
            operations: vec![
                (Operation::Constant(crate::hwsim::graph::function::Value::Int(0)), 0),
            ]
        }, 1usize);

        let (broadcast11_snd, broadcast11_rcv) = ctx.unbounded();
        let (broadcast12_snd, broadcast12_rcv) = ctx.unbounded();
        graph.add_broadcast_node(broadcast10_rcv, vec![broadcast11_snd, broadcast12_snd]);

        let (repeat4_snd, repeat4_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(accum2_rcv, broadcast11_rcv, repeat4_snd);

        let (zip3_snd, zip3_rcv) = ctx.unbounded();
        graph.add_zip_node(broadcast12_rcv, repeat4_rcv, zip3_snd);
        let (map3_snd, map3_rcv) = ctx.unbounded();
        graph.add_map_node::<Receiver<Elem<(Value, Value), usize>>, Sender<Elem<Value, usize>>, usize>(zip3_rcv, map3_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Div(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        });

        let (bufferize2_snd, bufferize2_rcv) = ctx.unbounded();
        
        graph.add_bufferize_node(vec![map3_rcv], vec![bufferize2_snd], 1usize);

        let (broadcast13_snd, broadcast13_rcv) = ctx.unbounded();
        let (broadcast14_snd, broadcast14_rcv) = ctx.unbounded();
        graph.add_broadcast_node(bufferize2_rcv, vec![broadcast13_snd, broadcast14_snd]);

        let (in3_snd, in3_rcv) = ctx.unbounded();
        let (bufferize3_snd, bufferize3_rcv) = ctx.unbounded();
        
        graph.add_bufferize_node(vec![in3_rcv], vec![bufferize3_snd], 1usize);

        let (repeat5_snd, repeat5_rcv) = ctx.unbounded();
        graph.add_repeat_ref_node(bufferize3_rcv, broadcast13_rcv, repeat5_snd);

        let (flatmap2_read_snd, flatmap2_read_rcv) = ctx.unbounded();
        let (streamify2_snd, streamify2_rcv) = ctx.unbounded();
        let (promote2_snd, promote2_rcv) = ctx.unbounded();
        let (flatmap2_write_snd, flatmap2_write_rcv) = ctx.unbounded();

        
        graph.add_flat_map_node(repeat5_rcv, flatmap2_read_snd, promote2_rcv, flatmap2_write_snd, 2usize);
        
        graph.add_streamify_node(flatmap2_read_rcv, streamify2_snd);
        graph.add_promote_node(streamify2_rcv, promote2_snd, 1usize);
        // TODO: connect the output to flatmap2_read_snd

        let (flatmap3_read_snd, flatmap3_read_rcv) = ctx.unbounded();
        let (streamify3_snd, streamify3_rcv) = ctx.unbounded();
        let (promote3_snd, promote3_rcv) = ctx.unbounded();
        let (flatmap3_write_snd, flatmap3_write_rcv) = ctx.unbounded();

        
        graph.add_flat_map_node(broadcast14_rcv, flatmap3_read_snd, promote3_rcv, flatmap3_write_snd, 2usize);
        
        graph.add_streamify_node(flatmap3_read_rcv, streamify3_snd);
        graph.add_promote_node(streamify3_rcv, promote3_snd, 1usize);
        // TODO: connect the output to flatmap3_read_snd

        let (zip4_snd, zip4_rcv) = ctx.unbounded();
        graph.add_zip_node(flatmap2_write_rcv, flatmap3_write_rcv, zip4_snd);
        let (map4_snd, map4_rcv) = ctx.unbounded();
        graph.add_map_node::<Receiver<Elem<(Value, Value), usize>>, Sender<Elem<Value, usize>>, usize>(zip4_rcv, map4_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Mul(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        });

        let (out_snd, out) = ctx.unbounded();

        graph.add_accum_node(map4_rcv, out_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Add(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        }, Function::<0, 1> {
            operations: vec![
                (Operation::Constant(crate::hwsim::graph::function::Value::Int(0)), 0),
            ]
        }, 1usize);

        let io = AttentionProgramIO {
            in_rcv_1: in1_snd.id(),
            in_rcv_2: in2_snd.id(),
            in_rcv_3: in3_snd.id(),
            out_snd: out.id(),
        };

        (graph.nodes, io)
    }

    fn run_compiler_passes() -> (Vec<Box<dyn Node>>, AttentionProgramIO) {
        let (mut nodes, io) = build_attention_program();

        graph_dot::DotGenerator::write_dot_graph(&nodes, None, "evaluation_results/attention_pass_0.dot", false);

        let passes = [EliminateZips::run, EliminateStreamify::run, RewriteFlatmap::run, EliminatePromoteFlatMap::run];
        for (i, pass) in passes.into_iter().enumerate() {
            nodes = pass(nodes);
            graph_dot::DotGenerator::write_dot_graph(&nodes, None, &format!("evaluation_results/attention_pass_{}.dot", i+1), false);
        }
        let isles = ThroughputIsles::run(&nodes);
        let edge_annotations = isles.iter().map(|(k, v)| (*k, format!("Group {}", *v))).collect::<HashMap<_, _>>();
        graph_dot::DotGenerator::write_dot_graph(&nodes, Some(&edge_annotations), "evaluation_results/attention_pass_groups.dot", false);
        // dbg!(&isles);
        (nodes, io)
    }

    fn evaluation_iteration(
        nodes: &Vec<Box<dyn Node>>, 
        io: &AttentionProgramIO, 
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

        let (q, k, v, gold) = naive_attention_testbench();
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
        let rel_activity_per_edge: Vec<(f64, ChannelID)> = rel_activity_per_channel
            .iter()
            .filter_map(|(k, v)| {
                match channel_to_edge_map.get(v) {
                    Some(edge) => Some((*k, edge.clone())),
                    None => None
                }
            })
            .collect();
        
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
        dot_gen.write_dot_graph(format!("evaluation_results/attention_hardware_annotated_{}.dot", iteration_index).as_str());

        // have to map over all instances of the pcu's start and end times, then graph them
        // let start_end_pcu = crate::hwsim::hwlib::pcu::PCU_START_END_MAP.iter().map(|entry| (*entry.key(), *entry.value())).collect();
        // node_usage_graph(start_end_pcu, "evaluation_results/node_start_and_end_times.png");
        
        // let start_end_pmu : HashMap<usize, (u64, u64)>= crate::hwsim::hwlib::primitive_pmu::PMU_START_END_MAP.iter().map(|entry| (*entry.key(), *entry.value())).collect();
        // println!("Number of elements in start_end_pmu: {}", start_end_pmu.len());
        // node_usage_graph(start_end_pmu, "evaluation_results/pmu_node_start_and_end_times.txt");

        // Error out if the simulation failed
        Ok(bottleneck_edges)
    }

    fn naive_attention_testbench<'a>() -> (
        ArcArray<f64, Ix1>,
        ArcArray<f64, Ix1>,
        ArcArray<f64, Ix1>,
        ArcArray<f64, Ix1>
    )
    {
        const N: usize = 1024;
    
        type ValType = f64;
        // type StopType = u8;
        
        // Initialize three vectors of size N x 1
        let q: ArcArray<ValType, Ix1> = ArcArray::from_iter((0..N as u16).map(|x| x as ValType));
        let k: ArcArray<ValType, Ix1> = ArcArray::from_iter((0..N as u16).map(|x| x as ValType));
        let v: ArcArray<ValType, Ix1> = ArcArray::from_iter((0..N as u16).map(|x| x as ValType));
    
        // Reshape q, k, v for gold matrix calculation
        let q_reshaped = q.clone().into_shape((N, 1)).unwrap();
        let k_reshaped = k.clone().into_shape((1, N)).unwrap();
    
        // Compute the outer product of q and k to form a matrix
        let qk_outer = q_reshaped.dot(&k_reshaped);
    
        // Apply the softmax function to the resulting matrix
        let softmax_matrix = softmax(qk_outer.clone().into());
    
        // Calculate gold matrix
        let gold_matrix = softmax_matrix.dot(&v).to_shared();
    
        return (q, k, v, gold_matrix);
    }

    fn softmax<ValType: num::Float>(matrix: ArcArray<ValType, Ix2>) -> ArcArray<ValType, Ix2> {
        let mut result = matrix.clone();
    
        for mut row in result.axis_iter_mut(Axis(0)) {
            let max_val = row.iter().cloned().fold(ValType::neg_infinity(), ValType::max);
            row.mapv_inplace(|x| (x - max_val).exp());
            let norm = row.sum();
            row.mapv_inplace(|x| x / norm);
        }
    
        result
    }    

    fn build_tb(
        q: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 1]>>,
        k: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 1]>>,
        v: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 1]>>,
        gold: ArrayBase<OwnedArcRepr<f64>, Dim<[usize; 1]>>,
        mut senders: HashMap<ChannelID, Sender<ScalarVec>>, 
        io: &AttentionProgramIO, 
        mut receivers: HashMap<ChannelID, Receiver<ScalarVec>>, 
        pgm: &mut ProgramBuilder<'_>) {
        let tb_gen1 = || {
                Buffer::new(q.into_dyn())
                    .to_elem_iter::<usize>()
                    .collect::<Vec<_>>()
                    .into_iter()
        };
    
        let tb_gen2 = || {
            Buffer::new(k.into_dyn())
                .to_elem_iter::<usize>()
                .collect::<Vec<_>>()
                .into_iter()
        };
    
        let tb_gen3 = || {
            Buffer::new(v.into_dyn())
                .to_elem_iter::<usize>()
                .collect::<Vec<_>>()
                .into_iter()
        };
    
        let tb_check = || {
            Buffer::new(gold.into_dyn())
                .to_elem_iter::<usize>()
                .collect::<Vec<_>>()
                .into_iter()
        };
    
        let tb_gen1 = tb_gen1().map(|x| 
            match x {
                Elem::Val(x) => ScalarVec { data: vec![Scalar::FP32(x as f32)]},
                Elem::Stop(x) => ScalarVec { data: vec![Scalar::StopToken(x as usize)]},
            });
    
        let tb_gen2 = tb_gen2().map(|x| 
            match x {
                Elem::Val(x) => ScalarVec {data: vec![Scalar::FP32(x as f32)] },
                Elem::Stop(x) => ScalarVec {data: vec![Scalar::StopToken(x as usize)] },
            });
    
        let tb_gen3 = tb_gen3().map(|x| 
            match x {
                Elem::Val(x) => ScalarVec {data: vec![Scalar::FP32(x as f32)] },
                Elem::Stop(x) => ScalarVec {data: vec![Scalar::StopToken(x as usize)] },
            });
    
        let tb_check = tb_check().map(|x| 
            match x {
                Elem::Val(x) => ScalarVec {data: vec![Scalar::FP32(x as f32)] },
                Elem::Stop(x) => ScalarVec {data: vec![Scalar::StopToken(x as usize)] },
            });
    
        let generator_1 = GeneratorContext::new(|| tb_gen1.into_iter(), senders.remove(&io.in_rcv_1).unwrap());
        let generator_2 = GeneratorContext::new(|| tb_gen2.into_iter(), senders.remove(&io.in_rcv_2).unwrap());
        let generator_3 = GeneratorContext::new(|| tb_gen3.into_iter(), senders.remove(&io.in_rcv_3).unwrap());
            
        let checker = ApproxCheckerContext::new(|| tb_check.into_iter(), receivers.remove(&io.out_snd).unwrap(), |x, y| {
            let x = x.data[0];
            let y = y.data[0];
    
            match (x, y) {
                (Scalar::FP32(x), Scalar::FP32(y)) => (x-y).abs() < 0.0001,
                (Scalar::StopToken(x), Scalar::StopToken(y)) => x == y,
                _ => panic!("Unexpected: {:?} {:?}", x, y)
            }
        });
            
    
        pgm.add_child(generator_1);
        pgm.add_child(generator_2);
        pgm.add_child(generator_3);
        pgm.add_child(checker);
    }
    
    #[test]
    fn lower_and_optimize_attention() {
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