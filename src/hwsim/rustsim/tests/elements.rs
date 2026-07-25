//! Tests for additional operators/elements: MatmulUnit (BinaryMap matmul) and
//! MetaUnit Rotate (round-robin demux).

use std::rc::Rc;

use bsv_runtime::{Commit, Fifo, Simulation};
use elasticy::configs::{
    AccumRetileConfig, BinaryMapConfig, EagerMergeConfig, ExpandRefConfig, Opcode,
    ParallelSyncConfig, ParallelizeConfig, PartitionConfig, PromoteOuterConfig, ReassembleConfig,
    ReconfigurableMatmulUnitConfig as MmCfg, ReconfigurableMetaUnitConfig as Mu, RepeatRefConfig,
    ReshapeConfig, RotateConfig, ThresholdConfig, TiledReshapeConfig, TiledRetileStreamifyConfig,
};
use elasticy::elements::{MatmulGemmState, MatmulUnit, MetaUnit, MetaUnitExtra};
use elasticy::params::{NUM_PORTS, NUM_THREADS};
use elasticy::types::{
    matmul_t_tile, ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, StreamID,
    Tile,
};

fn gid() -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id: 0,
            compute_type: ComputeType::MMU,
        },
        pid: 0,
    }
}

fn fifos(sim: &mut Simulation) -> Vec<Rc<Fifo<ChannelMessage>>> {
    (0..NUM_PORTS).map(|_| sim.fifo()).collect()
}

#[test]
fn matmul_unit_binarymap_computes_matmul() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs = fifos(&mut sim);
    let gemm = MatmulGemmState::new(&mut sim);
    let mm = Rc::new(MatmulUnit::new(
        sim.reg_bank::<bool, NUM_THREADS>(true),
        ins.clone(),
        outs.clone(),
        gemm,
    ));
    mm.reconfigure(Some(MmCfg::BinaryMap(BinaryMapConfig {
        opc: Opcode::MatmulTBf16,
        input_idx: [0, 1],
        output_idx: 0,
    })));
    sim.add_module(mm);

    let a = Tile::from_scalar(1);
    let b = Tile::from_scalar(1);
    ins[0].enq(ChannelMessage::inner(Data::Tile(a.clone()), 0, 1, 0, gid()));
    ins[1].enq(ChannelMessage::inner(Data::Tile(b.clone()), 0, 1, 0, gid()));
    ins[0].commit();
    ins[1].commit();

    sim.run(5);
    assert!(outs[0].not_empty());
    match &outs[0].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
            assert_eq!(*t, matmul_t_tile(&a, &b));
            assert_eq!(*end, 1);
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn meta_rotate_alternates_outputs() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs = fifos(&mut sim);
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::Rotate(RotateConfig {
        input_idx: 0,
        output_idx: [0, 1],
    })));
    sim.add_module(mu);

    for i in 0..2u8 {
        // Send two distinct elements.
        ins[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(i as i64)),
            i,
            0,
            0,
            gid(),
        ));
        ins[0].commit();
        sim.run(2);
    }
    sim.run(4);

    assert!(outs[0].not_empty(), "first element to output 0");
    assert!(outs[1].not_empty(), "second element to output 1");
    // First element had stop token 0; second had stop token 1.
    if let ChannelMessageBody::Inner((_, st0, _, _)) = &outs[0].first().body {
        assert_eq!(*st0, 0);
    }
    if let ChannelMessageBody::Inner((_, st1, _, _)) = &outs[1].first().body {
        assert_eq!(*st1, 1);
    }
}

#[test]
fn expand_ref_replays_data_until_ref_reaches_rank() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::ExpandRef(ExpandRefConfig {
        input_data: 0,
        input_ref: 1,
        output_idx: 0,
        rank: 2,
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(7)),
        0,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    for st in 0..3u8 {
        let end = if st == 2 { 1 } else { 0 };
        ins[1].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(st as i64)),
            st,
            end,
            0,
            gid(),
        ));
        ins[1].commit();
        sim.run(3);
    }

    assert_eq!(outs[0].len(), 3, "one output beat per ref-stream tick");
    assert!(
        ins[0].is_empty(),
        "data element consumed once ref reached rank"
    );
}

#[test]
fn repeat_ref_drops_below_rank_repeats_at_rank_and_finishes_above() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::RepeatRef(RepeatRefConfig {
        input_data: 0,
        input_ref: 1,
        output_idx: 0,
        rank: 1,
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(9)),
        3,
        1,
        0,
        gid(),
    ));
    ins[0].commit();
    // ref_st = 0 (< rank=1): dropped, no output.
    ins[1].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(0)),
        0,
        0,
        0,
        gid(),
    ));
    ins[1].commit();
    sim.run(3);
    assert_eq!(outs[0].len(), 0, "below-rank ref tick is dropped");
    assert!(ins[0].not_empty(), "data element still held");

    // ref_st = 1 (== rank): one zeroed repeat beat, data still held.
    ins[1].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(1)),
        1,
        0,
        0,
        gid(),
    ));
    ins[1].commit();
    sim.run(3);
    assert_eq!(
        outs[0].len(),
        1,
        "rank-tick produces exactly one repeat beat"
    );
    assert!(
        ins[0].not_empty(),
        "data element still held after the == branch"
    );

    // ref_st = 2 (> rank): final repeat, both inputs consumed.
    ins[1].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(2)),
        2,
        0,
        0,
        gid(),
    ));
    ins[1].commit();
    sim.run(3);
    assert_eq!(outs[0].len(), 2, "the > branch adds the final repeat beat");
    assert!(ins[0].is_empty(), "data element finally consumed");
}

#[test]
fn promote_outer_promotes_and_drains_both_on_end_token_sentinel() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::PromoteOuter(PromoteOuterConfig {
        input_idx: [0, 1],
        output_idx: 0,
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(5)),
        0,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    ins[1].enq(ChannelMessage::inner(Data::EndToken, 0, 1, 0, gid()));
    ins[1].commit();
    sim.run(3);

    assert_eq!(outs[0].len(), 1);
    match &outs[0].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) => {
            assert_eq!(t.vals[0], 5);
            assert_eq!(
                *st, 1,
                "stop token promoted by the EndToken sentinel branch"
            );
            assert_eq!(
                *end, 1,
                "end token taken from the side that held the sentinel"
            );
        }
        other => panic!("unexpected: {other:?}"),
    }
    assert!(
        ins[0].is_empty() && ins[1].is_empty(),
        "both inputs drained together"
    );
}

#[test]
fn reassemble_routes_by_first_set_selector_bit() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::Reassemble(ReassembleConfig {
        input_idx: [Some(1), Some(2), None, None],
        sel_fifo_idx: 0,
        output_idx: 0,
        num_inputs: 2,
        idx_lo: 0,
        idx_hi: 2,
        partition_indices: [1, 0, 0, 0],
    })));
    sim.add_module(mu);

    ins[1].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(11)),
        0,
        0,
        0,
        gid(),
    ));
    ins[1].commit();
    ins[2].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(22)),
        0,
        0,
        0,
        gid(),
    ));
    ins[2].commit();
    // First set bit at position 2 falls in bucket 1's span [1,2] -> physical input 2.
    ins[0].enq(ChannelMessage::inner(
        Data::Mask128(1u128 << 2),
        0,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    sim.run(3);

    assert_eq!(outs[0].len(), 1);
    match &outs[0].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => assert_eq!(t.vals[0], 22),
        other => panic!("unexpected: {other:?}"),
    }
    assert!(ins[2].is_empty(), "selected bucket's data consumed");
    assert!(
        ins[1].not_empty(),
        "unselected bucket's data left untouched"
    );
}

#[test]
fn parallel_sync_zips_and_takes_st_end_from_b() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs = fifos(&mut sim);
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::ParallelSync(ParallelSyncConfig {
        input_idx: [0, 1],
        output_idx: [0, 1],
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(1)),
        0,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    ins[1].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(2)),
        5,
        1,
        0,
        gid(),
    ));
    ins[1].commit();
    sim.run(3);

    assert_eq!(outs[0].len(), 1);
    assert_eq!(outs[1].len(), 1);
    match &outs[0].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) => {
            assert_eq!(t.vals[0], 1);
            assert_eq!(*st, 5, "output 0 takes B's stop token");
            assert_eq!(*end, 1, "output 0 takes B's end token");
        }
        other => panic!("unexpected: {other:?}"),
    }
    match &outs[1].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) => {
            assert_eq!(t.vals[0], 2);
            assert_eq!(*st, 5);
            assert_eq!(*end, 1);
        }
        other => panic!("unexpected: {other:?}"),
    }
    assert!(ins[0].is_empty() && ins[1].is_empty());
}

#[test]
fn tiled_retile_streamify_promotes_row_boundary_to_tile_boundary() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::TiledRetileStreamify(TiledRetileStreamifyConfig {
        input_idx: 0,
        output_idx: 0,
        filter_mask: false,
        split_row: false,
    })));
    sim.add_module(mu);

    for (st, end) in [(0u8, 0u8), (1, 0), (2, 1)] {
        ins[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(st as i64)),
            st,
            end,
            0,
            gid(),
        ));
        ins[0].commit();
        sim.run(3);
    }

    assert_eq!(outs[0].len(), 3);
    let v = outs[0].buffered();
    match &v[0].body {
        ChannelMessageBody::Inner((_, st, _, _)) => {
            assert_eq!(*st, 0, "st==0 passes through unchanged")
        }
        other => panic!("unexpected: {other:?}"),
    }
    match &v[1].body {
        ChannelMessageBody::Inner((_, st, _, _)) => {
            assert_eq!(*st, 2, "row boundary promoted to tile boundary")
        }
        other => panic!("unexpected: {other:?}"),
    }
    match &v[2].body {
        ChannelMessageBody::Inner((_, st, end, _)) => {
            assert_eq!(*st, 2, "st>=2 passes through unchanged");
            assert_eq!(*end, 1);
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn accum_retile_flushes_every_cycle_at_tile_size_one() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs = fifos(&mut sim);
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::AccumRetile(AccumRetileConfig {
        input_idx: 0,
        output_idx: 0,
        rank: 2,
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(9)),
        3,
        1,
        0,
        gid(),
    ));
    ins[0].commit();
    sim.run(3);

    assert_eq!(outs[0].len(), 1);
    match &outs[0].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) => {
            assert_eq!(t.vals[0], 9);
            assert_eq!(*st, 1, "stop token rewritten to st - rank (3 - 2 = 1)");
            assert_eq!(*end, 1);
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn threshold_passes_data_and_emits_predicate_at_boundary() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::Threshold(ThresholdConfig {
        input_idx: 0,
        data_output_idx: 0,
        pred_output_idx: 1,
        rank: 1,
        threshold: 2,
    })));
    sim.add_module(mu);

    // Two below-rank elements (stop=0), then the boundary element (stop=1, end=1).
    for (value, stop, end) in [(10i64, 0u8, 0u8), (11, 0, 0), (12, 1, 1)] {
        ins[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(value)),
            stop,
            end,
            0,
            gid(),
        ));
        ins[0].commit();
        sim.run(3);
    }

    assert_eq!(outs[0].len(), 3, "data passes through on every element");
    assert_eq!(
        outs[1].len(),
        1,
        "predicate only emitted on the boundary element"
    );
    match &outs[1].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => {
            assert_eq!(
                t.vals[0], 2,
                "count (2 prior + this one = 3) >= threshold 2 -> over"
            );
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn reshape_pads_short_chunk_with_pad_value() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::Reshape(ReshapeConfig {
        input_idx: 0,
        output_idx: 0,
        split_dim: 0,
        chunk_size: 3,
        pad_value: Some(99),
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(1)),
        0,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    sim.run(3);
    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(2)),
        0,
        1,
        0,
        gid(),
    ));
    ins[0].commit();
    sim.run(5);

    assert_eq!(outs[0].len(), 3, "padded out to the full chunk size");
    let v = outs[0].buffered();
    match &v[2].body {
        ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) => {
            assert_eq!(t.vals[0], 99, "padding fills with pad_value");
            assert_eq!(
                *st, 1,
                "deferred promoted stop token lands on the last pad beat"
            );
            assert_eq!(*end, 1, "deferred end token lands on the last pad beat");
        }
        other => panic!("unexpected: {other:?}"),
    }
    assert!(
        ins[0].is_empty(),
        "held input finally consumed on the last pad beat"
    );
}

#[test]
fn tiled_reshape_promotes_grid_boundary_every_chunk_size_grids() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::TiledReshape(TiledReshapeConfig {
        input_idx: 0,
        output_idx: 0,
        chunk_size: 2,
        num_cols: 1,
        num_rows: 1,
        pad_value: Some(0),
    })));
    sim.add_module(mu);

    for _ in 0..2 {
        ins[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(1)),
            2,
            0,
            0,
            gid(),
        ));
        ins[0].commit();
        sim.run(3);
    }

    assert_eq!(outs[0].len(), 2);
    let v = outs[0].buffered();
    match &v[0].body {
        ChannelMessageBody::Inner((_, st, _, _)) => {
            assert_eq!(*st, 2, "first grid: chunk not yet complete")
        }
        other => panic!("unexpected: {other:?}"),
    }
    match &v[1].body {
        ChannelMessageBody::Inner((_, st, _, _)) => {
            assert_eq!(*st, 3, "second grid completes the chunk: promoted")
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn partition_routes_by_mask_and_broadcasts_end_token_to_unaddressed_lanes() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo(),
        sim.fifo_with_capacity(4),
        sim.fifo_with_capacity(4),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::Partition(PartitionConfig {
        input_idx: 0,
        sel_idx: 1,
        output_idx: [Some(1), Some(2), None, None],
        min_sel_idx: 0,
        hold_rank: 0,
    })));
    sim.add_module(mu);

    // First token: selector bit 0 set -> routes to physical output 1 only (bucket 0).
    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(10)),
        0,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    ins[1].enq(ChannelMessage::inner(Data::Mask128(1u128), 0, 0, 0, gid()));
    ins[1].commit();
    sim.run(3);

    assert_eq!(
        outs[1].len(),
        1,
        "addressed lane (bucket 0 -> physical 1) got the data"
    );
    assert_eq!(
        outs[2].len(),
        0,
        "unaddressed lane untouched on a non-end cycle"
    );

    // Second token: own end_token set, selector still addresses bucket 0 only.
    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(20)),
        0,
        1,
        0,
        gid(),
    ));
    ins[0].commit();
    ins[1].enq(ChannelMessage::inner(Data::Mask128(1u128), 0, 0, 0, gid()));
    ins[1].commit();
    sim.run(3);

    assert_eq!(outs[1].len(), 2, "addressed lane got the real final data");
    assert_eq!(
        outs[2].len(),
        1,
        "unaddressed-but-owned lane got a synthetic EndToken beat"
    );
    match &outs[2].first().body {
        ChannelMessageBody::Inner((Data::EndToken, _, end, _)) => assert_eq!(*end, 1),
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn parallelize_delays_one_beat_per_lane_then_flushes_on_end() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::Parallelize(ParallelizeConfig {
        input_idx: 0,
        output_idx: [Some(0), Some(1), None, None],
        par_factor: 2,
        grid_rows: 1,
        grid_cols: 4,
    })));
    sim.add_module(mu);

    // 4 tiles across one row, par_factor=2: lanes alternate 0,1,0,1.
    for (val, end) in [(1i64, 0u8), (2, 0), (3, 0), (4, 1)] {
        ins[0].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(val)),
            0,
            end,
            0,
            gid(),
        ));
        ins[0].commit();
        sim.run(3);
    }
    sim.run(3);

    assert_eq!(
        outs[0].len(),
        2,
        "lane 0's held flit, then the end-of-stream flush"
    );
    assert_eq!(
        outs[1].len(),
        2,
        "lane 1's held flit, then the end-of-stream flush"
    );
    match &outs[0].buffered()[0].body {
        ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
            assert_eq!(t.vals[0], 1);
            assert_eq!(*end, 0, "delayed beat is not the end yet");
        }
        other => panic!("unexpected: {other:?}"),
    }
    match &outs[0].buffered()[1].body {
        ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
            assert_eq!(t.vals[0], 3, "lane 0's last held tile, flushed with end=1");
            assert_eq!(*end, 1);
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn parallelize_grid_corner_stop_token_is_t_st_plus_two() {
    // BSV `Parallelize.bsv`: at the grid's final corner the physical stop
    // token is `t_st + 2`, not a hardcoded 2 -- t_st itself is forwarded
    // unchanged. A single 1x2 grid with par_factor=1 puts every tile at the
    // corner, so this isolates the formula from the mid-grid cases.
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::Parallelize(ParallelizeConfig {
        input_idx: 0,
        output_idx: [Some(0), None, None, None],
        par_factor: 1,
        grid_rows: 1,
        grid_cols: 1,
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(9)),
        0,
        0,
        5,
        gid(),
    ));
    ins[0].commit();
    sim.run(3);
    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(10)),
        0,
        1,
        5,
        gid(),
    ));
    ins[0].commit();
    sim.run(4);

    assert_eq!(outs[0].len(), 2, "held flit, then the end-of-stream flush");
    match &outs[0].buffered()[0].body {
        ChannelMessageBody::Inner((Data::Tile(t), st, _, t_st)) => {
            assert_eq!(t.vals[0], 9);
            assert_eq!(*t_st, 5, "t_st forwarded unchanged");
            assert_eq!(*st, 7, "physical st at the corner is t_st + 2 = 5 + 2");
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn eager_merge_locks_through_a_block_then_switches_at_boundary() {
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::EagerMerge(EagerMergeConfig {
        data_inputs: [0, 1],
        selector_inputs: [None, None],
        output_idx: 0,
        selector_output_idx: 1,
        merge_rank: 1,
        input_offsets: [0, 1],
    })));
    sim.add_module(mu);

    // Input 1 starts empty, so round-robin's first pick (rr starts at 0)
    // locks onto input 0 for the whole 2-element block.
    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(1)),
        0,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    sim.run(3);
    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(2)),
        1,
        0,
        0,
        gid(),
    ));
    ins[0].commit();
    sim.run(3);

    assert_eq!(
        outs[0].len(),
        2,
        "both block elements forwarded from the locked side"
    );
    assert_eq!(
        outs[1].len(),
        1,
        "index pulse fires once, on the first element of the block"
    );
    match &outs[1].first().body {
        ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => {
            assert_eq!(
                t.vals[0],
                1 << 0,
                "synthesized index value uses input_offsets[0]"
            );
        }
        other => panic!("unexpected: {other:?}"),
    }
}

#[test]
fn eager_merge_drains_simultaneous_end_tokens_sequentially() {
    // The plan's "bare end-token, no real data" fallback (`is_bare_end_fallback`
    // in the eval arm above) is unreachable: its guard requires done[0]&&done[1],
    // which only holds via has_end[]==true on both sides, but that always makes
    // both sides selectable through the normal round-robin path first — so
    // `chosen` is never Invalid when the fallback's own guard would be satisfied.
    // Confirmed against the literal BSV source (EagerMerge.bsv lines 88-91 vs.
    // 163-165): the same dead branch exists there too. This test instead covers
    // what actually happens when both inputs present an end token at once: the
    // round-robin claims one side, suppresses its own end bit until the sibling
    // is also drained, then claims the sibling with the real end bit set.
    let mut sim = Simulation::new();
    let ins = fifos(&mut sim);
    let outs: Vec<Rc<Fifo<ChannelMessage>>> = vec![
        sim.fifo_with_capacity(4),
        sim.fifo_with_capacity(4),
        sim.fifo(),
        sim.fifo(),
    ];
    let extra = MetaUnitExtra::new(&mut sim);
    let mu = Rc::new(MetaUnit::new(
        sim.reg_bank::<u8, NUM_THREADS>(0),
        sim.reg_bank::<u16, NUM_THREADS>(0),
        sim.reg_bank::<bool, NUM_THREADS>(false),
        sim.reg_bank::<bool, NUM_THREADS>(true),
        extra,
        ins.clone(),
        outs.clone(),
        Rc::new(std::cell::RefCell::new(Vec::new())),
        gid(),
    ));
    mu.reconfigure(Some(Mu::EagerMerge(EagerMergeConfig {
        data_inputs: [0, 1],
        selector_inputs: [None, None],
        output_idx: 0,
        selector_output_idx: 1,
        merge_rank: 1,
        input_offsets: [0, 1],
    })));
    sim.add_module(mu);

    ins[0].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(10)),
        0,
        1,
        0,
        gid(),
    ));
    ins[0].commit();
    ins[1].enq(ChannelMessage::inner(
        Data::Tile(Tile::from_scalar(20)),
        0,
        1,
        0,
        gid(),
    ));
    ins[1].commit();
    sim.run(6);

    assert_eq!(outs[0].len(), 2, "both ends drained, one per cycle");
    let v = outs[0].buffered();
    match &v[0].body {
        ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
            assert_eq!(t.vals[0], 10);
            assert_eq!(
                *end, 0,
                "side 0's own end is suppressed until side 1 is also done"
            );
        }
        other => panic!("unexpected: {other:?}"),
    }
    match &v[1].body {
        ChannelMessageBody::Inner((Data::Tile(t), _, end, _)) => {
            assert_eq!(t.vals[0], 20);
            assert_eq!(*end, 1, "side 1's end fires once side 0 is already drained");
        }
        other => panic!("unexpected: {other:?}"),
    }
    assert_eq!(
        outs[1].len(),
        1,
        "index pulse fires once, on the first element of the block"
    );
}
