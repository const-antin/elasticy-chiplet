#[cfg(test)]
mod tests {
    use crate::hwsim::{
        pcu::{HwConfig, RtConfig, PCU},
        pmu::{PMUConfig, PMU},
        pmu_utils::{
            access_range::AccessRange, behavior::Behavior, fill_cnt_pipeline::BuffId,
            fill_cnt_pipeline::FillCntBundle, read_cnt_bundle::ReadCntBundle,
            repeat_config::RepeatConfig, split_config::SplitConfig,
        },
        scalar::Scalar,
        stage::{ALUInput, ALUOp, StageHwConfig, StageHwOp, StageRtConfig, StageRtOp},
    };
    use crate::scalar_ref;
    use dam::{
        simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
        utility_contexts::{GeneratorContext, PrinterContext},
    };
    use rand::seq;
    use std::collections::{HashMap, HashSet};

    #[test]
    fn balanced_expert_test() {
        // This test only supports balanced expert distribution.
        const seq_len: usize = 6;
        const embeddings: usize = 4;
        const BUFFER_INFO_CAP: usize = 8;
        const BUFFER_CAP: usize = 128;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 8;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 0 },
            vec![
                AccessRange::new(0, embeddings, 1, 0),
                AccessRange::new(0, seq_len, 1, 0),
            ],
        ); // The AccessRange is the inverse order of the pytorch shape
        init_buffer_info.insert(
            BuffId { id: 1 },
            vec![
                AccessRange::new(0, embeddings, 1, 0),
                AccessRange::new(0, embeddings, 1, 0),
            ],
        ); // The AccessRange is the inverse order of the pytorch shape
        init_buffer_info.insert(
            BuffId { id: 2 },
            vec![
                AccessRange::new(0, embeddings, 1, 0),
                AccessRange::new(0, embeddings, 1, 0),
            ],
        ); // The AccessRange is the inverse order of the pytorch shape
           // init_buffer_info.insert(
           //     BuffId { id: 3 },
           //     vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
           // ); // The AccessRange is the inverse order of the pytorch shape
           // init_buffer_info.insert(
           //     BuffId { id: 4 },
           //     vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
           // ); // The AccessRange is the inverse order of the pytorch shape

        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 0 }, "data/tensor_score.txt".to_string());
        init_buffer_paths.insert(BuffId { id: 1 }, "data/tensor_temp.txt".to_string());
        init_buffer_paths.insert(BuffId { id: 2 }, "data/tensor_temp2.txt".to_string());
        // init_buffer_paths.insert(BuffId { id: 2 }, "data/tensor_k.txt".to_string());
        // init_buffer_paths.insert(BuffId { id: 3 }, "data/tensor_q.txt".to_string());
        // init_buffer_paths.insert(BuffId { id: 4 }, "data/tensor_v.txt".to_string());
        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut pmu = PMU::new(config.clone());
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send1, rd_data_recv1) = parent.bounded(CHAN_SIZE);
        let (rd_data_send2, rd_data_recv2) = parent.bounded(CHAN_SIZE);
        let (rd_data_send3, rd_data_recv3) = parent.bounded(CHAN_SIZE);
        let (rd_data_send4, rd_data_recv4) = parent.bounded(CHAN_SIZE);
        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send1, rd_data_send2, rd_data_send3, rd_data_send4],
            bandwidth: 1,
        };
        let request_gen =
            GeneratorContext::new(move || [scalar_ref!(Buffer;0)].into_iter(), rd_addr_send);

        pmu.add_read_cnt(read_bundle);
        let expert_partitions = vec![0, 1, 2, 3, 0, 1];
        // let expert_partitions = vec![0,1];
        pmu.add_partition(&expert_partitions);
        pmu.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 4,
            },
            RepeatConfig {
                rank: 1,
                repetitions: 1,
                // repetitions: expert_partitions.iter().filter(|&&x| x == i).count(),
            },
            RepeatConfig {
                rank: 2,
                repetitions: 1,
                // repetitions: expert_partitions.iter().filter(|&&x| x == i).count(),
            },
        ]);
        pmu.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: 4,
        }]);
        parent.add_child(pmu);
        parent.add_child(request_gen);

        let expert_sum_hwconfig = HwConfig {
            stage_configs: vec![
                StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::MUL_FP32)]),
                },
                StageHwConfig {
                    supported_ops: HashSet::from([StageHwOp::ACCUMULATE(ALUOp::ADD_FP32)]),
                },
            ],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 4,
            num_vector_outputs: 1,
        };

        let expert_sum_rtconfig = RtConfig {
            stage_configs: vec![
                StageRtConfig {
                    op: StageRtOp::MAP(
                        ALUOp::MUL_FP32,
                        vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                        0,
                    ),
                },
                StageRtConfig {
                    op: StageRtOp::Accumulate(ALUOp::ADD_FP32, vec![ALUInput::PREV(0)], 0, 1),
                },
            ],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
        };

        let (rd_addr_send1, rd_addr_recv1) = parent.bounded(CHAN_SIZE);
        let request_gen1 =
            GeneratorContext::new(move || [scalar_ref!(Buffer;1)].into_iter(), rd_addr_send1);
        parent.add_child(request_gen1);

        let (rd_addr_send2, rd_addr_recv2) = parent.bounded(CHAN_SIZE);
        let request_gen2 =
            GeneratorContext::new(move || [scalar_ref!(Buffer;2)].into_iter(), rd_addr_send2);
        parent.add_child(request_gen2);

        let (rd_addr_send3, rd_addr_recv3) = parent.bounded(CHAN_SIZE);
        let request_gen3 =
            GeneratorContext::new(move || [scalar_ref!(Buffer;1)].into_iter(), rd_addr_send3);
        parent.add_child(request_gen3);

        let (rd_addr_send4, rd_addr_recv4) = parent.bounded(CHAN_SIZE);
        let request_gen4 =
            GeneratorContext::new(move || [scalar_ref!(Buffer;2)].into_iter(), rd_addr_send4);
        parent.add_child(request_gen4);

        let (exp1_rd_data_send, exp1_rd_data_recv) = parent.bounded(CHAN_SIZE);
        let exp_read_bundle_1 = ReadCntBundle {
            replay_req: rd_addr_recv1,
            gen_data: vec![exp1_rd_data_send],
            bandwidth: 1,
        };

        let (exp2_rd_data_send, exp2_rd_data_recv) = parent.bounded(CHAN_SIZE);
        let exp_read_bundle_2 = ReadCntBundle {
            replay_req: rd_addr_recv2,
            gen_data: vec![exp2_rd_data_send],
            bandwidth: 1,
        };

        let (exp3_rd_data_send, exp3_rd_data_recv) = parent.bounded(CHAN_SIZE);
        let exp_read_bundle_3 = ReadCntBundle {
            replay_req: rd_addr_recv3,
            gen_data: vec![exp3_rd_data_send],
            bandwidth: 1,
        };

        let (exp4_rd_data_send, exp4_rd_data_recv) = parent.bounded(CHAN_SIZE);
        let exp_read_bundle_4 = ReadCntBundle {
            replay_req: rd_addr_recv4,
            gen_data: vec![exp4_rd_data_send],
            bandwidth: 1,
        };

        let expert_read_bundles = vec![
            exp_read_bundle_1,
            exp_read_bundle_2,
            exp_read_bundle_3,
            exp_read_bundle_4,
        ];

        for (i, read_bundle) in expert_read_bundles.into_iter().enumerate() {
            let mut expert_pmu = PMU::new(config.clone());
            expert_pmu.add_read_cnt(read_bundle);
            expert_pmu.add_repeat(vec![
                RepeatConfig {
                    rank: 0,
                    repetitions: 1,
                },
                RepeatConfig {
                    rank: 1,
                    repetitions: 1,
                    // repetitions: expert_partitions.iter().filter(|&&x| x == i).count(),
                },
                RepeatConfig {
                    rank: 2,
                    repetitions: seq_len,
                    // repetitions: expert_partitions.iter().filter(|&&x| x == i).count(),
                },
            ]);
            // let expert_padding: Vec<usize> = expert_partitions
            //     .iter()
            //     .flat_map(|&value| {
            //         if i != value {
            //             vec![0, 0, 0, 0]
            //         } else {
            //             vec![1, 1, 1, 1]
            //         }
            //     })
            //     .collect();
            // println!("{} | {:?}", i,expert_padding);
            // expert_pmu.add_padding(&expert_padding);

            parent.add_child(expert_pmu);
        }

        let (exp_rd_data_send1, exp_rd_data_recv1) = parent.bounded(CHAN_SIZE);
        let (exp_rd_data_send2, exp_rd_data_recv2) = parent.bounded(CHAN_SIZE);
        let (exp_rd_data_send3, exp_rd_data_recv3) = parent.bounded(CHAN_SIZE);
        let (exp_rd_data_send4, exp_rd_data_recv4) = parent.bounded(CHAN_SIZE);
        let expert1_pcu = PCU::new(
            expert_sum_hwconfig.clone(),
            expert_sum_rtconfig.clone(),
            vec![rd_data_recv1, exp1_rd_data_recv],
            vec![exp_rd_data_send1],
        );
        let expert2_pcu = PCU::new(
            expert_sum_hwconfig.clone(),
            expert_sum_rtconfig.clone(),
            vec![rd_data_recv2, exp2_rd_data_recv],
            vec![exp_rd_data_send2],
        );
        let expert3_pcu = PCU::new(
            expert_sum_hwconfig.clone(),
            expert_sum_rtconfig.clone(),
            vec![rd_data_recv3, exp3_rd_data_recv],
            vec![exp_rd_data_send3],
        );
        let expert4_pcu = PCU::new(
            expert_sum_hwconfig.clone(),
            expert_sum_rtconfig.clone(),
            vec![rd_data_recv4, exp4_rd_data_recv],
            vec![exp_rd_data_send4],
        );
        parent.add_child(expert1_pcu);
        parent.add_child(expert2_pcu);
        parent.add_child(expert3_pcu);
        parent.add_child(expert4_pcu);
        // let print_data = PrinterContext::new(exp_rd_data_recv1);
        // parent.add_child(print_data);

        let (exp_accum_data_send1, exp_accum_data_recv1) = parent.bounded(CHAN_SIZE);
        let (exp_accum_data_send2, exp_accum_data_recv2) = parent.bounded(CHAN_SIZE);
        let (exp_accum_data_send3, exp_accum_data_recv3) = parent.bounded(CHAN_SIZE);

        let expert_accum_hwconfig = HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::MAP(ALUOp::ADD_FP32)]),
            }],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 4,
            num_vector_outputs: 1,
        };

        let expert_accum_rtconfig = RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::MAP(
                    ALUOp::ADD_FP32,
                    vec![ALUInput::PREV(0), ALUInput::PREV(1)],
                    0,
                ),
            }],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
        };

        let experts_accum1 = PCU::new(
            expert_accum_hwconfig.clone(),
            expert_accum_rtconfig.clone(),
            vec![exp_rd_data_recv1, exp_rd_data_recv2],
            vec![exp_accum_data_send1],
        );
        let experts_accum2 = PCU::new(
            expert_accum_hwconfig.clone(),
            expert_accum_rtconfig.clone(),
            vec![exp_rd_data_recv3, exp_rd_data_recv4],
            vec![exp_accum_data_send2],
        );
        let experts_accum3 = PCU::new(
            expert_accum_hwconfig.clone(),
            expert_accum_rtconfig.clone(),
            vec![exp_accum_data_recv1, exp_accum_data_recv2],
            vec![exp_accum_data_send3],
        );
        parent.add_child(experts_accum1);
        parent.add_child(experts_accum2);
        parent.add_child(experts_accum3);

        // let print_data = PrinterContext::new(exp_accum_data_recv1);
        let print_data = PrinterContext::new(exp_accum_data_recv3);
        parent.add_child(print_data);

        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        println!("{:?}", executed.dump_failures());
        // assert!(executed.passed());
        // let NUM_ELEMENTS = 6;
        // assert_eq!(
        //     executed.elapsed_cycles().unwrap(),
        //     NUM_ELEMENTS + 2 /* Delay from Stop Tokens */+ ALUOp::ADD_FP32.delay() as u64 + ALUOp::MUL_FP32.delay() as u64
        // );
    }
}
