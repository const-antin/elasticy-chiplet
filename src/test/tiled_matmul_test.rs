#[cfg(test)]
pub mod test {
    use dam::{channel::ChannelID, simulation::ProgramBuilder, utility_contexts::{GeneratorContext, PrinterContext}};
    use crate::hwsim::{graph::{function::{BaseOp, Operation, TypelessFunction, ValueType}, nodes::{Broadcast, Bufferize, Map, Node, RepeatRef, RepeatStatic, Streamify}}, passes::run_all_passes, scalar::Scalar, types::{ChannelMessage, Data, Tile}};

    struct TestbenchConstructor {
        nodes: Vec<Box<dyn Node>>,
    }

    impl TestbenchConstructor {
        fn matmul(
            &mut self,
            in_a: ChannelID,
            in_b: ChannelID,
        ) -> ChannelID {
            let o = ChannelID::new();
            let n0 = Map::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Matmul(BaseOp::Variable(0, ValueType::Int), BaseOp::Variable(1, ValueType::Int)), vec![0]
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                }
            );
            self.nodes.push(Box::new(n0));
            o
        }

        fn bufferize(
            &mut self,
            in_channel: ChannelID,
            rank: usize,
        ) -> ChannelID {
            let o = ChannelID::new();
            let n = Bufferize::new(in_channel, o, rank);
            self.nodes.push(Box::new(n));
            o
        }

        fn streamify(
            &mut self,
            in_channel: ChannelID,
        ) -> ChannelID {
            let o = ChannelID::new();
            let n = Streamify::new(in_channel, o);
            self.nodes.push(Box::new(n));
            o
        }

        fn repeat_ref(
            &mut self,
            in_channel: ChannelID,
            ref_channel: ChannelID,
            rank: usize,
        ) -> ChannelID {
            let o = ChannelID::new();
            let n = RepeatRef::new(in_channel, ref_channel, o, rank);
            self.nodes.push(Box::new(n));
            o
        }

        fn broadcast(
            &mut self,
            in_channel: ChannelID,
            outputs: usize,
        ) -> Vec<ChannelID> {
            let os = (0..outputs)
                .map(|_| ChannelID::new())
                .collect::<Vec<_>>();
            let n = Broadcast::new(in_channel, os.clone());
            self.nodes.push(Box::new(n));
            os
        }

        fn repeat_static(
            &mut self,
            in_channel: ChannelID,
            count: usize,
        ) -> ChannelID {
            let o = ChannelID::new();
            let n = RepeatStatic::new(
                in_channel, count, o
            );
            self.nodes.push(Box::new(n));
            o
        }
    }

    fn gen_tiled_matrix(
        tile_size: usize,
        start_value: i32,
        tiles_x: usize,
        tiles_y: usize,
    ) -> impl Iterator<Item = ChannelMessage> {
        (0..tiles_x).flat_map(move |i| {
            (0..tiles_y).map(move |j| {
                let tile = (0..tile_size)
                    .map(|x| (0..tile_size)
                        .map(|y| Scalar::I32(
                            start_value
                                + (i as i32) * (tiles_x * tiles_y * tile_size) as i32
                                + (j as i32) * (tiles_x * tile_size) as i32
                                + (x as i32) * (tile_size as i32)
                                + (y as i32)
                        ))
                        .collect::<Vec<Scalar>>())
                    .collect::<Vec<Vec<Scalar>>>();
                let tile = Tile::new(tile);
                let rank = if i == tiles_x - 1 && j == tiles_y - 1 {
                    2
                } else if j == tiles_y - 1 {
                    1
                } else {
                    0
                };
                ChannelMessage::Data(Data::Tile(tile), rank)
            })
        })
    }

    #[test]
    fn tiled_matmul_test() {
        let tile_size = 4;
        let n_tiles = 3;

        // Program 
        let in_a = ChannelID::new();
        let in_b = ChannelID::new();

        let mut t = TestbenchConstructor {
            nodes: Vec::new(),
        };

        // let a_broadcast = t.broadcast(in_b, 1)[0];

        // let a_rpt = t.repeat_static(in_a, 1);

        let b_buf = t.bufferize(in_b, 2);
        let b_str = t.streamify(b_buf);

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
            None
        );

        // let appendix_a = input_appendices.remove(&in_a).unwrap();
        // pgm.add_child(GeneratorContext::new(
        //     || 
        //     std::iter::once(ChannelMessage::Instruction(appendix_a))
        //     .chain(in_a_data).chain(std::iter::once(ChannelMessage::End)),
        //     input_channels.remove(0)
        // ));

        let appendix_b = input_appendices.remove(&in_b).unwrap();
        pgm.add_child(GeneratorContext::new(
            || 
            std::iter::once(ChannelMessage::Instruction(appendix_b))
            .chain(in_b_data).chain(std::iter::once(ChannelMessage::End)),
            input_channels.remove(0)
        ));

        // pgm.add_child(PrinterContext::new(
        //     output_channels.remove(&a_rpt).unwrap(),
        // ));

        pgm.add_child(PrinterContext::new(
            output_channels.remove(&b_str).unwrap(),
        ));

        let initialized = pgm.initialize(Default::default()).unwrap();
        let executed = initialized.run(Default::default());
        executed.dump_failures();
    }
}