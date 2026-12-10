use dam::channel::ChannelID;
use compiler::compiler::{
    graph::{nodes::{AddressReader, AddressWriter, Map, Node}, tile::SymTileDim::Static,
        function::{BaseOp, Operation, TypelessFunction, ValueType}},
    passes::{downtiler::Downtiler, prepack_df_sim::{attach_prepack_df_simulation,
        run_prepack_df_simulation, PrepackDfSimConfig}}, scalar::Scalar,
};

#[test]
fn row_broadcast_preserves_physical_row_boundaries_on_either_operand() {
    for (rows_count, cols) in [(16, 16), (32, 16), (32, 32), (48, 48)] {
        for broadcast_lhs in [false, true] {
            let a = ChannelID::new();
            let b = ChannelID::new();
            let out = ChannelID::new();
            let rows = if broadcast_lhs { [1, rows_count] } else { [rows_count, 1] };
            let mut graph: Vec<Box<dyn Node>> = vec![];
            for (id, ch) in [a, b].into_iter().enumerate() {
                graph.push(Box::new(AddressReader::new_with_tile_size(ch, id,
                    [Static(rows[id]), Static(cols)], vec![Static(2)], vec![Static(1)],
                    vec![Static(2)], false, Scalar::FP32(0.0))));
            }
            graph.push(Box::new(Map::new_with_tile_size(vec![a,b], out, TypelessFunction {
                operations: vec![(Operation::Mul(BaseOp::Variable(0,ValueType::Float),
                    BaseOp::Variable(1,ValueType::Float)),vec![0])], n_inputs:2,n_outputs:1,
            }, [Static(rows_count),Static(cols)])));
            graph.push(Box::new(AddressWriter::new_with_tile_size(out, 2,
                [Static(rows_count),Static(cols)], vec![Static(2)], Scalar::FP32(0.0))));
            let graph = Downtiler::downtile_heterogeneous(graph,16);
            let mut builder = dam::simulation::ProgramBuilder::default();
            attach_prepack_df_simulation(&mut builder,&graph,PrepackDfSimConfig::default()).unwrap();
            assert!(run_prepack_df_simulation(builder).unwrap().is_some());
        }
    }
}

#[test]
fn singleton_logical_repeat_then_flatten_preserves_stream_boundaries() {
    use compiler::compiler::graph::nodes::{RepeatStatic, Flatten};
    let a = ChannelID::new();
    let b = ChannelID::new();
    let repeated = ChannelID::new();
    let flat = ChannelID::new();
    let out = ChannelID::new();
    let tile = [Static(16), Static(32)];
    let mut graph: Vec<Box<dyn Node>> = vec![];
    for (id,ch) in [a,b].into_iter().enumerate() {
        graph.push(Box::new(AddressReader::new_with_tile_size(ch,id,tile.clone(),
            vec![Static(2)],vec![Static(1)],vec![Static(2)],false,Scalar::FP32(0.0))));
    }
    graph.push(Box::new(RepeatStatic::new_with_tile_size(b,1,repeated,tile.clone())));
    graph.push(Box::new(Flatten::new_with_tile_size(repeated,flat,vec![1],tile.clone())));
    graph.push(Box::new(Map::new_with_tile_size(vec![a,flat],out,TypelessFunction {
        operations: vec![(Operation::Add(BaseOp::Variable(0,ValueType::Float),
            BaseOp::Variable(1,ValueType::Float)),vec![0])],n_inputs:2,n_outputs:1,
    },tile.clone())));
    graph.push(Box::new(AddressWriter::new_with_tile_size(out,2,tile,vec![Static(2)],Scalar::FP32(0.0))));
    let graph = Downtiler::downtile_heterogeneous(graph,16);
    let mut builder = dam::simulation::ProgramBuilder::default();
    attach_prepack_df_simulation(&mut builder,&graph,PrepackDfSimConfig::default()).unwrap();
    assert!(run_prepack_df_simulation(builder).unwrap().is_some());
}
