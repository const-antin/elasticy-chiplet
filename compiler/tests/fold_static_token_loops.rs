use compiler::compiler::{
    graph::{
        nodes::{next_id, Bufferize, EdgeID, Node, Printer, RepeatStatic},
        tile::SymTileDim::Static,
    },
    passes::rewrites::fold_static_token_loops::fold_static_token_loops,
};
fn graph(count: usize, observed: bool) -> Vec<Box<dyn Node>> {
    let token = EdgeID::new();
    let request = EdgeID::new();
    let b = Bufferize::new_inlined_streamify_with_tile_size(
        vec![EdgeID::new()],
        vec![token],
        vec![request],
        vec![EdgeID::new()],
        1,
        vec![],
        false,
        None,
        next_id(),
        [Static(16), Static(16)],
    );
    let mut ns: Vec<Box<dyn Node>> = vec![
        Box::new(b),
        Box::new(RepeatStatic::new(token, count, request)),
    ];
    if observed {
        ns.push(Box::new(Printer::new(token)));
    }
    ns
}
#[test]
fn folds_closed_repeats_before_any_packing_decision() {
    for count in [2, 16, 255, 256, 608, 65535] {
        let ns = fold_static_token_loops(graph(count, false));
        assert_eq!(
            ns.len(),
            1,
            "external RepeatStatic must disappear before packing"
        );
        let b = ns[0].as_any().downcast_ref::<Bufferize>().unwrap();
        assert_eq!(b.self_loop_repeat, count as u16);
        assert_eq!(b.token_outputs, b.token_requests);
        let internal = compiler::compiler::passes::config_gen::config::internal_pmu_token_channels(&ns, &[0]);
        assert!(
            internal.contains(&b.token_outputs[0]),
            "folded loop must not consume a routing port"
        );
        assert_eq!(
            fold_static_token_loops(ns).len(),
            1,
            "folding must be idempotent"
        );
    }
}
#[test]
fn preserves_observed_loops_and_unrepresentable_repeat_counts() {
    for (count, observed) in [(16, true), (0, false), (1, false), (65536, false)] {
        let ns = fold_static_token_loops(graph(count, observed));
        assert!(ns.iter().any(|n| n.as_any().is::<RepeatStatic>()));
        assert_eq!(
            ns[0]
                .as_any()
                .downcast_ref::<Bufferize>()
                .unwrap()
                .self_loop_repeat,
            0
        );
    }
}

#[test]
fn internal_replay_preserves_payloads_stop_tokens_and_end() {
    use dam::{
        simulation::{ProgramBuilder, RunOptions},
        utility_contexts::GeneratorContext,
    };
    use compiler::compiler::df::{
        buffer::BufferNode,
        data::Message,
        operators::RepeatStatic as DfRepeat,
        test_utils::test_utils::{data_then_end, tile_msg, Collector},
    };
    use std::sync::{Arc, Mutex};
    fn run(rank: u8, count: usize, internal: bool) -> Vec<Message> {
        let mut pb = ProgramBuilder::default();
        let (send, recv) = pb.unbounded::<Message>();
        let (out, result) = pb.unbounded::<Message>();
        let input = data_then_end(
            (0..24)
                .map(|i| {
                    let st = if i == 23 {
                        6
                    } else if i % 8 == 7 {
                        4
                    } else if i % 4 == 3 {
                        2
                    } else if i % 2 == 1 {
                        1
                    } else {
                        0
                    };
                    tile_msg(i, st, st.saturating_sub(2), false)
                })
                .collect(),
        );
        pb.add_child(GeneratorContext::new(
            move || Box::new(input.clone().into_iter()),
            send,
        ));
        let (refs_out, refs_in) = pb.unbounded::<Message>();
        if internal {
            pb.add_child(BufferNode::new(
                rank,
                recv,
                out,
                refs_in,
                refs_out,
                count as u16,
                None,
                None,
                false,
                false,
            ));
        } else {
            let (req_out, req_in) = pb.unbounded::<Message>();
            pb.add_child(DfRepeat::new(count as u16, refs_in, req_out));
            pb.add_child(BufferNode::new(
                rank, recv, out, req_in, refs_out, 0, None, None, false, false,
            ));
        }
        let collected = Arc::new(Mutex::new(Vec::new()));
        pb.add_child(Collector::new(result, collected.clone()));
        assert!(pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default())
            .passed());
        let values = collected.lock().unwrap().clone();
        values
    }
    for rank in [1, 2] {
        for count in [2, 16] {
            assert_eq!(
                run(rank, count, false),
                run(rank, count, true),
                "rank={rank} count={count}"
            );
        }
    }
}

#[test]
fn preserves_shared_placement_constraints_but_allows_unique_lowered_tags() {
    let mut ns = graph(16, false);
    ns[0].get_meta_mut().placement_group = Some(100);
    ns[1].get_meta_mut().placement_group = Some(101);
    assert_eq!(fold_static_token_loops(ns.clone()).len(), 1);
    let mut other = Printer::new(EdgeID::new());
    other.meta.placement_group = Some(101);
    other.meta.context = Some(1);
    ns.push(Box::new(other));
    assert_eq!(fold_static_token_loops(ns).len(), 3);
}
#[test]
fn preserves_loops_with_an_observed_request_edge() {
    let mut ns = graph(16, false);
    let edge = ns[1]
        .as_any()
        .downcast_ref::<RepeatStatic>()
        .unwrap()
        .output;
    ns.push(Box::new(Printer::new(edge)));
    assert_eq!(fold_static_token_loops(ns).len(), 3);
}
