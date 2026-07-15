#[cfg(test)]
mod test {
    use dam::{channel::ChannelID, simulation::ProgramBuilder, utility_contexts::CheckerContext};

    use crate::{generator_with_instruction, hwsim::{graph::{function::{BaseOp, Operation, TypelessFunction, ValueType}, nodes::Scan}, passes::run_all_passes, scalar::Scalar, types::{ChannelMessage, Data, Tile}}, run_sim};

    /* This test checks whether the scan can be configured as an exclusive and an inclusive scan.
     * The exclusive scan should emit the initial value upon reset, and should not emit the last element. 
     * The inclusive scan should emit the   input value upon reset, and should     emit the last element.
     */

    macro_rules! scan_test {
        (
            $test_name:ident,
            $init_tile:expr,
            $expected_output:expr
        ) => {
            #[test]
            fn $test_name() {
                let tile_size = 2;

                // Program specification 
                let input = ChannelID::new();
                let output = ChannelID::new();

                let scan_function = TypelessFunction {
                    operations: vec![
                        (Operation::Identity(BaseOp::Variable(1, ValueType::Int)), vec![0])
                    ],
                    n_inputs: 2,
                    n_outputs: 1,
                };

                let scan = Scan::new(
                    input, output, scan_function, $init_tile.clone(), 1
                );

                // Run test 
                let pgm = ProgramBuilder::default();
                
                let (mut pgm, mut input_appendices, mut input_channels, mut output_channels) = 
                    run_all_passes(vec![Box::new(scan)], pgm, tile_size, 1, None);

                // Input Stimulus and golden output
                let input_data = vec![
                    ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(1); tile_size]; tile_size])), 0),
                    ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(3); tile_size]; tile_size])), 1),
                ];
                let appendix = input_appendices.remove(&input).unwrap();
                generator_with_instruction!(pgm, appendix, input_data, input_channels);

                let golden_data = $expected_output;

                pgm.add_child(CheckerContext::new(
                    || golden_data.into_iter(), 
                    output_channels.remove(&output).unwrap(),
                ));

                run_sim!(pgm);
            }
        };
    }

    scan_test!(
        scan_exclusive_has_delay_test,
        Some(Tile::new(vec![vec![Scalar::I32(2); 2]; 2])),
        vec![
            ChannelMessage::Instruction((0, 0)),
            ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(2); 2]; 2])), 0),
            ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(1); 2]; 2])), 1),
            ChannelMessage::End,
            ChannelMessage::StopSim,
        ]
    );

    scan_test!(
        scan_inclusive_has_no_delay_test,
        None,
        vec![
            ChannelMessage::Instruction((0, 0)),
            ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(1); 2]; 2])), 0),
            ChannelMessage::Data(Data::Tile(Tile::new(vec![vec![Scalar::I32(3); 2]; 2])), 1),
            ChannelMessage::End,
            ChannelMessage::StopSim,
        ]
    );
}