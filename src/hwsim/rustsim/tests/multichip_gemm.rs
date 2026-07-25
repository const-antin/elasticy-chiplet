//! A real, larger cross-chip program: two independent GEMM lanes on two
//! different chips, both fed by one broadcast `A` stream from a third chip.
//!
//! Reuses `DiamondMultiChip`'s proven 3-chip fan-out topology (`elasticy/tests/
//! multichip.rs`: chip0 broadcasts east and south to chip1/chip2), but swaps
//! "forward + printer" for actual per-lane multiply-accumulate GEMM compute,
//! and drives it with the real `ArLinear` IO hardware model (a genuine
//! multi-level nested loop, `elasticy::elements::io_unit::nd_loop_step`)
//! instead of a flat popcount pattern -- this is meant to exercise the
//! credit-less cross-chip protocol under real computational load and data
//! volume, not another lemma-sized smoke test.
//!
//! Each lane computes `C_lane[m][n] = sum_k A[m][k] * W_lane[n][k]` for
//! `M x N_half x K = 8 x 8 x 8`. `A[m][k] = m*K+k` and `W_lane[n][k] = n*K+k`
//! are both `ArLinear` closed-form address streams (the same trick
//! `elasticy/examples/par_gemm.rs` hand-built via raw `ChannelMessage`s, here
//! produced by the real `IoUnit` model): a 3-level shape `[M, N_half, K]`
//! with `stride = [K, 0, 1]` for `A` (independent of `n`, but `n` still
//! counts as an active dim so the stop-token nesting correctly repeats each
//! `A[m]` row `N_half` times) and `stride = [0, K, 1]` for `W` (independent
//! of `m`). Both streams share the identical 3-level stop-token cadence, so
//! `MatmulUnit`'s `BinaryMap(MulBf16)` can multiply them element-for-element
//! and `ScalarUnit`'s `Accum(AddBf16, rank=1)` (fires whenever `st >= rank`,
//! i.e. every `K`-boundary, `elasticy/src/operators/accum.rs`) reduces over
//! `K` -- exactly `groups/matmul_0pre_0post.rs`'s `Matmul0Pre0Post` shape.
//! Since `A`/`W` are closed-form, the expected `C_lane` is computed directly
//! below and checked against the printer logs.

use bsv_runtime::Simulation;
use elasticy::configs::{
    AccumulateConfig, ArLinearConfig, BinaryMapConfig, BroadcastConfig, BufferizeConfig, Opcode,
    PrinterConfig, ReconfigurableAnyConfig, ReconfigurableComputeUnitConfig as Cu,
    ReconfigurableIoUnitConfig, ReconfigurableMatmulUnitConfig as Mm,
    ReconfigurableMetaUnitConfig as Mu,
};
use elasticy::groups::{
    EgressForwarder, EgressForwarderConfig, EgressTarget, Io3Meta, Io3MetaConfig, Matmul0Pre0Post,
    Matmul0Pre0PostConfig, Pmu3MetaCompute, Pmu3MetaComputeConfig,
};
use elasticy::multichip::MultiChipSystem;
use elasticy::params::NUM_PORTS;
use elasticy::topology::{ChipTopology, Edge};
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, Location, StreamID,
};

const M: usize = 8;
const K: usize = 8;
const N_HALF: usize = 8;

fn gpid(id: u32, ct: ComputeType, pid: u32) -> GlobalPortID {
    GlobalPortID {
        sid: StreamID {
            id,
            compute_type: ct,
        },
        pid,
    }
}

fn targets1(t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    target_at(0, t)
}

fn target_at(port: usize, t: GlobalPortID) -> [Option<GlobalPortID>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[port] = Some(t);
    a
}

fn eg_targets1(gpid: GlobalPortID, loc: Location) -> [Option<EgressTarget>; NUM_PORTS] {
    let mut a = [None; NUM_PORTS];
    a[0] = Some(EgressTarget { gpid, loc });
    a
}

fn bufferize_passthrough_out(data_output_idx: usize) -> BufferizeConfig {
    BufferizeConfig {
        data_input_idx: 0,
        rank: 0,
        storage_limit: 4096,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx,
        evict_priority: None,
        accum_rank: None,
        self_loop_repeat: 0,
        self_loop_promotes: false,
        parallel: None,
        accum_reduces_t_st_level: false,
        token_promotes_t_st_level: false,
        passthrough: true,
    }
}

/// `[M, N_half, K]` nested loop, address `m*K+k` (independent of `n`, which
/// still counts as an active dim purely for stop-token nesting -- repeats
/// each `A[m]` row `N_half` times).
fn ar_linear_a() -> ArLinearConfig {
    let mut out_shape = [0u32; 8];
    let mut stride = [0i64; 8];
    out_shape[0] = M as u32;
    out_shape[1] = N_HALF as u32;
    out_shape[2] = K as u32;
    stride[0] = K as i64;
    stride[1] = 0;
    stride[2] = 1;
    ArLinearConfig {
        output_idx: 0,
        out_shape,
        stride,
        ragged: [false; 8],
        ragged_extents: Default::default(),
    }
}

/// Same `[M, N_half, K]` nesting, address `n*K+k` (independent of `m`).
fn ar_linear_w() -> ArLinearConfig {
    let mut out_shape = [0u32; 8];
    let mut stride = [0i64; 8];
    out_shape[0] = M as u32;
    out_shape[1] = N_HALF as u32;
    out_shape[2] = K as u32;
    stride[0] = 0;
    stride[1] = K as i64;
    stride[2] = 1;
    ArLinearConfig {
        output_idx: 0,
        out_shape,
        stride,
        ragged: [false; 8],
        ragged_extents: Default::default(),
    }
}

/// `sum_k (m*K+k) * (n*K+k)`, in the row-major `(m, n)` firing order the
/// nested loop / `Accum` naturally produces.
fn expected_lane() -> Vec<i64> {
    let mut out = Vec::with_capacity(M * N_HALF);
    for m in 0..M as i64 {
        for n in 0..N_HALF as i64 {
            let mut sum = 0i64;
            for k in 0..K as i64 {
                sum += (m * K as i64 + k) * (n * K as i64 + k);
            }
            out.push(sum);
        }
    }
    out
}

fn log_values(log: &[ChannelMessage]) -> Vec<i64> {
    log.iter()
        .map(|m| match &m.body {
            ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) => t.vals[0],
            other => panic!("expected an Inner Tile message, got {other:?}"),
        })
        .collect()
}

/// Two independent GEMM lanes (chip1, chip2), both fed by one `A` stream
/// broadcast from chip0 -- real multiply-accumulate compute over a
/// meaningfully larger data volume than the lemma-scale tests in
/// `multichip.rs` (`M*N_half*K = 512` elements per lane).
#[test]
fn multichip_gemm_two_lanes_share_a_broadcast_a_stream() {
    let mut sim = Simulation::new();
    let topo = ChipTopology::default();
    let sys = MultiChipSystem::build(&mut sim, topo, None);

    // chip0 (TL): broadcast A source + 2 egress forwarders.
    let a_src_loc = topo.interior_loc(0, 2, 1);
    let eg_e_loc = topo.egress_loc(0, Edge::East);
    let eg_s_loc = topo.egress_loc(0, Edge::South);
    // chip1 (TR): ingress, local W source, matmul lane, printer.
    let in_w1_loc = topo.ingress_loc(1, Edge::West);
    let w1_loc = topo.interior_loc(1, 2, 1);
    let lane1_loc = topo.interior_loc(1, 3, 1);
    let printer1_loc = topo.interior_loc(1, 4, 1);
    // chip2 (BL): ingress, local W source, matmul lane, printer.
    let in_n2_loc = topo.ingress_loc(2, Edge::North);
    let w2_loc = topo.interior_loc(2, 2, 1);
    let lane2_loc = topo.interior_loc(2, 3, 1);
    let printer2_loc = topo.interior_loc(2, 4, 1);

    let a_src = Io3Meta::build(&mut sim);
    let eg_e = EgressForwarder::build(&mut sim);
    let eg_s = EgressForwarder::build(&mut sim);
    let in_w1 = Pmu3MetaCompute::build(&mut sim);
    let w1_src = Io3Meta::build(&mut sim);
    let lane1 = Matmul0Pre0Post::build(&mut sim);
    let printer1 = Pmu3MetaCompute::build(&mut sim);
    let in_n2 = Pmu3MetaCompute::build(&mut sim);
    let w2_src = Io3Meta::build(&mut sim);
    let lane2 = Matmul0Pre0Post::build(&mut sim);
    let printer2 = Pmu3MetaCompute::build(&mut sim);

    sys.place(
        &mut sim,
        a_src_loc,
        a_src.recvs.clone(),
        a_src.sends.clone(),
        a_src.id.clone(),
    );
    sys.place_egress(&mut sim, eg_e_loc, &eg_e);
    sys.place_egress(&mut sim, eg_s_loc, &eg_s);
    sys.place(
        &mut sim,
        in_w1_loc,
        in_w1.recvs.clone(),
        in_w1.sends.clone(),
        in_w1.id.clone(),
    );
    sys.place(
        &mut sim,
        w1_loc,
        w1_src.recvs.clone(),
        w1_src.sends.clone(),
        w1_src.id.clone(),
    );
    sys.place(
        &mut sim,
        lane1_loc,
        lane1.recvs.clone(),
        lane1.sends.clone(),
        lane1.id.clone(),
    );
    sys.place(
        &mut sim,
        printer1_loc,
        printer1.recvs.clone(),
        printer1.sends.clone(),
        printer1.id.clone(),
    );
    sys.place(
        &mut sim,
        in_n2_loc,
        in_n2.recvs.clone(),
        in_n2.sends.clone(),
        in_n2.id.clone(),
    );
    sys.place(
        &mut sim,
        w2_loc,
        w2_src.recvs.clone(),
        w2_src.sends.clone(),
        w2_src.id.clone(),
    );
    sys.place(
        &mut sim,
        lane2_loc,
        lane2.recvs.clone(),
        lane2.sends.clone(),
        lane2.id.clone(),
    );
    sys.place(
        &mut sim,
        printer2_loc,
        printer2.recvs.clone(),
        printer2.sends.clone(),
        printer2.id.clone(),
    );

    // Stream IDs (small ints, unique per (chip, compute_type) scheduler --
    // each chip has its own independent scheduler set, so ids are reused
    // freely across chips, matching `diamond_...`'s convention).
    let a_src_sid = StreamID {
        id: 0,
        compute_type: ComputeType::IO,
    };
    let eg_e_sid = StreamID {
        id: 0,
        compute_type: ComputeType::PMU,
    };
    let eg_s_sid = StreamID {
        id: 1,
        compute_type: ComputeType::PMU,
    };
    let in_w1_sid = StreamID {
        id: 2,
        compute_type: ComputeType::PMU,
    };
    let w1_sid = StreamID {
        id: 0,
        compute_type: ComputeType::IO,
    };
    let lane1_sid = StreamID {
        id: 0,
        compute_type: ComputeType::MMU,
    };
    let printer1_sid = StreamID {
        id: 3,
        compute_type: ComputeType::PMU,
    };
    let in_n2_sid = StreamID {
        id: 4,
        compute_type: ComputeType::PMU,
    };
    let w2_sid = StreamID {
        id: 0,
        compute_type: ComputeType::IO,
    };
    let lane2_sid = StreamID {
        id: 0,
        compute_type: ComputeType::MMU,
    };
    let printer2_sid = StreamID {
        id: 5,
        compute_type: ComputeType::PMU,
    };

    // chip0: A source -> Broadcast -> {egress_e, egress_s}.
    let mut bc_out = [None; NUM_PORTS];
    bc_out[0] = Some(0);
    bc_out[1] = Some(1);
    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: a_src_sid,
            targets: [
                Some(gpid(eg_e_sid.id, eg_e_sid.compute_type, 0)),
                Some(gpid(eg_s_sid.id, eg_s_sid.compute_type, 0)),
                None,
                None,
            ],
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_a())),
            mu1: Some(Mu::Broadcast(BroadcastConfig {
                input_idx: 0,
                output_idx: bc_out,
            })),
            mu2: None,
            mu3: None,
            placement: Some(a_src_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: eg_e_sid,
            targets: eg_targets1(gpid(in_w1_sid.id, in_w1_sid.compute_type, 0), in_w1_loc),
            forward_target: [None; NUM_PORTS],
            placement: Some(eg_e_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::EgressForwarder(EgressForwarderConfig {
            id: eg_s_sid,
            targets: eg_targets1(gpid(in_n2_sid.id, in_n2_sid.compute_type, 0), in_n2_loc),
            forward_target: [None; NUM_PORTS],
            placement: Some(eg_s_loc),
            order_index: 0,
        }),
        true,
    );

    // chip1: ingress -> lane1 port0; local W source -> lane1 port1; lane1 -> printer1.
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: in_w1_sid,
            targets: target_at(0, gpid(lane1_sid.id, lane1_sid.compute_type, 0)),
            pmu1: Some(bufferize_passthrough_out(0)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(in_w1_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: w1_sid,
            targets: targets1(gpid(lane1_sid.id, lane1_sid.compute_type, 1)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_w())),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(w1_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Matmul0Pre0Post(Matmul0Pre0PostConfig {
            id: lane1_sid,
            targets: targets1(gpid(printer1_sid.id, printer1_sid.compute_type, 0)),
            mm1: Some(Mm::BinaryMap(BinaryMapConfig {
                opc: Opcode::MulBf16,
                input_idx: [0, 1],
                output_idx: 0,
            })),
            cu1: Some(Cu::Accum(AccumulateConfig {
                opc: Opcode::AddBf16,
                rank: 1,
                init: 0,
                input_idx: 0,
                output_idx: 0,
            })),
            placement: Some(lane1_loc),
            order_index: 0,
        }),
        false,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: printer1_sid,
            targets: [None; NUM_PORTS],
            pmu1: None,
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(printer1_loc),
            order_index: 0,
        }),
        false,
    );

    // chip2: mirror of chip1.
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: in_n2_sid,
            targets: target_at(0, gpid(lane2_sid.id, lane2_sid.compute_type, 0)),
            pmu1: Some(bufferize_passthrough_out(0)),
            mu1: None,
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(in_n2_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Io3Meta(Io3MetaConfig {
            id: w2_sid,
            targets: targets1(gpid(lane2_sid.id, lane2_sid.compute_type, 1)),
            io1: Some(ReconfigurableIoUnitConfig::ArLinear(ar_linear_w())),
            mu1: None,
            mu2: None,
            mu3: None,
            placement: Some(w2_loc),
            order_index: 0,
        }),
        true,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Matmul0Pre0Post(Matmul0Pre0PostConfig {
            id: lane2_sid,
            targets: targets1(gpid(printer2_sid.id, printer2_sid.compute_type, 0)),
            mm1: Some(Mm::BinaryMap(BinaryMapConfig {
                opc: Opcode::MulBf16,
                input_idx: [0, 1],
                output_idx: 0,
            })),
            cu1: Some(Cu::Accum(AccumulateConfig {
                opc: Opcode::AddBf16,
                rank: 1,
                init: 0,
                input_idx: 0,
                output_idx: 0,
            })),
            placement: Some(lane2_loc),
            order_index: 0,
        }),
        false,
    );
    sys.dispatch(
        ReconfigurableAnyConfig::Pmu3MetaCompute(Pmu3MetaComputeConfig {
            id: printer2_sid,
            targets: [None; NUM_PORTS],
            pmu1: None,
            mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
            mu2: None,
            mu3: None,
            cu1: None,
            placement: Some(printer2_loc),
            order_index: 0,
        }),
        false,
    );

    sys.start();

    let log1 = printer1.printer_log.clone();
    let log2 = printer2.printer_log.clone();
    let total = M * N_HALF;
    let ok = sim.run_until(8_000, || {
        log1.borrow().len() >= total && log2.borrow().len() >= total
    });
    assert!(
        ok,
        "both lanes should complete their {total}-output GEMM; lane1={} lane2={}",
        log1.borrow().len(),
        log2.borrow().len()
    );

    let expected = expected_lane();
    assert_eq!(
        log_values(&log1.borrow()),
        expected,
        "lane1 (chip1) GEMM result must match the closed-form reference"
    );
    assert_eq!(
        log_values(&log2.borrow()),
        expected,
        "lane2 (chip2) GEMM result must match the closed-form reference"
    );
}
