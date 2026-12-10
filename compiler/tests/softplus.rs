//! Softplus is a real IR operation; dfsim checks shape/token flow, not its values.
use compiler::proto_driver::proto_headers::step_perf_ir_proto as ir;
use prost::Message;

#[test]
fn softplus_wire_field_33_is_recognized() {
    // ElemtoElemFunc.softplus = field 33, wire type 2, empty message.
    let bytes = [0x8a, 0x02, 0x00];
    let decoded = ir::ElemtoElemFunc::decode(bytes.as_slice()).unwrap();
    assert!(decoded.elem_elem_fn.is_some(), "Softplus field 33 must not be silently discarded");
    assert!(format!("{:?}", decoded.elem_elem_fn).contains("Softplus"));
    assert_eq!(decoded.encode_to_vec(), bytes);
}

fn softplus_program() -> ir::ProgramGraph {
    use ir::operation::OpType;
    let dtype = ir::DataType { r#type: Some(ir::data_type::Type::F32(ir::F32 {
        row_size: Some(ir::f32::RowSize::RowStatic(32)),
        col_size: Some(ir::f32::ColSize::ColStatic(48)),
    })) };
    let op = |id, op_type| ir::Operation { id, op_type: Some(op_type),
        parallel_factor: 1, group_id: 7, ..Default::default() };
    ir::ProgramGraph {
        name: "softplus_shape_probe".into(), phases: vec![],
        operators: vec![
            op(1, OpType::LinearOffChipLoad(ir::LinearOffChipLoad {
                tensor_shape_tiled: vec![1,1], stride: vec![1,1], out_shape_tiled: vec![1,1],
                tile_row: 32, tile_col: 48, n_byte: 4, dtype: Some(dtype.clone()),
                par_dispatch: 1, ..Default::default()
            })),
            op(2, OpType::Unarymap(ir::UnaryMap {
                input_id: 1, func: Some(ir::ElemtoElemFunc::decode([0x8a,0x02,0x00].as_slice()).unwrap()),
                dtype_a: Some(dtype.clone()), dtype_b: Some(dtype.clone()),
                compute_bw: 256, ..Default::default()
            })),
            op(3, OpType::OffChipStore(ir::OffChipStore {
                input_id: 2, tile_row: 32, tile_col: 48, dtype: Some(dtype),
                par_dispatch: 1, ..Default::default()
            })),
        ],
    }
}

#[test]
fn parsed_softplus_downtiles_and_completes_structural_dfsim() {
    use compiler::{simple_step_perf_parser::parse_to_nodes_graph,
        compiler::{graph::{nodes::{Map, AddressReader}, tile::SymTileDim::Static},
        passes::{downtiler::Downtiler, prepack_df_sim::{attach_prepack_df_simulation,
            run_prepack_df_simulation, PrepackDfSimConfig}}}};
    let graph = parse_to_nodes_graph(&softplus_program());
    let map = graph.iter().find_map(|n| n.as_any().downcast_ref::<Map>()).unwrap();
    assert!(format!("{:?}", map.func.operations).contains("Softplus"));
    assert_eq!(map.tile_size, Some([Static(32), Static(48)]));
    let graph = Downtiler::downtile_heterogeneous(graph, 16);
    let map = graph.iter().find_map(|n| n.as_any().downcast_ref::<Map>()).unwrap();
    assert!(format!("{:?}", map.func.operations).contains("Softplus"));
    assert_eq!(map.tile_size, Some([Static(16), Static(16)]));
    let reader = graph.iter().find_map(|n| n.as_any().downcast_ref::<AddressReader>()).unwrap();
    assert_eq!(compiler::compiler::df::operators::linear_address_reader_tile_count(
        &reader.out_shape_tiled, 1), 6);
    let graph = compiler::compiler::passes::rewrites::exp_taylor_pass::ExpToTaylorPass::run(graph);
    let mut builder = dam::simulation::ProgramBuilder::default();
    attach_prepack_df_simulation(&mut builder, &graph, PrepackDfSimConfig::default()).unwrap();
    assert!(run_prepack_df_simulation(builder).unwrap().is_some());
}

#[test]
#[should_panic(expected = "Softplus hardware lowering is not implemented")]
fn softplus_cannot_silently_codegen_as_unknown_opcode() {
    use compiler::compiler::{graph::nodes::Map, passes::config_gen::config::opcode_tok};
    let graph = compiler::simple_step_perf_parser::parse_to_nodes_graph(&softplus_program());
    let map = graph.iter().find_map(|n| n.as_any().downcast_ref::<Map>()).unwrap();
    opcode_tok(&map.func.operations[0].0);
}

#[test]
fn taylor_pass_lowers_softplus_preserving_shape_and_context() {
    use compiler::{simple_step_perf_parser::parse_to_nodes_graph,
        compiler::{graph::nodes::Map, passes::{rewrites::exp_taylor_pass::ExpToTaylorPass,
            config_gen::config::opcode_tok}}};
    let graph = parse_to_nodes_graph(&softplus_program());
    let source = graph.iter().find_map(|n| n.as_any().downcast_ref::<Map>()).unwrap();
    let shape = source.tile_size.clone();
    let graph = ExpToTaylorPass::run(graph);
    let maps: Vec<_> = graph.iter().filter_map(|n| n.as_any().downcast_ref::<Map>()).collect();
    assert!(maps.len() > 1, "Softplus must expand into elementary arithmetic");
    for map in maps {
        assert!(!format!("{:?}", map.func.operations).contains("Softplus"));
        assert_eq!(map.tile_size, shape);
        assert_ne!(opcode_tok(&map.func.operations[0].0), "UNKNOWN_OP");
    }
}

#[test]
fn softplus_taylor_polynomial_and_metadata() {
    use std::collections::HashMap;
    use compiler::{simple_step_perf_parser::parse_to_nodes_graph,
        compiler::{graph::{nodes::{Map, Broadcast, Node}, function::{BaseOp, Operation, Value}},
        passes::rewrites::exp_taylor_pass::ExpToTaylorPass}};
    let graph = parse_to_nodes_graph(&softplus_program());
    let mut original = graph.iter().find_map(|n| n.as_any().downcast_ref::<Map>()).unwrap().clone();
    original.meta.context = Some(7);
    let input = original.inputs[0];
    let output = original.output;
    let shape = original.tile_size.clone();
    let lowered = ExpToTaylorPass::run(vec![Box::new(original) as Box<dyn Node>]);
    for node in &lowered {
        assert_eq!(node.get_meta().context, Some(7));
        assert_eq!(node.get_tile_size(), shape);
    }
    for x in [-0.25_f64, 0.0, 0.25, -2.0, 2.0] {
        let mut values = HashMap::from([(input, x)]);
        for node in &lowered {
            if let Some(b) = node.as_any().downcast_ref::<Broadcast>() {
                for channel in &b.outputs { values.insert(*channel, values[&b.input]); }
            } else if let Some(m) = node.as_any().downcast_ref::<Map>() {
                let value = |base: &BaseOp| match base {
                    BaseOp::Variable(i, _) => values[&m.inputs[*i]],
                    BaseOp::Constant(Value::Float(c)) => *c as f64,
                    other => panic!("unexpected operand {other:?}"),
                };
                let y = match &m.func.operations[0].0 {
                    Operation::Add(a,b) => value(a)+value(b),
                    Operation::Mul(a,b) => value(a)*value(b),
                    other => panic!("unexpected Taylor operation {other:?}"),
                };
                values.insert(m.output, y);
            } else { panic!("unexpected Taylor node"); }
        }
        let y = values[&output];
        assert!((y - (std::f64::consts::LN_2+x/2.0+x*x/8.0)).abs() < 1e-7);
        if x.abs() <= 0.25 { assert!((y-x.exp().ln_1p()).abs() < 3e-5); }
    }
}
