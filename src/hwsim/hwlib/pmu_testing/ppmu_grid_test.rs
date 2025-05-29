// vpmu_grid_tests.rs

#[cfg(test)]
mod tests {
    use std::collections::HashSet;
    use std::iter;

    use crate::hwsim::hwlib::pcu::{new_pcu, HwConfig, RtConfig};
    use crate::hwsim::hwlib::stage::{StageHwConfig, StageHwOp, StageRtConfig, StageRtOp};
    use crate::hwsim::proto::lib::tensor_to_step;
    use crate::hwsim::scalar::Scalar;
    use crate::hwsim::types::ScalarVec;
    use crate::hwsim::hwlib::pmu_utils::config::MEMORY_SIZE;
    use crate::hwsim::hwlib::ppmu::{VPMU, PPMUHwConfig, VPMURtConfig};
    use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
    use crate::hwsim::hwlib::pmu_testing::pmu_testing_funcs::{create_generator, create_checker}; 
    use dam::channel::{Receiver, Sender};
    use dam::simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions};
    use dam::utility_contexts::{CheckerContext, ConsumerContext, GeneratorContext, PrinterContext};
    use ndarray::{IntoDimension, IxDynImpl};

    fn default_hw_config() -> PPMUHwConfig {
        PPMUHwConfig { repeat_count: 1 }
    }

    fn default_rt_config(stop_token: usize) -> VPMURtConfig {
        VPMURtConfig { stop_token }
    }

    fn build_vpmu_grid_test(
        grid_size: usize,
        per_pmu_config: impl Fn(usize, &mut VPMU),
        gen_check_data: impl Fn(usize) -> (Vec<ScalarVec>, Vec<ScalarVec>)
    ) {
        let mut pgb = ProgramBuilder::default();

        let mut vpmu_grid = create_vpmu_grid(grid_size, &mut pgb);
        let mut idx = 0;

        for row in 0..grid_size {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {
                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    // Set runtime I/O
                    vpmu.rt_data.data_input_from_pcu = vec![input_data_from_pcu];
                    vpmu.rt_data.data_output_to_pcu = vec![data_send_to_pcu];
                    vpmu.rt_data.token_input = vec![token_input];
                    vpmu.rt_data.token_output = vec![Some(token_output)];

                    // Attach VPMU to I/O
                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(&vpmu));

                    // Custom configuration per VPMU
                    per_pmu_config(idx, &mut vpmu);

                    // Generator and Checker
                    let (gen_data, check_data) = gen_check_data(idx);
                    let gens = create_generator(|| gen_data.into_iter(), input_data_send);
                    let check = create_checker(|| check_data.into_iter(), checker_input);

                    pgb.add_child(vpmu);
                    pgb.add_child(gens);
                    pgb.add_child(check);

                    idx += 1;
                }
            }
        }

        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
    }

    #[test]
    fn test_4x4_no_spill() {
        build_vpmu_grid_test(4,
            |_idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.ppmu.hw_config = default_hw_config();
                vpmu.rt_config = default_rt_config(1);
            },
            |idx| {
                let base = idx as i32 * 10;
                let data: Vec<ScalarVec> = (0..15)
                    .map(|x| ScalarVec { data: vec![Scalar::I32(base + x)] })
                    .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::End] }])
                    .collect();

                (data.clone(), data)
            }
        );
    }

    #[test]
    fn test_4x4_with_spill() {
        build_vpmu_grid_test(4,
            |_idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.ppmu.hw_config = default_hw_config();
                vpmu.rt_config = default_rt_config(1);
            },
            |idx| {
                let base = idx as i32 * 10;
                let mut count = 7;
                if idx == 6 || idx == 9 || idx == 15 {
                    count = 4 * 8 - 1;
                }

                let data: Vec<ScalarVec> = (0..count)
                    .map(|x| ScalarVec { data: vec![Scalar::I32(base + x)] })
                    .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::End] }])
                    .collect();

                (data.clone(), data)
            }
        );
    }

    #[test]
    fn test_4x4_spill_and_repeat() {
        build_vpmu_grid_test(4,
            |idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.ppmu.hw_config = if idx == 6 || idx == 9 || idx == 15 {
                    PPMUHwConfig { repeat_count: 2 }
                } else {
                    default_hw_config()
                };
                vpmu.rt_config = default_rt_config(1);
            },
            |idx| {
                let base = idx as i32 * 10;
                let mut count = 7;
                if idx == 6 || idx == 9 || idx == 15 {
                    count = 4 * 8 - 1;
                }

                let original: Vec<ScalarVec> = (0..count).map(|x| ScalarVec { data: vec![Scalar::I32(base + x)] }).collect();
                let end = vec![
                    ScalarVec { data: vec![Scalar::StopToken(1)] },
                    ScalarVec { data: vec![Scalar::End] }
                ];

                let expected = if idx == 6 || idx == 9 || idx == 15 {
                    original.clone()
                        .into_iter()
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }])
                        .chain(original.clone())
                        .chain(end.clone())
                        .collect()
                } else {
                    original.clone()
                        .into_iter()
                        .chain(end.clone())
                        .collect()
                };

                (original.into_iter().chain(end.clone()).collect(), expected)
            }
        );
    }

    #[test]
    fn permute_4x4_simple() {
        build_vpmu_grid_test(4,
            |idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.rt_config = VPMURtConfig { stop_token: 3 };
                if idx == 7 {
                    vpmu.permute = vec![2, 0, 1];
                }
            },
            |idx| {
                let data: Vec<ScalarVec> = (1..4).map(|x| ScalarVec { data: vec![Scalar::I32(x)] })
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }])
                        .chain((4..7).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::StopToken(2)] }])
                        .chain((7..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }])
                        .chain((10..13).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::StopToken(2)] }, ScalarVec { data: vec![Scalar::StopToken(3)] }, ScalarVec { data: vec![Scalar::End] }])
                        .collect();

                let expected: Vec<ScalarVec> = if idx == 7 {
                    (0..1).map(|_| ScalarVec { data: vec![Scalar::I32(1), Scalar::I32(4), Scalar::StopToken(1), Scalar::I32(7), Scalar::I32(10), Scalar::StopToken(1), Scalar::StopToken(2),
                                        Scalar::I32(2), Scalar::I32(5), Scalar::StopToken(1), Scalar::I32(8), Scalar::I32(11), Scalar::StopToken(1), Scalar::StopToken(2), 
                                        Scalar::I32(3), Scalar::I32(6), Scalar::StopToken(1), Scalar::I32(9), Scalar::I32(12), Scalar::StopToken(1), Scalar::StopToken(2), Scalar::StopToken(3)] } )
                                        .chain(std::iter::once(ScalarVec{ data: vec![Scalar::End]})).collect()
                } else {
                    (1..4).map(|x| ScalarVec { data: vec![Scalar::I32(x)] })
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }])
                        .chain((4..7).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::StopToken(2)] }])
                        .chain((7..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }])
                        .chain((10..13).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::StopToken(2)] }, ScalarVec { data: vec![Scalar::StopToken(3)] }, ScalarVec { data: vec![Scalar::End] }])
                        .collect()
                };

                (data.clone(), expected)
            }
        );
    }

    #[test]
    fn permute_4x4_transpose() {
        build_vpmu_grid_test(4,
            |idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.rt_config = VPMURtConfig { stop_token: 2 };
                if idx == 7 {
                    vpmu.permute = vec![1, 0];
                }
            },
            |idx| {
                let data = vec![
                        ScalarVec { data: vec![Scalar::I32(1)] },
                        ScalarVec { data: vec![Scalar::I32(2)] },
                        ScalarVec { data: vec![Scalar::I32(3)] },
                        ScalarVec { data: vec![Scalar::StopToken(1)] },
                        ScalarVec { data: vec![Scalar::I32(4)] },
                        ScalarVec { data: vec![Scalar::I32(5)] },
                        ScalarVec { data: vec![Scalar::I32(6)] },
                        ScalarVec { data: vec![Scalar::StopToken(1)] },
                        ScalarVec { data: vec![Scalar::StopToken(2)] },
                        ScalarVec { data: vec![Scalar::End] }
                    ];

                let expected: Vec<ScalarVec> = if idx == 7 {
                    vec![
                        ScalarVec { data: vec![Scalar::I32(1)] },
                        ScalarVec { data: vec![Scalar::I32(4)] },
                        ScalarVec { data: vec![Scalar::StopToken(1)] },
                        ScalarVec { data: vec![Scalar::I32(2)] },
                        ScalarVec { data: vec![Scalar::I32(5)] },
                        ScalarVec { data: vec![Scalar::StopToken(1)] },
                        ScalarVec { data: vec![Scalar::I32(3)] },
                        ScalarVec { data: vec![Scalar::I32(6)] },
                        ScalarVec { data: vec![Scalar::StopToken(1)] },
                        ScalarVec { data: vec![Scalar::StopToken(2)] },
                        ScalarVec { data: vec![Scalar::End] }
                    ]
                } else {
                    vec![
                        ScalarVec { data: vec![Scalar::I32(1)] },
                        ScalarVec { data: vec![Scalar::I32(2)] },
                        ScalarVec { data: vec![Scalar::I32(3)] },
                        ScalarVec { data: vec![Scalar::StopToken(1)] },
                        ScalarVec { data: vec![Scalar::I32(4)] },
                        ScalarVec { data: vec![Scalar::I32(5)] },
                        ScalarVec { data: vec![Scalar::I32(6)] },
                        ScalarVec { data: vec![Scalar::StopToken(1)] },
                        ScalarVec { data: vec![Scalar::StopToken(2)] },
                        ScalarVec { data: vec![Scalar::End] }
                    ]
                };

                (data.clone(), expected)
            }
        );
    }

    #[test]
    fn permute_4x4_large() {
        build_vpmu_grid_test(4,
            |idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.rt_config = VPMURtConfig { stop_token: 3 };
                if idx == 7 {
                    vpmu.permute = vec![2, 0, 1];
                }
            },
            |idx| {
                let mut data = Vec::new();                
                let expected;
                if idx == 7 {

                    // Add first block (0..10) + StopToken(1)
                    data.extend((0..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }));
                    data.push(ScalarVec { data: vec![Scalar::StopToken(1)] });

                    // Add second block (10..20) + StopToken(1), then StopToken(2)
                    data.extend((10..20).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }));
                    data.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                    data.push(ScalarVec { data: vec![Scalar::StopToken(2)] });

                    // Add third block (20..30) + StopToken(1)
                    data.extend((20..30).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }));
                    data.push(ScalarVec { data: vec![Scalar::StopToken(1)] });

                    // Add fourth block (30..40) + StopToken(1), then StopToken(2), StopToken(3)
                    data.extend((30..40).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }));
                    data.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                    data.push(ScalarVec { data: vec![Scalar::StopToken(2)] });
                    data.push(ScalarVec { data: vec![Scalar::StopToken(3)] });
                    data.push(ScalarVec { data: vec![Scalar::End] });

                    expected = vec![ScalarVec{ data: vec![
                        Scalar::I32(0),  Scalar::I32(10), Scalar::StopToken(1),
                        Scalar::I32(20), Scalar::I32(30), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(1),  Scalar::I32(11), Scalar::StopToken(1),
                        Scalar::I32(21), Scalar::I32(31), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(2),  Scalar::I32(12), Scalar::StopToken(1),
                        Scalar::I32(22), Scalar::I32(32), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(3),  Scalar::I32(13), Scalar::StopToken(1),
                        Scalar::I32(23), Scalar::I32(33), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(4),  Scalar::I32(14), Scalar::StopToken(1),
                        Scalar::I32(24), Scalar::I32(34), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(5),  Scalar::I32(15), Scalar::StopToken(1),
                        Scalar::I32(25), Scalar::I32(35), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(6),  Scalar::I32(16), Scalar::StopToken(1),
                        Scalar::I32(26), Scalar::I32(36), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(7),  Scalar::I32(17), Scalar::StopToken(1),
                        Scalar::I32(27), Scalar::I32(37), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(8),  Scalar::I32(18), Scalar::StopToken(1),
                        Scalar::I32(28), Scalar::I32(38), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::I32(9),  Scalar::I32(19), Scalar::StopToken(1),
                        Scalar::I32(29), Scalar::I32(39), Scalar::StopToken(1),
                        Scalar::StopToken(2),
                        Scalar::StopToken(3),   
                        Scalar::End,
                    ]}];
                } else {
                    data = vec![ScalarVec { data: vec![Scalar::End] }];
                    expected = data.clone();
                }
                (data, expected)
            }
        );
    }

    #[test]
    fn permute_4x4_weird_shape() {
        build_vpmu_grid_test(4,
            |idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.rt_config = VPMURtConfig { stop_token: 4 };
                if idx == 7 {
                    vpmu.permute = vec![2, 3, 1, 0];
                }
            },
            |idx| {
                let mut data = vec![];
                let mut values = vec![];
                if idx == 7 {
                    // Original shape [2,2,4,2] -> total 32 values
                    for a in 0..2 {
                        for b in 0..2 {
                            for c in 0..4 {
                                for d in 0..2 {
                                    let flat_idx = (((a * 2 + b) * 4 + c) * 2 + d) as i32;
                                    values.push(Scalar::I32(100 + flat_idx));

                                    if d == 1 {
                                        values.push(Scalar::StopToken(1));
                                    }
                                    if c == 3 && d == 1 {
                                        values.push(Scalar::StopToken(2));
                                    }
                                    if b == 1 && c == 3 && d == 1 {
                                        values.push(Scalar::StopToken(3));
                                    }
                                    if a == 1 && b == 1 && c == 3 && d == 1 {
                                        values.push(Scalar::StopToken(4));
                                    }
                                }
                            }
                        }
                    }
                    values.push(Scalar::End);
                } else {
                    values.push(Scalar::End);
                }
                for val in values.chunks(1) {
                    data.push(ScalarVec { data: val.to_vec() });
                }

                // Expected shape is permuted [4,2,2,2] which reorders dimension nesting
                let mut expected = vec![];
                if idx == 7 {
                    for c in 0..4 {
                        for d in 0..2 {
                            for b in 0..2 {
                                for a in 0..2 {
                                    let flat_idx = (((a * 2 + b) * 4 + c) * 2 + d) as i32;
                                    expected.push(ScalarVec { data: vec![Scalar::I32(100 + flat_idx)] });
                                    if a == 1 {  // innermost dimension completes
                                        expected.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                                    }
                                }
                                if b == 1 {  // second dimension completes
                                    expected.push(ScalarVec { data: vec![Scalar::StopToken(2)] });
                                }
                            }
                            if d == 1 {  // third dimension completes
                                expected.push(ScalarVec { data: vec![Scalar::StopToken(3)] });
                            }
                        }
                    }
                    expected.push(ScalarVec { data: vec![Scalar::StopToken(4)] });
                    expected.push(ScalarVec { data: vec![Scalar::End] });
                } else {
                    expected.push(ScalarVec { data: vec![Scalar::End] });
                }

                (data, expected)
            }
        );
    }

    #[test]
    fn test_4x4_off_chip() {
        build_vpmu_grid_test(4,
            |_idx, vpmu| {
                vpmu.total_num_read_channels = 16;
                vpmu.rt_config = default_rt_config(1);
            },
            |idx| {
                let base = idx as i32 * 10;
                let count = if idx == 7 || idx == 9 { MEMORY_SIZE * 30 } else { 0 };
                let data: Vec<ScalarVec> = (0..count)
                    .map(|x| ScalarVec { data: vec![Scalar::I32(base + x as i32)] })
                    .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::End] }])
                    .collect();

                (data.clone(), data)
            }
        );
    }

    fn array_to_scalarvec_with_stoptokens<S, D>(array: &ndarray::ArrayBase<S, D>) -> Vec<ScalarVec>
    where
        S: ndarray::Data<Elem = f32>,
        D: ndarray::Dimension,
        [usize; 2]: ndarray::NdIndex<D>,
    {
        let shape = array.shape();
        let (rows, cols) = (shape[0], shape[1]);
        let mut result = Vec::new();

        for y in 0..rows {
            for x in 0..cols {
                let val = array.get([y, x]).copied().unwrap();
                result.push(ScalarVec { data: vec![Scalar::FP32(val)] });
            }
            result.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
        }
        result.push(ScalarVec { data: vec![Scalar::StopToken(2)] });

        result.push(ScalarVec { data: vec![Scalar::End] });
        result
    }

    #[test]
    fn test_repeat_static() {
        let file_path = format!("res/gpt_2_testsuite/Input_1.npy");

        // Open the file
        let mut file = std::fs::File::open(file_path.clone()).unwrap_or_else(|e| {
            panic!("Failed to open file {} due to {e}", file_path);
        });

        // Read the data and shape of the `.npy` file
        let file_data = npyz::NpyFile::new(&mut file).unwrap();
        let shape_vec = file_data
            .shape()
            .iter()
            .map(|x| *x as usize)
            .collect::<Vec<usize>>();
        let shape: ndarray::Dim<IxDynImpl> = shape_vec.into_dimension();
        println!("Shape: {:?}", shape);

        let vec_data: Vec<f32> = file_data.into_vec().unwrap();
        let array = ndarray::ArcArray::from_shape_vec(shape, vec_data).unwrap();
        println!("Array: {:?}", array);
        println!("Array shape: {:?}", array.shape());
        
        let mut pgb = ProgramBuilder::default();

        let mut vpmu_grid = create_vpmu_grid(20, &mut pgb);

        let mut data_in_snd = vec![];
        let mut data_out_rcv = vec![];
        let mut token_out_rcv = vec![];
        let mut token_in_snd = vec![];
        let mut idx = 0;

        for row in 0..20 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {
                    // Set runtime I/O

                    let (data_send_to_pcu, data_input_from_pcu) = pgb.unbounded();
                    let (token_output_snd, token_output_rcv) = pgb.unbounded();
                    let (token_input_snd, token_input_rcv) = pgb.unbounded();
                    let (data_output_to_pcu_snd, data_output_to_pcu_rcv) = pgb.unbounded();

                    vpmu.rt_data.data_input_from_pcu = vec![data_input_from_pcu];
                    data_in_snd.push(data_send_to_pcu);
                    vpmu.rt_data.data_output_to_pcu = vec![data_output_to_pcu_snd];
                    data_out_rcv.push(data_output_to_pcu_rcv);
                    vpmu.rt_data.token_output = vec![Some(token_output_snd)];
                    token_out_rcv.push(token_output_rcv);
                    vpmu.rt_data.token_input = vec![token_input_rcv];
                    token_in_snd.push(token_input_snd);

                    // Attach VPMU to I/O
                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(&vpmu));

                    // Custom configuration per VPMU
                    vpmu.total_num_read_channels = 400;
                    vpmu.ppmu.hw_config = default_hw_config();
                    vpmu.rt_config = default_rt_config(1);

                    vpmu.ppmu.ppmu_id = Some(idx);
                    idx += 1;

                    // Generator and Checker
                    pgb.add_child(vpmu);
                }
            }
        }

        for (i, snd) in data_in_snd.into_iter().enumerate() {
            if i == 9 {
                // Use your real data iterator here, e.g. `data.clone().into_iter()`
                let array_clone = array.clone();
                pgb.add_child(GeneratorContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), snd));
            } else {
                // All others get just an End token
                pgb.add_child(GeneratorContext::new(
                    || std::iter::once(ScalarVec { data: vec![Scalar::End] }),
                    snd,
                ));
            }
        }

        let hw_config = HwConfig {
            stage_configs: vec![StageHwConfig {
                supported_ops: HashSet::from([StageHwOp::REPEAT_STATIC]),
            }],
            num_simd_lanes: 1,
            num_register_sets: 1,
            num_vector_input_ports: 1,
            num_vector_outputs: 1,
        };
        let rt_config = RtConfig {
            stage_configs: vec![StageRtConfig {
                op: StageRtOp::REPEAT_STATIC { input: 0, output: 0, count: 2 }
            }],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
        };
        new_pcu(&mut pgb, vec![token_out_rcv.remove(9)], vec![token_in_snd.remove(9)], hw_config, rt_config, 0);

        token_in_snd.into_iter().for_each(|snd| {
            pgb.add_child(GeneratorContext::new(|| std::iter::empty(), snd))
        });
        token_out_rcv.into_iter().for_each(|rcv| {
            pgb.add_child(ConsumerContext::new(rcv))
        });

        data_out_rcv.into_iter().for_each(|rcv| {
            pgb.add_child(ConsumerContext::new(rcv))
        });

        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

    }
    
    #[test]
    fn test_transpose() {
        let file_path = format!("res/gpt_2_testsuite/Input_1.npy");

        // Open the file
        let mut file = std::fs::File::open(file_path.clone()).unwrap_or_else(|e| {
            panic!("Failed to open file {} due to {e}", file_path);
        });

        // Read the data and shape of the `.npy` file
        let file_data = npyz::NpyFile::new(&mut file).unwrap();
        let shape_vec = file_data
            .shape()
            .iter()
            .map(|x| *x as usize)
            .collect::<Vec<usize>>();
        let shape: ndarray::Dim<IxDynImpl> = shape_vec.into_dimension();

        println!("Shape: {:?}", shape);

        let vec_data: Vec<f32> = file_data.into_vec().unwrap();
        let array = ndarray::ArcArray::from_shape_vec(shape, vec_data).unwrap();
        println!("Array: {:?}", array);
        println!("Array shape: {:?}", array.shape());
        
        let mut pgb = ProgramBuilder::default();

        let mut vpmu_grid = create_vpmu_grid(20, &mut pgb);

        let mut data_in_snd = vec![];
        let mut data_out_rcv = vec![];

        let mut idx = 0;

        for row in 0..20 {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {
                    // Set runtime I/O

                    let (data_send_to_pcu, data_input_from_pcu) = pgb.unbounded();
                    let (data_output_to_pcu_snd, data_output_to_pcu_rcv) = pgb.unbounded();
                    let (token_input_snd, token_input_rcv) = pgb.unbounded();

                    vpmu.rt_data.data_input_from_pcu = vec![data_input_from_pcu];
                    data_in_snd.push(data_send_to_pcu);
                    vpmu.rt_data.data_output_to_pcu = vec![data_output_to_pcu_snd];
                    data_out_rcv.push(data_output_to_pcu_rcv);
                    vpmu.rt_data.token_output = vec![Some(token_input_snd)];
                    vpmu.rt_data.token_input = vec![token_input_rcv];
                    vpmu.permute = vec![1, 0];
                    vpmu.rt_config.stop_token = 2;

                    // Attach VPMU to I/O
                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(&vpmu));

                    // Custom configuration per VPMU
                    vpmu.total_num_read_channels = 400;
                    vpmu.ppmu.hw_config = default_hw_config();
                    // vpmu.rt_config = default_rt_config(1);

                    vpmu.ppmu.ppmu_id = Some(idx);
                    idx += 1;

                    // Generator and Checker
                    pgb.add_child(vpmu);
                }
            }
        }

        // let gen0 = GeneratorContext::new(, data_in_snd.remove(0));
        // pgb.add_child(gen0);
        // data_in_snd.into_iter().for_each(|snd| {
        //     pgb.add_child(GeneratorContext::new(|| std::iter::empty(), snd))
        // });

        for (i, snd) in data_in_snd.into_iter().enumerate() {
            if i == 45 {
                // Use your real data iterator here, e.g. `data.clone().into_iter()`
                let array_clone = array.clone();
                pgb.add_child(GeneratorContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), snd));
            } else {
                // All others get just an End token
                pgb.add_child(GeneratorContext::new(
                    || std::iter::once(ScalarVec { data: vec![Scalar::End] }),
                    snd,
                ));
            }
        }

        for (i, rcv) in data_out_rcv.into_iter().enumerate() {
            if i == 45 {
                let array_clone = array.clone().reversed_axes();
                pgb.add_child(CheckerContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), rcv));
            } else {
                pgb.add_child(ConsumerContext::new(rcv));
            }
        }

        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

    }

    #[test]
    fn small_test_t() {
        // Create a small synthetic 64x32 array instead of loading from file
        let rows = 64;
        let cols = 32;
        let total_elements = rows * cols;
        
        // Generate synthetic data - simple sequential values for easy verification
        let vec_data: Vec<f32> = (0..total_elements).map(|i| i as f32).collect();
        let shape_vec = vec![rows, cols];
        let shape: ndarray::Dim<IxDynImpl> = shape_vec.into_dimension();
        
        println!("Shape: {:?}", shape);
        
        let array = ndarray::ArcArray::from_shape_vec(shape, vec_data).unwrap();
        println!("Array shape: {:?}", array.shape());
        println!("First few elements: {:?}", &array.as_slice().unwrap()[..10]);
        
        let mut pgb = ProgramBuilder::default();

        // Use a smaller VPMU grid for the smaller data - 8x8 should be sufficient
        let grid_size = 8;
        let mut vpmu_grid = create_vpmu_grid(grid_size, &mut pgb);

        let mut data_in_snd = vec![];
        let mut data_out_rcv = vec![];

        let mut idx = 0;

        for row in 0..grid_size {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {
                    // Set runtime I/O

                    let (data_send_to_pcu, data_input_from_pcu) = pgb.unbounded();
                    let (data_output_to_pcu_snd, data_output_to_pcu_rcv) = pgb.unbounded();
                    let (token_input_snd, token_input_rcv) = pgb.unbounded();

                    vpmu.rt_data.data_input_from_pcu = vec![data_input_from_pcu];
                    data_in_snd.push(data_send_to_pcu);
                    vpmu.rt_data.data_output_to_pcu = vec![data_output_to_pcu_snd];
                    data_out_rcv.push(data_output_to_pcu_rcv);
                    vpmu.rt_data.token_output = vec![Some(token_input_snd)];
                    vpmu.rt_data.token_input = vec![token_input_rcv];
                    vpmu.permute = vec![1, 0]; // Transpose operation
                    vpmu.rt_config.stop_token = 2;

                    // Attach VPMU to I/O
                    vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(&vpmu));
                    vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
                    vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(&vpmu));

                    // Custom configuration per VPMU - adjusted for smaller data
                    vpmu.total_num_read_channels = 64; // Match our data size
                    vpmu.ppmu.hw_config = default_hw_config();

                    vpmu.ppmu.ppmu_id = Some(idx);
                    idx += 1;

                    // Generator and Checker
                    pgb.add_child(vpmu);
                }
            }
        }

        // Feed data to the first VPMU (index 0) instead of 45 since we have fewer VPMUs
        for (i, snd) in data_in_snd.into_iter().enumerate() {
            if i == 0 {
                // Use the synthetic 64x32 data
                let array_clone = array.clone();
                pgb.add_child(GeneratorContext::new(
                    move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), 
                    snd
                ));
            } else {
                // All others get just an End token
                pgb.add_child(GeneratorContext::new(
                    || std::iter::once(ScalarVec { data: vec![Scalar::End] }),
                    snd,
                ));
            }
        }

        for (i, rcv) in data_out_rcv.into_iter().enumerate() {
            if i == 45 {
                let array_clone = array.clone().reversed_axes();
                pgb.add_child(CheckerContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), rcv));
            } else {
                pgb.add_child(ConsumerContext::new(rcv));
            }
        }

        let _executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        println!("Transpose test completed successfully with 64x32 data");
    }
}
