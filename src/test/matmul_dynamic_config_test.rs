#[cfg(test)]
pub mod test {
    use std::vec;
    use dam::{channel::ChannelID, simulation::ProgramBuilder, utility_contexts::{GeneratorContext, PrinterContext}};
    use crate::hwsim::{graph::{function::{BaseOp, Operation, TypelessFunction, ValueType}, nodes::{Bufferize, Map, Node, Streamify}}, passes::run_all_passes, scalar::Scalar, types::{ChannelMessage, Data}};

    // ax+b, but bufferize and streamify a before sending it.
    #[test]
    fn matmul_dynamic_config_test() {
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


        let i0 = ChannelID::new();
        let i1 = ChannelID::new();
        let i0_prod_i1 = ChannelID::new();
        let i2 = ChannelID::new();
        let i2_buf = ChannelID::new();
        let i2_stream = ChannelID::new();
        let sum = ChannelID::new();

        let n0 = Map::new(
            vec![i0, i1],
            i0_prod_i1,
            TypelessFunction {
                operations: vec![(
                    Operation::Matmul(BaseOp::Variable(0, ValueType::Int), BaseOp::Variable(0, ValueType::Int)), vec![0]
                )],
                n_inputs: 2,
                n_outputs: 1,
            }
        );

        let b = Bufferize::new(
            i2,
            i2_buf,
            1,
        );

        let s = Streamify::new(
            i2_buf,
            i2_stream,
        );

        let n1 = Map::new(
            vec![i0_prod_i1, i2_stream],
            sum,
            TypelessFunction {
                operations: vec![(
                    Operation::Matmul(BaseOp::Variable(0, ValueType::Int), BaseOp::Variable(0, ValueType::Int)), vec![0]
                )],
                n_inputs: 2,
                n_outputs: 1,
            }
        );

        let nodes: Vec<Box<dyn Node>> = vec![Box::new(n0), Box::new(b), Box::new(s), Box::new(n1)];
        let program_builder = ProgramBuilder::default();

        let (mut pgm, mut input_appendices, mut input_channels, mut output_to_channel) = run_all_passes(nodes, program_builder, tile_size, Some("."));

        let i0_appendix = input_appendices.remove(&i0);
        pgm.add_child(GeneratorContext::new(
            ||
            i0_appendix
                .map(|a| ChannelMessage::Instruction(a))
                .into_iter()
                .chain(
                    tile_a.iter().flat_map(|row| row.iter().map(|&val| ChannelMessage::Data(Data::from_scalar(val), 0)))
                ),
            input_channels.remove(0)
        ));

        let i1_appendix = input_appendices.remove(&i1);
        pgm.add_child(GeneratorContext::new(
            ||
            i1_appendix
                .map(|a| ChannelMessage::Instruction(a))
                .into_iter()
                .chain(
                    tile_x.iter().flat_map(|row| row.iter().map(|&val| ChannelMessage::Data(Data::from_scalar(val), 0)))
                ),
                input_channels.remove(0)
        ));

        let i2_appendix = input_appendices.remove(&i2);
        pgm.add_child(GeneratorContext::new(
            ||
            i2_appendix
                .map(|a| ChannelMessage::Instruction(a))
                .into_iter()
                .chain(
                    tile_b.iter().flat_map(|row| row.iter().map(|&val| ChannelMessage::Data(Data::from_scalar(val), 0)))
                ),
                input_channels.remove(0)
        ));

        pgm.add_child(PrinterContext::new(
            output_to_channel.remove(&sum).unwrap()
        ));

        assert_eq!(input_channels.len(), 0);
        assert_eq!(output_to_channel.len(), 0);

        let initialized = pgm.initialize(Default::default()).unwrap();
        let executed = initialized.run(Default::default());
        executed.dump_failures();
    }
}