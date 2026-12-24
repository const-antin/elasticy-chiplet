use dam::channel::ChannelID;
use compiler::compiler::{
    graph::{nodes::{self, Node}, tile::SymTileDim::Static,
        function::{BaseOp, Operation, TypelessFunction, ValueType}},
    passes::downtiler::Downtiler, scalar::Scalar,
};

#[test]
fn multi_tile_scan_retains_a_full_round_of_feedback() {
    for (contexts, feedback_buffer) in [(2, None), (16, None), (96, None), (16, Some(false)), (96, Some(false))] {
        let data = ChannelID::new();
        let ctr = ChannelID::new();
        let output = ChannelID::new();
        let prior = ChannelID::new();
        let tile = [Static(contexts * 16), Static(16)];
        let fold = TypelessFunction {
            operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float),
                BaseOp::Variable(1, ValueType::Float)), vec![0])],
            n_inputs: 2, n_outputs: 1,
        };
        let mut scan = nodes::Scan::new_with_loop_fields(data, ctr, output, prior,
            fold, Some(nodes::SelectInit { value: Scalar::FP32(0.0), st: 1, t_st: 0 }),
            4, None, None, true, Some(tile.clone()));
        scan.meta.out_shape = Some(vec![Static(1), Static(4)]);
        scan.feedback_buffer = feedback_buffer;
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::AddressReader::new_with_tile_size(data, 90, tile,
                vec![Static(4)], vec![Static(1)], vec![Static(4)], false, Scalar::FP32(0.0))),
            Box::new(nodes::SelectGen::new_with_tile_size(ctr, 91,
                [Static(1), Static(1)], vec![Static(1)], true)),
            Box::new(scan),
        ];
        let lowered = Downtiler::downtile(graph, 16);
        let select = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::Select>()).unwrap();
        assert_eq!(select.num_contexts, contexts);
        let carry = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::Bufferize>()
            .filter(|b| b.data_outputs.contains(&select.feedback_input)));
        if feedback_buffer == Some(false) {
            assert!(carry.is_none(), "the frontend asserted the round drains without storage");
            continue;
        }
        let carry = carry.expect("feedback must retain a complete state round before Select wraps its output context");
        assert!(carry.passthrough, "a storing buffer can wait for a stop that the carry loop cannot issue");
        assert!(usize::from(carry.size_hint.unwrap_or(0)) >= contexts);
        assert!(!carry.token_promotes_t_st_level, "feedback storage must preserve stream tags");
    }
}

#[test]
fn buffered_scan_finishes_two_invocations_and_both_output_ends() {
    use compiler::compiler::{graph::tile::Tile, passes::prepack_df_sim::{
        attach_prepack_df_simulation, run_prepack_df_simulation, PrepackDfSimConfig}};
    // Two-entry channels. An opted-out round must fit them: two contexts do.
    for (contexts, feedback_buffer) in [(1, None), (2, None), (96, None), (2, Some(false))] {
        let data = ChannelID::new();
        let ctr = ChannelID::new();
        let output = ChannelID::new();
        let prior = ChannelID::new();
        let tile = [Static(contexts * 16), Static(16)];
        let shape = vec![Static(2), Static(4)];
        let fold = TypelessFunction {
            operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float),
                BaseOp::Variable(1, ValueType::Float)), vec![0])],
            n_inputs: 2, n_outputs: 1,
        };
        let mut scan = nodes::Scan::new_with_loop_fields(data, ctr, output, prior,
            fold, Some(nodes::SelectInit { value: Scalar::FP32(0.0), st: 1, t_st: 0 }),
            4, None, None, true, Some(tile.clone()));
        scan.meta.out_shape = Some(shape.clone());
        scan.feedback_buffer = feedback_buffer;
        let graph: Vec<Box<dyn Node>> = vec![
            Box::new(nodes::AddressReader::new_with_tile_size(data, 90, tile.clone(),
                shape.clone(), vec![Static(1); 2], shape.clone(), false, Scalar::FP32(0.0))),
            Box::new(nodes::Literal::new_with_tile_size(Tile::from_scalar(Scalar::U32(4)),
                ctr, [Static(1), Static(1)])),
            Box::new(scan),
            Box::new(nodes::AddressWriter::new_with_tile_size(output, 92, tile.clone(), shape.clone(), Scalar::FP32(0.0))),
            Box::new(nodes::AddressWriter::new_with_tile_size(prior, 93, tile, shape, Scalar::FP32(0.0))),
        ];
        let lowered = Downtiler::downtile(graph, 16);
        let select = lowered.iter().find_map(|n| n.as_any().downcast_ref::<nodes::Select>()).unwrap();
        let carry = lowered.iter().any(|n| n.as_any().downcast_ref::<nodes::Bufferize>()
            .is_some_and(|b| b.passthrough && b.data_outputs.contains(&select.feedback_input)));
        assert_eq!(carry, contexts > 1 && feedback_buffer != Some(false));
        let mut builder = dam::simulation::ProgramBuilder::default();
        attach_prepack_df_simulation(&mut builder, &lowered, PrepackDfSimConfig {
            channel_capacity: 2, ..Default::default()
        }).unwrap();
        assert!(run_prepack_df_simulation(builder).unwrap().is_some());
    }
}

#[test]
fn trace_contexts_follow_feedback_operators_and_allow_explicit_subsets() {
    use compiler::compiler::passes::placer::scan_traffic::resolve_contexts;
    use std::collections::HashSet;

    let mut counter = nodes::Counter::new(None, ChannelID::new(), 1);
    counter.meta.context = Some(2);
    let mut graph: Vec<Box<dyn Node>> = vec![Box::new(counter)];
    assert!(resolve_contexts(&graph, None).unwrap().is_empty());
    for (context, emit_final) in [(Some(17), false), (Some(41), true), (None, false)] {
        let mut select = nodes::Select::new(
            None, ChannelID::new(), ChannelID::new(), ChannelID::new(), ChannelID::new(),
        );
        select.meta.context = context;
        select.emit_final = emit_final;
        graph.push(Box::new(select));
    }
    assert_eq!(resolve_contexts(&graph, None).unwrap(), HashSet::from([17, 41]));
    assert_eq!(resolve_contexts(&graph, Some("41, 41")).unwrap(), HashSet::from([41]));
    assert_eq!(resolve_contexts(&graph, Some("4, 5,4")).unwrap(), HashSet::from([4, 5]));
    for invalid in ["", "4,", "-1", "attention"] {
        assert!(resolve_contexts(&graph, Some(invalid)).is_err());
    }
}
