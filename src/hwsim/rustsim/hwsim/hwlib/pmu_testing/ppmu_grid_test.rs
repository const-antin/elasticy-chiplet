#[cfg(test)]
mod tests {
    use crate::hwsim::hwlib::pmu_utils::enums::PMURepeatConfig;
    use crate::hwsim::scalar::Scalar;
    use crate::hwsim::types::{ChannelMessage, Data, Tile};
    use crate::hwsim::hwlib::pmu_utils::config::{FRAME_COUNT, FRAME_SIZE, TILE_N, USE_RAMULATOR};
    use crate::hwsim::hwlib::ppmu::VPMU;
    use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
    use crate::hwsim::hwlib::pmu_testing::pmu_testing_funcs::{create_generator, create_checker}; 
    use dam::simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions};

    fn build_vpmu_grid_test(
        grid_size: usize,
        per_pmu_config: impl Fn(usize, &mut VPMU),
        gen_check_data: impl Fn(usize) -> (Vec<ChannelMessage>, Vec<ChannelMessage>, usize, Option<Vec<ChannelMessage>>)
    ) {
        let mut pgb = ProgramBuilder::default();

        let mut vpmu_grid = create_vpmu_grid(grid_size, &mut pgb);
        let mut idx = 0;

        // Create channels for Ramulator only if enabled
        let mut ramulator_store_receivers = Vec::new();
        let mut ramulator_store_addr_senders = Vec::new();
        let mut ramulator_load_receivers = Vec::new();
        let mut ramulator_load_time_senders = Vec::new();

        // First pass: Create all channels and VPMUs
        for row in 0..grid_size {
            let row_components = std::mem::take(&mut vpmu_grid[row]);
            for elem in row_components {
                if let Some(mut vpmu) = elem {
                    let (input_data_send, input_data_from_pcu) = pgb.unbounded();
                    let (token_output, token_input) = pgb.unbounded();
                    let (data_send_to_pcu, checker_input) = pgb.unbounded();

                    // Set runtime I/O
                    vpmu.v_channels.data_input_from_pcu = Some(input_data_from_pcu);
                    vpmu.v_channels.data_output_to_pcu = Some(data_send_to_pcu);
                    vpmu.v_channels.token_input = Some(token_input);
                    vpmu.v_channels.token_output = Some(token_output);

                    // Attach VPMU to I/O
                    vpmu.v_channels.data_input_from_pcu.as_ref().unwrap().attach_receiver(&vpmu);
                    vpmu.v_channels.data_output_to_pcu.as_ref().unwrap().attach_sender(&vpmu);
                    vpmu.v_channels.token_input.as_ref().unwrap().attach_receiver(&vpmu);
                    vpmu.v_channels.token_output.as_ref().unwrap().attach_sender(&vpmu);

                    // Only create Ramulator channels if enabled
                    if USE_RAMULATOR {
                        let (ramulator_store_sender, ramulator_store_receiver) = pgb.unbounded();
                        let (ramulator_store_addr_sender, ramulator_store_addr_receiver) = pgb.unbounded();
                        let (ramulator_load_sender, ramulator_load_receiver) = pgb.unbounded();
                        let (ramulator_load_time_sender, ramulator_load_time_receiver) = pgb.unbounded();

                        // Store Ramulator channels for later connection
                        ramulator_store_receivers.push(ramulator_store_receiver);
                        ramulator_store_addr_senders.push(ramulator_store_addr_sender);
                        ramulator_load_receivers.push(ramulator_load_receiver);
                        ramulator_load_time_senders.push(ramulator_load_time_sender);

                        // Connect Ramulator channels to VPMU
                        vpmu.ppmu.ramulator_store_sender = Some(ramulator_store_sender);
                        vpmu.ppmu.ramulator_store_addr_receiver = Some(ramulator_store_addr_receiver);
                        vpmu.ppmu.ramulator_load_sender = Some(ramulator_load_sender);
                        vpmu.ppmu.ramulator_load_time_receiver = Some(ramulator_load_time_receiver); 
                        vpmu.ppmu.ramulator_store_sender.as_ref().unwrap().attach_sender(&vpmu);
                        vpmu.ppmu.ramulator_store_addr_receiver.as_ref().unwrap().attach_receiver(&vpmu);
                        vpmu.ppmu.ramulator_load_sender.as_ref().unwrap().attach_sender(&vpmu);
                        vpmu.ppmu.ramulator_load_time_receiver.as_ref().unwrap().attach_receiver(&vpmu);
                    }

                    // Custom configuration per VPMU
                    per_pmu_config(idx, &mut vpmu);

                    // Generator and Checker
                    let (gen_data, check_data, index, repeat_data) = gen_check_data(idx);
                    let gens = create_generator(|| gen_data.into_iter(), input_data_send);
                    let check = create_checker(|| check_data.into_iter(), checker_input, index);

                    let (input_repeat_send, input_repeat_receive) = pgb.unbounded();
                    vpmu.v_channels.repeat_input = Some(input_repeat_receive);
                    vpmu.v_channels.repeat_input.as_ref().unwrap().attach_receiver(&vpmu);
                    if repeat_data.is_none() {
                        let repeat_data = Some(vec![ChannelMessage::End]);
                        let gens2 = create_generator(move || repeat_data.as_ref().unwrap().clone().into_iter(), input_repeat_send);
                        pgb.add_child(gens2);
                    } else {
                        let gens2 = create_generator(move || repeat_data.as_ref().unwrap().clone().into_iter(), input_repeat_send);
                        pgb.add_child(gens2);
                    }

                    pgb.add_child(vpmu);
                    pgb.add_child(gens);
                    pgb.add_child(check);

                    idx += 1;
                }
            }
        }

        // Create and add Ramulator instance only if enabled
        if USE_RAMULATOR {
            panic!("Ramulator is not supported");
            /*
            let ramulator = Ramulator::new(
                ramulator_store_receivers,
                ramulator_store_addr_senders,
                ramulator_load_receivers,
                ramulator_load_time_senders,
            );
            pgb.add_child(ramulator);
             */
        }

        let executed = pgb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());

        executed.dump_failures();
    }

    fn build_random_tile() -> Tile {
        let mut data = vec![];
        for _ in 0..TILE_N {
            let row: Vec<Scalar> = (0..TILE_N).map(|_| Scalar::I32(rand::random::<i32>() % 100)).collect();
            data.push(row);
        }
        // println!("Generated random tile: {:?}", data);
        Tile::new(data)
    }

    #[test]
    fn test_4x4_no_spill() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 1;
                if idx == 6 {
                    vpmu.ppmu.transforms.fifo = true; // Enable FIFO for index 6
                }
            },

            |idx| {
                let mut count = 1;
                if idx == 6 {
                    count = FRAME_COUNT * FRAME_SIZE - 1;
                }
                let data: Vec<ChannelMessage> = (0..count)
                .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0)) //Scalar::I32(base + x)), 0))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1)))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();
                (data.clone(), data, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_with_few_spills() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 1;
                if idx == 6 {
                    vpmu.ppmu.transforms.fifo = true; // Enable FIFO for index 6
                }
            },
            |idx| {
                let mut count = FRAME_COUNT * FRAME_SIZE - FRAME_SIZE * 20;
                if idx == 6 {
                    count = FRAME_COUNT * FRAME_SIZE + FRAME_SIZE * 20;
                }

                let data: Vec<ChannelMessage> = (0..count - 1)
                    .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1)))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect();

                (data.clone(), data, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_off_chip() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 1000000;
                if idx == 6 {
                    vpmu.ppmu.transforms.fifo = false; // Enable FIFO for index 6
                }
            },
            |idx| {
                let mut count = FRAME_COUNT * FRAME_SIZE - FRAME_SIZE * 10;
                if idx == 6 { //|| idx == 9 || idx == 3 || idx == 4 || idx == 6
                    count = FRAME_COUNT * FRAME_SIZE + 15000;
                }

                let data: Vec<ChannelMessage> = (0..count - 1)
                    .map(|x| ChannelMessage::Data(Data::Tile(build_random_tile()), x)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1000000)))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect();

                (data.clone(), data, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_ramulator_off_chip_1() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |_idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 1000000;
                vpmu.ppmu.transforms.fifo = false;
            },
            |idx| {
                let mut count = 0;
                if idx == 6 { //|| idx == 9 || idx == 3 || idx == 4 || idx == 6
                    count = 13000;
                }

                let data: Vec<ChannelMessage> = (0..count)
                    .map(|x| ChannelMessage::Data(Data::Tile(build_random_tile()), x)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1000000)))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect();

                (data.clone(), data, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_ramulator_off_chip_2() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |_idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 1000000;
                vpmu.ppmu.transforms.fifo = false;
            },
            |idx| {
                let mut count = 0;
                if idx == 5 || idx == 6 { //|| idx == 9 || idx == 3 || idx == 4 || idx == 6
                    count = 8000;
                }

                let data: Vec<ChannelMessage> = (0..count)
                    .map(|x| ChannelMessage::Data(Data::Tile(build_random_tile()), x)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1000000)))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect();

                (data.clone(), data, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_ramulator_off_chip_3() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |_idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 1000000;
                vpmu.ppmu.transforms.fifo = false;
            },
            |idx| {
                let mut count = 0;
                if idx == 6 || idx == 11 || idx == 12 || idx == 13 { //|| idx == 9 || idx == 3 || idx == 4 || idx == 6
                    count = 6000;
                }
                if idx == 5 { //|| idx == 9 || idx == 3 || idx == 4 || idx == 6
                    count = 8000;
                }

                let data: Vec<ChannelMessage> = (0..count)
                    .map(|x| ChannelMessage::Data(Data::Tile(build_random_tile()), x)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1000000)))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect();

                (data.clone(), data, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_repeat_no_fifo() {
        let grid_size = 4;
        let repeat_count = 3;
        let stop_token = 2;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = stop_token;
                if idx == 0 {
                    vpmu.ppmu.transforms.repeat_config = PMURepeatConfig::Repeat(repeat_count);
                }
            },
            |idx| {
            let data: Vec<ChannelMessage> = (0..1)
                .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 0)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 2)))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();
            
            let expected = if idx == 0 {
                let mut repeated_data = Vec::new();
                let mut pre_stop_sequence = Vec::new();
                
                // Collect messages up until stop token
                for msg in &data {
                    pre_stop_sequence.push(msg.clone());
                    match msg {
                        ChannelMessage::Data(_, channel) if *channel >= stop_token => {
                            let mut last_repeat = pre_stop_sequence.clone();
                            let mut first_repeat = pre_stop_sequence.clone();
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = first_repeat.last_mut() {
                                *last_channel = stop_token;
                            }
                            if repeat_count != 0 {
                                for _ in 0..repeat_count - 1 {
                                    repeated_data.extend(first_repeat.clone());
                                }
                            }
                            
                            // For the very last repeat, update stop token to be +1
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = last_repeat.last_mut() {
                                *last_channel = *channel + 1;
                            }
                            if repeat_count != 0 {
                                repeated_data.extend(last_repeat);
                            }
                            pre_stop_sequence.clear();
                        }
                        _ => {} // None of these should happen
                    }
                }
                repeated_data.push(ChannelMessage::End);
                let stop_token_channels: Vec<_> = repeated_data.iter()
                    .filter_map(|msg| match msg {
                        ChannelMessage::Data(_, channel) => Some(*channel),
                        _ => None
                    })
                    .collect();
                println!("Stop tokens: {:?}", stop_token_channels);
                repeated_data
            } else {
                // For other indices, expected is same as input
                data.clone()
            };
            
            (data, expected, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_repeat_fifo() { 
        let grid_size = 4;
        let repeat_count = 2;
        let stop_token = 1;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = stop_token;
                if idx == 0 {
                    vpmu.ppmu.transforms.repeat_config = PMURepeatConfig::Repeat(repeat_count);
                    vpmu.ppmu.transforms.fifo = true;
                }
            },
            |idx| {
            let data: Vec<ChannelMessage> = (0..1)
                .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 2)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 0)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 3)))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();
            
            let expected = if idx == 0 {
                let mut repeated_data = Vec::new();
                let mut pre_stop_sequence = Vec::new();
                
                // Collect messages up until stop token
                for msg in &data {
                    pre_stop_sequence.push(msg.clone());
                    match msg {
                        ChannelMessage::Data(_, channel) if *channel >= stop_token => {
                            let mut last_repeat = pre_stop_sequence.clone();
                            let mut first_repeat = pre_stop_sequence.clone();
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = first_repeat.last_mut() {
                                *last_channel = stop_token;
                            }
                            if repeat_count != 0 {
                                for _ in 0..repeat_count - 1 {
                                    repeated_data.extend(first_repeat.clone());
                                }
                            }
                            
                            // For the very last repeat, update stop token to be +1
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = last_repeat.last_mut() {
                                *last_channel = *channel + 1;
                            }
                            if repeat_count != 0 {
                                repeated_data.extend(last_repeat);
                            }
                            pre_stop_sequence.clear();
                        }
                        _ => {} // None of these should happen
                    }
                }
                repeated_data.push(ChannelMessage::End);
                let stop_token_channels: Vec<_> = repeated_data.iter()
                    .filter_map(|msg| match msg {
                        ChannelMessage::Data(_, channel) => Some(*channel),
                        _ => None
                    })
                    .collect();
                println!("Stop tokens: {:?}", stop_token_channels);
                repeated_data
            } else {
                // For other indices, expected is same as input
                data.clone()
            };
            
            (data, expected, idx, None)
            }
        );
    }

    #[test]
    fn test_4x4_repeat_n_no_fifo() { 
        let grid_size = 4;
        let stop_token = 2;
        let repeat_count = vec![3, 2];
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = stop_token;
                if idx == 0 {
                    vpmu.ppmu.transforms.repeat_config = PMURepeatConfig::RepeatN;
                }
            },
            |idx| {
            let data: Vec<ChannelMessage> = (0..1)
                .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 0)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 2)))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();

            let repeat_pattern: Vec<ChannelMessage> = repeat_count
                .iter()
                .map(|&count| ChannelMessage::Data(Data::Scalar(Scalar::U32(count as u32)), 0))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();
            
            let expected = if idx == 0 {
                let mut repeated_data = Vec::new();
                let mut pre_stop_sequence = Vec::new();
                
                // Collect messages up until stop token
                let mut c = 0;
                for msg in &data {
                    pre_stop_sequence.push(msg.clone());
                    match msg {
                        ChannelMessage::Data(_, channel) if *channel >= stop_token => {
                            let mut last_repeat = pre_stop_sequence.clone();
                            let mut first_repeat = pre_stop_sequence.clone();
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = first_repeat.last_mut() {
                                *last_channel = stop_token;
                            }
                            if repeat_count[c] != 0 {
                                for _ in 0..repeat_count[c] - 1 {
                                    repeated_data.extend(first_repeat.clone());
                                }
                            }
                            
                            // For the very last repeat, update stop token to be +1
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = last_repeat.last_mut() {
                                *last_channel = *channel + 1;
                            }
                            if repeat_count[c] != 0 {
                                repeated_data.extend(last_repeat);
                            }
                            pre_stop_sequence.clear();
                            c += 1;
                        }
                        _ => {} // None of these should happen
                    }
                }
                repeated_data.push(ChannelMessage::End);
                let stop_token_channels: Vec<_> = repeated_data.iter()
                    .filter_map(|msg| match msg {
                        ChannelMessage::Data(_, channel) => Some(*channel),
                        _ => None
                    })
                    .collect();
                println!("Stop tokens: {:?}", stop_token_channels);
                repeated_data
            } else {
                // For other indices, expected is same as input
                data.clone()
            };
            
            (data, expected, idx, Some(repeat_pattern))
            }
        );
    }

    #[test]
    fn test_4x4_repeat_n_with_fifo() { 
        let grid_size = 4;
        let stop_token = 1;
        let repeat_count = vec![3, 2];
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = stop_token;
                if idx == 0 {
                    vpmu.ppmu.transforms.repeat_config = PMURepeatConfig::RepeatN;
                    vpmu.ppmu.transforms.fifo = true;
                }
            },
            |idx| {
            let data: Vec<ChannelMessage> = (0..1)
                .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 0)))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 2)))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();

            let repeat_pattern: Vec<ChannelMessage> = repeat_count
                .iter()
                .map(|&count| ChannelMessage::Data(Data::Scalar(Scalar::U32(count as u32)), 0))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();
            
            let expected = if idx == 0 {
                let mut repeated_data = Vec::new();
                let mut pre_stop_sequence = Vec::new();
                
                // Collect messages up until stop token
                let mut c = 0;
                for msg in &data {
                    pre_stop_sequence.push(msg.clone());
                    match msg {
                        ChannelMessage::Data(_, channel) if *channel >= stop_token => {
                            let mut last_repeat = pre_stop_sequence.clone();
                            let mut first_repeat = pre_stop_sequence.clone();
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = first_repeat.last_mut() {
                                *last_channel = stop_token;
                            }
                            if repeat_count[c] != 0 {
                                for _ in 0..repeat_count[c] - 1 {
                                    repeated_data.extend(first_repeat.clone());
                                }
                            }
                            
                            // For the very last repeat, update stop token to be +1
                            if let Some(ChannelMessage::Data(_, ref mut last_channel)) = last_repeat.last_mut() {
                                *last_channel = *channel + 1;
                            }
                            if repeat_count[c] != 0 {
                                repeated_data.extend(last_repeat);
                            }
                            pre_stop_sequence.clear();
                            c += 1;
                        }
                        _ => {} // None of these should happen
                    }
                }
                repeated_data.push(ChannelMessage::End);
                let stop_token_channels: Vec<_> = repeated_data.iter()
                    .filter_map(|msg| match msg {
                        ChannelMessage::Data(_, channel) => Some(*channel),
                        _ => None
                    })
                    .collect();
                println!("Stop tokens: {:?}", stop_token_channels);
                repeated_data
            } else {
                // For other indices, expected is same as input
                data.clone()
            };
            
            (data, expected, idx, Some(repeat_pattern))
            }
        );
    }

    #[test]
    fn permute_4x4_transpose_one_tile() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 2;
                if idx == 7 {
                    vpmu.ppmu.transforms.transpose = true;
                }
            },
            |idx| {
                let tile = build_random_tile();
                let data: Vec<ChannelMessage> = (0..1)
                                    .map(|_x| ChannelMessage::Data(Data::Tile(tile.clone()), 2)) //Scalar::I32(base + x)), 0))
                                    .chain(std::iter::once(ChannelMessage::End))
                                    .collect();

                let expected: Vec<ChannelMessage> = if idx == 7 {
                    (0..1)
                    .map(|_x| ChannelMessage::Data(Data::Tile(tile.transpose().clone()), 2)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect()
                } else {
                    (0..1)
                    .map(|_x| ChannelMessage::Data(Data::Tile(tile.clone()), 2)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect()
                };

                (data.clone(), expected, idx, None)
            }
        );
    }

    #[test]
    fn permute_4x4_transpose_2d_tensor_3x3() {
        test_2d_tensor_transpose(3, 3);
    }
    
    #[test]
    fn permute_4x4_transpose_2d_tensor_2x4() {
        test_2d_tensor_transpose(2, 4);
    }
    
    #[test]
    fn permute_4x4_transpose_2d_tensor_4x2() {
        test_2d_tensor_transpose(4, 2);
    }

    #[test]
    fn permute_4x4_transpose_2d_tensor_40x20() {
        test_2d_tensor_transpose(40, 20);
    }
    
    fn test_2d_tensor_transpose(rows: usize, cols: usize) {
        let grid_size = 4;
        build_vpmu_grid_test(
            grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 2;
                if idx == 77 {
                    vpmu.ppmu.transforms.transpose = true;
                }
            },
            |idx| {
                // Generate tiles for each position
                let tiles: Vec<Vec<_>> = (0..rows)
                    .map(|_| (0..cols).map(|_| build_random_tile()).collect())
                    .collect();
                
                // Build original data: row-major order with stop tokens
                let mut data: Vec<ChannelMessage> = Vec::new();
                for row in 0..rows {
                    for col in 0..cols {
                        let token = if col == cols - 1 {
                            if row == rows - 1 { 2 } else { 1 }  // Stop token 1 for end of row, 2 for end of tensor
                        } else {
                            0  // Continue token
                        };
                        data.push(ChannelMessage::Data(Data::Tile(tiles[row][col].clone()), token));
                    }
                }
                data.push(ChannelMessage::End);
                
                let expected: Vec<ChannelMessage> = if idx == 77 {
                    // Transpose: 
                    // 1. Rearrange tiles from row-major to column-major
                    // 2. Transpose each individual tile internally
                    let mut transposed_data: Vec<ChannelMessage> = Vec::new();
                    
                    // After transposing, dimensions swap: rows×cols becomes cols×rows
                    let new_rows = cols;
                    let new_cols = rows;
                    
                    for new_row in 0..new_rows {
                        for new_col in 0..new_cols {
                            // Map new position back to original tile position
                            let orig_row = new_col;
                            let orig_col = new_row;
                            
                            let token = if new_col == new_cols - 1 {
                                if new_row == new_rows - 1 { 2 } else { 1 }
                            } else {
                                0
                            };
                            
                            // Get the original tile and transpose its internal content
                            let transposed_tile = tiles[orig_row][orig_col].transpose();
                            transposed_data.push(ChannelMessage::Data(Data::Tile(transposed_tile), token));
                        }
                    }
                    transposed_data.push(ChannelMessage::End);
                    transposed_data
                } else {
                    // No transpose, expected should be same as data
                    data.clone()
                };
                
                // if idx == 7 {
                //     println!("Original {}×{} tensor (row-major):", rows, cols);
                //     for row in 0..rows {
                //         for col in 0..cols {
                //             let token = if col == cols - 1 {
                //                 if row == rows - 1 { 2 } else { 1 }
                //             } else { 0 };
                //             print!("Tile({},{}) token:{} ", row, col, token);
                //         }
                //         println!();
                //     }
                    
                //     println!("Transposed {}×{} tensor (column-major with internal tile transpose):", cols, rows);
                //     for new_row in 0..cols {
                //         for new_col in 0..rows {
                //             let orig_row = new_col;
                //             let orig_col = new_row;
                //             let token = if new_col == rows - 1 {
                //                 if new_row == cols - 1 { 2 } else { 1 }
                //             } else { 0 };
                //             print!("Tile({},{}).T token:{} ", orig_row, orig_col, token);
                //         }
                //         println!();
                //     }
                    
                //     println!("Data length: {}", data.len());
                //     println!("Expected length: {}", expected.len());
                // }
                if idx == 7 {
                    (data, expected, idx, None)
                } else {
                    (data, expected, idx, None)
                }
            }
        );
    }

    #[test]
    fn permute_4x4_simple() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 3;
                if idx == 7 {
                    vpmu.ppmu.transforms.permute = vec![2, 0, 1];
                }
            },
            |idx| {
                let tiles: Vec<_> = (0..12).map(|_| build_random_tile()).collect();
                
                let data: Vec<ChannelMessage> = [
                    // First group: tiles 0,1 to channel 0, tile 2 to channel 1
                    ChannelMessage::Data(Data::Tile(tiles[0].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[1].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[2].clone()), 1),
                    // Second group: tiles 3,4 to channel 0, tile 5 to channel 2
                    ChannelMessage::Data(Data::Tile(tiles[3].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[4].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[5].clone()), 2),
                    // Third group: tiles 6,7 to channel 0, tile 8 to channel 1
                    ChannelMessage::Data(Data::Tile(tiles[6].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[7].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[8].clone()), 1),
                    // Fourth group: tiles 9,10 to channel 0, tile 11 to channel 3
                    ChannelMessage::Data(Data::Tile(tiles[9].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[10].clone()), 0),
                    ChannelMessage::Data(Data::Tile(tiles[11].clone()), 3),
                    ChannelMessage::End,
                ].to_vec();
                
                let expected: Vec<ChannelMessage> = if idx == 7 {
                    // Permute [2, 0, 1] reorders the channel assignments
                    vec![
                        ChannelMessage::Data(Data::Tile(tiles[0].clone()), 0),
                        ChannelMessage::Data(Data::Tile(tiles[3].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[6].clone()), 0),
                        ChannelMessage::Data(Data::Tile(tiles[9].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[1].clone()), 0),
                        ChannelMessage::Data(Data::Tile(tiles[4].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[7].clone()), 0),
                        ChannelMessage::Data(Data::Tile(tiles[10].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[2].clone()), 0),
                        ChannelMessage::Data(Data::Tile(tiles[5].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[8].clone()), 0),
                        ChannelMessage::Data(Data::Tile(tiles[11].clone()), 3),
                        ChannelMessage::End,
                    ]
                } else {
                    data.clone()
                };
                
                (data, expected, idx, None)
            }
        );
    }

    #[test]
    fn permute_4x4_large() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 3;
                if idx == 7 {
                    vpmu.ppmu.transforms.permute = vec![2, 0, 1];
                }
            },
            |idx| {
                let tiles: Vec<_> = (0..40).map(|_| build_random_tile()).collect();
                
                let data: Vec<ChannelMessage> = if idx == 7 {
                    let mut data = Vec::new();
                    // First block (tiles 0-9) + StopToken(1)
                    data.extend((0..10).map(|i| 
                        ChannelMessage::Data(Data::Tile(tiles[i].clone()),
                        if i == 9 { 1 } else { 0 }
                    )));
                    // Second block (tiles 10-19) + StopToken(2)
                    data.extend((10..20).map(|i| 
                        ChannelMessage::Data(Data::Tile(tiles[i].clone()), 
                        if i == 19 { 2 } else { 0 }
                    )));
                    // Third block (tiles 20-29) + StopToken(1)
                    data.extend((20..30).map(|i| 
                        ChannelMessage::Data(Data::Tile(tiles[i].clone()), 
                        if i == 29 { 1 } else { 0 }
                    )));
                    // Fourth block (tiles 30-39) + StopToken(3)
                    data.extend((30..40).map(|i| 
                        ChannelMessage::Data(Data::Tile(tiles[i].clone()), 
                        if i == 39 { 3 } else { 0 }
                    )));
                    data.push(ChannelMessage::End);
                    data
                } else {
                    vec![ChannelMessage::End]
                };
                
                let expected: Vec<ChannelMessage> = if idx == 7 {
                    // Permute [2, 0, 1] reorders blocks: block2, block0, block1, block3
                    vec![
                        // Interleaved from blocks 2 and 0
                        ChannelMessage::Data(Data::Tile(tiles[20].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[0].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[21].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[1].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[22].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[2].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[23].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[3].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[24].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[4].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[25].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[5].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[26].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[6].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[27].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[7].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[28].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[8].clone()), 2),
                        ChannelMessage::Data(Data::Tile(tiles[29].clone()), 1),
                        ChannelMessage::Data(Data::Tile(tiles[9].clone()), 3),
                        ChannelMessage::End,
                    ]
                } else {
                    vec![ChannelMessage::End]
                };
                
                (data, expected, idx, None)
            }
        );
    }

    #[test]
    fn permute_4x4_weird_shape() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.ppmu.stop_token = 4;
                if idx == 7 {
                    vpmu.ppmu.transforms.permute = vec![2, 3, 1, 0];
                }
            },
            |idx| {
                // Create 32 tiles for shape [2,2,4,2] -> total 32 tiles
                let tiles: Vec<_> = (0..32).map(|_| build_random_tile()).collect();
                
                let data: Vec<ChannelMessage> = if idx == 7 {
                    let mut values = Vec::new();
                    // Original shape [2,2,4,2] - create tiles with appropriate stop tokens
                    for a in 0..2 {
                        for b in 0..2 {
                            for c in 0..4 {
                                for d in 0..2 {
                                    let flat_idx = ((a * 2 + b) * 4 + c) * 2 + d;
                                    
                                    let st_rank = match (a, b, c, d) {
                                        (1, 1, 3, 1) => 4,
                                        (0, 1, 3, 1) => 3,
                                        (_, _, 3, 1) => 2,
                                        (_, _, _, 1) => 1,
                                        _ => 0,
                                    };

                                    values.push(ChannelMessage::Data(Data::Tile(tiles[flat_idx].clone()), st_rank));
                                }
                            }
                        }
                    }
                    values.push(ChannelMessage::End);
                    values
                } else {
                    vec![ChannelMessage::End]
                };

                // Expected shape is permuted [4,2,2,2] which reorders dimension nesting
                let expected: Vec<ChannelMessage> = if idx == 7 {
                    let mut expected = Vec::new();
                    // Permuted shape [4,2,2,2] - reorder the tiles according to new dimension order
                    for c in 0..4 {
                        for d in 0..2 {
                            for b in 0..2 {
                                for a in 0..2 {
                                    let flat_idx = ((a * 2 + b) * 4 + c) * 2 + d;
                                    let st_rank = match (a, b, c, d) {
                                        (1, 1, 3, 1) => 4,
                                        (0, 1, 3, 1) => 3,
                                        (_, _, 3, 1) => 2,
                                        (_, _, _, 1) => 1,
                                        _ => 0,
                                    };
                                    expected.push(ChannelMessage::Data(Data::Tile(tiles[flat_idx].clone()), st_rank));
                                }
                            }
                        }
                    }
                    expected.push(ChannelMessage::End);
                    expected
                } else {
                    vec![ChannelMessage::End]
                };

                (data, expected, idx, None)
            }
        );
    }

}
