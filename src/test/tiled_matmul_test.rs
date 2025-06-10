#[cfg(test)]
pub mod test {
    use dam::{channel::ChannelID, simulation::ProgramBuilder, utility_contexts::{GeneratorContext, PrinterContext}};
    use crate::{generator_with_instruction, hwsim::{passes::run_all_passes, types::ChannelMessage}, run_sim, test::testbench_utils::utils::{collect_2d, gen_tiled_matrix, iterate_with_st, tiled_matmul, tiled_transpose, TestbenchConstructor}};

    #[test]
    fn tiled_matmul_test() {
        let tile_size = 2;
        let n_tiles = 3;

        // Program 
        let in_a = ChannelID::new();
        let in_b = ChannelID::new();

        let mut t = TestbenchConstructor {
            nodes: Vec::new(),
        };

        let a_buf = t.bufferize(in_a, 1);
        let a_rpt = t.repeat_static(a_buf, n_tiles);
        let a_str = t.streamify(a_rpt);

        let b_buf = t.bufferize(in_b, 2);
        let b_rpt = t.repeat_static(b_buf, n_tiles);
        let b_str = t.streamify(b_rpt);

        let mm = t.matmul_t(a_str, b_str);
        let acc = t.acc_add(mm, 1);
        
        // Test
        let in_a_data = gen_tiled_matrix(tile_size, 0, n_tiles, n_tiles).collect::<Vec<_>>();
        let in_b_data = gen_tiled_matrix(tile_size, (tile_size*tile_size*n_tiles*n_tiles) as i32, n_tiles, n_tiles).collect::<Vec<_>>();

        let golden = iterate_with_st(tiled_matmul(collect_2d(in_a_data.clone().into_iter()), tiled_transpose(collect_2d(in_b_data.clone().into_iter()))));

        let pgm = ProgramBuilder::default();
        let (mut pgm, mut input_appendices, mut input_channels, mut output_channels) = run_all_passes(
            t.nodes,
            pgm,
            tile_size,
            None
        );

        let appendix_a = input_appendices.remove(&in_a).unwrap();
        generator_with_instruction!(pgm, appendix_a, in_a_data, input_channels);

        let appendix_b = input_appendices.remove(&in_b).unwrap();
        generator_with_instruction!(pgm, appendix_b, in_b_data, input_channels);

        pgm.add_child(PrinterContext::new(
            output_channels.remove(&acc).unwrap(),
        ));

        run_sim!(pgm);

        println!("Golden result: {:?}", golden);
    }
}