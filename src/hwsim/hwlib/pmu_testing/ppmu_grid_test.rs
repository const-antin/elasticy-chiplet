// vpmu_grid_tests.rs

#[cfg(test)]
mod tests {
    

    // use crate::hwsim::hwlib::pcu::{new_pcu, HwConfig, RtConfig};
    // use crate::hwsim::hwlib::stage::{StageHwConfig, StageHwOp, StageRtConfig, StageRtOp};
    // use crate::hwsim::proto::lib::tensor_to_step;
    use crate::hwsim::scalar::Scalar;
    use crate::hwsim::types::{ChannelMessage, Data, Tile};
    use crate::hwsim::hwlib::pmu_utils::config::{FRAME_COUNT, FRAME_SIZE, MEMORY_SIZE, TILE_N};
    use crate::hwsim::hwlib::ppmu::{VPMU, VPMURtConfig};
    use crate::hwsim::hwlib::allocate_vpmus::create_vpmu_grid;
    use crate::hwsim::hwlib::pmu_testing::pmu_testing_funcs::{create_generator, create_checker}; 
    
    use dam::simulation::{ProgramBuilder, InitializationOptionsBuilder, RunOptions};
    use dam::utility_contexts::{ConsumerContext, GeneratorContext, PrinterContext};
    use ndarray::{IntoDimension, IxDynImpl};

    fn default_rt_config(stop_token: usize) -> VPMURtConfig {
        VPMURtConfig { stop_token }
    }

    fn build_vpmu_grid_test(
        grid_size: usize,
        per_pmu_config: impl Fn(usize, &mut VPMU),
        gen_check_data: impl Fn(usize) -> (Vec<ChannelMessage>, Vec<ChannelMessage>)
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
            |_idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.rt_config = default_rt_config(1);
            },
            |_idx| {
                let data: Vec<ChannelMessage> = (0..FRAME_COUNT - 1)
                .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0)) //Scalar::I32(base + x)), 0))
                .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1)))
                .chain(std::iter::once(ChannelMessage::End))
                .collect();
                (data.clone(), data)
            }
        );
    }

    #[test]
    fn test_4x4_with_few_spills() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |_idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.rt_config = default_rt_config(1);
            },
            |idx| {
                let mut count = FRAME_COUNT * FRAME_SIZE - FRAME_SIZE;
                if idx == 6 || idx == 9 || idx == 15 {
                    count = FRAME_COUNT * FRAME_SIZE + 1;
                }

                let data: Vec<ChannelMessage> = (0..count - 1)
                    .map(|_x| ChannelMessage::Data(Data::Tile(build_random_tile()), 0)) //Scalar::I32(base + x)), 0))
                    .chain(std::iter::once(ChannelMessage::Data(Data::Tile(build_random_tile()), 1)))
                    .chain(std::iter::once(ChannelMessage::End))
                    .collect();

                (data.clone(), data)
            }
        );
    }

    #[test]
    fn permute_4x4_transpose_one_tile() {
        let grid_size = 4;
        build_vpmu_grid_test(grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.rt_config = VPMURtConfig { stop_token: 2 };
                if idx == 7 {
                    vpmu.transpose = true;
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

                // if idx == 7 {
                //     println!("Data: {:?}", data);
                //     println!("Expected: {:?}", expected);
                // }

                (data.clone(), expected)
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
    
    fn test_2d_tensor_transpose(rows: usize, cols: usize) {
        let grid_size = 4;
        build_vpmu_grid_test(
            grid_size,
            |idx, vpmu| {
                vpmu.total_num_read_channels = grid_size * grid_size;
                vpmu.rt_config = VPMURtConfig { stop_token: 2 };
                if idx == 7 {
                    vpmu.transpose = true;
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
                
                let expected: Vec<ChannelMessage> = if idx == 7 {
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
                
                if idx == 7 {
                    println!("Original {}×{} tensor (row-major):", rows, cols);
                    for row in 0..rows {
                        for col in 0..cols {
                            let token = if col == cols - 1 {
                                if row == rows - 1 { 2 } else { 1 }
                            } else { 0 };
                            print!("Tile({},{}) token:{} ", row, col, token);
                        }
                        println!();
                    }
                    
                    println!("Transposed {}×{} tensor (column-major with internal tile transpose):", cols, rows);
                    for new_row in 0..cols {
                        for new_col in 0..rows {
                            let orig_row = new_col;
                            let orig_col = new_row;
                            let token = if new_col == rows - 1 {
                                if new_row == cols - 1 { 2 } else { 1 }
                            } else { 0 };
                            print!("Tile({},{}).T token:{} ", orig_row, orig_col, token);
                        }
                        println!();
                    }
                    
                    println!("Data length: {}", data.len());
                    println!("Expected length: {}", expected.len());
                }
                if idx == 7 {
                    (data, expected)
                } else {
                    (data, expected)
                }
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
                let data: Vec<ChannelMessage> = 
                    (1..3).map(|x| ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 0))
                    .chain([ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(3)]])), 1)])

                    .chain((4..6).map(|x| ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 0)))
                    .chain([ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(6)]])), 2)])

                    .chain((7..9).map(|x| ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 0)))
                    .chain([ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(9)]])), 1)])

                    .chain((10..12).map(|x| ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 0)))
                    .chain([ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(12)]])), 3)])

                    .collect();

                let expected: Vec<ChannelMessage> = if idx == 7 {
                    vec![
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(1))), 0),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(4))), 1),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(7))), 0),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(10))), 2),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(2))), 0),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(5))), 1),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(8))), 0),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(11))), 2),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(3))), 0),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(6))), 1),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(9))), 0),
                        ChannelMessage::Data(Data::Tile(Tile::from_scalar(Scalar::I32(12))), 3),
                        ChannelMessage::End,
                    ]
                } else {
                    (1..4).map(|x| ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 1))
                        .chain((4..6).map(|x| ChannelMessage::Data(Data::from_scalar(Scalar::I32(x)), 0)))
                        .chain([ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(6)]])), 2)])
                        .chain((7..9).map(|x| ChannelMessage::Data(Data::from_scalar(Scalar::I32(x)), 0)))
                        .chain([ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(9)]])), 1)])
                        .chain((10..12).map(|x| ChannelMessage::Data(Data::from_scalar(Scalar::I32(x)), 0)))
                        .chain([ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(12)]])), 3)])
                        .chain(std::iter::once(ChannelMessage::End))
                        .collect()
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
                    data.extend((00..10).map(|x| 
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])),
                        if x == 9 { 1 } else { 0 } 
                    )));

                    // Add second block (10..20) + StopToken(1), then StopToken(2)
                    data.extend((10..20).map(|x| 
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 
                        if x == 19 { 2 } else { 0 }
                    )));
                    // Add third block (20..30) + StopToken(1)
                    data.extend((20..30).map(|x| 
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 
                        if x == 29 { 1 } else { 0 }
                    )));

                    // Add fourth block (30..40) + StopToken(1), then StopToken(2), StopToken(3)
                    data.extend((30..40).map(|x| 
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(x)]])), 
                        if x == 39 { 3 } else { 0 }
                    )));
                    
                    data.push(ChannelMessage::End);

                    expected = vec![
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(0), Scalar::I32(10)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(20), Scalar::I32(30)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(1), Scalar::I32(11)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(21), Scalar::I32(31)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(2), Scalar::I32(12)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(22), Scalar::I32(32)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(3), Scalar::I32(13)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(23), Scalar::I32(33)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(4), Scalar::I32(14)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(24), Scalar::I32(34)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(5), Scalar::I32(15)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(25), Scalar::I32(35)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(6), Scalar::I32(16)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(26), Scalar::I32(36)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(7), Scalar::I32(17)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(27), Scalar::I32(37)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(8), Scalar::I32(18)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(28), Scalar::I32(38)]])), 2),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(9), Scalar::I32(19)]])), 1),
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(29), Scalar::I32(39)]])), 3),
                        ChannelMessage::End,
                    ];
                } else {
                    data = vec![ChannelMessage::End];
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
                let mut values = vec![];
                if idx == 7 {
                    // Original shape [2,2,4,2] -> total 32 values
                    for a in 0..2 {
                        for b in 0..2 {
                            for c in 0..4 {
                                for d in 0..2 {
                                    let flat_idx = (((a * 2 + b) * 4 + c) * 2 + d) as i32;
                                    
                                    let st_rank = match (a, b, c, d) {
                                        (1, 1, 3, 1) => 4,
                                        (0, 1, 3, 1) => 3,
                                        (_, _, 3, 1) => 2,
                                        (_, _, _, 1) => 1,
                                        _ => 0,
                                    };

                                    values.push(ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(100 + flat_idx)]])), st_rank));
                                }
                            }
                        }
                    }
                    values.push(ChannelMessage::End);
                } else {
                    values.push(ChannelMessage::End);
                }

                // Expected shape is permuted [4,2,2,2] which reorders dimension nesting
                let mut expected = vec![];
                if idx == 7 {
                    for c in 0..4 {
                        for d in 0..2 {
                            for b in 0..2 {
                                for a in 0..2 {
                                    let flat_idx = (((a * 2 + b) * 4 + c) * 2 + d) as i32;
                                    let st_rank = match (a, b, c, d) {
                                        (1, 1, 3, 1) => 4,
                                        (0, 1, 3, 1) => 3,
                                        (_, _, 3, 1) => 2,
                                        (_, _, _, 1) => 1,
                                        _ => 0,
                                    };
                                    expected.push(ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(100 + flat_idx)]])), st_rank));
                                }
                            }
                        }
                    }
                    expected.push(ChannelMessage::End);
                } else {
                    expected.push(ChannelMessage::End);
                }

                (values, expected)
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
                let data: Vec<ChannelMessage> = (0..count-1)
                    .map(|x| ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(base + x as i32)]])), 0))
                    .chain([
                        ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(base + count as i32)]])), 1),
                        ChannelMessage::End
                    ])
                    .collect();
                (data.clone(), data)
            }
        );
    }

    fn array_to_data_with_stop_tokens<S, D>(array: &ndarray::ArrayBase<S, D>) -> Vec<ChannelMessage>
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
                let stop_token = if x == cols - 1 { 
                    if y == rows - 1 { 2 } else { 1 }
                 } else { 0 };
                result.push(ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::FP32(val)]])), stop_token));
            }
        }
        result.push(ChannelMessage::End);
        result
    }

    // #[test]
    // fn test_repeat_static() {
    //     let file_path = format!("res/gpt_2_testsuite/Input_1.npy");

    //     // Open the file
    //     let mut file = std::fs::File::open(file_path.clone()).unwrap_or_else(|e| {
    //         panic!("Failed to open file {} due to {e}", file_path);
    //     });

    //     // Read the data and shape of the `.npy` file
    //     let file_data = npyz::NpyFile::new(&mut file).unwrap();
    //     let shape_vec = file_data
    //         .shape()
    //         .iter()
    //         .map(|x| *x as usize)
    //         .collect::<Vec<usize>>();
    //     let shape: ndarray::Dim<IxDynImpl> = shape_vec.into_dimension();
    //     println!("Shape: {:?}", shape);

    //     let vec_data: Vec<f32> = file_data.into_vec().unwrap();
    //     let array = ndarray::ArcArray::from_shape_vec(shape, vec_data).unwrap();
    //     println!("Array: {:?}", array);
    //     println!("Array shape: {:?}", array.shape());

    //     let data = array_to_data_with_stop_tokens(&array);
        
    //     let mut pgb = ProgramBuilder::default();

    //     let mut vpmu_grid = create_vpmu_grid(20, &mut pgb);

    //     let mut data_in_snd = vec![];
    //     let mut data_out_rcv = vec![];
    //     let mut token_out_rcv = vec![];
    //     let mut token_in_snd = vec![];
    //     let mut idx = 0;

    //     for row in 0..20 {
    //         let row_components = std::mem::take(&mut vpmu_grid[row]);
    //         for elem in row_components {
    //             if let Some(mut vpmu) = elem {
    //                 // Set runtime I/O

    //                 let (data_send_to_pcu, data_input_from_pcu) = pgb.unbounded();
    //                 let (token_output_snd, token_output_rcv) = pgb.unbounded();
    //                 let (token_input_snd, token_input_rcv) = pgb.unbounded();
    //                 let (data_output_to_pcu_snd, data_output_to_pcu_rcv) = pgb.unbounded();

    //                 vpmu.rt_data.data_input_from_pcu = vec![data_input_from_pcu];
    //                 data_in_snd.push(data_send_to_pcu);
    //                 vpmu.rt_data.data_output_to_pcu = vec![data_output_to_pcu_snd];
    //                 data_out_rcv.push(data_output_to_pcu_rcv);
    //                 vpmu.rt_data.token_output = vec![Some(token_output_snd)];
    //                 token_out_rcv.push(token_output_rcv);
    //                 vpmu.rt_data.token_input = vec![token_input_rcv];
    //                 token_in_snd.push(token_input_snd);

    //                 // Attach VPMU to I/O
    //                 vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
    //                 vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(&vpmu));
    //                 vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
    //                 vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(&vpmu));

    //                 // Custom configuration per VPMU
    //                 vpmu.total_num_read_channels = 400;
    //                 vpmu.ppmu.hw_config = default_hw_config();
    //                 vpmu.rt_config = default_rt_config(1);

    //                 vpmu.ppmu.ppmu_id = Some(idx);
    //                 idx += 1;

    //                 // Generator and Checker
    //                 pgb.add_child(vpmu);
    //             }
    //         }
    //     }

    //     for (i, snd) in data_in_snd.into_iter().enumerate() {
    //         if i == 9 {
    //             // Use your real data iterator here, e.g. `data.clone().into_iter()`
    //             let array_clone = array.clone();
    //             pgb.add_child(GeneratorContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), snd));
    //         } else {
    //             // All others get just an End token
    //             pgb.add_child(GeneratorContext::new(
    //                 || std::iter::once(ChannelMessage::End),
    //                 snd,
    //             ));
    //         }
    //     }

    //     let hw_config = HwConfig {
    //         stage_configs: vec![StageHwConfig {
    //             supported_ops: HashSet::from([StageHwOp::REPEAT_STATIC]),
    //         }],
    //         tile_size: 1,
    //         num_register_sets: 1,
    //         num_vector_input_ports: 1,
    //         num_vector_outputs: 1,
    //     };
    //     let rt_config = RtConfig {
    //         stage_configs: vec![StageRtConfig {
    //             op: StageRtOp::REPEAT_STATIC { input: 0, output: 0, count: 1 }
    //         }],
    //         dequeue_from_inputs: HashSet::from([0]),
    //         enqueue_to_outputs: HashSet::from([0]),
    //     };
    //     new_pcu(&mut pgb, vec![token_out_rcv.remove(0)], vec![token_in_snd.remove(0)], hw_config, rt_config, 0);

    //     token_in_snd.into_iter().for_each(|snd| {
    //         pgb.add_child(GeneratorContext::new(|| std::iter::empty(), snd))
    //     });
    //     token_out_rcv.into_iter().for_each(|rcv| {
    //         pgb.add_child(ConsumerContext::new(rcv))
    //     });

    //     data_out_rcv.into_iter().for_each(|rcv| {
    //         pgb.add_child(PrinterContext::new(rcv))
    //     });

    //     let _executed = pgb
    //         .initialize(InitializationOptionsBuilder::default().build().unwrap())
    //         .unwrap()
    //         .run(RunOptions::default());

    // }
    
    //   #[test]
    // fn test_transpose() {
    //     let file_path = format!("res/gpt_2_testsuite/Input_1.npy");

    //     // Open the file
    //     let mut file = std::fs::File::open(file_path.clone()).unwrap_or_else(|e| {
    //         panic!("Failed to open file {} due to {e}", file_path);
    //     });

    //     // Read the data and shape of the `.npy` file
    //     let file_data = npyz::NpyFile::new(&mut file).unwrap();
    //     let shape_vec = file_data
    //         .shape()
    //         .iter()
    //         .map(|x| *x as usize)
    //         .collect::<Vec<usize>>();
    //     let shape: ndarray::Dim<IxDynImpl> = shape_vec.into_dimension();

    //     let vec_data: Vec<f32> = file_data.into_vec().unwrap();
    //     let array = ndarray::ArcArray::from_shape_vec(shape, vec_data).unwrap();
        
    //     let mut pgb = ProgramBuilder::default();

    //     let mut vpmu_grid = create_vpmu_grid(20 &mut pgb);

    //     let mut data_in_snd = vec![];
    //     let mut data_out_rcv = vec![];

    //     let mut idx = 0;

    //     for row in 0..20 {
    //         let row_components = std::mem::take(&mut vpmu_grid[row]);
    //         for elem in row_components {
    //             if let Some(mut vpmu) = elem {
    //                 // Set runtime I/O

    //                 let (data_send_to_pcu, data_input_from_pcu) = pgb.unbounded();
    //                 let (data_output_to_pcu_snd, data_output_to_pcu_rcv) = pgb.unbounded();
    //                 let (token_input_snd, token_input_rcv) = pgb.unbounded();

    //                 vpmu.rt_data.data_input_from_pcu = vec![data_input_from_pcu];
    //                 data_in_snd.push(data_send_to_pcu);
    //                 vpmu.rt_data.data_output_to_pcu = vec![data_output_to_pcu_snd];
    //                 data_out_rcv.push(data_output_to_pcu_rcv);
    //                 vpmu.rt_data.token_output = vec![Some(token_input_snd)];
    //                 vpmu.rt_data.token_input = vec![token_input_rcv];
    //                 vpmu.permute = vec![1, 0];
    //                 vpmu.rt_config.stop_token = 2;

    //                 // Attach VPMU to I/O
    //                 vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
    //                 vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(&vpmu));
    //                 vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
    //                 vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(&vpmu));

    //                 // Custom configuration per VPMU
    //                 vpmu.total_num_read_channels = 400;
    //                 vpmu.ppmu.hw_config = default_hw_config();
    //                 vpmu.rt_config = default_rt_config(1);

    //                 vpmu.ppmu.ppmu_id = Some(idx);
    //                 idx += 1;

    //                 // Generator and Checker
    //                 pgb.add_child(vpmu);
    //             }
    //         }
    //     }

    //     for (i, snd) in data_in_snd.into_iter().enumerate() {
    //         if i == 45 {
    //             // Use your real data iterator here, e.g. `data.clone().into_iter()`
    //             let array_clone = array.clone();
    //             pgb.add_child(GeneratorContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), snd));
    //         } else {
    //             // All others get just an End token
    //             pgb.add_child(GeneratorContext::new(
    //                 || std::iter::once(ScalarVec { data: vec![Scalar::End] }),
    //                 snd,
    //             ));
    //         }
    //     }

    //     for (i, rcv) in data_out_rcv.into_iter().enumerate() {
    //         if i == 45 {
    //             let array_clone = array.clone().reversed_axes();
    //             pgb.add_child(CheckerContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), rcv));
    //         } else {
    //             pgb.add_child(ConsumerContext::new(rcv));
    //         }
    //     }

    //     let _executed = pgb
    //         .initialize(InitializationOptionsBuilder::default().build().unwrap())
    //         .unwrap()
    //         .run(RunOptions::default());

    // }

    // #[test]
    // fn small_test_t() {
    //     // Create a small synthetic 64x32 array instead of loading from file
    //     let rows = 64;
    //     let cols = 32;
    //     let total_elements = rows * cols;
        
    //     // Generate synthetic data - simple sequential values for easy verification
    //     let vec_data: Vec<f32> = (0..total_elements).map(|i| i as f32).collect();
    //     let shape_vec = vec![rows, cols];
    //     let shape: ndarray::Dim<IxDynImpl> = shape_vec.into_dimension();
        
    //     println!("Shape: {:?}", shape);
        
    //     let array = ndarray::ArcArray::from_shape_vec(shape, vec_data).unwrap();
    //     println!("Array shape: {:?}", array.shape());
    //     println!("First few elements: {:?}", &array.as_slice().unwrap()[..10]);
        
    //     let mut pgb = ProgramBuilder::default();

    //     // Use a smaller VPMU grid for the smaller data - 8x8 should be sufficient
    //     let grid_size = 8;
    //     let mut vpmu_grid = create_vpmu_grid(grid_size, &mut pgb);

    //     let mut data_in_snd = vec![];
    //     let mut data_out_rcv = vec![];

    //     let mut idx = 0;

    //     for row in 0..grid_size {
    //         let row_components = std::mem::take(&mut vpmu_grid[row]);
    //         for elem in row_components {
    //             if let Some(mut vpmu) = elem {
    //                 // Set runtime I/O

    //                 let (data_send_to_pcu, data_input_from_pcu) = pgb.unbounded();
    //                 let (data_output_to_pcu_snd, data_output_to_pcu_rcv) = pgb.unbounded();
    //                 let (token_input_snd, token_input_rcv) = pgb.unbounded();

    //                 vpmu.rt_data.data_input_from_pcu = vec![data_input_from_pcu];
    //                 data_in_snd.push(data_send_to_pcu);
    //                 vpmu.rt_data.data_output_to_pcu = vec![data_output_to_pcu_snd];
    //                 data_out_rcv.push(data_output_to_pcu_rcv);
    //                 vpmu.rt_data.token_output = vec![Some(token_input_snd)];
    //                 vpmu.rt_data.token_input = vec![token_input_rcv];
    //                 vpmu.permute = vec![1, 0]; // Transpose operation
    //                 vpmu.rt_config.stop_token = 2;

    //                 // Attach VPMU to I/O
    //                 vpmu.rt_data.data_input_from_pcu.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
    //                 vpmu.rt_data.data_output_to_pcu.iter().for_each(|snd| snd.attach_sender(&vpmu));
    //                 vpmu.rt_data.token_input.iter().for_each(|rcv| rcv.attach_receiver(&vpmu));
    //                 vpmu.rt_data.token_output.iter().filter_map(|s| s.as_ref()).for_each(|s| s.attach_sender(&vpmu));

    //                 // Custom configuration per VPMU - adjusted for smaller data
    //                 vpmu.total_num_read_channels = 64; // Match our data size
    //                 vpmu.ppmu.hw_config = default_hw_config();

    //                 vpmu.ppmu.ppmu_id = Some(idx);
    //                 idx += 1;

    //                 // Generator and Checker
    //                 pgb.add_child(vpmu);
    //             }
    //         }
    //     }

    //     // Feed data to the first VPMU (index 0) instead of 45 since we have fewer VPMUs
    //     for (i, snd) in data_in_snd.into_iter().enumerate() {
    //         if i == 0 {
    //             // Use the synthetic 64x32 data
    //             let array_clone = array.clone();
    //             pgb.add_child(GeneratorContext::new(
    //                 move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), 
    //                 snd
    //             ));
    //         } else {
    //             // All others get just an End token
    //             pgb.add_child(GeneratorContext::new(
    //                 || std::iter::once(ScalarVec { data: vec![Scalar::End] }),
    //                 snd,
    //             ));
    //         }
    //     }

    //     for (i, rcv) in data_out_rcv.into_iter().enumerate() {
    //         if i == 45 {
    //             let array_clone = array.clone().reversed_axes();
    //             pgb.add_child(CheckerContext::new(move || tensor_to_step(array_clone.clone().into_owned().view(), format!("1")), rcv));
    //         } else {
    //             pgb.add_child(ConsumerContext::new(rcv));
    //         }
    //     }

    //     let _executed = pgb
    //         .initialize(InitializationOptionsBuilder::default().build().unwrap())
    //         .unwrap()
    //         .run(RunOptions::default());

    //     println!("Transpose test completed successfully with 64x32 data");
    // }
}
