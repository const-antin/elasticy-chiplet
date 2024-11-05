#[cfg(test)]
mod tests {
    use crate::hwsim::{
        alu::{ALUHwConfig, ALUInput, ALUOp, ALURtConfig},
        pcu::{HwConfig, PCUAccumConfig, PCUData, RtConfig, PCU},
        pmu::{PMU, PMUConfig},
        pmu_utils::{
        read_cnt_bundle::ReadCntBundle,
        access_range::AccessRange,
        behavior::Behavior,
        fill_cnt_pipeline::BuffId,
        },
        scalar::Scalar,
    };
    use crate::{scalar_ref, scalar_val};
    use dam::{
        simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
        utility_contexts::{GeneratorContext, PrinterContext},
    };
    use std::collections::{HashSet, HashMap};

    #[test]
    fn naive_attention_test() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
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
            vec![AccessRange::new(0, 3, 1, 0), AccessRange::new(0, 2, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        init_buffer_info.insert(
            BuffId { id: 1 },
            vec![AccessRange::new(0, 3, 1, 0), AccessRange::new(0, 2, 1, 0)],
        );
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(
            BuffId { id: 0 },
            "data/tensor.txt".to_string(),
        );
        init_buffer_paths.insert(
            BuffId { id: 1 },
            "data/tensor.txt".to_string(),
        );
        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config);
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);
        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };
        let request_gen = GeneratorContext::new(
            // move || [scalar_ref!(Buffer;0), PCUData{ data: vec![Scalar::StopToken(3)]}].into_iter(),
            move || [scalar_ref!(Buffer;0)].into_iter(),
            rd_addr_send,
        );
        let (rd_addr_send_1, rd_addr_recv_1) = parent.bounded(CHAN_SIZE);
        let (rd_data_send_1, rd_data_recv_1) = parent.bounded(CHAN_SIZE);
        let read_bundle_1 = ReadCntBundle {
            replay_req: rd_addr_recv_1,
            gen_data: vec![rd_data_send_1],
            bandwidth: 1,
        };
        let request_gen_1 = GeneratorContext::new(
            // move || [scalar_ref!(Buffer;0), PCUData{ data: vec![Scalar::StopToken(3)]}].into_iter(),
            move || [scalar_ref!(Buffer;0)].into_iter(),
            rd_addr_send_1,
        );
        PMU.add_read_cnt(read_bundle);
        PMU.add_read_cnt(read_bundle_1);
        parent.add_child(PMU);
        parent.add_child(request_gen);
        parent.add_child(request_gen_1);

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
            hold_until_stop: vec![None, Some(PCUAccumConfig {
                init: Scalar::FP32(0.0),
                rank: 1,
            })],
            repeat_configs: vec![None, None],
        };

        let (o0, rcv) = parent.bounded(CHAN_SIZE);
        let pcu = PCU::new(
            hw_config,
            rt_config,
            vec![rd_data_recv, rd_data_recv_1],
            vec![o0],
        );
        parent.add_child(pcu);

        // let rcv_gen = (32..33)
        //     .into_iter()
        //     .map(|x| PCUData {
        //         data: vec![Scalar::FP32(x)],
        //     })
        //     .chain(std::iter::once(PCUData {
        //         data: vec![Scalar::StopToken(1)],
        //     }))
        //     .chain((32..33).into_iter().map(|x| PCUData {
        //         data: vec![Scalar::FP32(x)],
        //     }))
        //     .chain(std::iter::once(PCUData {
        //         data: vec![Scalar::StopToken(1)],
        //     }));
        // let rcv = CheckerContext::new(|| {rcv_gen}, rcv);
        // parent.add_child(rcv);

        let print_data = PrinterContext::new(rcv);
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
