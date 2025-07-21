#[cfg(test)]
pub mod test {
    use dam::{channel::ChannelID, simulation::ProgramBuilder, utility_contexts::PrinterContext};
    use crate::{generator_with_instruction, hwsim::{graph::function::ValueType, passes::run_all_passes, scalar::Scalar}, run_sim, test::testbench_utils::utils::{collect_2d, gen_tiled_matrix, iterate_with_st, tiled_add, tiled_matmul, tiled_transpose, TestbenchConstructor}};
   
    #[test]
    fn tiled_matmul_test() {
        let tile_size = 1;
        let m = 16;
        let n = 1;
        let k = 1;

        // Program 
        let in_a = ChannelID::new();
        let in_x = ChannelID::new();
        let in_b = ChannelID::new();

        let mut t = TestbenchConstructor {
            nodes: Vec::new(),
        };

        let res = t.kernel_axtpy(in_a, in_x, in_b, m, n, k, Scalar::I32(0), ValueType::Int);

        // Test
        let in_a_data = gen_tiled_matrix(tile_size, 0, n, m).collect::<Vec<_>>();
        let in_x_data = gen_tiled_matrix(tile_size, (tile_size*tile_size*m*n) as i32, k, m).collect::<Vec<_>>();
        let in_b_data = gen_tiled_matrix(tile_size, (tile_size*tile_size*m*n + tile_size*tile_size*k*m) as i32, n, k).collect::<Vec<_>>();

        let golden = iterate_with_st(
            tiled_add(
                collect_2d(in_b_data.clone().into_iter()), 
                tiled_matmul(collect_2d(in_a_data.clone().into_iter()), tiled_transpose(collect_2d(in_x_data.clone().into_iter())))
            ));

        let pgm = ProgramBuilder::default();
        let (mut pgm, mut input_appendices, mut input_channels, mut output_channels) = run_all_passes(
            t.nodes,
            pgm,
            tile_size,
            1,
            Some(".")
        );

        let appendix_a = input_appendices.remove(&in_a).unwrap();
        generator_with_instruction!(pgm, appendix_a, in_a_data, input_channels);

        let appendix_b = input_appendices.remove(&in_x).unwrap();
        generator_with_instruction!(pgm, appendix_b, in_x_data, input_channels);

        let appendix_c = input_appendices.remove(&in_b).unwrap();
        generator_with_instruction!(pgm, appendix_c, in_b_data, input_channels);

        pgm.add_child(PrinterContext::new(
            output_channels.remove(&res).unwrap(),
        ));

        // pgm.add_child(CheckerContext::new(
        //     || std::iter::once(ChannelMessage::Instruction((0, 0))).chain(golden.clone().into_iter()).chain(std::iter::once(ChannelMessage::End)).chain(std::iter::once(ChannelMessage::StopSim)),
        //     output_channels.remove(&add).unwrap(),
        // ));

        run_sim!(pgm);

        println!("Golden result: {:?}", golden);
    }
}