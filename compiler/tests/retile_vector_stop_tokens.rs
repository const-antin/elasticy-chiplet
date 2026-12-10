use dam::{channel::ChannelID, simulation::ProgramBuilder};
use compiler::compiler::{
    graph::{
        function::{BaseOp, Operation, TypelessFunction, ValueType},
        nodes::{AddressReader, Map, Node, Printer, RetileStreamify},
        tile::SymTileDim::{self, Static},
    },
    passes::{
        downtiler::Downtiler,
        prepack_df_sim::{
            attach_prepack_df_simulation, run_prepack_df_simulation, PrepackDfSimConfig,
        },
    },
    scalar::Scalar,
};

fn reader(out: ChannelID, tile: [usize; 2], shape: &[usize]) -> AddressReader {
    let shape: Vec<SymTileDim> = shape.iter().copied().map(Static).collect();
    AddressReader::new_with_tile_size(
        out,
        999999,
        tile.map(Static),
        shape.clone(),
        vec![],
        shape,
        false,
        Scalar::FP32(0.0),
    )
}

// Compare real compiler lowering with an independently specified row-major
// reader of the target shape. All physical tile boundaries must match, not
// merely the total number of payloads or final End token.
fn check(split_row: bool, cols: usize) {
    let input = ChannelID::new();
    let target = ChannelID::new();
    let (src_tile, dst_tile, physical_shape) = if split_row {
        ([64, cols], [32, cols], vec![2, 2, cols / 16])
    } else {
        ([cols, 128], [cols, 64], vec![2, cols / 16, 4])
    };
    let nodes: Vec<Box<dyn Node>> = vec![
        Box::new(reader(input, src_tile, &[1])),
        Box::new(RetileStreamify::new_with_tile_size(
            input,
            target,
            split_row,
            None,
            dst_tile.map(Static),
        )),
        Box::new(Printer::new_with_tile_size(target, dst_tile.map(Static))),
    ];
    let mut lowered = Downtiler::downtile_uniform(nodes, 16, 1);
    let sink = lowered
        .iter()
        .position(|n| n.as_any().is::<Printer>())
        .unwrap();
    let got = lowered.remove(sink).get_inputs()[0];
    let expected = ChannelID::new();
    let output = ChannelID::new();
    lowered.push(Box::new(reader(expected, [16, 16], &physical_shape)));
    lowered.push(Box::new(Map::new_with_tile_size(
        vec![got, expected],
        output,
        TypelessFunction {
            operations: vec![(
                Operation::Add(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        [Static(16), Static(16)],
    )));
    lowered.push(Box::new(Printer::new_with_tile_size(
        output,
        [Static(16), Static(16)],
    )));
    let mut builder = ProgramBuilder::default();
    attach_prepack_df_simulation(&mut builder, &lowered, PrepackDfSimConfig::default()).unwrap();
    run_prepack_df_simulation(builder).unwrap();
}

#[test]
fn row_vector_retile_restores_column_axis() {
    check(true, 16)
}
#[test]
fn column_vector_retile_restores_row_axis() {
    check(false, 16)
}

#[test]
fn row_accum_retile_preserves_inner_column_boundaries() {
    use compiler::compiler::graph::nodes::{AccumRetile, AccumRetileAxis};
    for cols in [16, 32] {
        for chunks in [2, 4] {
            let input = ChannelID::new();
            let target = ChannelID::new();
            let nodes: Vec<Box<dyn Node>> = vec![
                Box::new(reader(input, [32, cols], &[chunks / 2, 2])),
                Box::new(AccumRetile::new_with_tile_size(
                    input,
                    target,
                    1,
                    64,
                    AccumRetileAxis::Row,
                    [Static(64), Static(cols)],
                )),
                Box::new(Printer::new_with_tile_size(
                    target,
                    [Static(64), Static(cols)],
                )),
            ];
            let mut lowered = Downtiler::downtile_uniform(nodes, 16, 1);
            let sink = lowered
                .iter()
                .position(|n| n.as_any().is::<Printer>())
                .unwrap();
            let got = lowered.remove(sink).get_inputs()[0];
            let expected = ChannelID::new();
            let output = ChannelID::new();
            lowered.push(Box::new(reader(
                expected,
                [16, 16],
                &[chunks / 2, 4, cols / 16],
            )));
            lowered.push(Box::new(Map::new_with_tile_size(
                vec![got, expected],
                output,
                TypelessFunction {
                    operations: vec![(
                        Operation::Add(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
                [Static(16), Static(16)],
            )));
            lowered.push(Box::new(Printer::new_with_tile_size(
                output,
                [Static(16), Static(16)],
            )));
            let mut builder = ProgramBuilder::default();
            attach_prepack_df_simulation(&mut builder, &lowered, PrepackDfSimConfig::default())
                .unwrap();
            run_prepack_df_simulation(builder).unwrap();
        }
    }
}

#[test]
fn row_matrix_retile_preserves_payload_count_and_rows() {
    check(true, 48)
}

#[test]
fn column_matrix_retile_preserves_rows_and_chunk_boundaries() {
    check(false, 64)
}

#[test]
fn column_matrix_retile_preserves_payload_order_across_matrices() {
    use dam::{simulation::RunOptions, utility_contexts::GeneratorContext};
    use compiler::compiler::{
        graph::nodes::Bufferize,
        df::{
            buffer::BufferNode,
            data::Message,
            operators::Flatten,
            test_utils::test_utils::{data_then_end, tile_msg, Collector},
        },
    };
    use std::sync::{Arc, Mutex};
    let input = ChannelID::new();
    let output = ChannelID::new();
    let lowered = Downtiler::downtile_uniform(
        vec![
            Box::new(reader(input, [64, 128], &[2])),
            Box::new(RetileStreamify::new_with_tile_size(
                input,
                output,
                false,
                None,
                [Static(64), Static(64)],
            )),
            Box::new(Printer::new_with_tile_size(
                output,
                [Static(64), Static(64)],
            )),
        ],
        16,
        1,
    );
    let buffers: Vec<_> = lowered
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Bufferize>())
        .collect();
    assert_eq!(buffers.len(), 1);
    let cfg = buffers[0];
    let mut pb = ProgramBuilder::default();
    let (send, recv) = pb.unbounded::<Message>();
    let (retiled, rretiled) = pb.unbounded::<Message>();
    let (flat, rflat) = pb.unbounded::<Message>();
    let (out, rout) = pb.unbounded::<Message>();
    let (tok, rtok) = pb.bounded::<Message>(1);
    let mut data = Vec::new();
    for matrix in 0..2 {
        for row in 0..4 {
            for col in 0..8 {
                let st = if col != 7 {
                    0
                } else if row != 3 {
                    1
                } else if matrix == 0 {
                    2
                } else {
                    3
                };
                data.push(tile_msg(
                    (matrix * 32 + row * 8 + col) as u128,
                    st,
                    st,
                    false,
                ));
            }
        }
    }
    pb.add_child(GeneratorContext::new(
        move || Box::new(data_then_end(data).into_iter()),
        send,
    ));
    pb.add_child(BufferNode::new(
        cfg.rank as u8,
        recv,
        retiled,
        rtok,
        tok,
        cfg.self_loop_repeat,
        cfg.retile.clone(),
        None,
        false,
        false,
    ));
    pb.add_child(Flatten::new(4, rretiled, flat));
    pb.add_child(Flatten::new(3, rflat, out));
    let results = Arc::new(Mutex::new(Vec::new()));
    pb.add_child(Collector::new(rout, results.clone()));
    assert!(pb
        .initialize(Default::default())
        .unwrap()
        .run(RunOptions::default())
        .passed());
    let got = results.lock().unwrap();
    assert!(matches!(got.last(), Some(Message::End)));
    let got: Vec<_> = got
        .iter()
        .filter_map(|msg| {
            if let Message::Tile(t) = msg {
                Some((t.tile.data, t.st))
            } else {
                None
            }
        })
        .collect();
    let mut expected = Vec::new();
    for matrix in 0..2 {
        for chunk in 0..2 {
            for row in 0..4 {
                for col in 0..4 {
                    let st = if col != 3 {
                        0
                    } else if row != 3 {
                        1
                    } else if matrix == 1 && chunk == 1 {
                        3
                    } else {
                        2
                    };
                    expected.push(((matrix * 32 + row * 8 + chunk * 4 + col) as u128, st));
                }
            }
        }
    }
    assert_eq!(got, expected);
}
