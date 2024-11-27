#[cfg(test)]
mod tests {
    use dam::{channel::{ChannelID, Receiver, Sender}, simulation::ProgramBuilder, utility_contexts::{ApproxCheckerContext, GeneratorContext}};
    use hop::{hop::{function::{Function, Operation, Value, ValueType}, graph::{nodes::{EdgeID, Node}, program_graph::ProgramGraph}}, primitives::{elem::Elem, tensor::Buffer}};

    use crate::hwsim::{analyses::{max_fp_analyses::{get_max_bandwidth, get_max_flops_per_cycle}, roofline_gen::write_roofline}, dot::{graph_dot, hw_dot}, optimizers::k_means::get_values_in_larger_cluster, passes::{eliminate_promote_flatmap::EliminatePromoteFlatMap, eliminate_streamify::EliminateStreamify, eliminate_zip::EliminateZips, hop_lower, rewrite_flatmap::RewriteFlatmap}, pcu, scalar::Scalar, types::ScalarVec};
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
        graph.add_bufferize_node(in2_rcv, bufferize_1_snd, 1usize);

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
        graph.add_map_node(zip1_rcv, map1_snd, Function::<2, 1> {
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
                (Operation::Constant(hop::hop::function::Value::Int(0)), 0),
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
        graph.add_map_node(zip2_rcv, map2_snd, Function::<2, 1> {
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
                (Operation::Constant(hop::hop::function::Value::Int(0)), 0),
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
        graph.add_map_node(zip3_rcv, map3_snd, Function::<2, 1> {
            operations: vec![
                (Operation::Div(Box::new(Operation::Variable(0, ValueType::Float)), Box::new(Operation::Variable(1, ValueType::Float))), 0),
            ]
        });

        let (bufferize2_snd, bufferize2_rcv) = ctx.unbounded();
        
        graph.add_bufferize_node(map3_rcv, bufferize2_snd, 1usize);

        let (broadcast13_snd, broadcast13_rcv) = ctx.unbounded();
        let (broadcast14_snd, broadcast14_rcv) = ctx.unbounded();
        graph.add_broadcast_node(bufferize2_rcv, vec![broadcast13_snd, broadcast14_snd]);

        let (in3_snd, in3_rcv) = ctx.unbounded();
        let (bufferize3_snd, bufferize3_rcv) = ctx.unbounded();
        
        graph.add_bufferize_node(in3_rcv, bufferize3_snd, 1usize);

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
        graph.add_map_node(zip4_rcv, map4_snd, Function::<2, 1> {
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
                (Operation::Constant(hop::hop::function::Value::Int(0)), 0),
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

        graph_dot::DotGenerator::write_dot_graph(&nodes, "attention_pass_0.dot", false);

        let passes = [EliminateZips::run, EliminateStreamify::run, RewriteFlatmap::run, EliminatePromoteFlatMap::run];
        for (i, pass) in passes.into_iter().enumerate() {
            nodes = pass(nodes);
            graph_dot::DotGenerator::write_dot_graph(&nodes, &format!("attention_pass_{}.dot", i+1), false);
        }
        (nodes, io)
    }

    fn simulation_iteration(nodes: &Vec<Box<dyn Node>>, io: &AttentionProgramIO, simd_map: &mut HashMap<EdgeID, usize>, iteration_index: usize) -> Result<Vec<ChannelID>, ()> {
        let mut pgm: ProgramBuilder<'_> = ProgramBuilder::default();
        let (nodes, mut senders, mut receivers, edge_to_channel_map): (_, HashMap<EdgeID, _>, HashMap<EdgeID, _>, _) = hop_lower::Lowered::new(&nodes, &mut pgm, &simd_map);

        // Save lowered graph in dot generator for printing later
        let mut dot_gen = hw_dot::DotGenerator::new(false);
        dot_gen.add_hardware(&nodes.pcus, &nodes.pmus);

        let max_flops_per_cycle = get_max_flops_per_cycle(&nodes.pcus);
        let max_bandwidth = get_max_bandwidth(&nodes.pcus, &nodes.pmus);

        pcu::PCU_FP_OP_COUNTER.store(0, Ordering::SeqCst);
        crate::hwsim::pcu::CHANNEL_MAP.lock().unwrap().clear();


        // Simulation setup
        nodes.pcus.into_iter().for_each(|n| pgm.add_child(n));
        nodes.pmus.into_iter().for_each(|n| pgm.add_child(n));

        let (q, k, v, gold) = hop::test::naive_attention::naive_attention_testbench();

        let total_size_io = q.len() + k.len() + v.len() + gold.len();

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

        let initialized = pgm.initialize(Default::default()).unwrap();

        let start = Instant::now();
        let summary = initialized.run(Default::default());
        let duration = start.elapsed();

        println!("Cycles per second: {:.2}", summary.elapsed_cycles().unwrap() as f64 / duration.as_secs_f64());

        let active_cycles = crate::hwsim::pcu::CHANNEL_MAP.lock().unwrap().clone();
        let rel_activity: HashMap<ChannelID, f64> = active_cycles.into_iter().map(|(k, v)| (k, v as f64 / summary.elapsed_cycles().unwrap() as f64)).collect();

        // Print a graph with relative activities
        dot_gen.add_link_utilization(&rel_activity);
        dot_gen.write_dot_graph(format!("attention_hardware_annotated_{}.dot", iteration_index).as_str());

        // Get FLOP intensity 
        let flops = crate::hwsim::pcu::PCU_FP_OP_COUNTER.load(Ordering::SeqCst);
        let flops_per_cycle = flops as f64 / summary.elapsed_cycles().unwrap() as f64;
        let flops_per_byte: f64 = flops as f64 / total_size_io as f64 * 4.0;
        
        dbg!(summary.elapsed_cycles().unwrap());
        dbg!(max_flops_per_cycle, max_bandwidth);
        dbg!(flops_per_cycle, flops_per_byte);

        write_roofline(max_flops_per_cycle as f64, max_bandwidth as f64, flops_per_cycle, flops_per_byte, "naive_attention", format!("naive_attention_roofline_{}.svg", iteration_index).as_str());
        println!("Relative activity: {:?}", rel_activity);


        // Find the connections that currently bottleneck the system
        let rel_activity_reformatted = rel_activity.iter().map(|(k, v)| (*v, k.clone())).collect::<Vec<_>>();
        let bottleneck_channels = get_values_in_larger_cluster(&rel_activity_reformatted);

        // Map back from ChannelID to EdgeID
        let channel_to_edge_map = edge_to_channel_map.iter().map(|(k, v)| (v.clone(), k.clone())).collect::<HashMap<_, _>>();
        println!("Bottleneck channels: {:?}", bottleneck_channels.iter().map(|x| rel_activity.get(x).unwrap()).collect::<Vec<_>>());

        let bottleneck_channels = bottleneck_channels.iter().map(|x| {
            channel_to_edge_map.get(x).unwrap().clone()
        }).collect::<Vec<_>>();

        summary.dump_failures();
        if summary.passed() {
            Ok(bottleneck_channels)
        } else {
            Err(())
        }
    }

    #[test]
    fn lower_and_optimize_attention() {
        let (nodes, io) = run_compiler_passes();
        let mut simd_map = HashMap::new();

        for i in 0..10 {
            let bottlenecks = simulation_iteration(&nodes, &io, &mut simd_map, i).unwrap();
            if bottlenecks.len() == 0 {
                break;
            }
            bottlenecks.iter().for_each(|b| {
                simd_map.insert(b.clone(), simd_map.get(b).unwrap_or(&1) + 1);
            });
        }
    }
}