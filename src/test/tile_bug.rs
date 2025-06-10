#[cfg(test)]
pub mod test {
    use dam::{channel::ChannelID, simulation::ProgramBuilder, utility_contexts::{ConsumerContext, GeneratorContext, PrinterContext}};
    use crate::{hwsim::{passes::run_all_passes, types::ChannelMessage}, test::testbench_constructor::{gen_tiled_matrix, TestbenchConstructor}};

    #[test]
    fn tile_bug() {
        let tile_size = 4;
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

        // let mm = t.matmul(a_str, b_str);
        // let acc = t.acc_add(mm, 1);

        // let b_row_rpt = t.repeat_static(b_buf, n_tiles);
        // let matmul = t.matmul(a_rpt, b_str);
        
        // Test
        let in_a_data = gen_tiled_matrix(tile_size, 0, n_tiles, n_tiles);
        let in_b_data = gen_tiled_matrix(tile_size, (tile_size*tile_size*n_tiles*n_tiles) as i32, n_tiles, n_tiles);

        let pgm = ProgramBuilder::default();
        let (mut pgm, mut input_appendices, mut input_channels, mut output_channels) = run_all_passes(
            t.nodes,
            pgm,
            tile_size,
            Some(".")
        );

        let appendix_a = input_appendices.remove(&in_a).unwrap();
        pgm.add_child(GeneratorContext::new(
            || 
            std::iter::once(ChannelMessage::Instruction(appendix_a))
            .chain(in_a_data).chain(std::iter::once(ChannelMessage::End)),
            input_channels.remove(0)
        ));

        let appendix_b = input_appendices.remove(&in_b).unwrap();
        pgm.add_child(GeneratorContext::new(
            || 
            std::iter::once(ChannelMessage::Instruction(appendix_b))
            .chain(in_b_data).chain(std::iter::once(ChannelMessage::End)),
            input_channels.remove(0)
        ));

        println!("Output channels: {:?}", output_channels.keys().collect::<Vec<_>>());

        pgm.add_child(PrinterContext::new(
            output_channels.remove(&a_str).unwrap(),
        ));
        pgm.add_child(PrinterContext::new(
            output_channels.remove(&b_str).unwrap(),
        ));

        // pgm.add_child(PrinterContext::new(
        //     output_channels.remove(&a_rpt).unwrap(),
        // ));

        // pgm.add_child(PrinterContext::new(
        //     output_channels.remove(&mm).unwrap(),
        // ));

        let initialized = pgm.initialize(Default::default()).unwrap();
        let executed = initialized.run(Default::default());
        executed.dump_failures();
    }
}