#[cfg(test)]
pub mod test {
    use std::{collections::{HashMap, HashSet}, vec};
    use dam::{simulation::ProgramBuilder, utility_contexts::{CheckerContext, ConsumerContext, GeneratorContext}};
    use crate::hwsim::{hwlib::{allocate_vpmus::create_vpmu_grid, instruction_table::{ComponentTarget, PCUAndTargetConfig, PMUAndTargetConfig}, pcu::{self}, pmu, ppmu::VPMURtConfig, reconfig_pcu::build_reconfig_pcu, stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp}}, scalar::Scalar, types::{ChannelMessage, Data, Tile}};

    // ax+b, but bufferize and streamify a before sending it.
    #[test]
    fn matmul_system_test() {
        let tile_size = 16;
        // Generate a tile_sizextile_size tile with values: a[i][j] = (i + 1) * (j + 1)

        let tile_a = (0..tile_size)
            .map(|i| (0..tile_size).map(|j| Scalar::I32(((i + 1) * (j + 1)) as i32)).collect())
            .collect::<Vec<Vec<Scalar>>>();

        // Generate a tile_sizextile_size tile with values: x[i][j] = (i + j + 2)
        let tile_x = (0..tile_size)
            .map(|i| (0..tile_size).map(|j| Scalar::I32((i + j + 2) as i32)).collect())
            .collect::<Vec<Vec<Scalar>>>();

        // Generate a tile_sizextile_size tile with values: b[i][j] = (i + 2) * (j + 3)
        let tile_b = (0..tile_size)
            .map(|i| (0..tile_size).map(|j| Scalar::I32(((i + 2) * (j + 3)) as i32)).collect())
            .collect::<Vec<Vec<Scalar>>>();

        // Compute expected = tile_a @ tile_x + tile_b
        let mut expected_data = vec![vec![Scalar::I32(0); tile_size]; tile_size];
        for i in 0..tile_size {
            for j in 0..tile_size {
            // Compute dot product for (i, j)
            let mut sum = 0i32;
            for k in 0..tile_size {
                let a = if let Scalar::I32(val) = &tile_a[i][k] { *val } else { 0 };
                let x = if let Scalar::I32(val) = &tile_x[k][j] { *val } else { 0 };
                sum += a * x;
            }
            let b = if let Scalar::I32(val) = &tile_b[i][j] { *val } else { 0 };
            expected_data[i][j] = Scalar::I32(sum + b);
            }
        }
        let expected = Tile::new(expected_data);

        let mut pgm = ProgramBuilder::default();
        let mut vpmu_grid = create_vpmu_grid(1, &mut pgm);
        
        let vpmu = vpmu_grid[0][0].as_mut().unwrap();
    
        let (input_a_snd, input_a_rcv) = pgm.unbounded();
        let (input_x_snd, input_x_rcv) = pgm.unbounded();
        let (input_b_snd, input_b_rcv) = pgm.unbounded();

        let (output_snd, output_rcv) = pgm.unbounded();

        let (buf_snd, buf_rcv) = pgm.unbounded();
        let (tok_snd, tok_rcv) = pgm.unbounded();

        let (intermediate_snd, intermediate_rcv) = pgm.unbounded();

        let (head_data_snd, pmu_data_rcv) = pgm.unbounded();
        let (pmu_config_request_snd, pmu_config_request_rcv) = pgm.unbounded();
        let (pmu_config_response_snd, pmu_config_response_rcv) = pgm.unbounded();
        let (tail_config_snd, tail_config_rcv) = pgm.unbounded();
        let (body_config_snd, body_config_rcv) = pgm.unbounded();
        let (pmu_data_snd, pmu_tail_data_rcv) = pgm.unbounded();
        let (pmu_done_snd, pmu_done_rcv) = pgm.unbounded();

        pgm.add_child(ConsumerContext::new(pmu_config_request_rcv));
        pgm.add_child(ConsumerContext::new(body_config_rcv));
        pgm.add_child(ConsumerContext::new(pmu_done_rcv));
        pgm.add_child(GeneratorContext::new(
            || std::iter::once(PMUAndTargetConfig(
                pmu::RtConfig {
                    rank: 1,
                    transpose: false,
                    permute: vec![],
                    debug_id: 0, // PMU debug ID
                },
                ComponentTarget(HashMap::from([
                    (0, (0, 0)), // PCU 0, Target 0
                ])),
            )),
            pmu_config_response_snd
        ));

        pgm.add_child(pmu::PmuHead::new(
            buf_rcv,
            head_data_snd,
            pmu_config_request_snd,
            pmu_config_response_rcv,
            tail_config_snd,
            body_config_snd,
        ));

        vpmu.rt_data.token_input = vec![tok_rcv];
        vpmu.rt_data.data_input_from_pcu = vec![pmu_data_rcv];
        vpmu.rt_data.data_output_to_pcu = vec![pmu_data_snd];
        vpmu.rt_data.token_output = vec![Some(tok_snd)];

        pgm.add_child(pmu::OutputUnit::new(
            pmu_tail_data_rcv,
            intermediate_snd,
            tail_config_rcv, 
            pmu_done_snd
        ));

        vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(vpmu));
        vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(vpmu));
        vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(vpmu));
        vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(vpmu));
        vpmu.rt_config =  VPMURtConfig { stop_token: 1 };
        vpmu.total_num_read_channels = 1;

        vpmu_grid.into_iter()
            .flatten()
            .flatten()
            .for_each(|vpmu| pgm.add_child(vpmu));


        let generator_a = GeneratorContext::new(move || {
            std::iter::once(ChannelMessage::Instruction((0, 0))).chain(
            std::iter::once(ChannelMessage::Data(Data::Tile(Tile::new(tile_a)), 1)))
            .chain(std::iter::once(ChannelMessage::End))
        }, input_a_snd);
        pgm.add_child(generator_a);

        let generator_x = GeneratorContext::new(move || {
            std::iter::once(ChannelMessage::Instruction((0, 0))).chain(
            std::iter::once(ChannelMessage::Data(Data::Tile(Tile::new(tile_x)), 1)))
            .chain(std::iter::once(ChannelMessage::End))
        }, input_x_snd);
        pgm.add_child(generator_x);

        let generator_b = GeneratorContext::new(move || {
            std::iter::once(ChannelMessage::Instruction((0, 0))).chain(
            std::iter::once(ChannelMessage::Data(Data::Tile(Tile::new(tile_b)), 1)))
            .chain(std::iter::once(ChannelMessage::End))
        }, input_b_snd);
        pgm.add_child(generator_b);

        let ax_hw_config = pcu::HwConfig {
            stage_configs: vec![
                StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::MATMUL_I32)]),
                },
            ],
            tile_size: tile_size,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
        };

        let ax_rt_config = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig(StageRtOp::MAP {
                    op: ALUOp::MATMUL_I32,
                    inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                    output: 0,
                }),
            ],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: 0,
        };

        let (ax_config_request_snd, ax_config_request_rcv) = pgm.unbounded();
        let (ax_config_response_snd, ax_config_response_rcv) = pgm.unbounded();
        let (ax_done_snd, ax_done_rcv) = pgm.unbounded();

        pgm.add_child(ConsumerContext::new(ax_done_rcv));
        pgm.add_child(ConsumerContext::new(ax_config_request_rcv));
        pgm.add_child(GeneratorContext::new(
            || std::iter::once(PCUAndTargetConfig(
                ax_rt_config, 
                ComponentTarget(HashMap::from([
                    (0, (0, 0)), // PCU 0, Target 0
                ])),
            )),
            ax_config_response_snd
        ));

        let (tmp_dump_snd, tmp_dump_rcv) = pgm.unbounded();
        pgm.add_child(ConsumerContext::new(tmp_dump_rcv));

        build_reconfig_pcu(
            &mut pgm, 
            &ax_hw_config, 
            vec![input_a_rcv, input_x_rcv], vec![buf_snd, tmp_dump_snd], ax_config_request_snd, ax_config_response_rcv, ax_done_snd
        );

        let b_hw_cfg = pcu::HwConfig {
            stage_configs: vec![
                StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::ADD_I32)]),
                }
            ],
            tile_size: tile_size,
            num_register_sets: 2,
            num_vector_input_ports: 2,
            num_vector_outputs: 2,
        };

        let b_rt_cfg = pcu::RtConfig {
            stage_configs: vec![
                StageRtConfig ( StageRtOp::MAP { op: ALUOp::ADD_I32, inputs: vec![ALUInput::PREV(0), ALUInput::PREV(1)], output: 0 } )
            ],
            dequeue_from_inputs: HashSet::from([0, 1]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: 1,
        };

        let (config_req_snd, config_req_rcv) = pgm.unbounded();
        let (config_resp_snd, config_resp_rcv) = pgm.unbounded();
        let (done_snd, done_rcv) = pgm.unbounded();
        
        pgm.add_child(ConsumerContext::new(done_rcv));
        pgm.add_child(ConsumerContext::new(config_req_rcv));
        pgm.add_child(GeneratorContext::new(
            || std::iter::once(PCUAndTargetConfig(
                b_rt_cfg, ComponentTarget(HashMap::from([
                    (0, (0, 0)), // PCU 0, Target 0
                ]),
            ))),
            config_resp_snd
        ));

        let (tmp_dump_snd, tmp_dump_rcv) = pgm.unbounded();
        pgm.add_child(ConsumerContext::new(tmp_dump_rcv));

        build_reconfig_pcu(
            &mut pgm,
            &b_hw_cfg,
            vec![intermediate_rcv, input_b_rcv],
            vec![output_snd, tmp_dump_snd],
            config_req_snd,
            config_resp_rcv,
            done_snd,
        );

        
        let checker = CheckerContext::new(
            || std::iter::once(ChannelMessage::Data(Data::Tile(expected), 1)).chain(std::iter::once(ChannelMessage::End)),
            output_rcv
        );
        pgm.add_child(checker);

        let initialized = pgm.initialize(Default::default()).unwrap();
        let executed = initialized.run(Default::default());
        executed.dump_failures();

        println!("Execution finished with {:?} cycles", executed.elapsed_cycles());
    }
}