use std::collections::HashMap;

use compiler::compiler::{
    elasticy::configs::RetileOpMode,
    graph::{
        function::{BaseOp, Operation, TypelessFunction, ValueType},
        nodetype::{NodeType, NodeTypeVisitor},
        nodes::{self, Node},
        tile::SymTileDim,
    },
    passes::{
        config_gen::config::{collect_compute_cfg_for_group, collect_pmu_cfg_for_group, PMUCfg},
        downtiler::Downtiler,
    },
    scalar::Scalar,
};
use dam::channel::ChannelID;

fn hw_tile() -> [SymTileDim; 2] {
    [SymTileDim::Static(16), SymTileDim::Static(16)]
}

#[test]
fn masked_retile_streamify_does_not_panic_in_pmu_codegen_and_unmasked_skipped_in_compute() {
    let in_ch = ChannelID::new();
    let out_ch = ChannelID::new();
    let mask_ch = ChannelID::new();

    let masked_rs = nodes::RetileStreamify::new_with_tile_size(
        in_ch,
        out_ch,
        true,
        Some(mask_ch),
        hw_tile(),
    );
    let masked_trs = nodes::TiledRetileStreamify::new_with_tile_size(
        in_ch,
        out_ch,
        true,
        4,
        Some(mask_ch),
        hw_tile(),
    );
    let unmasked_rs = nodes::RetileStreamify::new_with_tile_size(in_ch, out_ch, true, None, hw_tile());
    let unmasked_trs =
        nodes::TiledRetileStreamify::new_with_tile_size(in_ch, out_ch, false, 4, None, hw_tile());
    let accum = nodes::AccumRetile::new(in_ch, out_ch, 1, 16, nodes::AccumRetileAxis::Row);

    let in_lane = HashMap::from([(in_ch, 0), (mask_ch, 1)]);
    let ch_k = HashMap::from([(out_ch, 0)]);

    let masked_nodes: Vec<Box<dyn Node>> = vec![Box::new(masked_rs), Box::new(masked_trs)];
    let pmu_cfgs = collect_pmu_cfg_for_group(&masked_nodes, &[0, 1], &ch_k, &in_lane, 0);
    assert!(pmu_cfgs.is_empty(), "masked retile nodes must be skipped by PMU codegen");

    let unmasked_nodes: Vec<Box<dyn Node>> =
        vec![Box::new(unmasked_rs), Box::new(unmasked_trs), Box::new(accum)];
    let compute_cfgs = collect_compute_cfg_for_group(&unmasked_nodes, &[0, 1, 2], &ch_k, &in_lane);
    assert!(
        compute_cfgs.is_empty(),
        "AccumRetile and unmasked RetileStreamify/TiledRetileStreamify must be skipped by compute codegen"
    );
}

#[test]
fn bufferize_retile_lowering_respects_row_t_st_and_chunk_size_guards() {
    // 1. RetileRow without t_st flags and no sub-16 reshape -> RetileTranspose
    let (data_in, data_out, tok_loop) = (ChannelID::new(), ChannelID::new(), ChannelID::new());
    let mut ok_buf = nodes::Bufferize::new_with_tile_size(data_in, tok_loop, 2, hw_tile());
    ok_buf.token_requests = vec![tok_loop];
    ok_buf.data_outputs = vec![data_out];
    ok_buf.accum_rank = Some(4);
    ok_buf.accum_fn = Some(nodes::BufferizeAccumFn::RetileRow);
    let ok_id = ok_buf.get_id();
    let in_lane = HashMap::from([(data_in, 0)]);
    let ch_k = HashMap::from([(data_out, 1)]);
    let m = collect_pmu_cfg_for_group(&vec![Box::new(ok_buf)], &[0], &ch_k, &in_lane, 0);
    assert!(matches!(
        m.get(&ok_id),
        Some(PMUCfg::RetileTranspose {
            mode: RetileOpMode::RetileAccumRows,
            in_granularity: 1,
            out_granularity: 16,
            rank: 4,
            ..
        })
    ));

    // 2. RetileCol -> stays Bufferize
    let (data_in, data_out, tok_loop) = (ChannelID::new(), ChannelID::new(), ChannelID::new());
    let mut col_buf = nodes::Bufferize::new_with_tile_size(data_in, tok_loop, 2, hw_tile());
    col_buf.token_requests = vec![tok_loop];
    col_buf.data_outputs = vec![data_out];
    col_buf.accum_rank = Some(3);
    col_buf.accum_fn = Some(nodes::BufferizeAccumFn::RetileCol);
    let col_id = col_buf.get_id();
    let in_lane = HashMap::from([(data_in, 0)]);
    let ch_k = HashMap::from([(data_out, 1)]);
    let m = collect_pmu_cfg_for_group(&vec![Box::new(col_buf)], &[0], &ch_k, &in_lane, 0);
    assert!(matches!(m.get(&col_id), Some(PMUCfg::Bufferize { .. })));

    // 3. RetileRow with accum_reduces_t_st_level -> stays Bufferize
    let (data_in, data_out, tok_loop) = (ChannelID::new(), ChannelID::new(), ChannelID::new());
    let mut tst_buf = nodes::Bufferize::new_with_tile_size(data_in, tok_loop, 2, hw_tile());
    tst_buf.token_requests = vec![tok_loop];
    tst_buf.data_outputs = vec![data_out];
    tst_buf.accum_rank = Some(4);
    tst_buf.accum_fn = Some(nodes::BufferizeAccumFn::RetileRow);
    tst_buf.accum_reduces_t_st_level = true;
    let tst_id = tst_buf.get_id();
    let in_lane = HashMap::from([(data_in, 0)]);
    let ch_k = HashMap::from([(data_out, 1)]);
    let m = collect_pmu_cfg_for_group(&vec![Box::new(tst_buf)], &[0], &ch_k, &in_lane, 0);
    assert!(matches!(m.get(&tst_id), Some(PMUCfg::Bufferize { .. })));

    // 4. RetileRow fed by Reshape with chunk_size = 8 (!= 16) -> stays Bufferize
    let (src_in, reshape_out, data_out, tok_loop) = (
        ChannelID::new(),
        ChannelID::new(),
        ChannelID::new(),
        ChannelID::new(),
    );
    let reshape = nodes::Reshape::new_with_tile_size(
        src_in,
        reshape_out,
        None,
        vec![2],
        vec![8],
        None,
        hw_tile(),
    );
    let mut sub_buf = nodes::Bufferize::new_with_tile_size(reshape_out, tok_loop, 2, hw_tile());
    sub_buf.token_requests = vec![tok_loop];
    sub_buf.data_outputs = vec![data_out];
    sub_buf.accum_rank = Some(4);
    sub_buf.accum_fn = Some(nodes::BufferizeAccumFn::RetileRow);
    let sub_id = sub_buf.get_id();
    let in_lane = HashMap::from([(reshape_out, 0)]);
    let ch_k = HashMap::from([(data_out, 1)]);
    let all_nodes: Vec<Box<dyn Node>> = vec![Box::new(reshape), Box::new(sub_buf)];
    let m = collect_pmu_cfg_for_group(&all_nodes, &[1], &ch_k, &in_lane, 0);
    assert!(matches!(m.get(&sub_id), Some(PMUCfg::Bufferize { .. })));
}

#[test]
fn shuffle_packed_moe_rank_and_reblock_unblock() {
    let c_x = ChannelID::new();
    let c_idx1 = ChannelID::new();
    let c_sh1_out = ChannelID::new();
    let c_sh1_idx_out = ChannelID::new();
    let c_rpt_out = ChannelID::new();
    let c_w = ChannelID::new();
    let c_gemm_out = ChannelID::new();
    let c_idx2 = ChannelID::new();
    let c_sh2_out = ChannelID::new();
    let c_sh2_idx_out = ChannelID::new();

    let rd_x = nodes::AddressReader::new_with_tile_size(
        c_x,
        0,
        [SymTileDim::Static(1), SymTileDim::Static(2048)],
        vec![SymTileDim::Static(16), SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        false,
        Scalar::FP32(0.0),
    );
    let rd_w = nodes::AddressReader::new_with_tile_size(
        c_w,
        1,
        [SymTileDim::Static(16), SymTileDim::Static(2048)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        false,
        Scalar::FP32(0.0),
    );
    let sg1 = nodes::SelectGen::new_with_tile_size(
        c_idx1,
        2,
        [SymTileDim::Static(1), SymTileDim::Static(1)],
        vec![SymTileDim::Static(16)],
        true,
    );
    let sg2 = nodes::SelectGen::new_with_tile_size(
        c_idx2,
        3,
        [SymTileDim::Static(1), SymTileDim::Static(1)],
        vec![SymTileDim::Static(16)],
        true,
    );
    let sh1 = nodes::Shuffle::new(
        c_x,
        c_idx1,
        c_sh1_out,
        c_sh1_idx_out,
        1,
        8,
        [SymTileDim::Static(1), SymTileDim::Static(2048)],
    );
    let rpt = nodes::RepeatStatic::new_with_tile_size(
        c_sh1_out,
        2,
        c_rpt_out,
        [SymTileDim::Static(1), SymTileDim::Static(2048)],
    );
    let gemm = nodes::Map::new_with_tile_size(
        vec![c_rpt_out, c_w],
        c_gemm_out,
        TypelessFunction {
            operations: vec![(
                Operation::MatmulT(
                    BaseOp::Variable(0, ValueType::Float),
                    BaseOp::Variable(1, ValueType::Float),
                ),
                vec![0],
            )],
            n_inputs: 2,
            n_outputs: 1,
        },
        [SymTileDim::Static(16), SymTileDim::Static(16)],
    );
    let sh2 = nodes::Shuffle::new(
        c_gemm_out,
        c_idx2,
        c_sh2_out,
        c_sh2_idx_out,
        1,
        16,
        [SymTileDim::Static(1), SymTileDim::Static(2048)],
    );

    let lowered = Downtiler::downtile(
        vec![
            Box::new(rd_x),
            Box::new(rd_w),
            Box::new(sg1),
            Box::new(sg2),
            Box::new(sh1),
            Box::new(rpt),
            Box::new(gemm),
            Box::new(sh2),
        ],
        16,
    );

    assert!(lowered.iter().all(|n| !n.as_any().is::<nodes::RepeatStatic>()));
    let reblock = lowered
        .iter()
        .find_map(|n| n.as_any().downcast_ref::<nodes::RetileReblock>())
        .expect("expected RetileReblock");
    assert_eq!((reblock.rank, reblock.block_tiles, reblock.repeat_count), (2, 16, 2));

    let unblock = lowered
        .iter()
        .find_map(|n| n.as_any().downcast_ref::<nodes::RetileUnblock>())
        .expect("expected RetileUnblock");
    assert_eq!((unblock.rank, unblock.block_tiles), (2, 16));

    let shuffles: Vec<_> = lowered
        .iter()
        .filter_map(|n| n.as_any().downcast_ref::<nodes::Shuffle>())
        .collect();
    assert_eq!(shuffles.len(), 2);
    for s in &shuffles {
        assert_eq!(s.rank, 2);
        assert_eq!(s.get_tile_size(), Some(hw_tile()));
    }

    let mut nt = NodeTypeVisitor {};
    assert_eq!(*reblock.accept(&mut nt).downcast_ref::<NodeType>().unwrap(), NodeType::PMU);
    assert_eq!(*unblock.accept(&mut nt).downcast_ref::<NodeType>().unwrap(), NodeType::PMU);
}

#[test]
fn direct_split_subtile_gated_on_other_output_dimension() {
    // Single-column [16, 16] -> [8, 16] uses direct TiledRetileStreamify
    let (out_a, out_retile) = (ChannelID::new(), ChannelID::new());
    let a = nodes::AddressReader::new_with_tile_size(
        out_a,
        0,
        [SymTileDim::Static(16), SymTileDim::Static(16)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        false,
        Scalar::FP32(0.0),
    );
    let retile = nodes::RetileStreamify::new_with_tile_size(
        out_a,
        out_retile,
        true,
        None,
        [SymTileDim::Static(8), SymTileDim::Static(16)],
    );
    let graph = Downtiler::downtile(vec![Box::new(a), Box::new(retile)], 16);
    assert!(graph.iter().all(|n| !n.as_any().is::<nodes::Bufferize>()));
    let trs = graph
        .iter()
        .find_map(|n| n.as_any().downcast_ref::<nodes::TiledRetileStreamify>())
        .expect("expected direct TiledRetileStreamify for 16x16 -> 8x16");
    assert_eq!((trs.in_granularity, trs.out_granularity, trs.num_entries), (16, 8, 2));

    // Multi-column [16, 32] -> [8, 32] must NOT use direct_split_subtile (out_granularity > 1)
    let (out_b, out_retile_b) = (ChannelID::new(), ChannelID::new());
    let b = nodes::AddressReader::new_with_tile_size(
        out_b,
        0,
        [SymTileDim::Static(16), SymTileDim::Static(32)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        false,
        Scalar::FP32(0.0),
    );
    let retile_b = nodes::RetileStreamify::new_with_tile_size(
        out_b,
        out_retile_b,
        true,
        None,
        [SymTileDim::Static(8), SymTileDim::Static(32)],
    );
    let graph_b = Downtiler::downtile(vec![Box::new(b), Box::new(retile_b)], 16);
    assert!(
        graph_b
            .iter()
            .filter_map(|n| n.as_any().downcast_ref::<nodes::TiledRetileStreamify>())
            .all(|trs| trs.out_granularity <= 1),
        "multi-column [16, 32] -> [8, 32] must not emit direct_split_subtile with out_granularity > 1"
    );
}

#[test]
#[should_panic(expected = "exceeds UInt#(5) max 31")]
fn retile_transpose_rejects_in_granularity_over_31() {
    let (in_ch, out_ch) = (ChannelID::new(), ChannelID::new());
    let mut trs = nodes::TiledRetileStreamify::new_with_tile_size(in_ch, out_ch, true, 32, None, hw_tile());
    trs.in_granularity = 32;
    let in_lane = HashMap::from([(in_ch, 0)]);
    let ch_k = HashMap::from([(out_ch, 0)]);
    let _ = collect_pmu_cfg_for_group(&vec![Box::new(trs)], &[0], &ch_k, &in_lane, 0);
}

#[test]
#[should_panic(expected = "exceeds UInt#(16) max 65535")]
fn retile_transpose_rejects_repeat_count_over_u16() {
    let (in_ch, out_ch) = (ChannelID::new(), ChannelID::new());
    let rb = nodes::RetileReblock::new_with_tile_size(in_ch, out_ch, 2, 16, 65_536, hw_tile());
    let in_lane = HashMap::from([(in_ch, 0)]);
    let ch_k = HashMap::from([(out_ch, 0)]);
    let _ = collect_pmu_cfg_for_group(&vec![Box::new(rb)], &[0], &ch_k, &in_lane, 0);
}

#[test]
fn operator_dfsim_strips_token_self_loop_for_retile_transpose_bufferize() {
    let (data_in, data_out, tok_loop) = (ChannelID::new(), ChannelID::new(), ChannelID::new());
    let reader = nodes::AddressReader::new_with_tile_size(
        data_in,
        0,
        hw_tile(),
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        false,
        Scalar::FP32(0.0),
    );
    let mut buf = nodes::Bufferize::new_with_tile_size(data_in, tok_loop, 2, hw_tile());
    buf.token_requests = vec![tok_loop];
    buf.data_outputs = vec![data_out];
    buf.accum_rank = Some(4);
    buf.accum_fn = Some(nodes::BufferizeAccumFn::RetileRow);
    let buf_id = buf.get_id();
    let writer = nodes::AddressWriter::new_with_tile_size(
        data_out,
        1,
        hw_tile(),
        vec![SymTileDim::Static(1)],
        Scalar::FP32(0.0),
    );

    let graph: Vec<Box<dyn Node>> = vec![Box::new(reader), Box::new(buf), Box::new(writer)];
    let tmp_dir = std::env::temp_dir().join(format!(
        "operator_dfsim_retile_transpose_test_{}_{}",
        std::process::id(),
        buf_id
    ));
    let _ = std::fs::remove_dir_all(&tmp_dir);

    compiler::compiler::passes::config_gen::operator_dfsim::export(&graph, &tmp_dir, 16)
        .expect("operator_dfsim::export should succeed");

    let bsv = std::fs::read_to_string(tmp_dir.join("OperatorConfigs.bsv"))
        .expect("OperatorConfigs.bsv missing");
    assert!(
        bsv.contains("Tag_RetileTranspose"),
        "expected lowered Bufferize to emit Tag_RetileTranspose in OperatorConfigs.bsv"
    );

    let graph_json: serde_json::Value = serde_json::from_str(
        &std::fs::read_to_string(tmp_dir.join("graph.json")).expect("graph.json missing"),
    )
    .expect("valid graph.json");

    let nodes_arr = graph_json["nodes"].as_array().expect("nodes array");
    let buf_node = nodes_arr
        .iter()
        .find(|n| n["id"].as_u64() == Some(buf_id as u64))
        .expect("Bufferize node in graph.json");
    let buf_inputs = buf_node["inputs"].as_array().expect("inputs array");
    let buf_outputs = buf_node["outputs"].as_array().expect("outputs array");
    assert!(buf_inputs[0].is_u64(), "data input port 0 must remain connected");
    assert!(buf_inputs[1].is_null(), "token input port 1 must be stripped");
    assert!(buf_outputs[0].is_null(), "token output port 0 must be stripped");
    assert!(buf_outputs[1].is_u64(), "data output port 1 must remain connected");

    let links = graph_json["links"].as_array().expect("links array");
    assert_eq!(links.len(), 2, "expected only reader->buf and buf->writer links, got {links:?}");
    assert!(
        links.iter().all(|l| l["source"] != l["target"]),
        "dangling token self-loop link must not be emitted: {links:?}"
    );

    let _ = std::fs::remove_dir_all(&tmp_dir);
}

#[test]
fn shuffle_unpacked_1x2048_without_retile_boundary_scales_rank_by_2() {
    let c_x = ChannelID::new();
    let c_split = ChannelID::new();
    let c_idx = ChannelID::new();
    let c_sh_out = ChannelID::new();
    let c_sh_idx_out = ChannelID::new();

    let rd_x = nodes::AddressReader::new_with_tile_size(
        c_x,
        0,
        [SymTileDim::Static(16), SymTileDim::Static(2048)],
        vec![SymTileDim::Static(1), SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        vec![SymTileDim::Static(1)],
        false,
        Scalar::FP32(0.0),
    );
    let split = nodes::RetileStreamify::new_with_tile_size(
        c_x,
        c_split,
        true,
        None,
        [SymTileDim::Static(1), SymTileDim::Static(2048)],
    );
    let sg = nodes::SelectGen::new_with_tile_size(
        c_idx,
        1,
        [SymTileDim::Static(1), SymTileDim::Static(1)],
        vec![SymTileDim::Static(16)],
        true,
    );
    let sh = nodes::Shuffle::new(
        c_split,
        c_idx,
        c_sh_out,
        c_sh_idx_out,
        1,
        60,
        [SymTileDim::Static(1), SymTileDim::Static(2048)],
    );
    let pr_data = nodes::Printer::new_with_tile_size(
        c_sh_out,
        [SymTileDim::Static(1), SymTileDim::Static(2048)],
    );
    let pr_idx = nodes::Printer::new_with_tile_size(
        c_sh_idx_out,
        [SymTileDim::Static(1), SymTileDim::Static(1)],
    );

    let lowered = Downtiler::downtile(
        vec![
            Box::new(rd_x),
            Box::new(split),
            Box::new(sg),
            Box::new(sh),
            Box::new(pr_data),
            Box::new(pr_idx),
        ],
        16,
    );

    assert!(lowered.iter().all(|n| !n.as_any().is::<nodes::RetileReblock>()));
    assert!(lowered.iter().all(|n| !n.as_any().is::<nodes::RetileUnblock>()));
    let sh_low = lowered
        .iter()
        .find_map(|n| n.as_any().downcast_ref::<nodes::Shuffle>())
        .expect("expected lowered Shuffle");
    assert_eq!(sh_low.rank, 3);
    assert_eq!(sh_low.logical_rank, 1);
}
