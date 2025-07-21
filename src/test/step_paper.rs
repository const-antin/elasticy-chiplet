#[cfg(test)]
mod step_paper {
    use dam::{channel::ChannelID, simulation::ProgramBuilder};

    use crate::{hwsim::{graph::{function::{BaseOp, Operation, ValueType}, nodes::{Accum, AddressReader, AddressWriter, Broadcast, Map, Node, Promote}}, passes::{convert_to_static_bluespec_pass::ConvertToStaticBluespecPass, downtiler::Downtiler, to_hardware_and_simulate}, scalar::Scalar}, run_sim};

    #[test]
    fn build_graph() {
        let b = 64;
        let tile_b = 16;
        let dim = 256;
        let inter_dim = 512;
        let tile_inter = 16;
        let hardware_tile_size = 16;

        let offchip_load_0_data = ndarray::Array::from_shape_fn(
            (1, b / tile_b, inter_dim / tile_inter, 1, dim, tile_b),
            |(i, j, k, l, m, n)| {
                Scalar::FP32(i as f32 + j as f32 + k as f32 + l as f32 + m as f32 + n as f32)
            }
        ).into_dyn();
        let offchip_read_0_in = ChannelID::new();
        let offchip_read_0_out = ChannelID::new();
        let offchip_load_0 = AddressReader::new_with_data_and_shape( // this is not a transposed read
            offchip_read_0_in,
            vec![offchip_read_0_out],
            offchip_load_0_data,
            vec![1, b / tile_b, inter_dim / tile_inter, 1, dim, tile_b]
            // vec![16, k, 1, 32, 4, 1]
        );

        let offchip_load_1_data = ndarray::Array::from_shape_fn(
            (1, b / tile_b, inter_dim / tile_inter, 1, dim, tile_inter),
            |(i, j, k, l, m, n)| {
                Scalar::FP32(i as f32 + j as f32 + k as f32 + l as f32 + m as f32 + n as f32)
            }
        ).into_dyn();
        let add_read_1_in = ChannelID::new();
        let add_read_1_out = ChannelID::new();
        let offchip_load_1 = AddressReader::new_with_data_and_shape( // this is a transposed read
            add_read_1_in,
            vec![add_read_1_out],
            offchip_load_1_data,
            // vec![16, k, 1, 32, 4, 1]
            vec![1, b / tile_b, inter_dim / tile_inter, 1, dim, tile_inter]
        );

        let offchip_load_2_data = ndarray::Array::from_shape_fn(
            (1, b / tile_b, inter_dim / tile_inter, 1, dim, tile_inter),
            |(i, j, k, l, m, n)| {
                Scalar::FP32(i as f32 + j as f32 + k as f32 + l as f32 + m as f32 + n as f32)
            }
        ).into_dyn();
        let add_read_2_in = ChannelID::new();
        let add_read_2_out = ChannelID::new();
        let offchip_load_2 = AddressReader::new_with_data_and_shape( // this is a transposed read
            add_read_2_in,
            vec![add_read_2_out],
            offchip_load_2_data,
            // vec![16, k, 1, 32, 4, 1]
            vec![1, b / tile_b, inter_dim / tile_inter, 1, dim, tile_inter]
        );

        let broadcast_3_out_1 = ChannelID::new();
        let broadcast_3_out_2 = ChannelID::new();
        let broadcast_3 = Broadcast::new_with_shape(
            offchip_read_0_out,
            vec![broadcast_3_out_1, broadcast_3_out_2],
            // vec![16, k, 1, 32, 4, 1]
            vec![1, b / tile_b, inter_dim / tile_inter, 1, dim, tile_b]
        );

        let binary_map_3_out = ChannelID::new();
        let binary_map_3 = Map::new_with_shape(
            vec![broadcast_3_out_1, add_read_1_out],
            binary_map_3_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1 },
            // vec![16, 16, 32, 4, 1]
            vec![1, b / tile_b, inter_dim / tile_inter, 1, tile_inter, tile_b]
        );
        let accum_3_out = ChannelID::new();
        let accum_3 = Accum::new_with_shape(
            vec![binary_map_3_out],
            accum_3_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1 },
            1,
            Scalar::FP32(0.0),
            // vec![16, k, 1, 4, 1]
            vec![1, b / tile_b, inter_dim / tile_inter, tile_inter, tile_b]
        );

        let binary_map_4_out = ChannelID::new();
        let binary_map_4 = Map::new_with_shape(
            vec![broadcast_3_out_2, add_read_2_out],
            binary_map_4_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1 },
            // vec![16, 16, 32, 4, 1]
            vec![1, b / tile_b, inter_dim / tile_inter, 1, tile_inter, tile_b]
        );
        let accum_4_out = ChannelID::new();
        let accum_4 = Accum::new_with_shape(
            vec![binary_map_4_out],
            accum_4_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1 },
            1,
            Scalar::FP32(0.0),
            // vec![16, k, 1, 4, 1]
            vec![1, b / tile_b, inter_dim / tile_inter, tile_inter, tile_b]
        );

        let unary_map_5_out = ChannelID::new();
        let unary_map_5 = Map::new_with_shape(
            vec![accum_3_out],
            unary_map_5_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::Silu(BaseOp::Variable(0, ValueType::Float)), vec![0])], n_inputs: 1, n_outputs: 1 },
            vec![1, b / tile_b, inter_dim / tile_inter, 1, tile_inter, tile_b]
        );

        let binary_map_6_out = ChannelID::new();
        let binary_map_6 = Map::new_with_shape(
            vec![unary_map_5_out, accum_4_out],
            binary_map_6_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::Mul(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1 },
            vec![1, b / tile_b, inter_dim / tile_inter, 1, tile_inter, tile_b]
        );

        let promote_7_out = ChannelID::new();
        let promote_7 = Promote::new_with_shape(
            binary_map_6_out,
            promote_7_out,
            1,
            vec![1, b / tile_b, 1, inter_dim / tile_inter, tile_inter, tile_b]
        );

        // TEMPORARY OUTPUT
        let output_8_out = ChannelID::new();
        let output_8 = AddressWriter::new_with_shape(
            vec![promote_7_out],
            output_8_out,
            vec![1, b / tile_b, 1, dim, tile_b]
        );

        let offchip_load_8_data = ndarray::Array::from_shape_fn(
            (1, b / tile_b, 1, inter_dim / tile_inter, dim, tile_inter),
            |(i, j, k, l, m, n)| {
                Scalar::FP32(i as f32 + j as f32 + k as f32 + l as f32 + m as f32 + n as f32)
            }
        ).into_dyn();
        let offchip_load_8_in = ChannelID::new();
        let offchip_load_8_out = ChannelID::new();
        let offchip_load_8 = AddressReader::new_with_data_and_shape( // transposed read
            offchip_load_8_in,
            vec![offchip_load_8_out],
            offchip_load_8_data,
            // vec![16, k, 1, 32, 4, 1]
            vec![1, b / tile_b, 1, inter_dim / tile_inter, dim, tile_inter]
        );

        let map_out = ChannelID::new();
        let map = Map::new_with_shape(
            vec![offchip_load_8_out, promote_7_out],
            map_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::MatmulT(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1 },
            // vec![16, k, 32, 1, 4, 1]
            vec![1, b / tile_b, 1, inter_dim / tile_inter, dim, tile_b]
        );

        let accum_out = ChannelID::new();
        let accum = Accum::new_with_shape(
            vec![map_out],
            accum_out,
            crate::hwsim::graph::function::TypelessFunction { operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])], n_inputs: 2, n_outputs: 1 },
            1,
            Scalar::FP32(0.0),
            // vec![16, k, 1, 4, 1]
            vec![1, b / tile_b, 1, dim, tile_b]
        );

        let output = AddressWriter::new_with_shape(
            vec![accum_out],
            ChannelID::new(),
            // vec![16, k, 1, 4, 1]
            vec![1, b / tile_b, 1, dim, tile_b]
        );


        let nodes: Vec<Box<dyn Node>> = vec![
            Box::new(offchip_load_0),
            Box::new(offchip_load_1),
            Box::new(offchip_load_2),
            Box::new(broadcast_3),
            Box::new(binary_map_3),
            Box::new(accum_3),
            Box::new(binary_map_4),
            Box::new(accum_4),
            Box::new(unary_map_5),
            Box::new(binary_map_6),
            Box::new(promote_7),
            // TEMPORARY OUTPUT
            // Box::new(output_8),
            Box::new(offchip_load_8),
            Box::new(map),
            Box::new(accum),
            Box::new(output),
        ];

        use crate::hwsim::dot::graph_dot::DotGenerator;

        // Print the graph before downtiling
        let mut dot_gen_before = DotGenerator::new(false);
        dot_gen_before.generate_dot_graph(&nodes, None);
        std::fs::write("step_before_downtiling.dot", dot_gen_before.to_string()).unwrap();
        let downtiled = Downtiler::downtile(nodes, hardware_tile_size);
        let mut dot_gen_after = DotGenerator::new(false);
        dot_gen_after.generate_dot_graph(&downtiled, None);
        std::fs::write("step_after_downtiling.dot", dot_gen_after.to_string()).unwrap();

        let mut bluespec_code = ConvertToStaticBluespecPass::new(hardware_tile_size);
        bluespec_code.convert_to_bluespec(&downtiled);

        let program_builder = ProgramBuilder::default();
        let (program_builder, instructions, senders, receivers) = to_hardware_and_simulate(program_builder, downtiled, hardware_tile_size);

        println!("instructions: {:?}", instructions);
        println!("senders: {:?}", senders.len());
        println!("receivers: {:?}", receivers.len());

        run_sim!(program_builder);
    }
}