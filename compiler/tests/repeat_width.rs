use dam::channel::ChannelID;
use compiler::compiler::{
    graph::nodes::{Bufferize, Node, RepeatStatic},
    passes::config_gen::config::token_loop_repeat_static_count,
};

#[test]
fn folded_pmu_repeat_preserves_large_count() {
    let buffer = Bufferize::new_inlined_streamify_with_tile_size(
        vec![ChannelID::new()],
        vec![ChannelID::new()],
        vec![ChannelID::new()],
        vec![ChannelID::new()],
        1,
        vec![],
        false,
        None,
        0,
        [const { compiler::compiler::graph::tile::SymTileDim::Static(16) }; 2],
    );
    for count in [255, 256, 608, 65535] {
        let repeat = RepeatStatic::new(buffer.token_outputs[0], count, buffer.token_requests[0]);
        let nodes: Vec<Box<dyn Node>> = vec![Box::new(repeat)];
        assert_eq!(
            usize::from(token_loop_repeat_static_count(&nodes, &[0], &buffer)),
            count
        );
    }
}

#[test]
fn dfsim_repeat_emits_all_tiles_and_end() {
    use dam::{
        simulation::{ProgramBuilder, RunOptions},
        utility_contexts::GeneratorContext,
    };
    use compiler::compiler::df::{
        data::Message,
        operators::RepeatStatic as DfRepeat,
        test_utils::test_utils::{tile_msg, Collector},
    };
    use std::sync::{Arc, Mutex};
    for count in [1u16, 255, 256, 608, 65535] {
        let mut builder = ProgramBuilder::default();
        let (s, r) = builder.unbounded();
        let (out, collected) = builder.unbounded();
        let values = Arc::new(Mutex::new(Vec::new()));
        builder.add_child(GeneratorContext::new(
            || Box::new(vec![tile_msg(42, 1, 1, false), Message::End].into_iter()),
            s,
        ));
        builder.add_child(DfRepeat::new(count, r, out));
        builder.add_child(Collector::new(collected, values.clone()));
        assert!(builder
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default())
            .passed());
        let messages = values.lock().unwrap();
        assert_eq!(messages.len(), usize::from(count) + 1);
        for (i, message) in messages[..usize::from(count)].iter().enumerate() {
            match message {
                Message::Tile(t) => {
                    assert_eq!(t.tile.data, 42);
                    assert_eq!(t.st, if i + 1 == usize::from(count) { 2 } else { 0 });
                }
                _ => panic!("unexpected non-tile"),
            }
        }
        assert!(matches!(messages.last(), Some(Message::End)));
    }
}
