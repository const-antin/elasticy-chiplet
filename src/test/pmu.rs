#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use dam::{simulation::ProgramBuilder, utility_contexts::*};

    use crate::{
        hwsim::{
            pcu::PCUData,
            pmu::{PMUConfig, PMU},
            pmu_utils::{
                access_range::AccessRange,
                behavior::Behavior,
                fill_cnt_pipeline::{BuffId, FillCntBundle},
                read_cnt_bundle::ReadCntBundle,
                repeat_config::RepeatConfig,
                split_config::SplitConfig,
            },
            scalar::Scalar,
        },
        scalar_ref, scalar_val,
    };

    #[test]
    fn reshape_after_repeat_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 128;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 128;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 1 },
            vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 1 }, "data/tensor_v.txt".to_string());
        let request_gen = GeneratorContext::new(
            move || [scalar_ref!(Buffer;1)].into_iter(),
            // move || [scalar_ref!(Buffer;0),PCUData {data: vec![Scalar::StopToken(3)]}].into_iter(),
            rd_addr_send,
        );

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        PMU.add_read_cnt(read_bundle);

        PMU.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 4,
            },
            RepeatConfig {
                rank: 1,
                repetitions: 1,
            },
            // RepeatConfig {
            //     rank: 2,
            //     repetitions: 1,
            // },
        ]);
        PMU.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: 2,
        }]);
        parent.add_child(PMU);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn repeat_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 32;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 1 },
            vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 1 }, "data/tensor_v.txt".to_string());
        let request_gen = GeneratorContext::new(
            move || [scalar_ref!(Buffer;1)].into_iter(),
            // move || [scalar_ref!(Buffer;0),PCUData {data: vec![Scalar::StopToken(3)]}].into_iter(),
            rd_addr_send,
        );

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut pmu = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        pmu.add_read_cnt(read_bundle);

        pmu.add_repeat(vec![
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
                repetitions: 6,
            },
        ]);
        parent.add_child(pmu);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn test_repeat_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 32;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(BuffId { id: 0 }, vec![AccessRange::new(0, 4, 1, 0),AccessRange::new(0, 6, 1, 0)]); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 0 }, "data/tensor_24.txt".to_string());
        let request_gen = GeneratorContext::new(
            move || {
                [
                    scalar_ref!(Buffer;0),
                    PCUData {
                        data: vec![Scalar::StopToken(1)],
                    },
                ]
                .into_iter()
            },
            rd_addr_send,
        );

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        PMU.add_read_cnt(read_bundle);

        PMU.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 4,
            },
            RepeatConfig {
                rank: 1,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 2,
                repetitions: 1,
            },
        ]);
        PMU.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: 4,
        }]);
        parent.add_child(PMU);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn reshape_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 32;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 0 },
            vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 0 }, "data/tensor_v.txt".to_string());
        let request_gen =
            GeneratorContext::new(move || [scalar_ref!(Buffer;0)].into_iter(), rd_addr_send);

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut pmu = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        pmu.add_read_cnt(read_bundle);
        pmu.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: 2,
        }]);
        parent.add_child(pmu);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn transpose_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 32;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 0 },
            vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 0 }, "data/tensor_v.txt".to_string());
        let request_gen =
            GeneratorContext::new(move || [scalar_ref!(Buffer;0)].into_iter(), rd_addr_send);

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        PMU.add_read_cnt(read_bundle);
        PMU.add_transpose();
        parent.add_child(PMU);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn create_read_test() {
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
            "/Users/jungwkim/gits/HAL/data/tensor.txt".to_string(),
        );
        init_buffer_paths.insert(
            BuffId { id: 1 },
            "/Users/jungwkim/gits/HAL/data/tensor.txt".to_string(),
        );
        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut pmu = PMU::new(config);
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);
        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };
        let request_gen = GeneratorContext::new(
            move || {
                [
                    scalar_ref!(Buffer;0),
                    PCUData {
                        data: vec![Scalar::StopToken(3)],
                    },
                ]
                .into_iter()
            },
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
            move || {
                [
                    scalar_ref!(Buffer;0),
                    PCUData {
                        data: vec![Scalar::StopToken(3)],
                    },
                ]
                .into_iter()
            },
            rd_addr_send_1,
        );
        let print_data = PrinterContext::new(rd_data_recv);
        let print_data_1 = PrinterContext::new(rd_data_recv_1);
        pmu.add_read_cnt(read_bundle);
        pmu.add_read_cnt(read_bundle_1);
        parent.add_child(pmu);
        parent.add_child(request_gen);
        parent.add_child(request_gen_1);
        parent.add_child(print_data);
        parent.add_child(print_data_1);

        let initialized = parent.initialize(Default::default()).unwrap();
        let summary = initialized.run(Default::default());
        println!("{:?}", summary.elapsed_cycles());
    }

    #[test]
    fn fill_read_test() {
        const CHAN_SIZE: usize = 8;
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info: HashMap::<BuffId, Vec<AccessRange>>::new(),
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths: HashMap::<BuffId, String>::new(),
        };
        let mut pmu = PMU::new(config);
        let (fill_data_send, fill_data_recv) = parent.bounded(CHAN_SIZE);
        let (gen_buff_id_send, gen_buff_id_recv) = parent.bounded(CHAN_SIZE);
        let (read_data_send, read_data_recv) = parent.bounded(CHAN_SIZE);
        let fill_bundle = FillCntBundle {
            data: fill_data_recv,
            gen_buff_id: gen_buff_id_send,
            rank: 2,
            bandwidth: 1,
            preserve: false,
            max_rank: 2,
        };
        pmu.add_fill_cnt(fill_bundle);
        let data_gen = GeneratorContext::new(
            move || {
                [
                    scalar_val!(f32;0.1),
                    scalar_val!(f32;0.2),
                    scalar_val!(f32;0.3),
                    PCUData {
                        data: vec![Scalar::StopToken(1)],
                    },
                    scalar_val!(f32;0.4),
                    scalar_val!(f32;0.5),
                    scalar_val!(f32;0.6),
                    PCUData {
                        data: vec![Scalar::StopToken(2)],
                    },
                    scalar_val!(f32;0.1),
                    scalar_val!(f32;0.2),
                    scalar_val!(f32;0.3),
                    PCUData {
                        data: vec![Scalar::StopToken(1)],
                    },
                    scalar_val!(f32;0.4),
                    scalar_val!(f32;0.5),
                    scalar_val!(f32;0.6),
                    PCUData {
                        data: vec![Scalar::StopToken(3)],
                    },
                ]
                .into_iter()
            },
            fill_data_send,
        );
        let read_bundle = ReadCntBundle {
            replay_req: gen_buff_id_recv,
            gen_data: vec![read_data_send],
            bandwidth: 1,
        };
        pmu.add_read_cnt(read_bundle);
        let print_data = PrinterContext::new(read_data_recv);
        parent.add_child(pmu);
        parent.add_child(data_gen);
        parent.add_child(print_data);

        let initialized = parent.initialize(Default::default()).unwrap();
        let summary = initialized.run(Default::default());
        println!("{:?}", summary.elapsed_cycles());
    }
}
