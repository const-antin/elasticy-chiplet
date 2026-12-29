use bsv_runtime::{Commit, Fifo, Simulation};
use compiler::compiler::elasticy::configs::{
    ReconfigurableAnyConfig, ReconfigurableMemoryUnitConfig, RetileOpMode, RetileTransposeConfig,
};
use compiler::compiler::elasticy::elements::MemoryUnit;
use compiler::compiler::elasticy::fabric_builder::pmu_cfg_to_config;
use compiler::compiler::elasticy::groups::{
    Io3MetaPmu, Io3MetaPmuConfig, Pmu3MetaCompute, Pmu3MetaComputeConfig,
};
use compiler::compiler::elasticy::params::{NUM_PORTS, TILE_SIZE};
use compiler::compiler::elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, StreamID, Tile,
};
use compiler::compiler::passes::config_gen::config::PMUCfg;
use std::rc::Rc;

fn gid() -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id: 0,
            compute_type: ComputeType::PMU,
        },
        pid: 0,
    }
}

fn build(
    sim: &mut Simulation,
) -> (
    Rc<MemoryUnit>,
    Vec<Rc<Fifo<ChannelMessage>>>,
    Vec<Rc<Fifo<ChannelMessage>>>,
) {
    let inputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
    let outputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
    let mu = Rc::new(MemoryUnit::new(
        gid(),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
        sim.reg(true),
        inputs.clone(),
        outputs.clone(),
    ));
    sim.add_module(mu.clone());
    (mu, inputs, outputs)
}

#[test]
fn pmu_cfg_to_config_retile_transpose_and_group_wiring() {
    let cfg = pmu_cfg_to_config(&PMUCfg::RetileTranspose {
        data_input_idx: 0,
        data_output_idx: 1,
        mode: RetileOpMode::RetileSplitCols,
        in_granularity: TILE_SIZE as u32,
        out_granularity: 4,
        rank: 0,
        block_tiles: TILE_SIZE as u32,
        repeat_count: 1,
    });
    let rt_mem_cfg = match cfg {
        ReconfigurableAnyConfig::Pmu3MetaCompute(c) => match c.pmu1 {
            Some(ReconfigurableMemoryUnitConfig::RetileTranspose(rt)) => {
                assert_eq!(rt.mode, RetileOpMode::RetileSplitCols);
                assert_eq!(rt.data_input_idx, 0);
                assert_eq!(rt.data_output_idx, 1);
                assert_eq!(rt.in_granularity, TILE_SIZE);
                assert_eq!(rt.out_granularity, 4);
                assert_eq!(rt.rank, 0);
                assert_eq!(rt.block_tiles, TILE_SIZE);
                assert_eq!(rt.repeat_count, 1);
                ReconfigurableMemoryUnitConfig::RetileTranspose(rt)
            }
            other => panic!("expected RetileTranspose pmu1, got {other:?}"),
        },
        other => panic!("expected Pmu3MetaCompute, got {other:?}"),
    };

    let mut sim = Simulation::new();
    let pmu_grp = Pmu3MetaCompute::build(&mut sim);
    pmu_grp.set_config(Pmu3MetaComputeConfig {
        scan: None,
        id: StreamID {
            id: 1,
            compute_type: ComputeType::PMU,
        },
        targets: [None; NUM_PORTS],
        pmu1: Some(rt_mem_cfg.clone()),
        mu1: None,
        mu2: None,
        mu3: None,
        cu1: None,
        placement: None,
        order_index: 0,
    });

    let io_grp = Io3MetaPmu::build(&mut sim);
    io_grp.set_config(Io3MetaPmuConfig {
        id: StreamID {
            id: 2,
            compute_type: ComputeType::IO,
        },
        targets: [None; NUM_PORTS],
        io1: None,
        mu1: None,
        mu2: None,
        mu3: None,
        pmu1: Some(rt_mem_cfg),
        placement: None,
        order_index: 0,
    });
}

#[test]
fn retile_split_cols_slot_mode_transposes_and_sets_st_ge_2() {
    let mut sim = Simulation::new();
    let (mu, ins, outs) = build(&mut sim);
    let split_g_out = (TILE_SIZE / 4).max(1);
    let slices_per_tile = TILE_SIZE / split_g_out;
    mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
        RetileTransposeConfig {
            data_input_idx: 0,
            data_output_idx: 1,
            mode: RetileOpMode::RetileSplitCols,
            in_granularity: TILE_SIZE,
            out_granularity: split_g_out,
            rank: 0,
            block_tiles: TILE_SIZE,
            repeat_count: 1,
        },
    )));

    let input_sts = [1u8, 3u8];
    let mut msgs = Vec::new();
    for (t, &in_st) in input_sts.iter().enumerate() {
        let mut tile = Tile::zero();
        for r in 0..TILE_SIZE {
            for c in 0..TILE_SIZE {
                tile.vals[r * TILE_SIZE + c] = ((t << 8) | (r * TILE_SIZE + c)) as i64;
            }
        }
        msgs.push(ChannelMessage::inner(Data::Tile(tile), in_st, 0, 0, gid()));
    }
    msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

    let mut idx = 0usize;
    let mut out = Vec::new();
    for _ in 0..400 {
        if idx < msgs.len() && ins[0].not_full() {
            ins[0].enq(msgs[idx].clone());
            ins[0].commit();
            idx += 1;
        }
        if outs[1].not_empty() {
            let m = outs[1].first();
            outs[1].deq();
            outs[1].commit();
            let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
            out.push(m);
            if is_end {
                break;
            }
        }
        sim.run(1);
    }

    assert_eq!(out.len(), input_sts.len() * slices_per_tile + 1);
    for i in 0..(input_sts.len() * slices_per_tile) {
        let src_t = i / slices_per_tile;
        let slice = i % slices_per_tile;
        let last_slice = slice == slices_per_tile - 1;
        let exp_st = if last_slice { input_sts[src_t].max(2) } else { 2 };
        if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out[i].body {
            assert_eq!(*st, exp_st, "slice {i} st mismatch");
            for k in 0..split_g_out {
                let orig_c = slice * split_g_out + k;
                for orig_r in 0..TILE_SIZE {
                    let exp = ((src_t << 8) | (orig_r * TILE_SIZE + orig_c)) as i64;
                    assert_eq!(got.vals[k * TILE_SIZE + orig_r], exp);
                }
            }
        } else {
            panic!("unexpected split_cols msg at {i}");
        }
    }
    assert!(matches!(
        out.last().unwrap().body,
        ChannelMessageBody::Inner((_, _, 1, _))
    ));
}

#[test]
fn retile_accum2d_rank3_and_rank4_multi_col() {
    let mut sim = Simulation::new();
    let (mu, ins, outs) = build(&mut sim);
    let feed_and_drain = |sim: &mut Simulation, msgs: Vec<ChannelMessage>| -> Vec<ChannelMessage> {
        let mut idx = 0usize;
        let mut got = Vec::new();
        for _ in 0..1000 {
            if idx < msgs.len() && ins[0].not_full() {
                ins[0].enq(msgs[idx].clone());
                ins[0].commit();
                idx += 1;
            }
            if outs[1].not_empty() {
                let m = outs[1].first();
                outs[1].deq();
                outs[1].commit();
                let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
                got.push(m);
                if is_end {
                    return got;
                }
            }
            sim.run(1);
        }
        got
    };

    let g_in = if TILE_SIZE >= 4 { 4 } else { 1 };
    let groups_per_tile = TILE_SIZE / g_in;
    let n_cols = 2usize;
    mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
        RetileTransposeConfig {
            data_input_idx: 0,
            data_output_idx: 1,
            mode: RetileOpMode::RetileAccumRows,
            in_granularity: g_in,
            out_granularity: TILE_SIZE,
            rank: 3,
            block_tiles: TILE_SIZE,
            repeat_count: 1,
        },
    )));

    let mut msgs = Vec::new();
    for row_grp in 0..(groups_per_tile + 1) {
        for col in 0..n_cols {
            let mut tile = Tile::zero();
            for k in 0..g_in {
                for c in 0..TILE_SIZE {
                    tile.vals[k * TILE_SIZE + c] =
                        (((row_grp * g_in + k) << 8) | (col << 4) | c) as i64;
                }
            }
            let st = if col == n_cols - 1 {
                if row_grp == groups_per_tile { 3 } else { 2 }
            } else {
                0
            };
            msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
        }
    }
    msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

    let out = feed_and_drain(&mut sim, msgs);
    assert_eq!(out.len(), 2 * n_cols + 1);
    for batch in 0..2 {
        let valid_rows = if batch == 0 { TILE_SIZE } else { g_in };
        let base_row = batch * TILE_SIZE;
        for col in 0..n_cols {
            let idx = batch * n_cols + col;
            let exp_st = if col == n_cols - 1 {
                if batch == 1 { 2 } else { 0 }
            } else {
                0
            };
            if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out[idx].body {
                assert_eq!(*st, exp_st, "accum2d rank3 batch={batch} col={col}");
                for r in 0..TILE_SIZE {
                    for c in 0..TILE_SIZE {
                        let exp = if r < valid_rows {
                            (((base_row + r) << 8) | (col << 4) | c) as i64
                        } else {
                            0
                        };
                        assert_eq!(got.vals[r * TILE_SIZE + c], exp);
                    }
                }
            } else {
                panic!("unexpected accum2d rank3 msg at {idx}");
            }
        }
    }

    mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
        RetileTransposeConfig {
            data_input_idx: 0,
            data_output_idx: 1,
            mode: RetileOpMode::RetileAccumRows,
            in_granularity: g_in,
            out_granularity: g_in,
            rank: 4,
            block_tiles: TILE_SIZE,
            repeat_count: 1,
        },
    )));
    let mut msgs4 = Vec::new();
    for (batch, &end_st) in [2u8, 3u8, 4u8].iter().enumerate() {
        for col in 0..n_cols {
            let mut tile = Tile::zero();
            tile.vals[0] = (batch * 10 + col) as i64;
            let st = if col == n_cols - 1 { end_st } else { 0 };
            msgs4.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
        }
    }
    msgs4.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));
    let out4 = feed_and_drain(&mut sim, msgs4);
    assert_eq!(out4.len(), 3 * n_cols + 1);
    let exp_batch_sts = [0u8, 3u8, 3u8];
    for (batch, &exp_last_st) in exp_batch_sts.iter().enumerate() {
        for col in 0..n_cols {
            let idx = batch * n_cols + col;
            let exp_st = if col == n_cols - 1 { exp_last_st } else { 0 };
            if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out4[idx].body {
                assert_eq!(*st, exp_st, "accum2d rank4 batch={batch} col={col}");
                assert_eq!(got.vals[0], (batch * 10 + col) as i64);
            } else {
                panic!("unexpected accum2d rank4 msg at {idx}");
            }
        }
    }
}

#[test]
fn retile_split2d_rank0_multi_col_row_order_and_st() {
    let mut sim = Simulation::new();
    let (mu, ins, outs) = build(&mut sim);
    let g_in = (TILE_SIZE / 2).max(1);
    let n_cols = 2usize;
    mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
        RetileTransposeConfig {
            data_input_idx: 0,
            data_output_idx: 1,
            mode: RetileOpMode::RetileSplitRows,
            in_granularity: g_in,
            out_granularity: 1,
            rank: 0,
            block_tiles: TILE_SIZE,
            repeat_count: 1,
        },
    )));

    let row_end_sts = [1u8, 3u8];
    let mut msgs = Vec::new();
    for (tr, &end_st) in row_end_sts.iter().enumerate() {
        for col in 0..n_cols {
            let mut tile = Tile::zero();
            for r in 0..g_in {
                for c in 0..TILE_SIZE {
                    tile.vals[r * TILE_SIZE + c] =
                        ((tr << 10) | (col << 8) | (r * TILE_SIZE + c)) as i64;
                }
            }
            let st = if col == n_cols - 1 { end_st } else { 0 };
            msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
        }
    }
    msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

    let mut idx = 0usize;
    let mut out = Vec::new();
    for _ in 0..1000 {
        if idx < msgs.len() && ins[0].not_full() {
            ins[0].enq(msgs[idx].clone());
            ins[0].commit();
            idx += 1;
        }
        if outs[1].not_empty() {
            let m = outs[1].first();
            outs[1].deq();
            outs[1].commit();
            let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
            out.push(m);
            if is_end {
                break;
            }
        }
        sim.run(1);
    }

    assert_eq!(out.len(), row_end_sts.len() * g_in * n_cols + 1);
    let mut pos = 0usize;
    for (tr, &end_st) in row_end_sts.iter().enumerate() {
        for r in 0..g_in {
            let last_row = r == g_in - 1;
            for col in 0..n_cols {
                let last_col = col == n_cols - 1;
                let exp_st = if last_col {
                    if last_row { end_st } else { end_st.min(2) }
                } else {
                    0
                };
                if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out[pos].body {
                    assert_eq!(*st, exp_st, "split2d tr={tr} r={r} col={col}");
                    for c in 0..TILE_SIZE {
                        let exp = ((tr << 10) | (col << 8) | (r * TILE_SIZE + c)) as i64;
                        assert_eq!(got.vals[c], exp);
                    }
                    for rr in 1..TILE_SIZE {
                        for c in 0..TILE_SIZE {
                            assert_eq!(got.vals[rr * TILE_SIZE + c], 0);
                        }
                    }
                } else {
                    panic!("unexpected split2d msg at {pos}");
                }
                pos += 1;
            }
        }
    }
    assert!(matches!(
        out.last().unwrap().body,
        ChannelMessageBody::Inner((_, _, 1, _))
    ));
}

#[test]
fn retile_mem_stage_ragged_partial_batch_end_token_no_panic() {
    let mut sim = Simulation::new();
    let (mu, ins, outs) = build(&mut sim);
    mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
        RetileTransposeConfig {
            data_input_idx: 0,
            data_output_idx: 1,
            mode: RetileOpMode::RetileReblock,
            in_granularity: TILE_SIZE,
            out_granularity: TILE_SIZE,
            rank: 2,
            block_tiles: TILE_SIZE,
            repeat_count: 1,
        },
    )));

    let mut msgs = Vec::new();
    for (i, st) in [0u8, 0, 1, 0].into_iter().enumerate() {
        let mut tile = Tile::zero();
        tile.vals[0] = (i + 1) as i64;
        msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
    }
    msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

    let mut idx = 0usize;
    let mut saw_end = false;
    for _ in 0..1000 {
        if idx < msgs.len() && ins[0].not_full() {
            ins[0].enq(msgs[idx].clone());
            ins[0].commit();
            idx += 1;
        }
        if outs[1].not_empty() {
            let m = outs[1].first();
            outs[1].deq();
            outs[1].commit();
            if matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _))) {
                saw_end = true;
                break;
            }
        }
        sim.run(1);
    }
    assert!(saw_end);
}

fn run_retile_unblock_chunked_case(n_tok: usize, b_cnt: usize) {
    let mut sim = Simulation::new();
    let (mu, ins, outs) = build(&mut sim);
    mu.reconfigure_mem(Some(ReconfigurableMemoryUnitConfig::RetileTranspose(
        RetileTransposeConfig {
            data_input_idx: 0,
            data_output_idx: 1,
            mode: RetileOpMode::RetileUnblock,
            in_granularity: TILE_SIZE,
            out_granularity: TILE_SIZE,
            rank: 2,
            block_tiles: TILE_SIZE,
            repeat_count: 1,
        },
    )));

    let mut msgs = Vec::new();
    for b in 0..b_cnt {
        for t in 0..n_tok {
            let mut tile = Tile::zero();
            for r in 0..TILE_SIZE {
                for c in 0..TILE_SIZE {
                    tile.vals[r * TILE_SIZE + c] =
                        ((b as i64) << 16) | ((t as i64) << 8) | ((r * TILE_SIZE + c) as i64);
                }
            }
            let st = if t + 1 == n_tok {
                if b + 1 == b_cnt { 2 } else { 1 }
            } else {
                0
            };
            msgs.push(ChannelMessage::inner(Data::Tile(tile), st, 0, 0, gid()));
        }
    }
    msgs.push(ChannelMessage::inner(Data::Tile(Tile::zero()), 0, 1, 0, gid()));

    let mut idx = 0usize;
    let mut out = Vec::new();
    for _ in 0..2000 {
        if idx < msgs.len() && ins[0].not_full() {
            ins[0].enq(msgs[idx].clone());
            ins[0].commit();
            idx += 1;
        }
        if outs[1].not_empty() {
            let m = outs[1].first();
            outs[1].deq();
            outs[1].commit();
            let is_end = matches!(m.body, ChannelMessageBody::Inner((_, _, 1, _)));
            out.push(m);
            if is_end {
                break;
            }
        }
        sim.run(1);
    }

    let n_chunks = n_tok.div_ceil(TILE_SIZE);
    let expected_data_beats = b_cnt * n_chunks * TILE_SIZE;
    assert_eq!(
        out.len(),
        expected_data_beats + 1,
        "RetileUnblock n_tok={n_tok} b_cnt={b_cnt}: expected {expected_data_beats} data beats + end"
    );

    let mut pos = 0usize;
    for b in 0..b_cnt {
        for chunk in 0..n_chunks {
            let chunk_start = chunk * TILE_SIZE;
            let chunk_len = (n_tok - chunk_start).min(TILE_SIZE);
            let is_last_chunk_of_batch = b + 1 == b_cnt && chunk + 1 == n_chunks;
            for r in 0..TILE_SIZE {
                let exp_st = if r + 1 == TILE_SIZE {
                    if is_last_chunk_of_batch { 2 } else { 1 }
                } else {
                    0
                };
                if let ChannelMessageBody::Inner((Data::Tile(got), st, 0, _)) = &out[pos].body {
                    assert_eq!(
                        *st, exp_st,
                        "n_tok={n_tok} b={b} chunk={chunk} r={r} st mismatch"
                    );
                    for k in 0..TILE_SIZE {
                        for c in 0..TILE_SIZE {
                            let exp = if k < chunk_len {
                                let t = chunk_start + k;
                                ((b as i64) << 16)
                                    | ((t as i64) << 8)
                                    | ((r * TILE_SIZE + c) as i64)
                            } else {
                                0
                            };
                            assert_eq!(
                                got.vals[k * TILE_SIZE + c],
                                exp,
                                "n_tok={n_tok} b={b} chunk={chunk} r={r} k={k} c={c} data mismatch"
                            );
                        }
                    }
                } else {
                    panic!("unexpected RetileUnblock msg at pos={pos}");
                }
                pos += 1;
            }
        }
    }
    assert!(matches!(
        out.last().unwrap().body,
        ChannelMessageBody::Inner((_, _, 1, _))
    ));
}

#[test]
fn retile_unblock_chunks_over_16_and_32_tokens() {
    run_retile_unblock_chunked_case(20, 2);
    run_retile_unblock_chunked_case(40, 2);
}
