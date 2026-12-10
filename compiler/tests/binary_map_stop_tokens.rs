use dam::{
    simulation::{ProgramBuilder, RunOptions},
    utility_contexts::GeneratorContext,
};
use compiler::compiler::df::{
    data::{Message, Tile},
    operators::BinaryMap,
    test_utils::test_utils::{data_then_end, tile_msg, Collector},
};
use std::sync::{Arc, Mutex};

fn run_pair(st0: u8, st1: u8) -> bool {
    let mut pb = ProgramBuilder::default();
    let (s0, r0) = pb.unbounded::<Message>();
    let (s1, r1) = pb.unbounded::<Message>();
    let (out, recv) = pb.unbounded::<Message>();
    pb.add_child(GeneratorContext::new(
        move || Box::new(data_then_end(vec![tile_msg(1, st0, 0, false)]).into_iter()),
        s0,
    ));
    pb.add_child(GeneratorContext::new(
        move || Box::new(data_then_end(vec![tile_msg(2, st1, 3, false)]).into_iter()),
        s1,
    ));
    pb.add_child(BinaryMap::new(
        |a, b| Tile {
            data: a.data + b.data,
         ..Default::default() },
        Some(46),
        r0,
        r1,
        out,
    ));
    pb.add_child(Collector::new(recv, Arc::new(Mutex::new(Vec::new()))));
    pb.initialize(Default::default())
        .unwrap()
        .run(RunOptions::default())
        .passed()
}

#[test]
fn strict_binary_map_rejects_stop_mismatch_in_release_builds() {
    assert!(
        !run_pair(0, 2),
        "a release simulator must reject the same stream mismatch as BSV"
    );
}

#[test]
fn strict_binary_map_accepts_equal_st_with_different_logical_metadata() {
    assert!(run_pair(2, 2));
}
