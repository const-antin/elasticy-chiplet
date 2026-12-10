//! Check the exact stop-token semantics of downtiler operand replay.
use std::sync::{Arc, Mutex};
use dam::{simulation::{ProgramBuilder, RunOptions}, utility_contexts::GeneratorContext};
use compiler::compiler::df::{
    buffer::BufferNode,
    data::Message,
    operators::{Promote, RepeatStatic},
    test_utils::test_utils::{Collector, data_then_end, tile_msg},
};

fn run_operand(input: Vec<Message>, rank: u8, buffered: bool) -> Vec<Message> {
    let mut pb = ProgramBuilder::default();
    let (send, recv) = pb.unbounded::<Message>();
    let (out, result) = pb.unbounded::<Message>();
    pb.add_child(GeneratorContext::new(move || Box::new(input.clone().into_iter()), send));
    if buffered {
        let (refs_out, refs_in) = pb.unbounded::<Message>();
        let (requests_out, requests_in) = pb.unbounded::<Message>();
        pb.add_child(RepeatStatic::new(1, refs_in, requests_out));
        pb.add_child(BufferNode::new(
            rank, recv, out, requests_in, refs_out, 0, None, None, false, false,
        ));
    } else {
        pb.add_child(Promote::new(rank, recv, out));
    }
    let collected = Arc::new(Mutex::new(Vec::new()));
    pb.add_child(Collector::new(result, collected.clone()));
    let execution = pb.initialize(Default::default()).unwrap().run(RunOptions::default());
    assert!(execution.passed());
    let messages = collected.lock().unwrap().clone();
    messages
}

#[test]
fn explicit_repeat_one_operand_equals_promote_including_end_and_both_tags() {
    for rank in [1, 2] {
        // Include internal chunk boundaries, ordinary K boundaries, and
        // outer M/batch boundaries. Payloads uniquely identify every tile.
        let input = data_then_end((0..24).map(|i| {
            let st = if i == 23 { 6 } else if i % 8 == 7 { 4 }
                     else if i % 4 == 3 { 2 } else if i % 2 == 1 { 1 } else { 0 };
            tile_msg(i, st, st.saturating_sub(2), false)
        }).collect());
        let buffered = run_operand(input.clone(), rank, true);
        let promoted = run_operand(input, rank, false);
        assert_eq!(buffered, promoted, "rank {rank}");
        assert_eq!(buffered.len(), 25);
        assert!(matches!(buffered.last(), Some(Message::End)));
    }
}

fn operand_buffer_count(m: usize, n: usize) -> usize {
    use dam::channel::ChannelID;
    use compiler::compiler::{
        graph::{nodes::{AddressReader, Bufferize, Map, Node},
                tile::SymTileDim::Static,
                function::{BaseOp, Operation, TypelessFunction, ValueType}},
        scalar::Scalar, passes::downtiler::Downtiler,
    };
    let a = ChannelID::new();
    let b = ChannelID::new();
    let graph: Vec<Box<dyn Node>> = vec![
        Box::new(AddressReader::new_with_tile_size(a, 0, [Static(m), Static(16)],
            vec![Static(2)], vec![Static(1)], vec![Static(2)], false, Scalar::FP32(0.0))),
        Box::new(AddressReader::new_with_tile_size(b, 1, [Static(n), Static(16)],
            vec![Static(2)], vec![Static(1)], vec![Static(2)], false, Scalar::FP32(0.0))),
        Box::new(Map::new_with_tile_size(vec![a,b], ChannelID::new(), TypelessFunction {
            operations: vec![(Operation::MatmulT(BaseOp::Variable(0,ValueType::Float),
                BaseOp::Variable(1,ValueType::Float)), vec![0])], n_inputs:2,n_outputs:1,
        }, [Static(m),Static(n)])),
    ];
    Downtiler::downtile_heterogeneous(graph, 16).iter()
        .filter(|node| node.as_any().is::<Bufferize>()).count()
}

#[test]
fn singleton_replay_does_not_allocate_operand_pmus() {
    assert_eq!(operand_buffer_count(16, 256), 1, "only A repeats across N");
    assert_eq!(operand_buffer_count(16, 16), 0, "neither operand repeats");
    assert_eq!(operand_buffer_count(32, 64), 2, "both operands genuinely repeat");
}

#[test]
fn tiled_reshape_supports_2048_tile_chunks() {
    use compiler::compiler::df::{operators::TiledReshape, data::Tile};
    let mut pb = ProgramBuilder::default();
    let (send, recv) = pb.unbounded::<Message>();
    let (out, result) = pb.unbounded::<Message>();
    let input = data_then_end((0..4096).map(|i|
        tile_msg(i, if i == 4095 { 3 } else { 2 }, 0, false)).collect());
    pb.add_child(GeneratorContext::new(move || Box::new(input.clone().into_iter()), send));
    pb.add_child(TiledReshape::new(2048, 1, 1, Tile {data: 0, ..Default::default() }, recv, out));
    let collected = Arc::new(Mutex::new(Vec::new()));
    pb.add_child(Collector::new(result, collected.clone()));
    assert!(pb.initialize(Default::default()).unwrap().run(RunOptions::default()).passed());
    let expected = data_then_end((0..4096).map(|i| tile_msg(i,
        if i == 4095 { 4 } else if i == 2047 { 3 } else { 2 }, 0, false)).collect());
    assert_eq!(*collected.lock().unwrap(), expected);
}
