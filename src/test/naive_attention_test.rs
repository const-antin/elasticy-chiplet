#[cfg(test)]
mod tests {
    use crate::hwsim::{
        alu::{ALUHwConfig, ALUInput, ALUOp, ALURtConfig},
        pcu::{HwConfig, PCUAccumConfig, RtConfig, PCU},
        pmu::{PMUConfig, PMU},
        pmu_utils::{
            access_range::AccessRange, behavior::Behavior, fill_cnt_pipeline::BuffId,
            fill_cnt_pipeline::FillCntBundle, read_cnt_bundle::ReadCntBundle,
            repeat_config::RepeatConfig, split_config::SplitConfig,
        },
        scalar::Scalar,
    };
    use crate::scalar_ref;
    use dam::{
        simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
        utility_contexts::{GeneratorContext, PrinterContext},
    };
    use std::collections::{HashMap, HashSet};

    #[test]
    fn naive_attention_test() {
        let embedding_size = 128;
        const BUFFER_INFO_CAP: usize = 4;
        const BUFFER_CAP: usize = 1024;
        let mut parent = ProgramBuilder::default();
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
                AccessRange::new(0, embedding_size, 1, 0),
                AccessRange::new(0, embedding_size, 1, 0),
            ],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 0 }, "data/tensor_q_1024.txt".to_string());
        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut init_buffer_info2 = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info2.insert(
            BuffId { id: 1 },
            vec![
                AccessRange::new(0, embedding_size, 1, 0),
                AccessRange::new(0, embedding_size, 1, 0),
            ],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths2 = HashMap::<BuffId, String>::new();
        init_buffer_paths2.insert(BuffId { id: 1 }, "data/tensor_k_1024.txt".to_string());
        let mut initial_q = PMU::new(config);
        let mut repeated_k = PMU::new(PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info: init_buffer_info2,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths: init_buffer_paths2,
        });
        let (rd_addr_initial_q_send, rd_addr_initial_q_recv) = parent.unbounded();
        let (rd_data_initial_q_send, rd_data_initial_q_recv) = parent.unbounded();
        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_initial_q_recv,
            gen_data: vec![rd_data_initial_q_send],
            bandwidth: 1,
        };
        let request_gen = GeneratorContext::new(
            move || [scalar_ref!(Buffer;0)].into_iter(),
            rd_addr_initial_q_send,
        );
        let (rd_addr_initial_k_send, rd_addr_initial_k_recv) = parent.unbounded();
        let (rd_data_initial_k_send, rd_data_initial_k_recv) = parent.unbounded();
        let read_bundle_1 = ReadCntBundle {
            replay_req: rd_addr_initial_k_recv,
            gen_data: vec![rd_data_initial_k_send],
            bandwidth: 1,
        };
        let request_gen_1 = GeneratorContext::new(
            move || [scalar_ref!(Buffer;1)].into_iter(),
            rd_addr_initial_k_send,
        );
        initial_q.add_read_cnt(read_bundle);
        repeated_k.add_read_cnt(read_bundle_1);
        initial_q.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 1,
                repetitions: embedding_size,
            },
        ]);
        repeated_k.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 1,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 2,
                repetitions: embedding_size,
            },
        ]);

        const EMPTY_BUFFER_INFO_CAP: usize = 1;
        const EMPTY_BUFFER_CAP: usize = 1024;
        let empty_init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        let empty_init_buffer_paths = HashMap::<BuffId, String>::new();

        let empty_config = PMUConfig {
            buffer_info_capacity: EMPTY_BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info: empty_init_buffer_info,
            buffer_capacity: EMPTY_BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths: empty_init_buffer_paths,
        };
        let mut repeated_q = PMU::new(empty_config.clone());
        let (rd_addr_send_repeated_q, rd_addr_recv_repeated_q) = parent.unbounded();
        let (rd_data_send_repeated_q, rd_data_recv_repeated_q) = parent.unbounded();
        let fill_bundle_repeated_q = FillCntBundle {
            data: rd_data_initial_q_recv,
            gen_buff_id: rd_addr_send_repeated_q,
            rank: 2,
            bandwidth: 1,
            preserve: true,
            max_rank: 2,
        };
        let read_bundle_repeated_q = ReadCntBundle {
            replay_req: rd_addr_recv_repeated_q,
            gen_data: vec![rd_data_send_repeated_q],
            bandwidth: 1,
        };
        repeated_q.add_read_cnt(read_bundle_repeated_q);
        repeated_q.add_fill_cnt(fill_bundle_repeated_q);
        repeated_q.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: embedding_size,
        }]);

        parent.add_child(initial_q);
        parent.add_child(repeated_k);
        parent.add_child(request_gen);
        parent.add_child(request_gen_1);
        parent.add_child(repeated_q);

        let hw_config = HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([ALUOp::MUL_FP32]),
                },
                ALUHwConfig {
                    supported_ops: HashSet::from([ALUOp::ADD_FP32]),
                },
            ],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 4,
            num_vector_outputs: 1,
        };

        let rt_config = RtConfig {
            alu_configs: vec![
                ALURtConfig {
                    op: ALUOp::MUL_FP32,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::PREV(1),
                    target: 0,
                },
                ALURtConfig {
                    op: ALUOp::ADD_FP32,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::NEXT(0),
                    target: 0,
                },
            ],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            // hold_until_stop: None,
            hold_until_stop: Some(PCUAccumConfig {
                init: Scalar::FP32(0.0),
                rank: 1,
            }),
        };

        let (o0, rcv) = parent.unbounded();
        let pcu = PCU::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![rd_data_recv_repeated_q, rd_data_initial_k_recv],
            vec![o0],
        );
        parent.add_child(pcu);

        // let print_data2 = PrinterContext::new(rcv);
        // parent.add_child(print_data2);

        let mut qk_broadcast = PMU::new(empty_config.clone());
        let (qk_broadcast_addr_send, qk_broadcast_addr_recv) = parent.unbounded();
        let (qk_broadcast1_data_send, qk_broadcast1_data_recv) = parent.unbounded();
        let (redundant1_send, redundant1_recv) = parent.unbounded();
        let qk_broadcast_fill_bundle = FillCntBundle {
            data: rcv,
            gen_buff_id: qk_broadcast_addr_send,
            rank: 2,
            bandwidth: 1,
            preserve: false,
            max_rank: 2,
        };
        let qk_broadcast_read_bundle = ReadCntBundle {
            replay_req: qk_broadcast_addr_recv,
            gen_data: vec![qk_broadcast1_data_send, redundant1_send],
            bandwidth: 1,
        };
        qk_broadcast.add_read_cnt(qk_broadcast_read_bundle);
        qk_broadcast.add_fill_cnt(qk_broadcast_fill_bundle);
        parent.add_child(qk_broadcast);
        // let print_data2 = PrinterContext::new(qk_broadcast1_data_recv);
        // parent.add_child(print_data2);

        // let (pcu_exp_send, pcu_exp_recv) = parent.unbounded();
        let (pcu_exp_send, pcu_exp_recv) = parent.unbounded_with_latency(6, 6); // Suppose the latency for exponential operation is 6+6.
        let nop_pcu = PCU::new(
            HwConfig {
                alu_configs: vec![ALUHwConfig {
                    supported_ops: HashSet::from([ALUOp::EXP_FP32]),
                }],
                num_simd_lanes: 1,
                num_vector_input_ports: 2,
                num_register_sets: 2,
                num_vector_outputs: 1,
            },
            RtConfig {
                alu_configs: vec![ALURtConfig {
                    op: ALUOp::EXP_FP32,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::PREV(1),
                    target: 0,
                }],
                dequeue_from_inputs: vec![0, 1].into_iter().collect(),
                enqueue_to_outputs: vec![0].into_iter().collect(),
                hold_until_stop: None,
            },
            vec![qk_broadcast1_data_recv, redundant1_recv],
            vec![pcu_exp_send],
        );
        parent.add_child(nop_pcu);

        // let print_data2 = PrinterContext::new(pcu_exp_recv);
        // parent.add_child(print_data2);

        let mut qkexp_broadcast = PMU::new(empty_config.clone());
        let (qkexp_broadcast_addr_send, qkexp_broadcast_addr_recv) = parent.unbounded();
        let (qkexp_broadcast1_data_send, qkexp_broadcast1_data_recv) = parent.unbounded();
        let (qkexp_broadcast2_data_send, qkexp_broadcast2_data_recv) = parent.unbounded();
        let qkexp_broadcast_fill_bundle = FillCntBundle {
            data: pcu_exp_recv,
            gen_buff_id: qkexp_broadcast_addr_send,
            rank: 2,
            bandwidth: 1,
            preserve: false,
            max_rank: 2,
        };
        let qkexp_broadcast_read_bundle = ReadCntBundle {
            replay_req: qkexp_broadcast_addr_recv,
            gen_data: vec![qkexp_broadcast1_data_send, qkexp_broadcast2_data_send],
            bandwidth: 1,
        };
        qkexp_broadcast.add_read_cnt(qkexp_broadcast_read_bundle);
        qkexp_broadcast.add_fill_cnt(qkexp_broadcast_fill_bundle);
        parent.add_child(qkexp_broadcast);

        let sum_softmax_hw_config = HwConfig {
            alu_configs: vec![
                ALUHwConfig {
                    supported_ops: HashSet::from([ALUOp::ADD_FP32])
                };
                1
            ],
            num_simd_lanes: 1,
            num_vector_input_ports: 1,
            num_register_sets: 1,
            num_vector_outputs: 1,
        };

        let sum_softmax_rt_config = RtConfig {
            alu_configs: vec![
                ALURtConfig {
                    op: ALUOp::ADD_FP32,
                    in_a: ALUInput::PREV(0),
                    in_b: ALUInput::NEXT(0),
                    target: 0
                };
                1
            ],
            dequeue_from_inputs: vec![0].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            hold_until_stop: Some(PCUAccumConfig {
                init: Scalar::FP32(0.0),
                rank: 1,
            }),
        };

        let (o0_sum_softmax, rcv_sum_softmax) = parent.unbounded();
        let pcu_sum_softmax = PCU::new(
            sum_softmax_hw_config,
            sum_softmax_rt_config,
            vec![qkexp_broadcast1_data_recv],
            vec![o0_sum_softmax],
        );
        parent.add_child(pcu_sum_softmax);
        // let print_data = PrinterContext::new(rcv_sum_softmax);
        // parent.add_child(print_data);

        let mut repeated_sum_for_softmax = PMU::new(empty_config.clone());
        let (repeated_sum_for_softmax_addr_send, repeated_sum_for_softmax_addr_recv) =
            parent.unbounded();
        let (repeated_sum_for_softmax_data_send, repeated_sum_for_softmax_data_recv) =
            parent.unbounded();
        let repeated_sum_for_softmax_fill_bundle = FillCntBundle {
            data: rcv_sum_softmax,
            gen_buff_id: repeated_sum_for_softmax_addr_send,
            rank: 1,
            bandwidth: 1,
            preserve: true,
            max_rank: 1,
        };
        let repeated_sum_for_softmax_read_bundle = ReadCntBundle {
            replay_req: repeated_sum_for_softmax_addr_recv,
            gen_data: vec![repeated_sum_for_softmax_data_send],
            bandwidth: 1,
        };
        repeated_sum_for_softmax.add_read_cnt(repeated_sum_for_softmax_read_bundle);
        repeated_sum_for_softmax.add_fill_cnt(repeated_sum_for_softmax_fill_bundle);
        repeated_sum_for_softmax.add_repeat(vec![RepeatConfig {
            rank: 0,
            repetitions: embedding_size,
        }]);
        parent.add_child(repeated_sum_for_softmax);

        // let print_data = PrinterContext::new(repeated_sum_for_softmax_data_recv);
        // parent.add_child(print_data);

        let mut reshape_for_repeated_sum = PMU::new(empty_config.clone());
        let (reshape_for_repeated_sum_addr_send, reshape_for_repeated_sum_addr_recv) =
            parent.unbounded();
        let (reshape_for_repeated_sum_data_send, reshape_for_repeated_sum_data_recv) =
            parent.unbounded();
        let reshape_for_repeated_sum_fill_bundle = FillCntBundle {
            data: repeated_sum_for_softmax_data_recv,
            gen_buff_id: reshape_for_repeated_sum_addr_send,
            rank: 1,
            bandwidth: 1,
            preserve: true,
            max_rank: 1,
        };
        let reshape_for_repeated_sum_read_bundle = ReadCntBundle {
            replay_req: reshape_for_repeated_sum_addr_recv,
            gen_data: vec![reshape_for_repeated_sum_data_send],
            bandwidth: 1,
        };
        reshape_for_repeated_sum.add_read_cnt(reshape_for_repeated_sum_read_bundle);
        reshape_for_repeated_sum.add_fill_cnt(reshape_for_repeated_sum_fill_bundle);
        reshape_for_repeated_sum.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: embedding_size,
        }]);
        parent.add_child(reshape_for_repeated_sum);

        // let print_data = PrinterContext::new(reshape_for_repeated_sum_data_recv);
        // parent.add_child(print_data);

        let pcu_divide_hw_config = HwConfig {
            alu_configs: vec![ALUHwConfig {
                supported_ops: HashSet::from([ALUOp::DIV_FP32]),
            }],
            num_simd_lanes: 1,
            num_vector_input_ports: 2,
            num_register_sets: 4,
            num_vector_outputs: 1,
        };

        let pcu_divide_rt_config = RtConfig {
            alu_configs: vec![ALURtConfig {
                op: ALUOp::DIV_FP32,
                in_a: ALUInput::PREV(0),
                in_b: ALUInput::PREV(1),
                target: 0,
            }],
            dequeue_from_inputs: vec![0, 1].into_iter().collect(),
            enqueue_to_outputs: vec![0].into_iter().collect(),
            hold_until_stop: None,
        };

        let (pcu_divide_softmax_send, pcu_divide_softmax_recv) = parent.unbounded();
        let mut pcu_divide_softmax = PCU::new(
            pcu_divide_hw_config,
            pcu_divide_rt_config,
            vec![
                qkexp_broadcast2_data_recv,
                reshape_for_repeated_sum_data_recv,
            ],
            vec![pcu_divide_softmax_send],
        );

        parent.add_child(pcu_divide_softmax);

        // let print_data = PrinterContext::new(pcu_divide_softmax_recv);
        // parent.add_child(print_data);

        let mut repeated_softmax = PMU::new(empty_config.clone());
        let (rd_addr_send_repeated_softmax, rd_addr_recv_repeated_softmax) = parent.unbounded();
        let (rd_data_send_repeated_softmax, rd_data_recv_repeated_softmax) = parent.unbounded();
        let fill_bundle_repeated_softmax = FillCntBundle {
            data: pcu_divide_softmax_recv,
            gen_buff_id: rd_addr_send_repeated_softmax,
            rank: 2,
            bandwidth: 1,
            preserve: false,
            max_rank: 3,
        };
        let read_bundle_repeated_softmax = ReadCntBundle {
            replay_req: rd_addr_recv_repeated_softmax,
            gen_data: vec![rd_data_send_repeated_softmax],
            bandwidth: 1,
        };
        repeated_softmax.add_fill_cnt(fill_bundle_repeated_softmax);
        repeated_softmax.add_read_cnt(read_bundle_repeated_softmax);
        repeated_softmax.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 1,
                repetitions: embedding_size,
            },
        ]);
        parent.add_child(repeated_softmax);

        // let print_data = PrinterContext::new(rd_data_recv_repeated_softmax);
        // parent.add_child(print_data);

        let mut reshaped_softmax = PMU::new(empty_config.clone());
        let (rd_addr_send_reshaped_softmax, rd_addr_recv_reshaped_softmax) = parent.unbounded();
        let (rd_data_send_reshaped_softmax, rd_data_recv_reshaped_softmax) = parent.unbounded();
        let fill_bundle_reshaped_softmax = FillCntBundle {
            data: rd_data_recv_repeated_softmax,
            gen_buff_id: rd_addr_send_reshaped_softmax,
            rank: 2,
            bandwidth: 1,
            preserve: false,
            max_rank: 3,
        };
        let read_bundle_reshaped_softmax = ReadCntBundle {
            replay_req: rd_addr_recv_reshaped_softmax,
            gen_data: vec![rd_data_send_reshaped_softmax],
            bandwidth: 1,
        };
        reshaped_softmax.add_read_cnt(read_bundle_reshaped_softmax);
        reshaped_softmax.add_fill_cnt(fill_bundle_reshaped_softmax);
        reshaped_softmax.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: embedding_size,
        }]);
        parent.add_child(reshaped_softmax);

        // let print_data = PrinterContext::new(rd_data_recv_reshaped_softmax);
        // parent.add_child(print_data);

        let mut init_buffer_info_v = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info_v.insert(
            BuffId { id: 2 },
            vec![
                AccessRange::new(0, embedding_size, 1, 0),
                AccessRange::new(0, embedding_size, 1, 0),
            ],
        ); // The AccessRange is the inverse order of the pytorch shape

        let mut init_buffer_paths_v = HashMap::<BuffId, String>::new();
        init_buffer_paths_v.insert(
            BuffId { id: 2 },
            "/Users/jungwkim/gits/HAL/data/tensor_v_1024.txt".to_string(),
        );

        let config_v = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info: init_buffer_info_v,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths: init_buffer_paths_v,
        };

        // We assume V is already transpose, like Hop.
        let mut initial_v = PMU::new(config_v.clone());
        let (rd_addr_send_initial_v, rd_addr_recv_initial_v) = parent.unbounded();
        let (rd_data_send_initial_v, rd_data_recv_initial_v) = parent.unbounded();
        let read_bundle_v = ReadCntBundle {
            replay_req: rd_addr_recv_initial_v,
            gen_data: vec![rd_data_send_initial_v],
            bandwidth: 1,
        };
        let request_gen_initial_v = GeneratorContext::new(
            move || [scalar_ref!(Buffer;2)].into_iter(),
            rd_addr_send_initial_v,
        );
        initial_v.add_read_cnt(read_bundle_v); // V
        initial_v.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 1,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 2,
                repetitions: embedding_size,
            },
        ]);

        parent.add_child(initial_v);
        parent.add_child(request_gen_initial_v);

        let (pck_qkv_out_send, pck_qkv_out_recv) = parent.unbounded();
        let pcu_qkv = PCU::new(
            hw_config.clone(),
            rt_config.clone(),
            vec![rd_data_recv_reshaped_softmax, rd_data_recv_initial_v],
            vec![pck_qkv_out_send],
        );
        parent.add_child(pcu_qkv);

        let print_data2 = PrinterContext::new(pck_qkv_out_recv);
        parent.add_child(print_data2);

        let executed = parent
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        // println!("{:?}", executed.dump_failures());
        // assert!(executed.passed());
        // let NUM_ELEMENTS = 6;
        // assert_eq!(
        //     executed.elapsed_cycles().unwrap(),
        //     NUM_ELEMENTS + 2 /* Delay from Stop Tokens */+ ALUOp::ADD_FP32.delay() as u64 + ALUOp::MUL_FP32.delay() as u64
        // );
    }
}
