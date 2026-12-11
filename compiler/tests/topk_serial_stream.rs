use compiler::compiler::graph::function::Operation;
use compiler::compiler::graph::nodes::Map;
use compiler::compiler::passes::config_gen::bsv::emit_compute_union;
use compiler::compiler::passes::config_gen::config::{opcode_tok, ComputeCfg};
use compiler::compiler::passes::downtiler::Downtiler;
use compiler::proto_driver::proto_headers::step_perf_ir_proto as ir;
use compiler::step_perf_parser::parse_to_nodes_graph;

fn f32_dtype(r: u32, c: u32) -> ir::DataType {
    ir::DataType {
        r#type: Some(ir::data_type::Type::F32(ir::F32 {
            row_size: Some(ir::f32::RowSize::RowStatic(r)),
            col_size: Some(ir::f32::ColSize::ColStatic(c)),
        })),
    }
}

fn u64_dtype() -> ir::DataType {
    ir::DataType {
        r#type: Some(ir::data_type::Type::U64(ir::U64 {
            row_size: Some(ir::u64::RowSize::RowStatic(1)),
            col_size: Some(ir::u64::ColSize::ColStatic(1)),
        })),
    }
}

#[test]
fn topk_serial_stream_rank1_lowers_and_emits_bit31_config() {
    use ir::operation::OpType;
    let op = |id, op_type| ir::Operation {
        id,
        op_type: Some(op_type),
        ..Default::default()
    };
    let in_dtype = f32_dtype(16, 64);
    let out_dtype = u64_dtype();
    let graph_proto = ir::ProgramGraph {
        name: "topk_serial_stream_test".into(),
        phases: vec![],
        operators: vec![
            op(
                1,
                OpType::LinearOffChipLoad(ir::LinearOffChipLoad {
                    tensor_shape_tiled: vec![4],
                    stride: vec![1],
                    out_shape_tiled: vec![4],
                    tile_row: 16,
                    tile_col: 64,
                    n_byte: 4,
                    par_dispatch: 1,
                    dtype: Some(in_dtype.clone()),
                    ..Default::default()
                }),
            ),
            op(
                2,
                OpType::Topk(ir::TopK {
                    input_id: 1,
                    rank: 1,
                    k: 2048,
                    width: 0,
                    input_dtype: Some(in_dtype),
                    output_dtype: Some(out_dtype.clone()),
                    mock_file: Some(7),
                    ..Default::default()
                }),
            ),
            op(
                3,
                OpType::OffChipStore(ir::OffChipStore {
                    input_id: 2,
                    tile_row: 1,
                    tile_col: 1,
                    par_dispatch: 1,
                    dtype: Some(out_dtype),
                    ..Default::default()
                }),
            ),
        ],
    };

    let parsed = parse_to_nodes_graph(&graph_proto);
    let downtiled = Downtiler::downtile(parsed, 16);
    let topk_map = downtiled
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Map>())
        .find(|m| matches!(m.func.operations.first(), Some((Operation::TopKMultihot { .. }, _))))
        .expect("downtiled TopK Map node");

    match &topk_map.func.operations[0].0 {
        Operation::TopKMultihot { k, rank, serial_stream, mock_file, .. } => {
            assert_eq!(*k, 2048);
            assert_eq!(*rank, 3, "logical rank 1 + 2 physical tile axes = 3");
            assert!(*serial_stream);
            assert_eq!(*mock_file, Some(7));
        }
        other => panic!("unexpected op: {other:?}"),
    }

    let cfg = ComputeCfg::TopK {
        input_idx: 0,
        output_idx: 1,
        k: 2048,
        width: 0,
        rank: 3,
        serial_stream: true,
        mock_file: Some(7),
    };
    let emitted = emit_compute_union(&cfg);
    assert!(emitted.contains("opc: TOPK_MULTIHOT"), "{emitted}");
    assert!(emitted.contains("32'hb81d0800"), "{emitted}");
}

#[test]
fn log_and_mask_col_lower_to_bf16_opcodes() {
    use ir::elemto_elem_func::ElemElemFn;
    use ir::operation::OpType;
    let dtype = f32_dtype(16, 16);
    let idx_dtype = u64_dtype();
    let op = |id, op_type| ir::Operation {
        id,
        op_type: Some(op_type),
        ..Default::default()
    };

    let graph_proto = ir::ProgramGraph {
        name: "log_mask_col_test".into(),
        phases: vec![],
        operators: vec![
            op(
                1,
                OpType::LinearOffChipLoad(ir::LinearOffChipLoad {
                    tensor_shape_tiled: vec![2],
                    stride: vec![1],
                    out_shape_tiled: vec![2],
                    tile_row: 16,
                    tile_col: 16,
                    n_byte: 4,
                    par_dispatch: 1,
                    dtype: Some(dtype.clone()),
                    ..Default::default()
                }),
            ),
            op(
                2,
                OpType::Unarymap(ir::UnaryMap {
                    input_id: 1,
                    func: Some(ir::ElemtoElemFunc { elem_elem_fn: Some(ElemElemFn::Log(ir::Log {})) }),
                    dtype_a: Some(dtype.clone()),
                    dtype_b: Some(dtype.clone()),
                    compute_bw: 256,
                    ..Default::default()
                }),
            ),
            op(
                3,
                OpType::OffChipStore(ir::OffChipStore {
                    input_id: 2,
                    tile_row: 16,
                    tile_col: 16,
                    par_dispatch: 1,
                    dtype: Some(dtype.clone()),
                    ..Default::default()
                }),
            ),
            op(
                4,
                OpType::LinearOffChipLoad(ir::LinearOffChipLoad {
                    tensor_shape_tiled: vec![2],
                    stride: vec![1],
                    out_shape_tiled: vec![2],
                    tile_row: 1,
                    tile_col: 1,
                    n_byte: 8,
                    par_dispatch: 1,
                    dtype: Some(idx_dtype.clone()),
                    ..Default::default()
                }),
            ),
            op(
                5,
                OpType::Unarymap(ir::UnaryMap {
                    input_id: 4,
                    func: Some(ir::ElemtoElemFunc {
                        elem_elem_fn: Some(ElemElemFn::MaskCol(ir::MaskCol { row: 16, col: 16 })),
                    }),
                    dtype_a: Some(idx_dtype),
                    dtype_b: Some(dtype.clone()),
                    compute_bw: 256,
                    ..Default::default()
                }),
            ),
            op(
                6,
                OpType::OffChipStore(ir::OffChipStore {
                    input_id: 5,
                    tile_row: 16,
                    tile_col: 16,
                    par_dispatch: 1,
                    dtype: Some(dtype),
                    ..Default::default()
                }),
            ),
        ],
    };

    let parsed = parse_to_nodes_graph(&graph_proto);
    let opcodes: Vec<&str> = parsed
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<Map>())
        .map(|m| opcode_tok(&m.func.operations[0].0))
        .collect();
    assert_eq!(opcodes, vec!["LOG_BF16", "MASK_COL_BF16"]);
}
