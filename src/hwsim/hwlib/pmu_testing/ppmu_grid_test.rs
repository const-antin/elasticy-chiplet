// vpmu_grid_tests.rs

#[cfg(test)]
mod tests {
    use std::sync::Arc;
    use crate::hwsim::scalar::Scalar;
    use crate::hwsim::types::ScalarVec;
    use crate::hwsim::hwlib::pmu_utils::config::MEMORY_SIZE;
    use crate::hwsim::hwlib::ppmu::{VPMU, PPMUHwConfig, VPMURtConfig};
    use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
    use crate::hwsim::hwlib::pmu_testing::pmu_testing_funcs::{create_generator, create_checker}; 
    use dam::simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions};
    use ramulator_wrapper::RamulatorWrapper;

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
        let ramulator = RamulatorWrapper::new("external/ramulator2_wrapper/configs/hbm2.yaml");
        let ramulator_arc = Arc::new(ramulator);

        let mut vpmu_grid = create_vpmu_grid(grid_size, &mut pgb, ramulator_arc.clone());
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
                let data: Vec<ScalarVec> = if idx == 7 {
                    (1..4).map(|x| ScalarVec { data: vec![Scalar::I32(x)] })
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }])
                        .chain((4..7).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::StopToken(2)] }])
                        .chain((7..10).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }])
                        .chain((10..13).map(|x| ScalarVec { data: vec![Scalar::I32(x)] }))
                        .chain([ScalarVec { data: vec![Scalar::StopToken(1)] }, ScalarVec { data: vec![Scalar::StopToken(2)] }, ScalarVec { data: vec![Scalar::StopToken(3)] }, ScalarVec { data: vec![Scalar::End] }])
                        .collect()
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

                (data.clone(), data)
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
                let data = if idx == 7 {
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

                (data.clone(), data)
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
                let data = if idx == 7 {
                    let mut vec = vec![];
                    for i in 0..10 {
                        vec.push(ScalarVec { data: vec![Scalar::I32(i)] });
                    }
                    vec.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                    for i in 10..20 {
                        vec.push(ScalarVec { data: vec![Scalar::I32(i)] });
                    }
                    vec.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                    vec.push(ScalarVec { data: vec![Scalar::StopToken(2)] });
                    for i in 20..30 {
                        vec.push(ScalarVec { data: vec![Scalar::I32(i)] });
                    }
                    vec.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                    for i in 30..40 {
                        vec.push(ScalarVec { data: vec![Scalar::I32(i)] });
                    }
                    vec.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                    vec.push(ScalarVec { data: vec![Scalar::StopToken(2)] });
                    vec.push(ScalarVec { data: vec![Scalar::StopToken(3)] });
                    vec.push(ScalarVec { data: vec![Scalar::End] });
                    vec
                } else {
                    vec![ScalarVec { data: vec![Scalar::End] }]
                };
                (data.clone(), data)
            }
        );
    }

    #[test]
    fn permute_4x4_weird_shape() {
        build_vpmu_grid_test(4,
            |idx, vpmu| {
                vpmu.total_num_read_channels = 32;
                vpmu.rt_config = VPMURtConfig { stop_token: 4 };
                if idx == 7 {
                    vpmu.permute = vec![2, 3, 1, 0];
                }
            },
            |idx| {
                let mut data = vec![];
                if idx == 7 {
                    for i in 0..32 {
                        data.push(ScalarVec { data: vec![Scalar::I32(100 + i)] });
                        let a = i % 2;
                        let b = (i / 2) % 2;
                        let d = (i / 4) % 4;
                        let c = (i / 16) % 2;
                        if a == 1 {
                            data.push(ScalarVec { data: vec![Scalar::StopToken(1)] });
                        }
                        if b == 1 && a == 1 {
                            data.push(ScalarVec { data: vec![Scalar::StopToken(2)] });
                        }
                        if d == 3 && b == 1 && a == 1 {
                            data.push(ScalarVec { data: vec![Scalar::StopToken(3)] });
                        }
                        if c == 1 && d == 3 && b == 1 && a == 1 {
                            data.push(ScalarVec { data: vec![Scalar::StopToken(4)] });
                        }
                    }
                }
                data.push(ScalarVec { data: vec![Scalar::End] });
                (data.clone(), data)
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

    // Additional permute/transpose tests could go here using the same pattern...
}
